#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative 'test_env'
require_relative 'leeni_test_support'
require 'fileutils'
require 'tmpdir'

# Regression tests for Commit 4 security hardening: TeX filename injection,
# aux seeding bounds, terminal escape sanitization, revtex4 confinement,
# and symlink confinement in packaging/sources/report/metadata/relatex.
class TestSecurityHardening < LeeniTestBase
  def setup
    super
    @dir = Dir.mktmpdir('leeni-sec-')
    @outside = Dir.mktmpdir('leeni-sec-out-')
    @secret = File.join(@outside, 'secret.txt')
    File.write(@secret, "TOP-SECRET\n")
  end

  def teardown
    FileUtils.rm_rf(@dir) if @dir
    FileUtils.rm_rf(@outside) if @outside
    super
  end

  def test_build_latex_pass_cmd_uses_detokenize_and_rejects_unsafe_filenames
    Dir.chdir(@dir) do
      File.write('paper.tex', "\\documentclass{article}\\begin{document}ok\\end{document}\n")
      builder = legacy_builder('paper.tex', { engine: 'pdflatex' })
      LaTeXUtils.stub(:command_available?, true) { builder.send(:setup_environment) }
      cmd = builder.send(:build_latex_pass_cmd)
      assert_includes cmd, '-jobname=paper'
      assert_match(/\\detokenize\{paper\.tex\}/, cmd.last)

      bad_name = 'evil"}\immediate\write18{id}.tex'
      File.write(bad_name, "\\documentclass{article}\\begin{document}x\\end{document}\n")
      bad_builder = legacy_builder(bad_name, { engine: 'pdflatex' })
      LaTeXUtils.stub(:command_available?, true) { bad_builder.send(:setup_environment) }
      assert_raises(ArgumentError) { bad_builder.send(:build_latex_pass_cmd) }
    end
  end

  def test_seed_missing_aux_caps_count_and_rejects_backslashes_and_symlinks
    Dir.chdir(@dir) do
      File.write('paper.tex', "\\documentclass{article}\\begin{document}x\\end{document}\n")
      builder = legacy_builder('paper.tex', { engine: 'pdflatex' })
      junk = builder.instance_variable_get(:@junk_dir)
      FileUtils.mkdir_p(junk)
      File.symlink(@secret, File.join(junk, 'sym.aux'))

      refute builder.send(:seed_missing_aux, "! LaTeX Error: File `sym.aux' not found.\n")
      refute builder.send(:seed_missing_aux, "! LaTeX Error: File `a\\b.aux' not found.\n")
      assert_equal "TOP-SECRET\n", File.read(@secret)

      seeded_count = 0
      (1..25).each do |i|
        seeded_count += 1 if builder.send(:seed_missing_aux, "! LaTeX Error: File `ch#{i}.aux' not found.\n")
      end
      assert_equal LatexBuildRuntime::MAX_SEEDED_AUX, seeded_count
    end
  end

  def test_terminal_sanitization_strips_osc8_and_csi_injections
    evil = "hello \e]8;;https://evil.example/\e\\click\e]8;;\e\\ \e[31mred\e[0m\r\n"
    cleaned = LaTeXUtils.sanitize_terminal_text(evil)
    refute_includes cleaned, "\e]8;;"
    refute_includes cleaned, "\e["
    assert_includes cleaned, 'hello'
    assert_includes cleaned, 'click'

    Dir.chdir(@dir) do
      File.write('paper.tex', "\\documentclass{article}\\begin{document}x\\end{document}\n")
      diag = legacy_builder('paper.tex', { color: true, link: true }).diagnostics
      safe_link = diag.send(:format_terminal_link, 'paper.tex', '1', "bad\e]8;;https://evil.example/\e\\")
      refute_includes safe_link, 'https://evil.example/'

      highlighted = diag.send(:highlight_line_numbers, "line 1 \e]8;;https://evil.example/\e\\x\e]8;;\e\\", :red)
      refute_includes highlighted, 'https://evil.example/'
    end
  end

  def test_revtex4_files_used_by_fls_rejects_non_revtex_files
    tree = File.join(@dir, 'texmf')
    revtex_dir = File.join(tree, 'tex', 'latex', 'revtex4')
    other_dir = File.join(tree, 'tex', 'latex', 'other')
    FileUtils.mkdir_p([revtex_dir, other_dir])
    ok_cls = File.join(revtex_dir, 'revtex4-2.cls')
    bad_txt = File.join(revtex_dir, 'notes.txt')
    bad_other = File.join(other_dir, 'evil.sty')
    File.write(ok_cls, '')
    File.write(bad_txt, '')
    File.write(bad_other, '')

    fls = File.join(@dir, 'paper.fls')
    File.write(fls, "INPUT #{ok_cls}\nINPUT #{bad_txt}\nINPUT #{bad_other}\n")

    found = LaTeXCompatibility.files_used_by_fls(fls, { revtex4: { 'texmf_dirs' => [tree] } })
    assert_equal [File.realpath(ok_cls)], found
  end

  def test_packaging_and_source_helpers_refuse_escaping_symlinks
    Dir.chdir(@dir) do
      FileUtils.mkdir_p('figs')
      File.write('figs/ok.pdf', '%PDF-1.4')
      File.symlink(@secret, 'figs/leak.pdf')
      File.symlink(@secret, 'leak.sty')

      stage = File.join(@dir, 'stage')
      FileUtils.mkdir_p(stage)
      LaTeXPackagingShared.copy_preserving_path('figs', stage, recursive: true)
      assert File.file?(File.join(stage, 'figs', 'ok.pdf'))
      refute File.exist?(File.join(stage, 'figs', 'leak.pdf'))

      junk = File.join(@dir, 'junk')
      FileUtils.mkdir_p(junk)
      fls = File.join(junk, 'paper.fls')
      File.write(fls, "INPUT ./paper.tex\nINPUT ./leak.sty\nINPUT ../../etc/passwd.sty\n")
      File.write('paper.tex', "\\documentclass{article}\\begin{document}x\\end{document}\n")

      files = LeeniDocumentSources.load(fls, junk_dir: junk).project_files
      assert_includes files, 'paper.tex'
      refute_includes files, 'leak.sty'

      builder = legacy_builder('paper.tex', { engine: 'pdflatex' })
      builder.instance_variable_set(:@junk_dir, junk)
      arxiv = LatexArxivPackager.new(builder, {})
      style_stage = File.join(@dir, 'style_stage')
      FileUtils.mkdir_p(style_stage)
      arxiv.send(:stage_local_styles, style_stage)
      refute File.exist?(File.join(style_stage, 'leak.sty'))
    end
  end

  def test_meta_extractor_and_relatex_refuse_symlink_outputs
    Dir.chdir(@dir) do
      meta_link = File.join(@dir, 'paper_meta.txt')
      File.symlink(@secret, meta_link)
      _, meta_err = capture_io { refute LaTeXMetaExtractor.write_meta_file(meta_link, 'overwritten') }
      assert_includes meta_err, 'symlink'
      assert_equal "TOP-SECRET\n", File.read(@secret)

      junk = File.join(@dir, 'junk')
      FileUtils.mkdir_p(junk)
      File.symlink(@secret, LeeniRelatexSynctex.log_path(junk))
      _, err = capture_io { assert_nil LeeniRelatexSynctex.spawn({}, junk, 'paper.tex') }
      assert_includes err, 'symlink'
      assert_equal "TOP-SECRET\n", File.read(@secret)
    end
  end

  def test_file_uri_handles_invalid_utf8_query_and_windows_drives
    bad_utf8 = File.join(@dir, "caf\xe9.tex".b)
    uri = LeeniPlatform.file_uri(bad_utf8)
    assert uri.start_with?('file:///')
    assert_includes uri, '%E9'

    query_uri = LeeniPlatform.file_uri(File.join(@dir, 'a b?c#d.tex'))
    assert_includes query_uri, 'a%20b%3Fc%23d.tex'

    return unless LeeniPlatform.windows?

    assert LeeniPlatform.file_uri('C:/Users/me/doc.tex').start_with?('file:///C:/')
  end

  def test_symlink_in_absolute_path_and_workspace_resolve
    link_dir = File.join(@outside, 'link_to_dir')
    File.symlink(@dir, link_dir)
    assert LeeniPlatform.symlink_in_path?(File.join(link_dir, 'sub'))
    assert_raises(SystemExit) do
      capture_io { LeeniBuildWorkspace.resolve(@dir, File.join(link_dir, 'sub')) }
    end
  end

  def test_backups_configs_and_unsafe_hash_filename
    Dir.chdir(@dir) do
      junk = File.join(@dir, 'junk')
      FileUtils.mkdir_p(junk)
      prev_bbl = File.join(junk, 'paper.bbl')
      File.write(prev_bbl, '\\bibitem{a} A')
      File.symlink(@secret, File.join(@dir, 'paper.bbl.bak'))
      builder = legacy_builder('paper.tex', {})
      builder.instance_variable_set(:@junk_dir, junk)
      bib = LaTeXBibManager.new(builder)
      bib.send(:preserve_bibliography_backup, prev_bbl, 'paper.bbl')
      assert_equal "TOP-SECRET\n", File.read(@secret)

      File.symlink(@secret, File.join(@dir, '.l.jsonc'))
      capture_io { LaTeXConfig.create_local_template!(@dir) }
      assert_equal "TOP-SECRET\n", File.read(@secret)

      vscode = File.join(@dir, '.vscode')
      FileUtils.mkdir_p(vscode)
      File.symlink(@secret, File.join(vscode, 'settings.json'))
      assert_raises(Errno::ELOOP) { LaTeXConfig.write_vscode_settings!(vscode) }
      assert_equal "TOP-SECRET\n", File.read(@secret)

      updated = LaTeXConfig.update_nested_jsonc_key("{\n  \"engine\": \"xelatex\"\n}\n", 'zip', 'dir', 'C:\\Users\\me')
      assert_equal 'C:\\Users\\me', LaTeXConfig.parse_jsonc(updated)['zip']['dir']

      assert_match LatexBuildRuntime::UNSAFE_TEX_FILENAME, 'my_#1.tex'
    end
  end

  def test_copy_tree_confined_quarantine_and_snapshot_guards
    styles = File.join(@dir, 'styles')
    FileUtils.mkdir_p(styles)
    File.write(File.join(styles, 'ok.sty'), "% ok\n")
    File.symlink('..', File.join(styles, 'loop'))
    dest = File.join(@outside, 'dest')
    LaTeXPackagingShared.copy_tree_confined(styles, dest, File.realpath(@dir))
    assert_path_exists File.join(dest, 'ok.sty')

    File.symlink(@secret, File.join(@dir, 'evil.tex'))
    qdest = File.join(@outside, 'qdest')
    budget = { left: 1024, skipped: [] }
    LeeniQuarantine.copy_tree(@dir, qdest, budget)
    LeeniQuarantine.copy_files(@dir, ['evil.tex'], qdest, budget)
    refute_path_exists File.join(qdest, 'evil.tex')

    snap = LeeniDiagnosticsSnapshot.path(@dir, 'paper.tex')
    File.symlink(@secret, snap)
    assert_nil LeeniDiagnosticsSnapshot.read(@dir, 'paper.tex')
  end

  def test_create_vscode_template_refuses_symlink_dir
    File.symlink(@outside, File.join(@dir, '.vscode'))
    assert_raises(Errno::ELOOP) { LaTeXConfig.create_vscode_template!(@dir) }
    refute_path_exists File.join(@outside, 'tasks.json')
    refute_path_exists File.join(@outside, 'settings.json')
  end

  def test_copy_tree_confined_breaks_multiple_self_loops
    src = File.join(@dir, 'src')
    FileUtils.mkdir_p(src)
    File.write(File.join(src, 'a.txt'), "ok\n")
    File.symlink('.', File.join(src, 'loop-a'))
    File.symlink('.', File.join(src, 'loop-b'))
    dest = File.join(@outside, 'loop_dest')

    LaTeXPackagingShared.copy_tree_confined(src, dest, File.realpath(@dir))

    assert_path_exists File.join(dest, 'a.txt')
    refute_path_exists File.join(dest, 'loop-b', 'loop-b')
    refute_path_exists File.join(dest, 'loop-a', 'loop-a')
  end

  def test_arxiv_and_packager_skip_escaping_symlinks
    Dir.chdir(@dir) do
      secret_bbl = File.join(@outside, 'secret.bbl')
      File.write(secret_bbl, "\\begin{thebibliography}{1}\\bibitem{k} SECRET\\end{thebibliography}\n")
      FileUtils.mkdir_p(%w[biblatex junk])
      File.symlink(@secret, 'biblatex/evil.sty')
      File.symlink(@secret, 'paper.pdf')
      File.symlink(secret_bbl, 'paper.bbl')
      File.write('paper.tex', "\\documentclass{article}\\begin{document}x\\end{document}\n")
      File.write('junk/paper.fls',
                 "PWD #{@dir}\nINPUT #{@dir}/biblatex/evil.sty\n" \
                 "INPUT /usr/share/texmf/tex/latex/biblatex/biblatex.sty\n")

      builder = legacy_builder('paper.tex', { engine: 'pdflatex' })
      builder.instance_variable_set(:@junk_dir, File.join(@dir, 'junk'))

      arxiv_stage = File.join(@dir, 'arxiv_stage')
      FileUtils.mkdir_p(arxiv_stage)
      arxiv = LatexArxivPackager.new(builder, {})
      arxiv.define_singleton_method(:harvest_kpsewhich_core_files) { |_h| nil }
      capture_io do
        arxiv.send(:stage_biblatex_shield, arxiv_stage)
        arxiv.send(:stage_bbl, arxiv_stage)
      end
      refute_path_exists File.join(arxiv_stage, 'evil.sty')
      refute_path_exists File.join(arxiv_stage, 'paper.bbl')

      pkg_stage = File.join(@dir, 'pkg_stage')
      FileUtils.mkdir_p(pkg_stage)
      capture_io { LatexPackager.new(builder).send(:copy_target_outputs, pkg_stage) }
      refute_path_exists File.join(pkg_stage, 'paper.pdf')
      refute_path_exists File.join(pkg_stage, 'paper.bbl')
    end
  end

  def test_fix_bib_macro_braces_refuses_symlink_target
    require_relative '../tools/fix_bib_macro_braces'
    target_bib = File.join(@dir, 'refs.bib')
    File.symlink(@secret, target_bib)
    assert_raises(Errno::ELOOP) { BibMacroFixer.apply_changes(target_bib, ["new\n"], false) }
    assert_equal "TOP-SECRET\n", File.read(@secret)
  end

  def test_corrupted_json_manifests_records_and_snapshots_do_not_crash
    qroot = File.join(@dir, 'quarantine')
    case_dir = File.join(qroot, 'case1')
    FileUtils.mkdir_p(case_dir)
    File.write(File.join(case_dir, 'manifest.json'), '[]')
    LeeniQuarantine.stub(:root, qroot) do
      assert_empty LeeniQuarantine.cases
      refute LeeniQuarantine.recent_case_for?(@dir)
      assert_empty LeeniQuarantine.prune!
    end

    File.write(LeeniProjectRecord.path(@dir), '{"last_build":[],"runs":{},"history":"bad"}')
    LeeniProjectRecord.start!(@dir, project: @dir, main_file: 'paper.tex', engine: 'xelatex')
    LeeniProjectRecord.finish!(@dir, result: 'ok', passes: 1)
    rec = LeeniProjectRecord.read(@dir)
    assert_equal 1, rec['runs']
    assert_equal 1, rec['history'].size
    refute_nil LeeniProjectRecord.last_activity(rec)
    assert_nil LeeniProjectRecord.last_activity([])

    snap = LeeniDiagnosticsSnapshot.path(@dir, 'paper.tex')
    File.write(snap, '{"format":1,"diagnostics":[123]}')
    assert_nil LeeniDiagnosticsSnapshot.read(@dir, 'paper.tex')
  end

  def test_safe_write_under_and_stager_enforce_confinement
    written = LeeniPlatform.safe_write_under(@dir, 'sub/ok.txt', "hi\n")
    assert_equal "hi\n", File.read(written)
    assert_raises(ArgumentError) { LeeniPlatform.safe_write_under(@dir, '../escape.txt', 'x') }

    File.symlink(@outside, File.join(@dir, 'symdir'))
    assert_raises(Errno::ELOOP) { LeeniPlatform.safe_write_under(@dir, 'symdir/evil.txt', 'x') }
    File.symlink(@secret, File.join(@dir, 'symfile'))
    assert_raises(Errno::ELOOP) { LeeniPlatform.safe_write_under(@dir, 'symfile', 'x') }

    stage = File.join(@outside, 'stager_out')
    FileUtils.mkdir_p(stage)
    stager = LaTeXPackagingShared::Stager.new(stage_dir: stage, project_root: @dir)
    refute stager.copy_confined_file(File.join(@dir, 'symfile'), 'leak.txt')
    assert stager.write_file('nested/note.txt', "ok\n")
    assert_equal "ok\n", File.read(File.join(stage, 'nested', 'note.txt'))
  end
end
