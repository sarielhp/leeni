#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative 'test_env'
require 'minitest/autorun'
require 'timeout'
require 'tmpdir'

require_relative '../lib/leeni/utils'
require_relative '../lib/leeni/arxiv_abstract'
require_relative '../lib/leeni/meta_extractor'

class TestArxivAbstract < Minitest::Test
  def test_extract_figure_count_deduplicates_and_includes_eps
    Dir.mktmpdir('fig-count-') do |dir|
      fls = File.join(dir, 'paper.fls')
      File.write(fls, <<~FLS)
        INPUT ./figs/a.pdf
        INPUT figs/a.pdf
        INPUT #{File.join(dir, 'figs', 'a.pdf')}
        INPUT ./figs/b.png
        INPUT ./figs/b.png
        INPUT ./figs/c.eps
        INPUT /usr/share/texlive/texmf-dist/tex/latex/sample.pdf
        INPUT ../outside.pdf
      FLS
      assert_equal 3, LaTeXMetaExtractor.extract_figure_count(fls, dir)
    end
  end

  def test_macro_expansion_handles_ann_graph_macros_and_xspace
    preamble = <<~'TEX'
      \renewcommand{\Re}{\mathbb{R}}
      \renewcommand{\P}{\mathsf{P}}
      \newcommand{\eps}{\varepsilon}
      \newcommand{\spread}{\Psi}
      \newcommand{\Term}[1]{\textrm{#1}}
      \newcommand{\DiskANN}{\Term{DiskANN}\xspace}
      \newcommand{\pth}[1]{\mleft(#1\mright)}
      \DeclareRobustCommand{\optarg}[2][k]{\ensuremath{#1+#2}}
      \DeclareMathOperator{\poly}{poly}
      \DeclareMathOperator*{\argmin}{arg\,min}
      \let\altEps\eps
    TEX
    raw = 'Given $\P \subset \Re^d$ with spread $\spread$, $\eps \in (0,1)$, $\altEps$, ' \
          '$\poly\pth{n}$, and $\argmin_{x}$. In contrast, \DiskANN, unlike \DiskANN on a line. ' \
          'We evaluate \optarg{1} and \optarg[m]{2}.'
    defs = LaTeXMetaExtractor.extract_macro_defs(preamble)
    formatted = LaTeXArxivAbstract.format_for_arxiv(raw, defs: defs)

    assert_equal Encoding::US_ASCII, formatted.encoding
    assert_includes formatted, '$\mathsf{P} \subset \mathbb{R}^d$'
    assert_includes formatted, '$\Psi$'
    assert_includes formatted, '$\varepsilon \in (0,1)$'
    assert_includes formatted, '$\varepsilon$'
    assert_includes formatted, '$\operatorname{poly}\left(n\right)$'
    assert_includes formatted, '$\operatorname*{arg\,min}_{x}$'
    assert_includes formatted, 'In contrast, DiskANN, unlike DiskANN on a line.'
    assert_includes formatted, 'We evaluate $k+1$ and $m+2$.'
    assert_empty LaTeXArxivAbstract.validate(formatted, raw_source: raw)
  end

  def test_control_word_arg_boundary_and_guards
    defs = LaTeXMetaExtractor.extract_macro_defs(<<~'TEX')
      \newcommand{\pref}[1]{\alpha#1}
      \newcommand{\loopA}{\loopB}
      \newcommand{\loopB}{\loopA}
      \newcommand{\blow}{\blow\blow}
      \def\weird#1,#2{#1-#2}
    TEX

    assert_equal '\alpha b', LaTeXArxivAbstract.expand_macros('\pref{b}', defs)
    assert_equal '\alpha1', LaTeXArxivAbstract.expand_macros('\pref{1}', defs)
    assert_equal '\weird{a,b}', LaTeXArxivAbstract.expand_macros('\weird{a,b}', defs)

    Timeout.timeout(1) do
      assert_equal '\loopA', LaTeXArxivAbstract.expand_macros('\loopA', defs)
      blown = LaTeXArxivAbstract.expand_macros('\blow', defs)
      assert_kind_of String, blown
    end
  end

  def test_delimiters_multiline_math_escaped_dollar_and_mathjax_normalization
    raw = <<~'TEX'
      Cost is \$5. Inline \(a +
      b\), display \[c = \mleft(d\mright)\], double $$e = \bm{v}$$,
      and \begin{equation*}f = \textcolor{red}{\textrm{foo}}\end{equation*}.
      Text with \ensuremath{\mmiddle|\, x} and \href{https://example.com}{a link} and \textbf{bold}.
    TEX

    formatted = LaTeXArxivAbstract.format_for_arxiv(raw)
    assert_includes formatted, 'Cost is \$5.'
    assert_includes formatted, '$a + b$'
    assert_includes formatted, '$c = \left(d\right)$'
    assert_includes formatted, '$e = \boldsymbol{v}$'
    assert_includes formatted, '$f = \text{foo}$'
    assert_includes formatted, '$\middle|\, x$'
    assert_includes formatted, 'a link and bold.'
    refute_includes formatted, '\mleft'
    refute_includes formatted, '\bm'
    refute_includes formatted, '\href'
    refute_includes formatted, '\ensuremath'
  end

  def test_unclosed_dollar_does_not_swallow_next_paragraph
    raw = "First paragraph with $x.\n\nSecond paragraph with \\textbf{bold}."
    formatted = LaTeXArxivAbstract.format_for_arxiv(raw)
    assert_equal "First paragraph with $x.\n Second paragraph with bold.", formatted
    warnings = LaTeXArxivAbstract.validate(formatted)
    assert(warnings.any? { |w| w.include?('unbalanced "$" math delimiters') })
  end

  def test_validator_reports_length_refs_braces_and_unsupported_macros
    long_text = 'a' * 1921
    assert(LaTeXArxivAbstract.validate(long_text).any? { |w| w.include?('1921 characters') })

    ref_warnings = LaTeXArxivAbstract.validate('Text.', raw_source: 'See \cite{foo} and \ref{bar}. % \cite{ignored}')
    assert(ref_warnings.any? { |w| w.include?('\cite') && w.include?('\ref') && !w.include?('ignored') })

    brace_warnings = LaTeXArxivAbstract.validate('Bad $\frac{a{b}$.')
    assert(brace_warnings.any? { |w| w.include?('unbalanced braces') })

    macro_warnings = LaTeXArxivAbstract.validate('Uses $\myweirdmacro{x}$ and $\alpha$.')
    assert(macro_warnings.any? { |w| w.include?('\myweirdmacro') && !w.include?('\alpha') })

    assert_empty LaTeXArxivAbstract.validate('Valid $\mathsf{P} \subset \mathbb{R}^d$ and \$5.')
  end

  def test_extract_includes_abstract_warnings
    Dir.mktmpdir('meta-warn-') do |dir|
      File.write(File.join(dir, 'paper.tex'), <<~'TEX')
        \documentclass{article}
        \title{T}
        \author{A}
        \begin{document}
        \begin{abstract}
        We use \cite{k} and $\unknownmacro$.
        \end{abstract}
        \end{document}
      TEX
      meta = LaTeXMetaExtractor.extract('paper.tex', base_dir: dir)
      assert(meta[:abstract_warnings].any? { |w| w.include?('\cite') })
      assert(meta[:abstract_warnings].any? { |w| w.include?('\unknownmacro') })
    end
  end
end
