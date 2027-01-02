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

  module_function

  def build_conditional_matches(source)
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

  def update_conditional_stack(stack, matches, match)
    if match[3]
      stack << [match.begin(0), nil]
    elsif match[1] && stack.any?
      stack.last[1] ||= [match.begin(0), match.end(0)]
    elsif match[2] && stack.any?
      if_pos, else_span = stack.pop
      matches[if_pos] = [else_span, [match.begin(0), match.end(0)]]
    end
  end

  def active_tex_source(text)
    return text unless text.include?('\\')

    cond_matches = build_conditional_matches(text)
    state = { defined: {}, ifs: {} }
    out = +''
    resolve_conditionals(text, 0, text.length, cond_matches, state, out)
    out
  end

  def resolve_conditionals(source, range_start, range_end, cond_matches, state, out)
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

  def step_cond_match(source, match, limit, cond_matches, state, out)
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

  def evaluate_conditional(match, state)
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

  def record_macro_state(match, state)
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
end
