#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative 'test_env'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require 'fileutils'
require 'json'

class TestJsonMode < Minitest::Test
  def setup
    @bin_path = File.expand_path('../leeni', __dir__)
  end

  def test_clean_build_in_json_mode
    Dir.mktmpdir('json_clean') do |dir|
      tex = File.join(dir, 'clean.tex')
      File.write(tex, <<~TEX)
        \\documentclass{article}
        \\begin{document}
        Clean JSON output test.
        \\end{document}
      TEX

      out, err, status = Open3.capture3(@bin_path, '--json', 'clean.tex', chdir: dir)
      assert_equal 0, status.exitstatus, "Expected exit 0. stderr: #{err}, stdout: #{out}"
      assert_empty err.strip, "Expected empty stderr in --json mode, got: #{err}"

      data = JSON.parse(out.strip)
      assert_equal true, data['success']
      assert_equal 0, data['exit_code']
      assert_equal 'clean.pdf', data['pdf_path']
      assert File.exist?(File.join(dir, data['pdf_path'])), "PDF file #{data['pdf_path']} should exist"
      assert_equal 0, data['summary']['errors']
      assert_empty data['diagnostics']

      # Second run (cache up-to-date) must also produce valid JSON
      out2, err2, status2 = Open3.capture3(@bin_path, '--json', 'clean.tex', chdir: dir)
      assert_equal 0, status2.exitstatus, "Expected exit 0 on cached build. stderr: #{err2}, stdout: #{out2}"
      assert_empty err2.strip, "Expected empty stderr on cached build, got: #{err2}"

      data2 = JSON.parse(out2.strip)
      assert_equal true, data2['success']
      assert_equal 0, data2['exit_code']
      assert_equal 'clean.pdf', data2['pdf_path']
      assert_empty data2['diagnostics']
    end
  end

  def test_error_build_in_json_mode
    Dir.mktmpdir('json_err') do |dir|
      tex = File.join(dir, 'bad.tex')
      File.write(tex, <<~TEX)
        \\documentclass{article}
        \\begin{document}
        \\undefinedcommandjson
        \\end{document}
      TEX

      out, err, status = Open3.capture3(@bin_path, '--json', 'bad.tex', chdir: dir)
      assert_equal 1, status.exitstatus, "Expected exit 1 on error. stderr: #{err}, stdout: #{out}"

      data = JSON.parse(out.strip)
      assert_equal false, data['success']
      assert_equal 1, data['exit_code']
      assert_nil data['pdf_path']
      assert_operator data['summary']['errors'], :>, 0
      refute_empty data['diagnostics']

      first_diag = data['diagnostics'].first
      assert_equal 'bad.tex', first_diag['file']
      assert_operator first_diag['line'], :>, 0
      assert_equal 'errors', first_diag['tier']
      assert_includes first_diag['message'].downcase, 'undefined control sequence'
    end
  end

  # A failed pass lists its alerts after the errors, as -llm does; the summary
  # counts them.
  def test_failed_build_in_json_mode_keeps_alerts
    Dir.mktmpdir('json_err_alert') do |dir|
      File.write(File.join(dir, 'dup.tex'), <<~TEX)
        \\documentclass{article}
        \\begin{document}
        \\section{A}\\label{x}
        \\section{B}\\label{x}
        \\undefinedcommandjson
        \\end{document}
      TEX

      data = nil
      2.times do # the second run reads the labels of the first pass
        out, = Open3.capture3(@bin_path, '--json', 'dup.tex', chdir: dir)
        data = JSON.parse(out.strip)
      end
      tiers = data['diagnostics'].map { |d| [d['tier'], d['line'], d['category']] }
      assert_equal ['errors', 5, 'undefined_control_sequence'], tiers.first
      assert_equal [['alerts', 3, 'multiply_defined_label'], ['alerts', 4, 'multiply_defined_label']], tiers.drop(1)
      assert_equal 2, data['summary']['alerts']
    end
  end

  def test_warnings_in_json_mode
    Dir.mktmpdir('json_warn') do |dir|
      tex = File.join(dir, 'cites.tex')
      File.write(tex, <<~TEX)
        \\documentclass{article}
        \\begin{document}
        Missing citation \\cite{unknownKey}.
        \\end{document}
      TEX

      out, err, status = Open3.capture3(@bin_path, '--json', 'cites.tex', chdir: dir)
      assert_equal 0, status.exitstatus, "Expected exit 0 for warnings. stderr: #{err}, stdout: #{out}"

      data = JSON.parse(out.strip)
      assert_equal true, data['success']
      assert_equal 0, data['exit_code']
      total_warnings = data['summary']['warnings'] + data['summary']['alerts']
      assert_operator total_warnings, :>, 0
      refute_empty data['diagnostics']

      cite_diag = data['diagnostics'].find { |d| d['message'].include?('unknownKey') }
      refute_nil cite_diag, "Expected citation diagnostic in JSON payload: #{data['diagnostics']}"
      assert_equal 'cites.tex', cite_diag['file']
    end
  end

  def test_werror_in_json_mode
    Dir.mktmpdir('json_werror') do |dir|
      tex = File.join(dir, 'cites.tex')
      File.write(tex, <<~TEX)
        \\documentclass{article}
        \\begin{document}
        Missing citation \\cite{unknownKey}.
        \\end{document}
      TEX

      out, err, status = Open3.capture3(@bin_path, '--json', '--werror', 'cites.tex', chdir: dir)
      assert_equal 1, status.exitstatus, "Expected exit 1 with --werror. stderr: #{err}, stdout: #{out}"

      data = JSON.parse(out.strip)
      assert_equal false, data['success']
      assert_equal 1, data['exit_code']
    end
  end

  # A caller that reuses the build (relatex) builds in its own directory and leaves the
  # working tree untouched; the JSON names the build directory, the engine and the passes run.
  def test_no_export_build_reports_its_build_directory
    Dir.mktmpdir('json_no_export') do |dir|
      File.write(File.join(dir, 'paper.tex'), <<~'TEX')
        \documentclass{article}
        \begin{document}
        Kept in the cache.
        \end{document}
      TEX
      build = File.join(dir, 'build')
      arguments = [@bin_path, '--json', '--no-export', '--junk-dir', build, '-e', 'lualatex', 'paper.tex']
      out, err, status = Open3.capture3(*arguments, chdir: dir)
      assert_equal 0, status.exitstatus, "stderr: #{err}, stdout: #{out}"
      data = JSON.parse(out.strip)
      report = data.fetch('build')
      assert_equal %w[lualatex], [report.fetch('engine')]
      assert_equal File.realpath(build), File.realpath(report.fetch('build_dir'))
      refute report.fetch('up_to_date')
      assert_operator report.fetch('passes'), :>=, 1
      assert report.fetch('converged')
      assert_equal File.join(report.fetch('build_dir'), 'paper.pdf'), data.fetch('pdf_path')
      assert_equal ['build', 'paper.tex'], Dir.children(dir).sort

      again = JSON.parse(Open3.capture3(*arguments, chdir: dir).first.strip).fetch('build')
      assert_equal [0, true], again.values_at('passes', 'up_to_date')

      # A root .bbl newer than the build's (a fresh copy of shipped sources) leaves the
      # build's bibliography alone.
      made = File.join(build, 'paper.bbl')
      File.write(made, "\\begin{thebibliography}{1}\\bibitem{made} Made.\\end{thebibliography}\n")
      File.write(File.join(dir, 'paper.bbl'), "\\begin{thebibliography}{1}\\bibitem{shipped} Shipped.\\end{thebibliography}\n")
      File.utime(Time.now + 60, Time.now + 60, File.join(dir, 'paper.bbl'))
      Open3.capture3(*arguments, chdir: dir)
      assert_includes File.read(made), 'Made.'
    end
  end

  def test_json_rejects_conflicting_output_flags
    %w[--raw --trace --score].each do |flag|
      _out, err, status = Open3.capture3(@bin_path, '--json', flag, 'paper.tex')
      assert_equal 2, status.exitstatus, "expected exit 2 for --json #{flag}"
      assert_includes err, flag
    end
  end
end
