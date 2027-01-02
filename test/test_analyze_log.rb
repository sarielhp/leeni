# frozen_string_literal: true

require_relative 'test_env'
require_relative 'leeni_test_support'
require 'fileutils'
require 'json'
require 'open3'
require 'stringio'
require 'tmpdir'

# Tests for --analyze-log [FILE] and stdin piping.
class TestAnalyzeLog < LeeniTestBase
  ERROR_LOG = <<~LOG
    This is LuaHBTeX, Version 1.18.0 (TeX Live 2026)
    (./paper.tex
    ./paper.tex:3: Undefined control sequence.
    l.3 \\typodCommand
    )
  LOG

  WARNING_LOG = <<~LOG
    This is LuaHBTeX, Version 1.18.0 (TeX Live 2026)
    (./paper.tex
    LaTeX Warning: Reference `sec:missing' on page 1 undefined on input line 3.
    Overfull \\hbox (12.5pt too wide) in paragraph at lines 3--3
    Output written on paper.pdf (1 page).
    )
  LOG

  CLEAN_LOG = <<~LOG
    This is LuaHBTeX, Version 1.18.0 (TeX Live 2026)
    (./paper.tex
    Output written on paper.pdf (1 page).
    )
  LOG

  def setup
    super
    @dir = Dir.mktmpdir('leeni-analyze-log-')
  end

  def teardown
    FileUtils.rm_rf(@dir) if @dir
    super
  end

  def test_analyze_log_file_with_source_context_and_pretty_output
    File.write(File.join(@dir, 'paper.tex'), "\\documentclass{article}\n\\begin{document}\n\\typodCommand\n\\end{document}\n")
    log_file = File.join(@dir, 'run.log')
    File.write(log_file, ERROR_LOG)

    out, err, status = Open3.capture3(BIN, '--no-color', '--analyze-log', log_file, 'paper.tex', chdir: @dir)
    assert_equal 1, status.exitstatus
    combined = out + err
    assert_includes combined, 'paper.tex'
    assert_includes combined, 'Undefined control sequence'
    assert_includes combined, '\\typodCommand'
  end

  def test_analyze_log_piped_stdin_supports_explicit_dash_implicit_and_json_llm
    File.write(File.join(@dir, 'paper.tex'), "\\documentclass{article}\n\\begin{document}\n\\typodCommand\n\\end{document}\n")

    # 1. Explicit '-' with --json
    out, err, status = Open3.capture3(BIN, '--analyze-log', '-', '--json', 'paper.tex', stdin_data: ERROR_LOG, chdir: @dir)
    assert_equal 1, status.exitstatus
    assert_empty err
    parsed = JSON.parse(out)
    assert_equal false, parsed['success']
    assert_equal 1, parsed['summary']['errors']
    assert_equal 'undefined_control_sequence', parsed['diagnostics'].first['category']
    assert_equal '\\typodCommand', parsed['diagnostics'].first['token']

    # 2. Implicit stdin with target .tex right after --analyze-log (reclaimed into argv)
    out_llm, err_llm, status_llm = Open3.capture3(BIN, '--llm', '--analyze-log', 'paper.tex', stdin_data: ERROR_LOG, chdir: @dir)
    assert_equal 1, status_llm.exitstatus
    assert_includes(out_llm + err_llm, 'paper.tex:3:')
    assert_includes(out_llm + err_llm, '\\typodCommand')

    # 3. Implicit stdin with no target (auto-detects paper.tex in cwd)
    out_cc, err_cc, status_cc = Open3.capture3(BIN, '-cc', '--no-color', '--analyze-log', stdin_data: ERROR_LOG, chdir: @dir)
    assert_equal 1, status_cc.exitstatus
    assert_includes(out_cc + err_cc, 'paper.tex:3:')
  end

  def test_analyze_log_clean_and_warnings_and_werror_via_stdin
    File.write(File.join(@dir, 'paper.tex'), "\\documentclass{article}\n\\begin{document}\nHello\\end{document}\n")

    out, err, status = Open3.capture3(BIN, '--llm', '--analyze-log', stdin_data: CLEAN_LOG, chdir: @dir)
    assert_equal 0, status.exitstatus
    assert_empty out
    assert_empty err

    out_w, err_w, status_w = Open3.capture3(BIN, '--json', '--analyze-log', stdin_data: WARNING_LOG, chdir: @dir)
    assert_equal 0, status_w.exitstatus
    assert_empty err_w
    parsed = JSON.parse(out_w)
    assert_equal true, parsed['success']
    assert_operator parsed['summary']['warnings'], :>=, 1

    _, _, status_werr = Open3.capture3(BIN, '-W', '--no-color', '--analyze-log', stdin_data: WARNING_LOG, chdir: @dir)
    assert_equal 1, status_werr.exitstatus
  end

  def test_analyze_log_works_in_empty_directory_without_tex_files
    log_file = File.join(@dir, 'downloaded.log')
    File.write(log_file, ERROR_LOG)

    out, err, status = Open3.capture3(BIN, '--json', '--analyze-log', log_file, chdir: @dir)
    assert_equal 1, status.exitstatus
    assert_empty err
    parsed = JSON.parse(out)
    assert_equal false, parsed['success']
    assert_equal 'paper.tex', parsed['diagnostics'].first['file']
  end

  def test_analyze_log_missing_file_tty_stdin_and_config_save_clash
    out, err, status = Open3.capture3(BIN, '--json', '--analyze-log', 'no_such.log', chdir: @dir)
    assert_equal 1, status.exitstatus
    assert_empty err
    parsed = JSON.parse(out)
    assert_equal 'missing_file', parsed['diagnostics'].first['category']

    fake_tty = Struct.new(:tty_flag) { def tty? = tty_flag }.new(true)
    _, err_tty = capture_io do
      code = LeeniLogAnalyzer.run([], { analyze_log: '-' }, stdin: fake_tty)
      assert_equal 2, code
    end
    assert_includes err_tty, 'requires a log file path or piped stdin'

    _, err_clash, status_clash = Open3.capture3(BIN, '--analyze-log', 'x.log', '--config-save', chdir: @dir)
    assert_equal 2, status_clash.exitstatus
    assert_includes err_clash, '--config-save cannot be combined'
  end

  def test_analyze_log_score_mode_via_stdin
    out, _err, status = Open3.capture3(BIN, '-s', '--no-color', '--analyze-log', stdin_data: CLEAN_LOG, chdir: @dir)
    assert_equal 0, status.exitstatus
    assert_includes out, 'No errors/alerts/warnings.'

    out_err, _err2, status_err = Open3.capture3(BIN, '-s', '--no-color', '--analyze-log', stdin_data: ERROR_LOG, chdir: @dir)
    assert_equal 1, status_err.exitstatus
    assert_match(/Errors:\s*1/i, out_err)

    _, _, status_werr = Open3.capture3(BIN, '-s', '-W', '--no-color', '--analyze-log', stdin_data: WARNING_LOG, chdir: @dir)
    assert_equal 1, status_werr.exitstatus

    # --json with TTY stdin emits JSON usage error with matching exit_code 2
    fake_tty = Struct.new(:tty_flag) { def tty? = tty_flag }.new(true)
    json_out, = capture_io do
      assert_equal 2, LeeniLogAnalyzer.run([], { analyze_log: '-', json: true }, stdin: fake_tty)
    end
    parsed_tty = JSON.parse(json_out)
    assert_equal 'usage', parsed_tty['diagnostics'].first['category']
    assert_equal 2, parsed_tty['exit_code']

    # Nonexistent target directory returns clean error instead of Errno::ENOENT
    _, err_dir, st_dir = Open3.capture3(BIN, '--analyze-log', 'no_such_dir/paper.tex', stdin_data: CLEAN_LOG, chdir: @dir)
    assert_equal 1, st_dir.exitstatus
    refute_includes err_dir, 'Errno::ENOENT'
  end

  def test_infer_filename_strips_nul_and_dash_target_order
    inferred = LeeniLogAnalyzer.infer_filename_from_log("(\0evil.tex\n! Bad", '-')
    assert_equal 'evil.tex', inferred

    File.write(File.join(@dir, 'paper.tex'), "\\documentclass{article}\n\\begin{document}\n\\typodCommand\n\\end{document}\n")
    out, err, status = Open3.capture3(BIN, '--analyze-log', '--json', '-', 'paper.tex',
                                      stdin_data: ERROR_LOG, chdir: @dir)
    assert_equal 1, status.exitstatus, err
    assert_empty err
    parsed = JSON.parse(out)
    assert_equal 'paper.tex', parsed.dig('build', 'file')
  end

  def test_stopped_log_score_mode_emits_stopped_note_and_aligns_deduped_count
    stopped_log = <<~LOG
      This is XeTeX
      ./paper.tex:1: Undefined control sequence.
      l.1 \\foo
      ./paper.tex:1: Undefined control sequence.
      l.1 \\foo
      leeni: LaTeX pass stopped after 2 errors
    LOG
    out, _err, status = Open3.capture3(BIN, '-s', '--no-color', '--analyze-log', stdin_data: stopped_log, chdir: @dir)
    assert_equal 1, status.exitstatus
    assert_match(/Errors:\s*1\b/i, out)
    assert_includes out, 'stopped after 2 errors'

    engine = LeeniDiagnosticEngine.new('paper.tex', junk_dir: File.join(@dir, 'junk'), options: { color: false })
    analysis = engine.analyze_failed_log(stopped_log)
    summary = StringIO.new
    engine.report_error_summary(analysis, stopped_log, io: summary)
    assert_match(/Errors:\s*1\b/i, summary.string)

    empty_analysis = Leeni::DiagnosticAnalysis.new(errors: [], alerts: [], warnings: [], whatevers: [],
                                                   error_count: 0, brace_errors: [])
    fallback_summary = StringIO.new
    engine.report_error_summary(empty_analysis, '! Unclassified boom', io: fallback_summary)
    assert_match(/Errors:\s*1\b/i, fallback_summary.string)
  end
end
