# frozen_string_literal: true

# ==============================================================================
# lib/leeni/log_analyzer.rb
#
# Standalone LaTeX log analyzer (--analyze-log [FILE], or piped stdin).
# Reuses LeeniDiagnosticEngine without acquiring locks or invoking TeX.
# ==============================================================================

require_relative 'diagnostic_engine'
require_relative 'brace_checker'
require_relative 'tmp_space'
require_relative 'utils'

module LeeniLogAnalyzer
  # Minimal collaborator for LeeniDiagnosticEngine when analyzing an external
  # log without a LatexBuilder instance.
  class SourceHost
    def initialize(filename, options)
      @filename = filename
      @options = options
    end

    def check_source_braces
      return [] unless @filename && File.file?(@filename)

      LaTeXBraceChecker.check_file(@filename)
    end

    def delivered_pdf
      return nil unless @filename && File.file?(@filename)

      pdf = "#{File.basename(@filename, '.*')}.pdf"
      File.file?(pdf) ? pdf : nil
    end

    def build_report
      { mode: 'analyze_log', file: @filename }
    end
  end

  module_function

  def run(argv, options, stdin: $stdin)
    source = options[:analyze_log].to_s
    log_path, content = read_log_source(source, options, stdin)
    return log_path if log_path.is_a?(Integer)

    work_dir, filename = resolve_document_context(argv, content, source, options)
    return emit_missing_log(work_dir, options) unless File.directory?(work_dir)

    Dir.chdir(work_dir) { analyze_in_dir(filename, log_path, content, options) }
  end

  def read_log_source(source, options, stdin)
    if source.empty? || source == '-'
      if stdin.tty?
        msg = '--analyze-log requires a log file path or piped stdin'
        if options[:json]
          LeeniDiagnosticEngine.new(source, options: options)
                               .emit_json_preflight_failure("Error: #{msg}.", category: :usage, exit_code: 2)
        else
          warn "leeni: #{msg}"
        end
        return [2, nil]
      end
      raw = stdin.read.to_s
      return ['-', LaTeXUtils.scrub_utf8(raw)]
    end

    expanded = File.expand_path(source)
    return [emit_missing_log(source, options), nil] unless File.file?(expanded)

    [expanded, LaTeXUtils.safe_read(expanded)]
  end

  def emit_missing_log(source, options)
    msg = "Error: Log file '#{source}' not found."
    if options[:json]
      engine = LeeniDiagnosticEngine.new(source, options: options)
      engine.emit_json_preflight_failure(msg, category: :missing_file)
    else
      warn "leeni: log file not found: #{source}"
    end
    1
  end

  def resolve_document_context(argv, content, source, options)
    args = argv.first == '-' ? argv[1..] : argv
    if args.any?
      target = args.first
      return [File.expand_path(target), detect_tex_in_dir(target, options, content, source)] if File.directory?(target)

      dir = File.dirname(target)
      dir = '.' if dir.empty?
      return [File.expand_path(dir), File.basename(target)]
    end

    [Dir.pwd, detect_tex_in_dir('.', options, content, source)]
  end

  def detect_tex_in_dir(dir, options, content, source)
    candidates = LaTeXUtils.candidate_tex_files(dir, options[:exclude_main_tex])
    if candidates.any?
      main = LaTeXUtils.find_main_latex_file(dir, options[:exclude_main_tex], options[:main_file])
      return File.basename(main)
    end

    infer_filename_from_log(content, source)
  rescue SystemExit
    infer_filename_from_log(content, source)
  end

  def infer_filename_from_log(content, source)
    cleaned = content.to_s.delete("\0")
    match = cleaned.match(%r{\(\s*(?:\./)?([^()\s"]+\.tex)\b}i)
    return File.basename(match[1]) if match
    return "#{File.basename(source.to_s.delete("\0"), '.*')}.tex" unless source.empty? || source == '-'

    'document.tex'
  rescue ArgumentError
    'document.tex'
  end

  def analyze_in_dir(filename, log_path, content, options)
    junk_dir = resolve_analysis_junk_dir(log_path, options)
    with_log_file(log_path, content) do |actual_log|
      host = SourceHost.new(filename, options)
      engine = LeeniDiagnosticEngine.new(
        filename,
        junk_dir: junk_dir,
        options: options,
        pdferr: actual_log,
        host: host
      )
      dispatch_engine(engine, actual_log, content, options)
    end
  rescue LatexBuildRuntime::BuildFailed
    1
  end

  def resolve_analysis_junk_dir(log_path, options)
    return File.expand_path(options[:junk_dir]) if options[:explicit_junk_dir] && options[:junk_dir]
    return File.dirname(log_path) if log_path && log_path != '-' && File.file?(log_path)

    LeeniBuildWorkspace.resolve('.', options[:config_junk_dir])
  end

  def with_log_file(log_path, content)
    return yield(log_path) if log_path && log_path != '-' && File.file?(log_path)

    LeeniTmp.mktmpdir('analyze-log') do |dir|
      path = File.join(dir, 'stdin.log')
      File.binwrite(path, content)
      yield(path)
    end
  end

  def dispatch_engine(engine, log_file, content, options)
    cleaned = LaTeXUtils.filter_subcommand_noise(content)
    has_fatal = cleaned.match?(LaTeXDiagnostics::FATAL_ABORT_PATTERN)
    error_count = engine.count_latex_errors(content, has_fatal ? 1 : 0)

    if options[:score] && !options[:json]
      engine.output_score(log_file, error_count.positive? ? 1 : 0)
      return error_count.positive? ? 1 : 0
    end

    if error_count.positive?
      engine.report_errors(log_file)
      return 1
    end

    analysis = engine.analyze_log_content(content)
    engine.display_analyzed_diagnostics(analysis)
    0
  end
end
