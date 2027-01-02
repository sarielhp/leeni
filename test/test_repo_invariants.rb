# frozen_string_literal: true

require_relative 'test_env'
require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require 'tmpdir'
require 'fileutils'
require 'json'

require_relative '../lib/leeni/bib_manager'

# Repository-wide structural guardrails preventing classes of bugs found in the
# 2027-01-01 deep review: shadowed private test methods, broken standalone
# requires, raw exit/abort in core library modules, and CLI contract drift.
class TestRepoInvariants < Minitest::Test
  ROOT = File.expand_path('..', __dir__)
  LIB_DIR = File.join(ROOT, 'lib')
  LEENI_LIB_DIR = File.join(LIB_DIR, 'leeni')
  BIN = File.join(ROOT, 'leeni')

  CORE_NO_EXIT_MODULES = %w[
    builder.rb build_runtime.rb relatex_synctex.rb arxiv.rb packager.rb
    packaging_shared.rb quarantine.rb project_record.rb diagnostics_snapshot.rb
    diagnostics_viewer.rb log_analyzer.rb error_limit.rb jsonc_editor.rb
    flattener.rb arxiv_abstract.rb meta_extractor.rb bib_manager.rb build_state.rb
  ].freeze

  # Partial data file loaded by error_catalog.rb after helper constants are defined.
  PARTIAL_DATA_FILES = %w[error_catalog_data.rb].freeze

  # Known pre-existing SystemExit contract tested by test_destructive_paths.rb.
  ALLOWED_EXIT_MARKERS = {
    'build_runtime.rb' => ['refusing to use'].freeze
  }.freeze

  def test_no_private_or_protected_test_methods
    offenders = []
    Dir.glob('test/**/*.rb', base: ROOT).sort.each do |rel|
      next if rel.start_with?('test/retired/')

      offenders.concat(private_test_methods_in(File.join(ROOT, rel), rel))
    end
    assert_empty offenders, "Found test methods hidden under private/protected:\n#{offenders.join("\n")}"
  end

  def test_every_lib_module_loads_standalone
    files = Dir.glob('*.rb', base: LEENI_LIB_DIR).sort
               .reject { |name| PARTIAL_DATA_FILES.include?(name) }
               .map { |name| File.join(LEENI_LIB_DIR, name) }
    script = <<~'RUBY'
      $LOAD_PATH.unshift(ARGV.shift)
      failures = []
      ARGV.each do |path|
        pid = fork do
          require path
        rescue StandardError, LoadError, NameError => e
          warn "#{File.basename(path)}: #{e.class}: #{e.message}"
          exit! 1
        end
        _, status = Process.wait2(pid)
        failures << File.basename(path) unless status.success?
      end
      warn "Failed standalone requires: #{failures.join(', ')}" unless failures.empty?
      exit(failures.empty? ? 0 : 1)
    RUBY
    _out, err, status = Open3.capture3(RbConfig.ruby, '-e', script, LIB_DIR, *files)
    assert status.success?, "Standalone module require check failed:\n#{err}"
  end

  def test_no_kernel_exit_in_core_library_modules
    offenders = []
    CORE_NO_EXIT_MODULES.each do |name|
      path = File.join(LEENI_LIB_DIR, name)
      next unless File.file?(path)

      File.readlines(path).each_with_index do |line, idx|
        code = strip_comment_and_strings(line)
        next unless code.match?(/(?<![.\w:@])(?:exit|abort)(?![\w?!])/)
        next if Array(ALLOWED_EXIT_MARKERS[name]).any? { |marker| line.include?(marker) }

        offenders << "#{name}:#{idx + 1}: #{line.strip}"
      end
    end
    assert_empty offenders, "Found exit/abort in core library modules:\n#{offenders.join("\n")}"
  end

  def test_bib_file_changed_missing_file_returns_true
    manager = LaTeXBibManager.allocate
    assert_equal true, manager.send(:bib_file_changed?, '/no/such/file.bib', Time.now)
  end

  def test_help_manual_cli_contracts
    Dir.mktmpdir('leeni-cli-contract-') do |dir|
      File.write(File.join(dir, 'paper.tex'), "\\documentclass{article}\\begin{document}x\\end{document}\n")
      log = "This is LuaHBTeX\n(./paper.tex\n./paper.tex:1: Undefined control sequence.\nl.1 \\bad\n)\n"
      out, err, st = Open3.capture3(BIN, '--analyze-log', '--json', '-', 'paper.tex', stdin_data: log, chdir: dir)
      assert_equal 1, st.exitstatus, err
      assert_equal 'paper.tex', JSON.parse(out).dig('build', 'file')

      [%w[-b -u paper.tex], %w[-u -b paper.tex], %w[-n 3 -u paper.tex], %w[-u -n 3 paper.tex],
       %w[--json --raw paper.tex], %w[--bib-fix --deps paper.tex], %w[--bib-fix --score paper.tex]].each do |args|
        _, clash_err, clash_st = Open3.capture3(BIN, *args, chdir: dir)
        assert_equal 2, clash_st.exitstatus, "expected exit 2 for #{args.inspect}: #{clash_err}"
      end
    end
  end

  private

  def private_test_methods_in(path, rel)
    visibility = :public
    found = []
    File.readlines(path).each_with_index do |line, idx|
      if (vis = line.match(/^\s{2}(private|protected|public)\s*$/))
        visibility = vis[1].to_sym
      elsif line.match?(/^\s{2}def\s+test_\w+/) && visibility != :public
        found << "#{rel}:#{idx + 1} (#{visibility}): #{line.strip}"
      end
    end
    found
  end

  def strip_comment_and_strings(line)
    stripped = line.sub(/#.*/, '')
    stripped.gsub(/"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'/, '""')
  end
end
