#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative 'test_env'
require 'minitest/autorun'
require 'tmpdir'

require_relative '../lib/leeni/utils'
require_relative '../lib/leeni/brace_checker'
require_relative '../lib/leeni/final_checks'

# The brace checker runs on every failed build and its findings are stamped
# index: -1000, which sorts them ahead of every real TeX error. A false positive
# here is therefore the first thing a user reads when something goes wrong, so
# these tests are mostly about valid LaTeX it must stay silent on.
class TestBraceChecker < Minitest::Test
  def check(source)
    Dir.mktmpdir('leeni_brace_test') do |dir|
      path = File.join(dir, 'doc.tex')
      File.write(path, source)
      LaTeXBraceChecker.check_file(path)
    end
  end

  def assert_silent(source, label)
    errors = check(source)
    assert_empty errors.map { |e| e[:text] }, "false positive on #{label}"
  end

  def test_macro_definitions_containing_environments_are_not_flagged
    {
      'newenvironment' => "\\newenvironment{note}{\\begin{quote}\\itshape}{\\end{quote}}\n",
      'renewenvironment' => "\\renewenvironment{abstract}{\\begin{center}}{\\end{center}}\n",
      'newcommand wrapping begin' => "\\newcommand{\\startbox}{\\begin{center}}\n",
      'def wrapping end' => "\\def\\stopbox{\\end{center}}\n",
      'providecommand' => "\\providecommand{\\x}{\\begin{itemize}}\n",
      'DeclareRobustCommand' => "\\DeclareRobustCommand{\\y}{\\begin{tabular}{ll}}\n"
    }.each { |label, src| assert_silent(src, label) }
  end

  def test_full_preamble_with_newenvironment_is_clean
    source = <<~TEX
      \\documentclass{article}
      \\newenvironment{note}{\\begin{quote}\\itshape}{\\end{quote}}
      \\begin{document}
      \\begin{note}Hello\\end{note}
      \\end{document}
    TEX

    assert_silent(source, 'a document whose preamble defines an environment')
  end

  def test_genuine_unclosed_brace_is_still_reported
    source = <<~TEX
      \\documentclass{article}
      \\begin{document}
      \\begin{theorem}
      \\frac{Y_{i-1}{2}.
      \\end{theorem}
      \\end{document}
    TEX

    errors = check(source)
    refute_empty errors, 'the checker stopped reporting a real unclosed brace'
    assert_match(/Unclosed open brace/, errors.first[:text])
  end

  def test_genuine_extra_closing_brace_is_still_reported
    errors = check("\\documentclass{article}\n\\begin{document}\nx}y\n\\end{document}\n")
    refute_empty errors, 'the checker stopped reporting a real extra closing brace'
    assert_match(/Extra closing brace/, errors.first[:text])
  end

  def test_inline_verbatim_with_any_delimiter_is_not_flagged
    {
      'equals delimiter' => "\\verb=x{y=\n",
      'colon delimiter' => "\\verb:a{b:\n",
      'dash delimiter' => "\\verb-a{b-\n",
      'starred verb' => "\\verb*|a{b|\n",
      'starred verb, equals' => "\\verb*=a{b=\n",
      'lstinline' => "\\lstinline!x{y!\n",
      'lstinline with options' => "\\lstinline[language=C]!x{y!\n",
      'mintinline' => "\\mintinline{c}|x| and \\verb+z{+\n",
      'pipe delimiter (previously ok)' => "\\verb|x{y|\n",
      'plus delimiter (previously ok)' => "\\verb+x{y+\n"
    }.each { |label, src| assert_silent(src, label) }
  end

  def test_percent_inside_url_like_macros_is_not_a_comment
    {
      'url with percent escape' => "\\url{http://x.org/a%7Eb}\n",
      'path with percent' => "\\path{/tmp/a%20b}\n",
      'nolinkurl' => "\\nolinkurl{http://x.org/%7Ejoe}\n",
      'href first argument' => "\\href{http://x.org/a%7Eb}{the link}\n"
    }.each { |label, src| assert_silent(src, label) }
  end

  def test_real_comment_still_ends_the_line
    assert_silent("x % an unbalanced { in a comment\n", 'a brace inside a real comment')
  end

  def test_verbatim_environments_with_braces_are_ignored
    %w[verbatim lstlisting minted filecontents].each do |env|
      src = <<~TEX
        \\documentclass{article}
        \\begin{document}
        \\begin{#{env}}
        def unclosed_brace {
          x = y[0];
        \\end{#{env}}
        \\end{document}
      TEX
      assert_silent(src, "verbatim environment #{env} with unbalanced brace")
    end
  end

  def test_environment_nested_in_braces_does_not_flag_outer_braces
    source = <<~TEX
      \\documentclass{article}
      \\begin{document}
      \\centerline{%
        \\begin{minipage}{0.9\\linewidth}
          Some text inside minipage.
        \\end{minipage}
      }
      \\end{document}
    TEX
    assert_silent(source, 'an environment enclosed inside braces')
  end

  def test_macro_wrapped_begin_and_end_environments_are_not_flagged
    source = <<~TEX
      \\documentclass{article}
      \\newcommand{\\NotCCCMode}[1]{#1}%
      \\begin{document}
      \\NotCCCMode{%
        \\begin{table}[p]%
      }%
      Table content
      \\NotCCCMode{%
        \\end{table}
      }
      \\end{document}
    TEX
    assert_silent(source, 'macros wrapping begin and end environment tokens')
  end

  def test_brace_checker_error_format_is_auctex_compatible
    source = <<~TEX
      \\documentclass{article}
      \\begin{document}
      \\begin{theorem}
      \\frac{Y_{i-1}{2}.
      \\end{theorem}
      \\end{document}
    TEX
    errors = check(source)
    refute_empty errors
    text = errors.first[:text]

    # AUCTeX matches: ^! (.*) followed by ^l.<line> <snippet>
    assert_match(/\A! \[leeni\] /, text, 'must start with ! [leeni] for AUCTeX error matching and attribution')
    assert_match(/^l\.\d+ /, text, 'must include standard TeX l.<line> line for AUCTeX navigation')
  end

  # A trailing comment must be ignored even though the line ends with a newline
  # (an end-of-string anchor misses it everywhere except the last line).
  def test_commented_out_label_is_not_an_inverted_label
    source = "\\begin{figure}\n% \\label{old}\n\\caption{c}\n\\label{a}\n\\end{figure}\n"
    assert_empty LaTeXBraceChecker.scan_inverted_labels('doc.tex', source)
  end

  def test_trailing_comment_label_is_not_an_inverted_label
    source = "\\begin{figure}\n\\includegraphics{x} % \\label{old}\n\\caption{c}\n\\label{a}\n\\end{figure}\n"
    assert_empty LaTeXBraceChecker.scan_inverted_labels('doc.tex', source)
  end

  # A \label on an \item of a list inside a figure names the item, not the
  # figure (36_frechet: an algorithm written as an enumerate in a minipage).
  def test_label_on_list_item_in_figure_is_not_an_inverted_label
    source = "\\begin{figure}\n\\begin{minipage}{1in}\n\\begin{compactenumA}\n" \
             "\\item\n\\label{step_a}\nx\n\\end{compactenumA}\n\\end{minipage}\n" \
             "\\begin{equation}\nx\\label{eq:a}\n\\end{equation}\n\\caption{c}\n\\label{f}\n\\end{figure}\n"
    assert_empty LaTeXBraceChecker.scan_inverted_labels('doc.tex', source)
  end

  def test_label_in_layout_env_before_caption_is_still_reported
    source = "\\begin{figure}\n\\begin{center}\n\\label{a}\n\\end{center}\n\\caption{c}\n\\end{figure}\n"
    assert_equal 1, LaTeXBraceChecker.scan_inverted_labels('doc.tex', source).size
  end

  def test_real_inverted_label_is_still_reported
    source = "\\begin{figure}\n\\label{a}\n\\caption{c}\n\\end{figure}\n"
    assert_equal 1, LaTeXBraceChecker.scan_inverted_labels('doc.tex', source).size
  end

  def test_invisible_characters_are_reported_with_column_and_capped
    Dir.mktmpdir('leeni_invisible') do |dir|
      path = File.join(dir, 'doc.tex')
      File.write(path, "Plain line.\nA\u200Bzero width and a\u00A0nbsp. % \u200B in a comment\n")
      items = LaTeXBraceChecker.check_invisible_characters(path)
      assert_equal([[2, 2, 'zero-width space U+200B'], [2, 19, 'non-breaking space U+00A0']],
                   items.map { |i| [i[:line], i[:col], i[:text][/\((.+?)\)/, 1]] })
      assert(items.all? { |i| i[:alert_type] == :invisible_character })

      File.write(path, Array.new(9) { "x\u200By" }.join("\n"))
      capped = LaTeXBraceChecker.check_invisible_characters(path)
      assert_equal 6, capped.size
      assert_includes capped.last[:text], '4 more invisible characters'
    end
  end

  def test_same_line_verbatim_display_math_triple_backslash_and_inline_code
    source = <<~'TEX'
      \begin{verbatim} { unmatched \end{verbatim}
      \begin{Verbatim} { also unmatched \end{Verbatim}
      \begin{luacode*} local t = { \end{luacode*}
      \mintinline{c++}|{a| and \lstinline{x}
      \\\begin{quote} ok \\\end{quote}
      \[ \frac{a}{b \]
    TEX
    errors = LaTeXBraceChecker.new('doc.tex', source).scan
    assert_equal 1, errors.size
    assert_includes errors.first[:text], "inside environment '\\['"
    assert_includes errors.first[:text], 'ended at line 6'
  end

  def test_empty_citations_and_final_checks_ignore_verbatim_blocks
    Dir.mktmpdir('leeni_verb_skip') do |dir|
      path = File.join(dir, 'doc.tex')
      File.write(path, <<~'TEX')
        \begin{verbatim}
        \cite{}[note]
        \usepackage{todonotes}
        \end{verbatim}
      TEX
      assert_empty LaTeXBraceChecker.check_empty_citations(path)
      assert_empty LaTeXFinalChecks.scan(path)
    end
  end

  def test_pilot2_brace_checker_regressions
    Dir.mktmpdir('leeni_pilot2') do |dir|
      write_and_check = lambda do |name, text, method = :check_file|
        p = File.join(dir, "#{name}.tex")
        File.write(p, text)
        LaTeXBraceChecker.public_send(method, p)
      end

      # alltt retains normal brace semantics
      assert_equal 1, write_and_check.call('alltt', "\\begin{alltt}\n{\n\\end{alltt}\n").size
      # % \catcode in a comment must not disable brace checking
      assert_equal 1, write_and_check.call('catcode', "% \\catcode`\\{=12\n{\n").size
      # Nested/escaped braces with % inside \url / \href
      assert_empty write_and_check.call('url1', "\\url{http://x/{a%20b}}\n")
      assert_empty write_and_check.call('url2', "\\href{http://x/\\{a%20b\\}}{text}\n")
      # \captionof marks a float captioned
      assert_empty write_and_check.call('capof', "\\begin{figure}\n\\captionof{figure}{X}\n\\label{x}\n\\end{figure}\n",
                                        :check_inverted_labels)
      # Double-backslash and inline \verb/\lstinline must not trigger false positives
      assert_empty write_and_check.call('dbs_cite', "text \\\\cite{}\n", :check_empty_citations)
      assert_empty write_and_check.call('verb_cite', "\\verb|\\cite{}|\n\\lstinline|\\cite{}|\n", :check_empty_citations)
      assert_empty write_and_check.call('dbs_fig', "text\n\\\\begin{figure}\n\\label{x}\n", :check_inverted_labels)
      assert_empty write_and_check.call('verb_fig', "\\verb|\\begin{figure}|\n\\label{x}\n", :check_inverted_labels)
      # % inside \verb must not hide following empty citations or invisible chars
      assert_equal 1, write_and_check.call('verb_pct_cite', "\\verb|%| \\cite{}\n", :check_empty_citations).size
      assert_equal 1, write_and_check.call('verb_pct_nbsp', "\\verb|%| \u00A0\n", :check_invisible_characters).size
      # Space between cite command and brace
      assert_equal 1, write_and_check.call('cite_sp1', "\\cite {}\n", :check_empty_citations).size
      assert_equal 1, write_and_check.call('cite_sp2', "\\cite [x]{}\n", :check_empty_citations).size
      # alignat* and eqnarray* unnumbered math envs
      assert_equal 1, write_and_check.call('alignat', "\\begin{alignat*}{2}\n\\label{e}\nx\n\\end{alignat*}\n", :check_inverted_labels).size
      assert_equal 1, write_and_check.call('eqnarray', "\\begin{eqnarray*}\n\\label{e}\nx\n\\end{eqnarray*}\n", :check_inverted_labels).size
    end
  end

  def test_fuzz3_brace_checker_regressions
    # Digit delimiters, nested braces in lstinline/mintinline, whitespace before url brace
    assert_empty LaTeXBraceChecker.new('doc.tex', "\\verb1{x1\n\\lstinline1{{{1\n").scan
    assert_empty LaTeXBraceChecker.new('doc.tex', "\\lstinline{foo{bar}%baz}\n\\mintinline{cpp}{int a[] = {1}; x % y}\n").scan
    assert_empty LaTeXBraceChecker.new('doc.tex', "\\url {http://a/%20b}\n\\href {http://a/%20b}{x}\n").scan
    # Trailing comment containing \newcommand must not skip verbatim entry
    assert_empty LaTeXBraceChecker.new('doc.tex', "\\begin{verbatim} % \\newcommand\n{\n\\end{verbatim}\n").scan
    # Error cap and snippet truncation prevent quadratic memory
    many = LaTeXBraceChecker.new('doc.tex', "#{'{' * 5000}\n").scan
    assert_equal LaTeXBraceChecker::MAX_BRACE_ERRORS, many.size
    assert_operator many.first[:err_block].join.length, :<, 400
    # Nil/NUL path guards and invalid UTF-8 scrubbing
    assert_empty LaTeXBraceChecker.check_file(nil)
    assert_empty LaTeXBraceChecker.check_file("bad\0path")
    assert_empty LaTeXBraceChecker.new('doc.tex', "a\xFFb\n".dup.force_encoding('UTF-8')).scan

    Dir.mktmpdir('leeni_url_mask') do |dir|
      p = File.join(dir, 'u.tex')
      File.write(p, "\\url{http://a/%20b} \\cite{}\n")
      assert_equal 1, LaTeXBraceChecker.check_empty_citations(p).size
    end
  end
end
