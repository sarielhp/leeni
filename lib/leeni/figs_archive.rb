# frozen_string_literal: true

# ==============================================================================
# lib/leeni/figs_archive.rb
#
# --figs-archive-unused on a paper that built: every file under figs/ that the
# build did not read moves to archive/figs/ (same relative path), except the
# sources of the figures it did read: a file in the same directory with the
# same stem (plot.ipe for plot.pdf), or with the stem minus a view suffix
# (plot.ipe for plot-2.pdf). Directories left empty move too. Hidden files stay
# where they are. archive/ is added to an existing .gitignore.
# ==============================================================================

require 'fileutils'
require_relative 'archive_dir'

class LeeniFigsArchive
  FIGS_DIR = 'figs'
  TARGET = File.join(LeeniArchiveDir::DIR, FIGS_DIR)
  # plot-2.pdf, plot_b.pdf and plot-fig3.pdf are views of plot.ipe.
  VIEW_SUFFIX = /[-_](?:\d+|[a-z]|fig\d+)\z/i

  def initialize(builder)
    @builder = builder
    @bfilename = builder.bfilename
    @options = builder.options
  end

  # Runs in the paper's directory.
  def run!
    Dir.chdir(File.expand_path(@builder.bdir)) do
      next false if linked_figs_dir?
      next no_figs_dir unless File.directory?(FIGS_DIR)

      used = used_figures
      next false unless used

      plan(used)
    end
  end

  private

  def linked_figs_dir?
    return false unless File.symlink?(FIGS_DIR)

    warn Rainbow("[FAIL] #{FIGS_DIR}/ is a symbolic link; --figs-archive-unused moves files only in a real directory.").red.bright
    true
  end

  def no_figs_dir
    puts Rainbow("==> No #{FIGS_DIR}/ directory; nothing to archive.").green
    true
  end

  # Project-relative paths under figs/ that the build read, from its
  # recorder file; nil without one.
  def used_figures
    fls = File.join(@builder.junk_dir, "#{@bfilename}.fls")
    unless File.file?(fls)
      warn Rainbow("[FAIL] Missing #{fls}; cannot tell which figures the paper uses.").red.bright
      return nil
    end

    root = File.realpath('.') + File::SEPARATOR
    LaTeXUtils.safe_read(fls).each_line.filter_map do |line|
      next unless line.start_with?('INPUT ')

      real = realpath(line.delete_prefix('INPUT ').strip)
      next unless real&.start_with?(root)

      rel = real.delete_prefix(root)
      rel if rel.start_with?("#{FIGS_DIR}/")
    end.uniq
  end

  def realpath(path)
    File.realpath(path)
  rescue SystemCallError
    nil
  end

  def plan(used)
    keep = kept_stems(used)
    moves = figure_files.reject { |rel| used.include?(rel) || keep.include?(stem_key(rel)) }
    if moves.empty? && empty_dirs(moves).empty?
      puts Rainbow("==> Every file in #{FIGS_DIR}/ is used by the paper or is the source of a figure; nothing to archive.").green
      return true
    end
    return show_dry_run(moves) if @options[:dry_run]

    apply(moves)
  end

  # [directory, stem] pairs whose files are kept as figure sources.
  def kept_stems(used)
    used.flat_map do |rel|
      stem = stem_key(rel)
      [stem, [stem[0], stem[1].sub(VIEW_SUFFIX, '')]].uniq
    end.to_set
  end

  def stem_key(rel)
    base = File.basename(rel)
    [File.dirname(rel), base.sub(/\.[^.]*\z/, '')]
  end

  # Every non-hidden file (or symbolic link) under figs/, without entering
  # hidden or linked directories.
  def figure_files
    walk(FIGS_DIR).reject { |rel| File.directory?(rel) && !File.symlink?(rel) }
  end

  def walk(dir)
    Dir.children(dir).sort.reject { |name| name.start_with?('.') }.flat_map do |name|
      rel = File.join(dir, name)
      File.directory?(rel) && !File.symlink?(rel) ? [rel] + walk(rel) : [rel]
    end
  end

  # Directories (deepest first) with no file left once moves are gone.
  # figs/ itself counts too.
  def empty_dirs(moves)
    leaving = moves.to_set
    dirs = walk(FIGS_DIR).select { |rel| File.directory?(rel) && !File.symlink?(rel) } + [FIGS_DIR]
    emptied = Set.new
    dirs.sort_by { |rel| -rel.count('/') }.each do |dir|
      left = Dir.children(dir).map { |name| File.join(dir, name) }.reject { |rel| leaving.include?(rel) || emptied.include?(rel) }
      emptied << dir if left.empty?
    end
    emptied.to_a.sort_by { |rel| -rel.count('/') }
  end

  def show_dry_run(moves)
    puts Rainbow("==> Dry run: --figs-archive-unused would move to #{TARGET}/:").cyan.bright
    moves.each { |rel| puts " -- #{rel}" }
    empty_dirs(moves).each { |dir| puts " -- #{dir}/ (left empty)" }
    true
  end

  def apply(moves)
    emptied = empty_dirs(moves)
    moves.each { |rel| move(rel) }
    emptied.each { |dir| archive_empty_dir(dir) }
    LeeniArchiveDir.keep_out_of_git
    puts Rainbow("==> Moved #{moves.size} unused #{moves.size == 1 ? 'file' : 'files'} " \
                 "and #{emptied.size} empty #{emptied.size == 1 ? 'directory' : 'directories'} to #{TARGET}/.").green.bright
    true
  rescue SystemCallError => e
    warn Rainbow("[FAIL] Could not archive the unused figures: #{e.message}").red.bright
    false
  end

  def move(rel)
    dest = free_destination(File.join(LeeniArchiveDir::DIR, rel))
    FileUtils.mkdir_p(File.dirname(dest))
    File.rename(rel, dest)
    puts " -- #{rel} -> #{dest}"
  end

  # An earlier run may have archived a file of the same name: the new one
  # gets -2, -3, ... before its extension.
  def free_destination(dest)
    return dest unless File.exist?(dest) || File.symlink?(dest)

    ext = File.extname(dest)
    base = dest.delete_suffix(ext)
    (2..).lazy.map { |n| "#{base}-#{n}#{ext}" }.find { |cand| !File.exist?(cand) && !File.symlink?(cand) }
  end

  def archive_empty_dir(dir)
    FileUtils.mkdir_p(File.join(LeeniArchiveDir::DIR, dir))
    Dir.rmdir(dir)
    puts " -- #{dir}/ -> #{File.join(LeeniArchiveDir::DIR, dir)}/"
  end
end
