# frozen_string_literal: true

# ==============================================================================
# lib/leeni/error_catalog.rb
#
# Declarative catalog of known LaTeX/TeX compilation errors, pattern matching,
# token extraction, and actionable remediation hints.
# ==============================================================================

require_relative 'utils'
require_relative 'document_sources'
require_relative 'macro_harvester'
require_relative 'key_suggester'

module LaTeXErrorCatalog
  # The docs/ tree is the site root: docs/errors/<slug>/README.md is served
  # at <DOCS_SITE>/errors/<slug>/.
  DOCS_SITE = 'https://sarielhp.github.io/leeni'

  def self.doc_url(slug)
    slug ? "#{DOCS_SITE}/errors/#{slug}/" : nil
  end

  # TikZ defines its path commands only inside a picture: \draw in a \caption
  # (a moving argument, expanded outside the picture even after \protect\tikz)
  # is undefined although tikz is loaded.
  TIKZ_PATH_COMMANDS = %w[draw fill filldraw path node coordinate shade shadedraw clip pic].freeze

  def self.tikz_path_command_hint(cmd)
    "'\\#{cmd}' needs \\usepackage{tikz} and exists only inside a tikzpicture or \\tikz{...}; " \
      "in a \\caption, \\section or other moving argument protect it too (\\protect\\#{cmd}) or give a short [caption]"
  end

  # LuaTeX primitives XeTeX lacks. \Ustack comes from LaTeX's math tagging,
  # loaded by any \DocumentMetadata: with unicode-math it redefines \frac with
  # \Ustack on every engine (TeX Live 2026). Untagged builds (--tag-off, the
  # default) drop it; a tagged one needs LuaLaTeX.
  LUATEX_ONLY_HINTS = {
    'Ustack' => "'\\Ustack' is LuaTeX-only: LaTeX's math tagging (\\DocumentMetadata) puts it in \\frac with " \
                'unicode-math; build tagged (--tag-on) with lualatex, or untagged (--tag-off)',
    'directlua' => "'\\directlua' exists only in LuaLaTeX; build with lualatex or guard it with \\ifdefined\\directlua",
    'luaexec' => "'\\luaexec' (luacode) works only in LuaLaTeX; build with lualatex or guard it with \\ifdefined\\directlua"
  }.freeze

  def self.suggest_command(raw_tok, file: nil, macro: nil, junk_dir: nil)
    raw = LeeniTexLex.scrub_utf8(raw_tok)
    return 'Undefined command; check spelling or \\usepackage' if raw.empty?

    cmd = raw.strip.sub(/\A\\/, '')
    return "Undefined command '\\#{cmd}'; check spelling or \\usepackage" if cmd.empty?

    macro_ctx = macro ? " (in expansion of '#{macro}')" : ''

    return tikz_path_command_hint(cmd) if TIKZ_PATH_COMMANDS.include?(cmd)
    return LUATEX_ONLY_HINTS[cmd] if LUATEX_ONLY_HINTS.key?(cmd)

    pkg = PACKAGE_COMMANDS[cmd]
    return "Command '\\#{cmd}'#{macro_ctx} requires \\usepackage{#{pkg}}" if pkg

    project_macros = LaTeXMacroHarvester.harvest(file, junk_dir: junk_dir)
    suggestion = find_closest_command(cmd, project_macros)
    if suggestion
      sug_pkg = project_macros.include?(suggestion) ? nil : PACKAGE_COMMANDS[suggestion]
      requirement = sug_pkg ? " (requires \\usepackage{#{sug_pkg}})" : ''
      "Did you mean '\\#{suggestion}'?#{macro_ctx}#{requirement}"
    else
      "Undefined command '\\#{cmd}'#{macro_ctx}; check spelling or \\usepackage"
    end
  end

  @closest_commands = {}
  MAX_CLOSEST_CACHE = 1000

  # Remembered per command: a broken preamble reports the same few undefined
  # commands hundreds of times, and the log of a failed pass is read repeatedly.
  def self.find_closest_command(cmd, project_macros = [])
    cmd = LeeniTexLex.scrub_utf8(cmd)
    return nil if cmd.length < 3

    @closest_commands.clear if @closest_commands.size >= MAX_CLOSEST_CACHE
    key = [cmd, project_macros]
    @closest_commands.fetch(key) { @closest_commands[key] = search_closest_command(cmd, project_macros) }
  end

  def self.search_closest_command(cmd, project_macros)
    ci_match = (project_macros + COMMON_COMMANDS + PACKAGE_COMMANDS.keys).find do |c|
      c.casecmp(cmd).zero? && c != cmd
    end
    return ci_match if ci_match

    max_dist = [cmd.length / 3, 1].max
    candidates = (COMMON_COMMANDS + PACKAGE_COMMANDS.keys + project_macros).uniq
    candidates.select! { |c| (c.length - cmd.length).abs <= max_dist }

    scored = score_command_candidates(cmd, candidates, project_macros)
    return nil if scored.empty?

    scored.sort_by! { |s| [s[:dist], s[:is_proj], s[:same_first]] }
    best = scored[0]
    return nil if ambiguous_match?(best, scored[1])

    best[:cand]
  end

  def self.score_command_candidates(cmd, candidates, project_macros)
    scored = []
    threshold = candidate_threshold(cmd.length)

    candidates.each do |c|
      next if c == cmd

      same_first = c[0] == cmd[0] ? 0 : 1
      limit = same_first == 1 ? [threshold, 0.85].min : threshold
      dist = LaTeXUtils.keyboard_edit_distance(cmd, c, limit: limit)
      next if dist > limit

      is_proj = project_macros.include?(c) ? 0 : 1
      scored << { cand: c, dist: dist, is_proj: is_proj, same_first: same_first }
    end
    scored
  end

  def self.candidate_threshold(len)
    if len <= 4
      0.85
    elsif len <= 7
      1.25
    else
      [len * 0.18, 1.8].max
    end
  end

  def self.ambiguous_match?(best, runner_up)
    return false unless runner_up
    return false if best[:is_proj].zero? && runner_up[:is_proj] == 1 && best[:dist] <= runner_up[:dist]
    return true if (best[:dist] - runner_up[:dist]).abs < 0.05

    return true if best[:dist] >= 1.5 && runner_up[:dist] < best[:dist] + 0.5 && !(best[:is_proj].zero? && runner_up[:is_proj] == 1)

    false
  end

  # A control sequence as TeX shows it; expl3 names keep _ and :
  # (\tl_if_gput_right:Nn, TeX.SE 655907): TeX breaks the line right after it.
  CS_TOKEN = /\\[a-zA-Z@_:]+|\\[^\s]/
  ELIDED_EXPANSION = /\A\\[a-zA-Z@_:]+\s+\.\.\.\s*/

  def self.extract_undefined_cs_info(err_block)
    block_text = err_block.join("\n")
    return [Regexp.last_match(1), nil] if block_text =~ /<recently read>\s*(#{CS_TOKEN.source})/
    return [Regexp.last_match(1), nil] if block_text =~ /<to be read again>\s*(#{CS_TOKEN.source})/

    # Check macro expansion lines: \macro ...->... \badcs
    # TeX breaks the line immediately after the offending token, so the culprit
    # is the last control sequence on the line after '->'.
    macro_line = err_block.find { |l| l =~ /->/ }
    if macro_line
      before_arrow, after_arrow = macro_line.split('->', 2)
      enclosing = before_arrow&.scan(CS_TOKEN)&.first
      cs = after_arrow&.scan(CS_TOKEN)&.last
      return [cs, enclosing] if cs
    end

    # A long expansion is elided ("\beamer@doifinframe ... \par Second \badcs",
    # the body of a beamer frame; "\frac  ...ket_use:n {...}\Ustack" when the
    # cut falls inside a name); the line still ends at the culprit.
    elided = err_block.find { |l| l =~ ELIDED_EXPANSION }
    cs = elided.sub(ELIDED_EXPANSION, '').scan(CS_TOKEN).last if elided
    return [cs, nil] if cs

    # Check <argument> lines: <argument> ... \badcs
    arg_line = err_block.find { |l| l =~ /<argument>/ }
    if arg_line
      after_arg = arg_line.sub(/\A.*<argument>\s*/, '')
      cs = after_arg.scan(CS_TOKEN).last
      return [cs, nil] if cs
    end

    # Fallback to l.N line
    context = err_block.find { |l| l =~ /\Al\.\d+/ }
    if context
      tokens = context.scan(CS_TOKEN)
      tokens.reject! { |t| t == '\end' } if tokens.size > 1
      return [tokens.last, nil] if tokens.last
    end

    [nil, nil]
  end

  def self.find_undefined_cs_source_location(file, line, token, err_block)
    source_file = find_source_file(file)
    return [nil, nil] unless source_file && line&.to_i&.positive?

    lines = LaTeXUtils.source_lines(source_file)
    err_idx = line.to_i - 1
    return [nil, nil] if err_idx.negative? || err_idx >= lines.size

    _cs, macro = extract_undefined_cs_info(err_block)

    start_search = [err_idx - 1, 0].max
    min_search = [err_idx - 50, 0].max

    # Pass 1: Look for the undefined token itself on preceding lines
    if token && !token.empty?
      start_search.downto(min_search) do |i|
        pos = cs_index(LaTeXUtils.strip_latex_comments(lines[i].to_s), token)
        return [i + 1, pos + 1] if pos
      end
    end

    # Pass 2: If inside a macro expansion, look for the enclosing macro on preceding lines
    if macro && !macro.empty?
      start_search.downto(min_search) do |i|
        pos = cs_index(LaTeXUtils.strip_latex_comments(lines[i].to_s), macro)
        return [i + 1, pos + 1] if pos
      end
    end

    [nil, nil]
  rescue StandardError
    [nil, nil]
  end

  # Where a control sequence is written: \text is not the start of \textsc
  # (TeX.SE 394939). @ is a letter only where the name has one: \z undefined
  # is the \z of a \z@ written without \makeatletter (78474).
  def self.cs_index(line, name)
    return nil if line.nil? || name.nil? || name.empty?

    line = LeeniTexLex.scrub_utf8(line)
    name = LeeniTexLex.scrub_utf8(name)
    return nil unless line.include?(name)
    return line.index(name) unless name.match?(/[A-Za-z@]\z/)

    letters = name.include?('@') ? '[A-Za-z@]' : '[A-Za-z]'
    pat = /#{Regexp.escape(name)}(?!#{letters})/
    return line =~ pat unless name.start_with?('\\')

    pos = -1
    while (match = pat.match(line, pos + 1))
      return match.begin(0) if LeeniTexLex.preceding_backslash_count(line, match.begin(0)).even?

      pos = match.begin(0)
    end
    nil
  end

  # TeX breaks the error context line immediately after the offending token.
  # If inside a macro definition/expansion (e.g. \DotProd #1#2->\permut),
  # or argument (<argument> ...), the culprit is on that line, NOT on the outer l.N context.
  UNDEFINED_CS_EXTRACTOR = lambda do |_match, err_block|
    token, _macro = extract_undefined_cs_info(err_block)
    token
  end

  MATH_NON_ALIGN_ENVS = (
    %w[equation equation* gather gather* multline multline* displaymath math] + ['\\[ ... \\]']
  ).freeze

  TABLE_MATRIX_ENVS = %w[
    tabular tabular* tabularx tabulary longtable array
    matrix pmatrix bmatrix Bmatrix vmatrix Vmatrix cases
  ].freeze

  ALIGN_ENVS = %w[
    align align* flalign flalign* alignat alignat* split aligned alignedat
  ].freeze

  def self.suggest_alignment_tab(env)
    return "'&' outside align*/tabular; switch environment or escape as '\\&'" if env.nil? || env.empty?

    if MATH_NON_ALIGN_ENVS.include?(env)
      target = env.end_with?('*') || env == '\\[ ... \\]' || %w[displaymath math].include?(env) ? 'align*' : 'align'
      "Misplaced '&' in '#{env}'; switch to '#{target}' (or use 'aligned' / 'split')"
    elsif TABLE_MATRIX_ENVS.include?(env)
      "Extra '&' in '#{env}'; too many columns or missing newline '\\\\'"
    elsif ALIGN_ENVS.include?(env)
      "Misplaced '&' in '#{env}'; check for extra '&' or missing '\\\\'"
    else
      "Unescaped '&' in text; escape as '\\&'"
    end
  end

  def self.find_source_file(file_path)
    LeeniDocumentSources.resolve_source_file(file_path)
  end

  def self.parse_env_tags(line)
    clean_line = LaTeXUtils.strip_latex_comments(LeeniTexLex.scrub_utf8(line))
    matches = []
    clean_line.scan(/\\(begin|end)\{([a-zA-Z0-9_*@-]+)\}|(\\\[|\\\])/) do
      match = Regexp.last_match
      next if LeeniTexLex.preceding_backslash_count(clean_line, match.begin(0)).odd?

      matches << if match[3]
                   [match[3] == '\\[' ? 'begin' : 'end', '\\[ ... \\]']
                 else
                   [match[1], match[2]]
                 end
    end
    matches
  end

  def self.process_env_tag(env_stack, type, name)
    if type == 'end'
      env_stack << name
      nil
    elsif env_stack.include?(name)
      env_stack.slice!(env_stack.rindex(name)..-1)
      nil
    else
      name
    end
  end

  def self.detect_enclosing_environment(file_path, error_line)
    source_file = find_source_file(file_path)
    return nil unless source_file && error_line&.to_i&.positive?

    lines = LaTeXUtils.source_lines(source_file)
    idx = [error_line.to_i - 1, lines.size - 1].min
    return nil if idx.negative?

    env_stack = []
    idx.downto(0) do |i|
      raw_line = lines[i]
      if i == idx && (amp = LaTeXUtils.unescaped_char_index(raw_line, '&'))
        raw_line = raw_line[0...amp]
      end
      tags = parse_env_tags(raw_line)
      tags.reverse_each do |type, name|
        found = process_env_tag(env_stack, type, name)
        return found if found
      end
    end
    nil
  rescue StandardError
    nil
  end

  def self.resolve_file_and_line(err_block, file, line)
    target_file = file
    target_line = line
    block_text = err_block.join("\n")

    if (target_file.nil? || target_file.empty?) && block_text =~ /(?:\A|\n)(\S+?):(\d+):/
      target_file = Regexp.last_match(1)
      target_line ||= Regexp.last_match(2).to_i
    end

    if (target_line.nil? || target_line.to_i <= 0) && block_text =~ /(?:\A|\n).*?:(\d+):|l\.(\d+)/
      target_line = (Regexp.last_match(1) || Regexp.last_match(2)).to_i
    end

    [target_file, target_line]
  end

  def self.extract_misplaced_tab_env(err_block, file, line)
    resolved_file, resolved_line = resolve_file_and_line(err_block, file, line)
    detect_enclosing_environment(resolved_file, resolved_line)
  end

  def self.find_paragraph_bounds(lines, err_idx)
    idx = [err_idx, lines.size - 1].min
    idx -= 1 while idx.positive? && (lines[idx].strip.empty? || lines[idx].strip =~ /\A(?:\\par|\s*\\end\{)/)

    start_idx = idx
    while start_idx.positive? && (idx - start_idx) < 25
      break if paragraph_boundary?(lines[start_idx - 1])

      start_idx -= 1
    end

    [start_idx, idx]
  end

  def self.paragraph_boundary?(line)
    prev = line.to_s.strip
    prev.empty? || prev.match?(/\A\\par\b/) || prev.match?(/\A\\(?:section|chapter|subsection|subsubsection)\b/) ||
      prev.match?(/\A\\(?:begin|end)\{/)
  end

  # A window cut by the line cap may start inside math: the parity of its
  # dollars then says nothing about which one is unclosed.
  def self.window_capped?(lines, start_idx)
    start_idx.positive? && !paragraph_boundary?(lines[start_idx - 1])
  end

  def self.extract_dollars_in_range(lines, start_idx, end_idx)
    dollars = []
    (start_idx..end_idx).each do |l_idx|
      line = LaTeXUtils.strip_latex_comments(lines[l_idx]).gsub('$$', '  ')
      LaTeXUtils.unescaped_char_indices(line, '$').each do |idx|
        col = idx + 1
        rest = line[col..] || ''
        curr = rest.match(/\A(\d+(?:[.,]\d+)?)/)
        dollars << { line_idx: l_idx, file_line: l_idx + 1, col: col, currency: curr ? curr[1] : nil }
      end
    end
    dollars
  end

  def self.score_math_chunk(chunk, spans_lines)
    clean = chunk.gsub(/\\text\{[^}]*\}/, '')
    penalty = 0
    penalty += 100 if clean =~ /\.\s+[A-Z]/
    words = clean.split(/\s+/)
    penalty += (words.size * 5) if words.size > 3
    penalty += 15 if spans_lines
    penalty
  end

  def self.calculate_pairing_penalty(lines, remaining)
    total = 0
    (0...remaining.size).step(2) do |p_idx|
      d_open = remaining[p_idx]
      d_close = remaining[p_idx + 1]
      spans = d_open[:line_idx] != d_close[:line_idx]

      chunk = if spans
                lines[d_open[:line_idx]..d_close[:line_idx]].join(' ')
              else
                lines[d_open[:line_idx]][d_open[:col]...(d_close[:col] - 1)] || ''
              end
      total += score_math_chunk(chunk, spans)
    end
    total
  end

  def self.find_best_unclosed_dollar(lines, dollars)
    return nil if dollars.size > 120
    return dollars.first if dollars.size == 1

    best_cand = nil
    best_score = Float::INFINITY

    dollars.each_with_index do |cand, c_idx|
      remaining = dollars.dup
      remaining.delete_at(c_idx)
      penalty = calculate_pairing_penalty(lines, remaining)
      penalty -= 20 if cand[:currency]

      if penalty < best_score
        best_score = penalty
        best_cand = cand
      end
    end

    best_cand
  end

  def self.diagnose_text_math_token(line)
    clean = LaTeXUtils.strip_latex_comments(line.to_s)
    if clean =~ /(?<!\\)_/
      "Subscript '_' outside math mode; wrap in $...$ or escape as '\\_'"
    elsif clean =~ /(?<!\\)\^/
      "Superscript '^' outside math mode; wrap in $...$ or escape as '\\^'"
    else
      match = clean.match(/\\([a-zA-Z]+)/)
      if match && COMMON_COMMANDS.include?(match[1])
        "Math command '\\#{match[1]}' outside math mode; wrap in $...$"
      else
        'Math symbol (like _ or ^) outside math mode; wrap in $...$'
      end
    end
  end

  def self.detect_missing_dollar(file_path, error_line)
    source_file = find_source_file(file_path)
    return nil unless source_file && error_line&.to_i&.positive?

    lines = LaTeXUtils.source_lines(source_file)
    err_idx = [error_line.to_i - 1, lines.size - 1].min
    return nil if err_idx.negative?

    start_idx, end_idx = find_paragraph_bounds(lines, err_idx)
    dollars = extract_dollars_in_range(lines, start_idx, end_idx)

    if dollars.size.odd? && !window_capped?(lines, start_idx) && (cand = find_best_unclosed_dollar(lines, dollars))
      if cand[:currency]
        "Literal '$' in '$#{cand[:currency]}'; escape as '\\$' for currency"
      else
        "Unclosed '$' opened on line #{cand[:file_line]} (col #{cand[:col]}); insert closing '$'"
      end
    else
      candidate_line = (lines[end_idx] || lines[err_idx]).to_s
      diagnose_text_math_token(candidate_line)
    end
  rescue StandardError
    nil
  end

  def self.suggest_missing_dollar(tok)
    tok || 'Math symbol (like _ or ^) outside math mode; wrap in $...$'
  end

  def self.extract_missing_dollar_info(err_block, file, line)
    resolved_file, resolved_line = resolve_file_and_line(err_block, file, line)
    detect_missing_dollar(resolved_file, resolved_line)
  end

  MATH_MODE_EQUIVALENTS = {
    '\\bfseries' => '\\mathbf', '\\itshape' => '\\mathit', '\\em' => '\\mathit', '\\slshape' => '\\mathit',
    '\\rmfamily' => '\\mathrm', '\\upshape' => '\\mathrm', '\\sffamily' => '\\mathsf', '\\ttfamily' => '\\mathtt',
    '\\normalfont' => '\\mathnormal'
  }.freeze
  SIZE_SWITCHES = %w[\\tiny \\scriptsize \\footnotesize \\small \\normalsize \\large \\Large \\LARGE \\huge \\Huge].freeze

  def self.math_mode_advice(command)
    if (equivalent = MATH_MODE_EQUIVALENTS[command])
      "use #{equivalent}{...}"
    elsif SIZE_SWITCHES.include?(command)
      "wrap the whole formula: {#{command} $...$}"
    else
      'use its \\math... equivalent or move it outside the formula'
    end
  end

  def self.math_mode_hint(command)
    subject = command ? "'#{command}' does not work in math" : 'Text font command does not work in math'
    "#{subject}; #{math_mode_advice(command)}"
  end

  def self.classify(err_text, err_block = [], file: nil, line: nil, junk_dir: nil)
    text = LeeniTexLex.scrub_utf8(err_text)
    err_block = Array(err_block).map { |l| LeeniTexLex.scrub_utf8(l) }
    CATALOG.each do |entry|
      match = entry[:pattern].match(text)
      next unless match

      token = extract_token(entry, match, err_block, file: file, line: line)
      _cs, macro = entry[:id] == :undefined_control_sequence ? extract_undefined_cs_info(err_block) : [token, nil]
      # A suggestion searches every known command, and few of the errors of a
      # broken preamble are shown: it waits until something reads the hint.
      deferred = entry[:id] == :undefined_control_sequence
      find_hint = -> { resolve_hint(entry[:hint], token, file: file, macro: macro, junk_dir: junk_dir) }
      hint = deferred ? nil : find_hint.call
      root_line, root_col = extract_root_location(entry, token, hint, file, line, err_block: err_block)
      why, fix = explanation(entry, token, macro)

      found = {
        id: entry[:id],
        title: entry[:title],
        token: token,
        hint: hint,
        root_line: root_line,
        root_col: root_col,
        why: why,
        fix: fix,
        doc_slug: entry[:doc_slug],
        doc_url: doc_url(entry[:doc_slug]),
        show_doc: entry[:show_doc]
      }
      return deferred ? defer_hint(found, find_hint) : found
    end
    nil
  end

  # The classification with :hint computed (and kept) on first read; [], dig
  # and merge see it like any other field.
  def self.defer_hint(found, find_hint)
    found.delete(:hint)
    found.default_proc = proc { |hash, key| hash[key] = find_hint.call if key == :hint }
    found
  end

  # An undefined command met while expanding a macro is explained in terms of
  # that macro; every other entry keeps its catalogue text.
  def self.explanation(entry, token, macro)
    return [entry[:why], entry[:fix]] unless entry[:id] == :undefined_control_sequence && macro

    ["LaTeX does not recognize '#{token}' (encountered while expanding '#{macro}').",
     "Check definition of '#{macro}' or define '#{token}' in preamble."]
  end

  def self.extract_root_location(entry, token, hint, file, line, err_block: [])
    if entry[:id] == :missing_dollar && hint =~ /\AUnclosed '\$' opened on line (\d+)(?:\s*\(col\s*(\d+)\))?/i
      return [Regexp.last_match(1).to_i, Regexp.last_match(2)&.to_i]
    end

    if entry[:id] == :misplaced_alignment_tab
      col = extract_misplaced_tab_col(file, line)
      return [line, col] if col
    end

    if entry[:id] == :undefined_control_sequence && token
      col = extract_token_col(file, line, token)
      return [line, col] if col

      root_l, root_c = find_undefined_cs_source_location(file, line, token, err_block)
      return [root_l, root_c] if root_l
    end

    [line, nil]
  end

  RUNAWAY_SEARCH_LINES = 200

  # Where a runaway argument began: TeX's "Runaway argument?" shows the start
  # of the argument ("{First line."), as tokens ("\end {axis}") that may span
  # source lines, and the error that follows is reported where the paragraph
  # or file ended (no line for the file). The last place at or above the
  # reported line (or the end of the file) holding that text, compared without
  # whitespace and braces (TeX's display can leave out a brace), is the
  # unclosed brace to fix. Returns [line, col], col nil when
  # spacing differs, or nil when the text is too short to be telling or is not
  # found.
  def self.runaway_start(file, line, runaway_text)
    shown = runaway_text.to_s.lines.first.to_s.strip.delete_suffix('\\ETC.').delete_suffix('...').strip
    return nil if shown.delete('{}\\ ').length < 4

    source_file = find_source_file(file)
    return nil unless source_file

    lines = LaTeXUtils.source_lines(source_file)
    last = line.to_i.positive? ? [line.to_i, lines.size].min : lines.size
    first = [last - RUNAWAY_SEARCH_LINES, 0].max
    # A blank line is shown as \par, which the source does not spell out.
    idx = runaway_line_index(lines, first, last, shown.gsub(/\\par\b|[\s{}]+/, ''))
    return nil unless idx

    # The column is where the text before the first blank line starts.
    head = shown.split(/\s*\\par\b/).first.to_s.strip
    brace = brace_opening_line(lines, idx, head)
    return brace if brace

    pos = head.empty? ? nil : lines[idx].index(head)
    [idx + 1, pos && (pos + 1)]
  rescue StandardError
    nil
  end

  # A runaway text that opens with { whose brace ends the line above the text
  # (\numberwithin{ then the body on the next line): the brace's line and
  # column are where the argument begins (TeX.SE 289768).
  def self.brace_opening_line(lines, idx, head)
    return nil unless head.start_with?('{') && idx.positive?
    return nil if lines[idx].lstrip.start_with?('{')

    above = LaTeXUtils.strip_latex_comments(lines[idx - 1]).rstrip
    above.end_with?('{') ? [idx, above.length] : nil
  end

  # Index of the line where WANTED starts last within lines[first...last],
  # each line compared without its whitespace and braces.
  def self.runaway_line_index(lines, first, last, wanted)
    joined = +''
    starts = (first...last).map do |idx|
      offset = joined.size
      joined << lines[idx].to_s.gsub(/[\s{}]+/, '')
      offset
    end
    at = joined.rindex(wanted)
    at && (first + starts.rindex { |offset| offset <= at })
  end

  def self.extract_misplaced_tab_col(file, line)
    source_file = find_source_file(file)
    return nil unless source_file && line&.to_i&.positive?

    lines = LaTeXUtils.source_lines(source_file)
    idx = line.to_i - 1
    return nil if idx.negative? || idx >= lines.size

    pos = LaTeXUtils.unescaped_char_index(LaTeXUtils.strip_latex_comments(lines[idx].to_s), '&')
    pos ? pos + 1 : nil
  rescue StandardError
    nil
  end

  def self.extract_token_col(file, line, token)
    return nil unless token && !token.empty?

    source_file = find_source_file(file)
    return nil unless source_file && line&.to_i&.positive?

    lines = LaTeXUtils.source_lines(source_file)
    idx = line.to_i - 1
    return nil if idx.negative? || idx >= lines.size

    pos = cs_index(LaTeXUtils.strip_latex_comments(lines[idx].to_s), token)
    pos ? pos + 1 : nil
  rescue StandardError
    nil
  end

  def self.extract_token(entry, match, err_block, file: nil, line: nil)
    extractor = entry[:token_extractor]
    return nil unless extractor || match&.captures&.any?

    if extractor
      extractor.arity == 2 ? extractor.call(match, err_block) : extractor.call(match, err_block, file, line)
    else
      match.captures.first
    end
  end

  # Names the project file a missing one was probably meant to be (the
  # diagnostics run in the document directory, where TeX resolves the name).
  def self.file_not_found_hint(tok)
    return 'File not found; check file path or spelling' unless tok
    return font_encoding_hint(tok) if tok.match?(FONT_ENCODING_FILE)

    found = LeeniKeySuggester.suggest_file(tok)
    return "File '#{tok}' not found; check file path or spelling" if found.empty?

    "Did you mean #{found.map { |path| "'#{path}'" }.join(' or ')}? File '#{tok}' not found"
  end

  # Text in nullfont is dropped inside a picture outside its nodes; in a
  # document without pictures it is text read before a font was set up,
  # in the preamble after an error there (TeX.SE 401031).
  def self.dropped_text_hint(file)
    source = file && LaTeXUtils.safe_read(file).to_s
    if source.to_s.match?(/\\begin\s*\{(?:tikzpicture|pgfpicture|axis|picture)\}|\\tikz\b|\\pgfplot/)
      return 'Text inside a picture but outside any node is dropped; put it in a node or remove it ' \
             '(often a stray ; or a misplaced [options] list)'
    end
    'Text typeset before any font was set up (in the preamble, after an earlier error there) is dropped; fix the error above it'
  end

  # The file may have its \end{document} and still not reach it: something
  # read it as text (TeX.SE 135737, a \lstnewenvironment opening mdframed).
  def self.missing_end_document_hint(file)
    source = file && LaTeXUtils.safe_read(file).to_s
    if source.to_s.match?(/^[^%\n]*\\end\s*\{document\}/)
      return '\\end{document} is in the file but was read as text: look for an environment reading its body verbatim ' \
             '(listings, \\lstnewenvironment, verbatim, comment) whose \\end was not recognised, an unclosed \\iffalse, or \\endinput'
    end
    'The main file ends without \\end{document}; add it, or look for a truncated file or a stray \\endinput'
  end

  # A macro defined as a key list: \def\foo{...}, \newcommand{\foo}{...}.
  KEY_MACRO_DEFINITION = /\\(?:[gex]?def|(?:re)?newcommand\*?|providecommand\*?)\s*\{?\s*(\\[A-Za-z@]+)/

  # A key read whole with its value ('scale=0.1 undefined'): either the key
  # list came unexpanded from a macro, or = is active (a babel shorthand).
  def self.keyval_key_hint(tok, file)
    return "Unknown option key '#{tok}'; check its spelling and the command's documented options" unless tok.to_s.include?('=')

    source = file && LaTeXUtils.safe_read(file).to_s
    macro = source.to_s.each_line.find { |l| l.include?(tok) && l.match?(KEY_MACRO_DEFINITION) }
    if macro
      name = macro[KEY_MACRO_DEFINITION, 1]
      return "'#{tok}' was read as one key: keyval does not expand #{name} given as the options; " \
             "write the keys out, or use \\expandafter (\\expandafter\\includegraphics\\expandafter[#{name}]{...})"
    end
    "'#{tok}' was read as one key: '=' is active here (a babel shorthand, e.g. turkish); " \
      'add \\shorthandoff{=} or load babel with shorthands=off'
  end

  # fontenc's file for an encoding: t5enc.def for T5.
  FONT_ENCODING_FILE = /\A([a-z0-9]+)enc\.def\z/i

  # A missing <enc>enc.def means the font encoding is not installed (T5 needs
  # vntex), not that a file name is misspelled.
  def self.font_encoding_hint(tok)
    enc = tok[FONT_ENCODING_FILE, 1].upcase
    "Font encoding '#{enc}' is not installed; install the package that provides #{tok} " \
      "(tlmgr search --global --file #{tok}), or remove #{enc} from \\usepackage[...]{fontenc}"
  end

  def self.resolve_hint(hint, token, file: nil, macro: nil, junk_dir: nil)
    return hint.to_s unless hint.respond_to?(:call)

    case hint.parameters.size
    when 1 then hint.call(token)
    when 2 then hint.call(token, file)
    when 3 then hint.call(token, file, macro)
    else hint.call(token, file, macro, junk_dir)
    end
  end

  def self.find_by_id(id)
    sym = id.to_sym
    entry = CATALOG.find { |e| e[:id] == sym }
    return WARNING_EXPLANATIONS[sym] unless entry
    return entry unless entry[:doc_slug]

    entry.merge(doc_url: doc_url(entry[:doc_slug]))
  end
end

require_relative 'error_catalog_package_data'
require_relative 'error_catalog_data'
require_relative 'error_catalog_lookup'
