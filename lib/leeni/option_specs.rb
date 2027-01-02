# frozen_string_literal: true

# ==============================================================================
# lib/leeni/option_specs.rb
#
# Single declarative source of truth for leeni's CLI options, option-parser
# wiring, savable/unsettable config mappings, packaging flags, trailing-newline
# suppression, and --config-save clash metadata.
# ==============================================================================

module LeeniOptionSpecs
  Spec = Struct.new(
    :group, :long, :short, :arg, :type, :allowed, :key, :value, :explicit,
    :config_key, :config_section, :packaging, :no_trailing_newline,
    :clashes_with_config_save, :custom_switch, :desc, :apply,
    keyword_init: true
  )

  GROUPS = [
    [:pass, '  Pass Control & Compilation:'],
    [:target, '  Output Management & Cleaning:'],
    [:diag, '  Diagnostics & Error Filtering:'],
    [:bundle, '  Paper Bundling, Bibliography & Portability:'],
    [:env, '  Environment, Theming & Configuration:'],
    [:arxiv, nil],
    [:general, 'General Options:']
  ].freeze

  def self.spec(group, long, desc, **attrs)
    Spec.new(group: group, long: long, desc: desc, **attrs).freeze
  end

  PASS_SPECS = [
    spec(:pass, '--force', 'Force an initial compilation run unconditionally (bypasses build cache)',
         short: '-f', key: :force),
    spec(:pass, '--force-file', 'Force using specified .tex file even if it matches exclude_main_tex',
         key: :force_file),
    spec(:pass, '--single-pass', 'Execute a single LaTeX pass only (no BibTeX/Biber or convergence passes)',
         short: '-u', key: :single_pass),
    spec(:pass, '--passes',
         -> { "Maximum number of compilation passes (1-#{LaTeXUtils::MAX_PASSES}, default: #{LaTeXUtils::DEFAULT_PASSES})" },
         short: '-n', arg: 'NUM', type: Integer, key: :passes, explicit: :explicit_passes, config_key: 'passes',
         apply: ->(o, v) { o.merge!(passes: v.clamp(1, LaTeXUtils::MAX_PASSES), explicit_passes: true) }),
    spec(:pass, '--[no-]bib', 'Explicitly enable or skip bibliography pass (default: auto-detect)',
         short: '-b', key: :bib, explicit: :explicit_bib, config_key: 'bib'),
    spec(:pass, '--[no-]index', 'Run makeindex pass when .idx changes (default: false or config)',
         key: :index, explicit: :explicit_index, config_key: 'index'),
    spec(:pass, '--[no-]draft-passes', 'Skip PDF output on passes certain to be followed by another (default: off)',
         key: :draft_passes, explicit: :explicit_draft_passes, config_key: 'draft_passes'),
    spec(:pass, '--engine', 'Compiler engine: x (xelatex), l (lualatex), or p (pdflatex)',
         short: '-e', arg: 'ENGINE', key: :engine, explicit: :engine_explicit, config_key: 'engine',
         apply: ->(o, v) { o.merge!(engine: LaTeXUtils.normalize_engine(v, strict: true), engine_explicit: true) }),
    spec(:pass, '--timeout', 'Maximum execution timeout allowed per pass in seconds',
         arg: 'SECONDS', type: Integer, key: :timeout, explicit: :explicit_timeout, config_key: 'timeout'),
    spec(:pass, '--max-errors',
         -> { "Stop a LaTeX pass after NUM errors (0: never; default: #{LeeniErrorLimit::DEFAULT}; -a, -r and -s run to the end)" },
         arg: 'NUM', type: Integer, key: :max_errors, explicit: :explicit_max_errors, config_key: 'max_errors',
         apply: ->(o, v) { o.merge!(max_errors: [v, 0].max, explicit_max_errors: true) }),
    spec(:pass, '--time', 'Show execution wall-clock time breakdown per compilation pass',
         short: '-T', key: :time, explicit: :explicit_time, config_key: 'time')
  ].freeze

  TARGET_SPECS = [
    spec(:target, '--clean', 'Clean build cache and regenerable root artifacts before compilation',
         short: '-c', key: :clean),
    spec(:target, '--clean-only', 'Clean auxiliary files in directory and exit without building',
         short: '-C', key: :clean_only, clashes_with_config_save: true),
    spec(:target, '--junk-dir', 'Directory for build artifacts (default: $XDG_CACHE_HOME/leeni/projects)',
         arg: 'DIR', key: :junk_dir, explicit: :explicit_junk_dir, config_key: 'junk_dir'),
    spec(:target, '--no-export', 'Leave the working tree untouched: outputs stay in the build directory',
         key: :no_export, value: true),
    spec(:target, '--update-if-changed', 'Only replace target PDF if extracted text changed (prevents viewer reloads)',
         key: :update_on_diff, explicit: :explicit_update_on_diff, config_key: 'update_on_diff'),
    spec(:target, '--[no-]relatex-synctex', 'With lualatex, let a background relatex replace the SyncTeX with a word-level one',
         key: :relatex_synctex, explicit: :explicit_relatex_synctex, config_key: 'relatex_synctex'),
    spec(:target, '--[no-]xelatex-preview', 'With --relatex-synctex, build a XeLaTeX preview that relatex replaces with its LuaLaTeX PDF',
         key: :xelatex_preview, explicit: :explicit_xelatex_preview, config_key: 'xelatex_preview'),
    spec(:target, '--tag-on', "Tagged build: keep the document's \\DocumentMetadata tagging (slow; config: tagging)",
         key: :tagging, value: true, explicit: :explicit_tagging, config_key: 'tagging'),
    spec(:target, '--tag-off', 'Untagged build (the default): leeni turns \\DocumentMetadata tagging off',
         key: :tagging, value: false, explicit: :explicit_tagging),
    spec(:target, '--synctex-status', 'Show whether the background relatex SyncTeX run is alive, with its log tail, and exit',
         key: :synctex_status, no_trailing_newline: true),
    spec(:target, '--[no-]mirror-subdirs', 'Mirror project subdirectories into build directory (default: false)',
         key: :auto_mirror_subdirs, explicit: :explicit_mirror_subdirs, config_key: 'auto_mirror_subdirs')
  ].freeze

  DIAG_SPECS = [
    spec(:diag, '--raw', 'Print raw compiler stdout/stderr during compilation passes',
         short: '-r', key: :raw, explicit: :explicit_raw, config_key: 'raw'),
    spec(:diag, '--explain', 'Display boxed plain-English explanations and fixes for diagnostics on first occurrence',
         short: '-x', key: :explain),
    spec(:diag, '--all', 'Show all diagnostics across all tiers (including Whatevers and Warnings)',
         short: '-a', key: :all,
         apply: lambda { |o, _|
           o.merge!(all: true, suppress_whatevers: false, suppress_warnings: false, suppress_alerts: false, errors_only: false)
         }),
    spec(:diag, '--[no-]badges', 'Display visual severity badges/emojis for all diagnostics (default: on)',
         key: :badges),
    spec(:diag, '--werror', 'Treat compilation warnings as fatal errors and exit with non-zero status',
         short: '-W', key: :werror, explicit: :explicit_werror, config_key: 'werror'),
    spec(:diag, '--final',
         'Final-build profile: undefined references and citations, stale builds and oversized floats are errors; ' \
         'draft leftovers are alerts (implied by -z and --arxiv)',
         key: :final, explicit: :explicit_final, config_key: 'final'),
    spec(:diag, '--errors-only', 'Suppress alerts, warnings and Whatevers; only errors cause diagnostic failure',
         key: :errors_only,
         apply: lambda { |o, _|
           o.merge!(suppress_alerts: true, suppress_warnings: true, suppress_whatevers: true,
                    all: false, errors_only: true, werror: false, explicit_werror: true)
         }),
    spec(:diag, '--score', 'Quiet mode: suppress stdout and print only numeric error/alert/warning counts',
         short: '-s', key: :score, no_trailing_newline: true),
    spec(:diag, '--verbose', 'Verbose output mode (show raw overfull hbox snippet text and resolution steps)',
         short: '-v', key: :verbose),
    spec(:diag, '--trace', 'Print exact external subprocess commands, working directory, and environment overrides',
         key: :trace, explicit: :explicit_trace, config_key: 'trace'),
    spec(:diag, '--alert-hbox', 'Overfull hbox threshold in points to classify as Alert (default: 24.0)',
         arg: 'PT', type: Float, key: :alert_overfull_pt, explicit: :explicit_alert_hbox, config_key: 'alert_overfull_pt',
         apply: ->(o, v) { o.merge!(alert_overfull_pt: v.to_f, explicit_alert_hbox: true) }),
    spec(:diag, '--whatever-pt', 'Overfull hbox threshold in points to classify as Whatever (default: 2.5)',
         arg: 'PT', type: Float, key: :whatever_overfull_pt, explicit: :explicit_whatever_pt, config_key: 'whatever_overfull_pt',
         apply: ->(o, v) { o.merge!(whatever_overfull_pt: v.to_f, explicit_whatever_pt: true) }),
    spec(:diag, '--context', 'Show NUM lines of surrounding source context for diagnostics',
         arg: 'NUM', type: Integer, key: :context_lines, explicit: :explicit_context_lines, config_key: 'context_lines',
         apply: ->(o, v) { o.merge!(context_lines: v.to_i, explicit_context_lines: true) }),
    spec(:diag, '--analyze-log',
         'Analyze an existing LaTeX log file (or stdin with "-" / piped input) without compiling',
         arg: '[FILE]', key: :analyze_log, no_trailing_newline: true, clashes_with_config_save: true,
         apply: ->(o, v) { o[:analyze_log] = v || '-' }),
    spec(:diag, '--diagnostics',
         'Show saved diagnostics from the last build without recompiling',
         key: :diagnostics_only, no_trailing_newline: true, clashes_with_config_save: true)
  ].freeze

  BUNDLE_SPECS = [
    spec(:bundle, '--zip', 'Create a self-contained portable zip archive of paper, styles, and figures',
         short: '-z', key: :zip, packaging: true, clashes_with_config_save: true),
    spec(:bundle, '--zip-alone',
         'Convert the paper as -I does, then zip it after an isolated rebuild with no errors or alerts and matching PDF',
         short: '-Z', key: :zip_alone, packaging: true, clashes_with_config_save: true,
         apply: ->(o, _) { o.merge!(zip_alone: true, zip: true, inject_styles: true, verify: true, force: true) }),
    spec(:bundle, '--sandbox', 'After building, rebuild from an isolated copy with --no-env (kept in the cache) and compare the PDFs',
         key: :sandbox, clashes_with_config_save: true,
         apply: ->(o, _) { o.merge!(sandbox: true, inject_styles: true) }),
    spec(:bundle, '--zip-flat', 'Create a self-contained portable zip archive with inlined/flattened .tex',
         key: :zip_flat, packaging: true, clashes_with_config_save: true,
         apply: ->(o, _) { o.merge!(zip: true, zip_flat: true) }),
    spec(:bundle, '--verify', 'Check the zip contents in the cache sandbox with --no-env before zipping them',
         short: '-t', key: :verify, packaging: true, clashes_with_config_save: true,
         apply: ->(o, _) { o.merge!(verify: true, zip: true) }),
    spec(:bundle, '--zip-name', 'Specify custom output filename for generated zip archive',
         arg: 'NAME', key: :zip_name, packaging: true, clashes_with_config_save: true,
         apply: ->(o, v) { o.merge!(zip: true, zip_name: v) }),
    spec(:bundle, '--bib-extract', 'Extract cited bibliography entries into local .bib file (default: <doc>.bib)',
         short: '-B', key: :bib_extract, clashes_with_config_save: true),
    spec(:bundle, '--bib-name', 'Specify custom output filename for extracted bibliography',
         arg: 'NAME', key: :bib_extract_name, clashes_with_config_save: true,
         apply: ->(o, v) { o.merge!(bib_extract: true, bib_extract_name: v) }),
    spec(:bundle, '--bib-fix', 'Build; add missing entries and @string macros to the local .bib from bib_fix_sources and BIBINPUTS',
         key: :bib_fix, clashes_with_config_save: true),
    spec(:bundle, '--bib-missing', 'Build; print only the keys of cited entries missing from the bibliography (regular output on errors)',
         key: :bib_missing, no_trailing_newline: true, clashes_with_config_save: true),
    spec(:bundle, '--make-indep',
         'Convert the paper in place to compile with --no-env: copy external styles to styles/, ' \
         'extract cited entries to <doc>.bib; originals saved in archive/old_ver_yy_mm_dd_hh_mm.zip',
         short: '-I', key: :make_indep, clashes_with_config_save: true),
    spec(:bundle, '--figs-archive-unused',
         'Build; move files under figs/ the paper does not read (keeping sources of used figures) ' \
         'and emptied directories to archive/figs/',
         key: :figs_archive_unused, clashes_with_config_save: true),
    spec(:bundle, '--dry-run', 'With -I, --bib-fix or --figs-archive-unused: show the changes without making them',
         key: :dry_run),
    spec(:bundle, '--[no-]styles-inject', 'Enable or disable isolating harvested styles into styles/ and injecting \input@path',
         key: :inject_styles, explicit: :explicit_styles_inject, config_key: 'styles_inject', config_section: 'zip')
  ].freeze

  ENV_SPECS = [
    spec(:env, '--[no-]color', 'Enable or disable colored terminal output (default: auto)',
         key: :color, explicit: :explicit_color, config_key: 'color'),
    spec(:env, '--[no-]link', 'Enable or disable clickable terminal hyperlinks (default: auto-detect)',
         key: :link, explicit: :explicit_link, config_key: 'links'),
    spec(:env, '--theme', 'Set diagnostic color theme (e.g. blush, catppuccin, or "+1" to cycle)',
         arg: 'THEME', key: :theme_arg, explicit: :theme_arg, config_key: 'theme'),
    spec(:env, '--theme-list', 'List available diagnostic color themes with previews and exit',
         key: :list_themes, no_trailing_newline: true),
    spec(:env, '--[no-]lock', 'Enable or disable lockfile concurrency protection (default: enabled)',
         key: :lock, explicit: :explicit_lock, config_key: 'lock'),
    spec(:env, '--no-env', 'Reset environment variables used by LaTeX/BibTeX/Biber',
         key: :no_env, value: true),
    spec(:env, '--emacs', 'Format warnings/errors for Emacs AUCTeX integration (suppress line prefixes)',
         key: :emacs, explicit: :explicit_emacs, config_key: 'emacs',
         apply: ->(o, _) { o.merge!(emacs: true, emacs_explicit: true, explicit_emacs: true) }),
    spec(:env, '--compile', 'Format diagnostics in GNU standard compiler format (file:line:col: severity: message)',
         short: '-cc', key: :compile, custom_switch: true, no_trailing_newline: true),
    spec(:env, '--llm', 'Format diagnostics for LLMs and AI agents (plaintext, folded warnings, silent success)',
         key: :llm, no_trailing_newline: true,
         apply: ->(o, _) { o.merge!(llm: true, compile: true, color: false, link: false) }),
    spec(:env, '--json', 'Output structured compilation and diagnostic results as JSON',
         key: :json, no_trailing_newline: true,
         apply: ->(o, _) { o.merge!(json: true, compile: true, color: false, link: false) }),
    spec(:env, '--config-init', 'Create a local .l.jsonc configuration template in the current directory and exit',
         key: :config_init, no_trailing_newline: true, clashes_with_config_save: true),
    spec(:env, '--set-main-file', 'Set main LaTeX document in local .l.jsonc configuration and exit',
         arg: 'FILE', key: :set_main_file, clashes_with_config_save: true),
    spec(:env, '--report',
         'Write a problem-report bundle for the document (diagnostics, build logs, environment; ' \
         'LEVEL "full" adds the sources) and exit',
         arg: '[LEVEL]', key: :report, clashes_with_config_save: true,
         apply: ->(o, v) { o[:report] = v || 'basic' }),
    spec(:env, '--doctor',
         'Report engines, helper tools, cache state and quarantined builds and exit; ' \
         'TARGET names a case to show, "clear" removes the cases, "prune" removes stale build directories',
         arg: '[TARGET]', key: :doctor, no_trailing_newline: true, clashes_with_config_save: true,
         apply: ->(o, v) { o[:doctor] = v || true }),
    spec(:env, '--config-show', 'Show active configuration sources and resolved settings and exit',
         key: :show_config, no_trailing_newline: true),
    spec(:env, '--config-save', 'Save specified CLI option choices to configuration file (default: local .l.jsonc)',
         key: :config_save),
    spec(:env, '--config-unset', 'Remove a saved setting from local or global configuration and exit',
         arg: 'KEY', key: :config_unset, clashes_with_config_save: true),
    spec(:env, '--global', 'Target global configuration (~/.config/leeni/config.jsonc) for config operations',
         key: :config_scope, value: :global),
    spec(:env, '--local', 'Target local configuration (./.l.jsonc) for config operations (default)',
         key: :config_scope, value: :local),
    spec(:env, '--vscode-init', 'Create VS Code tasks.json and settings.json in .vscode/ and exit',
         key: :vscode_init, no_trailing_newline: true, clashes_with_config_save: true),
    spec(:env, '--vscode-lw', 'Format diagnostics for VS Code LaTeX Workshop extension',
         key: :vscode_lw, apply: ->(o, _) { o.merge!(compile: true, vscode_lw: true, color: false) }),
    spec(:env, '--gitignore-init', 'Build; add LaTeX ignore rules to .gitignore; check git ignores no file the paper uses',
         short: '-G', key: :gitignore_init, clashes_with_config_save: true)
  ].freeze

  ARXIV_SPECS = [
    spec(:arxiv, '--arxiv', 'Prepare sanitized, flattened, submission-ready arXiv zip package',
         key: :arxiv, packaging: true, clashes_with_config_save: true),
    spec(:arxiv, '--arxiv-name', 'Specify custom output name for arXiv zip package',
         arg: 'NAME', key: :arxiv_name, packaging: true, clashes_with_config_save: true,
         apply: ->(o, v) { o.merge!(arxiv: true, arxiv_name: v) }),
    spec(:arxiv, '--meta', 'Extract and display sanitized paper metadata and write arxiv_<file>_meta.txt',
         key: :meta_only, clashes_with_config_save: true),
    spec(:arxiv, '--[no-]arxiv-verify', 'Enable/disable sandbox compile plus exact PDF text verification (default: true)',
         key: :arxiv_verify),
    spec(:arxiv, '--[no-]arxiv-visual-verify', 'Enable/disable rendered PDF page verification (default: true; requires pdftoppm)',
         key: :arxiv_visual_verify),
    spec(:arxiv, '--[no-]biblatex-shield', 'Enable or disable bundling local biblatex distribution files (default: true)',
         key: :biblatex_shield)
  ].freeze

  GENERAL_SPECS = [
    spec(:general, '--main', 'Print the detected main LaTeX root file and exit without compiling',
         short: '-m', key: :show_main, no_trailing_newline: true),
    spec(:general, '--deps', 'Print Makefile dependency rule for the document and exit',
         short: '-M', key: :deps, no_trailing_newline: true),
    spec(:general, '--version', 'Show version and exit',
         short: '-V', key: :show_version, no_trailing_newline: true),
    spec(:general, '--examples', 'Show detailed usage examples and common workflows',
         short: '-E', key: :show_examples, no_trailing_newline: true),
    spec(:general, '--help', 'Show condensed help summary (see -H for all options)',
         short: '-h', key: :show_help, no_trailing_newline: true),
    spec(:general, '--help-all', 'Show comprehensive manual of all options with detailed descriptions and examples',
         short: '-H', key: :show_help_all, no_trailing_newline: true),
    spec(:general, '--help-style', 'Help display style: plain (default) or lines (subdued dividers)',
         arg: 'STYLE', allowed: %w[plain lines], key: :help_style, explicit: :explicit_help_style, config_key: 'help_style')
  ].freeze

  ALL = (PASS_SPECS + TARGET_SPECS + DIAG_SPECS + BUNDLE_SPECS + ENV_SPECS + ARXIV_SPECS + GENERAL_SPECS).freeze

  # Extra savable config keys not triggered by a single flag (set when a .tex target is passed to --config-save).
  EXTRA_SAVABLE_MAPPINGS = [
    [:main_file_explicit, 'main_file', :main_file, nil].freeze
  ].freeze

  # Mutually exclusive output-mode flags checked before resolving derived options.
  OUTPUT_MODE_CLASHES = [
    [:json, '--json', { llm: '--llm', raw: '--raw', trace: '--trace', score: '--score' }.freeze].freeze
  ].freeze

  # Shared clash table for bibliography analysis/repair workflows (--bib-missing, --bib-fix).
  BIB_WORKFLOW_CLASHES = {
    score: '--score', single_pass: '--single-pass', zip: '--zip', verify: '--verify',
    arxiv: '--arxiv', meta_only: '--meta', bib_extract: '--bib-extract', sandbox: '--sandbox',
    make_indep: '--make-indep', deps: '--deps'
  }.freeze

  # Mutually exclusive workflow combinations checked by LatexCLI.validate_exclusive_workflows!.
  WORKFLOW_CLASHES = [
    [:make_indep, '--make-indep',
     { zip: '--zip', zip_alone: '--zip-alone', arxiv: '--arxiv', bib_extract: '--bib-extract',
       meta_only: '--meta', no_env: '--no-env', sandbox: '--sandbox',
       figs_archive_unused: '--figs-archive-unused' }.freeze].freeze,
    [:zip_alone, '--zip-alone',
     { arxiv: '--arxiv', bib_extract: '--bib-extract', meta_only: '--meta',
       no_env: '--no-env', sandbox: '--sandbox',
       figs_archive_unused: '--figs-archive-unused' }.freeze].freeze,
    [:arxiv, '--arxiv',
     { zip: '--zip', bib_extract: '--bib-extract', figs_archive_unused: '--figs-archive-unused' }.freeze].freeze,
    [:figs_archive_unused, '--figs-archive-unused', { zip: '--zip' }.freeze].freeze,
    [:diagnostics_only, '--diagnostics',
     { analyze_log: '--analyze-log', clean_only: '--clean-only', make_indep: '--make-indep',
       zip: '--zip', zip_alone: '--zip-alone', arxiv: '--arxiv', sandbox: '--sandbox',
       bib_extract: '--bib-extract', bib_fix: '--bib-fix', bib_missing: '--bib-missing',
       figs_archive_unused: '--figs-archive-unused', gitignore_init: '--gitignore-init',
       meta_only: '--meta' }.freeze].freeze,
    [:analyze_log, '--analyze-log',
     { clean_only: '--clean-only', make_indep: '--make-indep', zip: '--zip', zip_alone: '--zip-alone',
       arxiv: '--arxiv', sandbox: '--sandbox', bib_extract: '--bib-extract', bib_fix: '--bib-fix',
       bib_missing: '--bib-missing', figs_archive_unused: '--figs-archive-unused',
       gitignore_init: '--gitignore-init', meta_only: '--meta' }.freeze].freeze
  ].freeze

  def self.by_group(group)
    ALL.select { |s| s.group == group }
  end

  def self.savable_mappings
    @savable_mappings ||= (
      ALL.select(&:config_key).map { |s| [s.explicit, s.config_key, s.key, s.config_section].freeze } +
      EXTRA_SAVABLE_MAPPINGS
    ).freeze
  end

  def self.unsettable_keys
    @unsettable_keys ||= savable_mappings.select { |m| m[3].nil? }.map { |m| m[1] }.freeze
  end

  def self.packaging_long_flags
    @packaging_long_flags ||= ALL.select(&:packaging).map(&:long).freeze
  end

  def self.packaging_short_chars
    @packaging_short_chars ||= ALL.select(&:packaging).filter_map { |s| s.short&.delete_prefix('-') }.freeze
  end

  def self.no_trailing_newline_keys
    @no_trailing_newline_keys ||= ALL.select(&:no_trailing_newline).map(&:key).freeze
  end

  def self.config_save_clashes
    @config_save_clashes ||= ALL.select(&:clashes_with_config_save).to_h do |s|
      label = s.short ? "#{s.short}/#{s.long}" : s.long
      [s.key, label]
    end.freeze
  end

  def self.explicit_defaults
    @explicit_defaults ||= ALL.filter_map(&:explicit).reject { |k| k == :theme_arg }.uniq.to_h { |k| [k, false] }.freeze
  end

  # Pure validator shared by --bib-fix and --bib-missing (no warn/exit here).
  def self.bib_workflow_clash_error(options, flag_key:, flag_name:, clashes:, prog_name:)
    return nil unless options[flag_key]

    clashing = clashes.select { |key, _| options[key] }.values
    clashing << '--no-bib' if options[:bib] == false
    return nil if clashing.empty?

    "#{prog_name}: error: #{flag_name} cannot be combined with #{clashing.join(', ')}"
  end
end
