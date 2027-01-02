# frozen_string_literal: true

# ==============================================================================
# lib/leeni/relatex_synctex.rb
#
# Opt-in word-level SyncTeX from relatex (lualatex only). While leeni builds,
# a detached `relatex synctex` builds the same document with the same pinned
# date (SOURCE_DATE_EPOCH + FORCE_SOURCE_DATE); once leeni's PDF lands in the
# working tree, relatex replaces NAME.synctex.gz only if its own PDF is
# byte-identical. The process outlives leeni; its pid file and log sit in the
# project's build directory, and the next build stops it before starting.
#
# With xelatex_preview (--xelatex-preview) leeni's own passes run XeLaTeX, whose
# SyncTeX names the right files at once, and relatex runs with --replace-pdf:
# it installs its LuaLaTeX PDF with its word-level SyncTeX in place of
# XeLaTeX's pair, only while the PDF is still the one it waited for.
# ==============================================================================

require 'fileutils'

module LeeniRelatexSynctex
  PID_FILE = 'relatex_synctex.pid'
  LOG_FILE = 'relatex_synctex.log'
  COMMAND = 'relatex'
  # Builds that are not a plain export of NAME.pdf into the working tree.
  EXCLUDING_OPTIONS = %i[no_export score bib_missing deps zip zip_alone verify sandbox arxiv make_indep meta_only
                         bib_extract bib_fix figs_archive_unused gitignore_init dry_run].freeze
  STATUS_TAIL_LINES = 5
  # The engine relatex builds with, and the one a preview's passes run instead.
  RELATEX_ENGINE = 'lualatex'
  PREVIEW_ENGINE = 'xelatex'
  LOG_HEADER = 'leeni: '
  MODES = {
    true => 'mode: XeLaTeX preview; relatex replaces it with its LuaLaTeX PDF and word-level SyncTeX',
    false => 'mode: relatex installs its word-level SyncTeX if its PDF is byte-identical'
  }.freeze

  module_function

  def pid_path(junk_dir) = File.join(junk_dir, PID_FILE)
  def log_path(junk_dir) = File.join(junk_dir, LOG_FILE)

  # Not on Windows or OSes without /proc: the run is detached with nice and identified through /proc.
  def wanted?(options, engine)
    options[:relatex_synctex] == true && engine == RELATEX_ENGINE && !LeeniPlatform.windows? &&
      File.directory?('/proc') && EXCLUDING_OPTIONS.none? { |key| options[key] } && LaTeXUtils.command_available?(COMMAND)
  end

  # A preview: leeni's passes run XeLaTeX and relatex replaces their PDF.
  # Not for a tagged build: XeLaTeX cannot tag unicode-math's math.
  def preview?(options, engine)
    options[:xelatex_preview] == true && options[:tagging] != true && wanted?(options, engine)
  end

  # Raised by a failed pass of a preview, with that pass's log as its message:
  # the build goes on with LuaLaTeX.
  class PreviewFailed < StandardError; end

  # Where the failed XeLaTeX pass's log is kept for the report at the end.
  PREVIEW_FAILURE_LOG = 'err_xelatex_preview'

  # Pins one build time for leeni's passes and relatex unless the caller already did.
  def date_environment(env = ENV)
    return {} unless env['SOURCE_DATE_EPOCH'].to_s.empty?

    { 'SOURCE_DATE_EPOCH' => Time.now.to_i.to_s, 'FORCE_SOURCE_DATE' => '1' }
  end

  # The log's first line is the command, so --synctex-status can tell the mode.
  def spawn(env, junk_dir, main_file, replace_pdf: false, tag_off: true)
    pdf = "#{File.basename(main_file, '.*')}.pdf"
    log = log_path(junk_dir)
    raise Errno::ELOOP, "Refusing to write relatex log through symlink: #{log}" if File.symlink?(log)

    command = ['nice', '-n', '19', COMMAND, 'synctex', '.', '--main', LeeniPlatform.safe_arg_path(main_file),
               '--for', LeeniPlatform.safe_arg_path(pdf)]
    command << '--replace-pdf' if replace_pdf
    command << '--tag-off' if tag_off
    File.binwrite(log, "#{LOG_HEADER}#{command.join(' ')}\n")
    pid = Process.spawn(env, *command, in: File::NULL, out: [log, 'a'], err: %i[child out],
                                       pgroup: true)
    Process.detach(pid)
    record(junk_dir, pid)
  rescue SystemCallError => e
    warn "leeni: could not start relatex synctex: #{e.message}"
    nil
  end

  def record(junk_dir, pid)
    LeeniPlatform.atomic_write(pid_path(junk_dir), "#{pid}\n")
    pid
  rescue SystemCallError
    pid
  end

  # Signals only a process that is still a relatex (pids get reused), and its
  # whole process group, which it leads. PID, when known, outranks the pid file.
  def stop(junk_dir, pid = nil)
    file = pid_path(junk_dir)
    pid ||= File.read(file).to_i if File.file?(file)
    FileUtils.rm_f(file)
    return false unless pid&.positive? && relatex_process?(pid)

    target = signal_target(pid)
    return true unless target

    Process.kill('TERM', target)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2.0
    sleep 0.05 while relatex_process?(pid) && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
    Process.kill('KILL', target) if relatex_process?(pid)
    true
  rescue Errno::ESRCH, Errno::EPERM
    false
  end

  def signal_target(pid)
    Process.getpgid(pid) == pid ? -pid : pid
  rescue Errno::ESRCH
    nil
  end

  def relatex_process?(pid)
    args = File.binread("/proc/#{pid}/cmdline").split("\0")
    args.any? { |arg| File.basename(arg) == COMMAND } && args.include?('synctex')
  rescue SystemCallError
    false
  end

  def running?(junk_dir)
    file = pid_path(junk_dir)
    File.file?(file) && relatex_process?(File.read(file).to_i)
  end

  def status_lines(junk_dir)
    log = log_path(junk_dir)
    state = running?(junk_dir) ? 'running' : 'not running'
    lines = ["relatex SyncTeX: #{state} (log: #{log})"]
    return lines + ['  no relatex SyncTeX run recorded for this project'] unless File.file?(log)

    log_lines = File.readlines(log, chomp: true)
    lines << "  #{MODES.fetch(replacing?(log_lines.first))}"
    lines + log_lines.last(STATUS_TAIL_LINES).map { |line| "  #{line}" }
  end

  def replacing?(header) = header.to_s.start_with?(LOG_HEADER) && header.split.include?('--replace-pdf')

  # LatexBuilder hooks around the build.
  module Hooks
    # Called once a rebuild is certain: stop the previous run's relatex, pin the
    # date for this build's passes, and start the new one beside them. A preview
    # pins no date: nothing is compared byte for byte, and with FORCE_SOURCE_DATE
    # XeTeX dates \today in UTC where LuaTeX uses local time (the evening's
    # preview would say tomorrow until relatex's PDF replaced it).
    def start_relatex_synctex
      LeeniRelatexSynctex.stop(@junk_dir)
      engine = @relatex_document_engine || @engine_name
      return unless LeeniRelatexSynctex.wanted?(@options, engine)

      preview = !@preview_abandoned && LeeniRelatexSynctex.preview?(@options, engine)
      @relatex_env = preview ? {} : LeeniRelatexSynctex.date_environment
      tag_off = @options[:tagging] != true
      @relatex_pid = LeeniRelatexSynctex.spawn(pass_environment, @junk_dir, @filename, replace_pdf: preview, tag_off:)
    end

    # Clears the previous handle after a workspace clean killed it, then spawns a fresh run.
    def restart_relatex_synctex
      @relatex_pid = nil
      start_relatex_synctex
    end

    # The engine leeni's passes run: XeLaTeX for a preview of a lualatex document
    # whose PDF relatex replaces; the document's engine otherwise.
    def preview_engine(engine)
      @relatex_document_engine = engine
      !@preview_abandoned && LeeniRelatexSynctex.preview?(@options, engine) ? PREVIEW_ENGINE : engine
    end

    def previewing? = !@relatex_document_engine.nil? && @engine_name != @relatex_document_engine

    # The preview's XeLaTeX pass failed: keep its log, stop its relatex, rerun
    # the passes with the document's own engine, and run relatex in its
    # SyncTeX-only mode. The build directory stays: a leftover file LuaLaTeX
    # cannot read is a cache failure, which the ordinary recovery cleans.
    def abandon_preview(pass_log)
      @preview_failure_log = File.join(@junk_dir, PREVIEW_FAILURE_LOG)
      FileUtils.cp(pass_log, @preview_failure_log)
      LeeniRelatexSynctex.stop(@junk_dir, @relatex_pid)
      @relatex_pid = nil
      @preview_abandoned = true
      @engine_name = @relatex_document_engine
      unless LaTeXUtils.command_available?(@engine_name)
        msg = "Error: Required LaTeX engine '#{@engine_name}' not found in PATH."
        json_mode? ? diagnostics.emit_json_preflight_failure(msg, category: :missing_program) : warn(msg)
        raise LatexBuildRuntime::BuildFailed, msg
      end
      @pdferr = "#{@junk_dir}/err_#{@engine_name}"
      relatex_note("XeLaTeX preview failed; rebuilding with #{@engine_name}.")
      start_relatex_synctex
    end

    # A build that did not deliver a PDF leaves relatex nothing to match.
    def finish_relatex_synctex(result)
      return unless @relatex_pid

      if result == 'ok' && LeeniRelatexSynctex.relatex_process?(@relatex_pid)
        # A cache recovery may have cleaned the build directory, pid file included.
        LeeniRelatexSynctex.record(@junk_dir, @relatex_pid)
        return announce_relatex_synctex
      end

      LeeniRelatexSynctex.stop(@junk_dir, @relatex_pid)
      @relatex_pid = nil
    end

    def announce_relatex_synctex
      return if compile_mode? || @options[:json] || @options[:llm] || @options[:score]

      log = LeeniRelatexSynctex.log_path(@junk_dir)
      preview = previewing? ? ', replaces the XeLaTeX preview' : ''
      puts "      #{Rainbow("relatex SyncTeX running in background#{preview} (log: #{log})").faint}"
    end

    # LuaLaTeX built what XeLaTeX could not. Its PDF stands, but the preview
    # needs a paper XeLaTeX compiles: the build fails with XeLaTeX's errors.
    def report_preview_failure
      return unless @build_result == 'ok' && @preview_failure_log

      relatex_note("#{@engine_name} compiles this paper but XeLaTeX cannot (the PDF is #{@engine_name}'s); " \
                   'fix the XeLaTeX errors below or drop --xelatex-preview.', level: :error)
      report_errors(@preview_failure_log)
    end

    # On stderr where stdout is machine-read (JSON, compile mode).
    def relatex_note(message, level: :note)
      LaTeXIndicator.stop(clear: true, enabled: interactive_tty?)
      return warn("leeni: #{level}: #{message}") if compile_mode? || @options[:json]

      puts(level == :error ? Rainbow(message).red.bright : Rainbow(message).yellow)
    end

    def relatex_date_environment = @relatex_env || {}
  end
end
