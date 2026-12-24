# frozen_string_literal: true

require_relative 'test_env'
require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require 'open3'
require 'rbconfig'

require_relative '../lib/leeni/config'
require_relative '../lib/leeni/utils'
require_relative '../lib/leeni/flattener'
require_relative '../lib/leeni/builder'
require_relative '../lib/leeni/cli_targets'

class TestLaTeXConfigAndConventions < Minitest::Test
  def test_legacy_global_config_is_migrated_without_losing_settings
    Dir.mktmpdir('leeni_config_migration') do |home|
      legacy = File.join(home, '.config', 'latex_it', 'config.jsonc')
      FileUtils.mkdir_p(File.dirname(legacy))
      File.write(legacy, "{\"passes\": 7}\n")

      script = 'require "./lib/leeni/config"; puts LaTeXConfig.load_merged_config.fetch("passes")'
      output, status = Open3.capture2e({ 'HOME' => home }, RbConfig.ruby, '-e', script)

      assert status.success?, output
      assert_equal "7\n", output
      assert_equal File.read(legacy), File.read(File.join(home, '.config', 'leeni', 'config.jsonc'))
    end
  end

  def test_vscode_template_replaces_legacy_recipe_and_task
    Dir.mktmpdir('leeni_vscode_migration') do |dir|
      vscode = File.join(dir, '.vscode')
      FileUtils.mkdir_p(vscode)
      File.write(File.join(vscode, 'tasks.json'), JSON.generate('tasks' => [{ 'label' => 'Build LaTeX (latex_it)' }]))
      File.write(File.join(vscode, 'settings.json'), JSON.generate(
                                                       'latex-workshop.latex.tools' => [{ 'name' => 'latex_it' }],
                                                       'latex-workshop.latex.recipes' => [{ 'name' => 'latex_it' }]
                                                     ))

      LaTeXConfig.create_vscode_template!(dir)

      tasks = JSON.parse(File.read(File.join(vscode, 'tasks.json'))).fetch('tasks')
      settings = JSON.parse(File.read(File.join(vscode, 'settings.json')))
      assert_equal(['Build LaTeX (leeni)'], tasks.map { |task| task.fetch('label') })
      assert_equal(['leeni'], settings.fetch('latex-workshop.latex.tools').map { |tool| tool.fetch('name') })
      assert_equal(['leeni'], settings.fetch('latex-workshop.latex.recipes').map { |recipe| recipe.fetch('name') })
    end
  end

  def test_default_config_keys
    cfg = LaTeXConfig.parse_jsonc(LaTeXConfig::DEFAULT_CONFIG_TEMPLATE)

    assert_includes cfg['exclude_main_tex'], 'prefix*.tex'
    assert_includes cfg['exclude_main_tex'], 'prelim*.tex'
    assert_includes cfg['exclude_main_tex'], 'preamble*.tex'
    assert_includes cfg['exclude_main_tex'], '*.num.tex'
    assert_includes cfg['exclude_main_tex'], 'pratenddefaultcategory.tex'

    assert_includes cfg['exclude_source_tex'], 'styles/*'
    assert_includes cfg['exclude_source_tex'], '*prefix*.tex'

    assert_equal %w[refs bib bibliography], cfg['bib_dirs']
    refute cfg.key?('junk_dir')
    assert_equal false, cfg['auto_mirror_subdirs']
    assert_equal %w[figs fragment], cfg['junk_subdirs']
    assert_equal %w[computer local private], cfg.dig('arxiv', 'strip_host_patterns')
  end

  def test_candidate_tex_files_default_exclusions
    Dir.mktmpdir('leeni_cand_test') do |dir|
      FileUtils.touch(File.join(dir, 'main.tex'))
      FileUtils.touch(File.join(dir, 'prefix.tex'))
      FileUtils.touch(File.join(dir, 'prefix_defs.tex'))
      FileUtils.touch(File.join(dir, 'prelim.tex'))
      FileUtils.touch(File.join(dir, 'preamble.tex'))
      FileUtils.touch(File.join(dir, 'paper.num.tex'))
      FileUtils.touch(File.join(dir, 'pratenddefaultcategory.tex'))
      FileUtils.touch(File.join(dir, 'flycheck_main.tex'))
      FileUtils.touch(File.join(dir, 'main.tex~'))
      FileUtils.touch(File.join(dir, 'main.tex.bak'))

      candidates = LaTeXUtils.candidate_tex_files(dir)
      assert_equal ['main.tex'], candidates
    end
  end

  def test_candidate_tex_files_custom_exclusions
    Dir.mktmpdir('leeni_custom_cand_test') do |dir|
      FileUtils.touch(File.join(dir, 'main.tex'))
      FileUtils.touch(File.join(dir, 'prefix.tex'))
      FileUtils.touch(File.join(dir, 'custom_header.tex'))

      candidates = LaTeXUtils.candidate_tex_files(dir, ['custom*.tex'])
      assert_includes candidates, 'main.tex'
      assert_includes candidates, 'prefix.tex'
      refute_includes candidates, 'custom_header.tex'
    end
  end

  def test_find_main_latex_file_with_defaults
    Dir.mktmpdir('leeni_find_main_test') do |dir|
      File.write(File.join(dir, 'main.tex'), "\\begin{document}\nHello\n\\end{document}\n")
      File.write(File.join(dir, 'prefix.tex'), "\\usepackage{amsmath}\n")
      File.write(File.join(dir, 'preamble.tex'), "\\usepackage{amssymb}\n")

      assert_equal 'main.tex', LaTeXUtils.find_main_latex_file(dir)
    end
  end

  def test_find_main_latex_file_with_configured_main
    Dir.mktmpdir('leeni_find_main_test') do |dir|
      File.write(File.join(dir, 'doc_a.tex'), "\\begin{document}\nA\n\\end{document}\n")
      File.write(File.join(dir, 'doc_b.tex'), "\\begin{document}\nB\n\\end{document}\n")
      File.write(File.join(dir, '.l.jsonc'), "{\n  \"main_file\": \"doc_b.tex\"\n}\n")

      assert_equal 'doc_b.tex', LaTeXUtils.find_main_latex_file(dir)
    end
  end

  def test_find_main_latex_file_ignores_excluded_configured_main
    Dir.mktmpdir('leeni_find_main_test') do |dir|
      File.write(File.join(dir, 'main.tex'), "\\begin{document}\nHello\n\\end{document}\n")
      File.write(File.join(dir, 'prefix.tex'), "\\usepackage{amsmath}\n")
      File.write(File.join(dir, '.l.jsonc'), "{\n  \"main_file\": \"prefix.tex\"\n}\n")

      _out, err = capture_io do
        assert_equal 'main.tex', LaTeXUtils.find_main_latex_file(dir)
      end
      assert_match(/Configured main_file 'prefix.tex' matches exclude_main_tex patterns and was ignored/, err)
    end
  end

  def test_find_main_latex_file_ignores_dot_mainfile
    Dir.mktmpdir('leeni_find_main_test') do |dir|
      File.write(File.join(dir, 'main.tex'), "\\begin{document}\nHello\n\\end{document}\n")
      File.write(File.join(dir, '.mainfile'), "other_doc.tex\n")

      assert_equal 'main.tex', LaTeXUtils.find_main_latex_file(dir)
    end
  end

  def test_set_main_file_command
    Dir.mktmpdir('leeni_set_main_test') do |dir|
      assert LaTeXConfig.set_main_file!('target_paper.tex', scope: :local, dir: dir)
      cfg = LaTeXConfig.load_merged_config(dir)
      assert_equal 'target_paper.tex', cfg['main_file']
    end
  end

  def test_resolve_cli_targets_with_excluded_file
    Dir.mktmpdir('leeni_cli_targets_test') do |dir|
      File.write(File.join(dir, 'main.tex'), "\\begin{document}\nHello\n\\end{document}\n")
      File.write(File.join(dir, 'prefix.tex'), "\\usepackage{amsmath}\n")

      test_obj = Object.new.extend(LatexCLITargets)
      opts = {
        exclude_main_tex: LaTeXUtils::DEFAULT_EXCLUDE_MAIN_PATTERNS,
        main_file: nil,
        force_file: false
      }

      Dir.chdir(dir) do
        _out, err = capture_io do
          targets = test_obj.resolve_cli_targets(['prefix.tex'], opts)
          assert_equal ['main.tex'], targets
        end
        assert_match(/'prefix.tex' matches exclude_main_tex patterns and was ignored/, err)

        opts[:force_file] = true
        _out, err = capture_io do
          targets = test_obj.resolve_cli_targets(['prefix.tex'], opts)
          assert_equal ['prefix.tex'], targets
        end
        assert_empty err
      end
    end
  end

  def test_flattener_clean_host_specific_default
    raw = "\\IfFileExists{computer.tex}{\\input{computer.tex}}{}\n\\IfFileExists{local.tex}{\\input{local}}{}\nKeep this"
    cleaned = LaTeXFlattener.clean_host_specific(raw)
    refute_includes cleaned, 'computer.tex'
    refute_includes cleaned, 'local.tex'
    assert_includes cleaned, 'Keep this'
    # Absence of the pattern is not enough: the previous regex-based
    # implementation deleted only a prefix of the conditional and left stray
    # braces behind, and this test passed on that output.
    assert_equal cleaned.count('{'), cleaned.count('}'), "unbalanced braces: #{cleaned.inspect}"
  end

  def test_flattener_clean_host_specific_custom
    raw = "\\IfFileExists{secret.tex}{\\input{secret}}{}\n\\IfFileExists{computer.tex}{\\input{computer}}{}\nKeep this"
    cleaned = LaTeXFlattener.clean_host_specific(raw, ['secret'])
    refute_includes cleaned, 'secret.tex'
    assert_includes cleaned, 'computer.tex'
    assert_includes cleaned, 'Keep this'
    assert_equal cleaned.count('{'), cleaned.count('}'), "unbalanced braces: #{cleaned.inspect}"
  end

  def test_builder_junk_subdirs_auto_mirroring
    Dir.mktmpdir('leeni_junk_mirror_test') do |dir|
      FileUtils.mkdir_p(File.join(dir, 'sections'))
      FileUtils.mkdir_p(File.join(dir, 'figs'))
      FileUtils.mkdir_p(File.join(dir, 'custom_code'))

      Dir.chdir(dir) do
        builder = LatexBuilder.allocate
        builder.instance_variable_set(:@options, { junk_dir: 'junk', auto_mirror_subdirs: true, junk_subdirs: %w[figs fragment] })
        builder.send(:junk_dir_create)

        assert File.directory?('junk/junk')
        assert File.directory?('junk/figs')
        assert File.directory?('junk/fragment')
        assert File.directory?('junk/sections')
        assert File.directory?('junk/custom_code')
      end
    end
  end

  def test_builder_junk_subdirs_disabled_by_default
    Dir.mktmpdir('leeni_junk_no_mirror_test') do |dir|
      FileUtils.mkdir_p(File.join(dir, 'sections'))
      FileUtils.mkdir_p(File.join(dir, 'figs'))
      FileUtils.mkdir_p(File.join(dir, 'custom_code'))

      Dir.chdir(dir) do
        builder = LatexBuilder.allocate
        builder.instance_variable_set(:@options, { junk_dir: 'junk', auto_mirror_subdirs: false, junk_subdirs: %w[figs fragment] })
        builder.send(:junk_dir_create)

        assert File.directory?('junk/junk')
        assert File.directory?('junk/figs')
        assert File.directory?('junk/fragment')
        refute File.directory?('junk/sections')
        refute File.directory?('junk/custom_code')
      end
    end
  end

  def test_builder_collect_bib_candidates_custom_dirs
    Dir.mktmpdir('leeni_bib_test') do |dir|
      FileUtils.mkdir_p(File.join(dir, 'my_bibs'))
      FileUtils.touch(File.join(dir, 'my_bibs', 'refs.bib'))

      Dir.chdir(dir) do
        builder = LatexBuilder.allocate
        builder.instance_variable_set(:@options, { bib_dirs: ['my_bibs'] })
        files = []
        builder.send(:collect_bib_candidates, 'refs', files)
        assert_equal ['my_bibs/refs.bib'], files
      end
    end
  end

  def test_create_vscode_template_from_scratch
    Dir.mktmpdir('leeni_vscode_test') do |dir|
      tasks_path, settings_path = LaTeXConfig.create_vscode_template!(dir)

      assert File.file?(tasks_path)
      assert File.file?(settings_path)

      tasks_data = JSON.parse(File.read(tasks_path))
      assert_equal '2.0.0', tasks_data['version']
      tasks = tasks_data['tasks']
      assert_equal 1, tasks.length
      task = tasks.first
      assert_equal 'Build LaTeX (leeni)', task['label']
      assert_equal 'l', task['command']
      assert_equal ['--compile'], task['args']
      assert_equal true, task.dig('group', 'isDefault')
      assert_equal 'latex', task.dig('problemMatcher', 'owner')

      settings_data = JSON.parse(File.read(settings_path))
      assert_equal 'leeni', settings_data['latex-workshop.latex.recipe.default']
      assert_equal '%DIR%/junk', settings_data['latex-workshop.latex.outDir']
      assert(settings_data['latex-workshop.latex.tools'].any? { |t| t['name'] == 'leeni' })
      assert(settings_data['latex-workshop.latex.recipes'].any? { |r| r['name'] == 'leeni' })
    end
  end

  def test_create_vscode_template_preserves_existing_configurations
    Dir.mktmpdir('leeni_vscode_merge_test') do |dir|
      vscode_dir = File.join(dir, '.vscode')
      FileUtils.mkdir_p(vscode_dir)

      existing_tasks = {
        'version' => '2.0.0',
        'tasks' => [
          { 'label' => 'Custom Test', 'type' => 'shell', 'command' => 'make test' }
        ]
      }
      File.write(File.join(vscode_dir, 'tasks.json'), JSON.pretty_generate(existing_tasks))

      existing_settings = {
        'editor.tabSize' => 2,
        'latex-workshop.latex.tools' => [
          { 'name' => 'pdflatex', 'command' => 'pdflatex' }
        ]
      }
      File.write(File.join(vscode_dir, 'settings.json'), JSON.pretty_generate(existing_settings))

      LaTeXConfig.create_vscode_template!(dir)

      merged_tasks = JSON.parse(File.read(File.join(vscode_dir, 'tasks.json')))
      labels = merged_tasks['tasks'].map { |t| t['label'] }
      assert_includes labels, 'Custom Test'
      assert_includes labels, 'Build LaTeX (leeni)'
      assert_equal 2, merged_tasks['tasks'].length

      merged_settings = JSON.parse(File.read(File.join(vscode_dir, 'settings.json')))
      assert_equal 2, merged_settings['editor.tabSize']
      tool_names = merged_settings['latex-workshop.latex.tools'].map { |t| t['name'] }
      assert_includes tool_names, 'pdflatex'
      assert_includes tool_names, 'leeni'

      # Idempotency: re-running should not duplicate
      LaTeXConfig.create_vscode_template!(dir)
      reloaded_tasks = JSON.parse(File.read(File.join(vscode_dir, 'tasks.json')))
      assert_equal 2, reloaded_tasks['tasks'].length
    end
  end

  def test_cli_vscode_init_flag
    Dir.mktmpdir('leeni_cli_vscode') do |dir|
      bin = File.expand_path('../leeni', __dir__)
      out, status = Open3.capture2(bin, '--vscode-init', chdir: dir)
      assert_equal 0, status.exitstatus
      assert_includes out, 'Configured VS Code workspace'
      assert File.file?(File.join(dir, '.vscode', 'tasks.json'))
      assert File.file?(File.join(dir, '.vscode', 'settings.json'))
    end
  end

  def test_init_gitignore_creates_new_file
    Dir.mktmpdir('leeni_gi_new') do |dir|
      _target, action = LaTeXConfig.init_gitignore!(dir)
      assert_equal :created, action

      gi = File.join(dir, '.gitignore')
      assert File.file?(gi)
      content = File.read(gi)
      assert_includes content, 'junk/'
      assert_includes content, '.junk/'
      assert_includes content, '*.synctex.gz'
      assert_includes content, '*.aux'
      assert_includes content, '*.bbl'
      assert_includes content, "\n/*.pdf\n"
      refute_match(/^\*\.pdf$/, content)
      LaTeXConfig::GITIGNORE_LATEX_ENTRIES.each { |entry| assert_includes content.lines.map(&:chomp), entry }
    end
  end

  def test_init_gitignore_additive_and_idempotent
    Dir.mktmpdir('leeni_gi_add') do |dir|
      gi = File.join(dir, '.gitignore')
      File.write(gi, "custom_secret.env\n*.aux\njunk/\n")

      _target, action = LaTeXConfig.init_gitignore!(dir)
      assert_equal :updated, action

      content = File.read(gi)
      assert_includes content, 'custom_secret.env'
      assert_includes content, '# Added by leeni --gitignore-init'
      assert_includes content, '.junk/'
      assert_includes content, '*.synctex.gz'

      # junk/ should not be duplicated in the addition block
      added_section = content.split('# Added by leeni --gitignore-init').last
      refute_match(%r{^junk/?$}, added_section)

      # Idempotency: second run when fully populated does not add anything
      _target2, action2 = LaTeXConfig.init_gitignore!(dir)
      assert_equal :unchanged, action2
    end
  end

  def test_junk_dir_defaults_to_xdg_cache_and_allows_local_override
    Dir.mktmpdir('leeni_junk_detect') do |dir|
      Dir.chdir(dir) do
        File.write('paper.tex', "\\documentclass{article}\n")

        builder = LatexBuilder.new('paper.tex', {})
        assert_equal LeeniBuildWorkspace.cache_dir(dir), builder.junk_dir

        builder_cfg = LatexBuilder.new('paper.tex', { config_junk_dir: '.junk' })
        assert_equal '.junk', builder_cfg.junk_dir

        builder_cli = LatexBuilder.new('paper.tex', { junk_dir: '.custom_build' })
        assert_equal '.custom_build', builder_cli.junk_dir

        builder_norm = LatexBuilder.new('paper.tex', { junk_dir: './.junk/' })
        assert_equal '.junk', builder_norm.junk_dir
      end
    end
  end

  def test_cache_key_handles_projects_outside_home_and_symlink_aliases
    Dir.mktmpdir('leeni_cache_keys') do |base|
      project = File.join(base, 'paper')
      alias_path = File.join(base, 'alias')
      FileUtils.mkdir_p(project)
      File.symlink(project, alias_path)
      old_cache = ENV.fetch('XDG_CACHE_HOME', nil)
      ENV['XDG_CACHE_HOME'] = File.join(base, 'cache')

      assert_equal LeeniBuildWorkspace.cache_dir(project), LeeniBuildWorkspace.cache_dir(alias_path)
      assert LeeniBuildWorkspace.cache_dir(project).start_with?(File.join(base, 'cache', 'leeni', 'projects'))
    ensure
      ENV['XDG_CACHE_HOME'] = old_cache
    end
  end

  def test_relative_xdg_cache_home_is_ignored
    previous = ENV.fetch('XDG_CACHE_HOME', nil)
    ENV['XDG_CACHE_HOME'] = 'relative-cache'
    assert_equal File.join(Dir.home, '.cache'), LeeniBuildWorkspace.cache_home
  ensure
    ENV['XDG_CACHE_HOME'] = previous
  end

  def test_config_unset_preserves_jsonc_and_reveals_default
    Dir.mktmpdir('leeni_config_unset') do |dir|
      config = File.join(dir, '.l.jsonc')
      File.write(config, "{\n  // Keep this comment\n  \"junk_dir\": \"junk\",\n  \"passes\": 7\n}\n")

      assert LaTeXConfig.unset_setting!('junk_dir', dir: dir)
      assert_equal 7, LaTeXConfig.load_merged_config(dir)['passes']
      refute LaTeXConfig.parse_jsonc(File.read(File.join(dir, '.l.jsonc'))).key?('junk_dir')
      assert_includes File.read(config), '// Keep this comment'
    end
  end

  def test_config_unset_handles_saved_last_key_and_compact_json
    Dir.mktmpdir('leeni_config_unset_last') do |dir|
      config = File.join(dir, '.l.jsonc')
      File.write(config, "{\"passes\": 7, \"junk_dir\": \"junk\"}\n")
      assert LaTeXConfig.unset_setting!('junk_dir', dir: dir)
      assert_equal({ 'passes' => 7 }, LaTeXConfig.parse_jsonc(File.read(config)))

      File.write(config, "{\"junk_dir\": \"junk\"}\n")
      assert LaTeXConfig.unset_setting!('junk_dir', dir: dir)
      assert_equal({}, LaTeXConfig.parse_jsonc(File.read(config)))
    end
  end

  def test_config_unset_cli_restores_xdg_default
    Dir.mktmpdir('leeni_config_unset_cli') do |dir|
      File.write(File.join(dir, '.l.jsonc'), "{\"junk_dir\": \"junk\"}\n")
      bin = File.expand_path('../leeni', __dir__)
      out, status = Open3.capture2e(bin, '--config-unset', 'junk_dir', chdir: dir)

      assert status.success?, out
      refute LaTeXConfig.parse_jsonc(File.read(File.join(dir, '.l.jsonc'))).key?('junk_dir')
    end
  end

  def test_config_unset_cli_targets_global_file
    Dir.mktmpdir('leeni_config_unset_global') do |home|
      config = File.join(home, '.config', 'leeni', 'config.jsonc')
      FileUtils.mkdir_p(File.dirname(config))
      File.write(config, "{\"junk_dir\": \"junk\", \"passes\": 6}\n")
      bin = File.expand_path('../leeni', __dir__)
      out, status = Open3.capture2e({ 'HOME' => home }, bin, '--config-unset', 'junk_dir', '--global', chdir: home)

      assert status.success?, out
      assert_equal({ 'passes' => 6 }, LaTeXConfig.parse_jsonc(File.read(config)))
    end
  end

  def test_clean_directory_removes_both_junk_and_dot_junk
    Dir.mktmpdir('leeni_clean_both') do |dir|
      Dir.chdir(dir) do
        FileUtils.mkdir_p(['junk', '.junk', 'styles/junk', 'styles/.junk'])
        File.write('junk/temp.aux', 'test')
        File.write('.junk/temp.aux', 'test')
        File.write('styles/junk/s.aux', 'test')
        File.write('styles/.junk/s.aux', 'test')

        LaTeXUtils.clean_directory('.', false)

        refute File.exist?('junk'), 'clean_directory must delete junk/'
        refute File.exist?('.junk'), 'clean_directory must delete .junk/'
        refute File.exist?('styles/junk'), 'clean_directory must delete styles/junk/'
        refute File.exist?('styles/.junk'), 'clean_directory must delete styles/.junk/'
      end
    end
  end

  def test_config_save_junk_dir
    Dir.mktmpdir('leeni_save_junk') do |dir|
      config_file = File.join(dir, '.l.jsonc')
      options = {
        config_save: true,
        explicit_junk_dir: true,
        junk_dir: '.junk'
      }

      success = LaTeXConfig.save_cli_options!(options, dir)
      assert success
      assert File.file?(config_file)
      parsed = LaTeXConfig.load_merged_config(dir)
      assert_equal '.junk', parsed['junk_dir']
    end
  end

  def test_local_config_strips_host_only_and_escaping_paths
    Dir.mktmpdir('leeni_local_trust') do |dir|
      File.write(File.join(dir, '.l.jsonc'), JSON.pretty_generate(
                                               'junk_dir' => '../sibling',
                                               'junk_subdirs' => ['figs', '../../escape'],
                                               'main_file' => '../other.tex',
                                               'bib_dirs' => ['refs', '../../etc'],
                                               'bib_fix_sources' => ['/etc//'],
                                               'cache_days' => 1,
                                               'revtex4' => { 'enabled' => true, 'texmf_dirs' => ['/etc'] },
                                               'zip' => { 'include' => ['extra/*.txt', '/**/*'] }
                                             ))
      cfg = nil
      capture_io { cfg = LaTeXConfig.load_merged_config(dir) }
      assert_nil cfg['junk_dir']
      assert_equal ['figs'], cfg['junk_subdirs']
      assert_nil cfg['main_file']
      assert_equal ['refs'], cfg['bib_dirs']
      assert_equal [], cfg['bib_fix_sources']
      assert_equal 10, cfg['cache_days']
      assert_equal [], cfg.dig('revtex4', 'texmf_dirs')
      assert_equal ['extra/*.txt'], cfg.dig('zip', 'include')
    end
  end

  def test_parse_jsonc_handles_non_object_and_directory_config
    Dir.mktmpdir('leeni_bad_cfg') do |dir|
      capture_io do
        assert_equal({}, LaTeXConfig.parse_jsonc('[]'))
        assert_equal({}, LaTeXConfig.parse_jsonc('null'))
      end
      Dir.mkdir(File.join(dir, '.l.jsonc'))
      cfg = LaTeXConfig.load_merged_config(dir)
      assert_kind_of Hash, cfg
    end
  end

  def test_build_workspace_resolve_rejects_symlink_and_ancestor
    skip 'symlinks' if Gem.win_platform?
    Dir.mktmpdir('leeni_ws_sym') do |dir|
      real_proj = File.join(dir, 'real_proj')
      link_proj = File.join(dir, 'link_proj')
      FileUtils.mkdir_p(real_proj)
      File.symlink(real_proj, link_proj)
      assert_raises(SystemExit) { capture_io { LeeniBuildWorkspace.resolve(link_proj, '.') } }
      File.symlink(real_proj, File.join(real_proj, 'junk'))
      assert_raises(SystemExit) { capture_io { LeeniBuildWorkspace.resolve(real_proj, 'junk') } }
    end
  end
end
