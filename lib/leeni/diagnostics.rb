# frozen_string_literal: true

# ==============================================================================
# lib/leeni/diagnostics.rb
#
# LaTeX compilation log diagnostic analysis, AUCTeX error extraction,
# 4-tier categorization (Errors, Alerts, Warnings, Whatevers), and scoring.
# ==============================================================================

require_relative 'diagnostics_snapshot'
require_relative 'diagnostic_record'
require_relative 'error_limit'
require_relative 'error_catalog'
require_relative 'box_context'
require_relative 'compile_format'
require_relative 'bib_checks'
require_relative 'pdf_checks'
require_relative 'diagnostic_formatting'
require_relative 'diagnostic_log_parsing'
require_relative 'diagnostic_source_location'
require_relative 'diagnostic_output'
require_relative 'diagnostic_alerts'
require_relative 'diagnostic_cascades'
require_relative 'diagnostic_summary'
require_relative 'diagnostic_bib_messages'
require_relative 'diagnostic_key_suggestions'
require_relative 'diagnostic_lost_floats'
require_relative 'diagnostic_box_advice'
require_relative 'diagnostic_end_of_document'
require_relative 'diagnostic_source_confinement'

module LaTeXDiagnostics
  include Formatting
  include LogParsing
  include SourceLocation
  include Output
  include Alerts
  include Cascades
  include Summary
  include BibMessages
  include KeySuggestions
  include LostFloats
  include BoxAdvice
  include EndOfDocument
  include SourceConfinement

  DIAGNOSTIC_EXPLANATIONS = LaTeXErrorCatalog::WARNING_EXPLANATIONS

  LOG_FILE_EXTENSIONS = %w[
    tex sty cls aux bbl bib dtx def ldf cfg clo toc lof lot png pdf jpg eps fd fontspec out idx
    vrb nav snm bbx cbx lua code\.tex
  ].join('|').freeze

  # An optional drive letter: TeX on Windows logs absolute paths as c:/Users/....
  LOG_FILE_DRIVE = '(?:[A-Za-z]:)?'

  # Quoted filenames must look like file paths (path separator or file extension)
  # so prose or Lua snippets such as `("utf8")` are never pushed as files.
  LOG_QUOTED_FILE = %r{"([^"]*(?:[\\/][^"]+|\.(?:#{LOG_FILE_EXTENSIONS})))"}.source
  LOG_BARE_FILE = %r{((?:\.{1,2}[\\/][^\s()]+|#{LOG_FILE_DRIVE}[a-zA-Z0-9_\-./\\]+?\.(?:#{LOG_FILE_EXTENSIONS}))\b)}.source
  LOG_FILE_PATTERN = /\A\((?:#{LOG_QUOTED_FILE}|#{LOG_BARE_FILE})/

  # One canonical recogniser for a LaTeX/package/class warning header. Five
  # near-but-not-equal variants of this used to be spelled out inline, and the
  # two that mattered most used a package-name class of [-A-Za-z0-9], which
  # excludes '.'. That made `Package pdftex.def Warning:` neither a warning
  # start nor a block boundary, so it was appended to the preceding warning's
  # text -- and when that predecessor was a Whatever, a real warning vanished
  # into a tier suppressed by default. luatex.def, xetex.def, dvips.def and
  # epstopdf-base all shared the fate.
  WARNING_LINE_PATTERN = /^(?:LaTeX|Class|Package|\*)(?:\s+[-\w.@*]+)*\s+[Ww]arning:/
  FATAL_ABORT_PATTERN = /^(?:!\s*|.+?:\d+:\s*)(?:==>\s*)?(?:Emergency stop|Fatal error occurred)/i

  # Every pattern here must be anchored. TeX echoes the offending paragraph
  # after each Overfull \hbox, so the document's own prose reaches this log
  # verbatim: an unanchored `include?('Error:')` made a paper that discusses
  # error messages fail its own successful build, and the abort happens before
  # the PDF is copied out of the build directory, so the user got no output and no
  # explanation. 'WARN - ' was dropped entirely -- that is biber's output
  # format, which never appears in a LaTeX terminal log.
  def count_errors_in_log(st, loga)
    raw = LaTeXUtils.safe_read(loga)
    content = LaTeXUtils.filter_subcommand_noise(raw)

    errcnt = content.each_line.count { |l| latex_error_line?(l) }
    errcnt + st
  end

  def latex_error_line?(line)
    return false if typeset_source_echo?(line)
    return false if line =~ FATAL_ABORT_PATTERN || line =~ WARNING_LINE_PATTERN
    return false if line.match?(LUA_TRACEBACK_FRAME) && !line.match?(/\A\s*\[/)

    line.match?(/^!\s+\S/) ||
      line.match?(/^Runaway argument\?/) ||
      line.match?(/^Error:\s/i) ||
      line.match?(/^.+?:\d+:\s+(?!warning\b)(?!\(see\b)\S/i)
  end

  def typeset_source_echo?(line)
    line.match?(%r{^\s*(?:\[\])?\\[A-Z][A-Z0-9]*/\S+\s})
  end

  # The error of a helper script TeX ran (TeX Live's runscript.tlu wrapper of
  # mktexpk or extractbb, a Perl tool) names a line of the script, not of the
  # document: it is placed where TeX was, like a "!" error. Lua is left out:
  # LuaTeX reports errors in a project's own .lua files this way.
  TOOL_SCRIPT_ERROR = /\A(.+?\.(?:tlu|texlua|pl|py|rb|sh)):\d+:\s+(.*)\z/im

  def tool_script?(file) = "#{file}:0: x".match?(TOOL_SCRIPT_ERROR)

  # "...\runscript.tlu:922: ...\runscript.tlu:431: attempt to ..." (Lua nests
  # them) -> "attempt to ... (in helper script runscript.tlu)": a line of the
  # script would read as the document's (extract_error_line takes the first
  # ":N:").
  def unlocate_tool_script_error(line)
    message = line
    script = nil
    while (match = message.match(TOOL_SCRIPT_ERROR))
      script = match[1].split(%r{[\\/]}).last
      message = match[2].chomp
    end
    script ? "#{message} (in helper script #{script})" : line
  end

  def extract_error_line(err_text)
    clean = err_text.gsub(/\([a-zA-Z0-9_-]+\)\s*/, '')
    if clean =~ /:(\d+):/ || clean =~ /\bl\.(\d+)\b/ || clean =~ /(?:at|on|in)?\s*(?:input\s+)?lines?\s*(\d+)/i
      Regexp.last_match(1).to_i
    else
      0
    end
  end

  def extract_box_severity(box_line)
    if box_line =~ /(?:\(?\b|)([\d.]+)pt too (?:wide|high)\)?/i || box_line =~ /\(badness (\d+)\)/i
      Regexp.last_match(1).to_f
    else
      0.0
    end
  end

  UNSET_HOST_ARG = Object.new.freeze

  # Explicit collaborator dispatch: when composed inside LeeniDiagnosticEngine,
  # builder callbacks go through @host; standalone callers safely receive default.
  def call_host(method, arg = UNSET_HOST_ARG, default: nil)
    target = @host || self
    return default unless target.respond_to?(method, true)

    arg.equal?(UNSET_HOST_ARG) ? target.send(method) : target.send(method, arg)
  end

  def host_supports?(method)
    @host ? @host.respond_to?(method, true) : respond_to?(method, true)
  end

  def analyze_output
    pdferr = find_last_latex_log
    if @options[:score]
      output_score(pdferr, 0)
      return
    end

    analysis = analyze_log_content(LaTeXUtils.safe_read(pdferr))
    write_diagnostics_snapshot(analysis)
    return call_host(:report_bib_missing) if @options[:bib_missing] && analysis.error_count.zero?

    call_host(:revert_bib_missing_output!) if @options[:bib_missing]
    display_analyzed_diagnostics(analysis)
  end

  def write_diagnostics_snapshot(analysis, failed: false, status: nil, log_tail: nil, stopped_after: nil)
    build_dir = diagnostics_junk_dir
    return if LeeniDiagnosticsSnapshot.skip?(@options, build_dir)

    project_dir = LeeniBuildWorkspace.project_root('.')
    records_by_tier = snapshot_records_by_tier(analysis, project_dir, failed: failed)
    succeeded = snapshot_succeeded?(analysis, records_by_tier, failed: failed)
    payload = LeeniDiagnosticsSnapshot.build_payload(
      project_dir: project_dir, main_file: @filename, build_dir: build_dir,
      engine: call_host(:engine_name) || json_build_report&.dig(:engine),
      pdf_path: snapshot_pdf_path(succeeded),
      status: status || (succeeded ? 'ok' : 'failed'),
      success: succeeded, exit_code: succeeded ? 0 : 1,
      final_profile: @options && @options[:final] == true,
      sources: snapshot_sources, records_by_tier: records_by_tier, log_tail: log_tail
    )
    payload[:stopped_after_errors] = stopped_after if stopped_after
    LeeniDiagnosticsSnapshot.write!(build_dir: build_dir, main_file: @filename, payload: payload)
  rescue StandardError
    nil
  end

  def backfill_snapshot_from_log!
    log_path = find_last_latex_log
    return unless log_path && File.file?(log_path)

    raw_log = LaTeXUtils.safe_read(log_path)
    analysis = analyze_log_content(raw_log)
    write_diagnostics_snapshot(analysis, status: 'up_to_date', stopped_after: LeeniErrorLimit.stopped_after(raw_log))
  end

  def snapshot_records_by_tier(analysis, project_dir, failed: false)
    by_tier = RECORD_TIERS.to_h do |tier|
      [tier, Array(analysis[tier]).map { |item| snapshot_record(item, tier.to_s, project_dir) }]
    end
    by_tier[:errors] = [snapshot_record_from_hash(unclassified_failure_record, project_dir)] if failed && by_tier[:errors].empty?
    by_tier
  end

  def snapshot_record(item, tier, project_dir)
    rec = normalize_diagnostic(item, tier)
    rel_file, abs_path = resolve_diagnostic_paths(item, project_dir)
    rec[:file] = rel_file
    rec[:abs_path] = abs_path
    rec[:category] = rec[:category].to_s if rec[:category]
    rec.compact
  end

  def snapshot_record_from_hash(rec, project_dir)
    out = rec.dup
    rel_file, abs_path = resolve_diagnostic_paths({ file: out[:file] }, project_dir)
    out[:file] = rel_file
    out[:abs_path] = abs_path
    out[:category] = out[:category].to_s if out[:category]
    out.compact
  end

  def snapshot_succeeded?(analysis, records_by_tier, failed:)
    has_errors = failed || records_by_tier[:errors].any? || analysis.error_count.to_i.positive?
    has_werror = @options && @options[:werror] == true &&
                 (records_by_tier[:alerts].any? || records_by_tier[:warnings].any?)
    !(has_errors || has_werror)
  end

  def snapshot_pdf_path(succeeded)
    return nil unless succeeded

    pdf = call_host(:delivered_pdf, default: "#{@bfilename}.pdf")
    pdf && File.exist?(pdf) ? pdf : nil
  end

  def snapshot_sources
    files = document_sources&.project_files
    files.nil? || files.empty? ? [@filename] : files
  end

  # Everything analyze_output decides about the log of a finished build,
  # without printing any of it: the tiers, with error-grade alerts promoted
  # into the (prepared) errors, and the error count.
  def analyze_log_content(new_content)
    counts = collect_diagnostic_counts(new_content)
    clean_content = LaTeXUtils.filter_subcommand_noise(new_content)
    raw_warns = extract_warnings(clean_content, verbose: @options[:verbose])
    raw_warns.concat(collect_invisible_character_warnings)
    err_items = extract_errors(clean_content)
    relocate_lost_floats!(err_items, clean_content)
    flag_end_of_document_errors!(err_items)
    append_bib_diagnostics!(raw_warns, err_items) if counts[:cbib].positive?
    consolidate_missing_bib_entries!(raw_warns)
    suggest_undefined_keys!(raw_warns)

    alert_items, reg_warns, what_items = partition_diagnostics(clean_content, raw_warns)
    reg_warns = drop_empty_key_citation_warnings(alert_items, reg_warns)
    advise_overfull_lines!(alert_items + reg_warns, clean_content)
    errors = count_latex_errors(new_content, 0) + counts[:biberr]
    promoted, alert_items, reg_warns = promote_error_grade_items(alert_items, reg_warns)
    err_items.concat(promoted.map { |item| alert_as_error(item) })
    confine_to_document_sources!(
      Leeni::DiagnosticAnalysis.new(errors: prepare_error_items(err_items), alerts: alert_items, warnings: reg_warns,
                                    whatevers: what_items, error_count: errors + promoted.size, brace_errors: [])
    )
  end

  # Duplicate labels silently rebind every \ref to the last definition, so they
  # rank with compiler errors. An alert_as_warning downgrade still wins because
  # partition_diagnostics applies it first. With --final the document is about
  # to leave the author's hands, so the ordinary drafting warnings join them.
  ERROR_GRADE_ALERTS = %i[multiply_defined_label].freeze
  FINAL_ERROR_CATEGORIES = %i[undefined_reference undefined_citation empty_citation missing_bib_entry
                              unconverged_build float_too_large].freeze

  def error_grade_alert?(item)
    category = diagnostic_category(item)
    ERROR_GRADE_ALERTS.include?(category) || (@options[:final] && FINAL_ERROR_CATEGORIES.include?(category))
  end

  def promote_error_grade_items(alert_items, reg_warns)
    promoted, alert_items = alert_items.partition { |item| error_grade_alert?(item) }
    return [promoted, alert_items, reg_warns] unless @options[:final]

    final_errors, reg_warns = reg_warns.partition { |w| FINAL_ERROR_CATEGORIES.include?(diagnostic_category(w)) }
    [promoted + final_errors, alert_items, reg_warns]
  end

  def alert_as_error(item)
    err = item.dup
    err[:tier] = 'errors'
    err[:text] = err[:text].sub(/^(?:Alert|Warning):\s*/, '')
    err[:formatted] = format_diagnostic_line(err[:line_str], err[:text], :red, file: err[:file])
    err[:err_block] ||= [err[:text]]
    err[:source] ||= :leeni
    err[:synthetic] = true
    err
  end

  def display_analyzed_diagnostics(analysis)
    errors = analysis.error_count
    alerts = analysis.alerts.sum { |i| i[:item_count] || 1 }
    warnings = analysis.warnings.sum { |i| i[:item_count] || 1 }
    whatevers = analysis.whatevers.sum { |i| i[:item_count] || 1 }

    if json_mode?
      errors = render_json_mode_tiers(analysis)
    elsif errors.positive? || !analysis.errors.empty? || alerts.positive? || warnings.positive? || whatevers.positive?
      errors = render_diagnostics_tiers(analysis)
    end

    summarize_and_check_werror(errors, alerts, warnings, whatevers)
  end

  # The error count a renderer reports: TeX's own count, or the errors leeni
  # extracted when that is more.
  def reported_error_count(analysis)
    [analysis.errors.size, analysis.error_count].max
  end

  def render_compile_mode_tiers(analysis)
    return render_json_mode_tiers(analysis) if json_mode?

    return render_llm_mode_tiers(analysis) if llm_mode?

    displayed_errors, cascade_info = throttle_errors(analysis.errors)
    has_errors = analysis.error_count.positive? || !analysis.errors.empty?
    show_non_errors = @options[:all] || !has_errors || @options[:vscode_lw]

    out_io = @options[:vscode_lw] ? $stdout : $stderr
    emit_compile_diagnostics(
      errors: displayed_errors,
      alerts: show_non_errors ? analysis.alerts : [],
      warnings: show_non_errors ? analysis.warnings : [],
      whatevers: show_non_errors ? analysis.whatevers : [],
      io: out_io
    )
    emit_compile_cascade_notice(cascade_info, io: out_io) unless @options[:vscode_lw]
    reported_error_count(analysis)
  end

  def render_llm_mode_tiers(analysis)
    presenter = LaTeXAgentPresenter.new(@options)
    presenter.render_diagnostics(**diagnostic_records(analysis), file: @filename, io: $stderr)
    reported_error_count(analysis)
  end

  def render_json_mode_tiers(analysis)
    has_errors = analysis.error_count.positive? || !analysis.errors.empty?
    has_werrors = @options[:werror] && (analysis.alerts.any? || analysis.warnings.any?)
    failed = has_errors || has_werrors

    records = diagnostic_records(analysis)
    err_records, alt_records, wrn_records, wht_records = records.values_at(:errors, :alerts, :warnings, :whatevers)

    all_records = err_records
    all_records += alt_records unless tier_suppressed?(:alerts)
    all_records += wrn_records unless tier_suppressed?(:warnings)
    all_records += wht_records unless @options[:suppress_whatevers] == true
    pdf_file = call_host(:delivered_pdf, default: "#{@bfilename}.pdf")
    result = LaTeXDiagnosticResult.new(
      build: json_build_report,
      success: !failed,
      exit_code: failed ? 1 : 0,
      pdf_path: !failed && pdf_file && File.exist?(pdf_file) ? pdf_file : nil,
      records: all_records,
      summary: {
        errors: err_records.size,
        alerts: alt_records.size,
        warnings: wrn_records.size,
        whatevers: wht_records.size
      }
    )
    presenter = LaTeXJsonPresenter.new(@options)
    presenter.render_result(result, io: $stdout)
    reported_error_count(analysis)
  end

  def render_diagnostics_tiers(analysis)
    return render_compile_mode_tiers(analysis) if compile_mode?

    unless analysis.error_count.positive? || !analysis.errors.empty?
      render_grouped_tiers([], analysis.alerts, analysis.warnings, analysis.whatevers, io: $stdout)
      return analysis.error_count
    end

    displayed_errors, cascade_info = throttle_errors(analysis.errors)
    if @options[:emacs] || @options[:all]
      render_grouped_tiers(displayed_errors, analysis.alerts, analysis.warnings, analysis.whatevers, io: $stdout)
    else
      _num_warnings, _num_errors = print_diagnostics_body([], displayed_errors, tier_label: 'errors')
    end
    print_cascade_notice(cascade_info, io: $stdout) if cascade_info
    reported_error_count(analysis)
  end

  def render_grouped_tiers(error_items, alert_items, reg_warns, what_items, fallback_lines: [], io: $stdout)
    suppress_alerts = @options[:suppress_alerts] == true
    suppress_warnings = @options[:suppress_warnings] == true
    suppress_whatevers = @options[:suppress_whatevers] != false

    items_to_display = []
    error_items.each do |e|
      entry = e.dup
      entry[:tier] = 'errors'
      entry[:base_color] ||= :red
      items_to_display << entry
    end
    unless suppress_alerts
      alert_items.each do |a|
        entry = a.dup
        entry[:tier] = 'alerts'
        entry[:base_color] ||= :red
        items_to_display << entry
      end
    end
    unless suppress_warnings
      reg_warns.each do |w|
        entry = w.dup
        entry[:tier] = 'warnings'
        entry[:base_color] ||= :yellow
        items_to_display << entry
      end
    end
    unless suppress_whatevers
      what_items.each do |wh|
        entry = wh.dup
        entry[:base_color] = :cyan
        entry[:tier] = 'whatevers'
        entry[:formatted] = format_diagnostic_line(wh[:line_str], wh[:text], :cyan, file: wh[:file])
        items_to_display << entry
      end
    end

    return if items_to_display.empty? && fallback_lines.empty?

    print_diagnostics_body(items_to_display, [], fallback_lines: fallback_lines, io: io)
  end

  def print_compile_success_if_clean(errors, alerts, warnings)
    return if @options && @options[:vscode_lw]
    return unless errors.zero? && !llm_mode? && !json_mode?
    return if @options[:werror] && (alerts.positive? || warnings.positive?)

    msg = @options && @options[:color] == false ? 'Compilation succeeded.' : Rainbow('Compilation succeeded.').green.bright
    puts msg
  end

  def summarize_and_check_werror(errors, alerts, warnings, whatevers)
    suppressed_alt = (errors.positive? && !@options[:emacs] && !@options[:all]) || (@options[:suppress_alerts] == true)
    suppressed_wrn = (errors.positive? && !@options[:emacs] && !@options[:all]) || (@options[:suppress_warnings] == true)
    suppressed_wht = (errors.positive? && !@options[:emacs] && !@options[:all]) || (@options[:suppress_whatevers] != false)

    if compile_mode?
      print_compile_success_if_clean(errors, alerts, warnings)
    else
      print_summary_line(
        errors, alerts, warnings, whatevers,
        suppressed_alerts: suppressed_alt && alerts.positive?,
        suppressed_warnings: suppressed_wrn && warnings.positive?,
        suppressed_whatevers: suppressed_wht && whatevers.positive?
      )
    end

    fail_on_diagnostics(errors, alerts, warnings)
  end

  # The exit status has to agree with the summary line the user just read.
  # summarize_and_check_werror printed `errors` and then ignored it, so a run
  # that reported "Errors: 2" still exited 0 -- and -W only ever looked at
  # alerts and warnings, so even that flag could not make an error fatal.
  def emit_json_preflight_failure(message, category: :preflight_error, exit_code: 1)
    item = Leeni::DiagnosticItem.new(
      file: @filename, line: 0, line_str: '', text: message, err_block: [message], category: category,
      catalog: {}, base_color: :red, tier: 'errors', source: :leeni, synthetic: true
    )
    record = normalize_diagnostic(item, 'errors')
    result = LaTeXDiagnosticResult.new(
      build: json_build_report || {},
      success: false,
      exit_code: exit_code,
      pdf_path: nil,
      records: [record],
      summary: { errors: 1, alerts: 0, warnings: 0, whatevers: 0 }
    )
    LaTeXJsonPresenter.new(@options).render_result(result, io: $stdout)
  end

  def fail_on_diagnostics(errors, alerts, warnings)
    if errors.positive?
      puts Rainbow("\n#{errors} error(s) reported; exiting with a non-zero status.").red.bright unless compile_mode?
      raise LatexBuildRuntime::BuildFailed
    end
    return unless @options[:werror] && (alerts.positive? || warnings.positive?)

    if compile_mode?
      warn 'leeni: error: warnings being treated as errors (--werror)' unless json_mode?
    else
      puts Rainbow("\n[Werror] Warnings treated as fatal errors.").red.bright
    end
    raise LatexBuildRuntime::BuildFailed
  end

  # Per-pass logs are err_<engine>_<N>; N is unbounded (up to MAX_PASSES), so
  # they are discovered rather than enumerated.
  def pass_log_files
    dir = File.dirname(@pdferr)
    base = File.basename(@pdferr)
    pattern = /\A#{Regexp.escape(base)}_(\d+)\z/
    return [] unless File.directory?(dir)

    Dir.children(dir).grep(pattern).sort_by { |f| f[pattern, 1].to_i }.map { |f| File.join(dir, f) }
  end

  def find_last_latex_log = pass_log_files.last || @pdferr

  def count_latex_errors(content, status = 0)
    clean_content = LaTeXUtils.filter_subcommand_noise(content)
    errors = clean_content.each_line.count { |line| latex_error_line?(line) }
    errors = 1 if errors.zero? && status.to_i.positive?
    errors
  end

  def output_score(last_log_path = nil, status = 0)
    last_log_path ||= find_last_latex_log
    content = LaTeXUtils.safe_read(last_log_path)
    analysis = analyze_log_content(content)

    errors = [analysis.error_count, analysis.errors.size].max
    errors = 1 if errors.zero? && status.to_i.positive?
    write_diagnostics_snapshot(analysis, failed: errors.positive?)
    alerts = analysis.alerts.sum { |i| i[:item_count] || 1 }
    warnings = analysis.warnings.sum { |i| i[:item_count] || 1 }
    whatevers = analysis.whatevers.sum { |i| i[:item_count] || 1 }
    suppress_alerts = @options[:suppress_alerts] == true
    suppress_warnings = @options[:suppress_warnings] == true
    suppress_whatevers = @options[:suppress_whatevers] != false

    print_summary_line(
      errors, alerts, warnings, whatevers,
      suppressed_alerts: suppress_alerts && alerts.positive?,
      suppressed_warnings: suppress_warnings && warnings.positive?,
      suppressed_whatevers: suppress_whatevers && whatevers.positive?
    )

    # analyze_output returns early for :score, so without this `l -s -W` could
    # never fail -- the flag whose only purpose is a non-zero exit status was
    # silently disabled by the flag whose purpose is a quiet one.
    fail_on_diagnostics(errors, alerts, warnings)
  end
end
