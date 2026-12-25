# frozen_string_literal: true

require_relative 'test_env'
require_relative 'leeni_test_support'

# Hints on overfull lines: XeLaTeX has no font expansion where LuaLaTeX has,
# and biblatex sets the bibliography without extra stretch.
class TestBoxAdvice < LeeniTestBase
  XETEX = "(/t/tex/latex/microtype/microtype-xetex.def)\n"
  LUATEX = "(/t/tex/latex/microtype/microtype-luatex.def)\n"
  BIBLATEX = "(/t/tex/latex/biblatex/biblatex.sty)\n"
  STRETCH = '\\AtBeginBibliography{\\emergencystretch=3em}'

  def box(file, line, severity: 27.3, bib_key: nil, tier: 'alerts', where: 'in paragraph at lines 9--9')
    { type: 'Overfull \\hbox', file: file, line: line, severity: severity, bib_key: bib_key, tier: tier,
      text: "#{severity}pt too wide", raw_text: "Overfull \\hbox (#{severity}pt too wide) #{where}" }
  end

  def advise(items, content, source: "\\usepackage{biblatex}\n", options: {})
    Dir.mktmpdir('box_advice') do |dir|
      Dir.chdir(dir) do
        File.write('p.tex', source)
        builder = LatexBuilder.new('p.tex', { color: false }.merge(options))
        builder.diagnostics.send(:advise_overfull_lines!, items, content)
        yield builder if block_given?
      end
    end
    items.map { |item| item.dig(:catalog, :hint) }
  end

  def test_bib_line_under_xelatex_names_the_engine_difference_and_the_fix
    hint, = advise([box('refs.bib', 3, bib_key: 'a')], XETEX + BIBLATEX)
    assert_includes hint, 'XeLaTeX and LuaLaTeX break lines differently'
    assert_includes hint, STRETCH
  end

  def test_other_engines_get_only_the_fix
    [LUATEX, ''].each do |engine|
      hint, = advise([box('refs.bib', 3, bib_key: 'a')], engine + BIBLATEX)
      refute_includes hint, 'XeLaTeX'
      assert_includes hint, STRETCH
    end
  end

  # BibTeX's thebibliography is already \sloppy, and a stretch already set did not help.
  def test_the_fix_is_not_suggested_where_it_cannot_help
    hint, = advise([box('refs.bib', 3, bib_key: 'a')], XETEX)
    refute_includes hint, 'emergencystretch'
    hint, = advise([box('refs.bib', 3, bib_key: 'a')], XETEX + BIBLATEX, source: "#{STRETCH}\n")
    assert_includes hint, 'LuaLaTeX'
    refute_includes hint, 'emergencystretch'
    hint, = advise([box('refs.bib', 3, bib_key: 'a')], XETEX + BIBLATEX, source: "% #{STRETCH}\n")
    refute_nil hint
  end

  def test_one_box_carries_the_hint
    items = [box('a.tex', 1, tier: 'warnings', severity: 5.0), box('b.tex', 9), box('b.tex', 2)]
    advise(items, XETEX)
    assert_equal([items[2]], items.select { |item| item[:catalog] })
    items = [box('a.tex', 1), box('refs.bib', 9, bib_key: 'b', tier: 'warnings')]
    hints = advise(items, XETEX + BIBLATEX)
    assert_nil hints[0]
    assert_includes hints[1], STRETCH
  end

  def test_boxes_that_are_not_line_breaks_get_no_hint
    items = [box('a.tex', 1, where: 'detected at line 1'), box('a.tex', 2, where: 'in alignment at lines 1--2'),
             box('a.tex', 3, severity: 355.0)]
    assert_equal [nil, nil, nil], advise(items, XETEX + BIBLATEX)
    assert_equal [nil], advise([box('a.tex', 1)], LUATEX + BIBLATEX)
  end

  def test_the_terminal_report_shows_the_hint_but_emacs_mode_does_not
    item = box('refs.bib', 3, bib_key: 'a').merge(line_str: '3')
    advise([item], XETEX + BIBLATEX) do |builder|
      assert_match(/^ +▸ Hint: XeLaTeX and LuaLaTeX/, builder.diagnostics.send(:render_diagnostic_item, item, width: 1))
    end
    advise([item], XETEX + BIBLATEX, options: { emacs: true }) do |builder|
      refute_includes builder.diagnostics.send(:render_diagnostic_item, item, width: 1), 'Hint'
    end
  end

  # The real thing: an unbreakable word at the end of a biblatex entry.
  def test_real_builds_report_the_hint_and_the_fix_works
    skip 'xelatex or biber not installed' unless %w[xelatex biber].all? { |c| LaTeXUtils.command_available?(c) }

    report = build_entry('')
    assert_match(/refs\.bib \(1 alert\).*too wide \[bib entry k\]\n +▸ Hint: XeLaTeX and LuaLaTeX/m, report)
    assert_includes report, STRETCH
    refute_match(/too wide|Hint/, build_entry(STRETCH))
  end

  private

  def build_entry(stretch)
    Dir.mktmpdir('box_advice_build') do |dir|
      File.write(File.join(dir, 'refs.bib'), <<~BIB)
        @misc{k, author={A. Author}, year=2025, note={arXiv:2505.15636},
          title={Distance Adaptive Beam Search for Provably Accurate Graph Neighbor Search}}
      BIB
      File.write(File.join(dir, 'p.tex'), <<~TEX)
        \\documentclass{article}\\usepackage[textwidth=230pt]{geometry}\\usepackage{microtype}
        \\usepackage[backend=biber]{biblatex}\\addbibresource{refs.bib}
        #{stretch}
        \\begin{document}\\cite{k}\\printbibliography\\end{document}
      TEX
      out, status = Open3.capture2e(BIN, '--no-color', '-e', 'xelatex', 'p.tex', chdir: dir)
      assert status.success?, out
      strip_ansi(out)
    end
  end
end
