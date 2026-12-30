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

  attr_reader :fls_path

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

  # INPUT lines are relative to the engine's working directory (the PWD line),
  # which leeni sets to the project root.
  def read_inputs(fls_path)
    pwd = @root
    File.foreach(fls_path, encoding: 'UTF-8').filter_map do |raw_line|
      line = raw_line.valid_encoding? ? raw_line : raw_line.scrub
      next if line.include?("\0")

      pwd = line.delete_prefix('PWD ').strip if line.start_with?('PWD ')
      next unless line.start_with?('INPUT ')

      path = line.delete_prefix('INPUT ').strip
      next if path.empty?

      expand_safe(path, pwd)
    end.uniq
  rescue SystemCallError, ArgumentError
    []
  end

  def expand_safe(path, base)
    File.expand_path(path, base)
  rescue ArgumentError
    nil
  end

  # Compared, not shown: case-folded on Windows, where c:/ and C:/ are one path.
  def real(path)
    LeeniPlatform.path_key(File.realpath(path))
  rescue SystemCallError
    LeeniPlatform.path_key(path)
  end
end
