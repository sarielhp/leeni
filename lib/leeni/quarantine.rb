# frozen_string_literal: true

# ==============================================================================
# lib/leeni/quarantine.rb
#
# A build that fails inside a generated file (.aux, .toc, .bbl, ...) is the
# cache's fault, not the source's. The evidence is stored as a case under
# $XDG_CACHE_HOME/leeni/quarantine/ before the build directory is wiped, so a
# failure that only `l -c -f` cured is still debuggable afterwards.
# ==============================================================================

require 'fileutils'
require 'json'
require 'time'
require_relative 'platform'
require_relative 'build_workspace'
require_relative 'version'

module LeeniQuarantine
  # Raised by the pass gate when the first error of a failed pass lies in a
  # generated file; the pipeline catches it, stores a case, cleans and retries.
  class CacheFailure < StandardError
    attr_reader :trigger, :first_error, :pass_log

    def initialize(trigger, first_error, pass_log)
      @trigger = trigger
      @first_error = first_error
      @pass_log = pass_log
      super(trigger)
    end
  end

  GENERATED_EXTENSIONS = %w[
    .aux .toc .lof .lot .loa .lol .out .nav .snm .vrb .bbl .bcf .blg .idx .ind .ilg .glo .gls .glsdefs .thm .run.xml .fls
  ].freeze
  SKIPPED_IN_CASE = %w[.pdf .synctex.gz .xdv .dvi].freeze
  MAX_FILE_BYTES = 10 * 1024 * 1024
  MAX_CASE_BYTES = 40 * 1024 * 1024
  MAX_CASES = 10
  REPEAT_WINDOW = 7 * 24 * 3600

  module_function

  def root
    File.join(LeeniBuildWorkspace.cache_home, 'leeni', 'quarantine')
  end

  def generated_file?(path)
    name = File.basename(path.to_s).downcase
    GENERATED_EXTENSIONS.any? { |ext| name.end_with?(ext) }
  end

  # Stores one case and returns its directory. `sources` are project-relative
  # paths; `junk_dir` is copied minus PDFs, within the size caps.
  def store(project_dir:, main_file:, junk_dir:, engine:, failure:, sources: [])
    project = File.expand_path(project_dir)
    case_dir = File.join(root, case_name(project))
    FileUtils.mkdir_p(case_dir)
    budget = { left: MAX_CASE_BYTES, skipped: [] }
    copy_tree(junk_dir, File.join(case_dir, 'build'), budget)
    copy_files(project, sources, File.join(case_dir, 'sources'), budget)
    LeeniPlatform.atomic_write(File.join(case_dir, 'manifest.json'),
                               JSON.pretty_generate(manifest(project, main_file, junk_dir, engine, failure, sources, budget)))
    prune!
    case_dir
  end

  def manifest(project, main_file, junk_dir, engine, failure, sources, budget)
    {
      leeni_version: Leeni::VERSION, created_at: Time.now.iso8601, project: project, main_file: main_file,
      engine: engine, build_dir: File.expand_path(junk_dir), trigger: failure.trigger,
      first_error: failure.first_error, pass_log: File.basename(failure.pass_log.to_s),
      sources: sources, skipped_files: budget[:skipped]
    }
  end

  def case_name(project)
    base = File.basename(project).gsub(/[^a-zA-Z0-9._-]/, '_')
    "#{base}-#{Time.now.strftime('%Y%m%d-%H%M%S')}"
  end

  def copy_tree(src_dir, dest_dir, budget)
    return unless File.directory?(src_dir)

    real_root = File.realpath(src_dir)
    Dir.glob('**/*', base: src_dir).sort.each do |rel|
      src = File.join(src_dir, rel)
      next if File.symlink?(src) || !File.file?(src)
      next if SKIPPED_IN_CASE.any? { |ext| rel.end_with?(ext) }
      next unless inside_real_root?(src, real_root)

      copy_within_budget(src, File.join(dest_dir, rel), budget)
    end
  end

  def copy_files(base_dir, rels, dest_dir, budget)
    return unless File.directory?(base_dir)

    real_root = File.realpath(base_dir)
    rels.each do |rel|
      src = File.join(base_dir, rel)
      next if File.symlink?(src) || !File.file?(src)
      next unless inside_real_root?(src, real_root)

      copy_within_budget(src, File.join(dest_dir, rel), budget)
    end
  end

  def inside_real_root?(path, real_root)
    real = File.realpath(path)
    real == real_root || LeeniPlatform.inside?(real, real_root)
  rescue SystemCallError
    false
  end

  def copy_within_budget(src, dest, budget)
    size = File.size(src)
    if size > MAX_FILE_BYTES || size > budget[:left]
      budget[:skipped] << src
      return
    end

    FileUtils.mkdir_p(File.dirname(dest))
    FileUtils.cp(src, dest, preserve: true)
    budget[:left] -= size
  end

  # Newest first chronologically, as [dir, manifest] pairs; unreadable manifests are skipped.
  def cases
    return [] unless File.directory?(root)

    parsed = Dir.children(root).filter_map do |name|
      dir = File.join(root, name)
      manifest = read_manifest_safe(dir)
      next unless manifest

      [dir, manifest]
    end
    parsed.sort_by { |dir, m| -case_timestamp(dir, m) }
  end

  def case_timestamp(dir, manifest = nil)
    raw = manifest.is_a?(Hash) ? manifest['created_at'] : nil
    return Time.iso8601(raw.to_s).to_f if raw

    File.mtime(dir).to_f
  rescue ArgumentError, TypeError, SystemCallError
    File.exist?(dir) ? File.mtime(dir).to_f : 0.0
  end

  def recent_case_for?(project_dir, now = Time.now)
    project = File.expand_path(project_dir)
    cases.any? do |_, m|
      m.is_a?(Hash) && m['project'] == project && (now - Time.iso8601(m['created_at'].to_s)) < REPEAT_WINDOW
    rescue ArgumentError, TypeError
      false
    end
  end

  def prune!
    return unless File.directory?(root)

    dirs = Dir.children(root).map { |n| File.join(root, n) }.select { |d| File.directory?(d) }
    dirs.sort_by! { |dir| -case_timestamp(dir, read_manifest_safe(dir)) }
    dirs.drop(MAX_CASES).each { |d| FileUtils.rm_rf(d) }
  end

  def read_manifest_safe(dir)
    path = File.join(dir, 'manifest.json')
    return nil unless File.file?(path)

    data = JSON.parse(File.read(path))
    data.is_a?(Hash) ? data : nil
  rescue JSON::ParserError, SystemCallError
    nil
  end

  def clear!
    FileUtils.rm_rf(root)
  end
end
