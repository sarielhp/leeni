#!/usr/bin/env ruby
# frozen_string_literal: true

# LeeniPlatform (lib/leeni/platform.rb) and the Windows forms of paths that
# TeX writes in its log. The Windows branches are exercised on any system by
# stubbing LeeniPlatform.windows?.

require_relative 'test_env'
require 'minitest/autorun'
require 'minitest/mock'
require 'tmpdir'
require 'fileutils'
require 'io/wait' # IO#wait_readable on Ruby 3.1

load File.expand_path('../leeni', __dir__)

class TestPlatform < Minitest::Test
  def as_windows(&)
    LeeniPlatform.stub(:windows?, true, &)
  end

  def test_absolute_paths
    assert LeeniPlatform.absolute_path?('/home/x')
    refute LeeniPlatform.absolute_path?('junk')
    refute LeeniPlatform.absolute_path?('C:/Users/x'), 'a drive letter means nothing on POSIX' unless Gem.win_platform?
    as_windows do
      assert LeeniPlatform.absolute_path?('C:/Users/x/.cache')
      assert LeeniPlatform.absolute_path?('c:\\Users\\x')
      assert LeeniPlatform.absolute_path?('\\\\server\\share')
      refute LeeniPlatform.absolute_path?('C:relative')
      refute LeeniPlatform.absolute_path?('junk/x')
    end
  end

  def test_file_uri_is_absolute_and_escaped
    skip 'POSIX paths' if Gem.win_platform?
    assert_equal 'file:///a%20b/%C3%A9%25.tex', LeeniPlatform.file_uri('/a b/é%.tex')
    assert_equal LeeniPlatform.file_uri(File.expand_path('x.tex')), LeeniPlatform.file_uri('x.tex')
  end

  # URI::RFC2396_PARSER exists only in newer uri libraries: with Ruby 3.2.3 it
  # crashed every report that had terminal links.
  def test_sources_avoid_the_newer_uri_parser_constant
    sources = Dir[File.expand_path('../lib/leeni/*.rb', __dir__)] << File.expand_path('../leeni', __dir__)
    assert_empty(sources.select { |f| File.read(f).match?(/URI::RFC2396_PARSER\.|= *:*URI::RFC2396_PARSER/) })
  end

  def test_path_key_folds_case_on_windows_only
    assert_equal 'C:/Users/x', LeeniPlatform.path_key('C:/Users/x') unless Gem.win_platform?
    as_windows { assert_equal LeeniPlatform.path_key('c:/Users/x'), LeeniPlatform.path_key('C:/USERS/x') }
  end

  def test_inside_ignores_case_on_windows_only
    assert LeeniPlatform.inside?('/a/b/c.sty', '/a/b')
    refute LeeniPlatform.inside?('/a/bc/c.sty', '/a/b')
    refute LeeniPlatform.inside?('/A/b/c.sty', '/a/b') unless Gem.win_platform?
    as_windows do
      assert LeeniPlatform.inside?('c:/Users/me/texlive/2026/texmf-dist/tex/a.cls', 'C:/Users/me/texlive/2026/texmf-dist')
      refute LeeniPlatform.inside?('c:/Users/me/paper/a.sty', 'C:/Users/me/texlive')
    end
  end

  def test_which_adds_pathext_on_windows_only
    Dir.mktmpdir('leeni-which-') do |dir|
      tool = File.join(dir, 'tool.exe')
      File.write(tool, '')
      File.chmod(0o755, tool)
      with_env('PATH' => dir, 'PATHEXT' => '.COM;.EXE;.BAT') do
        assert_nil LeeniPlatform.which('tool') unless Gem.win_platform?
        as_windows do
          assert_equal tool, LeeniPlatform.which('tool')
          assert_equal tool, LeeniPlatform.which('tool.exe')
          assert_nil LeeniPlatform.which('missing')
        end
      end
    end
  end

  def test_spawn_options
    assert_equal({}, as_windows { LeeniPlatform.group_spawn_options })
    assert_equal({ pgroup: true }, LeeniPlatform.group_spawn_options) unless Gem.win_platform?
  end

  # TeX on Windows logs the files it opens as (c:/Users/...): without the drive
  # letter the file stack lost the .bbl, so biblatex's warnings inside it were
  # charged to the main file and reported twice.
  def test_log_file_pattern_accepts_drive_letters
    [
      '(c:/Users/me/texlive/2026/texmf-dist/tex/latex/base/article.cls',
      '(C:/Users/me/.cache/leeni/projects/biber-2c77/paper.bbl'
    ].each do |line|
      path = line[LaTeXDiagnostics::LOG_FILE_PATTERN, 2]
      assert_equal line.delete_prefix('('), path
    end
  end

  def test_windows_log_file_stack_tracks_the_bbl
    diag = Object.new.extend(LaTeXDiagnostics::LogParsing)
    diag.instance_variable_set(:@filename, 'paper.tex')
    stack = []
    [
      '(./paper.tex (c:/Users/me/texlive/2026/texmf-dist/tex/latex/base/article.cls',
      ') (C:/Users/me/.cache/leeni/projects/p-1/paper.bbl'
    ].each { |line| diag.track_log_file(line, stack) }
    assert_equal 'C:/Users/me/.cache/leeni/projects/p-1/paper.bbl', diag.current_log_file(stack)
  end

  # A helper script that crashes (runscript.tlu on Windows ARM64, where texlua
  # lacks the FFI) names its own line; that is no place in the document. It
  # stays an error, placed where TeX was (main.tex), with no line of its own.
  def test_helper_script_error_is_not_a_document_location
    log = <<~LOG
      This is pdfTeX, Version 3.141592653
      (./main.tex
      ...ie\\msys2\\bin\\runscript.tlu:922: ...ie\\msys2\\bin\\runscript.tlu:431: attempt to index a nil value (field 'C')
      stack traceback:
      	[C]: in function 'error'
      	...ie\\msys2\\bin\\runscript.tlu:922: in main chunk
      )
    LOG
    errors = LatexBuilder.new('main.tex', junk_dir: 'junk').send(:extract_errors, log)

    assert_equal 1, errors.size
    assert_equal ['main.tex', 0], [File.basename(errors.first[:file]), errors.first[:line]]
    assert_includes errors.first[:text], "attempt to index a nil value (field 'C') (in helper script runscript.tlu)"
  end

  def test_atomic_write_replaces_symlink_without_writing_target
    skip 'symlinks' if Gem.win_platform?
    Dir.mktmpdir('leeni-atomic-') do |dir|
      canary = File.join(dir, 'canary.txt')
      link = File.join(dir, 'target.txt')
      File.write(canary, 'original')
      File.symlink(canary, link)

      LeeniPlatform.atomic_write(link, 'replacement')
      assert_equal 'original', File.read(canary)
      refute File.symlink?(link)
      assert_equal 'replacement', File.read(link)
    end
  end

  def test_safe_arg_path_and_symlink_in_path
    assert_equal './-flag.tex', LeeniPlatform.safe_arg_path('-flag.tex')
    assert_equal 'paper.tex', LeeniPlatform.safe_arg_path('paper.tex')
    return if Gem.win_platform?

    Dir.mktmpdir('leeni-sympath-') do |dir|
      outside = File.join(dir, 'outside')
      proj = File.join(dir, 'proj')
      FileUtils.mkdir_p([outside, proj])
      File.symlink(outside, File.join(proj, 'sub'))
      assert LeeniPlatform.symlink_in_path?('sub/file.sty', base: proj)
      refute LeeniPlatform.symlink_in_path?('real/file.sty', base: proj)
    end
  end

  def test_kill_group_terminates_descendants_after_leader_exits
    skip 'POSIX process groups' if Gem.win_platform?
    reader, writer = IO.pipe
    pid = Process.spawn('sh', '-c', 'sleep 30 & exit 0', pgroup: true, 3 => writer, close_others: true)
    writer.close
    Process.waitpid(pid)
    sleep 0.05
    refute reader.wait_readable(0.05), 'descendant should still hold pipe open after leader exits'
    LeeniPlatform.kill_group(pid)
    assert reader.wait_readable(2.0), 'kill_group must kill descendants even after leader exited'
    assert_equal '', reader.read
  ensure
    reader&.close
  end

  def test_capture_group_returns_output_and_times_out_cleanly
    skip 'POSIX process groups' if Gem.win_platform?
    out, status = LeeniPlatform.capture_group({}, 'ruby', '-e', 'puts "hello"')
    assert status.success?
    assert_equal "hello\n", out

    _out2, status2 = LeeniPlatform.capture_group({}, 'ruby', '-e', 'sleep 30', timeout: 0.2)
    assert_nil status2
  end

  private

  def with_env(vars)
    saved = vars.keys.to_h { |key| [key, ENV.fetch(key, nil)] }
    ENV.update(vars)
    yield
  ensure
    ENV.update(saved)
  end
end
