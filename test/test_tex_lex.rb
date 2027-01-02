#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative 'test_env'
require 'minitest/autorun'
require 'open3'
require 'rbconfig'

# Enforces that lib/leeni/tex_lex.rb stays a zero-dependency, bottom-layer
# module that loads and runs standalone without any other internal leeni code.
class TestTexLex < Minitest::Test
  REPO_ROOT = File.expand_path('..', __dir__)
  TEX_LEX_PATH = File.join(REPO_ROOT, 'lib', 'leeni', 'tex_lex.rb')
  LIB_DIR = File.join(REPO_ROOT, 'lib', 'leeni')

  def test_tex_lex_has_no_requires
    source = File.read(TEX_LEX_PATH)
    code_lines = source.lines.reject { |line| line.lstrip.start_with?('#') }
    refute code_lines.any? { |line| line.match?(/\brequire(?:_relative)?\b/) },
           'lib/leeni/tex_lex.rb must not require any internal or external file'
  end

  def test_tex_lex_loads_and_runs_standalone_in_fresh_process
    script = <<~'RUBY'
      tex_lex = ARGV.fetch(0)
      lib_dir = ARGV.fetch(1)
      require tex_lex
      loaded = $LOADED_FEATURES.select { |f| f.start_with?(lib_dir + File::SEPARATOR) }
      raise "unexpected internal loads: #{loaded.inspect}" unless loaded == [tex_lex]
      raise 'bad parity' unless LeeniTexLex.unescaped_char_indices('\\\\&a\&b&', '&') == [2, 7]
      raise 'bad comment' unless LeeniTexLex.latex_comment_start('a\%b\\\\%c') == 6
      raise 'bad strip keep' unless LeeniTexLex.strip_latex_comments("% c\nx\n", keep_comment_only_lines: true) == "\nx\n"
      raise 'bad strip drop' unless LeeniTexLex.strip_latex_comments("% c\nx\n", keep_comment_only_lines: false) == "x\n"
      print 'OK'
    RUBY

    out, err, status = Open3.capture3(RbConfig.ruby, '-e', script, TEX_LEX_PATH, LIB_DIR)
    assert status.success?, "standalone tex_lex failed: #{err}"
    assert_equal 'OK', out
  end

  def test_scrub_utf8_and_required_keyword
    require TEX_LEX_PATH
    valid = 'ok'
    assert_same valid, LeeniTexLex.scrub_utf8(valid)
    bad = "a\xFFb".dup.force_encoding(Encoding::UTF_8)
    assert LeeniTexLex.scrub_utf8(bad).valid_encoding?
    assert_raises(ArgumentError) { LeeniTexLex.strip_latex_comments('x % y') }
  end

  def test_strip_latex_comments_returns_mutable_empty_and_scrubs_invalid_utf8
    require TEX_LEX_PATH
    empty = LeeniTexLex.strip_latex_comments('', keep_comment_only_lines: false)
    assert_equal '', empty
    refute_predicate empty, :frozen?

    bad = "a\xFFb".dup.force_encoding(Encoding::UTF_8)
    cleaned = LeeniTexLex.strip_latex_comments(bad, keep_comment_only_lines: false)
    assert_predicate cleaned, :valid_encoding?
  end

  def test_brace_matches_balanced_bracket_and_control_word_pattern
    require TEX_LEX_PATH
    assert_equal({ 0 => 4, 2 => 3 }, LeeniTexLex.brace_matches('{a{}}'))
    assert_equal({ 0 => 4 }, LeeniTexLex.brace_matches('{\\{a}}'))
    assert_equal({ 0 => 2, 4 => 6 }, LeeniTexLex.brace_matches("{%}\n{x}"))
    assert_equal({ 0 => 6 }, LeeniTexLex.brace_matches("{% }\n }", skip_comments: true))
    assert_equal({ 0 => 6, 2 => 4 }, LeeniTexLex.brace_matches('{a{b}c}'))
    assert_equal({}, LeeniTexLex.brace_matches('}{'))
    assert_equal({ 0 => 6 }, LeeniTexLex.brace_matches("{%}\n  }", skip_comments: true))

    assert_equal 7, LeeniTexLex.balanced_bracket('[{a]b}]rest', 0)
    assert_equal 8, LeeniTexLex.balanced_bracket("[a % ]\n]x", 0, skip_comments: true)
    assert_nil LeeniTexLex.balanced_bracket('[unclosed', 0)
    assert_nil LeeniTexLex.balanced_bracket('nope', 0)

    pat = LeeniTexLex.control_word_pattern(%w[to cite])
    assert_match pat, '\to x'
    refute_match pat, '\today'
    assert_match pat, '\cite{a}'
    refute_match pat, '\citet{a}'
  end

  def test_braces_balanced_and_balanced_brace_group
    require TEX_LEX_PATH
    assert LeeniTexLex.braces_balanced?('')
    assert LeeniTexLex.braces_balanced?('{a{b}c}')
    assert LeeniTexLex.braces_balanced?('\{\{')
    assert LeeniTexLex.braces_balanced?('a\\}b')
    refute LeeniTexLex.braces_balanced?('{unclosed')
    refute LeeniTexLex.braces_balanced?('}{')
    refute LeeniTexLex.braces_balanced?('{a}}')

    assert_equal ['a{b}c', 7], LeeniTexLex.balanced_brace_group('{a{b}c}rest', 0)
    assert_equal ['a\\}b', 6], LeeniTexLex.balanced_brace_group('{a\\}b}x', 0)
    assert_equal ["% }\nx", 7], LeeniTexLex.balanced_brace_group("{% }\nx}y", 0, skip_comments: true)
    assert_equal ['% ', 4], LeeniTexLex.balanced_brace_group("{% }\nx}y", 0, skip_comments: false)
    assert_equal [nil, 0], LeeniTexLex.balanced_brace_group('{unclosed', 0)
    assert_equal [nil, 0], LeeniTexLex.balanced_brace_group('nope', 0)
    assert_equal [nil, nil], LeeniTexLex.balanced_brace_group('{a}', nil)
  end
end
