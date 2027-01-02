# frozen_string_literal: true

# ==============================================================================
# lib/leeni/flattener.rb
#
# Recursive LaTeX document flattener. Inlines \\input and \\include directives,
# strips comments, and cleans machine-specific styles.
# ==============================================================================

require 'set'
require_relative 'tex_lex'

module LaTeXFlattener
  LITERAL_ENV_OPEN = /\\begin\{(?<env>verbatim\*?|Verbatim|BVerbatim|LVerbatim|lstlisting|minted|comment)\}/
  INLINE_VERB_OPEN = /\\verb\*?(?![a-zA-Z])(?<vdelim>[^\s])[^\n]*?\k<vdelim>/
  INLINE_CODE_OPEN = /\\(?<code_cmd>lstinline|mintinline)(?![a-zA-Z])\*?(?:\[[^\]]*\])?/
  LITERAL_TOKEN = /#{LITERAL_ENV_OPEN.source}|#{INLINE_VERB_OPEN.source}|#{INLINE_CODE_OPEN.source}/

  # Splits `content` into alternating non-literal chunks (yielded) and literal
  # spans (passed through untouched). Tracks missing \end{env} tags so repeated
  # unclosed environments stay linear instead of scanning to EOF each time.
  def self.transform_tex(content)
    output = +''
    missing_ends = Set.new
    brace_matches = nil
    pos = 0
    chunk_start = 0

    while (m = LITERAL_TOKEN.match(content, pos))
      start = m.begin(0)
      if LeeniTexLex.preceding_backslash_count(content, start).odd?
        pos = start + 1
        next
      end
      brace_matches ||= build_literal_brace_matches(content) if m[:code_cmd]
      span_end = literal_span_end(content, m, missing_ends, brace_matches)
      unless span_end
        pos = m.end(0)
        next
      end
      output << yield(content[chunk_start...start])
      output << content[start...span_end]
      pos = chunk_start = span_end
    end
    output << yield(content[chunk_start..])
  end

  def self.literal_span_end(content, match, missing_ends, brace_matches = nil)
    if (env = match[:env])
      return nil if missing_ends.include?(env)

      close_tag = "\\end{#{env}}"
      close_idx = content.index(close_tag, match.end(0))
      if close_idx
        close_idx + close_tag.length
      else
        missing_ends << env
        nil
      end
    elsif match[:code_cmd]
      inline_code_span_end(content, match.end(0), match[:code_cmd], brace_matches)
    else
      match.end(0)
    end
  end

  def self.skip_hspaces(content, pos)
    pos += 1 while pos < content.length && [' ', "\t"].include?(content[pos])
    pos
  end

  def self.inline_code_span_end(content, pos, cmd, brace_matches = nil)
    pos = skip_hspaces(content, pos)
    if cmd == 'mintinline'
      pos = literal_brace_end(content, pos, brace_matches)
      return nil unless pos

      pos = skip_hspaces(content, pos)
    end
    ch = content[pos]
    return nil unless ch
    return literal_brace_end(content, pos, brace_matches) if ch == '{'
    return nil if ch.match?(/[\sa-zA-Z]/)

    eol = content.index("\n", pos + 1) || content.length
    close = content.index(ch, pos + 1)
    close && close < eol ? close + 1 : nil
  end

  def self.build_literal_brace_matches(content)
    matches = {}
    stack = []
    i = 0
    while i < content.length
      ch = content[i]
      if ch == '\\'
        i += 2
        next
      end
      stack << i if ch == '{'
      matches[stack.pop] = i if ch == '}' && stack.any?
      i += 1
    end
    matches
  end

  def self.literal_brace_end(content, start, brace_matches = nil)
    return nil unless content[start] == '{'

    if brace_matches
      close = brace_matches[start]
      return close ? close + 1 : nil
    end

    depth = 0
    i = start
    while i < content.length
      ch = content[i]
      if ch == '\\'
        i += 2
        next
      end
      depth += 1 if ch == '{'
      depth -= 1 if ch == '}'
      return i + 1 if depth.zero?

      i += 1
    end
    nil
  end

  def self.flatten(main_tex, base_dir = '.', strip_patterns = nil, strip_comments: true)
    inlined = inline_file(main_tex, base_dir, [])
    cleaned = clean_host_specific(inlined, strip_patterns)
    strip_comments ? strip_comments(cleaned) : cleaned
  end

  def self.within_tree?(candidate, base_expanded, real_base)
    expanded = File.expand_path(candidate)
    return false unless expanded == base_expanded || expanded.start_with?(base_expanded + File::SEPARATOR)

    real_cand = begin
      File.realpath(candidate)
    rescue StandardError
      nil
    end
    return false unless real_cand

    real_cand == real_base || real_cand.start_with?(real_base + File::SEPARATOR)
  end

  def self.inline_file(filepath, base_dir, stack)
    base_expanded = File.expand_path(base_dir)
    real_base = begin
      File.realpath(base_expanded)
    rescue StandardError
      base_expanded
    end

    real_path = File.expand_path(filepath, base_dir)
    return '' unless File.file?(real_path) && within_tree?(real_path, base_expanded, real_base)

    if stack.include?(real_path)
      chain = (stack + [real_path]).map { |path| File.basename(path) }.join(' -> ')
      raise "Cyclic LaTeX input detected: #{chain}"
    end

    stack << real_path
    entered = true
    content = LaTeXUtils.safe_read(real_path)
    file_dir = File.dirname(real_path)

    transform_tex(content) do |chunk|
      chunk.lines.map { |line| inline_line(line, base_expanded, real_base, file_dir, stack) }.join
    end
  ensure
    stack.pop if entered
  end

  def self.inline_line(line, base_expanded, real_base, file_dir, stack)
    comment_idx = inline_comment_index(line)
    code_part = comment_idx ? line[0...comment_idx] : line
    comment_part = comment_idx ? line[comment_idx..] : ''

    return line unless code_part =~ /\\(?:input|include)\{([^}]+)\}/

    has_newline = code_part.end_with?("\n")
    had_only_directives = code_part.gsub(/\\(?:input|include)\{[^}]+\}/, '').strip.empty?

    inlined_code = code_part.gsub(/\\(input|include)\{([^}]+)\}/) do |match|
      directive = Regexp.last_match(1)
      target = Regexp.last_match(2).strip
      candidate = resolve_input_target(target, base_expanded, real_base, file_dir)
      if candidate
        body = inline_file(candidate, base_expanded, stack)
        directive == 'include' ? "\\clearpage\n#{body}\n\\clearpage\n" : body
      else
        match
      end
    end

    if had_only_directives && comment_part.empty? && inlined_code.end_with?("\n")
      inlined_code = inlined_code.chomp if has_newline && inlined_code.end_with?("\n\n")
      inlined_code += "\n" unless inlined_code.end_with?("\n")
    end

    inlined_code + comment_part
  end

  # TeX resolves relative \input/\include paths from the document root first,
  # then falls back to the including file's directory; exact names precede .tex.
  def self.resolve_input_target(target, base_expanded, real_base, file_dir)
    names = target.end_with?('.tex') ? [target] : [target, "#{target}.tex"]
    roots = [base_expanded, file_dir].uniq
    roots.product(names).each do |root, name|
      candidate = File.expand_path(name, root)
      return candidate if File.file?(candidate) && within_tree?(candidate, base_expanded, real_base)
    end
    nil
  end

  CONDITIONAL_MACRO = '\IfFileExists'
  COMMENT_OR_CONDITIONAL = /%|\\IfFileExists(?![A-Za-z@])/

  # Strips \IfFileExists conditionals whose tested filename names a machine the
  # document should not depend on, reading balanced comment-aware groups so
  # nested braces and comments never corrupt surrounding TeX.
  def self.clean_host_specific(content, patterns = nil)
    raw = patterns.nil? ? LaTeXUtils::DEFAULT_STRIP_HOST_PATTERNS : Array(patterns)
    tokens = raw.map(&:to_s).reject(&:empty?)
    return content if tokens.empty?

    re = Regexp.union(tokens)
    transform_tex(content) { |chunk| strip_host_conditionals(chunk, re) }
  end

  def self.strip_host_conditionals(chunk, re)
    return chunk unless chunk.include?(CONDITIONAL_MACRO)

    matches = build_brace_matches(chunk)
    output = +''
    pos = 0
    while (m = COMMENT_OR_CONDITIONAL.match(chunk, pos))
      idx = m.begin(0)
      output << chunk[pos...idx]
      if m[0] == '%' && LeeniTexLex.preceding_backslash_count(chunk, idx).even?
        eol = chunk.index("\n", idx) || chunk.length
        output << chunk[idx...eol]
        pos = eol
      elsif m[0] == CONDITIONAL_MACRO && LeeniTexLex.preceding_backslash_count(chunk, idx).even?
        stop = host_conditional_end(chunk, idx, re, matches)
        pos = stop || emit_literal_macro(output, CONDITIONAL_MACRO, idx)
      else
        output << m[0]
        pos = m.end(0)
      end
    end
    output << chunk[pos..]
  end

  # Maps each unescaped, uncommented '{' offset to the index just past its
  # matching '}', making conditional scanning strictly O(n).
  def self.build_brace_matches(chunk)
    matches = {}
    stack = []
    i = 0
    while i < chunk.length
      ch = chunk[i]
      if ch == '%'
        i = chunk.index("\n", i) || chunk.length
        next
      end
      if ch == '\\'
        i += 2
        next
      end
      if ch == '{'
        stack << i
      elsif ch == '}' && stack.any?
        matches[stack.pop] = i + 1
      end
      i += 1
    end
    matches
  end

  def self.emit_literal_macro(output, macro, idx)
    output << macro
    idx + macro.length
  end

  def self.host_conditional_end(chunk, idx, re, matches)
    cursor = idx + CONDITIONAL_MACRO.length
    groups = []
    3.times do
      cursor = skip_blanks_and_comments(chunk, cursor)
      break unless chunk[cursor] == '{'

      after = matches[cursor]
      return nil unless after

      groups << chunk[(cursor + 1)...(after - 1)]
      cursor = after
    end
    return nil if groups.size < 2

    groups.first.match?(re) ? cursor : nil
  end

  def self.skip_blanks(text, index)
    index += 1 while index < text.length && text[index].match?(/[ \t\r\n]/)
    index
  end

  def self.skip_blanks_and_comments(text, index)
    loop do
      index = skip_blanks(text, index)
      break unless text[index] == '%' && LeeniTexLex.preceding_backslash_count(text, index).even?

      index = text.index("\n", index) || text.length
    end
    index
  end

  # Reads the balanced group beginning at `start` (which must be '{'),
  # ignoring braces inside % line comments.
  # Returns [contents, index_after_closing_brace], or [nil, start] if unclosed.
  def self.balanced_group(text, start)
    depth = 0
    i = start
    while i < text.length
      ch = text[i]
      if ch == '%'
        i = text.index("\n", i) || text.length
        next
      end
      if ch == '\\'
        i += 2
        next
      end
      if ch == '{'
        depth += 1
      elsif ch == '}'
        depth -= 1
        return [text[(start + 1)...i], i + 1] if depth.zero?
      end
      i += 1
    end
    [nil, start]
  end

  # Reads a balanced optional [...] argument beginning at `start` ('['),
  # ignoring ']' inside nested { ... } or % comments.
  def self.balanced_bracket(text, start)
    brace_depth = 0
    bracket_depth = 0
    i = start
    while i < text.length
      ch = text[i]
      if ch == '%'
        i = text.index("\n", i) || text.length
        next
      end
      if ch == '\\'
        i += 2
        next
      end
      brace_depth += { '{' => 1, '}' => -1 }.fetch(ch, 0)
      bracket_depth += { '[' => 1, ']' => -1 }.fetch(ch, 0) if brace_depth.zero?
      return i + 1 if ch == ']' && brace_depth.zero? && bracket_depth.zero?

      i += 1
    end
    nil
  end

  BIB_SYSTEM_MACRO = /\\(bibliographystyle|bibliography|printbibliography|addbibresource|ExecuteBibliographyOptions|usepackage)(?![A-Za-z@])/
  COMMENT_OR_BIB = /%|#{BIB_SYSTEM_MACRO.source}/
  DEF_PREFIX = /\\(?:(?:re)?newcommand|providecommand)\*?\s*\{\s*\z/

  def self.drop_other_bibliography_system(content, biblatex:)
    split = find_begin_document(content) || content.length
    changed = 0
    result = [[content[0...split], true], [content[split..], false]].map do |part, preamble|
      transform_tex(part) do |chunk|
        text, count = drop_bib_calls(chunk, biblatex: biblatex, preamble: preamble)
        changed += count
        text
      end
    end
    [result.join, changed]
  end

  def self.find_begin_document(content)
    offset = 0
    content.each_line do |line|
      cidx = inline_comment_index(line)
      code = cidx ? line[0...cidx] : line
      pos = code.index('\begin{document}')
      return offset + pos if pos && LeeniTexLex.preceding_backslash_count(code, pos).even?

      offset += line.length
    end
    nil
  end

  def self.build_comment_aware_brace_matches(text)
    matches = {}
    stack = []
    i = 0
    while i < text.length
      ch = text[i]
      if ch == '%'
        i = text.index("\n", i) || text.length
        next
      end
      if ch == '\\'
        i += 2
        next
      end
      stack << i if ch == '{'
      matches[stack.pop] = i if ch == '}' && stack.any?
      i += 1
    end
    matches
  end

  def self.drop_bib_calls(chunk, biblatex:, preamble:)
    out = +''
    pos = 0
    count = 0
    brace_matches = chunk.include?('{') ? build_comment_aware_brace_matches(chunk) : {}
    while (match = COMMENT_OR_BIB.match(chunk, pos))
      idx = m_start = match.begin(0)
      out << chunk[pos...idx]
      if match[0] == '%' && LeeniTexLex.preceding_backslash_count(chunk, idx).even?
        eol = chunk.index("\n", idx) || chunk.length
        out << chunk[idx...eol]
        pos = eol
      elsif match[1] && LeeniTexLex.preceding_backslash_count(chunk, m_start).even? && !definition_target?(chunk, m_start)
        finish, arg = bib_call_extent(chunk, match.end(0), braced: match[1] != 'printbibliography',
                                                           brace_matches: brace_matches)
        replacement = bib_call_replacement(match[1], arg, biblatex: biblatex, preamble: preamble)
        out << (replacement || chunk[m_start...finish])
        count += 1 if replacement
        pos = finish
      else
        out << match[0]
        pos = match.end(0)
      end
    end
    [out << chunk[pos..], count]
  end

  def self.definition_target?(chunk, idx)
    chunk[[idx - 64, 0].max...idx].match?(DEF_PREFIX)
  end

  # End of a call's optional [..] and (when BRACED) its {..} argument: [end, argument].
  def self.bib_call_extent(text, index, braced:, brace_matches: nil)
    cursor = skip_blanks_and_comments(text, index)
    if text[cursor] == '['
      after_opt = balanced_bracket(text, cursor)
      return [index, nil] unless after_opt

      index = after_opt
      cursor = skip_blanks_and_comments(text, index)
    end
    return [index, nil] unless braced && text[cursor] == '{'

    if brace_matches
      close = brace_matches[cursor]
      return close ? [close + 1, text[(cursor + 1)...close]] : [index, nil]
    end
    arg, after = balanced_group(text, cursor)
    arg ? [after, arg] : [index, nil]
  end

  # The text replacing a call, or nil to keep it.
  def self.bib_call_replacement(name, arg, biblatex:, preamble:)
    biblatex ? bibtex_call_replacement(name, arg, preamble) : biblatex_call_replacement(name, arg)
  end

  def self.bibtex_call_replacement(name, arg, preamble)
    return '' if name == 'bibliographystyle'
    return nil unless name == 'bibliography'
    return '' unless preamble && arg

    arg.split(',').map(&:strip).reject(&:empty?)
       .map { |db| "\\addbibresource{#{db.downcase.end_with?('.bib') ? db : "#{db}.bib"}}" }.join
  end

  def self.biblatex_call_replacement(name, arg)
    case name
    when 'printbibliography' then ''
    when 'addbibresource', 'ExecuteBibliographyOptions' then arg.nil? ? nil : ''
    when 'usepackage' then arg&.strip == 'biblatex' ? '' : nil
    end
  end

  def self.strip_comments(content)
    transform_tex(content) { |chunk| strip_comment_chunk(chunk) }
  end

  def self.strip_comment_chunk(content)
    output = +''
    content.each_line do |raw_line|
      line = raw_line.chomp
      if line =~ /^%!TEX\s+TS-program/i
        output << line << "\n"
        next
      end

      comment_idx = inline_comment_index(line)
      clean_line = comment_idx ? line[0...comment_idx] : line
      next if clean_line.nil?

      output << clean_line
      output << '%' if comment_idx
      output << "\n" if raw_line.end_with?("\n")
    end

    output
  end

  URL_MACROS = %w[\\url{ \\nolinkurl{ \\path{ \\href{].freeze

  def self.matching_url_macro(line, idx, bs_count = LeeniTexLex.preceding_backslash_count(line, idx))
    return nil unless bs_count.even?

    URL_MACROS.find { |m| line[idx, m.length] == m }
  end

  def self.inline_comment_index(line)
    url_depth = 0
    bs_run = 0
    i = 0
    len = line.length
    while i < len
      c = line[i]
      if c == '\\'
        if (macro = matching_url_macro(line, i, bs_run))
          url_depth += 1
          bs_run = 0
          i += macro.length
          next
        end
        bs_run += 1
        i += 1
        next
      end
      if url_depth.positive?
        url_depth += { '{' => 1, '}' => -1 }.fetch(c, 0)
      elsif c == '%' && bs_run.even?
        return i
      end
      bs_run = 0
      i += 1
    end
    nil
  end
end
