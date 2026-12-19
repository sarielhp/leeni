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

  private

  def with_env(vars)
    saved = vars.keys.to_h { |key| [key, ENV.fetch(key, nil)] }
    ENV.update(vars)
    yield
  ensure
    ENV.update(saved)
  end
end
