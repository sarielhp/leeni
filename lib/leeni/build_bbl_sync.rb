# frozen_string_literal: true

# ==============================================================================
# lib/leeni/build_bbl_sync.rb
#
# Working-tree / build-directory .bbl synchronization and staleness checks.
# Extracted from lib/leeni/build_runtime.rb.
# ==============================================================================

require 'fileutils'
require_relative 'platform'
require_relative 'bbl_provenance'

module LatexBuildBblSync
  def sync_bbl_before_compile
    @root_bbl_synced = false
    root_bbl = "#{@bfilename}.bbl"
    junk_bbl = File.join(@junk_dir, root_bbl)
    return regenerate_bbl_from_scratch(junk_bbl) if clean_build_regenerates_bbl?(root_bbl)

    if File.exist?(root_bbl) && LaTeXUtils.bbl_has_entries?(root_bbl)
      FileUtils.mkdir_p(@junk_dir)
      if newer_root_bbl?(root_bbl, junk_bbl)
        @root_bbl_synced = !File.exist?(junk_bbl) || !FileUtils.identical?(root_bbl, junk_bbl)
        LeeniPlatform.atomic_copy(root_bbl, junk_bbl, preserve_mtime: true)
      end
    elsif restore_root_bbl?(root_bbl, junk_bbl) && !File.symlink?(root_bbl)
      LeeniPlatform.atomic_copy(junk_bbl, root_bbl, preserve_mtime: true)
    end
  end

  # With -c a working-tree .bbl the .bib files can regenerate does not seed the
  # wiped build directory: it may be left by another configuration (biblatex vs
  # BibTeX) or predate the .bib. It stays in the tree (a fallback if the
  # bibliography run fails) until a successful run replaces it. A .bbl with no
  # database on disk (arXiv-style) still seeds the build.
  def clean_build_regenerates_bbl?(root_bbl)
    @options[:clean] && File.file?(root_bbl) && regenerable_bibliography?
  end

  # An empty .bbl, not a missing one: the engine would read the working-tree copy.
  def regenerate_bbl_from_scratch(junk_bbl)
    FileUtils.mkdir_p(@junk_dir)
    LeeniPlatform.atomic_write(junk_bbl, '')
  end

  def restore_root_bbl?(root_bbl, junk_bbl)
    @options[:trace] && !@options[:no_export] && File.exist?(junk_bbl) && !File.exist?(root_bbl) &&
      LaTeXUtils.bbl_has_entries?(junk_bbl)
  end

  # With --no-export the build directory is leeni's own and the working tree only an input:
  # a root .bbl (one shipped with the sources) seeds a build directory that has none, and
  # never replaces the bibliography a build made.
  def newer_root_bbl?(root_bbl, junk_bbl)
    return true unless File.exist?(junk_bbl)

    !@options[:no_export] && File.mtime(root_bbl) > File.mtime(junk_bbl)
  end

  def sync_bbl_to_root
    junk_bbl = File.join(@junk_dir, "#{@bfilename}.bbl")
    root_bbl = "#{@bfilename}.bbl"
    return unless File.exist?(junk_bbl) && LaTeXUtils.bbl_has_entries?(junk_bbl)

    update_target_file(junk_bbl, root_bbl)
  end

  def bibliography_inputs_stale?
    return true if @root_bbl_synced

    junk_bbl = File.join(@junk_dir, "#{@bfilename}.bbl")
    return true if LeeniBblProvenance.stale_verdict(@junk_dir, junk_bbl) == true

    root_bbl = "#{@bfilename}.bbl"
    return false if @options[:no_export] || !File.file?(root_bbl) || !LaTeXUtils.bbl_has_entries?(root_bbl)
    return true unless File.file?(junk_bbl)

    File.mtime(root_bbl) > File.mtime(junk_bbl) && !FileUtils.identical?(root_bbl, junk_bbl)
  rescue SystemCallError
    false
  end

  def regenerable_bibliography?
    !bib_files_on_disk.empty? || !discover_bib_files.empty?
  end
end
