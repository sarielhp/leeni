# frozen_string_literal: true

# ==============================================================================
# lib/leeni/meta_extractor.rb
#
# Metadata extractor for LaTeX papers (Title, Authors, Abstract, Page Count).
# Formats output for arXiv submissions, preserving supported inline MathJax.
# ==============================================================================

require 'open3'
require_relative 'arxiv_abstract'
require_relative 'flattener'
require_relative 'platform'
require_relative 'tex_lex'
require_relative 'utils'

module LaTeXMetaExtractor
  ARXIV_ABSTRACT_SYMBOLS = LaTeXArxivAbstract::ARXIV_ABSTRACT_SYMBOLS
  ARXIV_ACCENTS = LaTeXArxivAbstract::ARXIV_ACCENTS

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
    definitions = definitions_source(main_tex, base_dir, fls_path: fls_path)
    title = extract_title(raw_content, definitions: definitions)
    title_form = extract_title_for_arxiv(raw_content, definitions: definitions)
    authors = extract_authors(raw_content, definitions: definitions)
    raw_abstract = abstract_source(raw_content, definitions: definitions)
    abstract = extract_abstract(raw_content, definitions: definitions)
    abstract_form = extract_abstract_for_arxiv(raw_content, definitions: definitions)
    page_count = extract_page_count(pdf_path, log_path)
    fig_count = extract_figure_count(fls_path, base_dir)
    comments = format_comments(page_count, fig_count, extra_comments)

    {
      title: title,
      title_form: title_form,
      authors: authors,
      abstract: abstract,
      abstract_form: abstract_form,
      abstract_warnings: LaTeXArxivAbstract.validate(abstract_form, raw_source: raw_abstract),
      page_count: page_count,
      fig_count: fig_count,
      comments: comments
    }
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
    text = LeeniTexLex.scrub_utf8(text)
    pattern = /\\#{Regexp.escape(macro_name)}\s*(?:\[[^\]]*\])?\s*\{/
    idx = text.index(pattern)
    return nil unless idx

    brace_start = text.index('{', idx)
    extract_balanced_braces(text, brace_start)
  end

  # Single-pass O(n) stack unwrapper/stripper mutating `str` in place.
  def self.unwrap_macros(str, macros, replace_with_inner: false)
    LaTeXArxivAbstract.unwrap_macros_inplace(str, macros, unwrap: replace_with_inner)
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

  def self.extract_title(content, definitions: content)
    raw = find_macro_content(prepare_active_source(content, definitions), 'title')
    return 'Untitled' if raw.nil? || raw.strip.empty?

    clean = clean_latex_formatting(raw)
    clean = clean_latex_math(clean)
    clean.gsub(/\s+/, ' ').strip
  end

  def self.extract_title_for_arxiv(content, definitions: content)
    raw = find_macro_content(prepare_active_source(content, definitions), 'title')
    return 'Untitled' if raw.nil? || raw.strip.empty?

    LaTeXArxivAbstract.format_for_arxiv(raw, defs: extract_macro_defs(definitions)).gsub(/\s+/, ' ').strip
  end

  def self.extract_authors(content, definitions: content)
    names = extract_author_names(content, definitions: definitions)
    names.empty? ? 'Unknown' : names.join(', ')
  end

  STYLE_SEARCH_DIRS = ['', 'styles', 'macros', 'pkg', 'packages'].freeze
  MAX_LOCAL_STY_BYTES = 131_072
  PACKAGE_LOAD_RE = /\\(?:usepackage|RequirePackage)\*?\s*(?:\[[^\]]*\])?\s*\{([^}]+)\}/

  # The main file with its \input, \include, and local project .sty files
  # inlined, comments kept, so macros in preamble/style files are seen.
  def self.definitions_source(main_tex, base_dir = '.', fls_path: nil)
    source = begin
      LaTeXFlattener.flatten(main_tex, base_dir, nil, strip_comments: false)
    rescue StandardError
      LaTeXUtils.safe_read(File.join(base_dir, main_tex))
    end
    styles = local_style_sources(source, base_dir, fls_path)
    styles.empty? ? source : "#{styles.join("\n")}\n#{source}"
  end

  def self.local_style_sources(source, base_dir, fls_path)
    real_base = File.realpath(base_dir)
    paths = fls_style_paths(fls_path, base_dir) + package_style_paths(source, base_dir)
    seen = {}
    paths.filter_map { |path| read_local_style(path, real_base, seen) }
  rescue SystemCallError
    []
  end

  def self.fls_style_paths(fls_path, base_dir)
    return [] unless fls_path && File.file?(fls_path)

    LaTeXUtils.safe_read(fls_path).each_line.filter_map do |line|
      next unless line.start_with?('INPUT ')

      raw = line.delete_prefix('INPUT ').strip
      File.expand_path(raw, base_dir) if raw.end_with?('.sty') && !LaTeXUtils.system_tex_file?(raw)
    end
  end

  def self.package_style_paths(source, base_dir)
    names = strip_tex_comments(LeeniTexLex.scrub_utf8(source)).scan(PACKAGE_LOAD_RE).flat_map { |m| m[0].split(',') }
    names.map(&:strip).reject(&:empty?).flat_map do |pkg|
      STYLE_SEARCH_DIRS.map do |dir|
        rel = dir.empty? ? "#{pkg}.sty" : File.join(dir, "#{pkg}.sty")
        File.expand_path(rel, base_dir)
      end
    end
  end

  def self.read_local_style(path, real_base, seen)
    return nil unless File.file?(path) && !LaTeXUtils.system_tex_file?(path)
    return nil if File.basename(path).match?(/\A(?:biblatex|blx-)/i)

    real = File.realpath(path)
    return nil if seen[real] || !LeeniPlatform.inside?(real, real_base) || File.size(real) > MAX_LOCAL_STY_BYTES

    seen[real] = true
    LaTeXUtils.safe_read(real)
  rescue SystemCallError
    nil
  end

  # A % not escaped by an odd run of backslashes starts a comment, which also
  # eats the line break and the next line's indentation (Har-%\nPeled is one word).
  # Consecutive comments are collapsed together; a single space is inserted only
  # when removing the comment would glue a control word to a following ASCII letter.
  TEX_COMMENT = /(?<!\\)((?:\\\\)*)(?:%[^\n]*(?:\n[ \t]*)?)+/

  AUTHOR_NOTE_MACROS = %w[thanks footnote affil orcid email inst institution address].freeze
  AUTHOR_NAME_MACROS = %w[fnm sur spfx pfx sfx].freeze
  MACRO_DEFINITION = /\\(?:(?:(provide|(?:re)?new)command|DeclareRobustCommand)\*?\s*\{?\s*\\([A-Za-z@]+)\s*\}?\s*(?:\[(\d)\])?(\s*\[[^\]]*\])?|
                      [gex]?def\s*\\([A-Za-z@]+)([^{]*))\s*\{/x
  MATH_OPERATOR_DEF = /\\DeclareMathOperator(\*?)\s*\{?\s*\\([A-Za-z@]+)\s*\}?\s*\{/
  LET_MACRO_DEF = /\\let\s*\\([A-Za-z@]+)\s*=?\s*\\([A-Za-z@]+)(?![A-Za-z@])/
  NON_EXPANDABLE_BODY = /\\@|\\makeatletter|\\expandafter|\\csname|\\if[A-Za-z@]/
  SIMPLE_DEF_PARAMS = /\A(?:\s*#[1-9])*\z/

  COND_MATCH_TOKEN = /\\(?:newif\s*\\if[A-Za-z@]+|
    (?:(?:re)?new|provide)command\*?\s*\{?\s*\\if[A-Za-z@]+|
    DeclareRobustCommand\*?\s*\{?\s*\\if[A-Za-z@]+|
    [gex]?def\s*\\if[A-Za-z@]+|
    let\s*\\[A-Za-z@]+\s*=?\s*\\if[A-Za-z@]+|
    let\s*\\if[A-Za-z@]+|
    (else)(?![A-Za-z@])|
    (fi)(?![A-Za-z@])|
    (if(?!f(?![A-Za-z@]))[A-Za-z@]*)(?![A-Za-z@]))/x

  COND_SCAN_TOKEN = /\\(?:
    (newif)\s*\\(if[A-Za-z@]+)|
    (?:(?:(?:re)?new|provide)command|DeclareRobustCommand)\*?\s*\{?\s*\\([A-Za-z@]+)|
    [gex]?def\s*\\([A-Za-z@]+)|
    (ifx)\s*\\([A-Za-z@]+)\s*\\([A-Za-z@]+)|
    (ifdefined)\s*\\([A-Za-z@]+)|
    (if(?!f(?![A-Za-z@]))[A-Za-z@]*)(?![A-Za-z@])|
    ([A-Za-z@]+)(true|false)(?![A-Za-z@]))/x

  ABSTRACT_WRAPPER_BODY = /\\begin\{abstract\}|\\abstract(?![A-Za-z@])\s*\{/

  def self.strip_tex_comments(text)
    text.gsub(TEX_COMMENT) do
      match = Regexp.last_match
      prefix = match[1]
      if prefix.empty? && control_word_before?(text, match.begin(0)) && text[match.end(0)]&.match?(/\A[A-Za-z]\z/)
        ' '
      else
        prefix
      end
    end
  end

  def self.control_word_before?(text, pos)
    idx = pos
    idx -= 1 while idx.positive? && text[idx - 1].match?(/[A-Za-z]/)
    idx < pos && LeeniTexLex.preceding_backslash_count(text, idx).odd?
  end

  def self.build_conditional_matches(source)
    matches = {}
    stack = []
    source.scan(COND_MATCH_TOKEN) do
      match = Regexp.last_match
      start = match.begin(0)
      next if LeeniTexLex.preceding_backslash_count(source, start).odd?

      update_conditional_stack(stack, matches, match)
    end
    matches
  end

  def self.update_conditional_stack(stack, matches, match)
    if match[3]
      stack << [match.begin(0), nil]
    elsif match[1] && stack.any?
      stack.last[1] ||= [match.begin(0), match.end(0)]
    elsif match[2] && stack.any?
      if_pos, else_span = stack.pop
      matches[if_pos] = [else_span, [match.begin(0), match.end(0)]]
    end
  end

  def self.active_tex_source(text)
    return text unless text.include?('\\')

    cond_matches = build_conditional_matches(text)
    state = { defined: {}, ifs: {} }
    out = +''
    resolve_conditionals(text, 0, text.length, cond_matches, state, out)
    out
  end

  def self.resolve_conditionals(source, range_start, range_end, cond_matches, state, out)
    stack = [[range_start, range_end]]
    while (frame = stack.pop)
      pos, limit = frame
      while pos < limit && (match = COND_SCAN_TOKEN.match(source, pos))
        break if match.begin(0) >= limit

        out << source[pos...match.begin(0)]
        pos, pending = step_cond_match(source, match, limit, cond_matches, state, out)
        next unless pending

        stack.push([pos, limit], pending)
        pos = limit
      end
      out << source[pos...limit] if pos < limit
    end
  end

  def self.step_cond_match(source, match, limit, cond_matches, state, out)
    if LeeniTexLex.preceding_backslash_count(source, match.begin(0)).odd? || match.end(0) > limit
      out << match[0]
      return [match.end(0), nil]
    end
    unless match[5] || match[8] || match[10]
      record_macro_state(match, state)
      out << match[0]
      return [match.end(0), nil]
    end
    resolve_cond_token(source, match, cond_matches, state, out)
  end

  def self.resolve_cond_token(source, match, cond_matches, state, out)
    span = cond_matches[match.begin(0)]
    decision = span ? evaluate_conditional(match, state) : nil
    return [span[1][1], cond_branch_range(match, span, decision)] if span && !decision.nil?

    finish = span ? span[1][1] : match.end(0)
    out << source[match.begin(0)...finish]
    [finish, nil]
  end

  def self.cond_branch_range(match, span, decision)
    else_span, fi_span = span
    return [match.end(0), else_span ? else_span[0] : fi_span[0]] if decision
    return [else_span[1], fi_span[0]] if else_span

    nil
  end

  def self.evaluate_conditional(match, state)
    if match[5]
      left = match[6]
      right = match[7]
      return true if left == right
      return !state[:defined].key?(left) if right == 'undefined'
      return !state[:defined].key?(right) if left == 'undefined'

      nil
    elsif match[8]
      state[:defined].key?(match[9])
    elsif match[10] == 'iftrue'
      true
    elsif match[10] == 'iffalse'
      false
    else
      state[:ifs][match[10]]
    end
  end

  def self.record_macro_state(match, state)
    if match[1]
      state[:defined][match[2]] = true
      state[:ifs][match[2]] = false
    elsif match[3] || match[4]
      state[:defined][match[3] || match[4]] = true
    elsif match[11]
      if_name = "if#{match[11]}"
      state[:ifs][if_name] = (match[12] == 'true') if state[:ifs].key?(if_name)
    end
  end

  def self.extract_macro_defs(definitions)
    source = active_tex_source(strip_tex_comments(LeeniTexLex.scrub_utf8(definitions)))
    matches = build_brace_matches(source)
    defs = {}
    source.scan(MACRO_DEFINITION) do
      match = Regexp.last_match
      next if LeeniTexLex.preceding_backslash_count(source, match.begin(0)).odd?

      store_macro_def(defs, source, matches, match)
    end
    collect_math_operator_defs(defs, source, matches)
    collect_let_defs(defs, source)
    defs
  end

  def self.store_macro_def(defs, source, matches, match)
    open = match.end(0) - 1
    close = matches[open]
    return unless close

    name = match[2] || match[5]
    return if match[1] == 'provide' && defs.key?(name)

    body = source[(open + 1)...close]
    expandable = !body.match?(NON_EXPANDABLE_BODY)
    defs[name] = if match[2]
                   opt_default = match[4] ? match[4].strip.delete_prefix('[').delete_suffix(']') : nil
                   { argc: match[3].to_i, has_opt: !match[4].nil?, opt_default: opt_default,
                     body: body, expandable: expandable }
                 else
                   { argc: match[6].count('#'), has_opt: false, opt_default: nil,
                     body: body, expandable: expandable && match[6].match?(SIMPLE_DEF_PARAMS) }
                 end
  end

  def self.collect_math_operator_defs(defs, source, matches)
    source.scan(MATH_OPERATOR_DEF) do
      match = Regexp.last_match
      next if LeeniTexLex.preceding_backslash_count(source, match.begin(0)).odd?

      close = matches[match.end(0) - 1]
      next unless close

      inner = source[match.end(0)...close]
      defs[match[2]] = { argc: 0, has_opt: false, opt_default: nil,
                         body: "\\operatorname#{match[1]}{#{inner}}", expandable: true }
    end
  end

  def self.collect_let_defs(defs, source)
    source.scan(LET_MACRO_DEF) do
      match = Regexp.last_match
      next if LeeniTexLex.preceding_backslash_count(source, match.begin(0)).odd?

      name = match[1]
      target = match[2]
      next if name == target || %w[relax undefined].include?(target) || target.start_with?('if')

      defs[name] = { argc: 0, has_opt: false, opt_default: nil, body: "\\#{target}", expandable: true }
    end
  end

  def self.noop_wrapper_names(defs)
    defs.filter_map { |name, spec| name if spec[:argc] == 1 && !spec[:has_opt] && spec[:body].strip.empty? }
  end

  def self.abstract_wrapper_names(defs)
    defs.filter_map { |name, spec| name if spec[:argc] == 1 && !spec[:has_opt] && spec[:body].match?(ABSTRACT_WRAPPER_BODY) }
  end

  def self.prepare_active_source(content, definitions, preserve_newlines: false)
    raw = LeeniTexLex.scrub_utf8(content)
    stripped = preserve_newlines ? LeeniTexLex.strip_latex_comments(raw, keep_comment_only_lines: false) : strip_tex_comments(raw)
    text = active_tex_source(stripped)
    noop = noop_wrapper_names(extract_macro_defs(definitions))
    unwrap_macros(text, noop, replace_with_inner: false) unless noop.empty?
    text
  end

  # Document macros whose body is an author note, as in
  # \newcommand{\DrorThanks}[1]{\thanks{Google; #1}}: name => [argc, has_opt].
  def self.author_note_wrappers(definitions)
    notes = /\\(?:#{AUTHOR_NOTE_MACROS.join('|')})(?![A-Za-z])/
    extract_macro_defs(definitions).each_with_object({}) do |(name, spec), wrappers|
      wrappers[name] = [spec[:argc], spec[:has_opt]] if spec[:body].match?(notes)
    end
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
      opt_after = str[opt_start] == '[' ? LaTeXFlattener.balanced_bracket(str, opt_start) : nil
      finish = opt_after if opt_after
    end
    mandatory.times do
      brace = finish + (str[finish..][/\A\s*/]&.length || 0)
      inner = extract_balanced_braces(str, brace)
      break unless inner

      finish = brace + inner.length + 2
    end
    finish
  end

  def self.extract_author_blocks(content, definitions: content)
    content = prepare_active_source(content, definitions)
    matches = build_brace_matches(content)
    raw_blocks = []
    content.scan(/\\author\*?\s*(?:\[[^\]]*\])?\s*\{/) do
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
    str.gsub!(/\}\s*(?=\\(?:#{AUTHOR_NAME_MACROS.join('|')})(?![A-Za-z@]))/, '} ')
    unwrap_macros(str, AUTHOR_NAME_MACROS, replace_with_inner: true)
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
    raw_blocks = extract_author_blocks(content, definitions: definitions)
    return [] if raw_blocks.empty?

    wrappers = author_note_wrappers(definitions)
    authors = []
    raw_blocks.each do |raw|
      str = clean_author_block(raw, wrappers)
      str.split(/(?<!\\)(?:\\\\)*\K\\and(?![A-Za-z])/).each do |block|
        lines = block.split(/\\\\|\\newline/).map { |l| parse_single_author_line(l) }
        lines.reject! do |l|
          l.empty? || l =~ /department|university|institute|laboratory|school|college|center|address|\b(?:USA|UK|IL|CA|NY)\b|\d{4,}/i
        end
        authors.concat(lines)
      end
    end
    authors
  end

  def self.extract_abstract(content, definitions: content)
    raw = abstract_source(content, definitions: definitions)
    return '' if raw.nil?

    raw = LeeniTexLex.strip_latex_comments(raw, keep_comment_only_lines: false)
    raw.gsub!(/\\begin\{(?:itemize|enumerate)\}/, '')
    raw.gsub!(/\\end\{(?:itemize|enumerate)\}/, '')
    raw.gsub!(/\\item\s*/, '- ')
    raw = LaTeXArxivAbstract.resolve_xspace(LaTeXArxivAbstract.expand_macros(raw, extract_macro_defs(definitions)))
    unwrap_macros(raw, ['ensuremath'], replace_with_inner: true)

    clean = clean_latex_formatting(raw)
    clean = clean_latex_math(clean)

    paragraphs = clean.split(/\n[^\S\r\n]*\n+/).map do |p|
      p.gsub(/[[:space:]]+/, ' ').strip
    end.reject(&:empty?)

    paragraphs.join("\n\n")
  end

  def self.extract_abstract_for_arxiv(content, definitions: content)
    raw = abstract_source(content, definitions: definitions)
    return '' if raw.nil?

    LaTeXArxivAbstract.format_for_arxiv(raw, defs: extract_macro_defs(definitions))
  end

  def self.abstract_source(content, definitions: content)
    text = prepare_active_source(content, definitions, preserve_newlines: true)
    doc_idx = text.index(/\\begin\{document\}/)
    search = doc_idx ? text[doc_idx..] : text
    found = find_abstract_in_body(search, definitions)
    return found if found
    return nil unless doc_idx

    find_preamble_abstract(text[0...doc_idx])
  end

  def self.find_abstract_in_body(search, definitions)
    search.scan(/\\begin\{abstract\}(.*?)\\end\{abstract\}/m) do |inner,|
      return inner unless inner.match?(/#\d/)
    end
    search.scan(/\\abstract(?![A-Za-z@])\s*\{/) do
      inner = extract_balanced_braces(search, Regexp.last_match.end(0) - 1)
      return inner if inner && !inner.match?(/#\d/)
    end
    abstract_wrapper_names(extract_macro_defs(definitions)).each do |name|
      found = find_macro_content(search, name)
      return found if found
    end
    nil
  end

  def self.find_preamble_abstract(preamble)
    return nil unless preamble =~ /\\begin\{abstract\}(.*?)\\end\{abstract\}/m

    inner = Regexp.last_match(1)
    inner.match?(/#\d/) ? nil : inner
  end

  def self.protect_math(text, &)
    LaTeXArxivAbstract.protect_math(text, &)
  end

  def self.clean_form_commands(text)
    LaTeXArxivAbstract.clean_form_commands(text)
  end

  def self.ascii_form_text(text)
    LaTeXArxivAbstract.ascii_form_text(text)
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
    seen = {}
    fls_content.each_line do |line|
      next unless line.start_with?('INPUT ')

      path = line.delete_prefix('INPUT ').strip
      next if path.empty? || path.include?("\0") || LaTeXUtils.system_tex_file?(path)
      next unless path =~ /\.(pdf|png|jpg|jpeg|mps|eps)$/i

      expanded = File.expand_path(path, cwd)
      seen[expanded] = true if LeeniPlatform.inside?(expanded, cwd) || expanded == cwd
    end
    seen.size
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
    out << (meta[:title_form] || meta[:title])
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
