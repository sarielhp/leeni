# frozen_string_literal: true

# ==============================================================================
# lib/leeni/build_runtime.rb
#
# Runtime services for LatexBuilder: locking, workspace preparation, compiler
# process execution, timeouts, and individual LaTeX passes.
# ==============================================================================

require_relative 'tmp_space'
require_relative 'relatex_synctex'
require_relative 'draft_passes'
require_relative 'error_limit'

module LatexBuildRuntime
  # Raised when a build or diagnostics check fails, allowing run_build_steps
  # and execute_compile_pipeline to finalize project.json and return false
  # instead of bypassing cleanup via Kernel#exit.
  class BuildFailed < StandardError; end

  # SyncTeX goes out before the PDF in finalize_build_outputs: a relatex SyncTeX
  # run waits for the PDF, and its word-level file must not be overwritten after it.
  include LeeniRelatexSynctex::Hooks
  include LatexDraftPasses
  include LeeniErrorLimit::Hooks

  # A pass failed inside a .bbl older than the .bib files: the bibliography
  # predates the edit (often the fix for this very error), so it is dropped
  # and the build reruns once to let the bibliography tool regenerate it.
  class StaleBibliography < StandardError; end

  TRUNCATED_AUX_ERROR = /File ended while scanning use of \\(?:@newl@bel|@writefile|@@BOOKMARK|newlabel|bibcite|contentsline|abx@aux@\w+)\b.*/

  UNREGENERABLE_BBL_HINT = 'No .bib file for this bibliography was found, so leeni cannot regenerate this .bbl: ' \
                           'it is probably stale (left by another configuration or an older .bib) and the cause of ' \
                           'this error. Restore the .bib file, or replace the .bbl with one matching the document.'

  # biblatex refusing a BibTeX .bbl.
  # XeTeX on Windows once the PDF driver stops reading: "xelatex.exe: fwrite: Broken pipe".
  MAX_SEEDED_AUX = 16
  RACY_STAT_WINDOW_NS = 1_000_000_000
  UNSAFE_TEX_FILENAME = /[{}\\%"#\x00-\x1f]/
  # XeTeX on Windows once the PDF driver stops reading: "xelatex.exe: fwrite: Broken pipe".
  BROKEN_PIPE_EXIT = /^\S+: fwrite: Broken pipe\s*$/
  BBL_NOT_FROM_BIBLATEX = /File '[^']+\.bbl' not created by biblatex/

  STYLE_COPY_EXTS = %w[.sty .cls .clo .def .fd .cfg .bst .bbx .cbx .lbx .dbx .ldf .bib].freeze

  EXTERNAL_TRACKED_EXTS = %w[.tex .sty .cls .clo .def .fd .cfg .bbx .cbx .lbx .dbx .ldf .rtx .lua
                             .pdf .png .jpg .jpeg .eps .mps].freeze

  private

  def canonical_build_dir
    target_dir = @bdir ? File.expand_path(@bdir) : Dir.pwd
    File.realpath(target_dir)
  rescue StandardError
    target_dir
  end

  def path_hash
    @path_hash ||= Digest::SHA256.hexdigest(canonical_build_dir)[0..15]
  end

  # The lock directory name is predictable; LeeniTmp refuses a directory
  # another user could control, otherwise a malicious lock-file symlink could
  # redirect the truncating open performed by with_lock.
  def project_tmp_dir
    @project_tmp_dir ||= LeeniTmp.dir('locks')
  end

  def project_tmp_file(suffix)
    return File.join(project_tmp_dir, "#{path_hash}_#{suffix}") if suffix == 'build.lock'

    File.join(project_tmp_dir, "#{path_hash}_#{@bfilename}_#{suffix}")
  end

  def with_lock(&)
    return yield unless @options[:lock]

    wait_msg = if @options[:score] || json_mode? || llm_mode?
                 nil
               else
                 "      #{Rainbow("Another leeni process is running for #{@bfilename}. Waiting for it to finish...").yellow}"
               end
    LeeniBuildWorkspace.with_project_lock(@bdir, wait_message: wait_msg, target: @filename, &)
  end

  def setup_environment
    junk_dir_create

    @engine_name = preview_engine(resolve_engine)
    check_engine_available!(@engine_name)
    @latex_flags = %w[-interaction=nonstopmode -synctex=1 -no-mktex=tfm -recorder] +
                   ["-jobname=#{@bfilename}", "-output-directory=#{@junk_dir}", '-file-line-error']
    @pdferr = "#{@junk_dir}/err_#{@engine_name}"
    @biberr = "#{@junk_dir}/err_bib"
    @log = "#{@junk_dir}/log.txt"
    @loga = "#{@junk_dir}/log.txt.1"
  end

  def check_engine_available!(engine)
    return if LaTeXUtils.command_available?(engine)

    msg = "ERROR: #{engine} could not be found in PATH"
    json_mode? ? emit_json_preflight_failure(msg, category: :missing_engine) : warn(msg)
    raise BuildFailed, msg
  end

  def resolve_engine
    file_engine = LaTeXUtils.detect_engine_from_file(@filename)
    candidate_engine = @options[:engine] || ENV['PDFBINONLY'] || file_engine ||
                       @options[:config_engine] || ENV['PDFBIN'] || ENV['LATEX_ENGINE'] || 'xelatex'
    requested_engine = LaTeXUtils.normalize_engine(candidate_engine)
    pdflatex_reasons = LaTeXUtils.source_pdflatex_reasons(@filename)
    incompatible = %w[xelatex lualatex].include?(requested_engine) && !pdflatex_reasons.empty?
    return requested_engine unless incompatible

    explain_engine_fallback(requested_engine, pdflatex_reasons.join(' and '))
  end

  def explain_engine_fallback(requested_engine, reason)
    if @options[:engine_explicit]
      unless json_mode? || llm_mode?
        puts Rainbow(" -- Source uses #{reason}; #{requested_engine} may fail. Recommended: -e pdflatex").yellow
      end
      return requested_engine
    end

    puts Rainbow(" -- Source uses #{reason}; selecting pdflatex automatically.").cyan unless json_mode? || llm_mode?
    LaTeXUtils.compatible_engine(requested_engine, @filename)
  end

  # project.json bookkeeping around the pipeline body.
  def record_build_start
    @build_started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    @build_result = 'interrupted'
    LeeniProjectRecord.start!(@junk_dir, project: File.expand_path('.'), main_file: @filename, engine: @engine_name)
  end

  def record_build_finish
    duration = Process.clock_gettime(Process::CLOCK_MONOTONIC) - @build_started
    LeeniProjectRecord.finish!(@junk_dir, result: @build_result, passes: @latex_passes.to_i, duration: duration,
                                          recovered: @recovered == true)
  end

  def junk_dir_create
    dir = junk_dir
    if File.symlink?(dir) || LeeniBuildWorkspace.external_non_empty_foreign?(dir, '.')
      abort "leeni: refusing to use #{dir} as build directory (symlink or non-empty foreign directory)"
    end
    FileUtils.mkdir_p(dir, mode: 0o700)
    FileUtils.mkdir_p(File.join(dir, File.basename(dir)), mode: 0o700) unless LeeniPlatform.absolute_path?(dir)
    LeeniPlatform.atomic_write(File.join(dir, '.leeni_workspace'), LeeniBuildWorkspace.project_root)
    create_junk_subdirs(dir)
    mirror_project_subdirs_to_junk if @options && @options[:auto_mirror_subdirs] == true
    remove_stale_style_copies(dir)
  end

  def create_junk_subdirs(dir)
    target_subdirs = (@options && @options[:junk_subdirs]) || LaTeXUtils::DEFAULT_JUNK_SUBDIRS
    dir_abs = File.expand_path(dir)
    target_subdirs.each do |subdir|
      next if LeeniPlatform.absolute_path?(subdir) || subdir.to_s.split(%r{[/\\]}).include?('..')

      dest = File.expand_path(subdir, dir_abs)
      FileUtils.mkdir_p(dest, mode: 0o700) if LeeniPlatform.inside?(dest, dir_abs)
    end
  end

  # Older builds copied styles/, .bst and .bib files here for BibTeX. TeX
  # reads its output directory first, so those copies would shadow the
  # project's files; TeX never writes such files itself.
  def remove_stale_style_copies(dir)
    copies = LaTeXUtils.glob_under(File.join(dir, 'styles'), '**/*') + LaTeXUtils.glob_under(dir, '*.{bst,bib}')
    copies.each { |path| FileUtils.rm_f(path) if STYLE_COPY_EXTS.include?(File.extname(path).downcase) }
  end

  def mirror_project_subdirs_to_junk
    dir = junk_dir
    project_root = File.expand_path('.')
    workspace_abs = File.expand_path(dir)
    workspace_child = workspace_abs.delete_prefix(project_root + File::SEPARATOR).split(File::SEPARATOR).first
    Dir.glob('*/').each do |entry|
      clean_dir = entry.chomp('/')
      next if clean_dir == workspace_child || clean_dir.start_with?('junk', '.', 'backup')

      FileUtils.mkdir_p(File.join(dir, clean_dir), mode: 0o700)
    end
  end

  def deep_clean
    LaTeXUtils.clean_directory('.', true, workspace_dir: @junk_dir)
  end

  def paper_cleanup
    copy_root_aux_to_junk
    sync_bbl_before_compile
    return if @options[:no_export]

    remove_root_auxiliary_files

    root_bbl = "#{@bfilename}.bbl"
    FileUtils.rm_f(root_bbl) if File.exist?(root_bbl) && !LaTeXUtils.bbl_has_entries?(root_bbl)
  end

  def copy_root_aux_to_junk
    root_aux = "#{@bfilename}.aux"
    junk_aux = File.join(@junk_dir, root_aux)
    return unless File.exist?(root_aux) && !File.exist?(junk_aux)

    FileUtils.mkdir_p(@junk_dir)
    LeeniPlatform.atomic_copy(root_aux, junk_aux, preserve_mtime: true)
  end

  def remove_root_auxiliary_files
    extensions = %w[.ps .blg .dvi .thm .aux .idx .ind .ilg .log .out .vtc .bcf .run.xml]
    files = extensions.map { |extension| "#{@bfilename}#{extension}" }
    (files + %w[texput.log missfont.log mfput.log]).each { |file| FileUtils.rm_f(file) }
  end

  def sync_bbl_before_compile
    root_bbl = "#{@bfilename}.bbl"
    junk_bbl = File.join(@junk_dir, root_bbl)
    return regenerate_bbl_from_scratch(junk_bbl) if clean_build_regenerates_bbl?(root_bbl)

    if File.exist?(root_bbl) && LaTeXUtils.bbl_has_entries?(root_bbl)
      FileUtils.mkdir_p(@junk_dir)
      LeeniPlatform.atomic_copy(root_bbl, junk_bbl, preserve_mtime: true) if newer_root_bbl?(root_bbl, junk_bbl)
    elsif restore_root_bbl?(root_bbl, junk_bbl) && !File.symlink?(root_bbl)
      LeeniPlatform.atomic_copy(junk_bbl, root_bbl, preserve_mtime: true)
    end
  end

  # With -c a working-tree .bbl the .bib files can regenerate does not seed the
  # wiped build directory: it may be left by another configuration (biblatex vs
  # BibTeX) or predate the .bib. It stays in the tree (a fallback if the
  # bibliography run fails) until a successful run replaces it. A .bbl with no
  # database on disk (arXiv-style) still seeds the build.
  def clean_build_regenerates_bbl?(root_bbl)
    @options[:clean] && File.file?(root_bbl) && regenerable_bibliography?
  end

  # An empty .bbl, not a missing one: the engine would read the working-tree copy.
  def regenerate_bbl_from_scratch(junk_bbl)
    FileUtils.mkdir_p(@junk_dir)
    LeeniPlatform.atomic_write(junk_bbl, '')
  end

  def restore_root_bbl?(root_bbl, junk_bbl)
    @options[:trace] && !@options[:no_export] && File.exist?(junk_bbl) && !File.exist?(root_bbl) &&
      LaTeXUtils.bbl_has_entries?(junk_bbl)
  end

  # With --no-export the build directory is leeni's own and the working tree only an input:
  # a root .bbl (one shipped with the sources) seeds a build directory that has none, and
  # never replaces the bibliography a build made. A caller may hand over a fresh copy of
  # the sources each time, newer than every build, so a newer root .bbl means nothing there.
  def newer_root_bbl?(root_bbl, junk_bbl)
    return true unless File.exist?(junk_bbl)

    !@options[:no_export] && File.mtime(root_bbl) > File.mtime(junk_bbl)
  end

  def sync_bbl_to_root
    junk_bbl = File.join(@junk_dir, "#{@bfilename}.bbl")
    root_bbl = "#{@bfilename}.bbl"
    return unless File.exist?(junk_bbl) && LaTeXUtils.bbl_has_entries?(junk_bbl)

    update_target_file(junk_bbl, root_bbl)
  end

  def pass_environment
    base = @options[:no_env] ? LaTeXUtils.sanitized_latex_env(ENV.to_h) : ENV.to_h
    env = LaTeXCompatibility.compiler_environment(@options, base, @filename).dup
    env['max_print_line'] ||= '2048'
    env.merge(relatex_date_environment)
  end

  def kill_process_group(pid) = LeeniPlatform.kill_tree(pid)

  def shell_quote(str) = LaTeXUtils.shell_quote(str)
  def format_trace_command(env, cmd, cwd = Dir.pwd) = LaTeXUtils.format_trace_command(env, cmd, cwd)
  def trace_command(env, cmd, cwd = Dir.pwd) = LaTeXUtils.trace_command(env, cmd, cwd)
  def trace_status(status) = LaTeXUtils.trace_status(status)

  # Files outside the project from personal trees (TEXINPUTS, TEXMFHOME,
  # TEXMFLOCAL, ../): editing one must trigger a rebuild. The distribution
  # and font files are left out; hashing those on every run is slow.
  def external_fls_dependencies(fls_path)
    return [] unless File.exist?(fls_path)

    skip = [File.expand_path('.'), File.expand_path(@junk_dir)].map { |dir| dir + File::SEPARATOR }
    paths = File.foreach(fls_path).filter_map do |line|
      File.expand_path(line.sub(/\AINPUT\s+/, '').strip) if line.start_with?('INPUT ')
    end
    paths.uniq.select do |abs|
      EXTERNAL_TRACKED_EXTS.include?(File.extname(abs).downcase) && !abs.start_with?(*skip) &&
        File.file?(abs) && !LaTeXUtils.system_tex_file?(abs)
    end
  end

  def capture_pass_output(cmd_args, extra_env = {}, watch: nil)
    timeout = (@options[:timeout] || ENV['LEENI_TIMEOUT'] || ENV['LATEX_IT_TIMEOUT'] || self.class::DEFAULT_PASS_TIMEOUT).to_i
    env = pass_environment.merge(extra_env)
    trace_command(env, cmd_args) if @options[:trace]
    out, status = capture_command(env, cmd_args, timeout, watch)
    trace_status(status) if @options[:trace]
    $stdout.puts out if @options[:raw]
    [out, status]
  rescue Errno::ENOENT
    raise
  rescue StandardError => e
    err_status = self.class::ProcessResultStatus.new(1, false, nil, false)
    trace_status(err_status) if @options[:trace]
    ["\n! Process Error: #{e.message}\n", err_status]
  end

  def capture_command(env, cmd_args, timeout, watch = nil)
    return LeeniPlatform.capture_group(env, *cmd_args) if timeout <= 0 && watch.nil?

    capture_with_timeout(env, cmd_args, timeout.positive? ? timeout : nil, watch)
  end

  def capture_with_timeout(env, cmd_args, timeout, watch = nil)
    Open3.popen2e(env, *cmd_args, **LeeniPlatform.group_spawn_options) do |stdin, stdout_err, wait_thread|
      stdin.close
      output = +''
      reader = Thread.new { read_process_output(stdout_err, output, watch) { kill_process_group(wait_thread.pid) } }
      return timeout_result(wait_thread, reader, timeout) unless wait_thread.join(timeout)

      drain_reader(reader, output, wait_thread.pid)
      return [output, self.class::ProcessResultStatus.new(1, false, nil, false)] if watch&.stopped?

      [output, wait_thread.value]
    ensure
      kill_process_group(wait_thread.pid) if wait_thread && (wait_thread.alive? || process_group_alive?(wait_thread.pid))
      LeeniPlatform.stop_reader(reader)
    end
  end

  # The engine has exited, but the pipe stays open while a process it started
  # lives: XeTeX dies of SIGPIPE as soon as xdvipdfmx stops reading, and the
  # driver writes its fatal message after that, seconds later on a loaded
  # machine. Reading goes on while any process of the engine's group is alive
  # (up to `limit`), or while output still arrives; once the group is gone, a
  # quiet interval ends it, so a detached process holding the pipe cannot
  # hang the build.
  def drain_reader(reader, output, pgid, quiet: 2.0, limit: 60.0)
    started = last_change = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    size = output.bytesize
    until reader.join(0.2)
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      if output.bytesize != size
        size = output.bytesize
        last_change = now
      end
      break if now - started > limit
      break if now - last_change > quiet && !process_group_alive?(pgid)
    end
    LeeniPlatform.stop_reader(reader)
  end

  def process_group_alive?(pgid) = LeeniPlatform.group_alive?(pgid)

  def read_process_output(stream, output, watch = nil, &)
    return watch.read(stream, output, &) if watch

    LeeniPlatform.read_stream_safely(stream, output)
  end

  def timeout_result(wait_thread, reader, timeout)
    kill_process_group(wait_thread.pid)
    LeeniPlatform.stop_reader(reader)
    message = "\n! LaTeX Error: Compilation timed out after #{timeout}s (suspected runaway loop).\n"
    [message, self.class::ProcessResultStatus.new(124, false, nil, false)]
  end

  def run_latex_pass(suffix)
    @latex_passes = @latex_passes.to_i + 1
    puts '' if @options[:trace] || @options[:raw]
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC) if @options[:time]
    pass_log = "#{@pdferr}#{suffix}"
    FileUtils.rm_f(pass_log)

    command = build_latex_pass_cmd
    write_pass_header(pass_log, command)
    watch = error_watch
    outputs_before = pass_outputs_before(watch)
    pass_started_at = @pass_started_at = Time.now
    output, status = capture_pass_output(command, watch: watch)
    killed = killed_pass?(status, output)
    settle_pass_outputs(watch, outputs_before, pass_started_at, killed: killed)
    outputs_before = nil
    return run_latex_pass(suffix) if !status.success? && seed_missing_aux(output)

    if killed
      output = errors_before_kill + output
      discard_truncated_outputs(pass_started_at)
    end
    output = strip_draft_notice(output)
    exit_status = process_exit_status(status)
    LeeniPlatform.retry_eintr { File.open(pass_log, 'ab') { |file| file.write(output) } }
    report_process_failure(status, exit_status)
    handle_pass_errors(exit_status, pass_log)
    LeeniPlatform.retry_eintr { File.open(@log, 'ab') { |file| file.write(output) } }
    print_pass_time(started) if @options[:time]
    status.success?
  ensure
    discard_pass_snapshot(outputs_before) if outputs_before
  end

  # A preamble that does \let\@input\input turns LaTeX's quiet "No file x.aux"
  # into "File `x.aux' not found" and an emergency stop, so a fresh build of
  # such a document never gets past \begin{document} (or an \include). latexmk
  # writes an empty .aux before the first run; leeni writes the one the pass
  # asked for and runs the pass again. Each file is written once, so this ends.
  def seed_missing_aux(output)
    return false if (@seeded_aux_count ||= 0) >= MAX_SEEDED_AUX

    name = output[/^! LaTeX Error: File `([^`']+\.aux)' not found\./, 1]
    return false if name.nil? || LeeniPlatform.absolute_path?(name) || name.include?('\\') || name.split('/').include?('..')
    return false if LeeniPlatform.symlink_in_path?(name, base: @junk_dir)

    aux = File.expand_path(name, File.expand_path(@junk_dir))
    return false unless LeeniPlatform.inside?(aux, File.expand_path(@junk_dir))
    return false if File.exist?(aux)

    LeeniPlatform.atomic_write(aux, "\\relax \n")
    @seeded_aux_count += 1
    true
  end

  # A killed engine (a signal, typically SIGPIPE once xdvipdfmx died, or the
  # timeout) leaves its .aux, .out, .toc, ... cut off mid-buffer; the next run
  # would read them and fail with runaway arguments at \begin{document}.
  # Windows has no SIGPIPE: there XeTeX reports the broken pipe and exits 1.
  def killed_pass?(status, output = '')
    (status.respond_to?(:signaled?) && status.signaled?) || status.exitstatus == 124 ||
      output.match?(BROKEN_PIPE_EXIT)
  end

  # TeX buffers what it writes to a pipe, so a pass killed in a loop leaves the
  # errors it reported before looping (which usually name the cause) only in
  # the part of its .log already flushed.
  def errors_before_kill
    text = LaTeXUtils.safe_read(File.join(@junk_dir, "#{@bfilename}.log"))
    start = text.index(/^(?:! |\S+:\d+: )/)
    start ? "#{text[start..]}\n" : +''
  end

  def discard_truncated_outputs(since)
    LaTeXUtils.glob_under(@junk_dir, '**/*').each do |path|
      next unless File.file?(path) && LeeniQuarantine.generated_file?(path)

      FileUtils.rm_f(path) if File.mtime(path) >= since
    end
  end

  def process_exit_status(status)
    return status.exitstatus if status.exitstatus
    return 128 + status.termsig if status.respond_to?(:termsig) && status.termsig

    1
  end

  def report_process_failure(status, exit_status)
    if status.respond_to?(:signaled?) && status.signaled?
      LaTeXIndicator.stop(clear: true, enabled: interactive_tty?)
      warn "\nLaTeX engine terminated by signal #{status.termsig} (fatal crash).\n"
      return
    end
    return unless exit_status.positive?

    LaTeXIndicator.stop(clear: true, enabled: interactive_tty?)
    return if interactive_tty? || @options[:compile]

    puts ": #{format_compilation_failure(exit_status)}"
    $stdout.flush
  end

  def print_pass_time(started)
    return if json_mode? || llm_mode?

    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    printf(' [%s]', Rainbow(format('%.2fs', elapsed)).green)
  end

  def build_latex_pass_cmd
    if @filename.to_s.match?(UNSAFE_TEX_FILENAME)
      raise ArgumentError, "Refusing unsafe TeX filename containing control or TeX syntax characters: #{@filename.inspect}"
    end

    latexopts = ENV['LATEXOPTS'] || ''
    latexoptions = ENV['LATEXOPTIONS'] || ''
    prefix = latexoptions.empty? ? latexopts : "#{latexoptions} "
    tag_off = @options[:tagging] == true ? '' : self.class::TAG_OFF_HOOK
    safe_input = "\\expandafter\\input\\expandafter{\"\\detokenize{#{@filename}}\"}"
    input = "#{prefix}#{tag_off}#{self.class::RUNTIME_HOOK}#{safe_input}"
    [@engine_name] + @latex_flags + draft_pass_flags + [input]
  end

  def write_pass_header(pass_log, command)
    LeeniPlatform.retry_eintr do
      File.open(pass_log, 'ab') do |file|
        file.puts '========================================'
        file.puts format_trace_command(pass_environment, command)
        file.puts '========================================'
        file.puts Time.now.strftime('%a %b %d %H:%M:%S %Z %Y')
        file.puts '========================================'
      end
    end
  end

  def handle_pass_errors(exit_status, pass_log)
    error_count = count_errors_in_log(exit_status, pass_log)
    return unless error_count.positive?
    return if transient_pass_failure?(pass_log)

    raise StaleBibliography if stale_bbl_failure?(pass_log)

    failure = @recovered ? nil : cache_failure(pass_log)
    raise failure if failure
    raise LeeniRelatexSynctex::PreviewFailed, pass_log if previewing?

    revert_bib_missing_output! if @options[:bib_missing]
    announce_detected_failure if exit_status.zero?
    if @options[:score]
      output_score(pass_log, exit_status)
      raise BuildFailed
    end
    report_errors(pass_log)
  end

  # A stale .bbl is replaced by an empty one, not removed: the engine would fall
  # back to the working-tree copy, which is just as stale. A successful build
  # replaces both. A stale .aux needs nothing: the failed pass has already
  # rewritten it, and the rerun reads the new one (one stopped at the error
  # limit has put the old one back: it goes). Each kind is dropped once.
  def drop_stale_bbl
    (@stale_dropped ||= []) << @stale_bibliography
    LeeniPlatform.atomic_write(File.join(@junk_dir, "#{@bfilename}.bbl"), '') if @stale_bibliography == :bbl
    return unless @stale_bibliography == :aux && File.exist?(restored_mark)

    FileUtils.rm_f(File.join(@junk_dir, "#{@bfilename}.aux"))
    FileUtils.rm_f(restored_mark)
  end

  def stale_bbl_failure?(pass_log)
    content = LaTeXUtils.filter_subcommand_noise(LaTeXUtils.safe_read(pass_log))
    first = extract_errors(content).first
    kind = first && stale_bibliography_kind(first, content)
    return false if kind.nil? || (@stale_dropped || []).include?(kind)

    @stale_bibliography = kind
    true
  end

  # :bbl when the first error comes from a .bbl that predates the .bib files or
  # was written for the other bibliography system; :aux when it sits in an .aux
  # a biblatex build left for a document that no longer loads biblatex.
  def stale_bibliography_kind(first, content)
    ext = File.extname(first[:file].to_s)
    return :aux if ext == '.aux' && recorded_biblatex_load == false && content.include?(LaTeXBibManager::BIBLATEX_AUX_MARKER)
    return :bbl if first[:text].to_s.match?(BBL_NOT_FROM_BIBLATEX) && recorded_biblatex_load && regenerable_bibliography?
    return nil unless first[:bib_entry] || ext == '.bbl'

    :bbl if bib_files_newer_than_bbl? || foreign_format_bbl?(first)
  end

  # Whether this pass loaded biblatex, from the engine's recorder (.fls): it
  # sees a class, a package, or a \usepackage behind a flag such as a
  # submission-version switch, which no reading of the sources can evaluate.
  # nil when the pass left no recorder file.
  def recorded_biblatex_load
    LaTeXUtils.recorded_biblatex_load(File.join(@junk_dir, "#{@bfilename}.fls"))
  end

  # The failing .bbl was written for the other bibliography system. One with
  # no .bib on disk (supplied, arXiv-style) cannot be regenerated and stays.
  def foreign_format_bbl?(first)
    loaded = recorded_biblatex_load
    return false if loaded.nil? || !regenerable_bibliography?

    biblatex_bbl?(File.expand_path(first[:file].to_s)) != loaded
  end

  # The first error sits inside a .bbl that no bibliography run can replace:
  # rebuilding will not help, and the source line TeX names is not at fault.
  def flag_unregenerable_bbl(item)
    return unless item && !item[:bib_entry] && File.extname(item[:file].to_s) == '.bbl'
    return if regenerable_bibliography?

    # The build directory holds a copy of the working-tree .bbl: name the one to fix.
    tree_bbl = File.basename(item[:file].to_s)
    item[:file] = tree_bbl if File.file?(tree_bbl) && FileUtils.identical?(tree_bbl, item[:file].to_s)
    item[:catalog] = (item[:catalog] || {}).merge(note: UNREGENERABLE_BBL_HINT)
  end

  # The first error of the pass sits in a generated file (.aux, .toc, .bbl,
  # ...): the cache, not the source, is at fault. A .bbl error traced back to
  # a .bib entry is the user's and is excluded.
  def cache_failure(pass_log)
    content = LaTeXUtils.filter_subcommand_noise(LaTeXUtils.safe_read(pass_log))
    errors = extract_errors(content)
    first = errors.first
    return nil unless first && !first[:bib_entry]
    return truncated_aux_failure(errors, pass_log) unless LeeniQuarantine.generated_file?(first[:file])
    # A fragile frame's .vrb is written in the same pass that reads it: an
    # error in it comes from the frame's source, never from a stale cache.
    return nil if File.extname(first[:file].to_s) == '.vrb'
    # A .bbl no .bib can regenerate is input, not cache: a rebuild reads it again.
    return nil if File.extname(first[:file].to_s) == '.bbl' && !regenerable_bibliography?

    LeeniQuarantine::CacheFailure.new(
      "error inside generated file #{File.basename(first[:file].to_s)}",
      first[:text].to_s.lines.first.to_s.strip, pass_log
    )
  end

  # A cut-off .aux or .out (from a killed run) ends inside one of the internal
  # commands those files consist of; TeX blames the line of \begin{document}.
  def truncated_aux_failure(errors, pass_log)
    first = errors.find { |err| !err[:text].to_s.start_with?('Runaway argument?') }
    line = first && first[:text].to_s[TRUNCATED_AUX_ERROR]
    return nil unless line

    LeeniQuarantine::CacheFailure.new('auxiliary file cut off by an earlier run', line, pass_log)
  end

  # A failure inside generated files is the cache's fault, not the source's:
  # keep the evidence as a quarantine case, clean, and rebuild once. A second
  # failure in the same run is reported as usual. The rebuild may still meet a
  # stale .bbl (a leftover .aux failed first), so it recovers from that too;
  # each kind of recovery happens at most once.
  def run_convergence_loop_with_recovery
    run_convergence_loop
  rescue StaleBibliography
    drop_stale_bbl
    run_convergence_loop_with_recovery
  rescue LeeniRelatexSynctex::PreviewFailed => e
    abandon_preview(e.message)
    run_convergence_loop_with_recovery
  rescue LeeniQuarantine::CacheFailure => e
    @recovered = true
    repeat = LeeniQuarantine.recent_case_for?('.')
    @recovery_case = quarantine_build(e)
    announce_recovery(e, repeat)
    saved_preview = @preview_failure_log && File.file?(@preview_failure_log) ? File.binread(@preview_failure_log) : nil
    LaTeXUtils.clean_directory('.', false, workspace_dir: @junk_dir)
    junk_dir_create
    LeeniPlatform.atomic_write(@preview_failure_log, saved_preview) if saved_preview
    sync_bbl_before_compile
    run_convergence_loop_with_recovery
  end

  def quarantine_build(failure)
    sources = extract_fls_dependencies(File.join(@junk_dir, "#{@bfilename}.fls"))
    sources = [@filename] if sources.empty?
    LeeniQuarantine.store(project_dir: '.', main_file: @filename, junk_dir: @junk_dir, engine: @engine_name,
                          failure: failure, sources: sources)
  rescue StandardError => e
    warn "Warning: could not store the quarantine case: #{e.message}" if @options[:verbose]
    nil
  end

  def announce_recovery(failure, repeat)
    LaTeXIndicator.stop(clear: true, enabled: interactive_tty?)
    return if json_mode?

    msg = "Build failed with an #{failure.trigger}; cleaned the build directory and rebuilt."
    msg += " Case kept at #{@recovery_case}." if @recovery_case
    msg += ' Second recovery for this project within a week; run l --doctor.' if repeat
    if compile_mode?
      warn "leeni: note: #{msg}"
    else
      puts "\n#{Rainbow(msg).yellow}"
    end
  end

  # TeX exits 0 on some malformed input (an unclosed group at \end), so the
  # failure banner is keyed on the detected error count rather than the status.
  def announce_detected_failure
    LaTeXIndicator.stop(clear: true, enabled: interactive_tty?)
    return if interactive_tty? || @options[:compile]

    puts ": #{format_compilation_failure('0, error detected by leeni')}"
    $stdout.flush
  end

  def format_compilation_failure(status)
    message = if @options && @options[:color] == false
                'Latex compilation failed!'
              else
                Rainbow('Latex compilation failed!').red.bright
              end
    "#{message} (Status: #{status})"
  end

  def format_engine_crash(signal)
    message = if @options && @options[:color] == false
                'Latex engine terminated by signal'
              else
                Rainbow('Latex engine terminated by signal').red.bright
              end
    "#{message} #{signal} (fatal crash)"
  end

  def read_raw_build_state(state_file)
    return nil unless File.file?(state_file)

    JSON.parse(File.read(state_file))
  rescue StandardError
    nil
  end

  def read_target_build_state(state_file)
    raw = read_raw_build_state(state_file)
    return nil unless raw.is_a?(Hash)

    target_key = "#{@bfilename}.pdf"
    return raw if raw['target'] == target_key
    return raw['targets'][target_key] if raw['targets'].is_a?(Hash) && raw['targets'][target_key].is_a?(Hash)

    raw
  end

  def bibliography_inputs_stale?
    junk_bbl = File.join(@junk_dir, "#{@bfilename}.bbl")
    return true if LeeniBblProvenance.stale_verdict(@junk_dir, junk_bbl) == true

    root_bbl = "#{@bfilename}.bbl"
    return false if @options[:no_export] || !File.file?(root_bbl) || !LaTeXUtils.bbl_has_entries?(root_bbl)
    return true unless File.file?(junk_bbl)

    File.mtime(root_bbl) > File.mtime(junk_bbl) && !FileUtils.identical?(root_bbl, junk_bbl)
  rescue SystemCallError
    false
  end

  def regenerable_bibliography?
    !bib_files_on_disk.empty? || !discover_bib_files.empty?
  end

  def stat_mtime_ns(stat) = (stat.mtime.tv_sec * 1_000_000_000) + stat.mtime.tv_nsec
  def time_ns(time) = (time.tv_sec * 1_000_000_000) + time.tv_nsec

  # Stat-cache fast path (racy-git safe): skips SHA256 when (mtime_ns, size)
  # match and the file predates the saved state by at least 1s. A size mismatch
  # invalidates immediately; a newer mtime or same-second file falls back to SHA256.
  def source_file_unchanged?(path, meta, saved_at_ns)
    return false unless meta.is_a?(Hash) && meta['sha'] && File.file?(path)

    stat = File.stat(path)
    saved_size = meta['size']
    return false if saved_size && stat.size != saved_size

    saved_mtime_ns = meta['mtime_ns']
    if saved_size && saved_mtime_ns && saved_at_ns &&
       stat_mtime_ns(stat) == saved_mtime_ns && (saved_at_ns - saved_mtime_ns) >= RACY_STAT_WINDOW_NS
      return true
    end

    Digest::SHA256.file(path).hexdigest == meta['sha']
  rescue SystemCallError
    false
  end

  public

  def compile_mode? = @options && (@options[:compile] == true || @options[:llm] == true || @options[:json] == true)
  def llm_mode? = @options && @options[:llm] == true
  def json_mode? = @options && @options[:json] == true

  def cached_diagnostics_wanted?
    return @options[:all] || @options[:werror] || @options[:final] if llm_mode?

    diagnostics_requested?
  end

  def backfill_diagnostics_snapshot_if_missing!
    return if LeeniDiagnosticsSnapshot.skip?(@options, @junk_dir)
    return if LeeniDiagnosticsSnapshot.exist?(@junk_dir, @filename)

    synced_diagnostics.backfill_snapshot_from_log!
  end

  def synced_diagnostics = @diagnostics.sync_from_builder!(self)
  def count_errors_in_log(status, log_path) = synced_diagnostics.count_errors_in_log(status, log_path)
  def extract_errors(content) = synced_diagnostics.extract_errors(content)
  def analyze_output = synced_diagnostics.analyze_output
  def report_errors(log_path, io: $stderr) = synced_diagnostics.report_errors(log_path, io: io)
  def report_bibliography_failure(detail = '') = synced_diagnostics.report_bibliography_failure(detail)
  def output_score(log_path, status) = synced_diagnostics.output_score(log_path, status)
  def emit_json_preflight_failure(msg, category: :preflight_error) = synced_diagnostics.emit_json_preflight_failure(msg, category: category)
  def document_sources = synced_diagnostics.document_sources
  def pass_log_files = synced_diagnostics.pass_log_files
end
