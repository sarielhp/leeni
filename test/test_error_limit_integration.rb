#!/usr/bin/env ruby
# frozen_string_literal: true

# Real builds with more errors than --max-errors: the pass stops, every output
# mode says so, and the build after the fix is a normal one.

require_relative 'test_env'
require 'minitest/autorun'
require 'tmpdir'
require 'json'
require 'open3'
require 'fileutils'

require_relative '../lib/leeni/utils'

class TestErrorLimitIntegration < Minitest::Test
  LEENI = File.expand_path('../leeni', __dir__)

  def setup
    skip 'xelatex required' unless LaTeXUtils.command_available?('xelatex')
  end

  def document(errors)
    body = (1..40).map { |n| "Paragraph #{n}#{" \\undefined#{('a'.ord + (n % 26)).chr}" if n <= errors}.\n\n" }.join
    "\\documentclass{article}\n\\begin{document}\n\\section{One}\\label{s}\nSee \\ref{s}.\n\n#{body}\\end{document}\n"
  end

  def leeni(dir, *flags)
    Open3.capture2e(LEENI, '--junk-dir', 'junk', *flags, 'paper.tex', chdir: dir)
  end

  def in_project(errors)
    Dir.mktmpdir('leeni_limit_it') do |dir|
      File.write(File.join(dir, 'paper.tex'), document(errors))
      yield dir
    end
  end

  def test_stopped_build_says_so_in_every_mode
    in_project(30) do |dir|
      out, status = leeni(dir)
      refute status.success?
      assert_match(/stopped after 20 errors/, out)
      assert_match(/Errors: 2[01]\b/, out)
      assert_match(/leeni: note: TeX was stopped after 5 errors/, leeni(dir, '-llm', '--max-errors', '5').first)
      saved = leeni(dir, '--diagnostics').first
      assert_match(/stopped after 5 errors/, saved)
      json = JSON.parse(leeni(dir, '--json').first)
      assert_equal 20, json['build']['stopped_after_errors']
      assert_equal 20, json['summary']['errors']
    end
  end

  def test_all_and_zero_compile_to_the_end
    in_project(30) do |dir|
      [%w[-a], %w[--max-errors 0]].each do |flags|
        out, status = leeni(dir, *flags)
        refute status.success?
        refute_match(/was stopped after/, out)
        assert_match(/Errors: 3[01]\b/, out)
      end
    end
  end

  def test_build_after_the_fix_starts_from_the_files_of_the_last_good_one
    in_project(0) do |dir|
      assert leeni(dir).last.success?
      aux = File.read(File.join(dir, 'junk/paper.aux'))
      File.write(File.join(dir, 'paper.tex'), document(30))
      refute leeni(dir).last.success?
      assert_equal aux, File.read(File.join(dir, 'junk/paper.aux'))
      File.write(File.join(dir, 'paper.tex'), document(0).sub('Paragraph 1.', 'Paragraph one.'))
      out, status = leeni(dir)
      assert status.success?, out
      refute_match(/xelatex \(2\)/, out, 'the kept .aux makes one pass enough')
    end
  end
end
