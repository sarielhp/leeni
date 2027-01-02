# frozen_string_literal: true

# ==============================================================================
# lib/leeni/arxiv_abstract.rb
#
# Expands document macros, normalizes LaTeX/MathJax delimiters and commands,
# formats abstracts for the arXiv submission form, and validates compliance.
# ==============================================================================

require_relative 'tex_lex'

module LaTeXArxivAbstract
  MAX_ABSTRACT_LENGTH = 1920
  MAX_EXPANSION_DEPTH = 16
  MAX_EXPANDED_BYTES = 65_536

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

  MATH_UNWRAP_MACROS = %w[ensuremath mathclap mathllap mathrlap].freeze
  TEXT_STRIP_MACROS = %w[thanks footnote index label color].freeze
  TEXT_UNWRAP_MACROS = %w[
    textbf textit textrm texttt textsc textsf textnormal textup textmd
    textsl emph text underline mbox hbox url mathbf mathit mathrm mathsf
  ].freeze
  TEXT_TWO_ARG_KEEP_SECOND = %w[href textcolor].freeze
  TEXT_TWO_ARG_KEEP_FIRST = %w[texorpdfstring].freeze

  XSPACE_NO_SPACE = /\A(?:\s|[,.;:!?)}\]'"\/~-]|\{\}|\z)/
  PROTECTED_ESCAPES = {
    '\\{' => "\u0000LB\u0000", '\\}' => "\u0000RB\u0000",
    '\\$' => "\u0000DL\u0000", '\\%' => "\u0000PC\u0000",
    '\\&' => "\u0000AM\u0000", '\\_' => "\u0000US\u0000",
    '\\#' => "\u0000SH\u0000"
  }.freeze
  RESTORED_ESCAPES = {
    "\u0000LB\u0000" => '{', "\u0000RB\u0000" => '}',
    "\u0000DL\u0000" => '\\$', "\u0000PC\u0000" => '%',
    "\u0000AM\u0000" => '&', "\u0000US\u0000" => '_',
    "\u0000SH\u0000" => '#'
  }.freeze
  ACCENT_COMMANDS = /\\(?:['"`^~=.](?:\{[^{}]*\}|\s*[A-Za-z])|[cvurHkbdt](?:\{[^{}]*\}|\s+[A-Za-z])(?![A-Za-z@]))/
  FORBIDDEN_REF_PATTERN = /\\(?:cite[a-zA-Z*]*|ref|eqref|cref|Cref|autoref|pageref)(?![A-Za-z@])/

  # Standard arXiv MathJax TeX/AMS control words split into small category lists.
  MATHJAX_GREEK = %w[
    alpha beta gamma delta epsilon varepsilon zeta eta theta vartheta iota kappa
    varkappa lambda mu nu xi pi varpi rho varrho sigma varsigma tau upsilon phi
    varphi chi psi omega Gamma Delta Theta Lambda Xi Pi Sigma Upsilon Phi Psi
    Omega digamma
  ].freeze

  MATHJAX_FONTS_TEXT = %w[
    mathbb mathcal mathfrak mathsf mathrm mathbf mathit mathtt mathscr mathbbm
    boldsymbol text textbf textit textsf texttt operatorname bm rm bf it sf tt
    cal scr bb frak
  ].freeze

  MATHJAX_OPERATORS = %w[
    log ln exp lg sin cos tan cot sec csc arcsin arccos arctan sinh cosh tanh
    coth min max sup inf lim limsup liminf arg det dim deg gcd hom ker Pr sum
    prod coprod int iint iiint oint bigcup bigcap bigoplus bigotimes bigvee
    bigwedge bigsqcup bigodot mod bmod pmod
  ].freeze

  MATHJAX_RELATIONS = %w[
    le leq ge geq ne neq eq equiv approx sim simeq cong propto asymp doteq
    leqslant geqslant leqq geqq lessapprox gtrapprox lesssim gtrsim coloneqq
    eqqcolon triangleq nless ngtr nleq ngeq nleqslant ngeqslant nsubseteq
    nsupseteq ncong nsim nparallel vDash Vdash nvdash nvDash lll ggg lt gt
    colon in notin ni subset subseteq supset supseteq subsetneq supsetneq
    sqsubset sqsubseteq sqsupset sqsupseteq prec preceq succ succeq ll gg
    mid nmid parallel perp models vdash dashv bowtie join
  ].freeze

  MATHJAX_ARROWS_SYMBOLS = %w[
    to gets rightarrow leftarrow mapsto longrightarrow longleftarrow
    longmapsto Rightarrow Leftarrow Leftrightarrow leftrightarrow implies
    iff impliedby uparrow downarrow updownarrow nearrow searrow swarrow
    nwarrow hookrightarrow hookleftarrow xrightarrow xleftarrow xRightarrow
    xLeftarrow xleftrightarrow xLeftrightarrow xhookrightarrow xhookleftarrow
    xmapsto xlongequal twoheadrightarrow twoheadleftarrow rightarrowtail
    leftarrowtail rightleftharpoons leftrightharpoons leadsto cdot times div
    pm mp oplus ominus otimes oslash odot cup cap setminus smallsetminus
    biguplus uplus sqcap sqcup bigcirc circ bullet star ast wedge vee lor
    land neg lnot forall exists nexists emptyset varnothing infty partial
    nabla aleph beth ell hbar wp imath jmath Re Im angle triangle square
    blacksquare Box Diamond lozenge blacklozenge diamond triangleleft
    triangleright bigtriangleup bigtriangledown dagger ddagger top bot sharp
    flat natural prime complement surd
  ].freeze

  MATHJAX_DELIMITERS = %w[
    left right middle big Big bigg Bigg bigl bigr Bigl Bigr biggl biggr
    Biggl Biggr bigm Bigm biggm Biggm langle rangle lfloor rfloor lceil
    rceil lvert rvert lVert rVert vert Vert lbrace rbrace lbrack rbrack
    lparen rparen ulcorner urcorner llcorner lrcorner backslash
  ].freeze

  MATHJAX_LAYOUT_ACCENTS = %w[
    frac tfrac dfrac cfrac binom tbinom dbinom choose sqrt root overline
    underline widehat widetilde tilde hat bar vec dot ddot dddot breve check
    acute grave overbrace underbrace overrightarrow overleftarrow
    overleftrightarrow underrightarrow underleftarrow underleftrightarrow
    stackrel overset underset substack sideset cancel bcancel xcancel
    phantom hphantom vphantom smash displaystyle textstyle scriptstyle
    scriptscriptstyle limits nolimits mbox hbox mathord mathbin mathrel
    mathopen mathclose mathpunct mathop mathinner strut mathstrut kern mkern
    mskip hspace vspace medspace thickspace quad qquad space enspace
    thinspace negthinspace not cr newline notag nonumber tag dots ldots
    cdots vdots ddots dotsc dotsb dotsm dotsi dotso begin end matrix pmatrix
    bmatrix Bmatrix vmatrix Vmatrix smallmatrix cases aligned gathered split
    color textcolor
  ].freeze

  MATHJAX_COMMANDS = (
    MATHJAX_GREEK + MATHJAX_FONTS_TEXT + MATHJAX_OPERATORS +
    MATHJAX_RELATIONS + MATHJAX_ARROWS_SYMBOLS + MATHJAX_DELIMITERS +
    MATHJAX_LAYOUT_ACCENTS
  ).uniq.to_h { |cmd| [cmd, true] }.freeze

  def self.format_for_arxiv(raw, defs: {})
    return '' if raw.nil?

    text = preprocess_abstract(raw, defs)
    text = normalize_math_delimiters(text)
    clean = protect_math_with_normalizer(text) { |segment| clean_text_segment(segment) }
    clean = ascii_form_text(clean)
    join_arxiv_paragraphs(clean).encode(Encoding::US_ASCII, invalid: :replace, undef: :replace, replace: '')
  end

  def self.preprocess_abstract(raw, defs)
    text = LeeniTexLex.strip_latex_comments(raw, keep_comment_only_lines: false)
    text.gsub!(/\\begin\{(?:itemize|enumerate)\}/, '')
    text.gsub!(/\\end\{(?:itemize|enumerate)\}/, '')
    text.gsub!(/\\item\s*/, '- ')
    text = expand_macros(text, defs) unless defs.nil? || defs.empty?
    resolve_xspace(text)
  end

  def self.expand_macros(text, defs)
    return text if defs.nil? || defs.empty? || !text.include?('\\')

    expandable = defs.reject { |_name, spec| spec[:expandable] == false }
    return text if expandable.empty?

    state = { bytes: 0 }
    expand_macros_loop(text, expandable, {}, 0, state)
  end

  def self.expand_macros_loop(text, defs, expanding, depth, state)
    if depth >= MAX_EXPANSION_DEPTH || state[:bytes] >= MAX_EXPANDED_BYTES
      out = +''
      append_bounded(out, text, state)
      return out
    end

    out = +''
    pos = 0
    while (match = /\\([A-Za-z@]+)/.match(text, pos))
      start = match.begin(0)
      append_bounded(out, text[pos...start], state)
      return out if state[:bytes] >= MAX_EXPANDED_BYTES

      pos = expand_macro_match(text, match, defs, expanding, depth, state, out)
      return out if state[:bytes] >= MAX_EXPANDED_BYTES
    end
    append_bounded(out, text[pos..], state)
    out
  end

  def self.append_bounded(out, chunk, state)
    return if chunk.nil? || chunk.empty?

    room = MAX_EXPANDED_BYTES - state[:bytes]
    return if room <= 0

    slice = chunk.bytesize <= room ? chunk : chunk.byteslice(0, room).scrub('')
    out << slice
    state[:bytes] += slice.bytesize
  end

  def self.expand_macro_match(text, match, defs, expanding, depth, state, out)
    start = match.begin(0)
    name = match[1]
    spec = defs[name]
    unless spec && !expanding.key?(name) && LeeniTexLex.preceding_backslash_count(text, start).even?
      append_bounded(out, match[0], state)
      return match.end(0)
    end

    parsed = consume_macro_arguments(text, match.end(0), spec)
    unless parsed
      append_bounded(out, match[0], state)
      return match.end(0)
    end

    args, finish = parsed
    substituted = substitute_macro_args(spec[:body], args)
    out << expand_macros_loop(substituted, defs, expanding.merge(name => true), depth + 1, state)
    finish
  end

  def self.consume_macro_arguments(text, pos, spec)
    args = []
    cursor = pos
    if spec[:has_opt]
      opt_val, cursor = read_optional_arg(text, cursor, spec[:opt_default].to_s)
      args << opt_val
    end
    mandatory = spec[:has_opt] ? [spec[:argc].to_i - 1, 0].max : spec[:argc].to_i
    mandatory.times do
      val, cursor = read_mandatory_arg(text, cursor)
      return nil if val.nil?

      args << val
    end
    [args, cursor]
  end

  def self.read_optional_arg(text, pos, default)
    cursor = skip_ws(text, pos)
    return [default, pos] unless text[cursor] == '['

    close = find_matching_bracket(text, cursor)
    return [default, pos] unless close

    [text[(cursor + 1)...close], close + 1]
  end

  def self.read_mandatory_arg(text, pos)
    cursor = skip_ws(text, pos)
    return [nil, pos] if cursor >= text.length

    if text[cursor] == '{'
      close = find_matching_brace(text, cursor)
      return [nil, pos] unless close

      [text[(cursor + 1)...close], close + 1]
    elsif text[cursor] == '\\'
      m = /\G\\(?:[A-Za-z@]+|.)/.match(text, cursor)
      m ? [m[0], m.end(0)] : [nil, pos]
    else
      [text[cursor], cursor + 1]
    end
  end

  def self.substitute_macro_args(body, args)
    body.gsub(/#([1-9])/) do
      match = Regexp.last_match
      idx = match[1].to_i - 1
      val = args[idx].to_s
      if val.match?(/\A[A-Za-z]/) && control_word_before?(body, match.begin(0))
        " #{val}"
      else
        val
      end
    end
  end

  def self.control_word_before?(text, pos)
    idx = pos
    idx -= 1 while idx.positive? && text[idx - 1].match?(/[A-Za-z]/)
    idx < pos && LeeniTexLex.preceding_backslash_count(text, idx).odd?
  end

  def self.skip_ws(text, pos)
    pos += 1 while pos < text.length && text[pos].match?(/\s/)
    pos
  end

  def self.find_matching_brace(text, start)
    find_delimited_close(text, start, '{', '}')
  end

  def self.find_matching_bracket(text, start)
    find_delimited_close(text, start, '[', ']')
  end

  def self.find_delimited_close(text, start, open_ch, close_ch)
    return nil unless text[start] == open_ch

    depth = 0
    i = start
    while i < text.length
      ch = text[i]
      if ch == '\\'
        i += 2
        next
      end
      depth += 1 if ch == open_ch
      depth -= 1 if ch == close_ch
      return i if depth.zero?

      i += 1
    end
    nil
  end

  def self.resolve_xspace(text)
    return text unless text.include?('\\xspace')

    text.gsub(/\\xspace(?![A-Za-z@])/) do
      match = Regexp.last_match
      next match[0] if LeeniTexLex.preceding_backslash_count(text, match.begin(0)).odd?

      text[match.end(0)..].match?(XSPACE_NO_SPACE) ? '' : ' '
    end
  end

  def self.normalize_math_delimiters(text)
    out = text.dup
    out.gsub!(/\\begin\{(equation\*?|displaymath|math)\}(.*?)\\end\{\1\}/m) { "$#{Regexp.last_match(2).strip}$" }
    out.gsub!(/(?<!\\)((?:\\\\)*)\$\$(.*?)\$\$/m) { "#{Regexp.last_match(1)}$#{Regexp.last_match(2).strip}$" }
    out.gsub!(/(?<!\\)((?:\\\\)*)\\\[(.*?)\\\]/m) { "#{Regexp.last_match(1)}$#{Regexp.last_match(2).strip}$" }
    out.gsub!(/(?<!\\)((?:\\\\)*)\\\((.*?)\\\)/m) { "#{Regexp.last_match(1)}$#{Regexp.last_match(2).strip}$" }
    out
  end

  def self.protect_math(text)
    math = []
    masked = mask_inline_math(text, math)
    result = yield(masked)
    result.gsub(/\u0000M(\d+)\u0000/) { math[Regexp.last_match(1).to_i] }
  end

  def self.protect_math_with_normalizer(text)
    math = []
    masked = mask_inline_math(text, math, normalize: true)
    result = yield(masked)
    result.gsub(/\u0000M(\d+)\u0000/) { math[Regexp.last_match(1).to_i] }
  end

  def self.mask_inline_math(text, math, normalize: false)
    return text unless text.include?('$')

    out = +''
    pos = 0
    next_blank = text.index(/\n[^\S\r\n]*\n/, 0)
    while (open = next_unescaped_dollar(text, pos))
      out << text[pos...open]
      next_blank = text.index(/\n[^\S\r\n]*\n/, open + 1) if next_blank && open + 1 > next_blank
      close = find_inline_math_close(text, open + 1, next_blank)
      unless close
        out << '$'
        pos = open + 1
        next
      end
      inner = text[(open + 1)...close]
      math << (normalize ? "$#{normalize_math_for_arxiv(inner)}$" : text[open..close])
      out << "\u0000M#{math.length - 1}\u0000"
      pos = close + 1
    end
    out << text[pos..]
  end

  def self.next_unescaped_dollar(text, from)
    idx = from
    while (found = text.index('$', idx))
      return found if LeeniTexLex.preceding_backslash_count(text, found).even?

      idx = found + 1
    end
    nil
  end

  def self.find_inline_math_close(text, start, next_blank)
    close = next_unescaped_dollar(text, start)
    return nil unless close && (!next_blank || close < next_blank)

    close
  end

  def self.normalize_math_for_arxiv(inner)
    str = inner.dup
    unwrap_macros_inplace(str, MATH_UNWRAP_MACROS, unwrap: true)
    unwrap_two_arg_macro(str, 'textcolor', keep: :second)
    strip_simple_macro_call(str, 'color')
    strip_simple_macro_call(str, 'index')
    strip_simple_macro_call(str, 'label')
    str.gsub!(/\\xspace(?![A-Za-z@])/, '')
    str.gsub!(/\\m(left|right|middle)(?![A-Za-z@])/, '\\\\\1')
    str.gsub!(/\\bm(?![A-Za-z@])/, '\\boldsymbol')
    str.gsub!(/\\(?:textrm|textnormal|textup|textmd)(?![A-Za-z@])/, '\\text')
    str.gsub!(/\\emph(?![A-Za-z@])/, '\\textit')
    ascii_form_text(str).gsub(/\s+/, ' ').strip
  end

  def self.clean_text_segment(segment)
    ensure_math = []
    str = mask_ensuremath(segment, ensure_math)
    str = clean_text_macros(str)
    str = convert_text_symbols(str)
    str = protect_and_clean_form(str)
    str = ascii_form_text(str)
    str.gsub(/\u0000E(\d+)\u0000/) { ensure_math[Regexp.last_match(1).to_i] }
  end

  def self.mask_ensuremath(segment, ensure_math)
    return segment unless segment.include?('\\ensuremath')

    brace_matches = build_brace_matches(segment)
    out = +''
    pos = 0
    while (match = /\\ensuremath(?![A-Za-z@])\s*\{/.match(segment, pos))
      start = match.begin(0)
      out << segment[pos...start]
      if LeeniTexLex.preceding_backslash_count(segment, start).odd?
        out << match[0]
        pos = match.end(0)
        next
      end
      brace = match.end(0) - 1
      close = brace_matches[brace]
      unless close
        out << match[0]
        pos = match.end(0)
        next
      end
      ensure_math << "$#{normalize_math_for_arxiv(segment[(brace + 1)...close])}$"
      out << "\u0000E#{ensure_math.length - 1}\u0000"
      pos = close + 1
    end
    out << segment[pos..]
  end

  def self.build_brace_matches(text)
    matches = {}
    stack = []
    i = 0
    while i < text.length
      ch = text[i]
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

  def self.clean_text_macros(str)
    result = str.dup
    TEXT_TWO_ARG_KEEP_SECOND.each { |name| unwrap_two_arg_macro(result, name, keep: :second) }
    TEXT_TWO_ARG_KEEP_FIRST.each { |name| unwrap_two_arg_macro(result, name, keep: :first) }
    unwrap_macros_inplace(result, TEXT_STRIP_MACROS, unwrap: false)
    unwrap_macros_inplace(result, TEXT_UNWRAP_MACROS.uniq, unwrap: true)
    result
  end

  def self.convert_text_symbols(str)
    str.gsub(/\\\\(\[[^\]]*\])?|\\(?:newline|linebreak)(?![A-Za-z@])/, ' ')
       .gsub(/\\(?:quad|qquad)(?![A-Za-z@])/, ' ')
       .gsub(/\\[ ,;:]/, ' ')
       .gsub(/(?<!\\)(?:\\\\)*\K~/, ' ')
       .gsub(%r{\\[!\-/]|\\noindent(?![A-Za-z@])}, '')
       .gsub(/\\(?:LaTeX|TeX|BibTeX)(?![A-Za-z@])/) { |m| m.delete_prefix('\\') }
       .gsub(/\\(?:ldots|dots|textellipsis)(?![A-Za-z@])/, '...')
       .gsub(/\\textendash(?![A-Za-z@])/, '--')
       .gsub(/\\textemdash(?![A-Za-z@])/, '---')
  end

  def self.protect_and_clean_form(str)
    accents = []
    masked = str.gsub(ACCENT_COMMANDS) do |value|
      accents << value
      "\u0000A#{accents.length - 1}\u0000"
    end
    PROTECTED_ESCAPES.each { |pat, token| masked.gsub!(pat, token) }
    cleaned = clean_form_commands(masked)
    RESTORED_ESCAPES.each { |token, value| cleaned.gsub!(token, value) }
    cleaned.gsub(/\u0000A(\d+)\u0000/) { accents[Regexp.last_match(1).to_i] }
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
      marks = Regexp.last_match(2).each_char.filter_map { |mark| ARXIV_ACCENTS[mark] }
      marks.empty? ? base : marks.join + base
    end
    result = result.gsub(/[\u0300-\u036f]/, '')
    result.encode(Encoding::US_ASCII, invalid: :replace, undef: :replace, replace: '')
  end

  def self.unwrap_two_arg_macro(str, name, keep:)
    return str unless str.include?("\\#{name}")

    re = /\\#{Regexp.escape(name)}(?![A-Za-z@])\s*\{/
    pos = 0
    while (match = re.match(str, pos))
      if LeeniTexLex.preceding_backslash_count(str, match.begin(0)).odd?
        pos = match.end(0)
        next
      end

      first_start = match.end(0) - 1
      first_close = find_matching_brace(str, first_start)
      break unless first_close

      second_start = skip_ws(str, first_close + 1)
      second_close = find_matching_brace(str, second_start)
      break unless second_close

      replacement = keep == :first ? str[(first_start + 1)...first_close] : str[(second_start + 1)...second_close]
      str[match.begin(0)..second_close] = replacement
      pos = match.begin(0)
    end
    str
  end

  def self.strip_simple_macro_call(str, name)
    unwrap_macros_inplace(str, [name], unwrap: false)
  end

  def self.unwrap_macros_inplace(str, macros, unwrap:)
    return str if macros.empty? || !str.include?('\\')

    open_re = /\G\\(?:#{Regexp.union(macros).source})(?![A-Za-z@])\s*\{/
    mode = unwrap ? :unwrap : :strip
    frames = []
    buf = +''
    i = 0
    while i < str.length
      ch = str[i]
      case ch
      when '\\'
        buf, i = step_unwrap_backslash(str, i, open_re, mode, frames, buf)
      when '{'
        frames << [buf, :keep, '{']
        buf = +''
        i += 1
      when '}'
        buf = frames.any? ? close_frame(frames.pop, buf) : (buf << '}')
        i += 1
      else
        next_sp = str.index(/[\\{}]/, i) || str.length
        next_sp = i + 1 if next_sp == i
        buf << str[i...next_sp]
        i = next_sp
      end
    end
    frames.reverse_each { |prev, _mode, prefix| buf = prev + prefix + buf }
    str.replace(buf)
  end

  def self.step_unwrap_backslash(str, idx, open_re, mode, frames, buf)
    m = open_re.match(str, idx)
    if m
      frames << [buf, mode, m[0]]
      [+'', m.end(0)]
    else
      buf << str[idx, 2]
      [buf, idx + 2]
    end
  end

  def self.close_frame(frame, buf)
    prev, frame_mode, prefix = frame
    case frame_mode
    when :keep then prev << prefix << buf << '}'
    when :unwrap then prev << buf
    else prev
    end
  end

  def self.join_arxiv_paragraphs(text)
    text.split(/\n[^\S\r\n]*\n+/).filter_map do |paragraph|
      value = paragraph.gsub(/[[:space:]]+/, ' ').strip
      value.empty? ? nil : value
    end.join("\n ")
  end

  def self.validate(formatted, raw_source: nil)
    warnings = []
    text = formatted.to_s
    warnings << "arXiv abstract is #{text.length} characters (arXiv limit is #{MAX_ABSTRACT_LENGTH})." if text.length > MAX_ABSTRACT_LENGTH
    warnings << 'arXiv abstract contains non-ASCII characters.' unless text.ascii_only?
    warnings << 'arXiv abstract contains unbalanced "$" math delimiters.' if count_unescaped_dollars(text).odd?
    validate_raw_refs(raw_source, warnings) if raw_source
    validate_math_spans(text, warnings)
    warnings
  end

  def self.validate_raw_refs(raw_source, warnings)
    stripped = LeeniTexLex.strip_latex_comments(raw_source, keep_comment_only_lines: false)
    found = stripped.scan(FORBIDDEN_REF_PATTERN).uniq
    return if found.empty?

    warnings << "arXiv abstract should be self-contained; found citation/reference command(s): #{found.join(', ')}"
  end

  def self.validate_math_spans(text, warnings)
    unsupported = {}
    unbalanced_braces = false
    spans = extract_inline_math_spans(text)
    spans.each do |inner|
      unbalanced_braces = true unless braces_balanced?(inner)
      collect_unsupported_mathjax(inner, unsupported)
    end
    warnings << 'arXiv abstract contains unbalanced braces inside math.' if unbalanced_braces
    return if unsupported.empty?

    names = unsupported.keys.map { |k| "\\#{k}" }.join(', ')
    warnings << "arXiv abstract contains macro(s) unsupported by arXiv MathJax: #{names}"
  end

  def self.extract_inline_math_spans(text)
    spans = []
    pos = 0
    while (open = next_unescaped_dollar(text, pos))
      close = next_unescaped_dollar(text, open + 1)
      break unless close

      spans << text[(open + 1)...close]
      pos = close + 1
    end
    spans
  end

  def self.count_unescaped_dollars(text)
    count = 0
    pos = 0
    while (idx = next_unescaped_dollar(text, pos))
      count += 1
      pos = idx + 1
    end
    count
  end

  def self.braces_balanced?(text)
    depth = 0
    i = 0
    while i < text.length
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

  def self.collect_unsupported_mathjax(math, unsupported)
    math.scan(/\\([A-Za-z]+)/) do
      match = Regexp.last_match
      next if LeeniTexLex.preceding_backslash_count(math, match.begin(0)).odd?

      cmd = match[1]
      unsupported[cmd] = true unless MATHJAX_COMMANDS.key?(cmd)
    end
  end
end
