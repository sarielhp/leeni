#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative 'test_env'
require 'minitest/autorun'
require 'minitest/mock'
require 'tmpdir'
require 'fileutils'
require 'open3'

class TestArxivSupport < Minitest::Test
  BIN = File.expand_path('../leeni', __dir__)
  load BIN

  def test_meta_extraction_title_and_math
    tex = <<~TEX
      \\documentclass{article}
      \\title{Fast \\textbf{Approximations} of $\\alpha \\le \\beta$ in $\\mathbb{R}^d$}
      \\begin{document}
      \\end{document}
    TEX
    assert_equal 'Fast Approximations of α ≤ β in R^d', LaTeXMetaExtractor.extract_title(tex)
  end

  def test_clean_latex_math_comprehensive
    raw = '\\alpha \\beta \\gamma \\Delta \\Omega \\leq \\ge \\approx \\times \\cdot ' \
          '\\in \\infty \\sum \\log(x) \\sqrt{y+1} \\mathbb{R} \\mathcal{H} \\mathfrak{g} $z$'
    expected = 'α β γ Δ Ω ≤ ≥ ≈ × · ∈ ∞ ∑ log(x) √(y+1) R H g z'
    assert_equal expected, LaTeXMetaExtractor.clean_latex_math(raw)
  end

  def test_meta_extraction_authors
    tex = <<~TEX
      \\documentclass{article}
      \\author{Alice Smith\\thanks{Supported by NSF}\\\\University of Illinois \\and Timothy M. Chan\\affil{UIUC}}
      \\begin{document}
      \\end{document}
    TEX
    authors = LaTeXMetaExtractor.extract_authors(tex)
    assert_includes authors, 'Alice Smith'
    assert_includes authors, 'Timothy M. Chan'
    refute_includes authors, 'University of Illinois'
    refute_includes authors, 'Supported by NSF'
  end

  def test_meta_extraction_abstract
    tex = <<~TEX
      \\documentclass{article}
      \\begin{document}
      \\begin{abstract}
        % This is a private draft note
        We study the problem of computing $\\mathcal{O}(n \\log n)$ approximations.
        Here is more text in the same paragraph.

        Second paragraph with $x \\in X$.
      \\end{abstract}
      \\end{document}
    TEX
    abstract = LaTeXMetaExtractor.extract_abstract(tex)
    refute_includes abstract, 'private draft note'
    assert_includes abstract, 'O(n log n)'
    assert_includes abstract, 'x ∈ X'
    assert_includes abstract, "paragraph.\n\nSecond paragraph"
  end

  def test_meta_extraction_abstract_uses_arxiv_web_format
    tex = <<~TEX
      \\begin{abstract}
        First  paragraph with odd spacing.%
        % Empty and non-empty comments must disappear.
        continued text.

        Second paragraph with an escaped percent: 50\\% complete.% trailing comment
      \\end{abstract}
    TEX

    abstract = LaTeXMetaExtractor.extract_abstract(tex)
    expected = "First paragraph with odd spacing. continued text.\n\nSecond paragraph with an escaped percent: 50% complete."
    assert_equal expected, abstract
    refute_match(/%/, abstract.sub('50%', ''))
    refute_match(/[ \t]+\n|\n[ \t]+/, abstract)
  end

  def test_meta_extraction_abstract_for_arxiv_form
    tex = <<~TEX
      \\begin{abstract}
        First paragraph with Chérif and “odd” spacing. % private note
        continued with $\\alpha \\leq β$.

        Second paragraph with \\textbf{formatting} and 50\\% complete.
      \\end{abstract}
    TEX

    abstract = LaTeXMetaExtractor.extract_abstract_for_arxiv(tex)
    expected = "First paragraph with Ch\\'erif and \"odd\" spacing. continued with $\\alpha \\leq \\beta$.\n " \
               'Second paragraph with formatting and 50% complete.'
    assert_equal expected.encode(Encoding::US_ASCII), abstract
    assert_equal Encoding::US_ASCII, abstract.encoding
    refute_match(/% private note|\\textbf|[[:space:]]+\n[[:space:]]*\n/, abstract)
  end

  def test_flattener_recursive_inlining_and_comment_stripping
    Dir.mktmpdir do |dir|
      main_tex = <<~TEX
        %!TEX TS-program = xelatex
        \\documentclass{article}
        % Document level comment
        \\input{section1}
        \\begin{document}
        50\\% discount at \\url{https://example.com/%20test} % end of line comment
        \\include{section2}
        \\end{document}
      TEX
      sec1_tex = <<~TEX
        % Section 1 comment
        \\newcommand{\\foo}{bar}
      TEX
      sec2_tex = <<~TEX
        \\section{Second}
        Content of section 2.
      TEX

      File.write(File.join(dir, 'main.tex'), main_tex)
      File.write(File.join(dir, 'section1.tex'), sec1_tex)
      File.write(File.join(dir, 'section2.tex'), sec2_tex)

      flattened = LaTeXFlattener.flatten('main.tex', dir)
      assert flattened.start_with?("%!TEX TS-program = xelatex\n")
      assert_includes flattened, '\\newcommand{\\foo}{bar}'
      assert_includes flattened, '\\section{Second}'
      assert_includes flattened, '50\\% discount at \\url{https://example.com/%20test}'
      refute_includes flattened, 'Document level comment'
      refute_includes flattened, 'Section 1 comment'
      refute_includes flattened, 'end of line comment'
    end
  end

  def test_flattener_repeats_inputs_and_preserves_comment_newlines
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'part.tex'), "\\advance\\count0 by 1\n")
      File.write(File.join(dir, 'main.tex'), "\\def\\word{foo% hidden\nbar}\n\\input{part}\n\\input{part}\n")

      flattened = LaTeXFlattener.flatten('main.tex', dir)
      assert_equal 2, flattened.scan('\\advance\\count0 by 1').size
      assert_includes flattened, "\\def\\word{foo%\nbar}"
      refute_includes flattened, 'hidden'
    end
  end

  def test_flattener_reports_input_cycles
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'a.tex'), "\\input{b}\n")
      File.write(File.join(dir, 'b.tex'), "\\input{a}\n")

      error = assert_raises(RuntimeError) { LaTeXFlattener.flatten('a.tex', dir) }
      assert_includes error.message, 'Cyclic LaTeX input detected'
      assert_includes error.message, 'a.tex -> b.tex -> a.tex'
    end
  end

  def test_arxiv_packaging_and_dual_announcement
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, 'figs'))
      FileUtils.mkdir_p(File.join(dir, 'junk'))

      File.write(File.join(dir, 'paper.tex'),
                 "\\documentclass{article}\n\\title{Test Paper}\n\\author{Jane Doe}\n" \
                 "\\begin{abstract}Abstract text\\end{abstract}\n\\begin{document}Hello\\end{document}\n")
      File.write(File.join(dir, 'paper.pdf'), 'PDF-DUMMY')
      File.write(File.join(dir, 'paper.bbl'), "\\begin{thebibliography}{1}\n\\bibitem{key} Author, Title.\n\\end{thebibliography}\n")
      File.write(File.join(dir, 'paper.bib'), "@article{key, title={T}}\n")
      File.write(File.join(dir, 'figs', 'fig1.pdf'), 'PDF-FIGURE')
      File.write(File.join(dir, 'figs', 'fig1.fig'), 'FIG-RAW-SOURCE')
      File.write(File.join(dir, 'figs', 'fig1.ipe'), 'IPE-RAW-SOURCE')

      fls_content = <<~FLS
        INPUT /usr/share/texlive/texmf-dist/tex/latex/base/article.cls
        INPUT ./figs/fig1.pdf
        INPUT ./paper.tex
      FLS
      File.write(File.join(dir, 'junk', 'paper.fls'), fls_content)
      File.write(File.join(dir, 'junk', 'paper.aux'), "\\bibstyle{alpha}\n\\bibdata{paper}\n")

      Dir.chdir(dir) do
        builder = LatexBuilder.new('paper.tex', { junk_dir: 'junk' })
        packager = LatexArxivPackager.new(builder, { arxiv_verify: false })
        out, = capture_io do
          builder.stub(:run_in_current_directory!, true) { assert packager.package! }
        end

        assert File.file?('arxiv_paper.zip')
        assert File.file?('arxiv_paper_meta.txt')

        assert_includes out, '==> arXiv Preparation Complete!'
        assert_includes out, '[1] Submission Archive : arxiv_paper.zip'
        assert_includes out, '[2] Paper Metadata     : arxiv_paper_meta.txt'

        meta_content = File.read('arxiv_paper_meta.txt')
        assert_includes meta_content, "Title:\nTest Paper"
        assert_includes meta_content, "Authors:\nJane Doe"
        assert_includes meta_content, "Abstract:\nAbstract text"

        entries, = Open3.capture2('unzip', '-l', 'arxiv_paper.zip')
        assert_includes entries, 'paper.tex'
        assert_includes entries, 'paper.bbl'
        assert_includes entries, 'figs/fig1.pdf'
        assert_includes entries, 'paper.bib'

        refute_includes entries, 'paper.pdf'
        refute_includes entries, 'figs/fig1.fig'
        refute_includes entries, 'figs/fig1.ipe'
      end
    end
  end

  def test_arxiv_stages_recorded_eps_figures_preserving_paths
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        FileUtils.mkdir_p('junk')
        FileUtils.mkdir_p('figs/nested')
        File.write('paper.tex', '\\documentclass{article}\n')
        File.write('figs/nested/plot.EPS', 'EPS-CONTENTS')
        File.write('figs/unrecorded.eps', 'DO-NOT-COPY')
        File.write('junk/paper.fls', "INPUT ./figs/nested/plot.EPS\n")

        builder = LatexBuilder.new('paper.tex', { junk_dir: 'junk' })
        packager = LatexArxivPackager.new(builder)
        stage = Dir.mktmpdir('arxiv_stage_')
        begin
          packager.send(:stage_active_figures, stage)
          staged = File.join(stage, 'figs/nested/plot.EPS')
          assert_equal 'EPS-CONTENTS', File.read(staged)
          refute File.exist?(File.join(stage, 'figs/unrecorded.eps'))
        ensure
          FileUtils.remove_entry(stage)
        end
      end
    end
  end

  def test_arxiv_stages_the_bibliography_sources_the_build_read
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        FileUtils.mkdir_p(%w[junk bib])
        File.write('paper.tex', "\documentclass{article}\n")
        File.write('bib/refs.bib', "@article{a, title={A}}\n")
        File.write('extra.bib', "@article{b, title={B}}\n")
        File.write('mystyle.bst', "ENTRY {} {} {}\n")
        File.write('unused.bst', "ENTRY {} {} {}\n")
        File.write('junk/paper.bcf', '<bcf:datasource type="file" datatype="bibtex">bib/refs.bib</bcf:datasource>')
        File.write('junk/paper.aux', "\\bibstyle{mystyle}\n\\bibstyle{alpha}\n")

        builder = LatexBuilder.new('paper.tex', { junk_dir: 'junk' })
        packager = LatexArxivPackager.new(builder)
        stage = Dir.mktmpdir('arxiv_stage_')
        begin
          packager.send(:stage_bib_sources, stage)
          staged = Dir.glob('**/*', base: stage).select { |p| File.file?(File.join(stage, p)) }.sort
          assert_equal %w[bib/refs.bib mystyle.bst], staged
        ensure
          FileUtils.remove_entry(stage)
        end
      end
    end
  end

  def test_cli_meta_flag
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'paper.tex'),
                 "\\documentclass{article}\n\\title{CLI Title}\n\\author{Bob Author}\n" \
                 "\\begin{abstract}Quick summary\\end{abstract}\n\\begin{document}\\end{document}\n")
      FileUtils.mkdir_p(File.join(dir, '.build'))
      FileUtils.mkdir_p(File.join(dir, 'figures'))
      File.write(File.join(dir, 'figures', 'chart.png'), 'PNG')
      File.write(File.join(dir, '.build', 'paper.fls'), "INPUT ./figures/chart.png\n")
      File.write(File.join(dir, '.build', 'paper.log'), 'Output written on paper.pdf (7 pages).')
      Dir.chdir(dir) do
        stdout, status = Open3.capture2(BIN, '--meta', '--junk-dir', '.build', 'paper.tex')
        assert status.success?
        assert_includes stdout, 'Title:'
        assert_includes stdout, 'CLI Title'
        assert_includes stdout, 'Authors:'
        assert_includes stdout, 'Bob Author'
        assert_includes stdout, '7 pages, 1 figure.'
        assert_includes stdout, '==> Wrote paper metadata to: arxiv_paper_meta.txt'
        assert File.file?('arxiv_paper_meta.txt')
      end
    end
  end

  def test_cli_arxiv_flag
    Dir.mktmpdir do |dir|
      tex_content = <<~TEX
        \\documentclass{article}
        \\title{E2E Paper}
        \\author{Alice One \\and Bob Two}
        \\begin{document}
        \\maketitle
        \\begin{abstract}
          Sample abstract with $\\alpha \\le \\beta$.
        \\end{abstract}
        Hello world!
        \\end{document}
      TEX
      File.write(File.join(dir, 'paper.tex'), tex_content)

      Dir.chdir(dir) do
        stdout, status = Open3.capture2(BIN, '--arxiv', '--junk-dir', '.build', 'paper.tex')
        assert status.success?, "l --arxiv failed: #{stdout}"
        assert_includes stdout, '==> arXiv Preparation Complete!'
        assert_includes stdout, '[1] Submission Archive : arxiv_paper.zip'
        assert_includes stdout, '[2] Paper Metadata     : arxiv_paper_meta.txt'

        assert File.file?('arxiv_paper.zip')
        assert File.file?('arxiv_paper_meta.txt')
        assert File.file?('.build/paper.fls')

        entries, = Open3.capture2('unzip', '-l', 'arxiv_paper.zip')
        assert_includes entries, 'paper.tex'
        refute_includes entries, 'paper.pdf'

        meta_txt = File.read('arxiv_paper_meta.txt')
        assert_includes meta_txt, "Title:\nE2E Paper"
        assert_includes meta_txt, "Authors:\nAlice One, Bob Two"
        assert_includes meta_txt, "Abstract:\nSample abstract with $\\alpha \\le \\beta$."
      end
    end
  end

  def test_copy_preserving_path_with_symlink_cwd
    Dir.mktmpdir('real_project') do |real_dir|
      Dir.mktmpdir('symlink_parent') do |parent_dir|
        sym_dir = File.join(parent_dir, 'sym_project')
        File.symlink(real_dir, sym_dir)

        fig_dir = File.join(real_dir, 'figures')
        FileUtils.mkdir_p(fig_dir)
        fig_path = File.join(fig_dir, 'chart.pdf')
        File.write(fig_path, '%PDF-1.4 dummy')

        stage_dir = File.join(real_dir, 'stage')
        FileUtils.mkdir_p(stage_dir)

        builder = LatexBuilder.new(File.join(sym_dir, 'paper.tex'), {})
        packager = LatexArxivPackager.new(builder)

        Dir.chdir(sym_dir) do
          packager.send(:copy_preserving_path, fig_path, stage_dir)
        end

        assert File.file?(File.join(stage_dir, 'figures', 'chart.pdf')),
               'copy_preserving_path dropped figure when executed from symlinked directory'
      end
    end
  end

  def with_env_columns(cols)
    prev = ENV.fetch('COLUMNS', nil)
    ENV['COLUMNS'] = cols.to_s
    yield
  ensure
    prev ? ENV['COLUMNS'] = prev : ENV.delete('COLUMNS')
  end

  def test_arxiv_output_fits_80_columns_and_wraps_narrow_terminals
    packager = LatexArxivPackager.allocate
    with_env_columns(80) do
      out, = capture_io do
        packager.send(:emit_arxiv, ' -- BibLaTeX detected: bundling local files for arXiv shielding...', color: :cyan)
        packager.send(:emit_arxiv, '[VERIFIED] arXiv package compiles and matches PDF text and visuals.',
                      color: :green, bright: true)
        packager.send(:announce_arxiv_completion, 'arxiv_ann_graph.zip', 'arxiv_ann_graph_meta.txt', 21)
      end
      out.each_line do |line|
        assert_operator LaTeXUtils.visible_width(line.chomp), :<=, 80, "line exceeded 80 cols: #{line.inspect}"
      end
    end

    with_env_columns(50) do
      out, err = capture_io do
        packager.send(:emit_arxiv, '[VERIFIED] arXiv package compiles and matches PDF text and visuals.',
                      color: :green, bright: true)
        packager.send(:emit_arxiv, '[WARN] A very long warning message about a missing citation inside the abstract.',
                      color: :yellow, io: $stderr)
        packager.send(:announce_arxiv_completion, 'arxiv_paper.zip', 'arxiv_paper_meta.txt', 12)
      end
      (out + err).each_line do |line|
        assert_operator LaTeXUtils.visible_width(line.chomp), :<=, 50, "line exceeded 50 cols: #{line.inspect}"
      end
      assert_match(/\n\s{2,}\S/, out)
      assert_match(/\n\s{2,}\S/, err)
    end
  end

  def test_print_metadata_wraps_stdout_without_modifying_meta_file
    Dir.mktmpdir do |dir|
      long_abs = 'This is a long abstract sentence designed to exceed sixty terminal columns when printed to stdout.'
      tex = "\\documentclass{article}\n\\title{T}\n\\author{A}\n" \
            "\\begin{document}\\begin{abstract}#{long_abs}\\end{abstract}\\end{document}\n"
      File.write(File.join(dir, 'paper.tex'), tex)
      Dir.chdir(dir) do
        with_env_columns(60) do
          out, status = Open3.capture2(BIN, '--meta', '--junk-dir', '.build', 'paper.tex')
          assert status.success?, out
          out.each_line do |line|
            assert_operator LaTeXUtils.visible_width(line.chomp), :<=, 60, "meta line exceeded 60 cols: #{line.inspect}"
          end
          assert_includes File.read('arxiv_paper_meta.txt'), long_abs
        end
      end
    end
  end

  def test_verified_arxiv_run_removes_stale_unverified_archive
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        FileUtils.mkdir_p('junk')
        File.write('paper.tex',
                   "\\documentclass{article}\n\\title{T}\n\\author{Jane Doe}\n" \
                   "\\begin{document}\\begin{abstract}Hi.\\end{abstract}\\end{document}\n")
        File.write('paper.pdf', 'PDF-DUMMY')
        File.write('junk/paper.fls', "INPUT ./paper.tex\n")
        File.write('arxiv_paper.zip.unverified', 'old failed zip')

        builder = LatexBuilder.new('paper.tex', { junk_dir: 'junk' })
        packager = LatexArxivPackager.new(builder, { arxiv_verify: true })
        capture_io do
          builder.stub(:run_in_current_directory!, true) do
            packager.stub(:verify_arxiv_sandbox!, true) { assert packager.package! }
          end
        end
        assert File.file?('arxiv_paper.zip')
        refute File.exist?('arxiv_paper.zip.unverified')

        File.write('arxiv_paper.zip.unverified', 'keep when unverified')
        skip_packager = LatexArxivPackager.new(builder, { arxiv_verify: false })
        capture_io do
          builder.stub(:run_in_current_directory!, true) { assert skip_packager.package! }
        end
        assert File.file?('arxiv_paper.zip.unverified')

        FileUtils.rm_f('arxiv_paper.zip.unverified')
        target = File.join(dir, 'keep_target')
        File.write(target, 'do not delete')
        File.symlink(target, 'arxiv_paper.zip.unverified')
        capture_io do
          builder.stub(:run_in_current_directory!, true) do
            packager.stub(:verify_arxiv_sandbox!, true) { assert packager.package! }
          end
        end
        assert File.symlink?('arxiv_paper.zip.unverified')
        assert_equal 'do not delete', File.read(target)
      end
    end
  end

  def test_verify_arxiv_authors_reads_inputted_author_file
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        FileUtils.mkdir_p('junk')
        File.write('authors.tex', "\\author{Alice Smith}\n")
        File.write('paper.tex', "\\documentclass{article}\n\\input{authors}\n\\begin{document}Hi.\\end{document}\n")
        File.write('junk/paper.fls', "INPUT ./paper.tex\nINPUT ./authors.tex\n")
        File.write('rebuilt.pdf', 'dummy')

        builder = LatexBuilder.new('paper.tex', { junk_dir: 'junk' })
        packager = LatexArxivPackager.new(builder, {})
        ok_status = Struct.new(:success?).new(true)
        Open3.stub(:capture3, ['Alice Smith', '', ok_status]) do
          capture_io { assert packager.send(:verify_arxiv_authors_match, 'rebuilt.pdf') }
        end
      end
    end
  end

  def test_stage_local_styles_and_packager_share_extended_style_exts
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        FileUtils.mkdir_p(%w[junk styles stage])
        File.write('paper.tex', "\\documentclass{article}\n\\begin{document}x\\end{document}\n")
        File.write('styles/mystyle.sty', '% sty')
        File.write('myclass.clo', '% clo')
        File.write('myfont.fd', '% fd')
        File.write('myclass.cfg', '% cfg')
        File.write('junk/paper.fls',
                   "PWD #{dir}\nINPUT ./styles/mystyle.sty\nINPUT ./myclass.clo\n" \
                   "INPUT ./myfont.fd\nINPUT ./myclass.cfg\n")

        builder = LatexBuilder.new('paper.tex', { junk_dir: 'junk' })
        LatexArxivPackager.new(builder, {}).send(:stage_local_styles, 'stage')
        assert_path_exists 'stage/styles/mystyle.sty'
        assert_path_exists 'stage/mystyle.sty'
        assert_path_exists 'stage/myclass.clo'
        assert_path_exists 'stage/myfont.fd'
        assert_path_exists 'stage/myclass.cfg'

        deps = LatexPackager.new(builder).send(:collect_fls_dependencies, 'junk/paper.fls')
        assert_includes deps[:styles], 'myfont.fd'
        assert_includes deps[:styles], 'myclass.cfg'
      end
    end
  end

  def test_flattener_unclosed_code_and_bib_braces_are_linear
    require 'timeout'
    Timeout.timeout(0.5) do
      LaTeXFlattener.transform_tex('\mintinline{' * 2000) { |c| c }
      LaTeXFlattener.drop_bib_calls('\usepackage{' * 2000, biblatex: true, preamble: true)
    end
    assert_equal ['foo', 1], [LaTeXFlattener.drop_bib_calls('\usepackage{biblatex}foo', biblatex: false, preamble: true).first, 1]
  end
end
