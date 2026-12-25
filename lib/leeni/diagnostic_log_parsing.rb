# frozen_string_literal: true

# ==============================================================================
# lib/leeni/diagnostic_log_parsing.rb
#
# Reading the engine log: file tracking, warning and error extraction, bibliography companions.
# Part of LaTeXDiagnostics (lib/leeni/diagnostics.rb), which includes it.
# ==============================================================================

module LaTeXDiagnostics
  # Reading the engine log: file tracking, warning and error extraction, bibliography companions.
  module LogParsing
    # Where TeX says a box problem happened; the message keeps only the problem.
    BOX_LOCATION_SUFFIX = /\s*(?:detected at line \d+|in paragraph at lines \d+(?:--\d+)?|in alignment at lines \d+(?:--\d+)?)\.?/
    UNDEFINED_REFERENCE_WARNING =
      /LaTeX Warning: (?:Hyper reference|Reference)\s+[`'"](.+?)[`'"](?:\s+on page (\d+))?\s+undefined(?:\s+on input line \d+)?\.?/i

    def track_log_file(line, file_stack)
      return if skip_log_file_tracking?(line)

      pos = -1
      while (pos = line.index(/[()]/, pos + 1))
        if line[pos] == ')'
          file_stack.pop if file_stack.size > 1
        elsif (m = line[pos..].match(LOG_FILE_PATTERN))
          file_stack.push(m[1] || m[2])
          pos += m[0].length - 1
        else
          file_stack.push(nil)
        end
      end
    end

    def skip_log_file_tracking?(line)
      line =~ WARNING_LINE_PATTERN ||
        line =~ /^(?:Overfull|Underfull)/ || line =~ /^!\s+/ ||
        line =~ /^Missing character:/ || line =~ /^(?:LIT_LBL|BIB_ENTRY|LEENI_FLOAT_IN_BOX):/ ||
        line =~ /^l\.\d+\b/ || line =~ /^<(?:argument|inserted text|to be read again|recently read|read \d+)>/ ||
        line.match?(%r{^\s*(?:\[\])?\\[A-Z][A-Z0-9]*/\S+\s})
    end

    def current_log_file(file_stack)
      file_stack.reverse_each.find { |f| !f.nil? } || @filename
    end

    def diagnostic_boundary_line?(line)
      return true if line.strip.empty? || line =~ /^(?:BIB_ENTRY|LIT_LBL|LEENI_FLOAT_IN_BOX):/ ||
                     line =~ WARNING_LINE_PATTERN ||
                     line =~ /^(?:Overfull|Underfull)/ || line =~ /^\[\d+\]/ ||
                     line =~ /^!\s+/ || line =~ /^.+:\d+:/ ||
                     line =~ /^Runaway argument\?/ || line =~ /^\s*\)/ ||
                     line =~ %r{^\s*\((?:\.[\\/]|#{LOG_FILE_DRIVE}[a-zA-Z0-9_\-./]+?\.(?:tex|sty|cls|aux|bbl|bib))}

      false
    end

    def clean_box_diagnostic(box_line, prefix_type = :warning)
      prefix = case prefix_type
               when :alert then 'Alert:'
               when :note then 'Note:'
               when :none then ''
               else 'Warning:'
               end

      is_alignment = box_line.include?('in alignment')

      body = if box_line =~ /(?:\(|\b)([\d.]+)pt too (wide|high)\)?/i
               pt_val = Regexp.last_match(1).to_f.round(2)
               dimension = Regexp.last_match(2)
               suffix = is_alignment ? ' (alignment)' : ''
               format('%<value>.2fpt too %<dimension>s%<suffix>s', value: pt_val, dimension: dimension, suffix: suffix)
             elsif box_line =~ /\(badness (\d+)\)/i
               badness = Regexp.last_match(1)
               box_kind = box_line =~ /\\(vbox)\b/i ? '\vbox' : '\hbox'
               "underfull #{box_kind} (badness #{badness})"
             else
               clean = box_line.sub(BOX_LOCATION_SUFFIX, '').strip
               clean.empty? ? box_line : clean
             end

      prefix.empty? ? body : "#{prefix} #{body}"
    end

    def clean_diagnostic_warning(text)
      return text if @options[:emacs]

      str = text.strip
      return clean_ref_warning(str) if str =~ /LaTeX Warning: (?:Hyper reference|Reference)/i
      return clean_cite_warning(str) if str =~ /LaTeX Warning: Citation/i

      return 'Warning: empty bibliography' if str =~ /LaTeX Warning: Empty bibliography(?:\s+on input line \d+)?\.?/i

      if str =~ /LaTeX(?: Font)? Warning: Command\s+(.+?)\s+invalid in math mode(?:\s+on input line \d+)?\.?/i
        command = Regexp.last_match(1)
        return "Warning: command #{command} invalid in math mode; #{LaTeXErrorCatalog.math_mode_advice(command)}"
      end
      if str =~ /Missing database entry:\s*['"]([^`'"]+)['"]/i
        return "Warning: Missing database entry: '#{Regexp.last_match(1)}'#{Regexp.last_match.post_match.rstrip}"
      end
      return "Warning: #{str}" if str =~ /^Missing database entries/i

      if str =~ /^(?:\*?\s*(?:Package|Class))\s+([-\w.@*]+)\s+[Ww]arning:\s*(.+)$/m
        pkg = Regexp.last_match(1)
        body = Regexp.last_match(2).gsub(/\(#{Regexp.escape(pkg)}\)/, ' ').gsub(/\s+/, ' ').strip
        body = strip_input_line_noise(body)
        return "Warning: [#{pkg}] #{body}"
      end
      if str =~ /^LaTeX Font Warning:\s*(.+)$/im
        body = Regexp.last_match(1)
        body = body.gsub(/not available\s*\(Font\)\s*/i, 'not available, ')
        body = body.gsub(/\(Font\)/i, ' ')
        body = strip_input_line_noise(body)
        return "Warning: [font] #{body}"
      end
      if str =~ /^LaTeX Warning:\s*(.+)$/i
        body = Regexp.last_match(1).gsub(/\s+/, ' ').strip
        if body =~ /Float too large for page by ([\d.]+)pt/i
          body = body.sub(/Float too large for page by ([\d.]+)pt/i) do
            "Float too large for page by #{format('%.2f', Regexp.last_match(1).to_f)}pt"
          end
        end
        body = strip_input_line_noise(body)
        return "Warning: #{body}"
      end

      str
    end

    def strip_input_line_noise(body)
      body = body.sub(/(?:,\s*)?on input line \d+(?:,\s*|\s+(?=[a-zA-Z]))/i, ' ')
      body = body.sub(/(?:,\s*)?on input line \d+\.?$/i, '')
      body.gsub(/\s+/, ' ').strip
    end

    def clean_ref_warning(str)
      if str =~ UNDEFINED_REFERENCE_WARNING
        key = Regexp.last_match(1)
        pg = Regexp.last_match(2)
        return pg ? "Warning: undefined reference '#{key}' (page #{pg})" : "Warning: undefined reference '#{key}'"
      end
      str
    end

    def clean_cite_warning(str)
      if str =~ /LaTeX Warning: Citation\s+[`'"](.+?)[`'"](?:\s+on page (\d+))?\s+undefined(?:\s+on input line \d+)?\.?/i
        key = Regexp.last_match(1)
        pg = Regexp.last_match(2)
        return pg ? "Warning: undefined citation '#{key}' (page #{pg})" : "Warning: undefined citation '#{key}'"
      end
      str
    end

    def warning_dedup_key(item)
      raw = item[:raw_text] || item[:text]
      if raw =~ /(?:Hyper reference|Reference)\s+[`'"](.+?)[`'"](?:\s+on page \d+)?\s+undefined/i
        [:undef_ref, item[:file], item[:line], Regexp.last_match(1)]
      else
        item[:text]
      end
    end

    def parse_package_warning(lines, i, file_stack)
      l = lines[i]
      return [nil, i + 1] if l.include?('multiply defined')

      warn_block = [l.strip]
      start_idx = i
      i += 1
      while i < lines.size && !diagnostic_boundary_line?(lines[i])
        warn_block << lines[i].strip
        i += 1
      end

      raw_warn_text = condense_package_warning(warn_block.join(' '))
      file_name, line_no, line_str = extract_warning_location(raw_warn_text, file_stack)
      warn_text = clean_diagnostic_warning(raw_warn_text)

      formatted = format_diagnostic_line(line_str, warn_text, :yellow, file: file_name)
      item = Leeni::DiagnosticItem.new(
        type: :warn, file: file_name, line: line_no, line_str: line_str,
        text: warn_text, raw_text: raw_warn_text, base_color: :yellow, formatted: formatted, index: start_idx
      )
      [item, i]
    end

    def condense_package_warning(text)
      if text =~ /Package biblatex Warning: The following entr(?:y|ies) could not be found/i
        sub = text[/(?:in the database:)\s*(.*?)\s*(?:Please verify the spelling|$)/i, 1]
        if sub
          keys = sub.gsub(/\(biblatex\)/i, '').strip.gsub(/\s+/, ' ')
          return "Package biblatex Warning: Entry '#{keys}' not found in database."
        end
      end
      text
    end

    def extract_warning_location(warn_text, file_stack)
      clean = warn_text.gsub(/\([a-zA-Z0-9_-]+\)\s*/, '').gsub(/line (\d+)\s+(\d+)\b/, 'line \1\2')
      file_name = current_log_file(file_stack)
      line_no = 0
      line_str = ''

      if clean =~ /^((?:[A-Za-z]:)?[^\s:]+):(\d+):/
        file_name = Regexp.last_match(1)
        line_no = Regexp.last_match(2).to_i
        line_str = Regexp.last_match(2)
      elsif clean =~ /(?:at|on|in)?\s*(?:input\s+)?lines?\s*(\d+)/i || clean =~ /:(\d+):/
        line_no = Regexp.last_match(1).to_i
        line_str = Regexp.last_match(1)
      end
      [file_name, line_no, line_str]
    end

    def parse_box_line_span(box_line)
      match = box_line =~ /lines?\s+(\d+(?:--\d+)?)/i ? Regexp.last_match(1) : ''
      if match =~ /\A(\d+)--(\d+)\z/
        start_l = Regexp.last_match(1).to_i
        end_l = Regexp.last_match(2).to_i
        line_end = end_l > start_l ? end_l : nil
        line_str = line_end ? "#{start_l}\u{2026}" : start_l.to_s
        [start_l, line_str, line_end]
      else
        start_l = match[/^\d+/].to_i
        [start_l, start_l.positive? ? start_l.to_s : '', nil]
      end
    end

    # An overfull box while typesetting a bibliography entry reports the line of
    # the \\printbibliography call, not the entry. BIB_ENTRY markers name the entry,
    # so point the box at its position in the .bib file instead.
    def locate_bib_box(bib_key)
      return nil unless bib_key

      LaTeXBibLocator.locate(bib_key, nil, @bfilename, Dir.pwd, junk_dir: diagnostics_junk_dir)
    end

    def parse_box_warning(lines, i, file_stack, verbose, bib_key: nil)
      l = lines[i]
      start_idx = i
      box_type = l =~ /^(Overfull|Underfull) \\(hbox|vbox)/ ? "#{Regexp.last_match(1)} \\#{Regexp.last_match(2)}" : 'Overfull \\hbox'
      box_line = l.strip
      is_overfull = box_line.start_with?('Overfull')
      i += 1
      extra_lines = []
      while i < lines.size && !diagnostic_boundary_line?(lines[i]) && lines[i] !~ /^l\.\d+/
        extra_lines << lines[i].strip
        i += 1
      end

      line_no, line_str, line_end = parse_box_line_span(box_line)
      file_name = current_log_file(file_stack)
      severity = extract_box_severity(box_line)
      if (loc = locate_bib_box(bib_key))
        file_name = loc[:file]
        line_no = loc[:line]
        line_str = line_no.to_s
        line_end = nil
      end

      base_color = :yellow
      clean_text = if @options[:emacs]
                     box_line
                   else
                     clean_box_diagnostic(box_line, is_overfull ? :warning : :note)
                   end
      clean_text = "#{clean_text} [bib entry #{bib_key}]" if bib_key
      formatted = format_diagnostic_line(line_str, clean_text, base_color, file: file_name)
      if verbose && !extra_lines.empty?
        extra = extra_lines.map do |line|
          @options[:emacs] ? line : highlight_line_numbers(line, base_color, file: file_name)
        end
        formatted += "\n#{extra.join("\n")}"
      end

      item = Leeni::DiagnosticItem.new(
        type: box_type, file: file_name, line: line_no, line_str: line_str, line_end: line_end,
        text: clean_text, raw_text: box_line, base_color: :yellow, extra_lines: extra_lines,
        severity: severity, formatted: formatted, index: start_idx, bib_key: bib_key
      )
      [item, i]
    end

    def deduplicate_box_warnings(raw_warnings)
      filtered_warnings = []
      box_groups = {}
      raw_warnings.each do |w|
        if w[:type].is_a?(String) && w[:type] =~ /^(Overfull|Underfull)/ && !w[:line_str].empty?
          key = [w[:file], w[:type], w[:line_str]]
          box_groups[key] ||= []
          box_groups[key] << w
        else
          filtered_warnings << w
        end
      end

      box_groups.each_value { |items| filtered_warnings << items.max_by { |item| item[:severity] } }
      filtered_warnings
    end

    def extract_warnings(content, verbose: false)
      raw_warnings = []
      seen_warnings = {}
      lines = content.lines
      file_stack = [@filename]
      bib = { key: nil, file: nil }
      i = 0

      i = extract_warning_at(lines, i, file_stack, bib, verbose, seen_warnings, raw_warnings) while i < lines.size

      deduplicate_box_warnings(raw_warnings)
    end

    def extract_warning_at(lines, i, file_stack, bib, verbose, seen_warnings, raw_warnings)
      l = lines[i]
      track_log_file(l, file_stack)
      if l =~ /^BIB_ENTRY:\s*(\S+)/
        bib[:key] = Regexp.last_match(1)
        bib[:file] = current_log_file(file_stack)
        return i + 1
      end
      bib[:key] = nil if bib[:key] && current_log_file(file_stack) != bib[:file]

      if l =~ WARNING_LINE_PATTERN
        item, next_i = parse_package_warning(lines, i, file_stack)
        record_unique_warning(item, seen_warnings, raw_warnings)
        next_i
      elsif l =~ /^(?:Overfull|Underfull) \\(?:hbox|vbox)/
        item, next_i = parse_box_warning(lines, i, file_stack, verbose, bib_key: bib[:key])
        raw_warnings << item if item
        next_i
      else
        i + 1
      end
    end

    def record_unique_warning(item, seen_warnings, raw_warnings)
      return unless item

      d_key = warning_dedup_key(item)
      return if seen_warnings[d_key]

      seen_warnings[d_key] = true
      raw_warnings << item
    end

    # Some packages leave the error line empty and give the message on the
    # next one, after " => file:line: " (minted) or two spaces (fancyvrb); the
    # message is joined to the error line, so it is neither lost nor read as a
    # second error.
    ERROR_CONTINUATION = /^(.+? Error:) *\n(?: => \S+?:\d+: | {2}(?=\S))/
    # LuaTeX prints a Lua error right after the files it opened on that line
    # ("(./main.aux)[\directlua]:1: ..."); the error gets a line of its own, or
    # the files would be read as its file name.
    LUA_ERROR_AFTER_TEXT = /(?<=[^\n])(?=\[\\directlua\]:\d+: |\[string "[^"\n]*"\]:\d+: )/
    def join_error_continuations(content)
      content.gsub(ERROR_CONTINUATION) { "#{Regexp.last_match(1)} " }.gsub(LUA_ERROR_AFTER_TEXT, "\n")
    end

    # A frame of a Lua stack traceback ("[\directlua]:7: in main chunk.")
    # belongs to the Lua error above it (TeX.SE 489395, 563794); a frame with
    # no error above it (require("ffi") failing, 456816) stands for one.
    LUA_TRACEBACK_FRAME = /\A\s*\S+:\d+: in (?:main chunk|function|upvalue|local|global|field|method|for iterator|\?)|\A\s*stack traceback:/

    def error_line_match(line)
      return [false, nil] if typeset_source_echo?(line) || line.match?(FATAL_ABORT_PATTERN) || line.match?(WARNING_LINE_PATTERN)
      # A frame of a script run by TeX (extractbb, TeX.SE 549254) is not a
      # place in the document; only a frame of TeX's own Lua stands alone.
      return [false, nil] if line.match?(LUA_TRACEBACK_FRAME) && !line.match?(/\A\s*\[/)

      if line =~ /^(.+?):(\d+):\s+(?!warning\b)(?!\(see\b)\S+/i
        [true, Regexp.last_match(1).then { |file| file unless tool_script?(file) }]
      elsif line =~ /^!\s+\S+/ || line =~ /^Runaway argument\?/ || line =~ /^Error:\s+/i
        [true, nil]
      else
        [false, nil]
      end
    end

    def collect_error_block(lines, start_idx)
      err_block = [lines[start_idx]]
      missing_file = lines[start_idx].match?(/File `?[^']+'? not found/i)
      # A Lua error's stack traceback comes before the l.N that places it.
      block_limit = missing_file || lines[start_idx].match?(/\]:\d+: /) ? 14 : 6
      i = start_idx + 1
      while i < lines.size && err_block.size < block_limit
        curr = lines[i]
        break if curr =~ FATAL_ABORT_PATTERN ||
                 (curr =~ /^.+:\d+:\s+(?!warning\b)/i && !missing_file_location?(curr, missing_file) &&
                  !curr.match?(LUA_TRACEBACK_FRAME)) ||
                 curr =~ /^!\s+\S+/ || curr =~ /^Runaway argument\?/ ||
                 curr =~ WARNING_LINE_PATTERN ||
                 curr =~ /^(?:Overfull|Underfull) \\(?:hbox|vbox)/ ||
                 curr =~ /^\s*\)/ || curr =~ %r{^\s*\((?:\.[\\/]|#{LOG_FILE_DRIVE}[a-zA-Z0-9_\-./]+?\.(?:tex|sty|cls|aux|bbl|bib))}

        err_block << curr
        i += 1
        break if curr =~ /^l\.\d+/
      end
      [err_block, i]
    end

    def missing_file_location?(line, missing_file)
      missing_file && line.match?(FATAL_ABORT_PATTERN)
    end

    def extract_argument_token(err_block)
      arg_lines = []
      in_arg = false
      err_block.each do |line|
        if line =~ /^<argument>\s*(.*)/
          in_arg = true
          arg_lines << Regexp.last_match(1)
        elsif in_arg
          break if line =~ /^l\.\d+/ || line =~ /^<\w+>/

          arg_lines << line
        end
      end
      return nil if arg_lines.empty?

      token = arg_lines.join.gsub(/\s+/, '').gsub(/[{}\\]/, '')
      token.empty? ? nil : token
    end

    # The errors of a log. The checks for a stale bibliography and a broken
    # cache and then the report all ask for those of the same pass: it is read
    # once, and each of them gets items of its own to annotate.
    def extract_errors(content)
      key = [content, @pass_started_at]
      @parsed_log = [key, parse_errors(content)] unless @parsed_log&.first == key
      @parsed_log.last.map(&:dup)
    end

    def parse_errors(content)
      @load_locations = {}
      errors = []
      clean_content = join_error_continuations(LaTeXUtils.filter_subcommand_noise(content))
      lines = clean_content.lines.map { |line| line.match?(LUA_TRACEBACK_FRAME) ? unlocate_tool_script_error(line) : line }
      file_stack = [@filename]
      bib = { key: nil, file: nil }
      i = 0
      i = parse_error_at(lines, i, file_stack, bib, errors) while i < lines.size
      errors << silent_stop_error(clean_content) if errors.empty?
      errors.compact!
      fold_runaway_lead_ins(errors)
    end

    def parse_error_at(lines, i, file_stack, bib, errors)
      line = lines[i]
      track_log_file(line, file_stack)
      if line =~ /^BIB_ENTRY:\s*(\S+)/
        bib[:key] = Regexp.last_match(1)
        bib[:file] = current_log_file(file_stack)
        return i + 1
      end
      return i + 1 if line =~ FATAL_ABORT_PATTERN

      is_err, err_file = error_line_match(line)
      return i + 1 unless is_err

      lines[i] = unlocate_tool_script_error(line) unless err_file
      cur_file = err_file || current_log_file(file_stack)
      bib_key = bib[:file] == cur_file ? bib[:key] : nil
      err_item, next_i = build_error_entry(lines, i, err_file, file_stack, bib_entry: bib_key)
      errors << err_item
      next_i
    end

    # A run that stopped with no error message: the package that required
    # another engine, a \read from the terminal, a file that ended early.
    def silent_stop_error(content)
      if content.match?(ENGINE_REQUIRED) then engine_required_error(content)
      elsif content.match?(TERMINAL_READ) then terminal_read_error(content)
      elsif content.match?(UNBALANCED_WRITE) then unbalanced_write_error(content)
      elsif content.match?(JOB_ABORTED) then job_aborted_error
      end
    end

    # \RequireXeTeX (xltxtra, xunicode) and \RequireLuaTeX print a banner and
    # stop with an Emergency stop inside the package: no error message at all.
    # The terminal output ends at the banner, before the Emergency stop.
    ENGINE_REQUIRED = /^\s*\* ((?:XeTeX|LuaTeX)(?: or (?:XeTeX|LuaTeX))?) is required to compile this document\./

    # The error is placed at the \usepackage of the package that stopped
    # (TeX.SE 83773: xltxtra under pdflatex), the innermost .sty still open
    # where the banner is printed.
    def engine_required_error(content)
      match = content.match(ENGINE_REQUIRED)
      package = File.basename(innermost_open_package(match.pre_match).to_s, '.sty')
      load = /\\(?:usepackage|RequirePackage)\s*(?:\[[^\]]*\])?\s*\{[^}]*\b#{Regexp.escape(package)}\b/
      line = LaTeXUtils.source_lines(@filename).index { |l| LaTeXUtils.strip_latex_comments(l).match?(load) }.to_i + 1
      fake = ["./#{@filename}:#{line}: Package #{package} Error: #{match[1]} is required to compile this document.\n"]
      build_error_entry(fake, 0, @filename, [@filename], bib_entry: nil).first
    end

    # \read or \readline from a stream that is not open (\openin of a missing
    # file) reads the terminal; in nonstop mode that is an Emergency stop with
    # no error message, at the line that read (TeX.SE 148271).
    # The terminal output shows the stream (<read 2>); the .log adds the reason.
    TERMINAL_READ = /^(.+?):(\d+): Emergency stop\.\n<read \d+>/

    def terminal_read_error(content)
      match = content.match(TERMINAL_READ)
      fake = ["#{match[1]}:#{match[2]}: TeX Error: \\read from a stream that is not open (cannot \\read from terminal in nonstop modes).\n"]
      build_error_entry(fake, 0, match[1], [match[1]], bib_entry: nil).first
    end

    # A \write (to the .aux or .toc, at shipout) whose text has unbalanced
    # braces: an Emergency stop, then "Unbalanced write command" as its help.
    # TeX's line is wherever it was reading at shipout; the fault is the
    # moving argument written, found by its text (TeX.SE 236751: french
    # babel's active ; in a \caption).
    # The terminal output shows only the inserted } before \endwrite.
    UNBALANCED_WRITE = /^(.+?):(\d+): Emergency stop\.\n(?:.*\n){0,6}?(?:Unbalanced write command|<inserted text> \}\\endwrite)/

    def unbalanced_write_error(content)
      match = content.match(UNBALANCED_WRITE)
      file = match[1]
      line = match[2].to_i
      written = match.pre_match.scan(/\\ignorespaces ([^{}\\]{3,}?)\}/).flatten.last
      found = written && LaTeXUtils.source_lines(@filename).index { |l| l.include?(written.strip) }
      if found
        file = @filename
        line = found + 1
      end
      fake = ["#{file}:#{line}: TeX Error: Unbalanced write command.\n"]
      build_error_entry(fake, 0, file, [file], bib_entry: nil).first
    end

    def innermost_open_package(text)
      stack = [@filename]
      text.each_line { |line| track_log_file(line, stack) }
      stack.reverse_each.find { |file| file.to_s.end_with?('.sty') }
    end

    # The .log says "*** (job aborted, no legal \end found)"; the terminal output
    # leeni reads only has the Emergency stop with TeX back at the command line.
    JOB_ABORTED = /^! Emergency stop\.\n<\*>|\(job aborted, no legal \\end found\)/

    # TeX reached the end of the main file without \end{document}. Its only
    # message, an Emergency stop on the command line, names no file or line,
    # and left the build failed with no error at all. The fault is where the
    # file ends, so the error is placed at its last line.
    # A file that has its \end{document} lost it to an environment reading its
    # body verbatim that never saw its own \end: that \begin is the fault.
    def job_aborted_error
      source = LaTeXUtils.safe_read(@filename)
      last = source.lines.rindex { |l| !l.strip.empty? }.to_i + 1
      verbatim = source.match?(/^[^%]*\\end\s*\{document\}/) && scan_environments(source)[:verbatim]
      fake = if verbatim
               ["./#{@filename}:#{verbatim[:line]}: LaTeX Error: The file ended inside environment " \
                "{#{verbatim[:name]}}, which reads its body verbatim until \\end{#{verbatim[:end]}}.\n"]
             else
               ["./#{@filename}:#{last}: LaTeX Error: The file ended before \\end{document}.\n"]
             end
      build_error_entry(fake, 0, @filename, [@filename], bib_entry: nil).first
    end

    RUNAWAY_LEAD_IN = /\ARunaway argument\?/

    # TeX opens "Paragraph ended before ..." and "File ended while scanning ..."
    # with "Runaway argument?" and the start of the runaway text. That lead-in
    # has no location of its own; reported separately it became a second error
    # for one fault, at line 0. It is kept on the error it introduces instead
    # (:runaway_text), and stays an error of its own only when nothing follows it.
    # The text also says where the argument began, which becomes the root of
    # that error: TeX reports where the paragraph ended, the fix is the brace
    # left open above it.
    def fold_runaway_lead_ins(errors)
      errors.each_with_index.filter_map do |err, idx|
        following = errors[idx + 1]
        next err unless following && err[:text].to_s.match?(RUNAWAY_LEAD_IN)

        following[:runaway_text] = err[:err_block].drop(1).join("\n")
        root_runaway_error(following)
        nil
      end
    end

    # amsmath display environments read their body as an argument: a blank
    # line in it is the fault, at the line TeX reports, not where it began.
    AMS_BODY_RUNAWAY = /Paragraph ended before \\(?:align|gather|multline|flalign|x?x?alignat|split|equation)\*? was complete/

    def root_runaway_error(err)
      return if err[:root_line].to_i.positive? && err[:root_line].to_i != err[:line].to_i
      return if err[:text].to_s.match?(AMS_BODY_RUNAWAY)
      return retag_blank_line_runaway(err) if blank_line_inside_closed_argument?(err)

      root_line, root_col = LaTeXErrorCatalog.runaway_start(err[:file], err[:line], err[:runaway_text])
      return unless root_line
      # A runaway the file ended in has no line of its own: it takes the start.
      return err[:line] = root_line unless err[:line].to_i.positive?
      return unless root_line < err[:line].to_i

      err[:root_line] = root_line
      err[:root_col] = root_col
    end

    # "Paragraph ended" at a blank line, with the argument's ] or } after it:
    # nothing was left open, the blank line itself ends the argument (a blank
    # line inside \begin{axis}[...] or \documentclass[...] options; TeX.SE
    # 760647, 401031). TeX's line, the blank line, is the fault.
    def blank_line_inside_closed_argument?(err)
      return false unless err[:text].to_s.match?(/Paragraph ended before/)

      lines = LaTeXUtils.source_lines(LaTeXErrorCatalog.find_source_file(err[:file]).to_s)
      at = err[:line].to_i
      return false unless at.positive? && lines[at - 1].to_s.strip.empty?

      closes_after?(lines[at, 60] || [])
    end

    def retag_blank_line_runaway(err)
      err[:catalog] = (err[:catalog] || {}).merge(
        hint: 'A blank line inside this argument (an option list, a braced argument) ends it: remove the blank line'
      )
    end

    # Whether a ] or } closes something opened before these lines.
    def closes_after?(following)
      depth = { '[' => 0, '{' => 0 }
      following.each do |line|
        LaTeXUtils.strip_latex_comments(line).gsub(/\\./, '').each_char do |ch|
          kind = { '[' => '[', ']' => '[', '{' => '{', '}' => '{' }[ch]
          next unless kind

          depth[kind] += '[{'.include?(ch) ? 1 : -1
          return true if depth[kind].negative?
        end
      end
      false
    end

    def build_error_entry(lines, idx, err_file, file_stack = [], bib_entry: nil)
      err_block, next_idx = collect_error_block(lines, idx)
      err_block = err_block.map(&:rstrip).reject(&:empty?)
      err_text = err_block.join("\n")
      line_no = extract_error_line(err_text)
      file_name = err_file || current_log_file(file_stack)
      classification = LaTeXErrorCatalog.classify(
        err_text, err_block, file: file_name, line: line_no, junk_dir: diagnostics_junk_dir
      )
      source_location = locate_lua_chunk(file_name, err_text, file_stack) ||
                        locate_error_source(classification, err_text, file_name) || locate_package_load(file_name, file_stack) ||
                        locate_frame_source(file_name, line_no) || locate_key_source(classification, file_name, line_no) ||
                        locate_frame_body(classification, err_text, file_name, line_no)
      source_location = locate_frame_parameter(err_text, *(source_location || [file_name, line_no])) || source_location
      if source_location
        file_name, line_no = source_location
        classification = LaTeXErrorCatalog.classify(
          err_text, err_block, file: file_name, line: line_no, junk_dir: diagnostics_junk_dir
        )
      end
      cat_id = classification ? classification[:id] : :generic
      token = if cat_id == :undefined_control_sequence && classification&.[](:token)
                classification[:token]
              else
                extract_argument_token(err_block) || classification&.[](:token)
              end
      token = nil if token.to_s.match?(/\s/)
      root_l = classification ? classification[:root_line] : nil
      root_c = classification ? classification[:root_col] : nil

      item = Leeni::DiagnosticItem.new(
        file: file_name, line: line_no, line_str: (line_no.positive? ? line_no.to_s : ''),
        root_line: root_l, root_col: root_c,
        text: err_text, err_block: err_block, base_color: :red, index: next_idx,
        catalog: classification, catalog_id: cat_id,
        source: :compiler, synthetic: false,
        bib_entry: bib_entry, token: token
      )
      [item, next_idx]
    end

    def generate_bib_companions(errors)
      companions = []
      seen = {}

      errors.each do |err|
        next unless err[:bib_entry] && !err[:synthetic]

        is_bib_cmd = err[:text] =~ /\\(?:ChapterEnd|printbibliography|bibliography|putbib|bibitem)\b/ ||
                     err[:file].to_s.end_with?('.bbl')
        next unless is_bib_cmd || err[:token]

        loc = LaTeXBibLocator.locate(err[:bib_entry], err[:token], @bfilename, Dir.pwd,
                                     junk_dir: diagnostics_junk_dir)
        next unless loc

        loc_key = [loc[:file], loc[:line]]
        next if seen[loc_key]

        seen[loc_key] = true
        companions << build_bib_companion_item(err, loc)
      end
      filter_redundant_bib_companions(companions)
    end

    def filter_redundant_bib_companions(companions)
      grouped = companions.group_by { |c| [c[:file], c[:citekey]] }
      result = []
      grouped.each_value do |entry_comps|
        has_token = entry_comps.any? { |c| c[:token] }
        entry_comps.each do |c|
          result << c unless has_token && c[:token].nil?
        end
      end
      result
    end

    def build_bib_companion_item(parent_err, loc)
      file_name = loc[:file]
      line_no = loc[:line]
      citekey = loc[:citekey]
      token = loc[:token]
      field_text = loc[:field_text]

      display_file = format_display_path(file_name)
      first_line = "#{display_file}:#{line_no}: [leeni] Bibliography error in entry '#{citekey}'"
      lines = [first_line]
      lines << (field_text ? "l.#{line_no} #{field_text}" : "l.#{line_no}")

      hint = token ? "Offending token '#{token}' found on this line." : 'Entry typeset here when compilation failed.'
      Leeni::DiagnosticItem.new(
        file: file_name,
        line: line_no,
        line_str: line_no.to_s,
        text: lines.join("\n"),
        err_block: lines,
        base_color: :red,
        index: (parent_err[:index] || 0) + 1,
        catalog: { hint: hint },
        source: :leeni,
        synthetic: true,
        companion_to: format_display_path(parent_err[:file]),
        citekey: citekey,
        token: token
      )
    end

    # File, shown line and message; for an error shown away from where TeX
    # reported it, TeX's location of the use ("./f.tex:6:", "l.6 ...") is left out.
    def repeat_key(error)
      root = (error[:root_line] || error.dig(:catalog, :root_line)).to_i
      line = error[:line].to_i
      text = error[:text].to_s
      # TeX's own place (a .sty line, l.N) is left out: errors placed at one
      # source line are one fault however TeX located them (titleps re-read
      # by titlesec, TeX.SE 276029: 19 errors at one \usepackage).
      text = text.lines.grep_v(/\Al\.\d+ /).join.sub(/\A\S*?:\d+: /, '')
      line = root if root.positive? && root != line
      # One undefined command at one place is one fault, whatever context TeX
      # showed with each report (TeX.SE 373592: \text listed twice).
      token = error[:token] || error.dig(:catalog, :token)
      text = "undefined #{token}" if error[:catalog_id] == :undefined_control_sequence && token
      [format_display_path(error[:file]), line, text.gsub(/\s+/, ' ').strip]
    end

    def decluster_errors(errors)
      return errors if errors.size <= 1

      # Errors are grouped by the line they are shown at: an error TeX reports
      # at each use of a macro is shown at the macro's definition.
      grouped = errors.group_by { |e| repeat_key(e) }

      clustered = []
      grouped.each_value do |group|
        first = group.first
        if group.size > 1
          item = first.dup
          item[:repeat_count] = group.size
          item[:repeat_lines] = group.map { |e| e[:line] }.uniq
          item[:err_block] = first[:err_block] + ["  (Repeated #{group.size} times on line #{first[:line]})"] if @options[:emacs]
          clustered << item
        else
          clustered << first
        end
      end
      clustered
    end

    def prepare_error_items(raw_items)
      bib_companions = generate_bib_companions(raw_items)
      items = decluster_errors(raw_items) + bib_companions
      items.each { |i| i[:tier] = 'errors' }
      call_host(:flag_unregenerable_bbl, items.first)
      items
    end
  end
end
