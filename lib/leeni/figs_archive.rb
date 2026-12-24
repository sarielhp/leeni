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
require 'set'
require_relative 'platform'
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
      next false if linked_figs_dir? || linked_archive_dir?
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

  def linked_archive_dir?
    return false unless File.symlink?(LeeniArchiveDir::DIR) || File.symlink?(TARGET)

    warn Rainbow("[FAIL] #{LeeniArchiveDir::DIR}/ or #{TARGET}/ is a symbolic link; refusing to archive figures through it.").red.bright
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

    logical_root = File.expand_path('.') + File::SEPARATOR
    real_root = File.realpath('.') + File::SEPARATOR
    used = []
    LaTeXUtils.safe_read(fls).each_line do |line|
      next unless line.start_with?('INPUT ')

      raw = line.delete_prefix('INPUT ').strip
      record_used_figure_paths(raw, logical_root, real_root, used)
    end
    used.uniq
  end

  def record_used_figure_paths(raw, logical_root, real_root, used)
    expanded = File.expand_path(raw)
    if expanded.start_with?(logical_root)
      rel = expanded.delete_prefix(logical_root)
      record_logical_fig_path(rel, used) if rel.start_with?("#{FIGS_DIR}/")
    end

    real = realpath(raw)
    return unless real&.start_with?(real_root)

    real_rel = real.delete_prefix(real_root)
    used << real_rel if real_rel.start_with?("#{FIGS_DIR}/")
  end

  # Keeps both the referenced file and any symlinked subdirectory ancestor under
  # figs/ so a symlinked directory whose figures were used is never archived.
  def record_logical_fig_path(rel, used)
    used << rel
    parts = rel.split('/')
    (2...parts.size).each do |len|
      prefix = parts[0, len].join('/')
      used << prefix if File.symlink?(prefix)
    end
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
    completed = []
    moves.each { |rel| move(rel, completed) }
    emptied.each { |dir| archive_empty_dir(dir) }
    LeeniArchiveDir.keep_out_of_git
    puts Rainbow("==> Moved #{moves.size} unused #{moves.size == 1 ? 'file' : 'files'} " \
                 "and #{emptied.size} empty #{emptied.size == 1 ? 'directory' : 'directories'} to #{TARGET}/.").green.bright
    true
  rescue SystemCallError => e
    rollback_moves(completed)
    warn Rainbow("[FAIL] Could not archive the unused figures: #{e.message}").red.bright
    false
  end

  def move(rel, completed)
    dest = free_destination(File.join(LeeniArchiveDir::DIR, rel))
    raise Errno::ELOOP, "Refusing to archive through symlink: #{dest}" if LeeniPlatform.symlink_in_path?(dest, base: '.')

    FileUtils.mkdir_p(File.dirname(dest))
    move_entry(rel, dest)
    completed << [rel, dest]
    puts " -- #{rel} -> #{dest}"
  end

  def move_entry(src, dest)
    File.rename(src, dest)
  rescue Errno::EXDEV
    if File.symlink?(src)
      File.symlink(File.readlink(src), dest)
      File.unlink(src)
    else
      FileUtils.cp(src, dest, preserve: true)
      FileUtils.rm_f(src)
    end
  end

  def rollback_moves(completed)
    completed.reverse_each do |src, dest|
      next unless File.exist?(dest) || File.symlink?(dest)

      FileUtils.mkdir_p(File.dirname(src))
      move_entry(dest, src)
    rescue SystemCallError
      nil
    end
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
