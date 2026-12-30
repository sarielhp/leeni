# frozen_string_literal: true

# ==============================================================================
# lib/leeni/builder.rb
#
# LaTeX compilation lifecycle manager, pass scheduler, build directory isolation,
# bibliography handling, lockfile protection, and artifact staging.
# ==============================================================================

require 'fileutils'
require 'open3'
require 'digest'
require 'json'
require 'tmpdir'
require 'time'

require_relative 'color'
require_relative 'utils'
require_relative 'build_workspace'
require_relative 'compatibility'
require_relative 'diagnostic_engine'
require_relative 'brace_checker'
require_relative 'document_sources'
require_relative 'bib_manager'
require_relative 'build_runtime'
require_relative 'index_pass'
require_relative 'bib_missing'

class LatexBuilder
  include LatexBuildRuntime
  include LatexIndexPass
  include LatexBibMissing

  attr_reader :options, :filename, :bfilename, :bdir, :engine_name, :pdferr, :biberr,
              :orig_stdout, :pass_started_at, :input_snapshots, :build_start_time, :diagnostics

  CACHE_ENV_KEYS = %w[
    LATEXOPTS LATEXOPTIONS TEXINPUTS PDFTEXINPUTS XETEXINPUTS LUATEXINPUTS
    LUAINPUTS BIBINPUTS BSTINPUTS BBLINPUTS TEXMFHOME TEXMFCONFIG TEXMFVAR
    TEXMFCNF TEXMF TEXMFDBS TEXMFCACHE TEXMFLOCAL INDEXSTYLE
    SOURCE_DATE_EPOCH FORCE_SOURCE_DATE LEENI_DISABLE_BUNDLED_REVTeX
  ].freeze

  DEFAULT_PASS_TIMEOUT = 180

  LATEX_RERUN_PATTERNS = [
    /Label\(s\) may have changed/i, /Rerun to get/i, /Please rerun LaTeX/i,
    /\bRerun\s+LaTeX/i,
    /Package rerunfilecheck Warning: File .* has changed/i, /Package ocgx2 Warning: Rerun/i
  ].freeze

  # Errors the next pass may resolve by itself: a TikZ node that the document
  # draws only once the .aux holds data (a balloon over a listing line) is
  # unknown in the first pass. A pass with no other errors is run again,
  # once, before its errors are reported.
  TRANSIENT_ERRORS = /\APackage pgf Error: No shape named .* is known/
  TEX_ERROR_LINE = /^(?:! |(?:[A-Za-z]:)?[^\s:][^:]*\.\w+:\d+: )(.*)/
  TRANSIENT_ERROR_LINE = /\A(?:! |(?:[A-Za-z]:)?[^\s:][^:]*\.\w+:\d+: )#{TRANSIENT_ERRORS.source.delete_prefix('\A')}/n

  MAX_BIB_RUNS = 2
  # TeX error context ("l.12 ...") and the trace header echo document text, which
  # can contain rerun phrases without TeX asking for a rerun.
  ECHOED_SOURCE_LINE = /\A(?:l\.\d+ |\(cd )/
  # Files whose content shifts with pagination but that never appear in *.aux
  # itself, so an aux-only comparison would miss a change in them.
  SIDE_STATE_EXTS = %w[toc lof lot out nav snm].freeze

  ProcessResultStatus = LaTeXUtils::ProcessResultStatus
  LABEL_HOOK = '\let\lit@orig@pw\protected@write' \
               '\long\def\protected@write#1#2#3{' \
               '\ifx#1\@auxout\typeout{LIT_LBL:\the\inputlineno:\detokenize{#3}}\fi' \
               '\lit@orig@pw{#1}{#2}{#3}}'

  BIBLATEX_HOOK = '\AtBeginDocument{\@ifpackageloaded{biblatex}{\AtEveryBibitem{\typeout{BIB_ENTRY: \thefield{entrykey}}}}{}}'

  # Lost glyphs become errors with their source line (see log_promoter.rb).
  LOST_CHARS_HOOK = '\ifdefined\AddToHook\AddToHook{begindocument/end}{\tracinglostchars=3 }\fi'
  # A \marginpar or float started inside a box (minipage, parbox, footnote,
  # tcolorbox, p-cell, another float's body) never reaches the output routine,
  # so LaTeX reports "Float(s) lost" only at the next \clearpage. LaTeX's own
  # check (\ifinner) misses a paragraph inside a box, so every box start
  # (\@arrayparboxrestore) marks its group and the float entry points log their
  # line when marked. Installed after the preamble, so class and package
  # redefinitions are wrapped rather than replaced; float.sty's [H] path is not
  # a float and is left alone. Silent unless a float starts inside a box.
  # See diagnostic_lost_floats.rb.
  FLOAT_BOX_HOOK = '\def\leeni@fltinstall{' \
                   '\let\leeni@apbr\@arrayparboxrestore' \
                   '\def\@arrayparboxrestore{\def\leeni@inbox{}\leeni@apbr}' \
                   '\protected\def\leeni@flt##1{\ifdefined\leeni@inbox\ifinner\else' \
                   '\typeout{LEENI_FLOAT_IN_BOX:\the\inputlineno:##1}\fi\fi}' \
                   '\ifdefined\@float@Hx\let\leeni@xf\@float@Hx\def\@float@Hx##1{\leeni@flt{##1}\leeni@xf{##1}}' \
                   '\else\let\leeni@xf\@xfloat\def\@xfloat##1{\leeni@flt{##1}\leeni@xf{##1}}\fi' \
                   '\let\leeni@mp\marginpar\def\marginpar{\leeni@flt{marginpar}\leeni@mp}}' \
                   '\ifdefined\AddToHook\AddToHook{begindocument/end}{\leeni@fltinstall}\fi'

  # Untagged builds (the default; --tag-on keeps the document's): tagging=off
  # after the document's \DocumentMetadata keys, and without LaTeX's math
  # tagging for unicode-math, which puts LuaTeX's \Ustack in \frac (breaking
  # XeLaTeX) even with tagging off. relatex's build injects the same text.
  TAG_OFF_HOOK = '\makeatletter\ifdefined\DocumentMetadata\ifdefined\NewCommandCopy' \
                 '\NewCommandCopy\leeni@DocumentMetadata\DocumentMetadata' \
                 '\RenewDocumentCommand\DocumentMetadata{m}{\leeni@DocumentMetadata{#1,tagging=off}' \
                 '\@ifpackageloaded{latex-lab-testphase-math}' \
                 '{\RemoveFromHook{package/unicode-math/after}[latex-lab-testphase-math]}{}}' \
                 '\fi\fi\makeatother'

  RUNTIME_HOOK = "\\makeatletter#{LABEL_HOOK}#{BIBLATEX_HOOK}#{LOST_CHARS_HOOK}#{FLOAT_BOX_HOOK}\\makeatother".freeze

  def initialize(target, options)
    @options = options.dup
    @bdir = File.expand_path(File.dirname(target))
    @target_base = File.basename(target)
    @bfilename = File.basename(@target_base, '.*')
    @filename = "#{@bfilename}.tex"
    @orig_stdout = $stdout
    @engine_name = LaTeXUtils.normalize_engine(@options[:engine] || @options[:config_engine] || 'xelatex')
    @junk_dir = resolve_junk_dir
    @pdferr = "#{@junk_dir}/err_#{@engine_name}"
    @biberrbase = 'err_bib'
    @biberr = "#{@junk_dir}/#{@biberrbase}"
    @bib_manager = LaTeXBibManager.new(self)
    @diagnostics = LeeniDiagnosticEngine.for_builder(self)
  end

  def junk_dir
    @junk_dir ||= resolve_junk_dir
  end

  def resolve_junk_dir
    opts = @options || {}
    LeeniBuildWorkspace.resolve(@bdir, opts[:junk_dir] || opts[:config_junk_dir])
  end

  def interactive_tty?
    $stdout.tty? && ENV['TERM'] != 'dumb' && !@options[:emacs] && !@options[:trace] &&
      !@options[:score] && !@options[:raw] && !llm_mode? && !json_mode?
  end

  def run!
    build_dir = File.expand_path(@bdir)
    quiet = @options[:score] || @options[:bib_missing] || json_mode? || llm_mode?
    puts "      cd #{build_dir}" if !quiet && build_dir != File.expand_path('.') && (!interactive_tty? || @options[:verbose])
    Dir.chdir(build_dir) { run_in_current_directory! }
  end

  def run_in_current_directory!
    return run_listing_missing_bib_keys { compile_target } if @options[:bib_missing]
    return compile_target unless @options[:score]

    @orig_stdout = $stdout
    $stdout = File.open(File::NULL, 'w')
    compile_target
  ensure
    if @options[:score]
      begin
        $stdout.close
      rescue StandardError
        nil
      end
      $stdout = @orig_stdout
    end
  end

  private

  def compile_target
    unless File.exist?(@filename)
      msg = "Error: File '#{@filename}' not found."
      json_mode? ? emit_json_preflight_failure(msg, category: :missing_file) : warn(msg)
      return false
    end

    if @options[:deps]
      export_dependencies
      return true
    end

    with_lock { execute_compile_pipeline } == true
  end

  def execute_compile_pipeline
    @relatex_outcome = nil
    setup_environment
    deep_clean if @options[:clean]
    paper_cleanup
    record_build_start
    @relatex_outcome = @build_result = run_build_steps
    report_preview_failure
    @build_result != 'failed'
  rescue LatexBuildRuntime::BuildFailed
    @build_result = 'failed'
    false
  ensure
    LaTeXIndicator.stop(clear: true, enabled: interactive_tty?)
    finish_relatex_synctex(@relatex_outcome || @build_result)
    record_build_finish if @build_started
  end

  # Returns ok, up_to_date or failed; project.json keeps the answer.
  def run_build_steps
    if targets_up_to_date?
      @up_to_date = true
      handle_cached_up_to_date_build
      return 'up_to_date'
    end

    start_relatex_synctex
    snapshot_build_inputs!
    FileUtils.rm_f(File.join(@junk_dir, '.build_state.json'))
    clean_pass_logs
    junk_dir_create
    total_t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC) if @options[:time]

    unless run_convergence_loop_with_recovery
      sync_bbl_to_root if @options[:trace] && !@options[:no_export]
      LaTeXIndicator.stop(clear: true, enabled: interactive_tty?)
      report_bibliography_failure(bib_manager.bib_fatal_detail.to_s) if bib_fatal?
      return 'failed'
    end

    interactive_tty? ? LaTeXIndicator.stop(clear: true) : (puts('') unless @options[:compile])
    finalize_build_outputs(total_t0)
    'ok'
  rescue LatexBuildRuntime::BuildFailed
    'failed'
  end

  def handle_cached_up_to_date_build
    return report_bib_missing if @options[:bib_missing]

    if @options[:vscode_lw]
      puts "Output written on #{File.join(@junk_dir, "#{@bfilename}.pdf")} (1 page)."
      return analyze_output
    end
    return analyze_output if json_mode?

    puts "      #{Rainbow("All targets (#{@bfilename}.pdf) are up-to-date.").green} (Use 'l -f' to force rebuild)" unless compile_mode?
    cached_diagnostics_wanted? ? analyze_output : backfill_diagnostics_snapshot_if_missing!
  end

  def clean_pass_logs
    FileUtils.rm_f([@log, @loga, @biberr, @pdferr] + pass_log_files)
  end

  def finalize_build_outputs(total_t0)
    junk_pdf = File.join(@junk_dir, "#{@bfilename}.pdf")
    junk_bbl = File.join(@junk_dir, "#{@bfilename}.bbl")
    junk_synctex = File.join(@junk_dir, "#{@bfilename}.synctex.gz")

    unless @options[:no_export]
      update_target_file(junk_synctex, "#{@bfilename}.synctex.gz")
      update_target_file(junk_bbl, "#{@bfilename}.bbl") if LaTeXUtils.bbl_has_entries?(junk_bbl)
      update_target_file(junk_pdf, "#{@bfilename}.pdf", update_on_diff: @options[:update_on_diff])
    end

    if @options[:time] && !json_mode? && !llm_mode?
      total_t1 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      printf("Total Build Time: %s seconds\n", Rainbow(format('%.2f', total_t1 - total_t0)).green.bright)
    end

    puts "Output written on #{junk_pdf} (1 page)." if @options[:vscode_lw]

    analyze_output
    save_build_state!
  end

  # Re-reporting from cached log keeps cache fast and verbose flags honest.
  def diagnostics_requested?
    @options[:all] || @options[:explain] || @options[:verbose] || @options[:emacs] || @options[:compile] || @options[:final]
  end

  # The PDF a build delivers: the working-tree copy, or with --no-export the build directory's.
  def delivered_pdf
    @options[:no_export] ? File.join(@junk_dir, "#{@bfilename}.pdf") : "#{@bfilename}.pdf"
  end

  # What a caller (--json) needs to reuse the build: the engine that ran, the build directory,
  # the LaTeX passes run now (0 when up to date; draft_passes of them wrote no PDF) and
  # whether the passes converged.
  def build_report
    report = { engine: @engine_name, build_dir: @junk_dir && File.expand_path(@junk_dir), passes: @latex_passes.to_i,
               up_to_date: @up_to_date == true, converged: @cacheable_build != false }
    report[:draft_passes] = @draft_passes if @draft_passes.to_i.positive?
    report[:recovery] = @recovery_case if @recovery_case
    report
  end

  def targets_up_to_date?
    return false if cache_bypassed?

    target_pdf = delivered_pdf
    return false unless File.exist?(target_pdf) && File.size(target_pdf).positive?

    state_file = File.join(@junk_dir, '.build_state.json')
    return false unless File.exist?(state_file)

    state = read_target_build_state(state_file)
    return false unless valid_build_state?(state)

    sources_unchanged?(state, state_file)
  end

  def cache_bypassed?
    %i[clean single_pass force score werror raw].any? { |k| @options[k] } || @options[:bib] == true
  end

  def valid_build_state?(state)
    return false unless state.is_a?(Hash) && state['target'] == "#{@bfilename}.pdf"
    return false unless state['signature'] == build_signature
    return false if @options[:index] == true && index_stale?(state)

    !bibliography_inputs_stale?
  end

  def sources_unchanged?(state, state_file)
    sources = state['sources']
    return false unless sources.is_a?(Hash) && !sources.empty?

    build_time = state['saved_at'] || File.mtime(state_file).to_i
    saved_at_ns = state['saved_at_ns']
    root_files = Dir['*.tex'].select { |f| File.file?(f) } + discover_bib_files
    return false if root_files.any? do |f|
      File.mtime(f).to_i > build_time && (!sources[f] || !source_file_unchanged?(f, sources[f], saved_at_ns))
    end

    sources.all? { |path, meta| source_file_unchanged?(path, meta, saved_at_ns) }
  end

  def log_activity_start(label, message, suffix: '', first: false)
    return if @options[:compile] && !interactive_tty?

    if interactive_tty?
      LaTeXIndicator.start(message)
    else
      prefix = first ? '      ' : ', '
      print "#{prefix}#{Rainbow(label).bright}#{suffix}"
      $stdout.flush
    end
  end

  def log_pass_start(engine, pass, first: false, draft: false)
    label = draft ? "#{pass}, draft" : pass.to_s
    log_activity_start(engine, "Building #{@bfilename}.pdf (#{engine} pass #{label})...", suffix: " (#{label})", first: first)
  end

  def log_bib_start(tool, first: false) = log_activity_start(tool, "Running #{tool} on #{@bfilename}...", first: first)

  # The first run is decided by needs_bib_pass?; a repeat only when the last run
  # is provably out of date, so ordinary post-bib "may have changed" warnings
  # cannot trigger it.
  def bib_run_wanted?(bib_tool, bib_runs, pass, curr_aux)
    return false unless bib_tool && bib_runs < MAX_BIB_RUNS
    return needs_bib_pass?(bib_tool, "#{@pdferr}_#{pass}", curr_aux) if bib_runs.zero?

    bib_manager.bib_stale_since_last_run?(bib_tool, curr_aux)
  end

  def check_and_run_bib_pass(bib_tool, bib_runs, pass, curr_aux)
    return [true, false] unless bib_run_wanted?(bib_tool, bib_runs, pass, curr_aux)

    log_bib_start(bib_tool, first: false)
    [run_bib_pass(bib_tool, curr_aux), true]
  end

  # A bib run only helps if another LaTeX pass can follow it, so at the pass cap
  # it is skipped (honouring -n 1) and the build is left uncacheable instead.
  def handle_convergence_bib_step(bib_runs, pass, curr_aux, can_follow)
    bib_tool = detect_bib_tool(curr_aux)
    unless can_follow
      @cacheable_build = false if bib_run_wanted?(bib_tool, bib_runs, pass, curr_aux)
      return [true, false]
    end

    _bib_ok, bib_ran_now = check_and_run_bib_pass(bib_tool, bib_runs, pass, curr_aux)
    return [false, false] if bib_fatal?

    [true, bib_ran_now]
  end

  # Exit check: a bibliography that ran but is still out of date (late-appearing
  # keys, changed .bcf, or biber still asking for a rerun) must not be cached.
  def bib_unsatisfied_at_exit?(bib_runs, pass, curr_aux)
    bib_tool = detect_bib_tool(curr_aux)
    return false unless bib_tool && bib_runs.positive?
    return true if bib_manager.bib_stale_since_last_run?(bib_tool, curr_aux)

    LaTeXUtils.safe_read("#{@pdferr}_#{pass}").match?(/Please \(re\)run Biber/i)
  end

  # A .bbl written by biber for biblatex (as opposed to BibTeX output).
  def biblatex_bbl?(path)
    LaTeXUtils.biblatex_bbl?(path)
  end

  # Digest of the pagination-dependent side files; true when it differs from the
  # previous call (the first call after loop start only records the baseline).
  def side_state_changed?
    files = SIDE_STATE_EXTS.flat_map { |ext| LaTeXUtils.glob_under(@junk_dir, "**/*.#{ext}") }.sort
    digest = Digest::SHA256.hexdigest(files.map { |f| "#{f}\0#{LaTeXUtils.safe_read(f)}" }.join("\0"))
    changed = !@side_state.nil? && digest != @side_state
    @side_state = digest
    changed
  end

  # True when the compilation state (aux plus pagination side files) has returned
  # to an earlier value other than the one just before it: more passes would only
  # repeat the cycle. History is cleared whenever a bib or index run changes the
  # inputs, since the same aux then no longer implies the same next pass.
  def aux_cycle?(seen, aux)
    digest = Digest::SHA256.hexdigest("#{aux}\0#{@side_state}")
    cycle = seen.include?(digest) && seen.last != digest
    seen << digest
    cycle
  end

  # Appends a LaTeX-style warning to the final pass log so the normal
  # diagnostics path shows it and --werror / JSON output count it.
  def report_unconverged(pass, cycling)
    @cacheable_build = false
    why = cycling ? 'the auxiliary files keep cycling between states' : "a rerun is still requested after #{pass} passes"
    msg = "\nLaTeX Warning: leeni: build did not converge; #{why}. " \
          "References or page numbers may be stale (raise -n/--passes, max #{LaTeXUtils::MAX_PASSES}).\n"
    File.open("#{@pdferr}_#{pass}", 'ab') { |f| f.write(msg) }
  end

  def run_convergence_loop
    max_passes = init_convergence_state
    pass = 0
    bib_runs = 0
    curr_aux = unconverged = nil
    aux_before = compute_aux_hash
    side_state_changed?
    seen_aux = [Digest::SHA256.hexdigest("#{aux_before}\0#{@side_state}")]

    loop do
      pass += 1
      passed, pass = run_deferrable_pass(pass, max_passes)
      return false unless passed
      break if @options[:single_pass]

      curr_aux = compute_aux_hash
      status_ok, bib_ran_now = handle_convergence_bib_step(bib_runs, pass, curr_aux, pass < max_passes)
      return abandon_after_draft(pass) unless status_ok

      if bib_ran_now
        bib_runs, aux_before = advance_after_bib(bib_runs, curr_aux, seen_aux)
        next
      end

      rerun, unconverged = evaluate_convergence_step(pass, max_passes, aux_before, curr_aux, seen_aux)
      aux_before = curr_aux
      break if unconverged || !rerun
    end
    finish_convergence(pass, bib_runs, curr_aux, unconverged)
  end

  def init_convergence_state
    @cacheable_build = true
    @draft_reasons_used = []
    @last_pass_draft = false
    @side_state = nil
    @options[:passes] || LaTeXUtils::DEFAULT_PASSES
  end

  def advance_after_bib(bib_runs, curr_aux, seen_aux)
    side_state_changed?
    seen_aux.clear
    [bib_runs + 1, curr_aux]
  end

  def evaluate_convergence_step(pass, max_passes, aux_before, curr_aux, seen_aux)
    index_ran = check_and_run_index_pass
    rerun = needs_latex_rerun?("#{@pdferr}_#{pass}", aux_before, curr_aux, side_changed: side_state_changed?) || index_ran
    seen_aux.clear if index_ran
    cycling = aux_cycle?(seen_aux, curr_aux)
    unconverged = rerun && (pass >= max_passes || cycling) ? { cycling: cycling } : nil
    [rerun, unconverged]
  end

  # The last pass must write the PDF: a draft that ended the loop gets a regular pass.
  def finish_convergence(pass, bib_runs, curr_aux, unconverged)
    last = regular_pass_after_draft(pass)
    return false unless last

    curr_aux = compute_aux_hash if last != pass
    report_unconverged(last, unconverged[:cycling]) if unconverged
    @cacheable_build = false if !@options[:single_pass] && bib_unsatisfied_at_exit?(bib_runs, last, curr_aux)
    true
  end

  def bib_files_newer_than_bbl? = bib_manager.bib_files_newer_than_bbl?

  def extract_fls_dependencies(fls_path)
    return [] unless File.exist?(fls_path)

    LeeniDocumentSources.new(fls_path, junk_dir: @junk_dir).project_files
  end

  def snapshot_build_inputs!
    @build_start_time = Time.now
    @input_snapshots = {}
    files = [@filename] + Dir['*.tex'].select { |f| File.file?(f) } + discover_bib_files
    fls_file = File.join(@junk_dir, "#{@bfilename}.fls")
    files.concat(extract_fls_dependencies(fls_file) + external_fls_dependencies(fls_file)) if File.exist?(fls_file)
    files.uniq.each do |f|
      next unless File.file?(f)

      @input_snapshots[f] = { mtime: File.mtime(f).to_f, sha: begin
        Digest::SHA256.file(f).hexdigest
      rescue StandardError
        nil
      end }
    end
    state = begin
      JSON.parse(File.read(File.join(@junk_dir, '.build_state.json')))
    rescue StandardError
      nil
    end
    return unless state.is_a?(Hash)

    bib_manager.last_bib_citations ||= state['citations'] if state['citations'].is_a?(Array)
    bib_manager.last_bib_sources ||= state['sources'] if state['sources'].is_a?(Hash)
    bib_manager.last_bcf_sha ||= state['bcf_sha'] if state['bcf_sha']
  end

  def save_build_state!
    return if @cacheable_build == false

    pdf_file = File.join(@junk_dir, "#{@bfilename}.pdf")
    return unless File.exist?(pdf_file) && File.size(pdf_file).positive?

    deps = collect_active_dependencies
    sources, tainted = inspect_source_snapshots(deps)

    if tainted
      FileUtils.rm_f(File.join(@junk_dir, '.build_state.json'))
      unless @options[:score] || json_mode? || llm_mode?
        puts "      #{Rainbow('Note: Source files modified during compilation; re-run required.').yellow}"
      end
      return
    end

    now = Time.now
    state = {
      'target' => "#{@bfilename}.pdf",
      'engine' => @engine_name,
      'signature' => build_signature,
      'saved_at' => now.to_i,
      'saved_at_ns' => time_ns(now),
      'sources' => sources,
      'citations' => current_citation_keys
    }
    bcf_file = File.join(@junk_dir, "#{@bfilename}.bcf")
    state['bcf_sha'] = Digest::SHA256.file(bcf_file).hexdigest if File.file?(bcf_file)
    idx_file = File.join(@junk_dir, "#{@bfilename}.idx")
    state['idx_sha'] = Digest::SHA256.file(idx_file).hexdigest if File.file?(idx_file)

    state_file = File.join(@junk_dir, '.build_state.json')
    existing = read_raw_build_state(state_file)
    targets = existing.is_a?(Hash) && existing['targets'].is_a?(Hash) ? existing['targets'].dup : {}
    targets["#{@bfilename}.pdf"] = state
    combined = state.merge('targets' => targets)

    LeeniPlatform.atomic_write(state_file, JSON.generate(combined))
  rescue StandardError => e
    warn "Warning: Could not save build state: #{e.message}" if @options[:verbose]
  end

  def collect_active_dependencies
    fls_path = File.join(@junk_dir, "#{@bfilename}.fls")
    deps = extract_fls_dependencies(fls_path) + external_fls_dependencies(fls_path)
    deps << @filename if File.exist?(@filename)
    discover_bib_files.each { |b| deps << b }
    deps.uniq
  end

  def inspect_source_snapshots(deps)
    tainted = false
    sources = {}
    deps.each do |dep|
      next unless File.file?(dep)

      current_sha = Digest::SHA256.file(dep).hexdigest
      current_mtime = File.mtime(dep).to_f

      if @input_snapshots && @input_snapshots[dep]
        snap = @input_snapshots[dep]
        tainted = true if snap[:sha] && snap[:sha] != current_sha
      elsif @build_start_time && current_mtime >= @build_start_time.to_f
        tainted = true
      end

      stat = File.stat(dep)
      sources[dep] = { 'mtime' => stat.mtime.to_i, 'mtime_ns' => stat_mtime_ns(stat), 'size' => stat.size, 'sha' => current_sha }
    end
    [sources, tainted]
  end

  def build_signature
    env_source = @options[:no_env] ? LaTeXUtils.sanitized_latex_env(ENV.to_h) : ENV
    values = CACHE_ENV_KEYS.to_h { |key| [key, env_source[key].to_s] }
    payload = {
      engine: @engine_name,
      bib: @options[:bib],
      bib_dirs: Array(@options[:bib_dirs]),
      index: @options[:index] == true,
      passes: @options[:passes],
      single_pass: @options[:single_pass] == true,
      no_env: @options[:no_env] == true,
      no_export: @options[:no_export] == true,
      relatex_synctex: @options[:relatex_synctex] == true,
      revtex4: @options[:revtex4],
      tagging: @options[:tagging] == true,
      environment: values
    }
    Digest::SHA256.hexdigest(JSON.generate(payload))
  end

  def bib_globs = bib_manager.bib_globs
  def bib_files_on_disk = bib_manager.bib_files_on_disk

  def export_dependencies
    deps = []
    state_file = File.join(@junk_dir, '.build_state.json')
    if File.exist?(state_file)
      state = begin
        JSON.parse(File.read(state_file))
      rescue StandardError
        nil
      end
      deps = state['sources'].keys if state.is_a?(Hash) && state['sources'].is_a?(Hash)
    end

    fls_file = File.join(@junk_dir, "#{@bfilename}.fls")
    deps = extract_fls_dependencies(fls_file) + external_fls_dependencies(fls_file) if deps.empty? && File.exist?(fls_file)

    if deps.empty?
      with_lock do
        setup_environment
        junk_dir_create
        run_latex_pass('_1')
        deps = extract_fls_dependencies(fls_file) + external_fls_dependencies(fls_file)
      end
    end

    deps << @filename if File.exist?(@filename)
    bib_files_on_disk.each { |b| deps << b }
    deps.uniq!
    deps.sort!

    puts "#{@bfilename}.pdf: #{deps.join(' ')}"
  end

  def bib_manager
    @bib_manager ||= LaTeXBibManager.new(self)
  end

  def bib_fatal? = bib_manager.bib_fatal
  def detect_bib_tool(aux_contents = nil) = bib_manager.detect_bib_tool(aux_contents)
  def discover_bib_files(aux_contents = nil) = bib_manager.discover_bib_files(aux_contents)
  def run_bib_pass(tool, aux_contents = nil) = bib_manager.run_bib_pass(tool, aux_contents)

  def compute_aux_hash = bib_manager.compute_aux_hash

  def current_citation_keys(aux_contents = nil) = bib_manager.current_citation_keys(aux_contents)
  def needs_bib_pass?(tool, loga, aux_contents = nil) = bib_manager.needs_bib_pass?(tool, loga, aux_contents)
  def collect_bib_candidates(bibdata_str, files) = bib_manager.collect_bib_candidates(bibdata_str, files)
  def extract_aux_bib_files(aux_contents = nil) = bib_manager.extract_aux_bib_files(aux_contents)

  # Runs pass PASS; when its only errors are ones the next pass resolves
  # (transient_pass_failure?), runs that next pass in its place. Returns
  # [success, number of the last pass run].
  def run_deferrable_pass(pass, max_passes)
    @may_defer = pass < max_passes && !@options[:single_pass]
    passed = run_convergence_pass(pass, max_passes, first: pass == 1)
    @may_defer = false
    return [passed, pass] if passed || !@transient_deferred

    @transient_deferred = false
    [run_convergence_pass(pass + 1, max_passes, first: false), pass + 1]
  end

  # Called with a failed pass's log before its errors are reported; true
  # defers them to the next pass of the convergence loop.
  def transient_pass_failure?(pass_log)
    return false if @transient_retried || !@may_defer

    errors = LaTeXUtils.safe_read(pass_log).scan(TEX_ERROR_LINE).flatten
    @transient_deferred = @transient_retried = errors.any? && errors.all? { |error| error.match?(TRANSIENT_ERRORS) }
  end

  def needs_latex_rerun?(loga, prev_aux_hash = nil, curr_aux_hash = nil, side_changed: false)
    return true if side_changed

    curr_aux_hash ||= compute_aux_hash
    return true if prev_aux_hash && !prev_aux_hash.empty? && curr_aux_hash != prev_aux_hash
    return true if prev_aux_hash && prev_aux_hash.empty? && aux_has_cross_references?(curr_aux_hash)

    log_content = LaTeXUtils.safe_read(loga)
    latex_rerun_requested?(log_content)
  end

  def latex_rerun_requested?(log_content)
    filtered = log_content.gsub(/Package biblatex Warning: Please \(re\)run Biber.*?and rerun LaTeX afterwards\./m, '')
    filtered = filtered.lines.grep_v(ECHOED_SOURCE_LINE).join
    LATEX_RERUN_PATTERNS.any? { |pat| filtered =~ pat }
  end

  def aux_has_cross_references?(aux_hash)
    aux_hash.match?(/\\(?:newlabel|citation|@writefile)/)
  end

  def check_source_braces
    if File.file?(@filename)
      errs = LaTeXBraceChecker.check_file(@filename)
      return errs unless errs.empty?
    end

    candidates = collect_brace_check_candidates
    candidates.each do |f|
      errs = LaTeXBraceChecker.check_file(f)
      return errs unless errs.empty?
    end

    []
  rescue StandardError => e
    warn "Warning: Brace check failed: #{e.message}" if @options[:verbose]
    []
  end

  def collect_brace_check_candidates
    candidates = document_sources&.tex_files || []
    patterns = @options[:exclude_source_tex] || LaTeXUtils::DEFAULT_EXCLUDE_SOURCE_PATTERNS
    candidates.uniq.reject do |f|
      f == @filename || patterns.any? { |pat| File.fnmatch?(pat, f, File::FNM_CASEFOLD | File::FNM_EXTGLOB) }
    end
  end

  def update_target_file(src, dst, update_on_diff: false)
    return unless File.exist?(src)

    if update_on_diff && File.exist?(dst) && dst.end_with?('.pdf') && LaTeXUtils.command_available?('pdftotext') && pdf_text_unchanged?(
      src, dst
    )
      return
    end

    atomic_copy(src, dst)
    puts "  Updated target: #{dst}" if update_on_diff && !json_mode? && !llm_mode?
  end

  # The exit status used to be discarded and only the captured output compared,
  # so two failure modes both looked like "no change": a figure-only document
  # has no text layer, making both extractions the empty string, and a
  # pdftotext failure returns the same error text for both. Either one kept the
  # previous PDF in place forever. update_on_diff can be enabled globally in
  # config, so this was not limited to an explicit -d.
  def pdf_text_unchanged?(src, dst)
    txt_src, status_src = trace_or_capture_pdftotext(src)
    txt_dst, status_dst = trace_or_capture_pdftotext(dst)
    return false unless status_src.success? && status_dst.success?

    if txt_src.strip.empty?
      puts "\n  #{Rainbow('No extractable text layer; comparing bytes instead.').yellow}" unless json_mode? || llm_mode?
      return FileUtils.identical?(src, dst)
    end
    return false unless txt_src == txt_dst

    unless json_mode? || llm_mode?
      puts "\n  #{Rainbow(' PDF text content unchanged (skipped target overwrite) ').color(:white).bg(:magenta)}"
    end
    true
  end

  def trace_or_capture_pdftotext(path)
    cmd = ['pdftotext', '-layout', LeeniPlatform.safe_arg_path(path), '-']
    trace_command(ENV.to_h, cmd) if @options[:trace]
    out, status = Open3.capture2e(*cmd)
    trace_status(status) if @options[:trace]
    [out, status]
  end

  def atomic_copy(src, dst)
    LeeniPlatform.atomic_copy(src, dst)
  end

  public :capture_pass_output, :update_target_file, :compute_aux_hash,
         :detect_bib_tool, :discover_bib_files, :run_bib_pass,
         :current_citation_keys, :needs_bib_pass?, :bib_files_newer_than_bbl?,
         :bib_files_on_disk, :bib_globs, :bib_fatal?
end
