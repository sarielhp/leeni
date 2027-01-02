# frozen_string_literal: true

require_relative 'test_env'
require_relative 'leeni_test_support'
require 'fileutils'
require 'json'
require 'open3'
require 'tmpdir'

# Unit tests for ZED_TERM link suppression, doc_url enrichment,
# LeeniDiagnosticsSnapshot, and the `l --diagnostics` CLI viewer.
class TestDiagnosticsSnapshot < LeeniTestBase
  def setup
    super
    @dir = Dir.mktmpdir('leeni-snap-unit-')
    @build_dir = File.join(@dir, 'build')
    FileUtils.mkdir_p(@build_dir)
  end

  def teardown
    FileUtils.rm_rf(@dir) if @dir
    super
  end

  def test_zed_term_disables_osc8_links_unless_explicit
    orig_zed = ENV.fetch('ZED_TERM', nil)
    orig_kitty = ENV.fetch('KITTY_WINDOW_ID', nil)
    ENV['ZED_TERM'] = 'true'
    ENV['KITTY_WINDOW_ID'] = '1'
    $stdout.stub(:tty?, true) do
      assert_equal false, LatexCLI.determine_links_enabled({})
      assert_equal true, LatexCLI.determine_links_enabled(link: true)
      assert_equal false, LatexCLI.determine_links_enabled(link: false)
    end
  ensure
    orig_zed.nil? ? ENV.delete('ZED_TERM') : ENV['ZED_TERM'] = orig_zed
    orig_kitty.nil? ? ENV.delete('KITTY_WINDOW_ID') : ENV['KITTY_WINDOW_ID'] = orig_kitty
  end

  def test_normalize_diagnostic_includes_doc_url_when_known
    engine = LeeniDiagnosticEngine.new('paper.tex', junk_dir: @build_dir, options: {})
    known = Leeni::DiagnosticItem.new(
      file: 'paper.tex', line: 3, text: 'Undefined control sequence.',
      tier: 'errors', category: :undefined_control_sequence
    )
    rec = engine.normalize_diagnostic(known, 'errors')
    assert_match(%r{\Ahttps://sarielhp\.github\.io/leeni/errors/}, rec[:doc_url].to_s)

    generic = Leeni::DiagnosticItem.new(
      file: 'paper.tex', line: 4, text: 'Plain message',
      tier: 'warnings', category: :generic
    )
    refute engine.normalize_diagnostic(generic, 'warnings').key?(:doc_url)
  end

  def test_filename_for_isolates_distinct_stems
    names = %w[paper.tex slides.tex a-b.tex a_b.tex].map { |f| LeeniDiagnosticsSnapshot.filename_for(f) }
    assert_equal names.uniq.size, names.size
    names.each { |n| assert_match(/\Adiagnostics\.[a-zA-Z0-9._-]+\.[0-9a-f]{8}\.json\z/, n) }
  end

  def test_write_read_round_trip_and_invalid_inputs
    payload = LeeniDiagnosticsSnapshot.build_payload(
      project_dir: @dir, main_file: 'paper.tex', build_dir: @build_dir,
      engine: 'lualatex', pdf_path: nil, status: 'failed', success: false, exit_code: 1,
      final_profile: false, sources: ['paper.tex'],
      records_by_tier: { errors: [{ file: 'paper.tex', line: 2, tier: 'errors', message: 'boom' }] }
    )
    LeeniDiagnosticsSnapshot.write!(build_dir: @build_dir, main_file: 'paper.tex', payload: payload)
    read_back = LeeniDiagnosticsSnapshot.read(@build_dir, 'paper.tex')
    assert_equal 1, read_back['format']
    assert_match(/\A[0-9a-f]{32}\z/, read_back['build_id'])
    assert_equal({ 'errors' => 1, 'alerts' => 0, 'warnings' => 0, 'whatevers' => 0 }, read_back['summary'])
    assert_equal ['paper.tex'], read_back['sources']

    snap_path = LeeniDiagnosticsSnapshot.path(@build_dir, 'paper.tex')
    File.write(snap_path, '{broken json')
    assert_nil LeeniDiagnosticsSnapshot.read(@build_dir, 'paper.tex')

    File.write(snap_path, JSON.generate(format: 99, diagnostics: []))
    assert_nil LeeniDiagnosticsSnapshot.read(@build_dir, 'paper.tex')
  end

  def test_skip_rules_and_no_double_prefix_on_subdir_resolution
    assert LeeniDiagnosticsSnapshot.skip?({}, File.join(@dir, 'missing_dir'))
    assert LeeniDiagnosticsSnapshot.skip?({}, nil)
    %i[zip zip_alone verify sandbox arxiv make_indep dry_run analyze_log bib_missing deps].each do |flag|
      assert LeeniDiagnosticsSnapshot.skip?({ flag => true }, @build_dir), "Expected skip for #{flag}"
    end
    refute LeeniDiagnosticsSnapshot.skip?({}, @build_dir)

    sub = File.join(@dir, 'sub')
    FileUtils.mkdir_p(sub)
    tex = File.join(sub, 'paper.tex')
    File.write(tex, "\\documentclass{article}\n\\begin{document}x\\end{document}\n")
    engine = LeeniDiagnosticEngine.new('paper.tex', junk_dir: @build_dir, options: {})
    Dir.chdir(@dir) do
      rel, abs = engine.resolve_diagnostic_paths({ file: 'paper.tex' }, sub)
      assert_equal 'paper.tex', rel
      assert_equal File.realpath(tex), abs
    end
  end

  def test_diagnostics_cli_modes_and_exit_codes
    setup_sample_snapshot
    assert_missing_and_clash_exits
    assert_json_and_llm_modes
    assert_compile_score_and_human_modes
  end

  def test_snapshot_sanitizes_file_and_handles_malformed_record_types
    rec = LeeniDiagnosticsViewer.symbolize_record(
      'index' => [], 'tier' => 'errors', 'file' => "\e]52;c;QUJD\abad.tex",
      'line' => {}, 'col' => [], 'doc_url' => "https://x\e]52;c;A\a", 'message' => 'boom'
    )
    assert_equal 0, rec[:index]
    assert_nil rec[:line]
    assert_nil rec[:col]
    refute_includes rec[:file], "\e"
    refute_includes rec[:doc_url], "\e"

    payload = {
      'format' => 1, 'project_dir' => @dir, 'main_file' => 'bad.tex', 'build_dir' => @build_dir,
      'engine' => 'xelatex', 'pdf_path' => 'bad.pdf', 'status' => 'failed', 'success' => false,
      'exit_code' => 1, 'final_profile' => false, 'sources' => ['bad.tex'],
      'diagnostics' => [
        { 'index' => 0, 'tier' => 'errors', 'file' => "\e]52;c;QUJD\abad.tex",
          'line' => 1, 'message' => 'boom' }
      ]
    }
    File.write(File.join(@dir, 'bad.tex'), "\\documentclass{article}\n")
    LeeniDiagnosticsSnapshot.write!(build_dir: @build_dir, main_file: 'bad.tex', payload: payload)

    out, err, st = Open3.capture3(BIN, '--diagnostics', '--no-color', '--junk-dir', 'build', 'bad.tex', chdir: @dir)
    assert_equal 1, st.exitstatus, err
    refute_includes out, "\e"
    assert_includes out, 'boom'
  end

  def test_clean_snapshot_exits_zero_and_werror_exits_one
    File.write(File.join(@dir, '.l.jsonc'), JSON.generate('junk_dir' => 'build'))
    File.write(File.join(@dir, 'clean.tex'), "\\documentclass{article}\n")
    payload = LeeniDiagnosticsSnapshot.build_payload(
      project_dir: @dir, main_file: 'clean.tex', build_dir: @build_dir,
      engine: 'xelatex', pdf_path: 'clean.pdf', status: 'ok', success: true, exit_code: 0,
      final_profile: false, sources: ['clean.tex'],
      records_by_tier: { warnings: [{ file: 'clean.tex', line: 1, tier: 'warnings', message: 'minor warning' }] }
    )
    LeeniDiagnosticsSnapshot.write!(build_dir: @build_dir, main_file: 'clean.tex', payload: payload)

    _, _, st_ok = Open3.capture3(BIN, '--diagnostics', '--no-color', 'clean.tex', chdir: @dir)
    assert_equal 0, st_ok.exitstatus

    _, _, st_w = Open3.capture3(BIN, '--diagnostics', '-W', '--no-color', 'clean.tex', chdir: @dir)
    assert_equal 1, st_w.exitstatus
  end

  def test_stopped_snapshot_score_mode_emits_stopped_note
    File.write(File.join(@dir, 'stopped.tex'), "\\documentclass{article}\n")
    payload = LeeniDiagnosticsSnapshot.build_payload(
      project_dir: @dir, main_file: 'stopped.tex', build_dir: @build_dir,
      engine: 'xelatex', pdf_path: nil, status: 'failed', success: false, exit_code: 1,
      final_profile: false, sources: ['stopped.tex'],
      records_by_tier: { errors: [{ file: 'stopped.tex', line: 1, tier: 'errors', message: 'boom' }] }
    )
    payload[:stopped_after_errors] = 5
    LeeniDiagnosticsSnapshot.write!(build_dir: @build_dir, main_file: 'stopped.tex', payload: payload)

    out, err, st = Open3.capture3(BIN, '--diagnostics', '-s', '--no-color', '--junk-dir', 'build', 'stopped.tex', chdir: @dir)
    assert_equal 1, st.exitstatus, err
    assert_match(/Errors:\s*1\b/i, out)
    assert_includes out, 'stopped after 5 errors'
  end

  def test_subdir_relative_junk_dir_multi_json_sanitization_and_clashes
    sub = File.join(@dir, 'sub')
    sub_build = File.join(sub, 'build')
    FileUtils.mkdir_p(sub_build)
    File.write(File.join(sub, '.l.jsonc'), JSON.generate('junk_dir' => 'build'))
    File.write(File.join(sub, 'a.tex'), "\\documentclass{article}\n")
    File.write(File.join(sub, 'b.tex'), "\\documentclass{article}\n")
    %w[a.tex b.tex].each do |name|
      payload = LeeniDiagnosticsSnapshot.build_payload(
        project_dir: sub, main_file: name, build_dir: sub_build,
        engine: 'xelatex', pdf_path: name.sub('.tex', '.pdf'), status: 'ok', success: true, exit_code: 0,
        final_profile: false, sources: [name],
        records_by_tier: { warnings: [{ file: name, line: 1, tier: 'warnings', message: "bad \e]52;c;AAAA\a msg" }] }
      )
      LeeniDiagnosticsSnapshot.write!(build_dir: sub_build, main_file: name, payload: payload)
    end

    # Relative junk_dir in sub/.l.jsonc resolved against sub/, not caller cwd
    out_sub, _, st_sub = Open3.capture3(BIN, '--diagnostics', '--no-color', 'sub/a.tex', chdir: @dir)
    assert_equal 0, st_sub.exitstatus
    refute_includes out_sub, "\e]52;"

    # Multi-target --diagnostics --json emits a single valid JSON array
    out_json, _, st_json = Open3.capture3(BIN, '--diagnostics', '--json', 'sub/a.tex', 'sub/b.tex', chdir: @dir)
    assert_equal 0, st_json.exitstatus
    parsed = JSON.parse(out_json)
    assert_instance_of Array, parsed
    assert_equal 2, parsed.size

    # Clashes no longer shadowed by WORKFLOW_CLASHES.find or missing clashes_with_config_save
    [[%w[--diagnostics --make-indep], '--make-indep'],
     [%w[--analyze-log x.log --clean-only], '--clean-only'],
     [%w[-I --config-save], '--config-save']].each do |args, expected|
      _, err, st = Open3.capture3(BIN, *args, chdir: @dir)
      assert_equal 2, st.exitstatus, args.inspect
      assert_includes err, expected
    end

    # build_items keeps err_block for errors and type for overfull_hbox hints
    engine = LeeniDiagnosticEngine.new('a.tex', junk_dir: sub_build, options: {})
    err_item = LeeniDiagnosticsViewer.build_items(engine, [{ file: 'a.tex', line: 3, message: 'Undefined' }], :errors).first
    assert_equal ['Undefined'], err_item[:err_block]
    hbox_item = LeeniDiagnosticsViewer.build_items(
      engine,
      [{ file: 'a.tex', line: 4, category: :overfull_hbox, message: 'Overfull', hint: 'reword' }],
      :warnings
    ).first
    assert_equal :overfull_hbox, hbox_item[:type]
  end

  def test_diagnostics_directory_target_resolves_subdir_snapshot
    sub = File.join(@dir, 'sub')
    sub_build = File.join(sub, 'build')
    FileUtils.mkdir_p([@build_dir, sub_build])
    File.write(File.join(@dir, '.l.jsonc'), JSON.generate('junk_dir' => 'build'))
    File.write(File.join(sub, '.l.jsonc'), JSON.generate('junk_dir' => 'build'))
    File.write(File.join(@dir, 'paper.tex'), "\\documentclass{article}\n")
    File.write(File.join(sub, 'paper.tex'), "\\documentclass{article}\n")

    parent_payload = LeeniDiagnosticsSnapshot.build_payload(
      project_dir: @dir, main_file: 'paper.tex', build_dir: @build_dir,
      engine: 'xelatex', pdf_path: 'paper.pdf', status: 'ok', success: true, exit_code: 0,
      final_profile: false, sources: ['paper.tex'], records_by_tier: {}
    )
    sub_payload = LeeniDiagnosticsSnapshot.build_payload(
      project_dir: sub, main_file: 'paper.tex', build_dir: sub_build,
      engine: 'xelatex', pdf_path: nil, status: 'failed', success: false, exit_code: 1,
      final_profile: false, sources: ['paper.tex'],
      records_by_tier: { errors: [{ file: 'paper.tex', line: 1, tier: 'errors', message: 'SUBDIR_ERR' }] }
    )
    LeeniDiagnosticsSnapshot.write!(build_dir: @build_dir, main_file: 'paper.tex', payload: parent_payload)
    LeeniDiagnosticsSnapshot.write!(build_dir: sub_build, main_file: 'paper.tex', payload: sub_payload)

    out, err, st = Open3.capture3(BIN, '--diagnostics', '--no-color', 'sub', chdir: @dir)
    assert_equal 1, st.exitstatus, err
    assert_includes out, 'SUBDIR_ERR'
  end

  def test_single_pass_clashes_are_order_independent
    [%w[-u -b paper.tex], %w[-b -u paper.tex], %w[-u -n 3 paper.tex], %w[-n 3 -u paper.tex]].each do |args|
      _, err, st = Open3.capture3(BIN, *args, chdir: @dir)
      assert_equal 2, st.exitstatus, "expected exit 2 for #{args.inspect}"
      assert_includes err, 'single-pass'
    end
  end

  private

  def setup_sample_snapshot
    File.write(File.join(@dir, '.l.jsonc'), JSON.generate('junk_dir' => 'build'))
    File.write(File.join(@dir, 'paper.tex'), "\\documentclass{article}\n\\begin{document}\n\\bad\n\\end{document}\n")
    records = {
      errors: [{ file: 'paper.tex', abs_path: File.realpath(File.join(@dir, 'paper.tex')),
                 line: 3, tier: 'errors', category: 'undefined_control_sequence',
                 message: 'Undefined control sequence.', token: '\\bad',
                 doc_url: 'https://sarielhp.github.io/leeni/errors/02_undefined_control_sequence/' }],
      alerts: [{ file: 'paper.tex', line: 3, tier: 'alerts', category: 'overfull_hbox_alert',
                 message: 'Overfull \\hbox (30pt too wide)' }],
      warnings: [{ file: 'paper.tex', line: 3, tier: 'warnings', category: 'undefined_reference',
                   message: "LaTeX Warning: Reference `sec:x' undefined on input line 3." }],
      whatevers: [{ file: 'paper.tex', line: 3, tier: 'whatevers', category: 'underfull_hbox',
                    message: 'Underfull \\hbox (badness 10000)' }]
    }
    payload = LeeniDiagnosticsSnapshot.build_payload(
      project_dir: @dir, main_file: 'paper.tex', build_dir: @build_dir,
      engine: 'xelatex', pdf_path: nil, status: 'failed', success: false, exit_code: 1,
      final_profile: false, sources: ['paper.tex'], records_by_tier: records
    )
    LeeniDiagnosticsSnapshot.write!(build_dir: @build_dir, main_file: 'paper.tex', payload: payload)
  end

  def assert_missing_and_clash_exits
    empty_dir = File.join(@dir, 'empty')
    FileUtils.mkdir_p(empty_dir)
    File.write(File.join(empty_dir, 'other.tex'), "\\documentclass{article}\n")

    out, err, st = Open3.capture3(BIN, '--diagnostics', 'other.tex', chdir: empty_dir)
    assert_equal 3, st.exitstatus
    assert_empty out
    assert_includes err, 'no saved diagnostics'

    out_j, _, st_j = Open3.capture3(BIN, '--diagnostics', '--json', 'other.tex', chdir: empty_dir)
    assert_equal 3, st_j.exitstatus
    assert_equal 3, JSON.parse(out_j)['exit_code']

    _, clash_err, clash_st = Open3.capture3(BIN, '--diagnostics', '--analyze-log', '-', chdir: @dir)
    assert_equal 2, clash_st.exitstatus
    assert_includes clash_err, 'cannot be combined'
  end

  def assert_json_and_llm_modes
    out, err, st = Open3.capture3(BIN, '--diagnostics', '--json', 'paper.tex', chdir: @dir)
    assert_equal 1, st.exitstatus
    assert_empty err
    data = JSON.parse(out)
    assert_equal false, data['success']
    assert_equal 1, data['summary']['errors']
    assert_equal 1, data['summary']['warnings']
    assert_match(%r{sarielhp\.github\.io/leeni}, data['diagnostics'].first['doc_url'])

    out_llm, err_llm, st_llm = Open3.capture3(BIN, '--diagnostics', '--llm', 'paper.tex', chdir: @dir)
    assert_equal 1, st_llm.exitstatus
    assert_empty out_llm
    assert_includes err_llm, 'paper.tex:3: error:'
  end

  def assert_compile_score_and_human_modes
    _, err_cc, st_cc = Open3.capture3(BIN, '--diagnostics', '-cc', '--no-color', '-a', 'paper.tex', chdir: @dir)
    assert_equal 1, st_cc.exitstatus
    assert_includes err_cc, 'paper.tex:3: error:'
    assert_includes err_cc, 'warning: [alert]'

    out_s, _, st_s = Open3.capture3(BIN, '--diagnostics', '-s', '--no-color', 'paper.tex', chdir: @dir)
    assert_equal 1, st_s.exitstatus
    assert_includes out_s, 'Errors: 1'

    out_h, _, st_h = Open3.capture3(BIN, '--diagnostics', '--no-color', '-a', '-x', 'paper.tex', chdir: @dir)
    assert_equal 1, st_h.exitstatus
    assert_includes out_h, 'Diagnostic Explanation'
    assert_includes out_h, 'Underfull'

    out_e, _, st_e = Open3.capture3(BIN, '--diagnostics', '--no-color', '--errors-only', 'paper.tex', chdir: @dir)
    assert_equal 1, st_e.exitstatus
    refute_includes out_e, 'Underfull'
  end
end
