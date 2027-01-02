#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative 'test_env'
require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require_relative 'leeni_test_support'

# "Did you mean" for undefined keys: a wrong category prefix or separator is
# a cheaper mistake than a misspelt name.
class TestKeySuggester < LeeniTestBase
  S = LeeniKeySuggester
  LABELS = %w[thm:main_result lem:packing sec:intro eq:1 fig:a].freeze

  def test_wrong_prefix_or_separator_finds_the_label
    assert_equal ['thm:main_result'], S.suggest('lem:main_result', LABELS)
    assert_equal ['thm:main_result'], S.suggest('thm-main-result', LABELS)
    assert_equal ['thm:main_result'], S.suggest('lem_main-result', LABELS)
    assert_equal ['thm:main_result'], S.suggest('main_result', LABELS), 'a missing prefix'
  end

  def test_typos_in_the_name
    assert_equal ['lem:packing'], S.suggest('lem:pakcing', LABELS), 'a swap is one edit'
    assert_equal ['lem:packing'], S.suggest('lem:pacing', LABELS)
    assert_empty S.suggest('sec:intro2x', LABELS), 'two edits in a short name is another name'
    assert_empty S.suggest('eq:2', LABELS), 'short names allow no edit'
    assert_equal ['eq:1'], S.suggest('eqn:1', LABELS), 'but their prefix may differ'
  end

  def test_the_prefix_costs_less_than_an_edit_of_the_name
    assert_equal ['thm:packing'], S.suggest('lem:packing', %w[thm:packing lem:packings])
    assert_equal ['lem:packing'], S.suggest('lem:pakcing', %w[thm:pakcing_x lem:packing]),
                 'a wrong prefix plus an edit loses to the edit alone'
  end

  def test_ties_are_all_named_and_capped
    assert_equal %w[claim:x_y cor:x_y lem:x_y], S.suggest('prop:x_y', %w[thm:x_y lem:x_y cor:x_y claim:x_y])
    assert_empty S.suggest('zzz', LABELS)
    assert_empty S.suggest('thm:main_result', LABELS), 'a defined key suggests nothing'
  end

  def test_case_and_citation_keys
    assert_equal ['HarPeled11'], S.suggest('harpeled11', %w[HarPeled11 knuth84])
    assert_equal ['knuth84'], S.suggest('knuht84', %w[HarPeled11 knuth84])
  end

  def test_missing_files_suggest_project_files
    Dir.mktmpdir('leeni_file_suggest') do |dir|
      Dir.chdir(dir) do
        FileUtils.mkdir_p(%w[figs sections .git/objects])
        %w[figs/Packing.pdf figs/packing_old.png sections/intro.tex refs.bib notes.txt .git/objects/refs.bib].each do |f|
          File.write(f, '')
        end
        assert_equal ['figs/Packing.pdf'], S.suggest_file('fig/packing'), 'directory and case'
        assert_equal ['sections/intro.tex'], S.suggest_file('section/intro.tex')
        assert_equal ['refs.bib'], S.suggest_file('ref.bib'), 'a short name may take one edit'
        assert_equal ['figs/Packing.pdf'], S.suggest_file('figs/Packing.eps'), 'another extension'
        assert_empty S.suggest_file('figs/graph'), 'nothing near'
        assert_empty S.suggest_file('note'), 'only TeX-relevant files are candidates'
        hint = LaTeXErrorCatalog.file_not_found_hint('section/intro.tex')
        assert_equal "Did you mean 'sections/intro.tex'? File 'section/intro.tex' not found", hint
        assert_includes LaTeXErrorCatalog.file_not_found_hint('myheader.sty'), "File 'myheader.sty' not found"
        bib = LaTeXBibManager.allocate
        assert_equal " Did you mean 'refs.bib'?", bib.send(:missing_database_hint, "I couldn't open database file ref.bib")
        assert_equal " Did you mean 'refs.bib'?", bib.send(:missing_database_hint, "ERROR - Cannot find 'ref.bib'!")
      end
    end
  end

  MAIN = <<~'TEX'
    \documentclass{article}
    \newtheorem{theorem}{Theorem}
    \begin{document}
    \begin{theorem}\label{thm:main_result}A.\end{theorem}
    See \ref{lem:main_result} and \cite{knuht84}.
    \bibliographystyle{plain}
    \bibliography{refs}
    \end{document}
  TEX

  def test_build_output_suggests_the_defined_keys
    skip 'bibtex not installed' unless system('bibtex --version', out: File::NULL, err: File::NULL)
    Dir.mktmpdir('leeni_key_suggest') do |dir|
      FileUtils.mkdir_p(%w[cache paper].map { |d| File.join(dir, d) })
      saved = ENV.fetch('XDG_CACHE_HOME', nil)
      ENV['XDG_CACHE_HOME'] = File.join(dir, 'cache')
      Dir.chdir(File.join(dir, 'paper')) do
        File.write('main.tex', MAIN)
        File.write('refs.bib', "@book{knuth84, author={D. Knuth}, title={T}, year=1984, publisher={P}}\n@string{knuth = \"x\"}\n")
        out, err = capture_io { LatexBuilder.new('main.tex', engine: 'pdflatex', passes: 4, lock: false, force: true).run! }
        text = strip_ansi(out + err).gsub(/\s+/, ' ')
        assert_includes text, "undefined reference 'lem:main_result' (page 1); did you mean 'thm:main_result'?"
        assert_includes text, "undefined citation 'knuht84' (page 1); did you mean 'knuth84'?"
      end
    ensure
      saved ? ENV['XDG_CACHE_HOME'] = saved : ENV.delete('XDG_CACHE_HOME')
    end
  end

  def test_keyboard_edit_distance_limit_only_cuts_off_distances_beyond_it
    names = %w[includegraphics inclduegraphics inculdegraphcis toprule topruel botrule section scetion alpha alhpa ab ba]
    names.product(names, [0.85, 1.25, 2.7]) do |left, right, limit|
      exact = LaTeXUtils.keyboard_edit_distance(left, right)
      limited = LaTeXUtils.keyboard_edit_distance(left, right, limit: limit)
      if exact <= limit
        assert_equal exact, limited, "#{left} / #{right}"
      else
        assert_operator limited, :>, limit, "#{left} / #{right}"
      end
    end
  end

  # A broken preamble repeats the same undefined command in hundreds of errors:
  # scoring it against every known command each time took most of a minute.
  def test_repeated_undefined_command_is_scored_once
    calls = 0
    score = LaTeXErrorCatalog.method(:score_command_candidates).unbind.bind(LaTeXErrorCatalog)
    counting = lambda do |*args|
      calls += 1
      score.call(*args)
    end
    LaTeXErrorCatalog.stub(:score_command_candidates, counting) do
      hints = Array.new(50) { LaTeXErrorCatalog.find_closest_command('RepeatdMacro', ['RepeatedMacro']) }
      assert_equal ['RepeatedMacro'], hints.uniq
      assert_nil LaTeXErrorCatalog.find_closest_command('RepeatdMacro', [])
    end
    assert_equal 2, calls
  end

  def test_undefined_command_is_searched_only_when_its_hint_is_read
    calls = 0
    suggest = lambda do |*_args, **_opts|
      calls += 1
      'a hint'
    end
    block = ['./main.tex:4: Undefined control sequence.', 'l.4 \\sectoin']
    LaTeXErrorCatalog.stub(:suggest_command, suggest) do
      found = LaTeXErrorCatalog.classify(block.join("\n"), block)
      annotated = found.merge(note: 'n')
      assert_equal 0, calls
      assert_equal 'a hint', found[:hint]
      assert_equal 'a hint', found[:hint]
      assert_equal 1, calls
      assert_equal 'a hint', annotated[:hint]
      assert_nil found[:no_such_field]
    end
  end

  def test_error_catalog_fuzz_regressions
    assert_equal [], LaTeXErrorCatalog.parse_env_tags('x \\\\[2ex]')
    assert_equal [], LaTeXErrorCatalog.parse_env_tags('\\\\begin{center}')
    assert_equal 4, LaTeXErrorCatalog.cs_index('a \\\\\\foo', '\\foo')
    assert_equal [], S.suggest_file("foo\0.tex")
    assert_nil LaTeXErrorCatalog.classify("\xFF".dup.force_encoding('UTF-8'))
    assert_equal 4, LaTeXErrorCatalog.classify("File `x opened on line 7 (col 2).tex' not found.", [], line: 4)[:root_line]

    Dir.mktmpdir('leeni_errcat_reg') do |dir|
      file = File.join(dir, 'doc.tex')
      File.write(file, "text % & \\foo\n\\alpha\n")
      assert_nil LaTeXErrorCatalog.extract_misplaced_tab_col(file, 1)
      assert_nil LaTeXErrorCatalog.extract_token_col(file, 1, '\\foo')

      long_dollars = File.join(dir, 'dollars.tex')
      File.write(long_dollars, "#{'$a' * 4001}\n")
      t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      LaTeXErrorCatalog.detect_missing_dollar(long_dollars, 1)
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0, :<, 1.0
    end
  end
end
