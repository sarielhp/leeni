# frozen_string_literal: true

require_relative 'test_env'
require_relative 'leeni_test_support'
require 'fileutils'
require 'json'
require 'open3'
require 'tmpdir'

# Real-LaTeX integration tests for per-target diagnostic snapshots and
# `l --diagnostics` replay without recompiling.
class TestDiagnosticsSnapshotIntegration < LeeniTestBase
  def setup
    super
    @dir = Dir.mktmpdir('leeni-snap-int-')
  end

  def teardown
    FileUtils.rm_rf(@dir) if @dir
    super
  end

  def test_clean_build_snapshot_and_backfill_and_clean_removal
    File.write(File.join(@dir, 'sec.tex'), "Section body.\n")
    File.write(File.join(@dir, 'paper.tex'), <<~TEX)
      \\documentclass{article}
      \\begin{document}
      \\input{sec}
      \\end{document}
    TEX

    _, err, st = Open3.capture3(BIN, '--no-color', 'paper.tex', chdir: @dir)
    assert_equal 0, st.exitstatus, "Build failed: #{err}"

    out, err_q, st_q = Open3.capture3(BIN, '--diagnostics', '--json', 'paper.tex', chdir: @dir)
    assert_equal 0, st_q.exitstatus, "stderr: #{err_q}"
    data = JSON.parse(out)
    assert_equal true, data['success']
    assert_empty data['diagnostics']
    assert_includes data.dig('build', 'sources'), 'paper.tex'
    assert_includes data.dig('build', 'sources'), 'sec.tex'

    snap_file = LeeniDiagnosticsSnapshot.path(data.dig('build', 'build_dir'), 'paper.tex')
    FileUtils.rm_f(snap_file)
    refute File.exist?(snap_file)

    # Cached up-to-date build must backfill the missing snapshot.
    _, _, st_cached = Open3.capture3(BIN, '--no-color', 'paper.tex', chdir: @dir)
    assert_equal 0, st_cached.exitstatus
    assert File.exist?(snap_file), 'Expected cached build to backfill snapshot'
    assert_equal 'up_to_date', JSON.parse(File.read(snap_file))['status']

    # l -C removes the snapshot so l --diagnostics reports missing (exit 3).
    _, _, st_clean = Open3.capture3(BIN, '-C', 'paper.tex', chdir: @dir)
    assert_equal 0, st_clean.exitstatus
    _, _, st_after = Open3.capture3(BIN, '--diagnostics', 'paper.tex', chdir: @dir)
    assert_equal 3, st_after.exitstatus
  end

  def test_error_build_and_errors_only_saves_all_tiers
    File.write(File.join(@dir, 'bad.tex'), <<~TEX)
      \\documentclass{article}
      \\begin{document}
      \\undefinedsnapcmd
      \\end{document}
    TEX

    _, _, st = Open3.capture3(BIN, '--no-color', 'bad.tex', chdir: @dir)
    assert_equal 1, st.exitstatus

    out, _, st_q = Open3.capture3(BIN, '--diagnostics', '--json', 'bad.tex', chdir: @dir)
    assert_equal 1, st_q.exitstatus
    data = JSON.parse(out)
    first = data['diagnostics'].first
    assert_equal 'errors', first['tier']
    assert_equal File.realpath(File.join(@dir, 'bad.tex')), first['abs_path']
    assert_match(%r{sarielhp\.github\.io/leeni}, first['doc_url'])

    _, err_llm, st_llm = Open3.capture3(BIN, '--diagnostics', '--llm', 'bad.tex', chdir: @dir)
    assert_equal 1, st_llm.exitstatus
    assert_match(/bad\.tex:3(?::\d+)?: error:/, err_llm)

    File.write(File.join(@dir, 'warn.tex'), <<~TEX)
      \\documentclass{article}
      \\begin{document}
      Missing ref \\ref{sec:nope}.
      \\end{document}
    TEX
    _, _, st_w = Open3.capture3(BIN, '--errors-only', '--no-color', 'warn.tex', chdir: @dir)
    assert_equal 0, st_w.exitstatus

    out_all, _, st_all = Open3.capture3(BIN, '--diagnostics', '-a', '--no-color', 'warn.tex', chdir: @dir)
    assert_equal 0, st_all.exitstatus
    assert_includes out_all, 'sec:nope'
  end

  def test_multi_root_isolation_and_subdir_abs_path
    File.write(File.join(@dir, 'paper.tex'), <<~TEX)
      \\documentclass{article}
      \\begin{document}
      Paper one.
      \\end{document}
    TEX
    File.write(File.join(@dir, 'slides.tex'), <<~TEX)
      \\documentclass{article}
      \\begin{document}
      \\slidesmissingcmd
      \\end{document}
    TEX
    _, _, st1 = Open3.capture3(BIN, '--no-color', 'paper.tex', chdir: @dir)
    assert_equal 0, st1.exitstatus
    _, _, st2 = Open3.capture3(BIN, '--no-color', 'slides.tex', chdir: @dir)
    assert_equal 1, st2.exitstatus

    _, _, st_p = Open3.capture3(BIN, '--diagnostics', 'paper.tex', chdir: @dir)
    assert_equal 0, st_p.exitstatus
    _, _, st_s = Open3.capture3(BIN, '--diagnostics', 'slides.tex', chdir: @dir)
    assert_equal 1, st_s.exitstatus

    sub = File.join(@dir, 'sub')
    FileUtils.mkdir_p(sub)
    sub_tex = File.join(sub, 'note.tex')
    File.write(sub_tex, <<~TEX)
      \\documentclass{article}
      \\begin{document}
      \\subbadcmd
      \\end{document}
    TEX
    _, _, st_sub = Open3.capture3(BIN, '--no-color', 'sub/note.tex', chdir: @dir)
    assert_equal 1, st_sub.exitstatus
    out_sub, = Open3.capture3(BIN, '--diagnostics', '--json', 'sub/note.tex', chdir: @dir)
    abs = JSON.parse(out_sub)['diagnostics'].first['abs_path']
    assert_equal File.realpath(sub_tex), abs
  end
end
