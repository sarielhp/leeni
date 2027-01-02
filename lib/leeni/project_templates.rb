# frozen_string_literal: true

# ==============================================================================
# lib/leeni/project_templates.rb
#
# Default JSONC config, VS Code LaTeX Workshop, and .gitignore templates.
# Extracted from lib/leeni/config.rb.
# ==============================================================================

require 'fileutils'
require 'json'
require_relative 'platform'

module LeeniProjectTemplates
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

      // Stop a LaTeX pass after this many errors; 0: compile to the end (--max-errors).
      // -a, --raw and --score always compile to the end.
      "max_errors": 20,

      // Run makeindex on target when .idx changes (--[no-]index)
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

  def self.create_local_template!(dir = '.')
    local_path = File.join(dir, '.l.jsonc')
    if File.exist?(local_path) || File.symlink?(local_path)
      warn " -- Local config already exists: #{local_path}"
      return
    end

    LeeniPlatform.atomic_write(local_path, DEFAULT_CONFIG_TEMPLATE)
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

  def self.parse_json_file(path, parser)
    return {} unless File.file?(path)

    content = File.read(path)
    data = parser ? parser.call(content) : JSON.parse(content)
    data.is_a?(Hash) ? data : {}
  end

  def self.write_vscode_tasks!(vscode_dir, parser: nil)
    tasks_file = File.join(vscode_dir, 'tasks.json')
    raise Errno::ELOOP, "Refusing to write VS Code config through symlink: #{tasks_file}" if File.symlink?(tasks_file)

    data = parse_json_file(tasks_file, parser)
    data['version'] ||= '2.0.0'
    raw_tasks = data['tasks'].is_a?(Array) ? data['tasks'] : []
    tasks = raw_tasks.reject { |t| t.is_a?(Hash) && [VSCODE_TASK_LABEL, 'Build LaTeX (latex_it)'].include?(t['label']) }
    tasks << default_vscode_task
    data['tasks'] = tasks
    LeeniPlatform.safe_write_under(File.dirname(vscode_dir), File.join(File.basename(vscode_dir), 'tasks.json'),
                                   "#{JSON.pretty_generate(data)}\n")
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

  def self.write_vscode_settings!(vscode_dir, parser: nil)
    settings_file = File.join(vscode_dir, 'settings.json')
    raise Errno::ELOOP, "Refusing to write VS Code config through symlink: #{settings_file}" if File.symlink?(settings_file)

    data = parse_json_file(settings_file, parser)

    raw_tools = data['latex-workshop.latex.tools'].is_a?(Array) ? data['latex-workshop.latex.tools'] : []
    data['latex-workshop.latex.tools'] = merge_vscode_tool(raw_tools)

    raw_recipes = data['latex-workshop.latex.recipes'].is_a?(Array) ? data['latex-workshop.latex.recipes'] : []
    data['latex-workshop.latex.recipes'] = merge_vscode_recipe(raw_recipes)

    data['latex-workshop.latex.recipe.default'] = VSCODE_TOOL_NAME
    data['latex-workshop.latex.outDir'] = '%DIR%/junk'
    data['latex-workshop.latex.autoClean.run'] = 'never'
    data['latex-workshop.latex.autoBuild.cleanAndRetry.enabled'] = false
    data['latex-workshop.view.pdf.viewer'] ||= 'tab'

    LeeniPlatform.safe_write_under(File.dirname(vscode_dir), File.join(File.basename(vscode_dir), 'settings.json'),
                                   "#{JSON.pretty_generate(data)}\n")
    settings_file
  end

  def self.create_vscode_template!(dir = '.', parser: nil)
    vscode_dir = File.join(dir, '.vscode')
    raise Errno::ELOOP, "Refusing to write VS Code config through symlink: #{vscode_dir}" if File.symlink?(vscode_dir)

    FileUtils.mkdir_p(vscode_dir)

    tasks_path = write_vscode_tasks!(vscode_dir, parser: parser)
    settings_path = write_vscode_settings!(vscode_dir, parser: parser)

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
end
