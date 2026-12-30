#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative 'test_env'
require 'minitest/autorun'

require_relative '../lib/leeni/config'

# parse_jsonc reads the user's whole configuration. A parse failure is not
# localised: it returns {} and every setting silently reverts to the template
# default, so the scanner has to be exactly right about string boundaries.
class TestJsoncParser < Minitest::Test
  def test_escaped_quote_does_not_end_the_string
    src = '{"arxiv": {"comments": "5 \" wide // note"}, "passes": 1}'
    cfg = LaTeXConfig.parse_jsonc(src)

    assert_equal 1, cfg['passes'], 'an escaped quote followed by // discarded the entire config'
    assert_equal '5 " wide // note', cfg.dig('arxiv', 'comments')
  end

  def test_escaped_quote_before_a_block_comment
    src = '{"arxiv": {"comments": "a \" b /* not a comment */ c"}, "passes": 2}'
    cfg = LaTeXConfig.parse_jsonc(src)

    assert_equal 2, cfg['passes']
    assert_equal 'a " b /* not a comment */ c', cfg.dig('arxiv', 'comments')
  end

  def test_paired_escaped_quotes_still_work
    src = '{"arxiv": {"comments": "see \"note\" // hidden"}, "passes": 3}'
    cfg = LaTeXConfig.parse_jsonc(src)

    assert_equal 3, cfg['passes']
    assert_equal 'see "note" // hidden', cfg.dig('arxiv', 'comments')
  end

  def test_escaped_backslash_at_end_of_string
    cfg = LaTeXConfig.parse_jsonc('{"a": "ends with a backslash \\\\", "passes": 2}')

    assert_equal 2, cfg['passes']
    assert_equal 'ends with a backslash \\', cfg['a']
  end

  def test_commas_inside_strings_are_preserved
    cfg = LaTeXConfig.parse_jsonc('{"arxiv": {"comments": "tables, ] and lists, } done"}}')

    assert_equal 'tables, ] and lists, } done', cfg.dig('arxiv', 'comments'),
                 'the trailing-comma rewrite deleted commas inside a string value'
  end

  def test_commas_inside_array_strings_are_preserved
    cfg = LaTeXConfig.parse_jsonc('{"zip": {"include": ["a, ]", "b"]}}')

    assert_equal ['a, ]', 'b'], cfg.dig('zip', 'include')
  end

  def test_real_trailing_commas_are_still_stripped
    cfg = LaTeXConfig.parse_jsonc(<<~JSONC)
      {
        // a line comment
        "engine": "lualatex",
        "passes": 2,
        "bib_dirs": ["refs", "bib", ],
        /* a block comment */
      }
    JSONC

    assert_equal 'lualatex', cfg['engine']
    assert_equal 2, cfg['passes']
    assert_equal %w[refs bib], cfg['bib_dirs']
  end

  def test_comments_outside_strings_are_still_removed
    cfg = LaTeXConfig.parse_jsonc('{"url": "http://x.org/a", // trailing
      "passes": 1}')

    assert_equal 1, cfg['passes']
    assert_equal 'http://x.org/a', cfg['url'], 'a // inside a string value was treated as a comment'
  end

  def test_jsonc_editor_fuzz2_regressions
    # UTF-8 BOM is stripped
    assert_equal({ 'a' => 1 }, LaTeXConfig.parse_jsonc("\uFEFF{\"a\":1}"))

    # Trailing comment containing } must not corrupt insertion
    out = LaTeXConfig.update_jsonc_key("{\n  \"a\": 1\n}\n// trailing } brace", 'b', 2)
    assert_equal({ 'a' => 1, 'b' => 2 }, LaTeXConfig.parse_jsonc(out))

    # Block-commented key must not be edited instead of adding active key
    out_blk = LaTeXConfig.update_jsonc_key("{\n  /*\n  \"foo\": 1\n  */\n  \"bar\": 2\n}", 'foo', 9)
    assert_equal({ 'foo' => 9, 'bar' => 2 }, LaTeXConfig.parse_jsonc(out_blk))

    # Exponent number replaced as a whole (not 1e5 -> 3e5)
    out_exp = LaTeXConfig.update_jsonc_key("{\n  \"foo\": 1e5,\n  \"bar\": 2\n}", 'foo', 3)
    assert_equal({ 'foo' => 3, 'bar' => 2 }, LaTeXConfig.parse_jsonc(out_exp))

    # Single-line object & array values replaced in place (no duplicate keys)
    out_one = LaTeXConfig.update_jsonc_key('{"foo": 1}', 'foo', 2)
    assert_equal 1, out_one.scan('"foo"').size
    assert_equal({ 'foo' => 2 }, LaTeXConfig.parse_jsonc(out_one))

    out_arr = LaTeXConfig.update_jsonc_key("{\n  \"foo\": [1, 2],\n  \"bar\": 2\n}", 'foo', 'new')
    assert_equal 1, out_arr.scan('"foo"').size
    assert_equal({ 'foo' => 'new', 'bar' => 2 }, LaTeXConfig.parse_jsonc(out_arr))

    # Nested section with braces in strings/comments and nested objects
    nested_src = "{\n  \"zip\": {\n    // } brace in comment\n    " \
                 "\"note\": \"brace } { in string\",\n    \"inner\": {\"a\": 1},\n    \"level\": 9\n  }\n}"
    out_nested = LaTeXConfig.update_nested_jsonc_key(nested_src, 'zip', 'level', 5)
    parsed = LaTeXConfig.parse_jsonc(out_nested)
    assert_equal 5, parsed.dig('zip', 'level')
    assert_equal 'brace } { in string', parsed.dig('zip', 'note')
    assert_equal({ 'a' => 1 }, parsed.dig('zip', 'inner'))
  end
end
