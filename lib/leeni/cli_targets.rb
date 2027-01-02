# frozen_string_literal: true

# ==============================================================================
# lib/leeni/cli_targets.rb
#
# Target dispatch and target-specific workflows for the leeni CLI.
# ==============================================================================

module LatexCLITargets
  def execute_targets(argv, options)
    targets = resolve_cli_targets(argv, options)
    targets.each { |target| process_target(target, options.dup) }
  end

  def resolve_cli_targets(argv, options)
    patterns = options[:exclude_main_tex]
    configured = options[:main_file]
    return [LaTeXUtils.find_main_latex_file('.', patterns, configured)] if argv.empty?

    argv.map { |target| resolve_single_target(target, patterns, configured, options[:force_file]) }.uniq
  end

  def resolve_single_target(target, patterns, configured, force_file)
    if !force_file && LaTeXUtils.file_matches_patterns?(target, patterns)
      warn "Warning: '#{target}' matches exclude_main_tex patterns and was ignored. " \
           'Auto-detecting main file instead (use --force-file to override).'
      dir = File.dirname(target)
      dir = '.' if dir.empty?
      LaTeXUtils.find_main_latex_file(dir, patterns, configured)
    else
      target
    end
  end

  def process_target(target, options)
    options = apply_target_local_config(target, options)
    exit LeeniReport.run(target, options) if options[:report]
    return print_synctex_status(target, options) if options[:synctex_status]

    if options[:make_indep]
      process_make_indep_target(target, options)
    elsif options[:gitignore_init]
      process_gitignore_target(target, options)
    elsif options[:figs_archive_unused]
      process_figs_archive_target(target, options)
    elsif options[:meta_only]
      process_meta_target(target, options)
    elsif options[:arxiv]
      process_arxiv_target(target, options)
    elsif options[:bib_extract]
      process_bib_extract_target(target, options)
    elsif options[:bib_fix]
      exit 1 unless LatexBibFix.new(target, options).run!
    else
      process_standard_target(target, options)
    end
  end

  # Builds with the current environment first: the recorder file it leaves
  # behind lists every style, figure and input the conversion has to move.
  def process_make_indep_target(target, options)
    problem = LatexIndependizer.styles_dir_problem(File.dirname(target))
    if problem
      warn Rainbow("[FAIL] #{problem}").red.bright
      exit 1
    end
    build_opts = options.merge(force: true, no_env: false)
    build_opts[:no_export] = true if options[:dry_run]
    builder = LatexBuilder.new(target, build_opts)
    exit 1 unless builder.run!
    exit 1 unless LatexIndependizer.new(builder).run!
  end

  # The recorder file of a successful build lists the files the paper uses;
  # a failed build leaves .gitignore alone.
  def process_gitignore_target(target, options)
    build_opts = options[:dry_run] ? options.merge(no_export: true) : options
    builder = LatexBuilder.new(target, build_opts)
    unless builder.run!
      warn Rainbow('[FAIL] The paper did not build; .gitignore was not changed.').red.bright
      exit 1
    end
    exit 1 unless LeeniGitignore.new(builder).run!
  end

  # Only a successful build says which figures the paper reads.
  def process_figs_archive_target(target, options)
    build_opts = options[:dry_run] ? options.merge(no_export: true) : options
    builder = LatexBuilder.new(target, build_opts)
    unless builder.run!
      warn Rainbow('[FAIL] The paper did not build; no figure was moved.').red.bright
      exit 1
    end
    exit 1 unless LeeniFigsArchive.new(builder).run!
  end

  # --zip-alone first converts the paper in place as -I does, so every file
  # found through TEXINPUTS and similar paths is in the project; the build
  # it then archives runs with --no-env and can only find those copies.
  def zip_alone_options(target, options)
    indep = options.except(:zip, :zip_alone, :verify, :inject_styles, :sandbox, :final)
    process_make_indep_target(target, indep.merge(make_indep: true))
    options.merge(zip: true, inject_styles: true, verify: true, force: true, no_env: true)
  end

  def print_synctex_status(target, options)
    Dir.chdir(File.expand_path(File.dirname(target))) do
      junk_dir = LatexBuilder.new(File.basename(target), options).junk_dir
      puts LeeniRelatexSynctex.status_lines(junk_dir)
    end
  end

  def process_bib_extract_target(target, options)
    builder = LatexBuilder.new(target, options)
    exit 1 unless LaTeXBibExtractor.extract!(builder, options[:bib_extract_name])
  end

  def process_meta_target(target, options)
    Dir.chdir(File.expand_path(File.dirname(target))) do
      local_target = File.basename(target)
      builder = LatexBuilder.new(local_target, options)
      write_meta_for(local_target, options, junk_dir: builder.junk_dir)
    end
  end

  def write_meta_for(target, options, junk_dir: 'junk')
    base_name = File.basename(target, '.tex')
    pdf_path = File.file?("#{base_name}.pdf") ? "#{base_name}.pdf" : build_artifact_path(junk_dir, base_name, 'pdf')
    fls_path = build_artifact_path(junk_dir, base_name, 'fls')
    log_path = build_artifact_path(junk_dir, base_name, 'log')

    metadata = LaTeXMetaExtractor.extract(target, pdf_path: pdf_path, fls_path: fls_path, log_path: log_path,
                                                  extra_comments: options[:comments])
    width = LaTeXUtils.terminal_width(default: 80)
    Array(metadata[:abstract_warnings]).each do |w|
      warn Rainbow(LaTeXUtils.wrap_text("[WARN] #{w}", width: width, prefix: '[WARN] ')).yellow
    end
    metadata_text = LaTeXMetaExtractor.format_meta_txt(metadata)
    metadata_file = "arxiv_#{base_name}_meta.txt"
    LaTeXMetaExtractor.write_meta_file(metadata_file, metadata_text)
    print_metadata(metadata_text, metadata_file)
  end

  def build_artifact_path(junk_dir, base_name, extension)
    File.join(junk_dir, "#{base_name}.#{extension}")
  end

  def print_metadata(metadata_text, metadata_file)
    width = LaTeXUtils.terminal_width(default: 80)
    bar_len = [width, 66].min
    title = ' Paper Metadata '
    side = [(bar_len - title.length) / 2, 1].max
    top_bar = "#{'=' * side}#{title}#{'=' * [bar_len - side - title.length, 1].max}"
    puts
    puts Rainbow(top_bar).cyan.bright
    puts LaTeXUtils.wrap_text(metadata_text, width: width)
    puts Rainbow('=' * bar_len).cyan.bright
    wrote = LaTeXUtils.wrap_text("==> Wrote paper metadata to: #{metadata_file}", width: width, prefix: '==> ', indent: '    ')
    puts Rainbow(wrote).green.bright
    puts
  end

  # Submission staging consumes compiler recorder data and the reference PDF,
  # so it must always build fresh artifacts in the resolved junk directory.
  def arxiv_build_options(options)
    options.merge(force: true, final: true, no_env: true)
  end

  def process_arxiv_target(target, options)
    builder = LatexBuilder.new(target, arxiv_build_options(options))
    exit 1 unless LatexArxivPackager.new(builder).package!
  end

  # Once a day, after the build's own output; one line, and only when
  # something was removed and a person is reading.
  def prune_cache_if_due(options)
    summary = LeeniCachePruner.auto(options)
    return unless summary && !summary[:removed].empty?
    return if options[:compile] || options[:json] || options[:llm] || options[:agent] || options[:score] || options[:emacs] ||
              options[:bib_missing]

    # Wrapped at the terminal's width, continuation lines under the text.
    text = LaTeXUtils.wrap_text("Cache: #{LeeniCachePruner.describe(summary)}",
                                width: LaTeXUtils.terminal_width(default: 80, max: 100) - 6, indent: '       ')
    text.each_line { |line| puts "      #{Rainbow(line.chomp).cyan}" }
  end

  def process_standard_target(target, options)
    options = zip_alone_options(target, options) if options[:zip_alone]
    options = options.merge(final: true) if options[:zip] || options[:verify]
    builder = LatexBuilder.new(target, options)
    built = builder.run!
    prune_cache_if_due(options)
    exit 1 unless built
    exit 1 if options[:sandbox] && !options[:zip_alone] && !options[:verify] && !LatexSandbox.new(builder).run!
    return unless options[:zip] || options[:verify]

    packager = LatexPackager.new(builder)
    exit 1 unless packager.package!
  end

  # When a target resides in a different directory than Dir.pwd, load its local
  # .l.jsonc (sanitized) for non-explicit settings so `l sub/paper.tex` behaves
  # identically to running `cd sub && l paper.tex`.
  def apply_target_local_config(target, options)
    target_dir = File.expand_path(File.dirname(target.to_s))
    return options if target_dir == File.expand_path('.') || !File.directory?(target_dir)

    caller_local = LaTeXConfig.load_local_config('.')
    local = LeeniBuildWorkspace.sanitize_local_config(LaTeXConfig.load_local_config(target_dir), target_dir)
    return options if local.empty? && caller_local.empty?

    effective = caller_local.empty? ? local : LaTeXConfig.load_global_only_config.merge(local)
    merged = options.dup
    apply_local_scalar_overrides(merged, effective, reset_missing: !caller_local.empty?)
    apply_local_boolean_overrides(merged, effective)
    merged
  end

  def apply_local_scalar_overrides(merged, local, reset_missing: false)
    merged[:config_engine] = local['engine'] if local['engine'] || reset_missing
    merged[:config_junk_dir] = local['junk_dir'] if local.key?('junk_dir') || reset_missing
    merged[:bib_dirs] = local['bib_dirs'] if local['bib_dirs'] || reset_missing
    merged[:junk_subdirs] = local['junk_subdirs'] if local['junk_subdirs'] || reset_missing
    merged[:main_file] = local['main_file'] if !merged[:main_file_explicit] && (local['main_file'] || reset_missing)
    merged[:passes] = local['passes'].to_i.clamp(1, LaTeXUtils::MAX_PASSES) if local['passes'] && !merged[:explicit_passes]
    return unless local.key?('max_errors') && !merged[:explicit_max_errors]

    merged[:max_errors] = LeeniErrorLimit.parse(local['max_errors'], default: merged[:max_errors])
  end

  def apply_local_boolean_overrides(merged, local)
    { 'final' => %i[final explicit_final], 'tagging' => %i[tagging explicit_tagging],
      'relatex_synctex' => %i[relatex_synctex explicit_relatex_synctex],
      'xelatex_preview' => %i[xelatex_preview explicit_xelatex_preview] }.each do |cfg_key, (opt_key, exp_key)|
      merged[opt_key] = (local[cfg_key] == true) if local.key?(cfg_key) && !merged[exp_key]
    end
  end
end
