# frozen_string_literal: true

# ==============================================================================
# lib/leeni/tex_lex.rb
#
# Bottom-layer, zero-dependency, pure-string TeX lexical primitives.
# Must not require any internal leeni file, perform I/O, or hold mutable state.
# Enforced in a fresh Ruby process by test/test_tex_lex.rb.
# ==============================================================================

module LeeniTexLex
  module_function

  # Returns valid UTF-8 text: valid inputs are returned unchanged; invalid bytes
  # are scrubbed on a duplicate so callers' strings are never mutated.
  def scrub_utf8(text)
    str = text.to_s
    str.valid_encoding? ? str : str.dup.force_encoding(Encoding::UTF_8).scrub
  end

  def preceding_backslash_count(line, idx)
    cursor = idx
    cursor -= 1 while cursor.positive? && line[cursor - 1] == '\\'
    idx - cursor
  end

  # First index of `char` preceded by an even number of backslashes, else nil.
  def unescaped_char_index(line, char)
    index = -1
    while (index = line.index(char, index + 1))
      return index if preceding_backslash_count(line, index).even?
    end
    nil
  end

  # All indices of `char` preceded by an even number of backslashes.
  def unescaped_char_indices(line, char)
    indices = []
    index = -1
    while (index = line.index(char, index + 1))
      indices << index if preceding_backslash_count(line, index).even?
    end
    indices
  end

  # The first % after an even number of backslashes.
  def latex_comment_start(line)
    unescaped_char_index(line, '%')
  end

  # Strips TeX line comments. Callers must choose keep_comment_only_lines
  # explicitly: true preserves line numbers for diagnostics, false drops
  # comment-only lines completely.
  def strip_latex_comments(content, keep_comment_only_lines:)
    return +'' if content.nil? || content.empty?

    content = scrub_utf8(content)
    return content.dup if keep_comment_only_lines && !content.match?(/[%\r]/)

    content.gsub(/\r\n?/, "\n").lines.map do |line|
      comment_at = latex_comment_start(line)
      next line unless comment_at

      prefix = line[0...comment_at]
      if !keep_comment_only_lines && prefix.strip.empty?
        ''
      else
        prefix + (line.end_with?("\n") ? "\n" : '')
      end
    end.join
  end

  # Single-pass O(n) map from each '{' index to its matching '}' index.
  # Respects backslash escapes and optionally skips % line comments.
  def brace_matches(text, skip_comments: false)
    matches = {}
    stack = []
    i = 0
    len = text.length
    while i < len
      ch = text[i]
      if skip_comments && ch == '%'
        i = text.index("\n", i) || len
      elsif ch == '\\'
        i += 2
      else
        stack << i if ch == '{'
        matches[stack.pop] = i if ch == '}' && stack.any?
        i += 1
      end
    end
    matches
  end

  # Reads a balanced optional [...] argument beginning at `start` ('['),
  # ignoring ']' inside nested { ... } and optionally % line comments.
  # Returns index immediately after the closing ']', or nil if unclosed.
  def balanced_bracket(text, start, skip_comments: false)
    return nil unless text[start] == '['

    brace_depth = 0
    bracket_depth = 0
    i = start
    len = text.length
    while i < len
      ch = text[i]
      if skip_comments && ch == '%'
        i = text.index("\n", i) || len
      elsif ch == '\\'
        i += 2
      else
        brace_depth += { '{' => 1, '}' => -1 }.fetch(ch, 0)
        bracket_depth += { '[' => 1, ']' => -1 }.fetch(ch, 0) if brace_depth.zero?
        return i + 1 if ch == ']' && brace_depth.zero? && bracket_depth.zero?

        i += 1
      end
    end
    nil
  end

  # True when every unescaped '{' is balanced by a matching '}' with no stray '}'.
  def braces_balanced?(text)
    depth = 0
    i = 0
    len = text.length
    while i < len
      ch = text[i]
      if ch == '\\'
        i += 2
        next
      end
      depth += 1 if ch == '{'
      depth -= 1 if ch == '}'
      return false if depth.negative?

      i += 1
    end
    depth.zero?
  end

  # Reads a balanced { ... } group beginning at `start` ('{'), optionally
  # ignoring braces inside % line comments.
  # Returns [contents, index_after_closing_brace], or [nil, start] if unclosed.
  def balanced_brace_group(text, start, skip_comments: false)
    return [nil, start] if start.nil? || text[start] != '{'

    depth = 0
    i = start
    len = text.length
    while i < len
      ch = text[i]
      if skip_comments && ch == '%'
        i = text.index("\n", i) || len
      elsif ch == '\\'
        i += 2
      else
        depth += { '{' => 1, '}' => -1 }.fetch(ch, 0)
        return [text[(start + 1)...i], i + 1] if depth.zero?

        i += 1
      end
    end
    [nil, start]
  end

  # Matches any control word in `names` without matching a longer identifier prefix.
  def control_word_pattern(names)
    /\\(?:#{Regexp.union(names).source})(?![A-Za-z@])/
  end
end
