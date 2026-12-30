# frozen_string_literal: true

# ==============================================================================
# lib/leeni/meta_extractor.rb
#
# Metadata extractor for LaTeX papers (Title, Authors, Abstract, Page Count).
# Formats output for arXiv submissions, preserving supported inline MathJax.
# ==============================================================================

require 'open3'
require_relative 'platform'

module LaTeXMetaExtractor
  ARXIV_ABSTRACT_SYMBOLS = {
    '–' => '-', '—' => '--', '−' => '-', '‐' => '-', '…' => '...',
    '“' => '"', '”' => '"', '‘' => "'", '’' => "'", ' ' => ' ',
    '≤' => '\\leq', '≥' => '\\geq', '≠' => '\\ne', '×' => '\\times',
    '·' => '\\cdot', '∞' => '\\infty', '∈' => '\\in', '→' => '\\to',
    'α' => '\\alpha', 'β' => '\\beta', 'γ' => '\\gamma', 'δ' => '\\delta',
    'ε' => '\\epsilon', 'θ' => '\\theta', 'λ' => '\\lambda', 'μ' => '\\mu',
    'π' => '\\pi', 'ρ' => '\\rho', 'σ' => '\\sigma', 'φ' => '\\phi',
    'ω' => '\\omega'
  }.freeze

  ARXIV_ACCENTS = {
    "\u0301" => "\\'", "\u0300" => '\\`', "\u0302" => '\\^',
    "\u0308" => '\\"', "\u0303" => '\\~', "\u0327" => '\\c',
    "\u030a" => '\\r', "\u0304" => '\\=', "\u0306" => '\\u',
    "\u030c" => '\\v', "\u0328" => '\\k', "\u0307" => '\\.'
  }.freeze

  GREEK_SYMBOLS = {
    'alpha' => 'α', 'beta' => 'β', 'gamma' => 'γ', 'delta' => 'δ',
    'epsilon' => 'ε', 'varepsilon' => 'ε', 'zeta' => 'ζ', 'eta' => 'η',
    'theta' => 'θ', 'vartheta' => 'θ', 'iota' => 'ι', 'kappa' => 'κ',
    'lambda' => 'λ', 'mu' => 'μ', 'nu' => 'ν', 'xi' => 'ξ',
    'pi' => 'π', 'varpi' => 'π', 'rho' => 'ρ', 'varrho' => 'ρ',
    'sigma' => 'σ', 'varsigma' => 'σ', 'tau' => 'τ', 'upsilon' => 'υ',
    'phi' => 'φ', 'varphi' => 'φ', 'chi' => 'χ', 'psi' => 'ψ', 'omega' => 'ω',
    'Gamma' => 'Γ', 'Delta' => 'Δ', 'Theta' => 'Θ', 'Lambda' => 'Λ',
    'Xi' => 'Ξ', 'Pi' => 'Π', 'Sigma' => 'Σ', 'Upsilon' => 'Υ',
    'Phi' => 'Φ', 'Psi' => 'Ψ', 'Omega' => 'Ω'
  }.freeze

  MATH_SYMBOLS = {
    'leq' => '≤', 'le' => '≤', 'geq' => '≥', 'ge' => '≥',
    'neq' => '≠', 'ne' => '≠', 'approx' => '≈', 'times' => '×',
    'cdot' => '·', 'in' => '∈', 'notin' => '∉', 'subset' => '⊂',
    'subseteq' => '⊆', 'cap' => '∩', 'cup' => '∪', 'to' => '→',
    'rightarrow' => '→', 'leftarrow' => '←', 'gets' => '←',
    'infty' => '∞', 'pm' => '±', 'mp' => '∓',
    'sum' => '∑', 'prod' => '∏', 'int' => '∫'
  }.freeze

  TEXT_MACROS_TO_STRIP = %w[thanks footnote].freeze
  TEXT_MACROS_TO_UNWRAP = %w[textbf textit texttt textmd textsc textsl textnormal emph text mathsf mathbf mathit mathrm].freeze
  MATH_FUNCTIONS = %w[log ln exp min max sin cos tan det dim ker].freeze
  MATH_REPLACEMENTS = GREEK_SYMBOLS.merge(MATH_SYMBOLS).merge(MATH_FUNCTIONS.to_h { |f| [f, f] }).freeze
  MATH_TOKEN_PATTERN = /\\(#{Regexp.union(MATH_REPLACEMENTS.keys.sort_by { |k| -k.length }).source})\b/
  MATH_FONT_PATTERN = /\\(?:mathbb|mathcal|mathfrak)\{([A-Za-z])\}/
  MATH_SQRT_PATTERN = /\\sqrt\{([^}]+)\}/
  MATH_INLINE_PATTERN = /\$([^$]+)\$/

  def self.extract(main_tex, base_dir: '.', pdf_path: nil, fls_path: nil, log_path: nil, extra_comments: nil)
    raw_content = LaTeXUtils.safe_read(File.join(base_dir, main_tex))
    title = extract_title(raw_content)
    authors = extract_authors(raw_content, definitions: definitions_source(main_tex, base_dir))
    abstract = extract_abstract(raw_content)
    page_count = extract_page_count(pdf_path, log_path)
    fig_count = extract_figure_count(fls_path, base_dir)
    comments = format_comments(page_count, fig_count, extra_comments)

    {
      title: title,
      authors: authors,
      abstract: abstract,
      abstract_form: extract_abstract_for_arxiv(raw_content),
      page_count: page_count,
      fig_count: fig_count,
      comments: comments
    }
  end

  def self.preceding_backslash_count(text, idx)
    count = 0
    k = idx - 1
    while k >= 0 && text[k] == '\\'
      count += 1
      k -= 1
    end
    count
  end

  def self.sanitize_utf8(text)
    str = text.to_s
    str.valid_encoding? ? str : str.dup.force_encoding(Encoding::UTF_8).scrub
  end

  # Maps each unescaped '{' offset to the index of its matching '}'.
  def self.build_brace_matches(text)
    matches = {}
    stack = []
    i = 0
    len = text.length
    while i < len
      ch = text[i]
      if ch == '\\'
        i += 2
        next
      end
      if ch == '{'
        stack << i
      elsif ch == '}' && stack.any?
        matches[stack.pop] = i
      end
      i += 1
    end
    matches
  end

  def self.extract_balanced_braces(text, start_pos)
    return nil if start_pos.nil? || text[start_pos] != '{'

    depth = 0
    i = start_pos
    len = text.length
    while i < len
      c = text[i]
      if c == '\\'
        i += 2
        next
      end
      if c == '{'
        depth += 1
      elsif c == '}'
        depth -= 1
        return text[(start_pos + 1)...i] if depth.zero?
      end
      i += 1
    end
    nil
  end

  def self.find_macro_content(text, macro_name)
    text = sanitize_utf8(text)
    pattern = /\\#{Regexp.escape(macro_name)}(?:\[[^\]]*\])?\s*\{/
    idx = text.index(pattern)
    return nil unless idx

    brace_start = text.index('{', idx)
    extract_balanced_braces(text, brace_start)
  end

  # Single-pass O(n) stack unwrapper/stripper mutating `str` in place.
  def self.unwrap_macros(str, macros, replace_with_inner: false)
    return str if macros.empty? || !str.include?('\\')

    open_re = /\\(?:#{Regexp.union(macros).source})(?![A-Za-z@])\s*\{/
    mode = replace_with_inner ? :unwrap : :strip
    str.replace(unwrap_macros_scan(str, open_re, mode))
  end

  def self.unwrap_macros_scan(str, open_re, mode)
    frames = []
    buf = +''
    i = 0
    len = str.length
    while i < len
      ch = str[i]
      if ch == '\\'
        i, buf = consume_unwrap_backslash(str, i, open_re, mode, frames, buf)
      elsif ch == '{'
        frames << [buf, :keep, '{']
        buf = +''
        i += 1
      elsif ch == '}' && frames.any?
        buf = close_unwrap_frame(frames.pop, buf)
        i += 1
      else
        next_special = str.index(/[\\{}]/, i) || len
        buf << str[i...next_special]
        i = next_special
      end
    end
    buf = close_unclosed_frame(frames.pop, buf) while frames.any?
    buf
  end

  def self.consume_unwrap_backslash(str, idx, open_re, mode, frames, buf)
    m = open_re.match(str, idx)
    if m && m.begin(0) == idx
      frames << [buf, mode, m[0]]
      [m.end(0), +'']
    else
      buf << str[idx, 2]
      [idx + 2, buf]
    end
  end

  def self.close_unwrap_frame(frame, buf)
    prev, frame_mode, prefix = frame
    case frame_mode
    when :keep then prev << prefix << buf << '}'
    when :unwrap then prev << buf
    when :strip then prev
    end
  end

  def self.close_unclosed_frame(frame, buf)
    prev, _mode, prefix = frame
    prev << prefix << buf
  end

  def self.clean_latex_formatting(text)
    return '' if text.nil?

    str = text.dup
    unwrap_macros(str, TEXT_MACROS_TO_STRIP, replace_with_inner: false)
    unwrap_macros(str, TEXT_MACROS_TO_UNWRAP, replace_with_inner: true)

    str.gsub!(/\\\\(\[[^\]]*\])?/, ' ')
    str.gsub!('\\newline', ' ')
    str.gsub!('~', ' ')
    str.gsub!('\\%', '%')
    strip_accent_macros(str)
    str
  end

  # Accent macros taking an argument. The set used to be only ' " ` ^ ~ = .
  # plus \c, so every other one survived into the extracted name -- and
  # verify_arxiv_authors_match rejects any name containing a backslash, so
  # Erdos, Novak, Jorgensen and Ulam each blocked --arxiv outright with a
  # message blaming the user's \author formatting for a gap in this cleaner.
  # Split by spelling, not by meaning. A symbol accent may sit directly against
  # its letter (\'e), but a letter accent may not: \vS is a different macro from
  # \v S, and treating them alike made \b swallow the start of \beta.
  SYMBOL_ACCENTS = %w[' " ` ^ ~ = .].freeze
  LETTER_ACCENTS = %w[c v u r H k b d t].freeze

  # Standalone letter macros, which have no argument and may be written either
  # as \o or as \o{} and may be followed directly by text (\o rgensen).
  LIGATURE_MACROS = {
    'ss' => 'ss', 'AA' => 'AA', 'aa' => 'aa', 'AE' => 'AE', 'ae' => 'ae',
    'OE' => 'OE', 'oe' => 'oe', 'O' => 'O', 'o' => 'o', 'L' => 'L',
    'l' => 'l', 'i' => 'i', 'j' => 'j', 'DH' => 'D', 'dh' => 'd',
    'TH' => 'Th', 'th' => 'th', 'NG' => 'N', 'ng' => 'n'
  }.freeze

  def self.strip_accent_macros(str)
    symbols = SYMBOL_ACCENTS.map { |a| Regexp.escape(a) }.join('|')
    letters = LETTER_ACCENTS.join('|')

    str.gsub!(/\\(?:#{symbols})\s*\{([^{}]*)\}/, '\\1')
    str.gsub!(/\\(?:#{symbols})\s*([A-Za-z])/, '\\1')
    str.gsub!(/\\(?:#{letters})(?![a-zA-Z])\s*\{([^{}]*)\}/, '\\1')
    str.gsub!(/\\(?:#{letters})(?![a-zA-Z])\s+([A-Za-z])/, '\\1')

    # Longest first, so \AA is not consumed as \A followed by 'A'.
    LIGATURE_MACROS.keys.sort_by { |k| -k.length }.each do |macro|
      str.gsub!(/\\#{macro}(?![a-zA-Z])\s*(?:\{\})?/, LIGATURE_MACROS[macro])
    end
    str
  end

  def self.clean_latex_math(text)
    return '' if text.nil?

    str = text.dup
    str.gsub!(/\\([\\$])/) { |m| m == '\\$' ? "\u0000D\u0000" : m }
    str.gsub!(MATH_TOKEN_PATTERN) { MATH_REPLACEMENTS[Regexp.last_match(1)] }
    str.gsub!(MATH_FONT_PATTERN, '\1')
    str.gsub!(MATH_SQRT_PATTERN, '√(\1)')
    str.gsub!(MATH_INLINE_PATTERN, '\1')
    str.delete('$').gsub("\u0000D\u0000", '$')
  end

  def self.extract_title(content)
    raw = find_macro_content(strip_tex_comments(sanitize_utf8(content)), 'title')
    return 'Untitled' if raw.nil? || raw.strip.empty?

    clean = clean_latex_formatting(raw)
    clean = clean_latex_math(clean)
    clean.gsub(/\s+/, ' ').strip
  end

  def self.extract_authors(content, definitions: content)
    names = extract_author_names(content, definitions: definitions)
    names.empty? ? 'Unknown' : names.join(', ')
  end

  # The main file with its \input and \include files inlined, comments kept,
  # so macros defined in a preamble file are seen; the file alone when it
  # cannot be flattened.
  def self.definitions_source(main_tex, base_dir = '.')
    LaTeXFlattener.flatten(main_tex, base_dir, nil, strip_comments: false)
  rescue StandardError
    LaTeXUtils.safe_read(File.join(base_dir, main_tex))
  end

  # A % not escaped by an odd run of backslashes starts a comment, which also
  # eats the line break and the next line's indentation (Har-%\nPeled is one word).
  TEX_COMMENT = /(?<!\\)((?:\\\\)*)%[^\n]*(?:\n[ \t]*)?/

  def self.strip_tex_comments(text) = text.gsub(TEX_COMMENT) { Regexp.last_match(1) }

  AUTHOR_NOTE_MACROS = %w[thanks footnote affil orcid email inst institution address].freeze
  MACRO_DEFINITION = /\\(?:(?:re|provide)?newcommand\*?\s*\{?\s*\\([A-Za-z@]+)\s*\}?\s*(?:\[(\d)\])?(\s*\[[^\]]*\])?|
                      [gex]?def\s*\\([A-Za-z@]+)([^{]*))\s*\{/x

  # Document macros whose body is an author note, as in
  # \newcommand{\DrorThanks}[1]{\thanks{Google; #1}}: name => [argc, has_opt].
  def self.author_note_wrappers(definitions)
    notes = /\\(?:#{AUTHOR_NOTE_MACROS.join('|')})(?![A-Za-z])/
    source = strip_tex_comments(sanitize_utf8(definitions))
    matches = build_brace_matches(source)
    wrappers = {}
    source.scan(MACRO_DEFINITION) do
      match = Regexp.last_match
      open = match.end(0) - 1
      close = matches[open]
      next unless close && source[(open + 1)...close].match?(notes)

      if match[1]
        wrappers[match[1]] = [match[2].to_i, !match[3].nil?]
      else
        wrappers[match[4]] = [match[5].count('#'), false]
      end
    end
    wrappers
  end

  # Removes each call of \name together with its optional [...] and mandatory braced arguments.
  def self.remove_macro_calls(str, name, argc, optional: false)
    call = /\\#{Regexp.escape(name)}(?![A-Za-z@])/
    mandatory = optional ? [argc - 1, 0].max : argc
    while (match = str.match(call))
      finish = consume_macro_call_args(str, match.end(0), mandatory, optional: optional)
      str[match.begin(0)...finish] = ''
    end
    str
  end

  def self.consume_macro_call_args(str, finish, mandatory, optional:)
    if optional
      opt_start = finish + (str[finish..][/\A\s*/]&.length || 0)
      opt_end = str[opt_start] == '[' ? str.index(']', opt_start + 1) : nil
      finish = opt_end + 1 if opt_end
    end
    mandatory.times do
      brace = finish + (str[finish..][/\A\s*/]&.length || 0)
      inner = extract_balanced_braces(str, brace)
      break unless inner

      finish = brace + inner.length + 2
    end
    finish
  end

  def self.extract_author_blocks(content)
    content = strip_tex_comments(sanitize_utf8(content))
    matches = build_brace_matches(content)
    raw_blocks = []
    content.scan(/\\author(?:\[[^\]]*\])?\s*\{/) do
      brace_start = Regexp.last_match.end(0) - 1
      close = matches[brace_start]
      raw_blocks << content[(brace_start + 1)...close] if close
    end
    raw_blocks
  end

  def self.clean_author_block(raw, wrappers = {})
    str = raw.dup
    wrappers.each do |name, spec|
      argc, has_opt = spec.is_a?(Array) ? spec : [spec, false]
      remove_macro_calls(str, name, argc, optional: has_opt)
    end
    unwrap_macros(str, AUTHOR_NOTE_MACROS, replace_with_inner: false)
    str
  end

  def self.parse_single_author_line(l)
    clean = clean_latex_formatting(l)
    clean = clean_latex_math(clean)
    clean.gsub(/\\orcidlink(?:\[[^\]]*\])?\s*\{[^}]*\}/, '')
         .gsub(/\\orcid\S*/, '')
         .gsub(/[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}/, '')
         .gsub(/\s+/, ' ')
         .strip
  end

  # DEFINITIONS is where the document's macros are read from (the flattened
  # source, see definitions_source); by default the content itself.
  def self.extract_author_names(content, definitions: content)
    raw_blocks = extract_author_blocks(content)
    return [] if raw_blocks.empty?

    wrappers = author_note_wrappers(definitions)
    authors = []
    raw_blocks.each do |raw|
      str = clean_author_block(raw, wrappers)
      str.split(/\\and(?![A-Za-z])/).each do |block|
        lines = block.split(/\\\\|\\newline/).map { |l| parse_single_author_line(l) }
        lines.reject! do |l|
          l.empty? || l =~ /department|university|institute|laboratory|school|college|center|address|\b(?:USA|UK|IL|CA|NY)\b|\d{4,}/i
        end
        authors.concat(lines)
      end
    end
    authors
  end

  def self.extract_abstract(content)
    raw = abstract_source(content)
    return '' if raw.nil?

    raw = strip_latex_comments(raw)
    raw.gsub!(/\\begin\{(?:itemize|enumerate)\}/, '')
    raw.gsub!(/\\end\{(?:itemize|enumerate)\}/, '')
    raw.gsub!(/\\item\s*/, '- ')

    clean = clean_latex_formatting(raw)
    clean = clean_latex_math(clean)

    paragraphs = clean.split(/\n[^\S\r\n]*\n+/).map do |p|
      p.gsub(/[[:space:]]+/, ' ').strip
    end.reject(&:empty?)

    paragraphs.join("\n\n")
  end

  def self.extract_abstract_for_arxiv(content)
    raw = abstract_source(content)
    return '' if raw.nil?

    raw = strip_latex_comments(raw)
    raw.gsub!(/\\begin\{(?:itemize|enumerate)\}/, '')
    raw.gsub!(/\\end\{(?:itemize|enumerate)\}/, '')
    raw.gsub!(/\\item\s*/, '- ')
    clean = protect_math(raw) do |text|
      text = clean_latex_formatting(text)
      text = clean_form_commands(text)
      ascii_form_text(text)
    end
    clean = ascii_form_text(clean)
    paragraphs = clean.split(/\n[^\S\r\n]*\n+/).filter_map do |paragraph|
      value = paragraph.gsub(/[[:space:]]+/, ' ').strip
      value.empty? ? nil : value
    end
    paragraphs.join("\n ")
  end

  def self.abstract_source(content)
    content = strip_latex_comments(sanitize_utf8(content))
    if content =~ /\\begin\{abstract\}(.*?)\\end\{abstract\}/m
      Regexp.last_match(1)
    elsif (idx = content.index(/\\abstract\s*\{/))
      extract_balanced_braces(content, content.index('{', idx))
    end
  end

  def self.protect_math(text)
    math = []
    protected = text.gsub(/\$[^$\n]*\$|\\\([^\n]*?\\\)|\\\[[\s\S]*?\\\]/) do |value|
      math << value
      "\u0000M#{math.length - 1}\u0000"
    end
    result = yield(protected)
    result.gsub(/\u0000M(\d+)\u0000/) { math[Regexp.last_match(1).to_i] }
  end

  def self.clean_form_commands(text)
    text.gsub(/\\[A-Za-z@]+\*?(?:\s*\{([^{}]*)\})?/, '\\1').gsub(/[{}]/, '')
  end

  def self.ascii_form_text(text)
    result = text.to_s.dup.force_encoding(Encoding::UTF_8).scrub
    ARXIV_ABSTRACT_SYMBOLS.each { |character, replacement| result.gsub!(character, replacement) }
    result = result.unicode_normalize(:nfkd)
    result = result.gsub(/([A-Za-z])([\u0300-\u036f]+)/) do
      base = Regexp.last_match(1)
      accents = Regexp.last_match(2).each_char.filter_map { |mark| ARXIV_ACCENTS[mark] }
      accents.empty? ? base : accents.join + base
    end
    result = result.gsub(/[\u0300-\u036f]/, '')
    result.encode(Encoding::US_ASCII, invalid: :replace, undef: :replace, replace: '')
  end

  def self.strip_latex_comments(text)
    text.gsub(/\r\n?/, "\n").lines.map do |line|
      comment_at = LaTeXUtils.latex_comment_start(line)
      next line unless comment_at

      prefix = line[0...comment_at]
      if prefix.strip.empty?
        ''
      else
        prefix + (line.end_with?("\n") ? "\n" : '')
      end
    end.join
  end

  def self.extract_page_count(pdf_path, log_path)
    if pdf_path && File.file?(pdf_path) && LaTeXUtils.command_available?('pdfinfo')
      out, _err, status = Open3.capture3('pdfinfo', LeeniPlatform.safe_arg_path(pdf_path))
      return Regexp.last_match(1).to_i if status.success? && out =~ /^Pages:\s*(\d+)/
    end

    if log_path && File.file?(log_path)
      content = LaTeXUtils.safe_read(log_path)
      return Regexp.last_match(1).to_i if content =~ /Output written on .*?\((\d+)\s+pages?/
    end

    nil
  end

  def self.extract_figure_count(fls_path, base_dir = '.')
    return 0 unless fls_path && File.file?(fls_path)

    fls_content = LaTeXUtils.safe_read(fls_path)
    cwd = File.expand_path(base_dir)
    count = 0
    fls_content.each_line do |line|
      next unless line.start_with?('INPUT ')

      path = line.delete_prefix('INPUT ').strip
      next if path.empty? || path.include?("\0") || LaTeXUtils.system_tex_file?(path)
      next unless path =~ /\.(pdf|png|jpg|jpeg|mps)$/i

      expanded = File.expand_path(path, cwd)
      count += 1 if LeeniPlatform.inside?(expanded, cwd) || expanded == cwd
    end
    count
  end

  def self.format_comments(page_count, fig_count, extra_comments = nil)
    parts = []
    parts << "#{page_count} #{page_count == 1 ? 'page' : 'pages'}" if page_count&.positive?
    parts << "#{fig_count} #{fig_count == 1 ? 'figure' : 'figures'}" if fig_count&.positive?
    base = parts.join(', ')
    base += '.' unless base.empty? || base.end_with?('.')
    if extra_comments && !extra_comments.strip.empty?
      base.empty? ? extra_comments.strip : "#{base} #{extra_comments.strip}"
    else
      base.empty? ? nil : base
    end
  end

  def self.format_meta_txt(meta)
    out = []
    out << 'Title:'
    out << meta[:title]
    out << ''
    out << 'Authors:'
    out << meta[:authors]
    out << ''
    if meta[:comments]
      out << 'Comments:'
      out << meta[:comments]
      out << ''
    end
    out << 'Abstract:'
    out << (meta[:abstract_form] || meta[:abstract])
    out << ''
    out.join("\n")
  end

  def self.write_meta_file(filename, meta_txt)
    if File.symlink?(filename)
      warn "leeni: refusing to overwrite symlinked metadata file: #{filename}"
      return false
    end
    LeeniPlatform.atomic_write(filename, meta_txt)
    true
  end
end
