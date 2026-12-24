#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative 'test_env'
require_relative 'leeni_test_support'
require 'fileutils'
require 'json'
require 'tmpdir'

# Regression tests for Commit 10: JSONC persistence safety (backslash escapes,
# trailing comments, zip.styles_inject scoping, LOCAL_CONFIG_CANDIDATES), CLI
# parsing edge cases (-etex, --zip-name --foo, -fB refs.bib, pure -h over
# --config-init), validation of clashes/engine/theme, doctor helpers, and
# per-target local config.
class TestCliAndConfigHardening < LeeniTestBase
  def setup
    super
    @dir = Dir.mktmpdir('leeni-c10-')
  end

  def teardown
    FileUtils.rm_rf(@dir) if @dir
    super
  end

  def test_jsonc_update_handles_backslashes_trailing_comments_and_zip_section
    cfg = "{\n  \"engine\": \"xelatex\" // comment\n}\n"
    updated = LaTeXConfig.update_jsonc_key(cfg, 'main_file', 'a\\1\\&b.tex')
    parsed = LaTeXConfig.parse_jsonc(updated)
    assert_equal 'a\\1\\&b.tex', parsed['main_file']

    nested = LaTeXConfig.update_nested_jsonc_key("{\n  \"zip\": {\n    \"flat\": false\n  }\n}\n", 'zip', 'styles_inject', true)
    parsed_nested = LaTeXConfig.parse_jsonc(nested)
    assert_equal true, parsed_nested.dig('zip', 'styles_inject')
    refute parsed_nested.key?('styles_inject')
  end

  def test_save_cli_options_respects_existing_leeni_jsonc_and_new_savable_keys
    Dir.chdir(@dir) do
      File.write('.leeni.jsonc', "{\n  \"engine\": \"xelatex\"\n}\n")
      opts = {
        config_save: true, config_scope: :local,
        explicit_context_lines: true, context_lines: 4,
        explicit_timeout: true, timeout: 90,
        explicit_bib: true, bib: false,
        explicit_help_style: true, help_style: 'lines'
      }
      capture_io { assert LaTeXConfig.save_cli_options!(opts, '.') }
      refute File.exist?('.l.jsonc'), 'should update existing .leeni.jsonc rather than creating .l.jsonc'
      parsed = LaTeXConfig.parse_jsonc(File.read('.leeni.jsonc'))
      assert_equal 4, parsed['context_lines']
      assert_equal 90, parsed['timeout']
      assert_equal false, parsed['bib']
      assert_equal 'lines', parsed['help_style']
    end
  end

  def test_cli_parsing_edge_cases_and_strict_engine_validation
    refute LatexCLI.packaging_flag?('-etex')
    assert LatexCLI.packaging_flag?('-ft')
    assert LatexCLI.packaging_flag?('-Z')

    parser = LatexCLI.build_option_parser({})
    argv = ['--zip-name', '--weird.zip', 'paper.tex']
    LatexCLI.reject_abbreviations!(argv, parser)

    bib_argv = %w[-fB refs.bib paper.tex]
    LatexCLI.normalize_argv!(bib_argv)
    assert_equal %w[-f --bib-extract --bib-name refs.bib paper.tex], bib_argv

    opts = LatexCLI.build_default_options({}, 'l', [])
    p2 = LatexCLI.build_option_parser(opts)
    assert_raises(OptionParser::InvalidArgument) { p2.parse!(%w[-e bogus paper.tex]) }
  end

  def test_help_wins_over_config_init_and_report_reclaims_bare_stem
    Dir.chdir(@dir) do
      opts = LatexCLI.build_default_options({}, 'l', [])
      p1 = LatexCLI.build_option_parser(opts)
      p1.parse!(%w[--config-init -h])
      assert opts[:config_init]
      assert opts[:show_help]
      refute File.exist?('.l.jsonc'), '--config-init must not create file during parse!'

      File.write('paper.tex', "\\documentclass{article}\\begin{document}x\\end{document}\n")
      rep_opts = { report: 'paper' }
      rep_argv = []
      LatexCLI.reclaim_report_target!(rep_opts, rep_argv)
      assert_equal 'basic', rep_opts[:report]
      assert_equal ['paper.tex'], rep_argv
    end
  end

  def test_doctor_helpers_and_per_target_local_config
    %w[zip unzip pdftoppm relatex kpsewhich].each do |tool|
      assert_includes LeeniDoctor::HELPERS, tool
    end

    sub = File.join(@dir, 'sub')
    FileUtils.mkdir_p(sub)
    File.write(File.join(sub, 'paper.tex'), "\\documentclass{article}\\begin{document}x\\end{document}\n")
    File.write(File.join(sub, '.l.jsonc'), "{\n  \"engine\": \"lualatex\",\n  \"passes\": 7\n}\n")

    Dir.chdir(@dir) do
      base = LatexCLI.build_default_options({}, 'l', [])
      merged = LatexCLI.apply_target_local_config(File.join(sub, 'paper.tex'), base)
      assert_equal 'lualatex', merged[:config_engine]
      assert_equal 7, merged[:passes]
    end
  end
end
