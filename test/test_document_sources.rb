#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative 'test_env'
require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require_relative 'leeni_test_support'

# The document's sources are the files the TeX pass read (its .fls), and a
# diagnostic may only point into one of them.
class TestDocumentSources < LeeniTestBase
  # A project with a main file, an \input chapter, an unread draft and a build
  # directory; the .fls lists what a pass over main.tex would read.
  def in_project
    Dir.mktmpdir('leeni_doc_sources') do |dir|
      Dir.chdir(dir) do
        FileUtils.mkdir_p(%w[ch drafts junk sys])
        %w[main.tex ch/one.tex drafts/old.tex junk/main.aux junk/main.bbl sys/article.cls].each do |f|
          File.write(f, "%\n")
        end
        File.symlink('ch', 'alias')
        File.write('junk/main.fls', <<~FLS)
          PWD #{File.expand_path('.')}
          INPUT #{File.expand_path('sys/article.cls')}
          INPUT main.tex
          INPUT ./ch/one.tex
          INPUT junk/main.aux
          INPUT junk/main.bbl
          OUTPUT junk/main.log
        FLS
        yield LeeniDocumentSources.load('junk/main.fls', junk_dir: 'junk')
      end
    end
  end

  def test_tex_files_are_the_project_sources_the_pass_read
    in_project { |sources| assert_equal %w[main.tex ch/one.tex], sources.tex_files }
  end

  def test_locations_must_be_files_the_pass_read
    in_project do |sources|
      %w[main.tex ./ch/one.tex alias/one.tex main.bbl junk/main.aux].each { |f| assert sources.allows?(f), f }
      assert sources.allows?(File.expand_path('sys/article.cls'))
      refute sources.allows?('drafts/old.tex')
      refute sources.allows?('missing.tex')
    end
  end

  def test_tool_files_and_unplaced_messages_are_outside_the_rule
    in_project do |sources|
      [nil, '', './bibliography', 'refs.bib', 'main.blg', 'main.pdf'].each { |f| assert sources.allows?(f), f.inspect }
    end
  end

  def test_no_recorder_file_or_one_older_than_the_pass_gives_nothing
    in_project do
      assert_nil LeeniDocumentSources.load('junk/none.fls', junk_dir: 'junk')
      File.utime(Time.now - 60, Time.now - 60, 'junk/main.fls')
      assert_nil LeeniDocumentSources.load('junk/main.fls', junk_dir: 'junk', pass_started_at: Time.now)
      refute_nil LeeniDocumentSources.load('junk/main.fls', junk_dir: 'junk', pass_started_at: Time.now - 120)
      File.write('junk/main.fls', "PWD #{Dir.pwd}\n")
      assert_nil LeeniDocumentSources.load('junk/main.fls', junk_dir: 'junk')
    end
  end

  # Mixes in the diagnostics with the project's build directory.
  class Diagnostics
    include LaTeXDiagnostics

    def initialize
      @filename = 'main.tex'
      @bfilename = 'main'
      @junk_dir = 'junk'
      @options = { color: false }
    end
  end

  def analysis_with(item)
    Leeni::DiagnosticAnalysis.new(errors: [], alerts: [], warnings: [item], whatevers: [], error_count: 0,
                                  brace_errors: [])
  end

  def foreign_warning = { file: 'drafts/old.tex', line: 7, line_str: '7', text: 'Warning: overfull', tier: 'warnings' }

  def test_a_location_outside_the_sources_raises_in_strict_mode
    in_project do
      assert_raises(LeeniDocumentSources::ForeignLocation) do
        Diagnostics.new.confine_to_document_sources!(analysis_with(foreign_warning))
      end
    end
  end

  def test_otherwise_the_location_is_dropped_and_the_message_says_why
    in_project do
      item = foreign_warning
      with_env(LeeniDocumentSources::STRICT_ENV => nil) do
        Diagnostics.new.confine_to_document_sources!(analysis_with(item))
      end
      assert_equal LeeniDocumentSources::UNPLACED_FILE, item[:file]
      assert_nil item[:line]
      assert_includes item[:text], 'leeni could not place this message'
      refute_includes item[:formatted], 'old.tex'
    end
  end

  def test_fuzz3_encoding_nul_and_tilde_guards
    Dir.mktmpdir('leeni_doc_sources_fuzz3') do |dir|
      Dir.chdir(dir) do
        File.write('a.tex', "%\n")
        File.binwrite('junk.fls', "PWD /bad\0dir\nPWD #{dir}\nINPUT bad\xFF.tex\nINPUT bad\0.tex\nINPUT a.tex\n")
        sources = LeeniDocumentSources.load('junk.fls', junk_dir: 'junk')
        refute_nil sources
        assert_equal ['a.tex'], sources.tex_files
        refute sources.allows?("a\0b.tex")
        refute sources.allows?('~nosuchuser_xyz/foo.tex')
      end
    end
  end

  def test_class_helpers_read_inputs_project_relative_and_resolve_source_file
    Dir.mktmpdir('leeni_doc_sources_helpers') do |dir|
      Dir.chdir(dir) do
        FileUtils.mkdir_p(%w[sub junk])
        File.write('main.tex', "%\n")
        File.write('sub/fig.eps', "%\n")
        File.write('junk/main.aux', "%\n")
        File.write('junk/main.fls', "PWD #{dir}\nINPUT main.tex\nINPUT ./sub/fig.eps\nINPUT bad\0.tex\n")

        assert_equal ['main.tex', './sub/fig.eps'], LeeniDocumentSources.read_inputs('junk/main.fls', expand: false)
        assert_equal [File.join(dir, 'main.tex'), File.join(dir, 'sub/fig.eps')],
                     LeeniDocumentSources.read_inputs('junk/main.fls', root: dir)
        assert_equal 'sub/fig.eps', LeeniDocumentSources.project_relative('sub/fig.eps', junk_dir: 'junk')
        assert_nil LeeniDocumentSources.project_relative('junk/main.aux', junk_dir: 'junk')
        assert_equal 'main.tex', LeeniDocumentSources.resolve_source_file(' "main.tex" ')
        assert_equal 'main.tex', LeeniDocumentSources.resolve_source_file('/nonexistent/main.tex')
        assert_nil LeeniDocumentSources.resolve_source_file('/nonexistent/missing.tex')
        assert_match LeeniDocumentSources::FIGURE_EXT_PATTERN, 'plot.eps'
        assert_equal %w[a.tex],
                     LeeniDocumentSources.filter_tex_candidates(%w[a.tex a.tex main.tex styles/x.tex],
                                                                patterns: %w[styles/*], exclude_file: 'main.tex')
      end
    end
  end

  def with_env(vars)
    saved = vars.keys.to_h { |k| [k, ENV.fetch(k, nil)] }
    vars.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
    yield
  ensure
    saved.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
  end
end
