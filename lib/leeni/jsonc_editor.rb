# frozen_string_literal: true

# ==============================================================================
# lib/leeni/jsonc_editor.rb
#
# String-, comment-, and brace-aware JSONC key updater used by LaTeXConfig.
# Avoids corrupting trailing comments containing `}`, block-commented keys,
# exponent numbers (`1e5`), strings with braces, or nested sections.
# ==============================================================================

require 'json'

module LeeniJsoncEditor
  module_function

  def json_scalar(val)
    return val.to_json if val.is_a?(String)
    return 'null' if val.nil?
    raise JSON::GeneratorError, "Non-finite float #{val}" if val.is_a?(Float) && !val.finite?

    val.to_s
  end

  def update_key(content, key, val)
    json_val = json_scalar(val)
    open_idx = find_root_open_brace(content)
    return content unless open_idx

    close_idx, entries = scan_object_entries(content, open_idx)
    return content unless close_idx

    existing = entries.reverse_each.find { |e| e[:key] == key }
    return "#{content[0...existing[:value_start]]}#{json_val}#{content[existing[:value_end]..]}" if existing

    uncommented = uncomment_default_key(content, open_idx, close_idx, key, json_val)
    return uncommented if uncommented

    insert_key_before_close(content, close_idx, key, json_val)
  end

  def update_nested_key(content, section, key, val)
    open_idx = find_root_open_brace(content)
    return content unless open_idx

    close_idx, entries = scan_object_entries(content, open_idx)
    return content unless close_idx

    sec = entries.reverse_each.find { |e| e[:key] == section }
    if sec
      inner = content[sec[:value_start]...sec[:value_end]]
      updated = content[sec[:value_start]] == '{' ? update_key(inner, key, val) : "{ #{JSON.generate(key)}: #{json_scalar(val)} }"
      return "#{content[0...sec[:value_start]]}#{updated}#{content[sec[:value_end]..]}"
    end

    insert_key_before_close(content, close_idx, section, "{ #{JSON.generate(key)}: #{json_scalar(val)} }")
  end

  def insert_key_before_close(content, close_idx, key, raw_json_val)
    head = content[0...close_idx]
    pos = last_code_index(head)
    head = "#{head[0...pos]},#{head[pos..]}" if pos && !['{', ','].include?(head[pos - 1])
    "#{head.rstrip}\n  #{JSON.generate(key)}: #{raw_json_val}\n#{content[close_idx..]}"
  end

  # Only uncomments a single-line `// "key": scalar` placeholder at root depth outside /* */ blocks.
  def uncomment_default_key(content, open_idx, close_idx, key, json_val)
    scalar = /"(?:[^"\\]|\\.)*"|true|false|null|-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?/
    pat = %r{\A[ \t]*//[ \t]*#{Regexp.escape(JSON.generate(key))}\s*:\s*(?:#{scalar.source}),?}
    depth = 1
    in_block = false
    offset = open_idx + 1
    content[(open_idx + 1)...close_idx].each_line do |line|
      if depth == 1 && !in_block && line.match?(pat)
        replaced = line.sub(pat) { "  #{JSON.generate(key)}: #{json_val}," }
        return "#{content[0...offset]}#{replaced}#{content[(offset + line.length)..]}"
      end
      depth, in_block = advance_jsonc_line_state(line, depth, in_block)
      offset += line.length
    end
    nil
  end

  def advance_jsonc_line_state(line, depth, in_block)
    i = 0
    in_string = false
    while i < line.length
      if in_block
        close = line.index('*/', i)
        return [depth, true] unless close

        in_block = false
        i = close + 2
      elsif in_string
        in_string, i = step_jsonc_string(line, i)
      else
        in_block, in_string, depth, i = step_jsonc_code(line, i, in_string, depth)
        return [depth, false] if i.nil?
      end
    end
    [depth, in_block]
  end

  def step_jsonc_string(line, idx)
    ch = line[idx]
    return [true, idx + 2] if ch == '\\'
    return [false, idx + 1] if ch == '"'

    [true, idx + 1]
  end

  def step_jsonc_code(line, idx, in_string, depth)
    two = line[idx, 2]
    return [false, false, depth, nil] if two == '//'
    return [true, false, depth, idx + 2] if two == '/*'

    ch = line[idx]
    depth += 1 if ch == '{'
    depth -= 1 if ch == '}'
    [false, ch == '"' ? true : in_string, depth, idx + 1]
  end

  def find_root_open_brace(content)
    len = content.length
    start = content.start_with?("\uFEFF") ? 1 : 0
    i = skip_ws_and_comments(content, start, len)
    i < len && content[i] == '{' ? i : nil
  end

  def last_code_index(content)
    last_end = nil
    i = 0
    len = content.length
    while i < len
      skipped = skip_ws_and_comments(content, i, len)
      if skipped > i
        i = skipped
        next
      end
      i = content[i] == '"' ? (scan_string_end(content, i) || len) : i + 1
      last_end = i
    end
    last_end
  end

  # Returns [close_brace_idx, entries] for the JSONC object opening at `open_idx`.
  def scan_object_entries(content, open_idx)
    len = content.length
    entries = []
    i = open_idx + 1
    loop do
      i = skip_ws_and_comments(content, i, len)
      return [nil, entries] if i >= len
      return [i, entries] if content[i] == '}'

      i += 1 if content[i] == ','
      i = skip_ws_and_comments(content, i, len)
      return [nil, entries] if i >= len
      return [i, entries] if content[i] == '}'

      entry, i = read_object_entry(content, i, len)
      return [nil, entries] unless entry

      entries << entry
    end
  end

  def read_object_entry(content, i, len)
    return [nil, i] unless content[i] == '"'

    key_end = scan_string_end(content, i)
    return [nil, i] unless key_end

    key = JSON.parse(content[i...key_end])
    colon = skip_ws_and_comments(content, key_end, len)
    return [nil, i] unless content[colon] == ':'

    val_start = skip_ws_and_comments(content, colon + 1, len)
    val_end = scan_value_end(content, val_start, len)
    return [nil, i] unless val_end

    [{ key: key, value_start: val_start, value_end: val_end }, val_end]
  rescue JSON::ParserError
    [nil, i]
  end

  def scan_value_end(content, start, len)
    return nil if start >= len

    case content[start]
    when '"' then scan_string_end(content, start)
    when '{', '[' then scan_compound_end(content, start, len)
    else scan_literal_end(content, start, len)
    end
  end

  def scan_string_end(content, start)
    i = start + 1
    len = content.length
    while i < len
      ch = content[i]
      if ch == '\\'
        i += 2
        next
      end
      return i + 1 if ch == '"'

      i += 1
    end
    nil
  end

  def scan_compound_end(content, start, len)
    depth = 0
    i = start
    while i < len
      skipped = skip_comment_only(content, i, len)
      if skipped > i
        i = skipped
        next
      end
      ch = content[i]
      if ch == '"'
        i = scan_string_end(content, i)
        return nil unless i

        next
      end
      depth += { '{' => 1, '[' => 1, '}' => -1, ']' => -1 }.fetch(ch, 0)
      return i + 1 if depth.zero?

      i += 1
    end
    nil
  end

  def scan_literal_end(content, start, len)
    i = start
    i += 1 while i < len && !content[i].match?(/[\s,}\]]/) && !content[i, 2].match?(%r{\A//[/*]?|\A/\*})
    i > start ? i : nil
  end

  def skip_ws_and_comments(content, i, len)
    loop do
      i += 1 while i < len && content[i].match?(/\s/)
      skipped = skip_comment_only(content, i, len)
      return i if skipped == i

      i = skipped
    end
  end

  # Returns the index of '\n' (or len) for '//', the index past '*/' (or len)
  # for '/*', or nil when content[i, 2] does not start a comment.
  def comment_end(content, i, len)
    if content[i, 2] == '//'
      content.index("\n", i + 2) || len
    elsif content[i, 2] == '/*'
      close = content.index('*/', i + 2)
      close ? close + 2 : len
    end
  end

  def skip_comment_only(content, i, len)
    end_idx = comment_end(content, i, len)
    return i unless end_idx

    content[end_idx] == "\n" ? end_idx + 1 : end_idx
  end
end
