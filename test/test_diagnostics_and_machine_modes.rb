#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative 'test_env'
require_relative 'leeni_test_support'
require 'fileutils'
require 'json'
require 'stringio'
require 'tmpdir'

# Regression tests for Commit 7: unified error counting, BuildFailed return
# contract & project.json failure recording, --final cache hits, --json/-llm
# stdout purity, and diagnostic edge-case fixes.
class TestDiagnosticsAndMachineModes < LeeniTestBase
  def setup
    super
    @dir = Dir.mktmpdir('leeni-diag7-')
  end

  def teardown
    FileUtils.rm_rf(@dir) if @dir
    super
  end

  def test_typeset_echo_and_warnings_not_counted_as_errors
    Dir.chdir(@dir) do
      File.write('paper.tex', "\\documentclass{article}\\begin{document}x\\end{document}\n")
      b = legacy_builder('paper.tex', {})
      assert b.diagnostics.send(:typeset_source_echo?, '[]\OT1/cmr/m/n/10 Foo:12: bar')
      refute b.diagnostics.send(:latex_error_line?, '[]\OT1/cmr/m/n/10 Foo:12: bar')
      refute b.diagnostics.send(:latex_error_line?, 'Package foo Warning: foo.tex:12: something happened')
      refute b.diagnostics.send(:latex_error_line?, "  /usr/share/texlive/texmf/script.lua:42: in function 'bar'")
      assert b.diagnostics.send(:latex_error_line?, '! Undefined control sequence.')
    end
  end

  def test_json_mode_emits_valid_json_on_missing_file_and_forces_clean_options
    Dir.chdir(@dir) do
      opts = { json: true, color: true, link: true }
      LatexCLI.validate_output_mode!(opts, 'leeni')
      assert_equal true, opts[:compile]
      assert_equal false, opts[:color]
      assert_equal false, opts[:link]

      b = legacy_builder('missing.tex', opts)
      out, err = capture_io { refute b.run! }
      assert_empty err
      parsed = JSON.parse(out)
      assert_equal false, parsed['success']
      assert_equal 1, parsed['exit_code']
      assert_equal 1, parsed['summary']['errors']
      refute b.diagnostics.send(:link_enabled?)
    end
  end

  def test_builder_records_failed_result_in_project_json_without_exiting
    Dir.chdir(@dir) do
      File.write('paper.tex', "\\documentclass{article}\\begin{document}x\\end{document}\n")
      b = legacy_builder('paper.tex', { engine: 'pdflatex', force: true, lock: false })
      b.stub(:run_convergence_loop_with_recovery, -> { raise LatexBuildRuntime::BuildFailed }) do
        LaTeXUtils.stub(:command_available?, true) { capture_io { refute b.run! } }
      end
      record = LeeniProjectRecord.read(b.junk_dir)
      assert record
      assert_equal 'failed', record.dig('last_build', 'result')
      assert_equal 1, record['failures']
    end
  end

  def test_final_flag_is_requested_on_cached_builds
    Dir.chdir(@dir) do
      File.write('paper.tex', "\\documentclass{article}\\begin{document}x\\end{document}\n")
      b = legacy_builder('paper.tex', { final: true })
      assert b.send(:diagnostics_requested?)
    end
  end

  def test_cs_index_type3_bitmap_compile_format_and_agent_presenter_show_all
    assert_equal 10, LaTeXErrorCatalog.cs_index('\foobar + \foo + x', '\foo')
    assert_equal 10, LaTeXErrorCatalog.cs_index('\\\\foo and \foo', '\foo')

    bitmap_msg = LaTeXPdfChecks.type3_font_message(fonts: ['T3'], pages: [1], glyph_kind: :bitmap)
    refute_includes bitmap_msg, 'Install MuPDF'
    assert_includes bitmap_msg, 'bitmap glyphs detected'

    rendered = LaTeXCompileFormat.render(
      { file: 'paper.tex', line: 3, tier: 'errors', category: :missing_dollar,
        message: 'Missing $ inserted.', token: "Literal '$' in '$5'; escape as '\\$'",
        hint: "Literal '$' in '$5'; escape as '\\$'" },
      color: false
    )
    assert_equal 1, rendered.scan("Literal '$'").size

    io = StringIO.new
    alerts = (1..8).map { |i| { file: 'paper.tex', line: i, tier: 'alerts', message: "Overfull \\hbox (#{i}pt too wide)" } }
    errors = [{ file: 'paper.tex', line: 1, tier: 'errors', message: 'Undefined control sequence.' }]
    Leeni::AgentPresenter.new(all: true).render_diagnostics(errors: errors, alerts: alerts, io: io)
    refute_includes io.string, 'more '
  end

  def test_emacs_duplicate_label_includes_line_and_multi_primary_cascades
    Dir.chdir(@dir) do
      File.write('paper.tex', "\\documentclass{article}\\begin{document}x\\end{document}\n")
      b = legacy_builder('paper.tex', { emacs: true })
      alerts = b.diagnostics.send(:build_duplicate_label_alerts, 'sec:a', [{ file: 'paper.tex', line: 12 }], 0)
      assert_includes alerts.first[:text], 'on input line 12'

      errors = [
        { file: 'paper.tex', line: 5, catalog_id: :improper_hyphenation, text: 'p1' },
        { file: 'paper.tex', line: 5, catalog_id: :undefined_control_sequence, text: 'c1' },
        { file: 'paper.tex', line: 9, catalog_id: :improper_hyphenation, text: 'p2' },
        { file: 'paper.tex', line: 9, catalog_id: :undefined_control_sequence, text: 'c2' }
      ]
      kept = b.diagnostics.send(:suppress_hyphenation_cascades, errors)
      assert_equal(%w[p1 p2], kept.map { |e| e[:text] })
    end
  end

  def test_log_file_pattern_and_track_log_file_hardening
    refute_match LaTeXDiagnostics::LOG_FILE_PATTERN, '("utf8")'
    assert_match LaTeXDiagnostics::LOG_FILE_PATTERN, '("./dir/my paper.tex"'
    assert_match LaTeXDiagnostics::LOG_FILE_PATTERN, '(./frame.vrb'
    assert_match LaTeXDiagnostics::LOG_FILE_PATTERN, '(./helper.lua'

    diag = LeeniDiagnosticEngine.new(LeeniDiagnosticEngine::BuildContext.new(filename: 'main.tex', bfilename: 'main', options: {}))
    stack = ['main.tex']
    diag.send(:track_log_file, '))))', stack)
    assert_equal ['main.tex'], stack, 'bottom @filename must never be popped'
    diag.send(:track_log_file, 'l.12 (./not_a_real_open.tex', stack)
    assert_equal ['main.tex'], stack, 'l.N context lines must not alter file stack'
    refute_includes LatexBuilder.included_modules, LaTeXDiagnostics
  end
end
