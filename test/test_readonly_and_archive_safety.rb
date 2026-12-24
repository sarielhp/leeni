#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative 'test_env'
require_relative 'leeni_test_support'
require 'fileutils'
require 'tmpdir'

# Regression tests for Commit 5: --no-export / --dry-run read-only invariants,
# symlink-safe figure archiving, make_indep, clean_directory, bib_fix, bib_extractor,
# and .gitignore helpers.
class TestReadonlyAndArchiveSafety < LeeniTestBase
  def setup
    super
    @dir = Dir.mktmpdir('leeni-ro-')
    @outside = Dir.mktmpdir('leeni-ro-out-')
    @secret = File.join(@outside, 'secret.txt')
    File.write(@secret, "KEEP-ME\n")
  end

  def teardown
    FileUtils.rm_rf(@dir) if @dir
    FileUtils.rm_rf(@outside) if @outside
    super
  end

  def test_no_export_keeps_working_tree_free_of_bbl_backups
    Dir.chdir(@dir) do
      File.write('paper.tex', "\\documentclass{article}\\begin{document}x\\end{document}\n")
      builder = legacy_builder('paper.tex', { engine: 'pdflatex', no_export: true })
      junk = builder.instance_variable_get(:@junk_dir)
      FileUtils.mkdir_p(junk)
      junk_bbl = File.join(junk, 'paper.bbl')
      File.write(junk_bbl, "\\begin{thebibliography}{1}\n\\bibitem{a} A.\n\\end{thebibliography}\n")

      mgr = builder.send(:bib_manager)
      mgr.send(:preserve_bibliography_backup, junk_bbl, 'paper.bbl')
      refute File.exist?('paper.bbl.bak')
      assert File.file?(File.join(junk, 'paper.bbl.bak'))

      FileUtils.rm_f(junk_bbl)
      mgr.send(:restore_bibliography, junk_bbl, junk_bbl)
      assert File.file?(junk_bbl)
      assert_includes File.read(junk_bbl), '\\bibitem{a}'
    end
  end

  def test_relatex_synctex_excludes_dry_run_figs_archive_and_gitignore
    %i[dry_run figs_archive_unused gitignore_init].each do |flag|
      assert_includes LeeniRelatexSynctex::EXCLUDING_OPTIONS, flag
      refute LeeniRelatexSynctex.wanted?({ relatex_synctex: true, flag => true }, 'lualatex')
    end
  end

  def test_figs_archive_preserves_symlinked_figures_and_refuses_symlink_archive
    Dir.chdir(@dir) do
      File.write('paper.tex', "\\documentclass{article}\\begin{document}x\\end{document}\n")
      ext_figs = File.join(@outside, 'shared_figs')
      FileUtils.mkdir_p(ext_figs)
      File.write(File.join(ext_figs, 'shared.pdf'), '%PDF-1.4')
      File.write(File.join(@outside, 'ext.pdf'), '%PDF-1.4')

      FileUtils.mkdir_p('figs')
      File.symlink(File.join(@outside, 'ext.pdf'), 'figs/link.pdf')
      File.symlink(ext_figs, 'figs/shared')
      File.write('figs/unused.pdf', '%PDF-1.4')

      builder = legacy_builder('paper.tex', { engine: 'pdflatex' })
      junk = builder.instance_variable_get(:@junk_dir)
      FileUtils.mkdir_p(junk)
      File.write(File.join(junk, 'paper.fls'), "INPUT ./figs/link.pdf\nINPUT ./figs/shared/shared.pdf\n")

      archiver = LeeniFigsArchive.new(builder)
      out, = capture_io { assert archiver.run! }
      assert_includes out, 'unused.pdf'
      assert File.symlink?('figs/link.pdf')
      assert File.symlink?('figs/shared')
      refute File.exist?('figs/unused.pdf')
      assert File.file?('archive/figs/unused.pdf')

      FileUtils.rm_rf('archive')
      File.symlink(@outside, 'archive')
      _, err = capture_io { refute archiver.run! }
      assert_includes err, 'symbolic link'
    end
  end

  def test_make_indep_refuses_symlinked_parent_and_symlink_archive
    Dir.chdir(@dir) do
      File.write('paper.tex', "\\documentclass{article}\\begin{document}x\\end{document}\n")
      File.symlink(@outside, 'linked_dir')
      builder = legacy_builder('paper.tex', { engine: 'pdflatex' })
      indep = LatexIndependizer.new(builder)
      plan = LatexIndependizer::Plan.new({}, { 'linked_dir/sub.tex' => "x\n" })
      _, err = capture_io { refute indep.send(:no_linked_targets?, plan) }
      assert_includes err, 'linked_dir/sub.tex'

      File.symlink(@outside, 'archive')
      ok_plan = LatexIndependizer::Plan.new({}, { 'paper.tex' => "x\n" })
      _, err2 = capture_io { refute indep.send(:no_linked_targets?, ok_plan) }
      assert_includes err2, 'archive/'
    end
  end

  def test_clean_directory_skips_nested_junk_under_symlinked_figs
    Dir.chdir(@dir) do
      ext_figs = File.join(@outside, 'figs')
      ext_junk = File.join(ext_figs, 'junk')
      FileUtils.mkdir_p(ext_junk)
      keep = File.join(ext_junk, 'precious.txt')
      File.write(keep, 'do-not-delete')
      File.symlink(ext_figs, 'figs')

      LaTeXUtils.clean_directory('.', false)
      assert File.file?(keep), 'clean_directory must not traverse symlinked figs/ to delete figs/junk'
    end
  end

  def test_gitignore_bib_extractor_and_bib_fix_refuse_symlinks
    Dir.chdir(@dir) do
      File.symlink(@secret, '.gitignore')
      _, err = capture_io { LeeniArchiveDir.keep_out_of_git }
      assert_includes err, 'symbolic link'
      assert_raises(Errno::ELOOP) { LaTeXConfig.init_gitignore!('.') }
      assert_equal "KEEP-ME\n", File.read(@secret)

      File.write('paper.tex', "\\documentclass{article}\\begin{document}x\\end{document}\n")
      File.symlink(@secret, 'paper.bib')
      builder = legacy_builder('paper.tex', { engine: 'pdflatex' })
      extractor = LaTeXBibExtractor.new(builder)
      _, ext_err = capture_io { refute extractor.send(:validate_target_safety!, File.expand_path('paper.bib')) }
      assert_includes ext_err, 'symlink'

      fixer = LatexBibFix.new('paper.tex', {})
      fixer.instance_variable_set(:@target_file, 'paper.bib')
      bib = Bibkit::BibFile.new("@article{k, author = {A}}\n")
      plan = Bibkit::Fixer.new([], Bibkit::Collection.new([[bib, true]])).plan(missing_keys: ['k'], undefined_macros: [])
      _, fix_err = capture_io { refute fixer.send(:apply, plan) }
      assert_includes fix_err, 'symbolic link'
      assert_equal "KEEP-ME\n", File.read(@secret)
    end
  end
end
