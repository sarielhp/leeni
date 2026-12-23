# frozen_string_literal: true

require_relative 'test_env'
require 'minitest/autorun'
require 'minitest/mock'
require 'tmpdir'
require 'fileutils'
require 'open3'
require 'json'

load File.expand_path('../leeni', __dir__)

class TestZipAlone < Minitest::Test
  BIN = File.expand_path('../leeni', __dir__)

  def test_no_env_spellings
    %w[--no-env -noenv --noenv -no-env].each do |flag|
      options = LatexCLI.build_default_options({}, 'l', [])
      argv = [flag, 'paper.tex']
      LatexCLI.normalize_argv!(argv)
      LatexCLI.build_option_parser(options).parse!(argv)
      assert_equal true, options[:no_env], flag
      assert_equal ['paper.tex'], argv
    end
  end

  def test_zip_alone_options_and_extra_files
    options = LatexCLI.build_default_options({}, 'l', [])
    argv = ['--zip-alone', 'paper.tex', '--', 'notes.txt']
    assert_equal ['notes.txt'], LatexCLI.extract_extra_cli_files(argv)
    LatexCLI.build_option_parser(options).parse!(argv)
    %i[zip_alone zip inject_styles verify force].each { |key| assert_equal true, options[key], key.to_s }
    assert_equal ['paper.tex'], argv
  end

  def test_external_styles_are_bundled_and_verified
    Dir.mktmpdir('zip_alone') do |root|
      project = File.join(root, 'project')
      external = File.join(root, 'external')
      FileUtils.mkdir_p([project, external])
      tex = "\\documentclass{article}\n\\usepackage{customouter}\n\\begin{document}\\customtext\\end{document}\n"
      File.write(File.join(project, 'paper.tex'), tex)
      File.write(File.join(project, 'notes.txt'), 'supplement')
      File.write(File.join(external, 'customouter.sty'), "\\ProvidesPackage{customouter}\n\\RequirePackage{custominner}\n")
      File.write(File.join(external, 'custominner.sty'),
                 "\\ProvidesPackage{custominner}\n\\newcommand{\\customtext}{External style works.}\n")

      output, status = Open3.capture2e({ 'TEXINPUTS' => LeeniTestPaths.join('.', external, '') }, BIN,
                                       '-zipalone', '--no-styles-inject', 'paper.tex', '--', 'notes.txt', chdir: project)
      assert status.success?, output
      assert_includes output, 'Isolated build has no errors or alerts'
      assert_includes output, 'Text layout exact match confirmed'
      assert_includes output, 'All PDF pages match visually'
      # The paper was converted in place first, as -I does.
      converted = "\\makeatletter\n\\def\\input@path{{styles/}}\n\\makeatother\n#{tex}"
      assert_equal converted, File.read(File.join(project, 'paper.tex'))
      %w[customouter.sty custominner.sty].each { |name| assert_path_exists File.join(project, 'styles', name) }
      assert_equal 1, Dir.glob(File.join(project, 'archive', 'old_ver_*.zip')).size

      extracted = File.join(root, 'extracted')
      _, unzip_status = Open3.capture2e('unzip', '-q', File.join(project, 'paper.zip'), '-d', extracted)
      assert unzip_status.success?
      %w[customouter.sty custominner.sty].each { |name| assert_path_exists File.join(extracted, 'styles', name) }
      assert_path_exists File.join(extracted, 'notes.txt')
      assert_includes File.read(File.join(extracted, 'paper.tex')), '\\def\\input@path{{styles/}}'
      assert_empty Dir.glob(File.join(extracted, '**', '*.zip'))
    end
  end

  def test_alert_rejects_archive_and_preserves_existing_zip
    Dir.mktmpdir('zip_alone_alert') do |dir|
      File.write(File.join(dir, 'paper.tex'), "\\documentclass{article}\n\\begin{document}\\noindent\\rule{700pt}{1pt}\\end{document}\n")
      File.write(File.join(dir, 'paper.zip'), 'previous archive')
      output, status = Open3.capture2e(BIN, '--zip-alone', 'paper.tex', chdir: dir)
      refute status.success?, output
      assert_includes output, 'Isolated build reported errors or alerts'
      assert_match(/reported errors or alerts:\n  paper\.tex:2:.*too wide/, output)
      assert_includes output, 'l -Z --errors-only paper.tex'
      refute_includes output, '"diagnostics"'
      assert_includes output, 'Preserved existing paper.zip'
      assert_equal 'previous archive', File.read(File.join(dir, 'paper.zip'))
      assert_empty Dir.glob(File.join(dir, '.paper.tmp.*.zip'))

      [%w[--zipalone --errors-only], %w[--errors-only --zipalone]].each do |flags|
        filtered, filtered_status = Open3.capture2e(BIN, *flags, 'paper.tex', chdir: dir)
        assert filtered_status.success?, filtered
        assert_includes filtered, 'Isolated build has no errors.'
        assert_includes filtered, 'Text layout exact match confirmed'
        assert_includes filtered, 'All PDF pages match visually'
        refute_includes filtered, 'too wide'
        refute_equal 'previous archive', File.binread(File.join(dir, 'paper.zip'))
      end
    end
  end

  # Files other than styles, such as an \input or a figure a style tests for
  # with \IfFileExists, are found through TEXINPUTS too; the -I step copies
  # them into the project, so the --no-env build and the archive have them.
  def test_external_input_and_figure_are_copied_and_archived
    Dir.mktmpdir('zip_alone_external') do |root|
      project = File.join(root, 'project')
      external = File.join(root, 'external')
      FileUtils.mkdir_p([project, File.join(external, 'figs')])
      File.write(File.join(external, 'externaltext.tex'), 'External input.')
      File.write(File.join(external, 'marked.sty'),
                 "\\ProvidesPackage{marked}\n\\RequirePackage{graphicx}\n" \
                 "\\newcommand{\\duckmark}{\\IfFileExists{figs/mark.pdf}{\\includegraphics{figs/mark.pdf}}{No mark.}}\n")
      make_pdf(File.join(external, 'figs', 'mark.pdf'))
      File.write(File.join(project, 'paper.tex'),
                 "\\documentclass{article}\n\\usepackage{marked}\n\\begin{document}\\input{externaltext}\\duckmark\\end{document}\n")
      env = { 'TEXINPUTS' => LeeniTestPaths.join('.', "#{external}//", '') }
      output, status = Open3.capture2e(env, BIN, '--zip-alone', 'paper.tex', chdir: project)
      assert status.success?, output
      listing = Open3.capture2e('unzip', '-Z1', File.join(project, 'paper.zip')).first.lines.map(&:strip)
      %w[styles/externaltext.tex styles/marked.sty styles/figs/mark.pdf].each { |rel| assert_includes listing, rel }
    end
  end

  def test_warnings_are_allowed_but_errors_and_alerts_are_rejected
    packager = LatexPackager.new(LatexBuilder.new('paper.tex', zip_alone: true))
    result = { success: true, summary: { errors: 0, alerts: 0, warnings: 1 } }
    capture_io { assert packager.send(:verify_clean_diagnostics, JSON.generate(result)) }
    %i[errors alerts].each do |tier|
      rejected = { success: true, summary: { errors: 0, alerts: 0 }.merge(tier => 1) }
      capture_io { refute packager.send(:verify_clean_diagnostics, JSON.generate(rejected)) }
    end
    capture_io { refute packager.send(:verify_clean_diagnostics, '{}') }
    capture_io { refute packager.send(:verify_clean_diagnostics, '{"summary":null}') }
    capture_io { refute packager.send(:verify_clean_diagnostics, 'null') }
    capture_io { refute packager.send(:verify_clean_diagnostics, 'not JSON') }
  end

  def test_rejected_build_lists_its_diagnostics_or_the_raw_output
    packager = LatexPackager.new(LatexBuilder.new('paper.tex', zip_alone: true))
    records = [{ file: 'refs.bib', line: 694, tier: 'alerts', message: 'Alert: 27.30pt too wide [bib entry key-25]' },
               { file: 'paper.tex', line: 531, tier: 'warnings', message: 'Warning: 16.42pt too wide' }]
    output = JSON.generate(success: true, diagnostics: records)
    listed = capture_io { packager.send(:report_rejected_build, output, %w[errors alerts]) }.last
    assert_match(/\A  refs\.bib:694:.*27\.30pt too wide \[bib entry key-25\]\n\z/, listed)
    # Nothing to list: the output is all there is to go on.
    ['not JSON', 'null', output].each do |raw|
      assert_equal "#{raw}\n", capture_io { packager.send(:report_rejected_build, raw, %w[errors]) }.last
    end
  end

  def test_missing_comparison_tools_are_fatal
    packager = LatexPackager.new(LatexBuilder.new('paper.tex', zip_alone: true))
    LaTeXUtils.stub(:command_available?, false) do
      capture_io { refute packager.send(:verify_pdf_diff, 'original.pdf', 'rebuilt.pdf') }
      capture_io { refute packager.send(:verify_pdf_visual_match, 'original.pdf', 'rebuilt.pdf') }
    end
  end

  def test_errors_only_verification_still_rejects_errors_and_failed_builds
    packager = LatexPackager.new(LatexBuilder.new('paper.tex', zip_alone: true, errors_only: true))
    result = { success: true, summary: { errors: 0, alerts: 1, warnings: 1 } }
    capture_io { assert packager.send(:verify_clean_diagnostics, JSON.generate(result)) }
    result[:summary][:errors] = 1
    capture_io { refute packager.send(:verify_clean_diagnostics, JSON.generate(result)) }
    result[:summary][:errors] = 0
    result[:success] = false
    capture_io { refute packager.send(:verify_clean_diagnostics, JSON.generate(result)) }
  end

  def test_visual_comparison_catches_graphics_changes_with_identical_text
    Dir.mktmpdir('zip_alone_visual') do |dir|
      %w[original rebuilt].each_with_index do |name, index|
        tex = "\\documentclass{article}\n\\begin{document}Same text.\\rule{#{10 + (index * 10)}pt}{1pt}\\end{document}\n"
        File.write(File.join(dir, "#{name}.tex"), tex)
        output, status = Open3.capture2e(BIN, '--no-env', '--llm', "#{name}.tex", chdir: dir)
        assert status.success?, output
      end
      packager = LatexPackager.new(LatexBuilder.new('paper.tex', zip_alone: true))
      original = File.join(dir, 'original.pdf')
      rebuilt = File.join(dir, 'rebuilt.pdf')
      capture_io { assert packager.send(:verify_pdf_diff, original, rebuilt) }
      capture_io { refute packager.send(:verify_pdf_visual_match, original, rebuilt) }
    end
  end

  def test_existing_style_search_path_is_extended
    Dir.mktmpdir('zip_alone_path') do |dir|
      tex = "\\makeatletter\n\\def\\input@path{{./}}\n\\makeatother\n" \
            "\\documentclass{article}\n\\usepackage{customstyle}\n\\begin{document}Hello.\\end{document}\n"
      File.write(File.join(dir, 'paper.tex'), tex)
      File.write(File.join(dir, 'customstyle.sty'), "\\ProvidesPackage{customstyle}\n")
      output, status = Open3.capture2e(BIN, '--zip-alone', 'paper.tex', chdir: dir)
      assert status.success?, output
      assert_equal tex, File.read(File.join(dir, 'paper.tex'))
      packaged, unzip_status = Open3.capture2e('unzip', '-p', File.join(dir, 'paper.zip'), 'paper.tex')
      assert unzip_status.success?
      assert_includes packaged, '\\g@addto@macro\\input@path{{styles/}{./}}'
    end
  end

  private

  def make_pdf(path)
    Dir.mktmpdir('mark') do |dir|
      File.write(File.join(dir, 'm.tex'), "\\documentclass{standalone}\\begin{document}MARK\\end{document}\n")
      Open3.capture2e('pdflatex', '-interaction=nonstopmode', 'm.tex', chdir: dir)
      FileUtils.cp(File.join(dir, 'm.pdf'), path)
    end
  end
end
