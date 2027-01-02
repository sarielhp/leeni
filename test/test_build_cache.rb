#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative 'test_env'
require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require 'json'
require 'digest'

require_relative '../lib/leeni/utils'
require_relative '../lib/leeni/builder'
load File.expand_path('../leeni', __dir__)

# targets_up_to_date? decides whether to skip the build entirely, so anything
# it fails to watch produces a silently stale PDF and an "up-to-date" message.
class TestBuildCache < Minitest::Test
  def options(extra = {})
    { engine: 'xelatex', passes: 3, lock: false, bib: nil, junk_dir: 'junk' }.merge(extra)
  end

  # Builds a project that is genuinely up to date, with a .bib in `bib_subdir`.
  def in_cached_project(bib_subdir, opts = {})
    Dir.mktmpdir('leeni_cache_test') do |dir|
      Dir.chdir(dir) do
        FileUtils.mkdir_p(['junk', bib_subdir])
        File.write('paper.tex', "\\documentclass{article}\n\\begin{document}\nx\n\\end{document}\n")
        bib_path = File.join(bib_subdir, 'refs.bib')
        File.write(bib_path, "@book{a, title={T}}\n")

        builder = LatexBuilder.new('paper.tex', options(opts))
        write_pdf_and_state(builder, bib_path)
        yield builder, bib_path
      end
    end
  end

  # Records the build state the way the builder itself does, so the test cannot
  # accidentally track a file the real save path would have missed.
  def write_pdf_and_state(builder, _bib_path)
    File.write('junk/paper.pdf', '%PDF-1.5 fake')
    builder.send(:snapshot_build_inputs!)
    builder.send(:save_build_state!)
    FileUtils.cp('junk/paper.pdf', 'paper.pdf')
    future = Time.now + 5
    File.utime(future, future, 'paper.pdf')
  end

  def test_baseline_project_is_reported_up_to_date
    in_cached_project('refs') do |builder, _bib|
      assert builder.send(:targets_up_to_date?), 'the fixture itself is not up to date; the test is wrong'
    end
  end

  # DEFAULT_BIB_DIRS is refs, bib, bibliography and bib_dirs is configurable,
  # but the freshness checks used to hardcode only '*.bib' and 'refs/*.bib'.
  def test_edited_bibliography_invalidates_the_cache_in_every_default_dir
    %w[refs bib bibliography].each do |subdir|
      in_cached_project(subdir) do |builder, bib_path|
        later = Time.now + 60
        File.write(bib_path, "@book{a, title={T}}\n@book{b, title={U}}\n")
        File.utime(later, later, bib_path)

        refute builder.send(:targets_up_to_date?),
               "editing #{bib_path} left the stale PDF reported as up to date"
      end
    end
  end

  def test_configured_bib_dirs_are_watched
    in_cached_project('citations', bib_dirs: ['citations']) do |builder, bib_path|
      later = Time.now + 60
      File.write(bib_path, "@book{a, title={Changed}}\n")
      File.utime(later, later, bib_path)

      refute builder.send(:targets_up_to_date?),
             'a .bib in a configured bib_dirs directory was not watched'
    end
  end

  def test_discover_bib_files_honours_configured_dirs
    Dir.mktmpdir('leeni_discover_test') do |dir|
      Dir.chdir(dir) do
        FileUtils.mkdir_p(%w[citations refs])
        File.write('citations/a.bib', '@book{a,}')
        File.write('refs/b.bib', '@book{b,}')

        builder = LatexBuilder.new('paper.tex', options(bib_dirs: ['citations']))
        found = builder.send(:discover_bib_files)

        assert_includes found, 'citations/a.bib'
        refute_includes found, 'refs/b.bib',
                        'discover_bib_files ignored bib_dirs and used its own hardcoded list'
      end
    end
  end

  def test_force_defeats_the_cache
    in_cached_project('refs', force: true) do |builder, _bib|
      refute builder.send(:targets_up_to_date?), 'force must always rebuild'
    end
  end

  def test_arxiv_always_forces_a_rebuild
    merged = LatexCLI.arxiv_build_options(engine: 'xelatex', passes: 3)
    assert_equal true, merged[:force],
                 '--arxiv must not assemble a submission package from a cached build'
  end

  def test_magic_comment_selects_the_engine
    Dir.mktmpdir('leeni_engine_test') do |dir|
      Dir.chdir(dir) do
        File.write('paper.tex', "% !TEX TS-program = lualatex\n\\documentclass{article}\n\\begin{document}\nx\n\\end{document}\n")
        FileUtils.mkdir_p('junk')

        builder = LatexBuilder.new('paper.tex', options(engine: nil))
        assert_equal 'lualatex', builder.send(:resolve_engine),
                     'a "% !TEX program =" magic comment did not select the engine'
      end
    end
  end

  def test_explicit_engine_outranks_the_magic_comment
    Dir.mktmpdir('leeni_engine_test') do |dir|
      Dir.chdir(dir) do
        File.write('paper.tex', "% !TEX TS-program = lualatex\n\\documentclass{article}\n")
        builder = LatexBuilder.new('paper.tex', options(engine: 'pdflatex', engine_explicit: true))
        assert_equal 'pdflatex', builder.send(:resolve_engine)
      end
    end
  end

  def test_magic_comment_outranks_the_configured_default
    Dir.mktmpdir('leeni_engine_test') do |dir|
      Dir.chdir(dir) do
        File.write('paper.tex', "% !TEX TS-program = lualatex\n\\documentclass{article}\n")
        builder = LatexBuilder.new('paper.tex', options(engine: nil, config_engine: 'xelatex'))
        assert_equal 'lualatex', builder.send(:resolve_engine)
      end
    end
  end

  def test_configured_default_is_used_without_a_magic_comment
    Dir.mktmpdir('leeni_engine_test') do |dir|
      Dir.chdir(dir) do
        File.write('paper.tex', "\\documentclass{article}\n")
        builder = LatexBuilder.new('paper.tex', options(engine: nil, config_engine: 'lualatex'))
        assert_equal 'lualatex', builder.send(:resolve_engine)
      end
    end
  end

  def test_default_is_xelatex_when_nothing_is_specified
    Dir.mktmpdir('leeni_engine_test') do |dir|
      Dir.chdir(dir) do
        File.write('paper.tex', "\\documentclass{article}\n")
        builder = LatexBuilder.new('paper.tex', options(engine: nil, config_engine: nil))
        assert_equal 'xelatex', builder.send(:resolve_engine)
      end
    end
  end

  def test_cached_build_preserves_diagnostic_logs
    in_cached_project('refs', all_warnings: true) do |builder, _bib|
      File.write('junk/err_xelatex_1', "LaTeX Warning: Citation 'missing' undefined on input line 5.\n")
      File.write('junk/log.txt', 'previous compilation log')
      out, = capture_io do
        assert builder.send(:execute_compile_pipeline)
      end
      assert_includes out, 'All targets (paper.pdf) are up-to-date.'
      assert File.exist?('junk/err_xelatex_1'), 'diagnostic log was deleted on cached build'
      assert File.exist?('junk/log.txt'), 'build log was deleted on cached build'
    end
  end

  def test_targets_up_to_date_when_pdf_timestamp_is_older_than_build_state
    in_cached_project('refs') do |builder, _bib|
      # Simulate update_on_diff preserving an older PDF while build state has current timestamp
      older = Time.now - 100
      File.utime(older, older, 'paper.pdf')

      assert builder.send(:targets_up_to_date?),
             'an older PDF preserved by update_on_diff must not falsely invalidate cache'
    end
  end

  def test_targets_up_to_date_when_file_touched_without_content_change
    in_cached_project('refs') do |builder, _bib|
      future = Time.now + 100
      File.utime(future, future, 'paper.tex')

      assert builder.send(:targets_up_to_date?),
             'touching a source file without modifying content must not invalidate build cache'
    end
  end

  def test_targets_up_to_date_invalidates_when_content_changes
    in_cached_project('refs') do |builder, _bib|
      future = Time.now + 100
      File.write('paper.tex', "\\documentclass{article}\n% Modified content\n")
      File.utime(future, future, 'paper.tex')

      refute builder.send(:targets_up_to_date?),
             'modifying source content must invalidate build cache'
    end
  end

  def test_targets_up_to_date_invalidates_when_untracked_root_file_added
    in_cached_project('refs') do |builder, _bib|
      future = Time.now + 100
      File.write('chapter2.tex', "\\section{Two}\n")
      File.utime(future, future, 'chapter2.tex')

      refute builder.send(:targets_up_to_date?),
             'adding a new root .tex file must invalidate build cache'
    end
  end

  def test_needs_latex_rerun_uses_passed_curr_aux_hash
    builder = LatexBuilder.new('paper.tex', options)
    assert builder.send(:needs_latex_rerun?, 'nonexistent_log', 'old_hash', 'new_hash')
    refute builder.send(:needs_latex_rerun?, 'nonexistent_log', 'same_hash', 'same_hash')
  end

  def test_extract_aux_bib_files_with_in_memory_aux_contents
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        FileUtils.mkdir_p('refs')
        File.write('refs/refs.bib', '@book{a, title={Test}}')
        builder = LatexBuilder.new('paper.tex', options(bib_dirs: ['refs']))

        aux_data = "junk/paper.aux:\\relax\n\\bibdata{refs}\n"
        found = builder.send(:extract_aux_bib_files, aux_data)
        assert_equal ['refs/refs.bib'], found
      end
    end
  end

  def test_detect_bib_tool_with_in_memory_aux_contents
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        FileUtils.mkdir_p('refs')
        File.write('refs/refs.bib', '@book{a, title={Test}}')
        builder = LatexBuilder.new('paper.tex', options(bib_dirs: ['refs']))

        aux_data = "junk/paper.aux:\\relax\n\\bibdata{refs}\n\\citation{a}\n"
        assert_equal :bibtex, builder.send(:detect_bib_tool, aux_data)

        FileUtils.mkdir_p('junk')
        File.write('junk/paper.bcf', '<bcf:citekey>key1</bcf:citekey>')
        biber_aux = "junk/paper.aux:\\relax\n\\abx@aux@bcf{paper.bcf}\n"
        assert_equal :biber, builder.send(:detect_bib_tool, biber_aux)
      end
    end
  end

  def test_sync_bbl_before_compile_overwrites_stale_junk_bbl
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        FileUtils.mkdir_p('junk')
        File.write('paper.bbl', "\\begin{thebibliography}{1}\n\\bibitem{a} Newer\n\\end{thebibliography}\n")
        File.write('junk/paper.bbl', "\\begin{thebibliography}{1}\n\\bibitem{a} Stale\n\\end{thebibliography}\n")

        # Make junk/paper.bbl older than paper.bbl
        past = Time.now - 100
        File.utime(past, past, 'junk/paper.bbl')

        builder = LatexBuilder.new('paper.tex', options)
        builder.send(:sync_bbl_before_compile)

        assert_includes File.read('junk/paper.bbl'), 'Newer'
      end
    end
  end

  def test_bib_files_newer_than_bbl_discovers_bcf_datasources
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        FileUtils.mkdir_p(%w[junk ext_bib])
        bib_file = File.expand_path('ext_bib/my_refs.bib')
        File.write(bib_file, "@book{k, title={T}}\n")

        bcf_xml = <<~XML
          <?xml version="1.0" standalone="yes"?>
          <bcf:controlfile xmlns:bcf="https://sourceforge.net/projects/biblatex">
            <bcf:datasource type="file" datatype="bibtex">#{bib_file}</bcf:datasource>
            <bcf:citekey>k</bcf:citekey>
          </bcf:controlfile>
        XML
        File.write('junk/paper.bcf', bcf_xml)
        File.write('junk/paper.bbl', "\\begin{thebibliography}{1}\n\\bibitem{k} T\n\\end{thebibliography}\n")

        # Make junk/paper.bbl older than the bib file
        past = Time.now - 100
        File.utime(past, past, 'junk/paper.bbl')

        builder = LatexBuilder.new('paper.tex', options)
        assert builder.send(:bib_files_newer_than_bbl?),
               'bib_files_newer_than_bbl? must check files found via discover_bib_files'
      end
    end
  end

  def test_undefined_reference_stabilizes_and_caches
    Dir.mktmpdir('leeni_undef_ref_test') do |dir|
      tex_file = File.join(dir, 'doc.tex')
      File.write(tex_file, <<~TEX)
        \\documentclass{article}
        \\begin{document}
        \\section{Intro}\\label{sec:intro}
        See Section~\\ref{sec:intro} and missing Section~\\ref{sec:missing}.
        \\end{document}
      TEX

      bin = File.expand_path('../leeni', __dir__)
      out, status = Open3.capture2e(bin, '--no-color', 'doc.tex', chdir: dir)
      assert_equal 0, status.exitstatus, "Expected exit 0. Output: #{out}"
      assert File.file?(File.join(dir, 'doc.pdf'))
      assert File.file?(File.join(LeeniBuildWorkspace.cache_dir(dir), '.build_state.json')), 'Build state should be saved'

      out2, status2 = Open3.capture2e(bin, '--no-color', 'doc.tex', chdir: dir)
      assert_equal 0, status2.exitstatus
      assert_includes out2, 'up-to-date'

      File.write(tex_file, "#{File.read(tex_file)}% comment\n")
      future = Time.now + 2
      File.utime(future, future, tex_file)

      out3, status3 = Open3.capture2e(bin, '--raw', '--no-color', 'doc.tex', chdir: dir)
      assert_equal 0, status3.exitstatus
      refute_includes out3, 'Running pass 2'
    end
  end

  def test_build_with_dot_junk_dir
    Dir.mktmpdir('leeni_dot_junk_build') do |dir|
      tex_file = File.join(dir, 'doc.tex')
      File.write(tex_file, <<~TEX)
        \\documentclass{article}
        \\begin{document}
        Hello Dot Junk
        \\end{document}
      TEX

      bin = File.expand_path('../leeni', __dir__)
      out, status = Open3.capture2e(bin, '--no-color', '--junk-dir', '.junk', 'doc.tex', chdir: dir)
      assert_equal 0, status.exitstatus, "Expected exit 0. Output: #{out}"
      assert File.file?(File.join(dir, 'doc.pdf'))
      assert File.file?(File.join(dir, '.junk', '.build_state.json')), 'Build state should be saved in .junk/'
      assert File.file?(File.join(dir, '.junk', 'doc.pdf')), 'Target pdf artifact should be in .junk/'
      refute File.directory?(File.join(dir, 'junk')), 'Normal junk/ directory should NOT have been created'

      # Second run is up-to-date
      out2, status2 = Open3.capture2e(bin, '--no-color', '--junk-dir', '.junk', 'doc.tex', chdir: dir)
      assert_equal 0, status2.exitstatus
      assert_includes out2, 'up-to-date'

      # Clean with -C removes .junk
      _out3, status3 = Open3.capture2e(bin, '-C', chdir: dir)
      assert_equal 0, status3.exitstatus
      refute File.directory?(File.join(dir, '.junk')), 'clean-only must wipe .junk/'
    end
  end

  def test_stat_cache_fast_path_skips_sha256_for_settled_unchanged_sources
    in_cached_project('refs') do |builder, bib_path|
      # Backdate mtime and effective ctime >2.1s before saving state so both are outside the racy window.
      older = Time.now - 5
      File.utime(older, older, 'paper.tex', bib_path)
      orig_ctime = builder.method(:stat_ctime_ns)
      settled_ctime = ->(stat) { orig_ctime.call(stat) - 5_000_000_000 }
      builder.stub(:stat_ctime_ns, settled_ctime) do
        write_pdf_and_state(builder, bib_path)

        hashed = []
        orig_sha = Digest::SHA256.method(:file)
        sha_spy = lambda do |path|
          hashed << path
          orig_sha.call(path)
        end
        Digest::SHA256.stub(:file, sha_spy) { assert builder.send(:targets_up_to_date?) }
        assert_empty hashed, "Expected stat cache to skip SHA256, but hashed: #{hashed.inspect}"

        # Touching a file without editing content falls back to SHA256 and stays up to date.
        later = Time.now + 10
        File.utime(later, later, 'paper.tex')
        hashed.clear
        Digest::SHA256.stub(:file, sha_spy) { assert builder.send(:targets_up_to_date?) }
        assert_includes hashed, 'paper.tex'

        # Changing file size invalidates immediately without hashing.
        File.write('paper.tex', "#{File.read('paper.tex')}extra\n")
        hashed.clear
        Digest::SHA256.stub(:file, sha_spy) { refute builder.send(:targets_up_to_date?) }
        assert_empty hashed
      end
    end
  end

  def test_stat_cache_falls_back_to_sha256_within_racy_second
    in_cached_project('refs') do |builder, _bib_path|
      # Overwrite with exact same byte length and preserve original mtime inside the 1s racy window.
      orig = File.read('paper.tex')
      mtime = File.mtime('paper.tex')
      File.write('paper.tex', orig.sub("\nx\n", "\ny\n"))
      File.utime(mtime, mtime, 'paper.tex')

      refute builder.send(:targets_up_to_date?),
             'same-size edit within 1s racy window must fall back to SHA256 and invalidate'
    end
  end

  def test_stat_cache_handles_fat_window_preserved_mtime_rollback_and_new_root_file
    in_cached_project('refs') do |builder, bib_path|
      older = Time.now - 10
      File.utime(older, older, 'paper.tex', bib_path)
      write_pdf_and_state(builder, bib_path)

      # FAT 2s window: saved_at_ns - mtime_ns == 1.5s must NOT trust stat cache
      mtime_ns = builder.send(:stat_mtime_ns, File.stat('paper.tex'))
      meta = { 'size' => File.size('paper.tex'), 'mtime_ns' => mtime_ns,
               'ctime_ns' => builder.send(:stat_ctime_ns, File.stat('paper.tex')),
               'ino' => File.stat('paper.tex').ino, 'sha' => Digest::SHA256.file('paper.tex').hexdigest }
      refute builder.send(:stat_cache_hit?, File.stat('paper.tex'), meta, mtime_ns + 1_500_000_000, mtime_ns + 5_000_000_000)

      # Clock rollback: now_ns < saved_at_ns must NOT trust stat cache
      refute builder.send(:stat_cache_hit?, File.stat('paper.tex'), meta, mtime_ns + 5_000_000_000, mtime_ns + 4_000_000_000)

      # Legacy entry missing ino/ctime_ns must NOT trust stat cache
      refute builder.send(:stat_cache_hit?, File.stat('paper.tex'), meta.except('ino'), mtime_ns + 5_000_000_000,
                          mtime_ns + 6_000_000_000)

      # Same-size edit with preserved mtime outside 2.1s updates ctime/ino -> must invalidate
      orig = File.read('paper.tex')
      File.write('paper.tex', orig.sub("\nx\n", "\ny\n"))
      File.utime(older, older, 'paper.tex')
      refute builder.send(:targets_up_to_date?)

      # Restore paper.tex and add a new untracked root .tex file with mtime > saved_at_ns
      File.write('paper.tex', orig)
      File.utime(older, older, 'paper.tex')
      write_pdf_and_state(builder, bib_path)
      File.write('extra.tex', "\\section{Extra}\n")
      refute builder.send(:targets_up_to_date?)
    end
  end

  def test_modified_shipped_root_bbl_invalidates_cache
    in_cached_project('refs') do |builder, bib_path|
      bbl_v1 = "\\begin{thebibliography}{1}\n\\bibitem{a} First\n\\end{thebibliography}\n"
      bbl_v2 = "\\begin{thebibliography}{1}\n\\bibitem{a} Second\n\\end{thebibliography}\n"
      File.write('paper.bbl', bbl_v1)
      File.write('junk/paper.bbl', bbl_v1)
      write_pdf_and_state(builder, bib_path)
      assert builder.send(:targets_up_to_date?)

      later = Time.now + 60
      File.write('paper.bbl', bbl_v2)
      File.utime(later, later, 'paper.bbl')
      builder.send(:paper_cleanup)

      refute builder.send(:targets_up_to_date?),
             'modifying a shipped root .bbl must invalidate the up-to-date cache even after paper_cleanup syncs it'
    end
  end

  def test_no_export_ignores_newer_shipped_root_bbl
    in_cached_project('refs', no_export: true) do |builder, bib_path|
      bbl_v1 = "\\begin{thebibliography}{1}\n\\bibitem{a} Built\n\\end{thebibliography}\n"
      bbl_v2 = "\\begin{thebibliography}{1}\n\\bibitem{a} External\n\\end{thebibliography}\n"
      File.write('paper.bbl', bbl_v1)
      File.write('junk/paper.bbl', bbl_v1)
      write_pdf_and_state(builder, bib_path)
      assert builder.send(:targets_up_to_date?)

      later = Time.now + 60
      File.write('paper.bbl', bbl_v2)
      File.utime(later, later, 'paper.bbl')
      builder.send(:paper_cleanup)

      assert_includes File.read('junk/paper.bbl'), 'Built'
      assert builder.send(:targets_up_to_date?),
             '--no-export must not invalidate cache or overwrite junk .bbl from a newer root .bbl'
    end
  end

  def test_build_state_legacy_subsecond_and_ctime_racy_window
    in_cached_project('refs') do |builder, _bib_path|
      File.write('new.tex', "x\n")
      File.utime(Time.at(1_700_000_000.9), Time.at(1_700_000_000.9), 'new.tex')
      assert builder.send(:untracked_root_file_newer?, 'new.tex', {}, 1_700_000_000, nil),
             'legacy integer-second comparison must notice subsecond newer file'

      stat = File.stat('paper.tex')
      mtime_ns = builder.send(:stat_mtime_ns, stat)
      ctime_ns = builder.send(:stat_ctime_ns, stat)
      meta = { 'size' => stat.size, 'mtime_ns' => mtime_ns, 'ctime_ns' => ctime_ns,
               'ino' => stat.ino, 'sha' => Digest::SHA256.file('paper.tex').hexdigest }
      # Force saved_at_ns well after mtime_ns but within RACY_STAT_WINDOW_NS of ctime_ns
      saved_at_ns = ctime_ns + 1_000_000_000
      meta['mtime_ns'] = saved_at_ns - 10_000_000_000
      stat_stub = Struct.new(:bytes, :mtime_ns, :ctime_ns, :ino)
                        .new(stat.size, meta['mtime_ns'], ctime_ns, stat.ino)
      builder.define_singleton_method(:stat_identity) { |s| [s.bytes, s.mtime_ns, s.ctime_ns, s.ino] }
      refute builder.send(:stat_cache_hit?, stat_stub, meta, saved_at_ns, saved_at_ns + 5_000_000_000),
             'stat_cache_hit? must reject entries whose ctime is inside RACY_STAT_WINDOW_NS'
    end
  end

  def test_up_to_date_pipeline_does_not_run_paper_cleanup
    in_cached_project('refs') do |builder, _bib_path|
      File.write('paper.aux', "\\relax\n")
      out, = capture_io { assert builder.send(:execute_compile_pipeline) }
      assert_includes out, 'All targets (paper.pdf) are up-to-date.'
      assert_path_exists 'paper.aux', 'cached up-to-date builds must inspect before paper_cleanup mutates files'
    end
  end

  def test_exporting_generated_bbl_does_not_taint_build_state
    in_cached_project('refs') do |builder, _bib_path|
      builder.send(:snapshot_build_inputs!)
      bbl = "\\begin{thebibliography}{1}\n\\bibitem{k} Knuth.\n\\end{thebibliography}\n"
      File.write('junk/paper.bbl', bbl)
      File.write('junk/paper.pdf', '%PDF-1.5 new')
      capture_io { builder.send(:finalize_build_outputs, nil) }

      state_path = 'junk/.build_state.json'
      assert_path_exists state_path, 'exporting our own generated .bbl must not taint and drop .build_state.json'
      state = JSON.parse(File.read(state_path))
      assert state.dig('sources', 'paper.bbl'), 'expected exported paper.bbl in build state sources'
      assert_instance_of Array, state['citations']
    end
  end
end
