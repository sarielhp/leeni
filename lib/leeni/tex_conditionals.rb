# frozen_string_literal: true

# ==============================================================================
# lib/leeni/tex_conditionals.rb
#
# Iterative TeX conditional (\iftrue, \iffalse, \ifx, \ifdefined, \newif)
# resolver. Extracted from lib/leeni/meta_extractor.rb.
# ==============================================================================

require_relative 'tex_lex'

module LeeniTexConditionals
  COND_MATCH_TOKEN = /\\(?:newif\s*\\if[A-Za-z@]+|
    (?:(?:re)?new|provide)command\*?\s*\{?\s*\\if[A-Za-z@]+|
    DeclareRobustCommand\*?\s*\{?\s*\\if[A-Za-z@]+|
    [gex]?def\s*\\if[A-Za-z@]+|
    let\s*\\[A-Za-z@]+\s*=?\s*\\if[A-Za-z@]+|
    let\s*\\if[A-Za-z@]+|
    (?<else_tok>else)(?![A-Za-z@])|
    (?<fi_tok>fi)(?![A-Za-z@])|
    (?<if_tok>if(?!f(?![A-Za-z@]))[A-Za-z@]*)(?![A-Za-z@]))/x

  MACRO_DEF_HEADER = /\\(?:
    (?:(?:(?:re)?new|provide)command|DeclareRobustCommand)\*?\s*\{?\s*\\(?<name>[A-Za-z@]+)\s*\}?
      (?:\s*\[\d+\])?(?:\s*\[[^\]]*\])?\s*\{ |
    [gex]?def\s*\\(?<def_name>[A-Za-z@]+)(?:\#\d|[^\n{}])*\{
  )/x

  COND_SCAN_TOKEN = /\\(?:
    newif\s*\\(?<newif>if[A-Za-z@]+)|
    let\s*\\(?<let_lhs>[A-Za-z@]+)\s*=?\s*\\(?<let_rhs>[A-Za-z@]+)|
    (?:(?:(?:re)?new|provide)command|DeclareRobustCommand)\*?\s*\{?\s*\\(?<def_name>[A-Za-z@]+)|
    [gex]?def\s*\\(?<gdef_name>[A-Za-z@]+)|
    ifx\s*\\(?<ifx_l>[A-Za-z@]+)\s*\\(?<ifx_r>[A-Za-z@]+)|
    ifdefined\s*\\(?<ifdef>[A-Za-z@]+)|
    (?<if_cmd>if(?!f(?![A-Za-z@]))[A-Za-z@]*)(?![A-Za-z@])|
    (?<toggle_name>[A-Za-z@]+)(?<toggle_val>true|false)(?![A-Za-z@]))/x

  module_function

  # Outermost non-overlapping macro definition body spans: [[header_start, close_brace, name], ...].
  def macro_def_body_ranges(source)
    braces = LeeniTexLex.brace_matches(source)
    ranges = []
    min_pos = 0
    source.scan(MACRO_DEF_HEADER) do
      match = Regexp.last_match
      start = match.begin(0)
      next if start < min_pos || LeeniTexLex.preceding_backslash_count(source, start).odd?

      close = braces[match.end(0) - 1]
      next unless close

      ranges << [start, close, match[:name] || match[:def_name]]
      min_pos = close + 1
    end
    ranges
  end

  def build_conditional_matches(source, def_ranges = macro_def_body_ranges(source))
    matches = {}
    stack = []
    ridx = 0
    source.scan(COND_MATCH_TOKEN) do
      match = Regexp.last_match
      start = match.begin(0)
      next if LeeniTexLex.preceding_backslash_count(source, start).odd?

      ridx += 1 while ridx < def_ranges.size && def_ranges[ridx][1] < start
      next if ridx < def_ranges.size && start.between?(def_ranges[ridx][0], def_ranges[ridx][1])

      update_conditional_stack(stack, matches, match)
    end
    matches
  end

  def update_conditional_stack(stack, matches, match)
    if match[:if_tok]
      stack << [match.begin(0), nil]
    elsif match[:else_tok] && stack.any?
      stack.last[1] ||= [match.begin(0), match.end(0)]
    elsif match[:fi_tok] && stack.any?
      if_pos, else_span = stack.pop
      matches[if_pos] = [else_span, [match.begin(0), match.end(0)]]
    end
  end

  def active_tex_source(text)
    return text unless text.include?('\\')

    def_ranges = macro_def_body_ranges(text)
    cond_matches = build_conditional_matches(text, def_ranges)
    def_by_start = def_ranges.to_h { |start, close, name| [start, [close, name]] }
    state = { defined: {}, ifs: {}, aliases: {} }
    out = +''
    resolve_conditionals(text, 0, text.length, cond_matches, def_by_start, state, out)
    out
  end

  def resolve_conditionals(source, range_start, range_end, cond_matches, def_by_start, state, out)
    stack = [[range_start, range_end]]
    while (frame = stack.pop)
      pos, limit = frame
      while pos < limit && (match = COND_SCAN_TOKEN.match(source, pos))
        break if match.begin(0) >= limit

        out << source[pos...match.begin(0)]
        pos, pending = step_cond_match(source, match, limit, cond_matches, def_by_start, state, out)
        next unless pending

        stack.push([pos, limit], pending)
        pos = limit
      end
      out << source[pos...limit] if pos < limit
    end
  end

  def step_cond_match(source, match, limit, cond_matches, def_by_start, state, out)
    start = match.begin(0)
    if LeeniTexLex.preceding_backslash_count(source, start).odd? || match.end(0) > limit
      out << match[0]
      return [match.end(0), nil]
    end
    def_span = def_by_start[start]
    if def_span && def_span[0] < limit
      define_macro(def_span[1], state)
      out << source[start..def_span[0]]
      return [def_span[0] + 1, nil]
    end
    unless conditional_match?(match)
      record_macro_state(match, state)
      out << match[0]
      return [match.end(0), nil]
    end
    resolve_cond_token(source, match, cond_matches, state, out)
  end

  def conditional_match?(match)
    match[:ifx_l] || match[:ifdef] || match[:if_cmd]
  end

  def resolve_cond_token(source, match, cond_matches, state, out)
    span = cond_matches[match.begin(0)]
    decision = span ? evaluate_conditional(match, state) : nil
    return [span[1][1], cond_branch_range(match, span, decision)] if span && !decision.nil?

    finish = span ? span[1][1] : match.end(0)
    out << source[match.begin(0)...finish]
    [finish, nil]
  end

  def cond_branch_range(match, span, decision)
    else_span, fi_span = span
    return [match.end(0), else_span ? else_span[0] : fi_span[0]] if decision
    return [else_span[1], fi_span[0]] if else_span

    nil
  end

  def resolve_alias(name, state)
    state[:aliases].fetch(name, name)
  end

  def evaluate_conditional(match, state)
    if match[:ifx_l]
      evaluate_ifx(match[:ifx_l], match[:ifx_r], state)
    elsif match[:ifdef]
      state[:defined].key?(match[:ifdef])
    elsif match[:if_cmd] == 'iftrue'
      true
    elsif match[:if_cmd] == 'iffalse'
      false
    else
      state[:ifs][match[:if_cmd]]
    end
  end

  def evaluate_ifx(left, right, state)
    return true if resolve_alias(left, state) == resolve_alias(right, state)
    return !state[:defined].key?(left) if right == 'undefined'
    return !state[:defined].key?(right) if left == 'undefined'

    nil
  end

  def define_macro(name, state)
    state[:defined][name] = true
    state[:aliases].delete(name)
    state[:ifs].delete(name)
  end

  def record_let_state(lhs, rhs, state)
    if rhs == 'undefined'
      state[:defined].delete(lhs)
      state[:aliases].delete(lhs)
      state[:ifs].delete(lhs)
      return
    end
    state[:defined][lhs] = true
    state[:aliases][lhs] = resolve_alias(rhs, state)
    update_let_conditional(lhs, rhs, state)
  end

  def update_let_conditional(lhs, rhs, state)
    if rhs == 'iftrue'
      state[:ifs][lhs] = true
    elsif rhs == 'iffalse'
      state[:ifs][lhs] = false
    elsif state[:ifs].key?(rhs)
      state[:ifs][lhs] = state[:ifs][rhs]
    else
      state[:ifs].delete(lhs)
    end
  end

  def record_macro_state(match, state)
    if match[:newif]
      state[:defined][match[:newif]] = true
      state[:ifs][match[:newif]] = false
    elsif match[:let_lhs]
      record_let_state(match[:let_lhs], match[:let_rhs], state)
    elsif match[:def_name] || match[:gdef_name]
      define_macro(match[:def_name] || match[:gdef_name], state)
    elsif match[:toggle_name]
      if_name = "if#{match[:toggle_name]}"
      state[:ifs][if_name] = (match[:toggle_val] == 'true') if state[:ifs].key?(if_name)
    end
  end
end
