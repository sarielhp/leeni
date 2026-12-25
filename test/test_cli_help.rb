# frozen_string_literal: true

require_relative 'test_env'
require_relative 'leeni_test_support'

# The condensed help has a hard size limit. It sits in the fast tier so a new
# option listed there fails while editing, not at release time.
class TestCLIHelp < LeeniTestBase
  def test_help_flag
    stdout, status = Open3.capture2(BIN, '-h')
    assert status.success?, "Expected exit code 0, got: #{status.exitstatus}"
    assert stdout.lines.count <= 25, "Expected -h to be strictly <= 25 lines, got #{stdout.lines.count}"
    assert_includes stdout, 'Usage: l [options]'
    assert_includes stdout, 'Common Options:'
    assert_includes stdout, '-e, --engine ENGINE'
    assert_includes stdout, '-u, --single-pass'
    assert_includes stdout, '-f, --force'
    assert_includes stdout, '-c, --clean'
    assert_includes stdout, '-x, --explain'
    assert_includes stdout, '-E, --examples'
    assert_includes stdout, '--help-all'
    assert_includes stdout, '-h, --help'

    # Verify options demoted to -H are not in condensed help
    refute_includes stdout, '-m, --main'
    refute_includes stdout, '--update-if-changed'
    refute_includes stdout, '-z, --zip'
    refute_includes stdout, '-t, --verify'
    refute_includes stdout, '-W, --werror'
    refute_includes stdout, '--arxiv'

    # Verify shortcuts and no-ops are not present in condensed help output
    refute_includes stdout, '--lua'
    refute_match(/(^|\s)--xe\b(?!latex-preview)/, stdout)
    refute_includes stdout, '--pdflatex'
    refute_includes stdout, '--fast'
    refute_includes stdout, '--pdf'

    # Verify redundant aliases are not present in help output
    refute_includes stdout, '--one-pass'
    refute_includes stdout, '--quick'
    refute_includes stdout, '--find-main'
    refute_includes stdout, '--file'
    refute_includes stdout, '--lualatex'
    refute_match(/--xelatex(?!-preview)/, stdout)
    refute_includes stdout, '--update-on-diff'
    refute_includes stdout, '--diff'
    refute_includes stdout, '--test'
    refute_includes stdout, '--env-free'
    refute_includes stdout, '--envfree'
    refute_includes stdout, '--agent'
    refute_includes stdout, '--copy-subdirs'
  end

  def test_help_all_covers_every_declared_long_option
    parser = LatexCLI.build_option_parser({})
    manual = LaTeXHelpManual.render
    missing = parser.top.long.keys.reject do |key|
      base = key.delete_prefix('no-')
      manual.include?("--#{key}") || manual.include?("--[no-]#{base}")
    end
    assert_empty missing, "Options missing from -H manual: #{missing.sort.join(', ')}"
  end

  def test_readme_relative_doc_links_exist
    root = File.expand_path('..', __dir__)
    readme = File.read(File.join(root, 'README.md'))
    broken = readme.scan(/\]\(([^)#]+)(?:#[^)]*)?\)/).flatten.reject do |target|
      target.start_with?('http://', 'https://', 'mailto:', '/') || File.exist?(File.expand_path(target, root))
    end
    assert_empty broken, "Broken relative links in README.md: #{broken.join(', ')}"
  end

  def test_option_specs_enforce_anti_alias_and_config_invariants
    longs = LeeniOptionSpecs::ALL.map(&:long)
    assert_equal longs.uniq, longs, 'Duplicate canonical long flags in LeeniOptionSpecs'

    shorts = LeeniOptionSpecs::ALL.filter_map(&:short)
    assert_equal shorts.uniq, shorts, 'Duplicate short flags in LeeniOptionSpecs'
    shorts.each do |short|
      assert_match(/\A-(?:[A-Za-z]|cc)\z/, short, "Invalid short flag #{short}")
    end

    LeeniOptionSpecs::ALL.each do |spec|
      desc = spec.desc.respond_to?(:call) ? spec.desc.call : spec.desc
      refute_empty desc.to_s.strip, "Missing description for #{spec.long}"
      assert spec.explicit, "Savable option #{spec.long} must declare an explicit marker" if spec.config_key
      if spec.long.start_with?('--no-')
        assert(spec.value == true || spec.apply, "Fixed --no-* flag #{spec.long} must set value: true (OptionParser passes false)")
      end
    end
  end
end
