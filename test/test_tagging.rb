#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative 'test_env'
require_relative 'leeni_test_support'

# --tag-on / --tag-off ("tagging" in the config, off by default): an untagged
# build adds tagging=off to the document's \DocumentMetadata and drops LaTeX's
# math tagging for unicode-math, whose \frac uses LuaTeX's \Ustack.
class TestTagging < LeeniTestBase
  PAPER = <<~'TEX'
    \DocumentMetadata{lang=en-US,tagging=on}
    \documentclass{article}
    \usepackage{amsmath,unicode-math}
    \begin{document}\[ \frac{a}{b} \]\end{document}
  TEX

  def parse(cfg, argv)
    options = LatexCLI.build_default_options(cfg, 'l', [])
    LatexCLI.normalize_argv!(argv)
    LatexCLI.build_option_parser(options).parse!(argv)
    options
  end

  def test_flags_and_config_key
    refute parse({}, [])[:tagging]
    assert parse({ 'tagging' => true }, [])[:tagging]
    assert parse({}, %w[--tag-on])[:tagging]
    refute parse({ 'tagging' => true }, %w[--tag-off])[:tagging]
  end

  def test_config_save_parsed_options_including_tagging_and_profile
    Dir.mktmpdir('leeni_save_more') do |dir|
      options = parse({}, %w[--config-save --tag-on --final --no-draft-passes --no-lock --no-color
                             --alert-hbox 30 --whatever-pt 1.5 --mirror-subdirs])
      saved = nil
      capture_io { saved = LaTeXConfig.save_cli_options!(options, dir) }
      assert saved
      parsed = LaTeXConfig.parse_jsonc(File.read(File.join(dir, '.l.jsonc')))
      expected = { 'tagging' => true, 'final' => true, 'draft_passes' => false, 'lock' => false, 'color' => false,
                   'alert_overfull_pt' => 30.0, 'whatever_overfull_pt' => 1.5, 'auto_mirror_subdirs' => true }
      assert_equal expected, parsed.slice(*expected.keys)
      assert_equal false, parsed['relatex_synctex'], 'an option not given keeps its template default'
    end
  end

  def test_only_untagged_passes_carry_the_hook
    Dir.mktmpdir('leeni-tagging-') do |dir|
      Dir.chdir(dir) do
        File.write('paper.tex', PAPER)
        assert_includes pass_input('paper.tex').last, 'tagging=off'
        refute_includes pass_input('paper.tex', tagging: true).last, 'tagging=off'
      end
    end
  end

  def pass_input(*args)
    b = legacy_builder(*args)
    b.instance_variable_set(:@latex_flags, [])
    b.send(:build_latex_pass_cmd)
  end

  def build(dir, engine, **options)
    Dir.chdir(dir) do
      b = legacy_builder('paper.tex', { engine: engine, force: true }.merge(options))
      status = nil
      out, err = capture_io do
        status = b.run! ? nil : 1
      rescue SystemExit => e
        status = e.status
      end
      [status, strip_ansi(out + err), `pdfinfo paper.pdf 2>/dev/null`[/^Tagged:\s*(\w+)/, 1]]
    end
  end

  def test_untagged_xelatex_builds_tagged_unicode_math_paper_and_tag_on_tags_it
    skip 'needs xelatex, lualatex and pdfinfo' unless %w[xelatex lualatex pdfinfo].all? { |c| LaTeXUtils.command_available?(c) }
    Dir.mktmpdir('leeni-tagging-') do |dir|
      File.write(File.join(dir, 'paper.tex'), PAPER)
      status, out, tagged = build(dir, 'xelatex')
      assert_nil status, out
      refute_includes out, 'Ustack'
      assert_equal 'no', tagged
      status, out, tagged = build(dir, 'lualatex', tagging: true)
      assert_nil status, out
      assert_equal 'yes', tagged
    end
  end
end
