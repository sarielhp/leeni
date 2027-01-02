#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative 'test_env'
require 'fileutils'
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

  def test_extended_mathjax_commands_pass_validation
    math = '$\lfloor n/2 \rfloor + \lceil m/2 \rceil = \langle x, y \rangle \lvert z \rvert ' \
           '\leqslant \geqslant \coloneqq \xrightarrow{f} \lesssim \cancel{a} \dotsb$'
    assert_empty LaTeXArxivAbstract.validate(math)
  end

  def test_extract_title_for_arxiv_expands_macros_and_preserves_extract_title
    source = <<~'TEX'
      \renewcommand{\Re}{\mathbb{R}}
      \newcommand{\eps}{\varepsilon}
      \newcommand{\DiskANN}{DiskANN\xspace}
      \title{Fast \DiskANN in $\Re^d$ with $\eps$-error\thanks{Draft note}}
      \begin{document}
      \end{document}
    TEX
    title_form = LaTeXMetaExtractor.extract_title_for_arxiv(source)
    assert_equal 'Fast DiskANN in $\mathbb{R}^d$ with $\varepsilon$-error', title_form
    assert_equal Encoding::US_ASCII, title_form.encoding

    meta = { title: 'Unicode α ≤ β', title_form: title_form, authors: 'A', abstract_form: 'Body.' }
    assert_includes LaTeXMetaExtractor.format_meta_txt(meta), "Title:\n#{title_form}\n"

    plain_title = LaTeXMetaExtractor.extract_title('\title{Fast $\alpha \le \beta$ in $\mathbb{R}^d$}')
    assert_equal 'Fast α ≤ β in R^d', plain_title
  end

  def test_definitions_source_includes_local_styles_and_ignores_outside_or_biblatex
    Dir.mktmpdir('local-sty-') do |dir|
      Dir.mktmpdir('outside-sty-') do |outside|
        FileUtils.mkdir_p(File.join(dir, 'styles'))
        File.write(File.join(dir, 'styles', 'localmacros.sty'), <<~'TEX')
          \newcommand{\StyThanks}[1]{\thanks{Grant #1}}
          \newcommand{\StyEps}{\varepsilon}
        TEX
        File.write(File.join(dir, 'biblatex.sty'), "\\newcommand{\\BlxMacro}{BAD}\n")
        File.write(File.join(outside, 'secret.sty'), "\\newcommand{\\Secret}{BAD}\n")
        File.symlink(File.join(outside, 'secret.sty'), File.join(dir, 'styles', 'secret.sty'))
        File.write(File.join(dir, 'viafls.sty'), "\\newcommand{\\FlsMacro}{\\mathbb{Z}}\n")
        fls = File.join(dir, 'paper.fls')
        File.write(fls, "INPUT ./viafls.sty\nINPUT #{File.join(dir, 'biblatex.sty')}\n")
        File.write(File.join(dir, 'paper.tex'), <<~'TEX')
          \documentclass{article}
          \usepackage{localmacros,secret,biblatex}
          \author{Ada Lovelace\StyThanks{12345}}
          \begin{document}
          \begin{abstract}Over $\FlsMacro$ with $\StyEps$.\end{abstract}
          \end{document}
        TEX

        defs = LaTeXMetaExtractor.definitions_source('paper.tex', dir, fls_path: fls)
        refute_includes defs, '\BlxMacro'
        refute_includes defs, '\Secret'
        assert_equal ['Ada Lovelace'], LaTeXMetaExtractor.extract_author_names(File.read(File.join(dir, 'paper.tex')),
                                                                               definitions: defs)
        meta = LaTeXMetaExtractor.extract('paper.tex', base_dir: dir, fls_path: fls)
        assert_equal 'Over $\mathbb{Z}$ with $\varepsilon$.', meta[:abstract_form]
      end
    end
  end

  def test_unwrap_macros_inplace_handles_unmatched_closing_brace
    Timeout.timeout(1) do
      assert_equal '} \alpha', LaTeXArxivAbstract.unwrap_macros_inplace('} \alpha'.dup, %w[label], unwrap: false)
      assert_equal '', LaTeXArxivAbstract.format_for_arxiv('} \alpha')
      assert_equal 'A } α B', LaTeXMetaExtractor.extract_abstract('\begin{abstract}A } \alpha B\end{abstract}')
    end
  end

  def test_empty_and_invalid_utf8_abstracts
    assert_equal '', LaTeXArxivAbstract.format_for_arxiv('')
    assert_equal '', LaTeXMetaExtractor.extract_abstract('\begin{abstract}\end{abstract}')
    bad = "a\xFFb".dup.force_encoding(Encoding::UTF_8)
    assert_equal 'ab', LaTeXArxivAbstract.format_for_arxiv(bad)
  end

  def test_macro_byte_cap_ensuremath_linear_and_nested_two_arg_macros
    rep_defs = { 'a' => { argc: 0, body: 'y' * 1000 } }
    assert_operator LaTeXArxivAbstract.expand_macros('\a' * 100, rep_defs).bytesize, :<=,
                    LaTeXArxivAbstract::MAX_EXPANDED_BYTES + 2048

    bomb_defs = ('a'..'j').each_with_index.to_h do |name, idx|
      nxt = idx < 9 ? "\\#{('a'.ord + idx + 1).chr}" : 'x' * 1000
      [name, { argc: 0, body: "#{nxt}#{nxt}" }]
    end
    assert_operator LaTeXArxivAbstract.expand_macros('\a', bomb_defs).bytesize, :<=,
                    LaTeXArxivAbstract::MAX_EXPANDED_BYTES + 2048

    Timeout.timeout(1) do
      LaTeXArxivAbstract.format_for_arxiv('\ensuremath{' * 2000)
    end

    assert_equal 'x', LaTeXArxivAbstract.format_for_arxiv('\href{u}{\href{v}{x}}')
    assert_equal 'x', LaTeXArxivAbstract.format_for_arxiv('\textcolor{red}{\textcolor{blue}{x}}')
    assert_equal 'a', LaTeXArxivAbstract.format_for_arxiv('\texorpdfstring{\texorpdfstring{a}{b}}{c}')
    assert_equal '\\\\href{u}{text}', LaTeXArxivAbstract.unwrap_two_arg_macro('\\\\href{u}{text}'.dup, 'href', keep: :second)
    assert_equal 'hrefutext', LaTeXArxivAbstract.format_for_arxiv('\\\\href{u}{text}')
    refute_includes LaTeXArxivAbstract.format_for_arxiv('\\\\ensuremath{x}'), '$'
  end

  def test_root_dir_local_sty_and_require_package_discovery
    Dir.mktmpdir('root-sty-') do |dir|
      File.write(File.join(dir, 'rootpkg.sty'), "\\newcommand{\\RootPkgMacro}{OK}\n")
      File.write(File.join(dir, 'optpkg.sty'), "\\newcommand{\\OptPkgMacro}{OK}\n")
      File.write(File.join(dir, 'reqpkg.sty'), "\\newcommand{\\ReqPkgMacro}{OK}\n")
      File.write(File.join(dir, 'paper.tex'), <<~'TEX')
        \documentclass{article}
        \usepackage{rootpkg}
        \usepackage [a4paper]{optpkg}
        \RequirePackage {reqpkg}
        \begin{document}Hi.\end{document}
      TEX

      defs = LaTeXMetaExtractor.definitions_source('paper.tex', dir)
      assert_includes defs, '\RootPkgMacro'
      assert_includes defs, '\OptPkgMacro'
      assert_includes defs, '\ReqPkgMacro'
    end
  end

  def test_arxiv_abstract_delimiter_parity_accents_and_tilde
    refute_includes LaTeXArxivAbstract.format_for_arxiv('\\\\(x\\\\)'), '$'
    refute_includes LaTeXArxivAbstract.normalize_math_delimiters('\\\\[x\\\\]'), '$'

    cleaned = LaTeXArxivAbstract.format_for_arxiv('\today and \vspace{1em} and \textbf{unclosed')
    refute_includes cleaned, '\\today'
    refute_includes cleaned, '\\vspace'
    refute_includes cleaned, '\\textbf'

    preserved = LaTeXArxivAbstract.format_for_arxiv("Pi\\~{n}ata and caf\\'{e}")
    assert_includes preserved, '\\~{n}'
    assert_includes preserved, "\\'{e}"
  end

  def test_meta_extractor_conditionals_abstract_templates_authors_and_standalone_require
    tmpl = "\\newcommand{\\tmpl}[1]{\\begin{abstract}#1\\end{abstract}}\n\\begin{abstract}Real\\end{abstract}"
    assert_equal 'Real', LaTeXMetaExtractor.extract_abstract(tmpl)
    assert_equal '', LaTeXMetaExtractor.extract_abstract('\newcommand{\tmpl}[1]{\begin{abstract}#1\end{abstract}}')

    deep = ('\iftrue ' * 3000) + 'ok' + ('\fi' * 3000)
    assert_equal 'ok', LaTeXMetaExtractor.active_tex_source(deep).strip
    assert_equal ' SAME', LaTeXMetaExtractor.active_tex_source('\ifx\a\a SAME\else DIFF\fi')

    assert_equal 'Long Title', LaTeXMetaExtractor.extract_title('\title [Short]{Long Title}')
    assert_equal ['Alice Smith'], LaTeXMetaExtractor.extract_author_names('\author [1]{Alice Smith}')
    assert_equal ['Alice Smith'], LaTeXMetaExtractor.extract_author_names('\author{\fnm{Alice}\sur{Smith}}')
    assert_equal ['Alice van der Smith Jr'],
                 LaTeXMetaExtractor.extract_author_names('\author{\fnm{Alice}\spfx{van der}\sur{Smith}\sfx{Jr}}')
    refute_includes LaTeXMetaExtractor.extract_author_names('\author{Alice \\\\and Bob}').first.to_s, '\\'

    defs = '\newcommand{\note}[2][note]{\thanks{#1 #2}}'
    assert_equal ['Alice'], LaTeXMetaExtractor.extract_author_names('\author{Alice\note[{a]b}]{x}}', definitions: defs)

    require 'open3'
    lib = File.expand_path('../lib', __dir__)
    _out, err, status = Open3.capture3('ruby', '-I', lib, '-rleeni/meta_extractor', '-e',
                                       'LaTeXMetaExtractor.definitions_source("missing.tex")')
    assert status.success?, "standalone require failed: #{err}"
  end

  def test_macro_body_conditionals_and_let_alias_tracking
    src = '\newcommand{\pick}[2]{\iftrue #1\else #2\fi}\def\openif{\iffalse}Keep me'
    active = LaTeXMetaExtractor.active_tex_source(src)
    assert_includes active, '\iftrue #1\else #2\fi'
    assert_includes active, '\def\openif{\iffalse}'
    assert_includes active, 'Keep me'

    assert_equal '\let\ifdraft\iftrue A', LaTeXMetaExtractor.active_tex_source('\let\ifdraft\iftrue\ifdraft A\else B\fi').strip
    assert_equal '\let\ifdraft\iffalse B', LaTeXMetaExtractor.active_tex_source('\let\ifdraft\iffalse\ifdraft A\else B\fi').strip
    assert_equal '\let\ifdraft\iftrue\let\ifalias\ifdraft A',
                 LaTeXMetaExtractor.active_tex_source('\let\ifdraft\iftrue\let\ifalias\ifdraft\ifalias A\else B\fi').strip
    assert_equal '\let\a\b EQ', LaTeXMetaExtractor.active_tex_source('\let\a\b\ifx\a\b EQ\else NO\fi').strip
    assert_equal '\def\foo{x}\let\foo\undefined UNDEF',
                 LaTeXMetaExtractor.active_tex_source('\def\foo{x}\let\foo\undefined\ifdefined\foo DEF\else UNDEF\fi').strip
    assert_equal '\def\foo{x}\let\foo\undefined EQ',
                 LaTeXMetaExtractor.active_tex_source('\def\foo{x}\let\foo\undefined\ifx\foo\undefined EQ\else NO\fi').strip

    defs = LaTeXMetaExtractor.extract_macro_defs('\newcommand{\wrap}[1]{\emph{#1}}\let\mywrap\wrap\def\gone{x}\let\gone\undefined')
    assert_equal 1, defs.dig('mywrap', :argc)
    assert_equal '\emph{#1}', defs.dig('mywrap', :body)
    refute defs.key?('gone')
  end
end
