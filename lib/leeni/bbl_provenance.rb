# frozen_string_literal: true

# ==============================================================================
# lib/leeni/bbl_provenance.rb
#
# The files the last bibliography run read (.bib databases, the .bst style),
# taken from its .blg log, with their content hashes, recorded next to the
# .bbl it wrote. Unlike modification times, the hashes survive copies,
# restores and checkouts, and they cover the .bst, which the document's own
# \bibdata and .bcf never name.
# ==============================================================================

require 'digest'
require 'fileutils'
require 'json'
require 'open3'

require_relative 'utils'

module LeeniBblProvenance
  RECORD = '.bbl_inputs.json'
  BIBER_SOURCE = /INFO - Found \S+ data source '([^']+)'/
  BIBTEX_INPUT = /^(?:The style file|Database file #\d+): (.+)$/
  REMOTE = %r{\A[a-z][a-z0-9+.-]*://}i

  module_function

  # Absolute paths of the files the run's log names. BibTeX logs names, not
  # paths: they are resolved from the build directory with the search
  # environment the run had, as BibTeX itself found them.
  def logged_inputs(tool, blg, dir, env)
    log = LaTeXUtils.safe_read(blg)
    if tool == :biber
      return log.scan(BIBER_SOURCE).flatten.grep_v(REMOTE).reject { |p| p.include?("\0") }
                .map { |p| File.expand_path(p, dir) }
    end

    log.scan(BIBTEX_INPUT).flatten.filter_map { |name| resolve(name.strip, dir, env) }
  end

  def resolve(name, dir, env)
    return nil if name.empty? || name.include?("\0")

    local = File.expand_path(name, dir)
    return local if File.file?(local)

    out, status = Open3.capture2(env, 'kpsewhich', '--', name, chdir: dir)
    path = out.lines.first.to_s.strip
    status.success? && !path.empty? && !path.include?("\0") ? File.expand_path(path, dir) : nil
  rescue SystemCallError, ArgumentError
    nil
  end

  # An empty list (no log, or nothing recognised) clears that target's record
  # (deleting the file when no targets remain), so the caller falls back to mtimes.
  def record(dir, bbl, inputs)
    file = File.join(dir, RECORD)
    key = File.basename(bbl.to_s)
    existing = read_raw(file)
    targets = existing.is_a?(Hash) && existing['targets'].is_a?(Hash) ? existing['targets'].dup : {}
    return clear_target(file, existing, targets, key) if inputs.empty?

    entry = { 'bbl' => sha(bbl), 'inputs' => inputs.uniq.to_h { |path| [path, sha(path)] } }
    targets[key] = entry
    LeeniPlatform.atomic_write(file, JSON.generate(entry.merge('targets' => targets)))
  end

  def clear_target(file, existing, targets, key)
    targets.delete(key)
    return FileUtils.rm_f(file) if targets.empty?

    fallback = existing['bbl'] && existing['inputs'] ? { 'bbl' => existing['bbl'], 'inputs' => existing['inputs'] } : {}
    LeeniPlatform.atomic_write(file, JSON.generate(fallback.merge('targets' => targets)))
  end

  # nil when there is no record for this exact .bbl (none written, or the
  # .bbl came from elsewhere); otherwise whether a recorded input changed or
  # disappeared.
  def stale_verdict(dir, bbl)
    data = target_entry(dir, bbl)
    inputs = data && data['inputs']
    return nil unless inputs.is_a?(Hash) && !inputs.empty? && data['bbl'] && data['bbl'] == sha(bbl)

    inputs.any? { |path, digest| sha(path) != digest }
  rescue StandardError
    nil
  end

  # True when every given file is one the recorded run read.
  def covers?(dir, paths, bbl: nil)
    data = bbl ? target_entry(dir, bbl) : read_raw(File.join(dir, RECORD))
    recorded = data.fetch('inputs').keys.filter_map { |p| real(p) }
    paths.all? { |p| recorded.include?(real(p)) }
  rescue StandardError
    false
  end

  def read_raw(file)
    return nil unless File.file?(file)

    JSON.parse(File.read(file))
  rescue StandardError
    nil
  end

  def target_entry(dir, bbl)
    raw = read_raw(File.join(dir, RECORD))
    return nil unless raw.is_a?(Hash)

    key = File.basename(bbl.to_s)
    return raw['targets'][key] if raw['targets'].is_a?(Hash) && raw['targets'][key].is_a?(Hash)
    return nil if raw.key?('targets')

    raw
  end

  def real(path)
    LeeniPlatform.path_key(File.realpath(path))
  rescue SystemCallError
    nil
  end

  def sha(path)
    path && File.file?(path) ? Digest::SHA256.file(path).hexdigest : nil
  end
end
