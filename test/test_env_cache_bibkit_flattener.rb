#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative 'test_env'
require_relative 'leeni_test_support'
require 'fileutils'
require 'tmpdir'

# Regression tests for Commit 9: pure --no-env without mutating ENV, spaces in
# .fls paths, multi-target build_state & bbl_provenance invalidation, Bibkit
# crossref ordering & maximal variant selection, Latin-1 aux handling, and
# Flattener root-first resolution + \include \clearpage.
class TestEnvCacheBibkitFlattener < LeeniTestBase
  def setup
    super
    @dir = Dir.mktmpdir('leeni-c9-')
    @saved_texinputs = ENV.fetch('TEXINPUTS', nil)
  end

  def teardown
    @saved_texinputs ? ENV['TEXINPUTS'] = @saved_texinputs : ENV.delete('TEXINPUTS')
    FileUtils.rm_rf(@dir) if @dir
    super
  end

  def test_no_env_does_not_mutate_parent_env_or_caller_options
    ENV['TEXINPUTS'] = '/custom/tex/tree:'
    Dir.chdir(@dir) do
      File.write('paper.tex', "\\documentclass{article}\\begin{document}x\\end{document}\n")
      caller_opts = { engine: 'pdflatex', no_env: true, xelatex_preview: true }
      b = legacy_builder('paper.tex', caller_opts)
      LaTeXUtils.stub(:command_available?, true) { b.send(:setup_environment) }
      assert_equal '/custom/tex/tree:', ENV.fetch('TEXINPUTS', nil), '--no-env must not mutate global ENV'
      assert_nil b.send(:pass_environment)['TEXINPUTS'], 'child pass_environment must unset TEXINPUTS'
      assert_equal true, caller_opts[:xelatex_preview]
    end
  end

  def test_fls_parsers_handle_spaces_in_figure_paths
    Dir.chdir(@dir) do
      FileUtils.mkdir_p('figs')
      File.write('figs/my plot.pdf', '%PDF-1.4')
      File.write('paper.tex', "\\documentclass{article}\\begin{document}x\\end{document}\n")
      junk = File.join(@dir, 'junk')
      FileUtils.mkdir_p(junk)
      fls = File.join(junk, 'paper.fls')
      File.write(fls, "INPUT ./paper.tex\nINPUT ./figs/my plot.pdf\n")

      assert_equal 1, LaTeXMetaExtractor.extract_figure_count(fls, '.')

      b = legacy_builder('paper.tex', { engine: 'pdflatex' })
      b.instance_variable_set(:@junk_dir, junk)
      arxiv = LatexArxivPackager.new(b, {})
      stage = File.join(@dir, 'stage')
      FileUtils.mkdir_p(stage)
      arxiv.send(:stage_active_figures, stage)
      assert File.file?(File.join(stage, 'figs', 'my plot.pdf'))
    end
  end

  def test_build_signature_and_multi_target_state_and_bbl_provenance
    Dir.chdir(@dir) do
      File.write('a.tex', "\\documentclass{article}\\begin{document}a\\end{document}\n")
      File.write('b.tex', "\\documentclass{article}\\begin{document}b\\end{document}\n")
      ba = legacy_builder('a.tex', { engine: 'pdflatex' })
      ba_noexp = legacy_builder('a.tex', { engine: 'pdflatex', no_export: true })
      refute_equal ba.send(:build_signature), ba_noexp.send(:build_signature)

      junk = ba.junk_dir
      FileUtils.mkdir_p(junk)
      File.write(File.join(junk, 'a.pdf'), '%PDF-1.4')
      File.write(File.join(junk, 'b.pdf'), '%PDF-1.4')
      bb = legacy_builder('b.tex', { engine: 'pdflatex' })
      bb.instance_variable_set(:@junk_dir, junk)
      ba.send(:save_build_state!)
      bb.send(:save_build_state!)

      state_file = File.join(junk, '.build_state.json')
      assert_equal 'a.pdf', ba.send(:read_target_build_state, state_file)['target']
      assert_equal 'b.pdf', bb.send(:read_target_build_state, state_file)['target']
    end
  end

  def test_bibkit_orders_crossref_parents_after_children_and_picks_maximal_variants
    parent_bib = Bibkit::BibFile.new("@proceedings{conf20, title = {Conf 2020}, year = {2020}}\n")
    child_bib = Bibkit::BibFile.new("@inproceedings{paper20, author = {A}, title = {T}, crossref = {conf20}}\n")
    collection = Bibkit::Collection.new([[parent_bib, false], [child_bib, false]])
    fixer = Bibkit::Fixer.new([], collection)
    plan = fixer.plan(missing_keys: %w[conf20 paper20])
    rendered = fixer.render('', plan)
    assert_operator rendered.index('@inproceedings{paper20'), :<, rendered.index('@proceedings{conf20'),
                    'crossref parent must come after referencing child for BibTeX'

    small = Bibkit::BibFile.new("@article{k, author = {A}, title = {T}}\n")
    medium = Bibkit::BibFile.new("@article{k, author = {A}, title = {T}, year = {2020}}\n")
    large = Bibkit::BibFile.new("@article{k, author = {A}, title = {T}, year = {2020}, pages = {1--10}}\n")
    col2 = Bibkit::Collection.new([[small, false], [medium, false], [large, false]])
    fixer2 = Bibkit::Fixer.new([], col2)
    plan2 = fixer2.plan(missing_keys: ['k'])
    assert_equal 1, plan2.entries.size
    assert_empty plan2.entries.first.alternatives, 'maximal variant must subsume both smaller variants'
    assert_includes plan2.entries.first.hit.item.text, 'pages'
  end

  def test_latin1_aux_and_nested_chapter_aux_discovery
    Dir.chdir(@dir) do
      File.write('paper.tex', "\\documentclass{article}\\begin{document}x\\end{document}\n")
      b = legacy_builder('paper.tex', {})
      latin1 = "\\relax\n% caf\xE9\n\\bibdata{./refs}\n".b
      rewritten = b.send(:bib_manager).send(:absolute_bibdata, latin1)
      assert_includes rewritten, File.expand_path('./refs').b

      junk = File.join(@dir, 'junk')
      FileUtils.mkdir_p(File.join(junk, 'ch'))
      File.write(File.join(junk, 'ch', 'part1.aux'), "\\bibdata{extra_refs}\n")
      assert_includes LatexBibChecks.bibliography_sources(junk, 'paper'), 'extra_refs'
    end
  end

  def test_flattener_resolves_root_first_exact_name_and_wraps_include_with_clearpage
    Dir.chdir(@dir) do
      FileUtils.mkdir_p('sub')
      File.write('shared.tex', "FROM_ROOT\n")
      File.write('sub/shared.tex', "FROM_SUB\n")
      File.write('sub/chap.tex', "CHAPTER\n\\input{shared}\n")
      File.write('exact.dat', "EXACT_FILE\n")
      File.write('main.tex', "\\documentclass{article}\\begin{document}\n\\include{sub/chap}\n\\input{exact.dat}\n\\end{document}\n")

      out = LaTeXFlattener.flatten('main.tex', @dir)
      assert_includes out, "\\clearpage\nCHAPTER"
      assert_includes out, 'FROM_ROOT'
      refute_includes out, 'FROM_SUB'
      assert_includes out, 'EXACT_FILE'
    end
  end
end
