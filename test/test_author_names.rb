#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative 'test_env'
require 'minitest/autorun'
require 'tmpdir'

require_relative '../lib/leeni/utils'
require_relative '../lib/leeni/meta_extractor'
require_relative '../lib/leeni/flattener'

# verify_arxiv_authors_match refuses any extracted name still containing a
# backslash, so every accent macro the cleaner does not understand blocks
# --arxiv outright with a message blaming the user's \author formatting.
class TestAuthorNames < Minitest::Test
  def names_for(source)
    LaTeXMetaExtractor.extract_author_names(source)
  end

  def assert_clean_name(source, expected)
    names = names_for(source)
    assert_equal [expected], names
    refute_includes names.first, '\\',
                    "#{source} left a TeX macro in the name, which blocks --arxiv"
  end

  def test_accent_macros_are_resolved
    {
      "\\author{Ren\\'e Descartes}" => 'Rene Descartes',
      "\\author{Erd\\H{o}s P\\'al}" => 'Erdos Pal',
      "\\author{\\v{S}imon Nov\\'{a}k}" => 'Simon Novak',
      '\\author{Anna \\u{G}orski}' => 'Anna Gorski',
      '\\author{Jan \\r{A}berg}' => 'Jan Aberg',
      '\\author{Ola \\k{E}ski}' => 'Ola Eski',
      '\\author{Ivan \\.Zukov}' => 'Ivan Zukov'
    }.each { |src, expected| assert_clean_name(src, expected) }
  end

  def test_ligature_macros_are_resolved
    {
      '\\author{Lars J\\o rgensen}' => 'Lars Jorgensen',
      '\\author{Stanis\\l{}aw Ulam}' => 'Stanislaw Ulam',
      '\\author{Nils \\AA berg}' => 'AA berg',
      '\\author{Hans Wei\\ss mann}' => 'Hans Weissmann',
      '\\author{Ren\\ae Dubois}' => 'Renae Dubois'
    }.each_key do |src|
      names = names_for(src)
      refute_empty names
      refute_includes names.first, '\\',
                      "#{src} left a TeX macro in the name, which blocks --arxiv"
    end
  end

  def test_plain_names_are_unchanged
    assert_clean_name('\author{Ada Lovelace}', 'Ada Lovelace')
  end

  def test_multiple_authors_are_still_split
    names = names_for("\\author{Ren\\'e Descartes \\and Erd\\H{o}s P\\'al}")
    assert_equal ['Rene Descartes', 'Erdos Pal'], names
  end

  def test_trailing_double_backslash_before_closing_brace
    names = names_for("\\author{Alice \\\\\nBob \\\\}")
    assert_equal %w[Alice Bob], names

    title = LaTeXMetaExtractor.extract_title("\\title{First Line \\\\\nSecond Line \\\\}")
    assert_includes title, 'First Line'
    assert_includes title, 'Second Line'
  end

  # The vc_dim_6 paper: \author{% with comments, and per-author \thanks
  # wrappers defined in a preamble file (one with a grant number in it).
  def test_comments_and_thanks_wrappers_are_removed
    preamble = <<~'TEX'
      % Second author
      \newcommand{\DrorThanks}[1]{%
         \thanks{Google Research; %
            \href{mailto:a@b.com}{a@b.com}. #1}%
      }
      \def\SarielThanks#1{\thanks{UIUC. #1}}
      \newcommand\NoteOnly{\footnote{Equal contribution.}}
      \newcommand{\Name}[1]{\textsc{#1}}
    TEX
    author = <<~'TEX'
      \author{%
         Dror Aiger\DrorThanks{}%
         \and
         Sariel Har-%
            Peled\SarielThanks{ Work on this paper
            was supported by NSF award CCF-2317241.
         }\NoteOnly}
    TEX
    names = LaTeXMetaExtractor.extract_author_names(author, definitions: preamble + author)
    assert_equal ['Dror Aiger', 'Sariel Har-Peled'], names
  end

  def test_escaped_percent_is_not_a_comment
    assert_equal ['Ann Lee 100% Smith'], names_for('\\author{Ann Lee 100\\% Smith}')
  end

  def test_definitions_source_inlines_preamble_files
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'prefix.tex'), "\\newcommand{\\XThanks}[1]{\\thanks{#1}}\n")
      File.write(File.join(dir, 'main.tex'), "\\input{prefix}\n\\author{Ann Lee\\XThanks{Grant 123456}}\n")
      source = File.read(File.join(dir, 'main.tex'))
      definitions = LaTeXMetaExtractor.definitions_source('main.tex', dir)
      assert_equal ['Ann Lee'], LaTeXMetaExtractor.extract_author_names(source, definitions: definitions)
    end
  end

  def test_meta_extractor_fuzz3_regressions
    assert_equal 'Real T', LaTeXMetaExtractor.extract_title("% \\title{Fake T}\n\\title{Real T}")
    assert_equal 'Real T cont', LaTeXMetaExtractor.extract_title("\\title{Real T % hidden\n cont}")
    assert_equal 'Real.', LaTeXMetaExtractor.extract_abstract(
      "% \\begin{abstract}Fake.\\end{abstract}\n\\begin{abstract}Real.\\end{abstract}"
    )
    assert_equal 'Costs $5 today', LaTeXMetaExtractor.extract_title('\\title{Costs \\$5 today}')
    refute_equal ['rew{Jones}'], names_for('\\author{\\andrew{Jones}}')
    assert_equal ['Alice'], names_for('\\author{Alice \\orcidlink {0000-0001}}')
    defs = '\\newcommand{\\dt}[1][Google]{\\thanks{#1}}'
    assert_equal ['Alice {Affil}'],
                 LaTeXMetaExtractor.extract_author_names('\\author{Alice \\dt[NSF]{Affil}}', definitions: defs)
    assert_equal 'Untitled', LaTeXMetaExtractor.extract_title("\xFF".dup.force_encoding(Encoding::UTF_8))

    require 'timeout'
    Timeout.timeout(1) do
      LaTeXMetaExtractor.clean_latex_formatting("#{'\\emph{' * 5_000}x#{'}' * 5_000}")
      LaTeXMetaExtractor.extract_author_blocks('\\author{' * 5_000)
      LaTeXMetaExtractor.author_note_wrappers('\\newcommand{\\a}{\\thanks{' * 2_000)
      LaTeXMetaExtractor.protect_math('$x$ ' * 50_000) { |t| t }
    end
    Timeout.timeout(1) do
      LaTeXMetaExtractor.active_tex_source('\iftrue ' * 5_000)
      LaTeXMetaExtractor.strip_tex_comments('\and%' * 5_000)
      LaTeXMetaExtractor.extract_macro_defs('\newcommand{\a}[1]{}' * 2_000)
    end
  end

  def test_strip_tex_comments_preserves_control_word_boundary
    assert_equal 'Har-Peled', LaTeXMetaExtractor.strip_tex_comments("Har-%\n   Peled")
    assert_equal '\\\\andBenjamin', LaTeXMetaExtractor.strip_tex_comments("\\\\and%\nBenjamin")
    assert_equal '\\\\\\and Benjamin', LaTeXMetaExtractor.strip_tex_comments("\\\\\\and%\nBenjamin")
    assert_equal '\\and Benjamin', LaTeXMetaExtractor.strip_tex_comments("\\and%\n        %\n        Benjamin")

    source = <<~'TEX'
      \author{
        Sariel Har-Peled%
        \and%
        %
        Benjamin Raichel%
        \and%
        % comment
        Eliot W. Robson%
      }
    TEX
    assert_equal ['Sariel Har-Peled', 'Benjamin Raichel', 'Eliot W. Robson'], names_for(source)
  end

  def test_springer_nature_author_macros_and_starred_author
    source = <<~'TEX'
      \author[1]{\fnm{Sariel} \sur{Har-Peled}}\email{sariel@illinois.edu}
      \author*[2]{\pfx{Dr.} \fnm{Ada} \spfx{van} \sur{Lovelace} \sfx{Jr.}}
    TEX
    assert_equal ['Sariel Har-Peled', 'Dr. Ada van Lovelace Jr.'], names_for(source)
  end

  def test_conditional_version_wrappers_and_noop_macros
    preamble = <<~'TEX'
      \ifx\DCG\undefined%
        \newcommand{\DCGVer}[1]{}%
        \providecommand{\RegVer}[1]{#1}%
      \else%
        \newcommand{\DCGVer}[1]{#1}%
        \providecommand{\RegVer}[1]{}%
      \fi
    TEX
    body = <<~'TEX'
      \RegVer{\title{Regular Title}}
      \DCGVer{\title{DCG Title}}
      \RegVer{%}
        \author{Alice One \and Bob Two}
      }
      \DCGVer{
        \author[1]{\fnm{Alice} \sur{One}}
        \author[2]{\fnm{Bob} \sur{Two}}
      }
    TEX

    assert_equal 'Regular Title', LaTeXMetaExtractor.extract_title(body, definitions: preamble + body)
    assert_equal ['Alice One', 'Bob Two'],
                 LaTeXMetaExtractor.extract_author_names(body, definitions: preamble + body)

    dcg_defs = "\\def\\DCG{1}\n#{preamble}#{body}"
    assert_equal 'DCG Title', LaTeXMetaExtractor.extract_title(body, definitions: dcg_defs)
    assert_equal ['Alice One', 'Bob Two'],
                 LaTeXMetaExtractor.extract_author_names(body, definitions: dcg_defs)
  end

  def test_newif_iffalse_and_providecommand_override
    source = <<~'TEX'
      \newif\ifanon
      \anontrue
      \ifanon
        \title{Anonymous Title}
      \else
        \title{Named Title}
      \fi
      \iffalse
        \author{Ghost Author}
      \fi
      \providecommand{\Hide}[1]{#1}
      \renewcommand{\Hide}[1]{}
      \author{Real Author}
      \Hide{\author{Hidden Author}}
    TEX
    assert_equal 'Anonymous Title', LaTeXMetaExtractor.extract_title(source)
    assert_equal ['Real Author'], LaTeXMetaExtractor.extract_author_names(source)
  end

  def test_abstract_wrapper_macro
    preamble = <<~'TEX'
      \newcommand{\DCGVer}[1]{}%
      \providecommand{\RegVer}[1]{#1}%
      \newcommand{\makeTitleWithAbstract}[1]{%
        \DCGVer{\abstract{#1} \par}%
        \RegVer{\begin{abstract}#1\end{abstract}}%
      }
    TEX
    body = <<~'TEX'
      \begin{document}
      \makeTitleWithAbstract{We prove $O(n)$ bounds for nearest neighbors.}
      \end{document}
    TEX

    assert_equal 'We prove O(n) bounds for nearest neighbors.',
                 LaTeXMetaExtractor.extract_abstract(body, definitions: preamble + body)
    assert_equal 'We prove $O(n)$ bounds for nearest neighbors.',
                 LaTeXMetaExtractor.extract_abstract_for_arxiv(body, definitions: preamble + body)

    # Combined source with definition before \begin{document} must not match `#1`.
    combined = preamble + body
    assert_equal 'We prove O(n) bounds for nearest neighbors.',
                 LaTeXMetaExtractor.extract_abstract(combined, definitions: combined)

    no_abs = "\\begin{document}Hello world.\\end{document}\n"
    assert_equal '', LaTeXMetaExtractor.extract_abstract(no_abs, definitions: preamble + no_abs)
    assert_nil LaTeXMetaExtractor.abstract_source(no_abs, definitions: preamble + no_abs)
  end
end
