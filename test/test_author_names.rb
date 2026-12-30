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
  end
end
