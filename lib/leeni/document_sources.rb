# frozen_string_literal: true

# ==============================================================================
# lib/leeni/document_sources.rb
#
# The files a TeX pass read, from the engine's recorder file (-recorder's
# .fls). This is the one definition of "the document's sources": the source
# scans (brace check, alerts, warning locations) run over its .tex files, and
# a diagnostic taken from the TeX log may only point into a file it lists.
# ==============================================================================

require 'set'
require_relative 'platform'

class LeeniDocumentSources
  # Raised in strict mode (tests) when a diagnostic points at a file TeX never
  # read: the location is a leeni bug, the log parsed or a source guessed wrong.
  class ForeignLocation < StandardError; end

  STRICT_ENV = 'LEENI_STRICT_SOURCES'
  # Files leeni reports on that no TeX pass reads: bibliography and index tool
  # inputs and logs, and the output PDF. Their diagnostics come from the tools.
  TOOL_EXTENSIONS = %w[.bib .blg .bcf .idx .ilg .glo .glg .log .pdf].freeze
  # The name leeni files BibTeX/biber messages under when they have no .bib line.
  TOOL_PSEUDO_FILES = %w[bibliography ./bibliography].freeze
  # What a diagnostic whose location was dropped is filed under.
  UNPLACED_FILE = '(unplaced)'
  # The recorder's timestamps and the clock may differ by the filesystem's
  # mtime granularity.
  MTIME_SLACK = 1

  # Shared file extension registries used across packaging, extraction, and builds.
  FIGURE_EXTS = %w[.pdf .png .jpg .jpeg .eps .mps].freeze
  FIGURE_EXT_PATTERN = /\.(?:#{FIGURE_EXTS.map { |ext| ext.delete_prefix('.') }.join('|')})\z/i
  STYLE_EXTS = %w[.sty .cls .clo .def .bbx .cbx .rtx .fd .cfg .lbx .dbx .ldf].freeze
  STYLE_EXT_PATTERN = /\.(?:#{STYLE_EXTS.map { |ext| ext.delete_prefix('.') }.join('|')})\z/i

  attr_reader :fls_path

  # Shared PWD-aware, UTF-8-scrubbed, NUL-byte-safe `.fls` INPUT reader.
  # When `expand: true` (default), relative paths are expanded against the
  # engine's PWD line (falling back to `root`). When `expand: false`, raw
  # recorded path strings are returned for callers that inspect spelling.
  def self.read_inputs(fls_path, root: Dir.pwd, expand: true)
    return [] unless fls_path && File.file?(fls_path)

    pwd = File.expand_path(root)
    File.foreach(fls_path, encoding: 'UTF-8').filter_map do |raw_line|
      line = clean_fls_line(raw_line)
      next unless line

      pwd = line.delete_prefix('PWD ').strip if expand && line.start_with?('PWD ')
      next unless line.start_with?('INPUT ')

      path = line.delete_prefix('INPUT ').strip
      next if path.empty?

      expand ? expand_safe(path, pwd) : path
    end.uniq
  rescue SystemCallError, ArgumentError
    []
  end

  def self.clean_fls_line(raw_line)
    line = raw_line.valid_encoding? ? raw_line : raw_line.scrub
    line unless line.include?("\0")
  end

  def self.expand_safe(path, base)
    File.expand_path(path, base)
  rescue ArgumentError
    nil
  end

  # Returns `path` relative to `root`'s realpath when it resolves inside `root`
  # (and outside `junk_dir` when given), else nil.
  def self.project_relative(path, root: Dir.pwd, junk_dir: nil, require_file: true)
    return nil if path.nil? || path.to_s.empty?
    return nil if require_file && !File.file?(path)

    real_root = File.realpath(root)
    real = File.realpath(path)
    return nil unless LeeniPlatform.inside?(real, real_root)

    if junk_dir
      real_junk = File.directory?(junk_dir) ? File.realpath(junk_dir) : File.expand_path(junk_dir, real_root)
      return nil if real == real_junk || LeeniPlatform.inside?(real, real_junk)
    end

    real.delete_prefix("#{real_root}#{File::SEPARATOR}")
  rescue SystemCallError
    nil
  end

  # Resolves a diagnostic or macro-harvested source path, stripping surrounding quotes.
  def self.resolve_source_file(file_path)
    return nil if file_path.nil? || file_path.to_s.strip.empty?

    clean = file_path.to_s.strip.delete_prefix('"').delete_suffix('"')
    return clean if File.file?(clean)

    base = File.basename(clean)
    File.file?(base) ? base : nil
  end

  # Deduplicates TeX source candidates and drops `exclude_file` and glob matches.
  def self.filter_tex_candidates(candidates, patterns:, exclude_file: nil)
    candidates.uniq.reject do |f|
      (exclude_file && f == exclude_file) ||
        patterns.any? { |pat| File.fnmatch?(pat, f, File::FNM_CASEFOLD | File::FNM_EXTGLOB) }
    end
  end

  # nil when there is no recorder file, when it lists no input, or when
  # PASS_STARTED_AT is given and the file is older (left by an earlier build:
  # this pass never started the engine, so it says nothing about the current
  # sources).
  def self.load(fls_path, junk_dir:, pass_started_at: nil)
    return nil unless fls_path && File.file?(fls_path)
    return nil if pass_started_at && File.mtime(fls_path) < pass_started_at - MTIME_SLACK

    stat = File.stat(fls_path)
    key = [File.expand_path(fls_path), stat.mtime, stat.ctime, stat.ino, stat.size, junk_dir, Dir.pwd]
    @last = [key, new(fls_path, junk_dir: junk_dir)] unless @last&.first == key
    sources = @last.last
    sources unless sources.inputs.empty? # unreadable or cut off: it names nothing
  end

  def self.strict? = ENV.fetch(STRICT_ENV, '') != ''

  def initialize(fls_path, junk_dir:)
    @fls_path = fls_path
    @root = File.expand_path('.')
    @junk_abs = File.expand_path(junk_dir.to_s)
    @inputs = read_inputs(fls_path)
    @real_inputs = @inputs.to_set { |path| real(path) }
  end

  # Every file the pass read, absolute: the project's sources, the build
  # directory's .aux/.toc/.bbl, and the distribution's packages.
  def inputs = @inputs.dup

  # The project's own inputs, relative to the project root; files in the build
  # directory are generated, not sources.
  def project_files
    real_root = real(@root)
    @inputs.filter_map do |abs|
      next if abs == @junk_abs || abs.start_with?("#{@junk_abs}/")
      next unless abs.start_with?("#{@root}/") && File.file?(abs)

      real_abs = real(abs)
      next unless real_abs.start_with?("#{real_root}/")

      rel = abs.delete_prefix("#{@root}/")
      rel unless rel.empty? || rel.start_with?('junk/', '.junk/')
    end.uniq
  end

  def tex_files = project_files.select { |f| f.end_with?('.tex') }

  # Whether a diagnostic may point at FILE: one the pass read, or one that is
  # outside the rule (no file at all, or a tool's file). Generated files in the
  # build directory (.bbl, .aux, .toc) are reported by their bare names.
  def allows?(file)
    path = file.to_s
    return true if path.empty? || path == UNPLACED_FILE || TOOL_PSEUDO_FILES.include?(path)
    return true if TOOL_EXTENSIONS.include?(File.extname(path).downcase)

    [@root, @junk_abs].any? { |dir| @real_inputs.include?(real(File.expand_path(path, dir))) }
  rescue ArgumentError
    false
  end

  private

  def read_inputs(fls_path)
    self.class.read_inputs(fls_path, root: @root, expand: true)
  end

  # Compared, not shown: case-folded on Windows, where c:/ and C:/ are one path.
  def real(path)
    LeeniPlatform.path_key(File.realpath(path))
  rescue SystemCallError
    LeeniPlatform.path_key(path)
  end
end
