#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative 'test_env'
require 'minitest/autorun'
require 'open3'

class TestCodeMetrics < Minitest::Test
  # Developer tooling (bubblewrap sandbox, code audit) that runs on Linux only.
  def setup
    skip 'Linux-only developer tooling' if Gem.win_platform?
    super
  end

  ROOT = File.expand_path('..', __dir__)

  def test_ast_code_metrics_zero_violations
    audit_bin = File.join(ROOT, 'tools', 'gate_audit_code')
    leeni_bin = File.join(ROOT, 'leeni')
    lib_files = Dir.glob(File.join(ROOT, 'lib', '**', '*.rb'))
    tool_files = Dir.glob(File.join(ROOT, 'tools', '*')).select do |p|
      File.file?(p) && (File.extname(p) == '.rb' || File.open(p, &:gets).to_s.start_with?('#!/usr/bin/env ruby'))
    end
    test_files = Dir.glob(File.join(ROOT, 'test', '**', '*.rb'))
    targets = [leeni_bin] + lib_files + tool_files + test_files
    cmd = ['ruby', audit_bin, '--strict', '--include-tests'] + targets
    output, status = Open3.capture2e(*cmd)

    assert status.success?, "Code metrics violations found:\n#{output}"
    assert_includes output, 'Code metrics check passed'
  end

  def test_standalone_bundle_syntax
    bundle_bin = File.join(ROOT, 'tools', 'bundle')
    output, status = Open3.capture2e('ruby', bundle_bin, '--check')

    assert status.success?, "Standalone bundle verification failed:\n#{output}"
    assert_includes output, 'Bundle verified: Syntax OK'
  end

  def test_standalone_bundle_compile_diagnostics_execution
    bundle_bin = File.join(ROOT, 'tools', 'bundle')
    bundle_code, status = Open3.capture2('ruby', bundle_bin)
    assert status.success?, 'Failed to generate standalone bundle'

    Dir.mktmpdir('bundle_exec_test') do |dir|
      bundle_script = File.join(dir, 'leeni')
      File.write(bundle_script, bundle_code)
      FileUtils.chmod(0o755, bundle_script)

      tex_file = File.join(dir, 'sample.tex')
      File.write(tex_file, "\\documentclass{article}\n\\begin{document}\n\\badcmd\n\\end{document}\n")

      out, run_status = Open3.capture2e(bundle_script, '-cc', '--link', 'sample.tex', chdir: dir)
      assert_equal 1, run_status.exitstatus
      refute_includes out, 'uninitialized constant'
      refute_includes out, 'NameError'
      assert_includes out, "\e]8;;file://"
    end
  end

  def test_ruby_audit_counts_unless_and_pattern_case_complexity
    audit_bin = File.join(ROOT, 'tools', 'ruby_audit')
    Dir.mktmpdir('ruby_audit_unless') do |dir|
      sample = File.join(dir, 'sample.rb')
      branches = (1..16).map { |i| "  return #{i} unless x == #{i}" }.join("\n")
      File.write(sample, "# frozen_string_literal: true\n\ndef many_unless(x)\n#{branches}\nend\n")
      out, status = Open3.capture2e('ruby', audit_bin, '--strict', sample)
      refute status.success?, "Expected unless branches to exceed cc limit:\n#{out}"
      assert_includes out, 'many_unless'

      case_in = File.join(dir, 'case_in.rb')
      cases = (1..16).map { |i| "  case x\n  in #{i} then #{i}\n  else 0\n  end" }.join("\n")
      File.write(case_in, "# frozen_string_literal: true\n\ndef many_case_in(x)\n#{cases}\nend\n")
      out2, status2 = Open3.capture2e('ruby', audit_bin, '--strict', case_in)
      refute status2.success?, "Expected case..in branches to exceed cc limit:\n#{out2}"
      assert_includes out2, 'many_case_in'
    end
  end
end
