# frozen_string_literal: true

# ==============================================================================
# lib/leeni/arxiv.rb
#
# arXiv submission preparation manager: inlines inputs, bundles active assets,
# shields biblatex versions, and validates compilation and visual layout.
# ==============================================================================

require 'fileutils'
require 'open3'
require 'rbconfig'
require_relative 'pdf_checks'
require_relative 'tmp_space'
require_relative 'packaging_shared'

class LatexArxivPackager
  ARXIV_LINE_PREFIX = /\A(==> | -- |\[(?:VERIFIED|FAIL|WARN|ERROR|ALERT|WARNING)\] )/

  attr_reader :builder, :filename, :bfilename, :bdir, :options

  def initialize(builder, options = {})
    @builder = builder
    @filename = builder.filename
    @bfilename = builder.bfilename
    @bdir = builder.bdir
    @options = builder.options.merge(options)
  end

  def package!
    Dir.chdir(File.expand_path(@bdir)) { do_package }
  end

  private

  def junk_dir
    @builder.junk_dir
  end

  def build_artifact(extension)
    File.join(junk_dir, "#{@bfilename}.#{extension}")
  end

  def do_package
    return false unless ensure_compiled!

    zip_filename = @options[:arxiv_name] || "arxiv_#{@bfilename}.zip"
    meta_filename = "arxiv_#{@bfilename}_meta.txt"

    LeeniTmp.mktmpdir('arxiv-stage') do |stage_dir|
      return false unless stage_arxiv_files(stage_dir)

      candidate = build_arxiv_zip(stage_dir, zip_filename)
      return false unless candidate

      reference_pdf = arxiv_reference_pdf
      if @options[:arxiv_verify] != false
        verified = verify_arxiv_sandbox!(candidate, reference_pdf)
        return quarantine_unverified_package(candidate, zip_filename) unless verified
      end

      metadata_candidate = metadata_candidate_path(meta_filename)
      write_arxiv_metadata(metadata_candidate)
      File.rename(candidate, zip_filename)
      File.rename(metadata_candidate, meta_filename)
      remove_stale_unverified(zip_filename) if @options[:arxiv_verify] != false
      file_count = count_zip_entries(zip_filename)
      announce_arxiv_completion(zip_filename, meta_filename, file_count)
      true
    ensure
      FileUtils.rm_f(candidate) if candidate && File.file?(candidate)
      FileUtils.rm_f(metadata_candidate) if metadata_candidate && File.file?(metadata_candidate)
    end
  end

  def quarantine_unverified_package(candidate, zip_filename)
    quarantined = "#{zip_filename}.unverified"
    FileUtils.mv(candidate, quarantined, force: true) if File.file?(candidate)
    emit_arxiv("[FAIL] Verification failed (do not submit it); saved #{quarantined}.",
               color: :red, bright: true, io: $stderr)
    false
  end

  def remove_stale_unverified(zip_filename)
    unverified = "#{zip_filename}.unverified"
    FileUtils.rm_f(unverified) if File.file?(unverified) && !File.symlink?(unverified)
  end

  def ensure_compiled!
    emit_arxiv("==> Pre-flight compilation of #{@filename} for arXiv submission...", color: :cyan, bright: true)
    prev_no_env = @builder.options[:no_env]
    @builder.options[:no_env] = true
    begin
      return false unless @builder.run_in_current_directory!
    ensure
      @builder.options[:no_env] = prev_no_env
    end

    fls_path = build_artifact('fls')
    pdf_path = arxiv_reference_pdf
    unless File.file?(fls_path) && pdf_path
      emit_arxiv('[FAIL] Pre-flight compilation did not produce a usable PDF and recorder file.',
                 color: :red, bright: true, io: $stderr)
      return false
    end
    true
  end

  def arxiv_reference_pdf
    junk_pdf = build_artifact('pdf')
    return File.expand_path(junk_pdf) if File.file?(junk_pdf) && File.size(junk_pdf).positive?

    root_pdf = "#{@bfilename}.pdf"
    return File.expand_path(root_pdf) if File.file?(root_pdf) && File.size(root_pdf).positive?

    nil
  end

  def stage_arxiv_files(stage_dir)
    begin
      flattened_tex = LaTeXFlattener.flatten(@filename, '.', @options[:strip_host_patterns],
                                             strip_comments: @options[:strip_comments] != false)
    rescue StandardError => e
      emit_arxiv("[FAIL] Could not flatten LaTeX source: #{e.message}", color: :red, bright: true, io: $stderr)
      return false
    end
    File.binwrite(File.join(stage_dir, @filename), single_bibliography_system(flattened_tex))

    stage_bbl(stage_dir)
    stage_bib_sources(stage_dir)
    stage_active_figures(stage_dir)
    stage_local_styles(stage_dir)
    stage_revtex4_files(stage_dir)
    stage_biblatex_shield(stage_dir) unless @options[:biblatex_shield] == false
    true
  end

  # arXiv rejects a source naming both bibliography systems ("multiple
  # bibliography types used"); the commands of the one the build did not load
  # (per the recorder) are deleted. Without a recorder the source is unchanged.
  def single_bibliography_system(tex)
    biblatex = LaTeXUtils.recorded_biblatex_load(build_artifact('fls'))
    return tex if biblatex.nil?

    cleaned, changed = LaTeXFlattener.drop_other_bibliography_system(tex, biblatex: biblatex)
    unless changed.zero?
      other = biblatex ? 'BibTeX' : 'biblatex'
      emit_arxiv(" -- Removed or rewrote #{changed} #{other} command(s): the paper uses #{biblatex ? 'biblatex' : 'BibTeX'}",
                 color: :cyan)
    end
    cleaned
  end

  def stage_revtex4_files(stage_dir)
    fls_path = build_artifact('fls')
    files = LaTeXCompatibility.files_used_by_fls(fls_path, @options)
    files.each do |source|
      destination = File.join(stage_dir, File.basename(source))
      next if File.exist?(destination)

      FileUtils.cp(source, destination)
      emit_arxiv(" -- Bundled REVTeX compatibility file: #{File.basename(source)}", color: :cyan)
    end
  end

  def stage_bbl(stage_dir)
    bbl_source, bbl_warnings = LaTeXPackagingShared.shipped_bbl(@bfilename, junk_dir)
    bbl_warnings.each { |w| emit_arxiv("[WARN] #{w}", color: :yellow, io: $stderr) }
    real_cwd = File.realpath(Dir.pwd)
    real_junk = File.exist?(junk_dir) ? File.realpath(junk_dir) : nil
    if bbl_source && LaTeXPackagingShared.confined_output_file?(bbl_source, real_cwd, real_junk)
      FileUtils.cp(bbl_source, File.join(stage_dir, "#{@bfilename}.bbl"))
    elsif bbl_source
      emit_arxiv("[WARN] #{bbl_source} resolves outside the paper directory; not included in the arXiv package",
                 color: :yellow, io: $stderr)
    else
      emit_arxiv("[WARN] No bibliography entries found in #{@bfilename}.bbl!", color: :yellow, io: $stderr)
    end
  end

  # arXiv builds from the shipped .bbl, but people who download the source may
  # rerun BibTeX or Biber, so the databases and styles the build read travel
  # too. One outside the paper directory stays out, with a warning.
  def stage_bib_sources(stage_dir)
    real_cwd = File.realpath(Dir.pwd) + File::SEPARATOR
    LaTeXPackagingShared.bibliography_sources(@bfilename, junk_dir).each do |src|
      if File.realpath(src).start_with?(real_cwd)
        copy_preserving_path(src, stage_dir)
      else
        emit_arxiv("[WARN] #{src} is outside the paper directory; not included in the arXiv package",
                   color: :yellow, io: $stderr)
      end
    end
  end

  def stage_active_figures(stage_dir)
    fls_path = build_artifact('fls')
    return unless File.file?(fls_path)

    figures = []
    LaTeXUtils.safe_read(fls_path).each_line do |line|
      next unless line.start_with?('INPUT ')

      p = line.delete_prefix('INPUT ').strip
      next if p.empty? || LaTeXUtils.system_tex_file?(p)
      next unless p =~ /\.(pdf|png|jpg|jpeg|mps|eps)$/i

      figures << p
    end

    figures.uniq.each do |fig|
      copy_preserving_path(fig, stage_dir) if File.file?(fig)
    end
  end

  def stage_local_styles(stage_dir)
    fls_path = build_artifact('fls')
    return unless File.file?(fls_path)

    real_cwd = File.realpath(Dir.pwd)
    LaTeXUtils.safe_read(fls_path).each_line do |line|
      stage_one_local_style(line, real_cwd, stage_dir)
    end
  rescue SystemCallError
    nil
  end

  def stage_one_local_style(line, real_cwd, stage_dir)
    return unless line.start_with?('INPUT ')

    raw = line.delete_prefix('INPUT ').strip
    return if raw.empty?

    p = LaTeXPackagingShared.project_twin(raw, junk_dir, LaTeXPackagingShared::STYLE_EXTS)
    return if LaTeXUtils.system_tex_file?(p) || !p.match?(LaTeXPackagingShared::STYLE_EXT_PATTERN) || !File.file?(p)

    real_p = File.realpath(p)
    return unless real_p == real_cwd || LeeniPlatform.inside?(real_p, real_cwd)

    copy_preserving_path(p, stage_dir)
    root_dest = File.join(stage_dir, File.basename(p))
    FileUtils.cp(real_p, root_dest) unless File.exist?(root_dest)
  end

  def stage_biblatex_shield(stage_dir)
    return unless detect_biblatex?

    emit_arxiv(' -- BibLaTeX detected: bundling local files for arXiv shielding...', color: :cyan)
    harvested = []
    fls_path = build_artifact('fls')
    if File.file?(fls_path)
      content = LaTeXUtils.safe_read(fls_path)
      content.scan(%r{^INPUT\s+(\S*/biblatex/\S+\.(?:sty|cfg|bbx|cbx|lbx|def))$}).flatten.each do |f|
        harvested << f if File.file?(f)
      end
    end

    harvest_kpsewhich_core_files(harvested)

    real_cwd = File.realpath(Dir.pwd)
    real_junk = File.exist?(junk_dir) ? File.realpath(junk_dir) : nil
    harvested.uniq.each do |f|
      real = LaTeXPackagingShared.realpath_or(f, nil)
      next unless real && (LaTeXUtils.system_tex_file?(real) ||
                           LaTeXPackagingShared.confined_output_file?(f, real_cwd, real_junk))

      dest = File.join(stage_dir, File.basename(f))
      FileUtils.cp(real, dest) unless File.exist?(dest)
    end
  end

  def harvest_kpsewhich_core_files(harvested)
    return unless LaTeXUtils.command_available?('kpsewhich')

    %w[biblatex.sty biblatex.cfg standard.bbx english.lbx].each do |core|
      next if harvested.any? { |h| File.basename(h) == core }

      begin
        path, stat = Open3.capture2('kpsewhich', core)
        harvested << path.strip if stat&.success? && File.file?(path.strip)
      rescue SystemCallError => e
        emit_arxiv(" -- Warning: kpsewhich execution failed: #{e.message}", color: :yellow, io: $stderr)
      end
    end
  end

  def detect_biblatex?
    return true if File.file?(build_artifact('bcf'))

    main_content = LaTeXUtils.safe_read(@filename)
    main_content.include?('biblatex')
  end

  def copy_preserving_path(src, dest_root)
    LaTeXPackagingShared.copy_preserving_path(src, dest_root)
  end

  def build_arxiv_zip(stage_dir, zip_filename)
    unless LaTeXUtils.command_available?('zip')
      emit_arxiv("[ERROR] 'zip' command not found in PATH! Cannot create archive.", color: :red, bright: true, io: $stderr)
      return false
    end

    candidate = LaTeXPackagingShared.archive_candidate_path(zip_filename)
    FileUtils.rm_f(candidate)
    LaTeXPackagingShared.drop_nested_archives!(stage_dir)
    zip_out, status = Dir.chdir(stage_dir) do
      Open3.capture2e('zip', '-q', '-r', candidate, '.')
    end
    valid = status.success? && File.file?(candidate) && File.size(candidate).positive?
    return candidate if valid

    emit_arxiv("[FAIL] Failed to create #{zip_filename}: #{zip_out}", color: :red, bright: true, io: $stderr)
    false
  ensure
    FileUtils.rm_f(candidate) if candidate && !valid && File.file?(candidate)
  end

  def metadata_candidate_path(meta_filename)
    absolute = File.expand_path(meta_filename)
    File.join(File.dirname(absolute), ".#{File.basename(absolute, '.txt')}.tmp.#{Process.pid}.txt")
  end

  def write_arxiv_metadata(meta_filename)
    pdf_path = File.file?("#{@bfilename}.pdf") ? "#{@bfilename}.pdf" : build_artifact('pdf')
    fls_path = build_artifact('fls')
    log_path = build_artifact('log')
    comments = @options[:comments]

    meta = LaTeXMetaExtractor.extract(@filename, pdf_path: pdf_path, fls_path: fls_path, log_path: log_path,
                                                 extra_comments: comments)
    Array(meta[:abstract_warnings]).each { |w| emit_arxiv("[WARN] #{w}", color: :yellow, io: $stderr) }
    meta_txt = LaTeXMetaExtractor.format_meta_txt(meta)
    LaTeXMetaExtractor.write_meta_file(meta_filename, meta_txt)
  end

  def verify_arxiv_sandbox!(zip_filename, reference_pdf = arxiv_reference_pdf)
    zip_abs = File.expand_path(zip_filename)
    emit_arxiv('==> Verifying arXiv archive in isolated /tmp sandbox...', color: :cyan, bright: true)

    unless LaTeXUtils.command_available?('unzip')
      emit_arxiv("[ERROR] 'unzip' command not found in PATH! Cannot verify archive.", color: :red, bright: true, io: $stderr)
      return false
    end

    LeeniTmp.mktmpdir('arxiv-verify') do |tmpdir|
      unzip_out, unzip_stat = Open3.capture2e('unzip', '-q', LeeniPlatform.safe_arg_path(zip_abs), '-d', tmpdir)
      unless unzip_stat.success?
        emit_arxiv("[FAIL] Failed to extract #{zip_filename}: #{unzip_out}", color: :red, bright: true, io: $stderr)
        return false
      end

      run_sandbox_verify(tmpdir, reference_pdf)
    end
  end

  def run_sandbox_verify(tmpdir, reference_pdf)
    ruby_bin = RbConfig.ruby
    script_bin = LEENI_EXECUTABLE
    cmd = [ruby_bin, script_bin, '--no-env', '--engine', @builder.engine_name]
    cmd += ['--timeout', @options[:timeout].to_s] if @options[:timeout]
    cmd << '--' << @filename
    compile_out, compile_stat = LeeniPlatform.capture_group(sandbox_environment(tmpdir), *cmd, chdir: tmpdir)
    new_pdf = File.join(tmpdir, "#{@bfilename}.pdf")

    if compile_stat&.success? && File.file?(new_pdf)
      check_arxiv_type3_fonts(new_pdf)
      return false unless verify_arxiv_pdf_match(reference_pdf, new_pdf)
      return false unless verify_arxiv_authors_match(new_pdf)

      if @options[:arxiv_visual_verify] == false
        emit_arxiv('[VERIFIED] arXiv package matches original PDF text (visual check skipped).', color: :green, bright: true)
      else
        return false unless verify_arxiv_pdf_visual_match(reference_pdf, new_pdf)

        emit_arxiv('[VERIFIED] arXiv package compiles and matches PDF text and visuals.', color: :green, bright: true)
      end
      true
    else
      emit_arxiv('[FAIL] Sandbox verification failed for arXiv package!', color: :red, bright: true, io: $stderr)
      warn compile_out
      false
    end
  end

  def check_arxiv_type3_fonts(pdf_path)
    type3 = LaTeXPdfChecks.check_type3_fonts(pdf_path)
    return unless type3

    downgraded = type3[:glyph_kind] == :vector || Array(@options[:alert_as_warning]).map(&:to_s).include?('type3_font')
    tier = downgraded ? 'WARNING' : 'ALERT'
    emit_arxiv("[#{tier}] arXiv package PDF: #{LaTeXPdfChecks.type3_font_message(type3)}",
               color: :yellow, bright: true, io: $stderr)
  end

  def verify_arxiv_pdf_match(reference_pdf, rebuilt_pdf)
    unless LaTeXUtils.command_available?('pdftotext')
      emit_arxiv("[FAIL] arXiv verification requires 'pdftotext' to compare PDF text.", color: :red, bright: true, io: $stderr)
      return false
    end

    unless reference_pdf && File.file?(reference_pdf) && File.size(reference_pdf).positive?
      emit_arxiv('[FAIL] arXiv verification could not find the fresh original PDF.', color: :red, bright: true, io: $stderr)
      return false
    end
    unless File.file?(rebuilt_pdf) && File.size(rebuilt_pdf).positive?
      emit_arxiv('[FAIL] arXiv verification could not find the rebuilt PDF.', color: :red, bright: true, io: $stderr)
      return false
    end

    original_text, original_err, original_status = Open3.capture3('pdftotext', '-layout', LeeniPlatform.safe_arg_path(reference_pdf), '-')
    rebuilt_text, rebuilt_err, rebuilt_status = Open3.capture3('pdftotext', '-layout', LeeniPlatform.safe_arg_path(rebuilt_pdf), '-')
    unless original_status.success? && rebuilt_status.success?
      emit_arxiv('[FAIL] arXiv verification could not extract PDF text with pdftotext.', color: :red, bright: true, io: $stderr)
      warn original_err unless original_status.success? || original_err.empty?
      warn rebuilt_err unless rebuilt_status.success? || rebuilt_err.empty?
      return false
    end

    if original_text == rebuilt_text
      emit_arxiv(' -- Original and rebuilt PDF text layout exactly matches.', color: :green)
      return true
    end

    emit_arxiv(' -- Original and rebuilt PDF text layout differs.', color: :red, bright: true, io: $stderr)
    false
  end

  def verify_arxiv_authors_match(rebuilt_pdf)
    source = begin
      flattened = LaTeXFlattener.flatten(@filename, File.dirname(@filename), strip_comments: true)
      flattened.empty? ? LaTeXUtils.safe_read(@filename) : flattened
    rescue StandardError
      LaTeXUtils.safe_read(@filename)
    end
    fls_path = @builder ? build_artifact('fls') : nil
    definitions = LaTeXMetaExtractor.definitions_source(@filename, '.', fls_path: fls_path)
    authors = LaTeXMetaExtractor.extract_author_names(source, definitions: definitions)
    if authors.empty?
      message = '[FAIL] arXiv verification could not extract any authors from the original source. ' \
                'Add a non-empty \\author declaration.'
      emit_arxiv(message, color: :red, bright: true, io: $stderr)
      return false
    end

    placeholders = authors.select { |name| arxiv_placeholder_author?(name) }
    unless placeholders.empty?
      message = "[FAIL] arXiv verification found placeholder author name(s): #{placeholders.join(', ')}. " \
                'Replace Unknown/Anonymous with real names.'
      emit_arxiv(message, color: :red, bright: true, io: $stderr)
      return false
    end

    # A residual backslash means the metadata extractor did not understand a
    # macro in the name. Name the macro rather than blaming the user's \author
    # formatting, which is what the old combined message did.
    unresolved = authors.select { |name| name.include?('\\') }
    unless unresolved.empty?
      macros = unresolved.flat_map { |name| name.scan(/\\[a-zA-Z]+|\\./) }.uniq
      emit_arxiv("[FAIL] arXiv verification could not resolve author name(s): #{unresolved.join(', ')}.",
                 color: :red, bright: true, io: $stderr)
      message = "        Unrecognised macro(s): #{macros.join(' ')}. " \
                'Add them to LaTeXMetaExtractor::SYMBOL_ACCENTS, LETTER_ACCENTS or LIGATURE_MACROS.'
      emit_arxiv(message, color: :red, io: $stderr, indent: '        ')
      return false
    end

    first_page, error, status = Open3.capture3('pdftotext', '-f', '1', '-l', '1', '-layout',
                                               LeeniPlatform.safe_arg_path(rebuilt_pdf), '-')
    unless status.success?
      emit_arxiv('[FAIL] arXiv verification could not extract the rebuilt PDF first page for author verification.',
                 color: :red, bright: true, io: $stderr)
      warn error unless error.to_s.empty?
      return false
    end

    missing = authors.reject { |name| arxiv_author_in_text?(name, first_page) }
    unless missing.empty?
      report_missing_authors(missing, first_page)
      return false
    end

    emit_arxiv(' -- All extracted author names appear on the rebuilt PDF first page.', color: :green)
    true
  rescue StandardError => e
    emit_arxiv("[FAIL] arXiv author verification failed while reading the original source: #{e.message}",
               color: :red, bright: true, io: $stderr)
    false
  end

  def report_missing_authors(missing, first_page)
    details = missing.map do |name|
      suggestion = arxiv_author_suggestion(name, first_page)
      suggestion ? "#{name} (near match: #{suggestion})" : name
    end
    emit_arxiv("[FAIL] arXiv verification could not find author name(s) on the PDF first page: #{details.join(', ')}.",
               color: :red, bright: true, io: $stderr)
  end

  def arxiv_placeholder_author?(name)
    normalized = arxiv_normalize_name(name)
    normalized.empty? || normalized.match?(/\A(?:unknown|anonymous|anonymous authors|author|authors|author name|author names)\z/)
  end

  def arxiv_author_in_text?(name, text)
    normalized_name = arxiv_normalize_name(name)
    normalized_text = arxiv_normalize_name(text)
    return false if normalized_name.empty? || normalized_text.empty?

    escaped = Regexp.escape(normalized_name).gsub('\\ ', '\\s+')
    normalized_text.match?(Regexp.new("(?<![\\p{L}\\p{N}])#{escaped}(?!\\p{L})"))
  end

  def arxiv_author_suggestion(name, text)
    expected = arxiv_normalize_name(name)
    return nil if expected.empty? || expected.length < 5

    bound = (expected.length / 8).clamp(1, 2)
    words = arxiv_normalize_name(text).split
    count = expected.split.size
    return nil if count.zero?

    candidates = words.each_cons(count).map { |window| window.join(' ') }
    candidates.select! { |item| (expected.length - item.length).abs <= bound }
    candidate = candidates.min_by { |item| arxiv_edit_distance(expected, item) }
    return nil unless candidate && (expected.length - candidate.length).abs <= bound

    arxiv_edit_distance(expected, candidate) <= bound ? candidate : nil
  end

  def arxiv_edit_distance(left, right)
    LaTeXUtils.edit_distance(left, right)
  end

  def arxiv_normalize_name(value)
    utf8 = LaTeXUtils.scrub_utf8(value)
    utf8.unicode_normalize(:nfkd).gsub(/\p{Mn}/, '').unicode_normalize(:nfkc).downcase
        .gsub(/[^\p{L}\p{N}]+/, ' ').strip.gsub(/\s+/, ' ')
  end

  def verify_arxiv_pdf_visual_match(reference_pdf, rebuilt_pdf)
    unless LaTeXUtils.command_available?('pdftoppm')
      emit_arxiv("[FAIL] arXiv visual verification requires 'pdftoppm'.", color: :red, bright: true, io: $stderr)
      return false
    end

    paths = [reference_pdf, rebuilt_pdf]
    unless paths.all? { |path| path && File.file?(path) && File.size(path).positive? }
      emit_arxiv('[FAIL] arXiv visual verification could not find both PDFs.', color: :red, bright: true, io: $stderr)
      return false
    end
    paths.map! { |path| File.expand_path(path) }

    LeeniTmp.mktmpdir('arxiv-visual') do |tmpdir|
      rendered = paths.each_with_index.map { |pdf, idx| render_arxiv_pdf_pages(pdf, File.join(tmpdir, idx.to_s)) }
      return false unless rendered.all?

      compare_rendered_pages(rendered[0], rendered[1])
    end
  end

  def compare_rendered_pages(original_pages, rebuilt_pages)
    unless original_pages.size == rebuilt_pages.size
      emit_arxiv("[FAIL] arXiv visual verification page count differs (#{original_pages.size} vs #{rebuilt_pages.size}).",
                 color: :red, bright: true, io: $stderr)
      return false
    end
    return false if original_pages.empty?

    original_pages.each_with_index do |original, index|
      rebuilt = rebuilt_pages[index]
      next if FileUtils.compare_file(original, rebuilt)

      emit_arxiv("[FAIL] arXiv visual verification differs on page #{index + 1}.", color: :red, bright: true, io: $stderr)
      return false
    end
    true
  end

  def render_arxiv_pdf_pages(pdf, directory)
    FileUtils.mkdir_p(directory)
    prefix = File.join(directory, 'page')
    output, status = Open3.capture2e('pdftoppm', '-r', '150', LeeniPlatform.safe_arg_path(pdf), prefix)
    unless status.success?
      detail = output.to_s.strip
      detail = ": #{detail}" unless detail.empty?
      emit_arxiv("[FAIL] arXiv visual verification could not render #{File.basename(pdf)} with pdftoppm#{detail}.",
                 color: :red, bright: true, io: $stderr)
      return nil
    end

    pages = Dir.glob("#{File.basename(prefix)}-*.ppm", base: File.dirname(prefix))
               .map { |rel| File.join(File.dirname(prefix), rel) }
               .select { |path| File.file?(path) }
    pages.sort_by! { |path| path[/-(\d+)\.ppm\z/, 1].to_i }
    if pages.empty? || pages.any? { |path| File.empty?(path) }
      emit_arxiv("[FAIL] arXiv visual verification rendered no pages for #{File.basename(pdf)}.",
                 color: :red, bright: true, io: $stderr)
      return nil
    end
    pages
  rescue SystemCallError => e
    emit_arxiv("[FAIL] arXiv visual verification could not run pdftoppm: #{e.message}",
               color: :red, bright: true, io: $stderr)
    nil
  end

  def count_zip_entries(zip_filename)
    return 0 unless LaTeXUtils.command_available?('unzip')

    out, stat = Open3.capture2('unzip', '-l', LeeniPlatform.safe_arg_path(zip_filename))
    return 0 unless stat.success?

    lines = out.lines[3..-3] || []
    lines.size
  rescue SystemCallError
    0
  end

  def sandbox_environment(tmpdir)
    LaTeXPackagingShared.sandbox_environment(tmpdir)
  end

  def arxiv_terminal_width
    LaTeXUtils.terminal_width(default: 80)
  end

  def wrap_arxiv_message(text, indent: nil)
    width = arxiv_terminal_width
    prefix = text[ARXIV_LINE_PREFIX, 1]
    cont = indent || (prefix && prefix.length <= width - 20 ? ' ' * prefix.length : '    ')
    LaTeXUtils.wrap_text(text, width: width, prefix: prefix, indent: cont)
  end

  def emit_arxiv(text, color: nil, bright: false, io: $stdout, indent: nil)
    wrapped = wrap_arxiv_message(text, indent: indent)
    styled = color ? Rainbow(wrapped).public_send(color) : wrapped
    styled = styled.bright if color && bright
    io.puts styled
  end

  def announce_arxiv_completion(zip_filename, meta_filename, file_count)
    size_str = format_archive_size(zip_filename)
    puts
    emit_arxiv('==> arXiv Preparation Complete!', color: :green, bright: true)
    emit_completion_item(1, 'Submission Archive', zip_filename, "(#{size_str}, #{file_count} files)")
    emit_completion_item(2, 'Paper Metadata    ', meta_filename, '(arXiv form ready)')
    puts
  end

  def emit_completion_item(index, label, path, detail)
    width = arxiv_terminal_width
    prefix = "  [#{index}] #{label} : "
    cont = prefix.length <= width - 20 ? ' ' * prefix.length : '      '
    wrapped = LaTeXUtils.wrap_text("#{prefix}#{path} #{detail}", width: width, prefix: prefix, indent: cont)
    puts wrapped.sub(path) { Rainbow(path).bold.to_s }
  end

  def format_archive_size(zip_filename)
    return 'unknown size' unless File.file?(zip_filename)

    sz = File.size(zip_filename)
    sz > 1024 * 1024 ? "#{(sz / (1024.0 * 1024.0)).round(1)} MB" : "#{(sz / 1024.0).round(1)} KB"
  end
end
