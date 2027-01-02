# frozen_string_literal: true

# ==============================================================================
# lib/leeni/brace_checker.rb
#
# Lexical brace, bracket, and environment validator for LaTeX documents.
# Identifies mismatched braces/brackets and unclosed environments.
# ==============================================================================

require_relative 'diagnostic_record'
require_relative 'tex_lex'
require_relative 'utils'

class LaTeXBraceChecker
  VERBATIM_ENVS = %w[
    verbatim verbatim* Verbatim Verbatim* BVerbatim LVerbatim
    lstlisting minted filecontents filecontents* comment
    luacode luacode*
  ].freeze
  FLOAT_ENVS = %w[figure figure* table table* algorithm listing subfigure subtable].freeze
  UNNUMBERED_MATH_ENVS = %w[equation* align* alignat* gather* multline* flalign* eqnarray*].freeze

  # A line that defines a macro contains \begin/\end tokens that are part of the
  # definition body, not environment delimiters. Tracking them as real opens and
  # closes made the ubiquitous
  #   \newenvironment{note}{\begin{quote}\itshape}{\end{quote}}
  # report an unclosed brace "inside environment 'quote'" plus a stray closing
  # brace. Those findings carry index: -1000, so they sorted ahead of the real
  # TeX error, and check_source_braces returns on the first file with any error,
  # so they also stopped every other .tex file from being checked at all.
  # The braces on such a line are balanced, so plain counting gives the right
  # answer once the environment tracking is skipped.
  # \verb takes the character straight after it as the delimiter -- any
  # non-letter will do. \lstinline / \mintinline additionally accept a
  # language name (including c++, c#, objective-c) and either brace-delimited
  # or custom-delimited code.
  INLINE_VERB_PATTERN = /\A\\verb\*?([^a-zA-Z\s])(.*?)\1/
  INLINE_LST_HEAD = /\A\\lstinline\*?(?:\[[^\]]*\])?/
  INLINE_MINT_HEAD = /\A\\mintinline\*?(?:\[[^\]]*\])?/
  INLINE_DELIM_CODE = /\A([^a-zA-Z\s{])(.*?)\1/
  MAX_BRACE_ERRORS = 50
  MAX_SNIPPET_CHARS = 200

  # A '%' inside a URL argument is a percent-escape, not a comment. Consuming
  # the whole argument here keeps scan_line's comment handling from truncating
  # the line and reporting the macro's own brace as unclosed. \href takes only
  # its first argument; the second is ordinary text and is scanned normally.
  URL_MACRO_PATTERN = /\A\\(?:url|nolinkurl|path|href)\s*\{/

  MACRO_DEFINITION_PATTERN = /\\(?:(?:re)?new(?:command|environment)|providecommand|
                               DeclareRobustCommand|(?:e|g|x)?def)\b/x

  LABEL_CONTAINER_ENVS = (FLOAT_ENVS + UNNUMBERED_MATH_ENVS).freeze
  LABEL_TOKEN_PATTERN = /\\(?:(begin|end)\{([^}]+)\}|captionof\b|caption\b|subcaption\b|label\{([^}]+)\})/

  # Environments nested in a float that only arrange content. A \label inside
  # them still names the float, so it is checked. Any other nested environment
  # (an enumerate, equation, theorem, custom list) steps its own counter, so a
  # \label there names an item or equation, not the float, and is skipped.
  LAYOUT_ENVS = %w[minipage center flushleft flushright raggedright raggedleft
                   tabular tabular* tabularx tabulary adjustbox tikzpicture
                   tiny scriptsize footnotesize small normalsize large Large].freeze
  VERBATIM_START_PATTERN = /\\begin\{(#{Regexp.union(VERBATIM_ENVS).source})\}/

  def self.valid_file_path?(path)
    path.is_a?(String) && !path.include?("\0") && File.file?(path)
  end

  def self.inline_code_length(rest)
    if (m = rest.match(INLINE_LST_HEAD))
      inline_code_arg_length(rest, m[0].length)
    elsif (m = rest.match(INLINE_MINT_HEAD))
      _, after_lang = LeeniTexLex.balanced_brace_group(rest, m[0].length)
      after_lang > m[0].length ? inline_code_arg_length(rest, after_lang) : nil
    end
  end

  def self.inline_code_arg_length(rest, pos)
    if rest[pos] == '{'
      _, after = LeeniTexLex.balanced_brace_group(rest, pos)
      return after > pos ? after : nil
    end
    m = rest[pos..]&.match(INLINE_DELIM_CODE)
    m ? pos + m[0].length : nil
  end

  # Consumes a \url/\href first argument allowing balanced nested {} and escaped \{ \}.
  def self.url_argument_length(rest)
    m = rest.match(URL_MACRO_PATTERN)
    return nil unless m

    idx = m[0].length
    depth = 1
    while idx < rest.length
      ch = rest[idx]
      if ch == '\\'
        idx += 2
        next
      end
      depth += 1 if ch == '{'
      depth -= 1 if ch == '}'
      return idx + 1 if depth.zero?

      idx += 1
    end
    nil
  end

  def self.check_file(path)
    return [] unless valid_file_path?(path)

    content = LaTeXUtils.safe_read(path)
    uncommented = content.each_line.map { |l| LaTeXUtils.strip_latex_comments(l) }.join
    return [] if uncommented.match?(ESCAPE_OR_BRACE_CATCODE)

    new(path, content).scan
  end

  # A file that changes the category of \, { or } (\catcode`\\=12 with ^ as
  # the escape, TeX.SE 148271) cannot be read lexically: \} there is a
  # character and a closing brace. Its braces are left to TeX.
  ESCAPE_OR_BRACE_CATCODE = /\\catcode\s*`\\?[\\{}]/

  def self.check_inverted_labels(path)
    return [] unless valid_file_path?(path)

    content = LaTeXUtils.safe_read(path)
    scan_inverted_labels(path, content)
  end

  INVISIBLE_CHARACTERS = {
    0x00A0 => 'non-breaking space', 0x00AD => 'soft hyphen', 0x200B => 'zero-width space',
    0x200C => 'zero-width non-joiner', 0x200D => 'zero-width joiner', 0x2060 => 'word joiner',
    0xFEFF => 'byte-order mark', 0x2028 => 'line separator', 0x2029 => 'paragraph separator',
    0x202A => 'bidi embedding', 0x202B => 'bidi embedding', 0x202C => 'bidi pop',
    0x202D => 'bidi override', 0x202E => 'bidi override'
  }.to_h { |code, name| [code.chr(Encoding::UTF_8), format('%<name>s U+%<code>04X', name: name, code: code)] }.freeze
  INVISIBLE_PATTERN = Regexp.union(INVISIBLE_CHARACTERS.keys)
  MAX_INVISIBLE_REPORTS = 5

  # Characters pasted from browsers and PDFs that typeset as nothing or as an
  # unbreakable space, so they survive compilation and corrupt spacing and
  # search in the PDF. Reported as warnings, at most a few per file.
  # Masks inline \verb/\lstinline/\mintinline spans with spaces (preserving
  # column offsets) and strips real % comments outside those spans.
  def self.mask_inline_code_and_comments(raw_line)
    raw_line = LeeniTexLex.scrub_utf8(raw_line)
    out = +''
    i = 0
    len = raw_line.length
    while i < len
      ch = raw_line[i]
      break if ch == '%'

      if ch == '\\'
        chunk, step = consume_backslash_for_mask(raw_line, i, len)
        out << chunk
        i += step
      else
        out << ch
        i += 1
      end
    end
    out
  end

  def self.consume_backslash_for_mask(raw_line, start, len)
    i = start
    i += 1 while i < len && raw_line[i] == '\\'
    count = i - start
    return [raw_line[start, count], count] if count.even?
    return [raw_line[start, count + 1], count + 1] if i < len && raw_line[i] == '%'

    last_bs = i - 1
    rest = raw_line[last_bs..]
    span_len = rest[INLINE_VERB_PATTERN]&.length || inline_code_length(rest) || url_argument_length(rest)
    return [raw_line[start, count], count] unless span_len

    ["#{raw_line[start, last_bs - start]}#{' ' * span_len}", (last_bs - start) + span_len]
  end

  def self.check_invisible_characters(path)
    return [] unless valid_file_path?(path)

    content = LaTeXUtils.safe_read(path).encode('UTF-8', invalid: :replace, undef: :replace)
    found = content.each_line.with_index(1).flat_map do |raw, line_no|
      mask_inline_code_and_comments(raw).enum_for(:scan, INVISIBLE_PATTERN).map do
        invisible_item(path, line_no, Regexp.last_match.begin(0) + 1, INVISIBLE_CHARACTERS[Regexp.last_match(0)])
      end
    end
    cap_invisible_reports(path, found)
  end

  # A citation command with an empty key: \cite{}[note] puts the note after the
  # command, where it is plain text, and the citation itself prints as [?].
  # LaTeX only says "Citation `' undefined", with no line; this names the line.
  EMPTY_CITATION_PATTERN = /\\([a-zA-Z]*cite[a-zA-Z]*)\*?\s*(?:\[[^\]]*\]\s*){0,2}\{\s*\}(\[)?/

  def self.each_non_verbatim_line(content)
    return enum_for(:each_non_verbatim_line, content) unless block_given?

    in_verbatim = false
    verbatim_end = nil
    content.each_line.with_index(1) do |raw_line, line_no|
      if in_verbatim
        if raw_line.include?("\\end{#{verbatim_end}}")
          in_verbatim = false
          verbatim_end = nil
        end
        next
      end

      line = mask_inline_code_and_comments(raw_line)
      if line =~ VERBATIM_START_PATTERN
        name = Regexp.last_match(1)
        unless line.include?("\\end{#{name}}")
          in_verbatim = true
          verbatim_end = name
        end
        next
      end

      yield line, line_no
    end
  end

  def self.check_empty_citations(path)
    return [] unless valid_file_path?(path)

    alerts = []
    each_non_verbatim_line(LaTeXUtils.safe_read(path)) do |line, line_no|
      next if line.match?(MACRO_DEFINITION_PATTERN)

      line.scan(EMPTY_CITATION_PATTERN) do
        match = Regexp.last_match
        next unless LeeniTexLex.preceding_backslash_count(line, match.begin(0)).even?

        alerts << empty_citation_alert(path, line_no, match[1], match[2])
      end
    end
    alerts
  end

  def self.empty_citation_alert(path, line_no, cmd, trailing_bracket)
    hint = if trailing_bracket
             "the [...] after it is plain text; write \\#{cmd}[note]{key}"
           else
             "give a key; a note goes in the optional argument, \\#{cmd}[note]{key}"
           end
    build_label_alert(path, line_no, "Empty \\#{cmd}{}: #{hint}", :empty_citation)
  end

  def self.invisible_item(path, line_no, col, name)
    Leeni::DiagnosticItem.new(
      type: :warn, file: path, line: line_no, line_str: line_no.to_s, col: col,
      text: "Warning: invisible character (#{name}) at column #{col}",
      alert_type: :invisible_character, base_color: :yellow, index: 70_000 + line_no
    )
  end

  def self.cap_invisible_reports(path, found)
    return found if found.size <= MAX_INVISIBLE_REPORTS

    rest = found.size - MAX_INVISIBLE_REPORTS
    summary = invisible_item(path, found[MAX_INVISIBLE_REPORTS][:line], 1, 'more')
    summary[:text] = "Warning: #{rest} more invisible characters in this file (first at line #{found[MAX_INVISIBLE_REPORTS][:line]})"
    found.first(MAX_INVISIBLE_REPORTS) << summary
  end

  def self.scan_inverted_labels(path, content)
    alerts = []
    float_stack = []
    in_verbatim = false
    verbatim_end = nil

    content.each_line.with_index(1) do |raw_line, line_no|
      if in_verbatim
        if raw_line.include?("\\end{#{verbatim_end}}")
          in_verbatim = false
          verbatim_end = nil
        end
        next
      end

      line = mask_inline_code_and_comments(raw_line)
      next if line.strip.empty?

      if line =~ VERBATIM_START_PATTERN
        name = Regexp.last_match(1)
        unless line.include?("\\end{#{name}}")
          in_verbatim = true
          verbatim_end = name
        end
        next
      end

      scan_line_for_labels(line, line_no, path, float_stack, alerts)
    end
    alerts
  end

  def self.scan_line_for_labels(line, line_no, path, float_stack, alerts)
    line.scan(LABEL_TOKEN_PATTERN) do
      match = Regexp.last_match
      next unless LeeniTexLex.preceding_backslash_count(line, match.begin(0)).even?

      handle_label_token(match, line_no, path, float_stack, alerts)
    end
  end

  def self.handle_label_token(match, line_no, path, float_stack, alerts)
    full = match[0]
    if match[1] == 'begin'
      push_label_env(match[2], line_no, float_stack)
    elsif match[1] == 'end'
      pop_label_env(match[2], float_stack)
    elsif full.start_with?('\\caption') || full.start_with?('\\subcaption')
      float_stack.last[:has_caption] = true if float_stack.any?
    elsif full.start_with?('\\label') && float_stack.any? && float_stack.last[:nested].empty?
      check_label_alert(path, line_no, match[3], float_stack.last, alerts)
    end
  end

  def self.push_label_env(env, line_no, float_stack)
    if LABEL_CONTAINER_ENVS.include?(env)
      float_stack << { env: env, line: line_no, has_caption: false, nested: [],
                       unnumbered: UNNUMBERED_MATH_ENVS.include?(env) }
    elsif float_stack.any? && !LAYOUT_ENVS.include?(env)
      float_stack.last[:nested] << env
    end
  end

  def self.pop_label_env(env, float_stack)
    return if float_stack.empty?

    current = float_stack.last
    if current[:nested].last == env
      current[:nested].pop
    elsif current[:env] == env
      float_stack.pop
    end
  end

  def self.check_label_alert(path, line_no, key, current_float, alerts)
    if current_float[:unnumbered]
      env = current_float[:env]
      msg = "\\label{#{key}} placed inside unnumbered #{env} environment"
      alerts << build_label_alert(path, line_no, msg, :unnumbered_label)
    elsif !current_float[:has_caption]
      env = current_float[:env]
      msg = "Inverted \\label{#{key}} before \\caption in #{env} environment"
      alerts << build_label_alert(path, line_no, msg, :inverted_label)
    end
  end

  def self.build_label_alert(path, line_no, msg, alert_type)
    Leeni::DiagnosticItem.new(
      file: path,
      line: line_no,
      col: 1,
      line_str: line_no.to_s,
      text: msg,
      alert_type: alert_type,
      base_color: :red,
      index: 50_000 + line_no
    )
  end

  def initialize(path, content)
    @path = path
    @lines = LeeniTexLex.scrub_utf8(content).lines
    @env_stack = []
    @brace_stack = []
    @errors = []
    @in_verbatim = false
    @verbatim_end = nil
    @in_macro_definition = false
  end

  def scan
    @lines.each_with_index do |raw_line, idx|
      scan_line(raw_line, idx + 1)
    end

    check_eof_unclosed
    @errors
  end

  private

  def scan_line(raw_line, line_no)
    @in_macro_definition = LaTeXUtils.strip_latex_comments(raw_line).match?(MACRO_DEFINITION_PATTERN)
    col = 0
    len = raw_line.length
    while col < len
      if @in_verbatim
        end_tag = "\\end{#{@verbatim_end}}"
        end_idx = raw_line.index(end_tag, col)
        break unless end_idx

        @in_verbatim = false
        @verbatim_end = nil
        col = end_idx + end_tag.length
        next
      end

      col = scan_char(raw_line, line_no, col, len)
      break if col.nil?
    end
  end

  def scan_char(raw_line, line_no, col, len)
    case raw_line[col]
    when '\\' then process_backslash(raw_line, line_no, col, len)
    when '%'  then nil
    when '{'
      @brace_stack << { line: line_no, col: col + 1, env: @env_stack.last, mismatch: nil }
      col + 1
    when '}'
      process_closing_brace(raw_line, line_no, col)
      col + 1
    when '['
      process_bracket_open
      col + 1
    when ']'
      process_bracket_close(line_no, col)
      col + 1
    else
      col + 1
    end
  end

  def process_backslash(raw_line, line_no, col, len)
    bs_start = col
    col += 1 while col < len && raw_line[col] == '\\'
    bs_count = col - bs_start

    return col unless bs_count.odd?
    return col + 1 if col < len && '{}%'.include?(raw_line[col])

    last_bs = col - 1
    rest = raw_line[last_bs..]
    match_env_or_macro(rest, line_no, last_bs) || col
  end

  def match_env_or_macro(rest, line_no, bs_start)
    if !@in_macro_definition && rest =~ /\A\\begin\{([a-zA-Z0-9_*]+)\}/
      handle_begin_env(Regexp.last_match(1), line_no, bs_start, Regexp.last_match(0).length)
    elsif !@in_macro_definition && rest =~ /\A\\end\{([a-zA-Z0-9_*]+)\}/
      process_env_end(Regexp.last_match(1), line_no)
      bs_start + Regexp.last_match(0).length
    elsif rest =~ /\A\\\[/
      @env_stack << { name: '\\[', line: line_no, col: bs_start + 1, brace_depth: @brace_stack.size }
      bs_start + 2
    elsif rest =~ /\A\\\]/
      process_env_end('\\[', line_no)
      bs_start + 2
    elsif (m = rest.match(INLINE_VERB_PATTERN))
      bs_start + m[0].length
    elsif (code_len = self.class.inline_code_length(rest))
      bs_start + code_len
    elsif (url_len = self.class.url_argument_length(rest))
      bs_start + url_len
    end
  end

  def handle_begin_env(name, line_no, bs_start, match_len)
    if VERBATIM_ENVS.include?(name)
      @in_verbatim = true
      @verbatim_end = name
    else
      @env_stack << { name: name, line: line_no, col: bs_start + 1, brace_depth: @brace_stack.size }
    end
    bs_start + match_len
  end

  def process_bracket_open
    return unless @brace_stack.any?

    @brace_stack.last[:bracket_depth] = (@brace_stack.last[:bracket_depth] || 0) + 1
  end

  def process_bracket_close(line_no, col)
    return unless @brace_stack.any?

    curr = @brace_stack.last
    depth = curr[:bracket_depth] || 0
    if depth.positive?
      curr[:bracket_depth] = depth - 1
    else
      curr[:mismatch] ||= {
        line: line_no,
        col: col + 1,
        open_line: curr[:line],
        open_col: curr[:col]
      }
    end
  end

  def process_closing_brace(raw_line, line_no, col)
    if @brace_stack.empty?
      return if @errors.size >= MAX_BRACE_ERRORS

      @errors << build_error(
        line_no, col + 1,
        "Extra closing brace '}' with no matching open brace",
        raw_line.chomp
      )
    else
      @brace_stack.pop
    end
  end

  def process_env_end(name, end_line)
    return if @env_stack.empty?

    matching_idx = @env_stack.rindex { |e| e[:name] == name }
    return unless matching_idx

    target_env = @env_stack[matching_idx]
    target_env[:end_line] = end_line
    @env_stack.slice!(matching_idx..-1)
  end

  def check_eof_unclosed
    @brace_stack.each do |unclosed|
      break if @errors.size >= MAX_BRACE_ERRORS

      alert_msg = nil
      if unclosed[:mismatch]
        m = unclosed[:mismatch]
        alert_msg = "Probable mistype at line #{m[:line]}:#{m[:col]} of '}' as ']'"
      end

      target_env = unclosed[:env]
      msg = if target_env
              end_str = target_env[:end_line] ? " (ended at line #{target_env[:end_line]})" : ''
              "Unclosed open brace '{' (opened on line #{unclosed[:line]}, col #{unclosed[:col]}) " \
                "inside environment '#{target_env[:name]}'#{end_str}"
            else
              "Unclosed open brace '{' (opened on line #{unclosed[:line]}, col #{unclosed[:col]}) reached end of file"
            end
      line_text = @lines[unclosed[:line] - 1].to_s.chomp
      @errors << build_error(unclosed[:line], unclosed[:col], msg, line_text, alert_msg: alert_msg)
    end
  end

  def build_error(line_no, col_no, message, snippet, alert_msg: nil)
    shown = snippet.to_s
    shown = "#{shown[0, MAX_SNIPPET_CHARS]}..." if shown.length > MAX_SNIPPET_CHARS
    err_block = ["! [leeni] #{message}"]
    err_block << "  Alert: #{alert_msg}" if alert_msg
    err_block << "l.#{line_no} #{shown}"

    Leeni::DiagnosticItem.new(
      file: @path,
      line: line_no,
      col: col_no,
      root_line: line_no,
      root_col: col_no,
      line_str: line_no.to_s,
      text: err_block.join("\n"),
      err_block: err_block,
      base_color: :red,
      has_alert: !alert_msg.nil?,
      index: -1000,
      source: :leeni,
      synthetic: true
    )
  end
end
