# frozen_string_literal: true

# ==============================================================================
# lib/leeni/diagnostics_viewer.rb
#
# Standalone query/replay mode (`l --diagnostics`): reads the per-target
# snapshot written by the last build and re-formats it with any display flag
# (--json, --llm, -cc, -s, --emacs, -a, -x, --errors-only, -W) without
# invoking TeX or acquiring build locks.
# ==============================================================================

require 'stringio'
require_relative 'diagnostics_snapshot'
require_relative 'diagnostic_engine'
require_relative 'presenters'
require_relative 'compile_format'
require_relative 'utils'

module LeeniDiagnosticsViewer
  TIERS = %i[errors alerts warnings whatevers].freeze
  TIER_COLORS = { errors: :red, alerts: :red, warnings: :yellow, whatevers: :cyan }.freeze
  MISSING_EXIT = 3

  module_function

  def run(argv, options)
    targets = resolve_targets(argv, options)
    return emit_missing_targets(options) if targets.empty?
    return run_multi_json(targets, options) if options[:json] && targets.size > 1

    targets.reduce(0) do |worst, target|
      code = show_target(target, options.dup)
      [worst, code].max
    end
  end

  def emit_missing_targets(options)
    emit_missing('document.tex', options)
  end

  def run_multi_json(targets, options)
    payloads = []
    worst = 0
    targets.each do |target|
      code = show_target(target, options.dup, json_collector: payloads)
      worst = [worst, code].max
    end
    puts JSON.generate(payloads)
    worst
  end

  def resolve_targets(argv, options)
    return [resolve_dir_target('.', options)].compact if argv.empty?

    argv.filter_map { |arg| File.directory?(arg) ? resolve_dir_target(arg, options) : arg }.uniq
  end

  def resolve_dir_target(dir, options)
    local = LatexCLI.apply_target_local_config(File.join(dir, 'placeholder.tex'), options)
    main = LaTeXUtils.find_main_latex_file(dir, local[:exclude_main_tex], local[:main_file])
    return nil unless main

    dir == '.' ? main : File.join(dir, main)
  rescue SystemExit
    nil
  end

  def show_target(target, options, json_collector: nil)
    opts = LatexCLI.apply_target_local_config(target, options)
    target_dir = File.expand_path(File.dirname(target))
    main_file = File.basename(target)
    return emit_missing(main_file, opts, json_collector: json_collector) unless File.directory?(target_dir)

    Dir.chdir(target_dir) do
      build_dir = LeeniBuildWorkspace.resolve('.', opts[:junk_dir] || opts[:config_junk_dir])
      snapshot = LeeniDiagnosticsSnapshot.read(build_dir, main_file)
      next emit_missing(main_file, opts, json_collector: json_collector) unless snapshot

      render_snapshot(snapshot, main_file, build_dir, opts, json_collector: json_collector)
    end
  rescue Errno::ENOENT
    emit_missing(File.basename(target), options, json_collector: json_collector)
  end

  def emit_missing(main_file, opts, json_collector: nil)
    if opts[:json]
      payload = {
        success: false,
        exit_code: MISSING_EXIT,
        summary: { errors: 0, alerts: 0, warnings: 0, whatevers: 0 },
        diagnostics: [],
        error: "No saved diagnostics found for #{main_file}"
      }
      json_collector ? json_collector << payload : puts(JSON.generate(payload))
    else
      warn "leeni: no saved diagnostics found for #{main_file} (run l first)"
    end
    MISSING_EXIT
  end

  def render_snapshot(snapshot, main_file, build_dir, opts, json_collector: nil)
    by_tier = partition_records(snapshot['diagnostics'])
    failed = snapshot_failed?(snapshot, by_tier, opts)

    if opts[:json]
      render_json(snapshot, by_tier, failed, opts, json_collector: json_collector)
    elsif opts[:llm]
      render_llm(snapshot, main_file, by_tier, opts)
    elsif opts[:compile]
      render_compile(by_tier, failed, opts)
    elsif opts[:score]
      render_score(main_file, build_dir, by_tier, opts)
    else
      render_human(main_file, build_dir, by_tier, opts)
    end
    emit_stopped_note(snapshot['stopped_after_errors'], opts)

    failed ? 1 : 0
  end

  def emit_stopped_note(count, opts)
    return if count.nil? || opts[:json] || opts[:score] || opts[:vscode_lw]

    plain = opts[:llm] || opts[:compile]
    line = LeeniErrorLimit.format_stopped_note(count, plain: plain)
    plain ? warn(line) : puts(line)
  end

  def snapshot_failed?(snapshot, by_tier, opts)
    LeeniDiagnosticsSnapshot.failed?(
      error_present: by_tier[:errors].any? || snapshot['success'] == false,
      alerts: by_tier[:alerts],
      warnings: by_tier[:warnings],
      werror: opts[:werror] == true
    )
  end

  def partition_records(diagnostics)
    by_tier = Hash.new { |h, k| h[k] = [] }
    Array(diagnostics).each do |raw|
      next unless raw.is_a?(Hash)

      rec = symbolize_record(raw)
      by_tier[normalize_tier_key(rec[:tier])] << rec
    end
    TIERS.to_h { |tier| [tier, by_tier[tier]] }
  end

  def symbolize_record(raw)
    rec = raw.transform_keys(&:to_sym)
    rec[:category] = rec[:category].to_sym if rec[:category].is_a?(String)
    %i[message hint token snippet].each do |field|
      rec[field] = LaTeXUtils.sanitize_terminal_text(rec[field]) if rec[field].is_a?(String)
    end
    rec[:file] = rec[:file].is_a?(String) ? LaTeXUtils.sanitize_terminal_text(rec[:file], single_line: true) : nil
    rec[:doc_url] = LaTeXUtils.sanitize_terminal_text(rec[:doc_url], single_line: true) if rec[:doc_url].is_a?(String)
    rec[:index] = safe_int(rec[:index]) || 0
    rec[:line] = safe_int(rec[:line]) if rec.key?(:line)
    rec[:col] = safe_int(rec[:col]) if rec.key?(:col)
    rec
  end

  def safe_int(val)
    return val if val.is_a?(Integer)
    return nil unless val.is_a?(String)

    Integer(val, 10, exception: false)
  end

  def normalize_tier_key(tier)
    case tier.to_s
    when 'error', 'errors' then :errors
    when 'alert', 'alerts' then :alerts
    when 'whatever', 'whatevers' then :whatevers
    else :warnings
    end
  end

  def render_json(snapshot, by_tier, failed, opts, json_collector: nil)
    records = by_tier[:errors].dup
    records.concat(by_tier[:alerts]) unless opts[:suppress_alerts] == true
    records.concat(by_tier[:warnings]) unless opts[:suppress_warnings] == true
    records.concat(by_tier[:whatevers]) unless opts[:suppress_whatevers] == true
    result = LaTeXDiagnosticResult.new(
      build: json_build_meta(snapshot),
      success: !failed,
      exit_code: failed ? 1 : 0,
      pdf_path: snapshot['pdf_path'],
      records: records,
      summary: TIERS.to_h { |tier| [tier, by_tier[tier].size] },
      log_tail: snapshot['log_tail']
    )
    presenter = LaTeXJsonPresenter.new(opts)
    if json_collector
      buf = StringIO.new
      presenter.render_result(result, io: buf)
      json_collector << JSON.parse(buf.string)
    else
      presenter.render_result(result, io: $stdout)
    end
  end

  def json_build_meta(snapshot)
    {
      engine: snapshot['engine'],
      build_dir: snapshot['build_dir'],
      generated_at: snapshot['generated_at'],
      build_id: snapshot['build_id'],
      status: snapshot['status'],
      sources: snapshot['sources'],
      stopped_after_errors: snapshot['stopped_after_errors']
    }.compact
  end

  def render_llm(snapshot, main_file, by_tier, opts)
    LaTeXAgentPresenter.new(opts).render_diagnostics(
      errors: by_tier[:errors],
      alerts: by_tier[:alerts],
      warnings: by_tier[:warnings],
      whatevers: by_tier[:whatevers],
      log_tail: snapshot['log_tail'],
      file: main_file,
      io: $stderr
    )
  end

  def render_compile(by_tier, failed, opts)
    records = visible_compile_records(by_tier, opts)
    color = opts[:color] != false
    link = opts[:link] == true
    records.sort_by { |r| [r[:index] || 0, r[:file] || '', r[:line] || 0, r[:col] || 0] }
           .each { |r| $stderr.puts LaTeXCompileFormat.render(r, color: color, link: link) }
    return unless by_tier[:errors].empty? && !failed

    puts(color ? Rainbow('Compilation succeeded.').green.bright : 'Compilation succeeded.')
  end

  def visible_compile_records(by_tier, opts)
    errors = by_tier[:errors]
    show_non_errors = opts[:all] || errors.empty?
    records = errors.dup
    return records unless show_non_errors

    records.concat(by_tier[:alerts]) unless opts[:suppress_alerts] == true
    records.concat(by_tier[:warnings]) unless opts[:suppress_warnings] == true
    records.concat(by_tier[:whatevers]) if opts[:suppress_whatevers] == false
    records
  end

  def render_score(main_file, build_dir, by_tier, opts)
    engine = LeeniDiagnosticEngine.new(main_file, junk_dir: build_dir, options: opts)
    print_tier_summary(engine, by_tier, opts, show_all: true)
  end

  def render_human(main_file, build_dir, by_tier, opts)
    engine = LeeniDiagnosticEngine.new(main_file, junk_dir: build_dir, options: opts)
    items = TIERS.to_h { |tier| [tier, build_items(engine, by_tier[tier], tier)] }
    show_non_errors = opts[:emacs] || opts[:all] || by_tier[:errors].empty?
    engine.render_grouped_tiers(
      items[:errors],
      show_non_errors ? items[:alerts] : [],
      show_non_errors ? items[:warnings] : [],
      show_non_errors ? items[:whatevers] : [],
      io: $stdout
    )
    print_tier_summary(engine, by_tier, opts, show_all: show_non_errors)
  end

  def build_items(engine, records, tier)
    color = TIER_COLORS.fetch(tier)
    records.map do |rec|
      line_no = rec[:line].to_i
      line_str = line_no.positive? ? line_no.to_s : ''
      catalog = { hint: rec[:hint], doc_url: rec[:doc_url] }.compact
      err_block = tier == :errors ? [rec[:message].to_s] : nil
      item_type = rec[:category] == :overfull_hbox ? :overfull_hbox : nil
      Leeni::DiagnosticItem.new(
        file: rec[:file], line: line_no, line_str: line_str, col: rec[:col],
        text: rec[:message].to_s, tier: tier.to_s, category: rec[:category],
        catalog_id: rec[:category], token: rec[:token], index: rec[:index] || 0,
        base_color: color, catalog: catalog, err_block: err_block, type: item_type,
        formatted: engine.format_diagnostic_line(line_str, rec[:message].to_s, color, file: rec[:file])
      )
    end
  end

  def print_tier_summary(engine, by_tier, opts, show_all:)
    errors, alerts, warnings, whatevers = TIERS.map { |t| by_tier[t].size }
    supp_alt = (!show_all || opts[:suppress_alerts] == true) && alerts.positive?
    supp_wrn = (!show_all || opts[:suppress_warnings] == true) && warnings.positive?
    supp_wht = (!show_all || opts[:suppress_whatevers] != false) && whatevers.positive?
    engine.print_summary_line(
      errors, alerts, warnings, whatevers,
      suppressed_alerts: supp_alt, suppressed_warnings: supp_wrn, suppressed_whatevers: supp_wht,
      io: $stdout
    )
  end
end
