#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative 'test_env'
require_relative 'leeni_test_support'

# Real-TeX integration tests for --xelatex-preview fallback (medium tier).
class TestRelatexSynctexIntegration < LeeniTestBase
  STUB = <<~RUBY
    #!/usr/bin/env ruby
    puts "args: \#{ARGV.join(' ')}"
    $stdout.flush
    Signal.trap('TERM') { puts 'got TERM'; $stdout.flush; exit 0 }
    sleep 300
  RUBY

  def setup
    super
    skip 'relatex SyncTeX is POSIX-only (nice, process groups, /proc)' if Gem.win_platform?
    @saved_env = ENV.to_h.slice('PATH', 'SOURCE_DATE_EPOCH', 'FORCE_SOURCE_DATE', 'TZ')
    @dir = Dir.mktmpdir('leeni-relatex-int-')
    @bin = File.join(@dir, 'bin')
    FileUtils.mkdir_p([@bin, File.join(@dir, 'paper', 'junk')])
    File.write(File.join(@bin, 'relatex'), STUB)
    File.chmod(0o755, File.join(@bin, 'relatex'))
    ENV['PATH'] = "#{@bin}#{File::PATH_SEPARATOR}#{ENV.fetch('PATH', nil)}"
    @pids = []
  end

  def teardown
    return super unless @dir

    @pids.each do |pid|
      Process.kill('KILL', -pid)
      Process.waitpid(pid, Process::WNOHANG)
    rescue SystemCallError
      nil
    end
    %w[PATH SOURCE_DATE_EPOCH FORCE_SOURCE_DATE TZ].each { |key| ENV[key] = @saved_env[key] }
    FileUtils.rm_rf(@dir)
    super
  end

  def in_paper(&) = Dir.chdir(File.join(@dir, 'paper'), &)
  def log_text = LaTeXUtils.safe_read(File.join('junk', LeeniRelatexSynctex::LOG_FILE))
  def alive?(pid) = LeeniRelatexSynctex.relatex_process?(pid)

  def wait_for(timeout = 10)
    deadline = Time.now + timeout
    sleep 0.05 until yield || Time.now > deadline
    yield
  end

  def tex_engines_usable?
    return false unless %w[xelatex lualatex kpsewhich].all? { |cmd| LaTeXUtils.command_available?(cmd) }

    [['xelatex', 'xetex', 'xelatex.fmt'], ['lualatex', 'luahbtex', 'lualatex.fmt']].all? do |prog, eng, fmt|
      out, status = Open3.capture2e('kpsewhich', "-progname=#{prog}", "-engine=#{eng}", fmt)
      status.success? && !out.strip.empty?
    end
  end

  def build_preview(body)
    File.write('paper.tex', "\\documentclass{article}\\begin{document}#{body}\\end{document}\n")
    b = legacy_builder('paper.tex', relatex_synctex: true, xelatex_preview: true, engine: 'lualatex', force: true)
    status = nil
    out, err = capture_io do
      status = b.run! ? nil : 1
    rescue SystemExit => e
      status = e.status
    ensure
      pid = b.instance_variable_get(:@relatex_pid)
      @pids << pid if pid
      pid_file = File.join('junk', LeeniRelatexSynctex::PID_FILE)
      @pids << File.read(pid_file).to_i if File.file?(pid_file)
    end
    [b, status, strip_ansi(out + err)]
  end

  def test_failed_preview_delivers_lualatex_pdf_and_reports_xelatex_errors
    skip 'needs usable xelatex and lualatex formats' unless tex_engines_usable?
    in_paper do
      b, status, out = build_preview('\ifdefined\directlua x\else\undefinedinxetex\fi')
      assert_equal 1, status, out
      assert_equal 'lualatex', b.engine_name
      assert_includes out, 'XeLaTeX preview failed; rebuilding with lualatex.'
      assert_includes out, 'lualatex compiles this paper but XeLaTeX cannot'
      assert_includes out, 'undefinedinxetex'
      assert File.file?('paper.pdf')
      refute File.exist?('.l.jsonc')
      assert(wait_for { log_text.include?('args:') })
      refute_includes log_text, '--replace-pdf'
      assert alive?(b.instance_variable_get(:@relatex_pid)), 'relatex upgrades the SyncTeX of the LuaLaTeX PDF'
    end
  end

  def test_document_failing_under_both_engines_reports_lualatex_errors
    skip 'needs usable xelatex and lualatex formats' unless tex_engines_usable?
    in_paper do
      _b, status, out = build_preview('\undefinedeverywhere')
      assert_equal 1, status
      assert_includes out, 'XeLaTeX preview failed; rebuilding with lualatex.'
      assert_includes out, 'undefinedeverywhere'
      refute_includes out, 'XeLaTeX cannot'
    end
  end
end
