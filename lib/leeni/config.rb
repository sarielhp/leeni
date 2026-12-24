# frozen_string_literal: true

# ==============================================================================
# lib/leeni/config.rb
#
# JSONC configuration loader and template generator for leeni.
# Supports ~/.config/leeni/config.jsonc and project-level .l.jsonc overrides.
# ==============================================================================

require 'fileutils'
require 'json'
require_relative 'build_workspace'

module LaTeXConfig
  CONFIG_DIR = File.expand_path('~/.config/leeni')
  GLOBAL_CONFIG_FILE = File.join(CONFIG_DIR, 'config.jsonc')
  LEGACY_GLOBAL_CONFIG_FILE = File.expand_path('~/.config/latex_it/config.jsonc')
  LOCAL_CONFIG_CANDIDATES = ['.l.jsonc', '.leeni.jsonc', '.latex_it.jsonc'].freeze

  DEFAULT_CONFIG_TEMPLATE = <<~JSONC
    {
      // =========================================================================
      // leeni Global Configuration File
      // Location: ~/.config/leeni/config.jsonc
      //
      // Project-level overrides can be placed in .l.jsonc (or .leeni.jsonc).
      // CLI flags always override settings defined here.
      // =========================================================================

      // LaTeX engine: "xelatex" (default), "lualatex", or "pdflatex".
      // Left unset here on purpose. Engine precedence is:
      //   --engine / symlink personality  >  "% !TEX program =" magic comment
      //   >  this key  >  xelatex
      // Hardcoding it here made the magic comment unreachable.
      // "engine": "xelatex",

      // Explicit main document file to compile in this directory
      // "main_file": "paper.tex",

      // Maximum compilation passes (1-10, default: 5)
      "passes": 5,

      // Draft mode (no PDF) for a pass certain to be followed by another, such as
      // the pass before biber/bibtex on a fresh build; the last pass is always
      // regular (--[no-]draft-passes).
      "draft_passes": false,

      // Run makeindex on target when .idx changes (-I / --[no-]index)
      "index": false,

      // Only update target PDF if extracted text content changed (requires pdftotext)
      "update_on_diff": false,

      // lualatex: a background `relatex synctex` swaps in a verified word-level SyncTeX
      // (--[no-]relatex-synctex; off without relatex on PATH; see l --synctex-status).
      "relatex_synctex": false,

      // With relatex_synctex and lualatex: leeni's passes run xelatex, relatex replaces
      // the PDF with its LuaLaTeX one (--[no-]xelatex-preview); if xelatex fails, a lualatex
      // rerun that works keeps its PDF and fails with xelatex's errors.
      "xelatex_preview": false,

      // Tagged PDF (--tag-on/--tag-off); off adds tagging=off to \\DocumentMetadata (faster).
      "tagging": false,

      // Display execution timing diagnostics per pass (-T / --time)
      "time": false,

      // Display raw, unfiltered compiler output without diagnostic filtering (-r / --raw)
      "raw": false,

      // Print exact external subprocess commands and environment overrides (--trace)
      "trace": false,

      // Terminal color output: true (force), false (disable), or null (auto-detect)
      "color": null,

      // Terminal OSC 8 clickable file/line hyperlinks: true (force), false (disable), or null (auto-detect)
      "links": null,

      // Diagnostic color theme: "blush" (default), "catppuccin", "tokyo-night", "dracula", "nord", "ansi"
      "theme": "blush",

      // Help screen visual style: "plain" (default, standard Unix style) or "lines" (subdued horizontal dividers)
      "help_style": "plain",

      // Lockfile concurrency protection
      "lock": true,

      // Treat compilation warnings as fatal errors (-W / --werror)
      "werror": false,

      // Final-build profile (--final): undefined references and citations are
      // errors, draft leftovers (\includeonly, draft, showkeys, ...) are alerts
      "final": false,

      // Legacy REVTeX 4.0 compatibility files. Installed files are used only
      // for compiler subprocesses; project sources are never modified.
      "revtex4": {
        "enabled": true,
        "texmf_dirs": []
      },

      // Format warnings/errors for Emacs AUCTeX integration
      "emacs": false,

      // Overfull \\hbox threshold (in pt) to promote to Alert (default: 24.0)
      "alert_overfull_pt": 24.0,

      // Overfull \\hbox threshold (in pt) to demote to Whatever (default: 2.5)
      "whatever_overfull_pt": 2.5,

      // Diagnostic tier suppression (by default only Whatevers are suppressed)
      "suppress_whatevers": true,
      "suppress_warnings": false,
      "suppress_alerts": false,

      // Persistently downgrade selected diagnostic categories from alert to warning.
      // Example: ["type3_font", "inverted_label", "overfull_hbox_alert"]
      "alert_as_warning": [],

      // Filename patterns ignored when auto-detecting the main .tex document
      "exclude_main_tex": [
        "prefix*.tex",
        "prelim*.tex",
        "preamble*.tex",
        "*.num.tex",
        "pratenddefaultcategory.tex"
      ],

      // Patterns excluded from brace checking and diagnostic source scans
      "exclude_source_tex": [
        "styles/*",
        "macros/*",
        "pkg/*",
        "packages/*",
        "*prefix*.tex",
        "*preamble*.tex",
        "*macros*.tex",
        "*styles*.tex"
      ],

      // Directories searched for bibliography (.bib) files (in addition to root)
      "bib_dirs": ["refs", "bib", "bibliography"],

      // Files or directories l --bib-fix searches before BIBINPUTS, highest
      // priority first. A candidate from here wins any conflict outright.
      "bib_fix_sources": [],

      // Build artifact directory. Unset uses $XDG_CACHE_HOME/leeni/projects/.
      // Set junk_dir to junk for project-local compatibility.

      // Days without a build after which a project's cached build directory is
      // removed (once a day, after a build, or with l --doctor prune); 0 keeps
      // idle projects forever. Directories of deleted projects always go.
      "cache_days": 10,

      // Automatically mirror project subdirectories into the build directory for nested inputs
      "auto_mirror_subdirs": false,

      // Additional subdirectories inside the build directory to pre-create
      "junk_subdirs": ["figs", "fragment"],

      // Portable Zip Bundling Settings (invoked via `l -z`)
      "zip": {
        // When true, harvested style files are placed in styles/ and \\input@path
        // is injected into the packaged .tex file.
        // When false (default), harvested styles sit in the archive root.
        "styles_inject": false,

        // Additional figure source file extensions to auto-discover
        "fig_sources": [".fig", ".ipe", ".svg", ".asy", ".gp", ".gnuplot", ".py", ".R"],

        // Supplementary files or glob patterns to always bundle in this project
        "include": []
      },

      // arXiv Submission Preparation Settings (invoked via `l --arxiv`)
      "arxiv": {
        // Automatically bundle local biblatex files to prevent version mismatch
        "bundle_biblatex": true,

        // Strip private comments (% ...) from the flattened source.
        // Inlining of \\input and \\include is not optional: the staging and
        // verification pipeline assumes a single self-contained .tex file.
        "strip_comments": true,

        // Verify package in isolated /tmp sandbox before completing
        "verify": true,

        // Render and compare every PDF page during arXiv verification
        "visual_verify": true,

        // Default comments string for submission (e.g. page count, conference details)
        "comments": null,

        // File patterns in \\IfFileExists{...} stripped during flattening
        "strip_host_patterns": ["computer", "local", "private"]
      }
    }
  JSONC

  def self.ensure_global_config_exists!
    return if File.exist?(GLOBAL_CONFIG_FILE)

    FileUtils.mkdir_p(CONFIG_DIR)
    content = File.file?(LEGACY_GLOBAL_CONFIG_FILE) ? File.read(LEGACY_GLOBAL_CONFIG_FILE) : DEFAULT_CONFIG_TEMPLATE
    File.binwrite(GLOBAL_CONFIG_FILE, content)
  rescue StandardError
    # Silently ignore if unable to create in restricted environments
  end

  def self.global_config_file
    return GLOBAL_CONFIG_FILE if File.file?(GLOBAL_CONFIG_FILE)
    return LEGACY_GLOBAL_CONFIG_FILE if File.file?(LEGACY_GLOBAL_CONFIG_FILE)

    GLOBAL_CONFIG_FILE
  end

  def self.create_local_template!(dir = '.')
    local_path = File.join(dir, '.l.jsonc')
    if File.exist?(local_path)
      warn " -- Local config already exists: #{local_path}"
      return
    end

    File.binwrite(local_path, DEFAULT_CONFIG_TEMPLATE)
    puts "Created local configuration file: #{local_path}"
  end

  VSCODE_TASK_LABEL = 'Build LaTeX (leeni)'
  VSCODE_TOOL_NAME = 'leeni'

  def self.default_vscode_task
    {
      'label' => VSCODE_TASK_LABEL,
      'type' => 'shell',
      'command' => 'l',
      'args' => ['--compile'],
      'group' => {
        'kind' => 'build',
        'isDefault' => true
      },
      'presentation' => {
        'reveal' => 'silent',
        'panel' => 'shared',
        'revealProblems' => 'onProblem'
      },
      'problemMatcher' => {
        'owner' => 'latex',
        'fileLocation' => ['relative', '${workspaceFolder}'],
        'pattern' => {
          'regexp' => '^((?:[A-Za-z]:)?[^:]+):(\\d+)(?::(\\d+))?:\\s+(error|warning|alert|note):\\s+(.*)$',
          'file' => 1,
          'line' => 2,
          'column' => 3,
          'severity' => 4,
          'message' => 5
        }
      }
    }
  end

  def self.write_vscode_tasks!(vscode_dir)
    tasks_file = File.join(vscode_dir, 'tasks.json')
    data = File.file?(tasks_file) ? parse_jsonc(File.read(tasks_file)) : {}
    data = {} unless data.is_a?(Hash)
    data['version'] ||= '2.0.0'
    raw_tasks = data['tasks'].is_a?(Array) ? data['tasks'] : []
    tasks = raw_tasks.reject { |t| t.is_a?(Hash) && [VSCODE_TASK_LABEL, 'Build LaTeX (latex_it)'].include?(t['label']) }
    tasks << default_vscode_task
    data['tasks'] = tasks
    File.binwrite(tasks_file, "#{JSON.pretty_generate(data)}\n")
    tasks_file
  end

  def self.merge_vscode_tool(tools)
    filtered = tools.reject { |t| t.is_a?(Hash) && [VSCODE_TOOL_NAME, 'latex_it'].include?(t['name']) }
    filtered << { 'name' => VSCODE_TOOL_NAME, 'command' => 'l', 'args' => ['--vscode-lw', '%DOC%'], 'env' => {} }
  end

  def self.merge_vscode_recipe(recipes)
    filtered = recipes.reject { |r| r.is_a?(Hash) && [VSCODE_TOOL_NAME, 'latex_it'].include?(r['name']) }
    filtered << { 'name' => VSCODE_TOOL_NAME, 'tools' => [VSCODE_TOOL_NAME] }
  end

  def self.write_vscode_settings!(vscode_dir)
    settings_file = File.join(vscode_dir, 'settings.json')
    data = File.file?(settings_file) ? parse_jsonc(File.read(settings_file)) : {}
    data = {} unless data.is_a?(Hash)

    raw_tools = data['latex-workshop.latex.tools'].is_a?(Array) ? data['latex-workshop.latex.tools'] : []
    data['latex-workshop.latex.tools'] = merge_vscode_tool(raw_tools)

    raw_recipes = data['latex-workshop.latex.recipes'].is_a?(Array) ? data['latex-workshop.latex.recipes'] : []
    data['latex-workshop.latex.recipes'] = merge_vscode_recipe(raw_recipes)

    data['latex-workshop.latex.recipe.default'] = VSCODE_TOOL_NAME
    data['latex-workshop.latex.outDir'] = '%DIR%/junk'
    data['latex-workshop.latex.autoClean.run'] = 'never'
    data['latex-workshop.latex.autoBuild.cleanAndRetry.enabled'] = false
    data['latex-workshop.view.pdf.viewer'] ||= 'tab'

    File.binwrite(settings_file, "#{JSON.pretty_generate(data)}\n")
    settings_file
  end

  def self.create_vscode_template!(dir = '.')
    vscode_dir = File.join(dir, '.vscode')
    FileUtils.mkdir_p(vscode_dir)

    tasks_path = write_vscode_tasks!(vscode_dir)
    settings_path = write_vscode_settings!(vscode_dir)

    puts "Configured VS Code workspace in #{vscode_dir}:"
    puts "  - #{tasks_path} (Default build task: Ctrl+Shift+B / Cmd+Shift+B)"
    puts "  - #{settings_path} (LaTeX Workshop tool, recipe, and outDir)"
    [tasks_path, settings_path]
  end

  # Every rule --gitignore-init makes sure .gitignore has, in the order they
  # are appended; DEFAULT_GITIGNORE_TEMPLATE has each of them, with comments.
  GITIGNORE_LATEX_ENTRIES = %w[
    junk/
    .junk/
    **/junk/
    *.synctex.gz
    *.synctex(busy)
    *.aux
    *.bbl
    *.blg
    *.log
    *.out
    *.toc
    *.thm
    *.vtc
    *.fls
    *.fdb_latexmk
    *.bcf
    *.run.xml
    *.rel
    *-blx.bib
    *.nav
    *.snm
    *.vrb
    *.idx
    *.ind
    *.ilg
    /*.pdf
    old_ver_*.zip
    refs/backup/
    .auctex-auto/
    auto/
    prv/
    tmp_overleaf/
    _region_.tex
    **/old/
    .git_useless/
    tempg/
    u/
    snapshot/
    does_not_work/
    x
    err
    !**/figs/**/*.pdf
  ].freeze

  DEFAULT_GITIGNORE_TEMPLATE = <<~GITIGNORE
    # ==============================================================================
    # leeni build isolation
    # ==============================================================================
    junk/
    .junk/
    **/junk/
    *.synctex.gz
    *.synctex(busy)

    # ==============================================================================
    # Standard LaTeX auxiliary files (latexmk / auxiliary engine noise)
    # ==============================================================================
    *.aux
    *.bbl
    *.blg
    *.log
    *.out
    *.toc
    *.thm
    *.vtc
    *.fls
    *.fdb_latexmk
    *.bcf
    *.run.xml
    *.rel
    *-blx.bib
    *.nav
    *.snm
    *.vrb
    *.idx
    *.ind
    *.ilg

    # Compiled PDFs in the paper's directory only; PDFs in subdirectories
    # (figures) stay tracked.
    /*.pdf

    # Backups of the originals written by leeni -I (--make-indep)
    old_ver_*.zip
    refs/backup/

    # Folding and editor-specific (Emacs/AUCTeX)
    .auctex-auto/
    auto/
    prv/
    tmp_overleaf/
    _region_.tex

    # Old versions and scratch directories
    **/old/
    .git_useless/
    tempg/
    u/
    snapshot/
    does_not_work/
    x
    err

    # Editor and OS noise
    *~
    *.swp
    .DS_Store

    # Figures under figs/ are sources: keep them even when *.pdf is ignored.
    !**/figs/**/*.pdf
  GITIGNORE

  def self.init_gitignore!(dir = '.')
    target = File.join(dir, '.gitignore')
    raise Errno::ELOOP, "Refusing to modify symlinked #{target}" if File.symlink?(target)

    unless File.exist?(target)
      LeeniPlatform.atomic_write(target, DEFAULT_GITIGNORE_TEMPLATE)
      puts "      Created #{target} with standard leeni and LaTeX ignore rules."
      return [target, :created]
    end
    existing_lines = File.read(target).lines.map(&:strip)
    normalized_existing = existing_lines.map { |l| l.delete_prefix('/').delete_suffix('/') }
    missing = GITIGNORE_LATEX_ENTRIES.reject { |e| normalized_existing.include?(e.delete_prefix('/').delete_suffix('/')) }
    if missing.empty?
      puts "      #{target} is already up-to-date."
      return [target, :unchanged]
    end
    addition = "\n# Added by leeni --gitignore-init\n#{missing.join("\n")}\n"
    LeeniPlatform.atomic_write(target, File.binread(target) + addition)
    puts "      Updated #{target} (+#{missing.size} #{missing.size == 1 ? 'entry' : 'entries'} added)."
    [target, :updated]
  end

  def self.update_jsonc_key(content, key, val)
    json_val = if val.is_a?(String)
                 val.to_json
               else
                 (val.nil? ? 'null' : val.to_s)
               end
    key_pattern = /^[ \t]*"#{Regexp.escape(key)}"\s*:\s*(?:"(?:[^"\\]|\\.)*"|true|false|null|-?\d+(?:\.\d+)?)/

    return content.sub(key_pattern, "  \"#{key}\": #{json_val}") if content =~ key_pattern

    comment_pattern = %r{^[ \t]*//\s*"#{Regexp.escape(key)}"\s*:\s*(?:"(?:[^"\\]|\\.)*"|true|false|null|-?\d+(?:\.\d+)?),?}
    return content.sub(comment_pattern, "  \"#{key}\": #{json_val},") if content =~ comment_pattern

    content.sub(/(?<=\S)(\s*\}\s*\z)/) do |match|
      prev_char = content[0...content.rindex(match)].strip[-1]
      prefix = ['{', ','].include?(prev_char) ? '' : ",\n"
      "#{prefix}  \"#{key}\": #{json_val}\n}"
    end
  end

  def self.save_settings!(settings, target_file)
    FileUtils.mkdir_p(File.dirname(target_file))
    # Read raw (not text mode), so a CRLF file stays CRLF on Windows when written back.
    content = File.exist?(target_file) ? File.read(target_file, mode: 'rb:UTF-8') : DEFAULT_CONFIG_TEMPLATE.dup

    settings.each do |k, v|
      if k == 'zip' && v.is_a?(Hash)
        v.each { |zk, zv| content = update_jsonc_key(content, zk, zv) }
      else
        content = update_jsonc_key(content, k, v)
      end
    end

    File.binwrite(target_file, content)
    true
  rescue StandardError => e
    warn " -- Warning: Could not persist settings to #{target_file}: #{e.message}"
    false
  end

  # [set when the option was given, config key, option holding the value]
  SAVABLE_CLI_MAPPINGS = [
    %i[explicit_index index index], %i[engine_explicit engine engine], %i[explicit_passes passes passes],
    %i[explicit_update_on_diff update_on_diff update_on_diff],
    %i[explicit_relatex_synctex relatex_synctex relatex_synctex],
    %i[explicit_xelatex_preview xelatex_preview xelatex_preview], %i[explicit_tagging tagging tagging],
    %i[explicit_draft_passes draft_passes draft_passes], %i[explicit_final final final],
    %i[explicit_time time time], %i[explicit_raw raw raw], %i[explicit_trace trace trace],
    %i[explicit_werror werror werror], %i[explicit_emacs emacs emacs], %i[explicit_help_style help_style help_style],
    %i[theme_arg theme theme_arg], %i[explicit_color color color], %i[explicit_link links link],
    %i[explicit_lock lock lock], %i[explicit_alert_hbox alert_overfull_pt alert_overfull_pt],
    %i[explicit_whatever_pt whatever_overfull_pt whatever_overfull_pt],
    %i[explicit_mirror_subdirs auto_mirror_subdirs auto_mirror_subdirs],
    %i[explicit_junk_dir junk_dir junk_dir], %i[explicit_styles_inject styles_inject inject_styles],
    %i[main_file_explicit main_file main_file]
  ].map { |flag, key, option| [flag, key.to_s, option] }.freeze

  UNSETTABLE_KEYS = SAVABLE_CLI_MAPPINGS.map { |mapping| mapping[1] }.reject { |key| key == 'styles_inject' }.freeze

  def self.set_main_file!(file, scope: :local, dir: '.')
    local_name = LOCAL_CONFIG_CANDIDATES.find { |name| File.file?(File.join(dir, name)) } || '.l.jsonc'
    target_file = scope == :global ? GLOBAL_CONFIG_FILE : File.join(dir, local_name)
    success = save_settings!({ 'main_file' => file }, target_file)
    puts Rainbow(" -- Saved main_file = '#{file}' to #{scope} configuration: #{target_file}").green if success
    success
  end

  def self.unset_setting!(key, scope: :local, dir: '.')
    unless UNSETTABLE_KEYS.include?(key)
      warn "leeni: cannot unset unknown setting: #{key}"
      return false
    end

    local_name = LOCAL_CONFIG_CANDIDATES.find { |name| File.file?(File.join(dir, name)) } || '.l.jsonc'
    file = scope == :global ? GLOBAL_CONFIG_FILE : File.join(dir, local_name)
    unless File.file?(file)
      warn "leeni: configuration file does not exist: #{file}"
      return false
    end

    content = File.read(file, mode: 'rb:UTF-8') # raw, as save_settings! reads it
    unless JSON.parse(strip_comments(content)).key?(key)
      puts "#{key} is already unset in #{file}"
      return true
    end

    changed = remove_jsonc_setting(content, key)
    unless changed
      puts "#{key} is already unset in #{file}"
      return true
    end

    JSON.parse(strip_comments(changed))
    File.binwrite(file, changed)
    puts "Unset #{key} in #{file}"
    true
  rescue JSON::ParserError => e
    warn "leeni: refusing to write invalid JSONC after unsetting #{key}: #{e.message}"
    false
  end

  def self.remove_jsonc_setting(content, key)
    quoted = Regexp.escape(key)
    value = '(?:"(?:[^"\\\\]|\\\\.)*"|true|false|null|-?\\d+(?:\\.\\d+)?)'
    line = %r{^[ \t]*"#{quoted}"[ \t]*:[ \t]*#{value}[ \t]*,?[ \t]*(?://[^\n]*)?\n?}
    return remove_trailing_comma(content.sub(line, '')) if content.match?(line)

    after_comma = /,[ \t]*"#{quoted}"[ \t]*:[ \t]*#{value}/
    return content.sub(after_comma, '') if content.match?(after_comma)

    before_comma = /"#{quoted}"[ \t]*:[ \t]*#{value}[ \t]*,/
    return content.sub(before_comma, '') if content.match?(before_comma)

    sole_value = /"#{quoted}"[ \t]*:[ \t]*#{value}/
    return content.sub(sole_value, '') if content.match?(sole_value)

    nil
  end

  def self.remove_trailing_comma(content)
    content.sub(/,([ \t]*(?:(?:\/\/[^\n]*)?\n[ \t]*)*}\s*\z)/, '\\1')
  end

  def self.extract_savable_settings(options)
    settings = {}
    SAVABLE_CLI_MAPPINGS.each do |flag_key, config_key, option|
      next unless options[flag_key]

      val = options[option]
      if config_key == 'styles_inject'
        settings['zip'] = { 'styles_inject' => val }
      else
        settings[config_key] = val
      end
    end
    settings
  end

  def self.save_cli_options!(options, dir = '.')
    return false unless options[:config_save]

    scope = options[:config_scope] || :local
    target_file = scope == :global ? GLOBAL_CONFIG_FILE : File.join(dir, '.l.jsonc')
    settings = extract_savable_settings(options)

    if settings.empty?
      warn ' -- Warning: --config-save specified but no configurable options were provided.'
      return false
    end

    success = save_settings!(settings, target_file)
    if success && !options[:score]
      saved_keys = settings.keys.map { |k| k == 'zip' ? 'styles_inject' : k }.join(', ')
      puts Rainbow(" -- Saved #{saved_keys} to #{scope} configuration: #{target_file}").green
    end
    success
  end

  def self.save_global_theme!(new_theme, config_file = GLOBAL_CONFIG_FILE)
    ensure_global_config_exists! if config_file == GLOBAL_CONFIG_FILE
    save_settings!({ 'theme' => new_theme }, config_file)
  end

  def self.skip_comment(content, i, len)
    if content[i, 2] == '//'
      content.index("\n", i) || len
    elsif content[i, 2] == '/*'
      end_idx = content.index('*/', i + 2)
      end_idx ? end_idx + 2 : len
    end
  end

  # Removes comments and trailing commas in a single pass that tracks string
  # boundaries. Two defects lived here before:
  #
  #   * `escaped` was recomputed for the current character before the
  #     close-quote test, so when c == '"' the expression `!escaped && c ==
  #     '\\'` was always false and the `!escaped` guard was always true. An
  #     escaped \" therefore ended the string, and a following // or /* ate the
  #     rest of the file. Since a parse failure returns {}, a single \" in one
  #     value discarded the user's entire configuration. An even number of \"
  #     re-synchronised by accident, which made the failure look random.
  #
  #   * Trailing commas were removed afterwards with a gsub over the whole
  #     document, so a comma inside a string value that preceded } or ] was
  #     deleted too. arxiv.comments is free text that reaches the metadata file
  #     the user pastes into the arXiv form.
  def self.strip_comments(content)
    state = { in_string: false, escaped: false, pending_comma: nil }
    out = []
    i = 0
    len = content.length

    i = scan_jsonc_char(content, i, len, out, state) while i < len
    out << ',' if state[:pending_comma]
    out.join
  end

  # Returns the index to continue scanning from.
  def self.scan_jsonc_char(content, i, len, out, state)
    c = content[i]
    if state[:in_string]
      scan_inside_string(c, out, state)
      return i + 1
    end

    skip_to = skip_comment(content, i, len)
    return skip_to if skip_to

    flush_pending_comma(c, out, state)
    scan_outside_string(c, out, state)
    i + 1
  end

  def self.scan_inside_string(c, out, state)
    out << c
    if state[:escaped]
      state[:escaped] = false
    elsif c == '\\'
      state[:escaped] = true
    elsif c == '"'
      state[:in_string] = false
    end
  end

  # A comma is held back until the next significant character is known: if that
  # turns out to be } or ] the comma was trailing and is dropped.
  def self.flush_pending_comma(c, out, state)
    return unless state[:pending_comma]
    return if c.match?(/\s/)

    out << ',' unless ['}', ']'].include?(c)
    state[:pending_comma] = nil
  end

  def self.scan_outside_string(c, out, state)
    if c == ','
      state[:pending_comma] = true
    elsif c == '"'
      state[:in_string] = true
      out << c
    else
      out << c
    end
  end

  def self.parse_jsonc(content)
    return {} if content.nil? || content.strip.empty?

    parsed = JSON.parse(strip_comments(content))
    return parsed if parsed.is_a?(Hash)

    warn ' -- Warning: JSONC config root must be a JSON object; using defaults.'
    {}
  rescue JSON::ParserError => e
    warn " -- Warning: Could not parse JSONC config (#{e.message}); using defaults."
    {}
  rescue StandardError
    {}
  end

  def self.load_merged_config(dir = '.')
    ensure_global_config_exists!

    base_cfg = parse_jsonc(DEFAULT_CONFIG_TEMPLATE)
    global_cfg = File.file?(global_config_file) ? parse_jsonc(File.read(global_config_file)) : {}
    merged_global = deep_merge(base_cfg, global_cfg)

    local_cfg = load_local_config(dir)
    deep_merge(merged_global, LeeniBuildWorkspace.sanitize_local_config(local_cfg, dir))
  end

  def self.load_local_config(dir)
    found = LOCAL_CONFIG_CANDIDATES.map { |c| File.join(dir, c) }.find { |p| File.file?(p) }
    found ? parse_jsonc(File.read(found)) : {}
  end

  def self.deep_merge(hash1, hash2)
    merged = hash1.dup
    hash2.each do |k, v|
      merged[k] = if v.is_a?(Hash) && merged[k].is_a?(Hash)
                    deep_merge(merged[k], v)
                  else
                    v
                  end
    end
    merged
  end

  def self.active_config_info(dir = '.')
    local_found = LOCAL_CONFIG_CANDIDATES.find { |c| File.file?(File.join(dir, c)) }
    local_path = local_found ? File.join(dir, local_found) : nil

    {
      global_file: global_config_file,
      global_exists: File.file?(global_config_file),
      local_file: local_path,
      merged_config: load_merged_config(dir)
    }
  end

  def self.format_active_config(dir = '.', scope: nil)
    info = active_config_info(dir)
    if scope == :global
      return [
        '# =========================================================================',
        '# Global leeni Configuration',
        '# =========================================================================',
        "# Global file: #{info[:global_file]} (#{info[:global_exists] ? 'loaded' : 'not found'})",
        '',
        info[:global_exists] ? File.read(info[:global_file]) : JSON.pretty_generate(parse_jsonc(DEFAULT_CONFIG_TEMPLATE))
      ].join("\n")
    elsif scope == :local
      return [
        '# =========================================================================',
        '# Local leeni Configuration',
        '# =========================================================================',
        "# Local file: #{info[:local_file] ? "#{info[:local_file]} (loaded)" : 'none (no .l.jsonc found)'}",
        '',
        info[:local_file] ? File.read(info[:local_file]) : "{}\n"
      ].join("\n")
    end

    lines = [
      '# =========================================================================',
      '# Active leeni Configuration',
      '# =========================================================================',
      "# Global file: #{info[:global_file]} (#{info[:global_exists] ? 'loaded' : 'not found'})",
      "#  Local file: #{info[:local_file] ? "#{info[:local_file]} (loaded)" : 'none'}",
      "# Build directory: #{LeeniBuildWorkspace.resolve(dir, info[:merged_config]['junk_dir'])}",
      '',
      JSON.pretty_generate(info[:merged_config])
    ]
    lines.join("\n")
  end
end
