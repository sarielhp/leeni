# frozen_string_literal: true

# ==============================================================================
# lib/leeni/pdf_checks.rb
#
# Checks on the produced PDF that no log line reports. Page geometry comes
# from poppler's pdfinfo; a mixed set of page sizes (an A4 or landscape page
# in a letter document, usually an included PDF) is a common submission
# rejection that TeX never mentions.
# ==============================================================================

require 'fileutils'
require 'open3'
require_relative 'tmp_space'
require_relative 'utils'

module LaTeXPdfChecks
  PAGE_SIZE_LINE = /^Page\s+(\d+)\s+size:\s+([\d.]+) x ([\d.]+) pts(?: \(([^)]+)\))?/
  MAX_LISTED_PAGES = 6

  # Returns nil when every page has the same size, otherwise the size groups
  # as [[label, [pages...]], ...] with the dominant size first.
  def self.page_sizes(pdf_path)
    return nil unless pdf_path && File.file?(pdf_path) && LaTeXUtils.command_available?('pdfinfo')

    out, status = Open3.capture2e('pdfinfo', '-f', '1', '-l', '100000', LeeniPlatform.safe_arg_path(pdf_path))
    return nil unless status.success?

    mixed_page_sizes(out)
  rescue StandardError
    nil
  end

  def self.mixed_page_sizes(pdfinfo_text)
    groups = Hash.new { |h, k| h[k] = [] }
    pdfinfo_text.each_line do |line|
      m = line.match(PAGE_SIZE_LINE)
      next unless m

      groups[size_label(m)] << m[1].to_i
    end
    return nil if groups.size <= 1

    groups.sort_by { |_, pages| -pages.size }
  end

  def self.size_label(match)
    dims = "#{match[2].to_f.round} x #{match[3].to_f.round} pt"
    match[4] ? "#{match[4]} (#{dims})" : dims
  end

  def self.page_size_message(groups)
    (main_label, main_pages), *odd = groups
    details = odd.map do |label, pages|
      "#{label} on #{plural(pages.size, 'page')} #{compact_pages(pages)}"
    end
    "Mixed page sizes: #{main_pages.size} #{plural(main_pages.size, 'page')} #{main_label}, but #{details.join('; ')}"
  end

  def self.plural(count, noun)
    count == 1 ? noun : "#{noun}s"
  end

  def self.compact_pages(pages)
    listed = pages.first(MAX_LISTED_PAGES).join(', ')
    pages.size > MAX_LISTED_PAGES ? "#{listed}, ... (#{pages.size} pages)" : listed
  end

  # ---------------------------------------------------- page count and Type 3 fonts

  def self.pdf_page_count(pdf_path, default: 1)
    return default unless pdf_path && File.file?(pdf_path) && LaTeXUtils.command_available?('pdfinfo')

    out, _err, status = Open3.capture3('pdfinfo', LeeniPlatform.safe_arg_path(pdf_path))
    return default unless status.success?

    out =~ /^Pages:\s*(\d+)/ ? Regexp.last_match(1).to_i : default
  rescue StandardError
    default
  end

  # Extracts PDF text via pdftotext using capture3 so stderr never pollutes stdout.
  def self.extract_text(pdf_path, layout: true, on_cmd: nil, on_status: nil)
    cmd = ['pdftotext']
    cmd << '-layout' if layout
    cmd << LeeniPlatform.safe_arg_path(pdf_path) << '-'
    on_cmd&.call(ENV.to_h, cmd)
    out, err, status = Open3.capture3(*cmd)
    on_status&.call(status)
    [out, err, status]
  end

  def self.compare_text(original_pdf, rebuilt_pdf)
    return { status: :missing_tool } unless LaTeXUtils.command_available?('pdftotext')
    return { status: :missing_original } unless nonempty_file?(original_pdf)
    return { status: :missing_rebuilt } unless nonempty_file?(rebuilt_pdf)

    orig_text, orig_err, orig_stat = extract_text(original_pdf)
    rebuilt_text, rebuilt_err, rebuilt_stat = extract_text(rebuilt_pdf)
    unless orig_stat.success? && rebuilt_stat.success?
      return { status: :extract_failed, original_ok: orig_stat.success?, rebuilt_ok: rebuilt_stat.success?,
               original_err: orig_err, rebuilt_err: rebuilt_err }
    end

    { status: orig_text == rebuilt_text ? :match : :diff }
  end

  def self.compare_visual(original_pdf, rebuilt_pdf, dpi: 150, tmp_prefix: 'pdf-visual')
    return { status: :missing_tool } unless LaTeXUtils.command_available?('pdftoppm')
    return { status: :missing_file } unless nonempty_file?(original_pdf) && nonempty_file?(rebuilt_pdf)

    paths = [File.expand_path(original_pdf), File.expand_path(rebuilt_pdf)]
    LeeniTmp.mktmpdir(tmp_prefix) do |tmpdir|
      rendered = paths.each_with_index.map { |pdf, idx| render_pdf_pages(pdf, File.join(tmpdir, idx.to_s), dpi: dpi) }
      failure = rendered.find { |entry| entry.is_a?(Hash) }
      return failure if failure

      compare_rendered_page_lists(rendered[0], rendered[1])
    end
  rescue SystemCallError => e
    { status: :render_error, error: e.message }
  end

  def self.nonempty_file?(path)
    !path.nil? && File.file?(path) && File.size(path).positive?
  end

  def self.render_pdf_pages(pdf, directory, dpi: 150)
    FileUtils.mkdir_p(directory)
    prefix = File.join(directory, 'page')
    cmd = ['pdftoppm']
    cmd += ['-r', dpi.to_s] if dpi
    cmd << LeeniPlatform.safe_arg_path(pdf) << prefix
    output, status = Open3.capture2e(*cmd)
    return { status: :render_failed, pdf: pdf, error: output.to_s.strip } unless status.success?

    pages = Dir.glob("#{File.basename(prefix)}-*.ppm", base: directory)
               .map { |rel| File.join(directory, rel) }
               .select { |path| File.file?(path) }
               .sort_by { |path| path[/-(\d+)\.ppm\z/, 1].to_i }
    return { status: :no_pages, pdf: pdf } if pages.empty? || pages.any? { |path| File.empty?(path) }

    pages
  rescue SystemCallError => e
    { status: :render_error, pdf: pdf, error: e.message }
  end

  def self.compare_rendered_page_lists(original_pages, rebuilt_pages)
    if original_pages.size != rebuilt_pages.size
      return { status: :page_count_diff, original_count: original_pages.size, rebuilt_count: rebuilt_pages.size }
    end

    original_pages.each_with_index do |original, index|
      return { status: :page_diff, page: index + 1 } unless FileUtils.compare_file(original, rebuilt_pages[index])
    end
    { status: :match }
  end

  def self.check_type3_fonts(pdf_path)
    return nil unless LaTeXUtils.command_available?('pdffonts') && File.file?(pdf_path) && File.size(pdf_path).positive?

    stdout, status = Open3.capture2e('pdffonts', LeeniPlatform.safe_arg_path(pdf_path))
    return nil unless status.success? && stdout.include?('Type 3')

    names = extract_type3_font_names(stdout)
    return nil if names.empty?

    pages = find_type3_font_pages(pdf_path)
    objects = stdout.lines.grep(/\s+Type 3\s+/).filter_map { |line| line[/\s(\d+)\s+\d+\s*$/, 1] }.uniq
    { fonts: names, pages: pages, glyph_kind: classify_type3_fonts(pdf_path, objects) }
  rescue StandardError
    nil
  end

  def self.extract_type3_font_names(stdout)
    names = []
    stdout.each_line do |line|
      next if line.start_with?('name ', '---')
      next unless line =~ /\s+Type 3\s+/

      parts = line.split
      names << (parts[0] || '[none]')
    end
    names.uniq
  end

  # Only downgrade when every glyph uses known vector operators. Resource calls
  # and unfamiliar syntax remain unknown rather than being assumed scalable.
  TYPE3_VECTOR_OPERATORS = %w[d0 d1 q Q cm m l c v y h re S s f F f* B B* b b* n W W*
                              w J j M d G g RG rg K k].freeze
  TYPE3_NUMBER = /\A[+-]?(?:\d+(?:\.\d*)?|\.\d+)\z/

  def self.classify_type3_fonts(pdf_path, objects)
    return :unavailable unless LaTeXUtils.command_available?('mutool')
    return :unknown if objects.empty?

    kinds = objects.map { |object| classify_type3_object(pdf_path, object) }
    return :bitmap if kinds.include?(:bitmap)

    kinds.all?(:vector) ? :vector : :unknown
  end

  def self.classify_type3_object(pdf_path, object)
    dictionary = decoded_pdf_object(pdf_path, "#{object}/CharProcs")
    return :unknown unless dictionary

    entries = dictionary[/<<\s*(.*?)\s*>>/m, 1]
    return :unknown unless entries

    references = %r{/[^\s/<>]+\s+\d+\s+\d+\s+R}
    return :unknown unless entries.gsub(references, '').strip.empty?

    glyph_count = entries.scan(references).size
    output = decoded_pdf_object(pdf_path, "#{object}/CharProcs/*")
    return :unknown unless output && glyph_count.positive?

    streams = output.scan(/\bstream\r?\n(.*?)endstream/m).flatten
    return :unknown unless streams.size == glyph_count

    kinds = streams.map { |stream| classify_type3_glyph(stream) }
    return :bitmap if kinds.include?(:bitmap)

    kinds.all?(:vector) ? :vector : :unknown
  end

  def self.decoded_pdf_object(pdf_path, path)
    output, error, status = Open3.capture3('mutool', 'show', LeeniPlatform.safe_arg_path(pdf_path), path)
    return output.b if status.success? && error.empty?

    nil # Repair warnings or failed decoding cannot establish vector glyphs.
  rescue StandardError
    nil # Inspection is optional; callers retain the alert on failure.
  end

  def self.classify_type3_glyph(stream)
    tokens = stream.gsub(/%[^\r\n]*/, '').gsub(/[\[\]]/, ' ').split
    return :bitmap if tokens.include?('BI')
    return :unknown unless tokens.include?('d0') || tokens.include?('d1')

    tokens.all? { |token| TYPE3_NUMBER.match?(token) || TYPE3_VECTOR_OPERATORS.include?(token) } ? :vector : :unknown
  end

  def self.type3_font_message(type3)
    pages = type3[:pages].empty? ? '' : " on page #{type3[:pages].join(', ')}"
    kind = type3[:glyph_kind]
    detail = { vector: 'all glyphs confirmed vector', bitmap: 'bitmap glyphs detected',
               unavailable: 'MuPDF/mutool is not installed' }.fetch(kind, 'glyph inspection inconclusive')
    message = "Type 3 fonts: #{type3[:fonts].join(', ')}#{pages} (#{detail})."
    return message if kind == :vector

    mutool_hint = if kind == :unavailable
                    ' Type 3 does not necessarily mean bitmap. Install MuPDF (the package providing mutool) ' \
                      'and ensure mutool is on PATH to enable automatic vector checks.'
                  elsif kind == :unknown
                    ' Type 3 does not necessarily mean bitmap.'
                  else
                    ''
                  end
    "#{message}#{mutool_hint} " \
      'Bitmap fonts may look pixelated; check the publisher\'s requirements. ' \
      'Regenerate affected figures with scalable fonts (for Matplotlib, set pdf.fonttype = 42); ' \
      'for LaTeX text, consider lmodern. To keep this diagnostic as a warning, ' \
      'set "alert_as_warning": ["type3_font"] in .l.jsonc or ~/.config/leeni/config.jsonc.'
  end

  def self.find_type3_font_pages(pdf_path)
    total_pages = pdf_page_count(pdf_path)
    return [] if total_pages > 100

    pages = []
    (1..total_pages).each do |p|
      out, status = Open3.capture2e('pdffonts', '-f', p.to_s, '-l', p.to_s, LeeniPlatform.safe_arg_path(pdf_path))
      pages << p if status.success? && out.include?('Type 3')
    end
    pages
  rescue StandardError
    []
  end
end
