# frozen_string_literal: true

# ==============================================================================
# lib/leeni/log_promoter.rb
#
# TeX finishes some malformed runs with exit status 0 and only a note in the
# log: \end{document} inside an open group or conditional, an \include target
# that does not exist, a glyph missing from the font, or a body that typeset
# no pages at all. Each note is rewritten here into a synthetic `!` error
# block so that every downstream recogniser treats it like a compiler error.
# With \tracinglostchars=3 (set by leeni) TeX itself raises a missing glyph as
# an error, "! Missing character: ..." in pdfTeX and XeTeX; that form is folded
# into the same message so the hint and repeat count stay the same. The level
# is set after the preamble, since packages may reset it. TeX resets its
# 100-error limit every paragraph, so only 100+ lost glyphs in one paragraph
# can stop a run. A fatal xdvipdfmx message, printed to the terminal only, is
# promoted the same way.
# ==============================================================================

module LaTeXLogPromoter
  # XeTeX's page markers ("[183", "]") and the driver's message share the
  # terminal and interleave around the message when the machine is loaded.
  TEX_PROGRESS = '[\\[\\]\\d ]*'
  TRIGGER = /\\end occurred|^No file \S+\.tex\.|^(?:! |.+?:\d+: )?Missing character: |^No pages of output\.|^pdfTeX warning \(ext4\): destination|^#{TEX_PROGRESS}xdvipdfmx:fatal: /
  DUPLICATE_DESTINATION = /^pdfTeX warning \(ext4\): destination with the same identifier \(name\{(.+?)\}\) has been already used, duplicate ignored/
  UNCLOSED_GROUP_NOTICE = /^\(\\end occurred inside a group at level \d+\)\s*$/
  UNCLOSED_GROUP_DETAIL = /^### (.+? group) \(level \d+\) entered at line (\d+) \((.+)\)\s*$/
  UNCLOSED_CONDITIONAL = /^\(\\end occurred when (\\\w+) on line (\d+) was incomplete\)\s*$/
  MISSING_INCLUDE = /^No file (\S+\.tex)\.\s*$/
  MISSING_CHARACTER = /^(?:! |(?<at>.+?:\d+: ))?Missing character: There is no (?<glyph>.+?) in font (?<font>.+?)[.!]?\s*$/
  NULLFONT_NOTE = /^(?:! |.+?:\d+: )?Missing character: There is no .+? in font nullfont[.!]?[ \t]*\n/
  # LuaTeX reports the characters at shipout, each followed by a few lines
  # of context; the run goes on across them while no error intervenes.
  NULLFONT_RUN = /(?:#{NULLFONT_NOTE.source}(?:(?:^(?!! |\S+:\d+: |Missing character: )[^\n]*\n){1,8}(?=#{NULLFONT_NOTE.source}))?)+(?:^\.\n(?:^(?:<[^>\n]+>|[ \t]+)[^\n]*\n)*)?/
  NO_PAGES = /^No pages of output\.\s*$/
  DRIVER_IMAGE_FAILED = /^#{TEX_PROGRESS}xdvipdfmx:fatal: #{TEX_PROGRESS}Image inclusion failed for "(?<path>.+?)" \(page=(?<page>\d+)\)\.?#{TEX_PROGRESS}\s*$/
  DRIVER_FATAL = /^#{TEX_PROGRESS}xdvipdfmx:fatal: #{TEX_PROGRESS}(?<what>.+?)\.?\s*$/

  COMPILER_ERROR = /^(?:!\s+\S|Runaway argument\?|Error:\s|.+?:\d+:\s+(?!warning\b)(?!\(see\b)\S)/i
  PENDING_BIBLIOGRAPHY = /^No file \S+\.bbl\.|\(re\)run Biber|Please run BibTeX/i

  def self.promote(text)
    return text unless text.match?(TRIGGER)

    # An empty output after a real compiler error is a consequence, not a
    # second fault, and a bibliography-only body has no pages until the
    # bibliography tool has run; the no-pages note is left alone in both cases.
    text = collapse_dropped_text(text)
    skip_no_pages = text.match?(COMPILER_ERROR) || text.match?(PENDING_BIBLIOGRAPHY)
    state = { armed: false, seen: {}, counts: missing_character_counts(text), skip_no_pages: skip_no_pages }
    text.each_line.map { |line| rewrite_line(line, state) }.join
  end

  # The `###` group listing is only promoted when it directly follows TeX's
  # own notice, so document text that merely talks about groups stays inert.
  def self.rewrite_line(line, state)
    if line.match?(UNCLOSED_GROUP_NOTICE)
      state[:armed] = true
      return ''
    end
    if state[:armed] && (m = line.match(UNCLOSED_GROUP_DETAIL))
      return error("\\end{document} reached inside an unclosed #{m[1]} opened by '#{m[3]}' on line #{m[2]}", m[2])
    end

    state[:armed] = false unless line.strip.empty? || line.start_with?('###')
    rewrite_standalone_line(line, state)
  end

  def self.rewrite_standalone_line(line, state)
    if (m = line.match(UNCLOSED_CONDITIONAL))
      error("\\end{document} reached inside an unfinished #{m[1]} conditional started on line #{m[2]}", m[2])
    elsif (m = line.match(MISSING_INCLUDE))
      error("\\include target '#{m[1]}' not found, so its contents were skipped")
    elsif (m = line.match(MISSING_CHARACTER))
      rewrite_missing_character(m, state)
    elsif (m = line.match(DUPLICATE_DESTINATION))
      rewrite_duplicate_destination(m[1], state)
    elsif (m = line.match(DRIVER_IMAGE_FAILED) || line.match(DRIVER_FATAL))
      rewrite_driver_fatal(m)
    elsif line.match?(NO_PAGES) && !state[:skip_no_pages]
      error('No pages of output: the document body typeset nothing, so no PDF was written')
    else
      line
    end
  end

  # XeTeX hands its pages to xdvipdfmx through a pipe. When the driver dies
  # (most often on an image page that does not exist), its message goes to the
  # terminal only, and XeTeX is killed by SIGPIPE mid-document or reports a
  # bare "Error 256 (driver return code)" at the end.
  def self.rewrite_driver_fatal(match)
    generic = "PDF driver xdvipdfmx failed: #{match[:what] if match.names.include?('what')}, so no PDF was written"
    return error(generic, note: false) unless match.names.include?('path')

    path = match[:path].delete_prefix('./')
    error("PDF driver could not include page #{match[:page]} of image '#{path}' " \
          '(the file has fewer pages, or is damaged), so no PDF was written', note: false)
  end

  # One error per distinct glyph and font; TeX repeats the note per occurrence.
  # A -file-line-error prefix ("./ch.tex:162: ") is kept so the error stays
  # with the file that lost the glyph.
  def self.rewrite_missing_character(match, state)
    key = [match[:glyph], match[:font]]
    return '' if state[:seen][key] || space_glyph?(match[:glyph])

    state[:seen][key] = true
    count = state[:counts][key]
    times = count > 1 ? " (#{count} occurrences)" : ''
    text = error("Missing character: there is no #{visible_glyph(match[:glyph])} in font #{font_name(match[:font])}, " \
                 "so the glyph was dropped from the PDF#{times}", note: false)
    match[:at] ? text.sub(/\A! /, match[:at]) : text
  end

  # A font without a space glyph (an initials or symbol font that fontspec
  # sets up, TeX.SE 499206) loses nothing visible: TeX makes spaces as glue.
  def self.space_glyph?(glyph)
    glyph.to_s.match?(/\A\s*(?:\(U\+0020\)|\("20\))?\s*\z/)
  end

  # A zero-width or control character would vanish from the message too; name
  # it by code point instead ("U+200B (invisible character)").
  def self.visible_glyph(glyph)
    first = glyph.to_s[0]
    return glyph unless first && first != ' ' && first.match?(/\A[\p{Cf}\p{Zs}\p{Cc}\p{Mn}]\z/)

    format('U+%04X (invisible character)', first.ord)
  end

  # xetex spells the font as `[lmroman10-regular]:mapping=tex-text;`; keep the name.
  def self.font_name(font)
    font.sub(/:.*\z/, '').delete('[]"').strip
  end

  # pdfTeX's duplicate-destination note is not a LaTeX warning, so the warning
  # scanner never sees it; it becomes one (an alert downstream), once per name.
  # Links to a duplicated anchor all land on its first occurrence.
  def self.rewrite_duplicate_destination(name, state)
    key = [:destination, name]
    return '' if state[:seen][key]

    state[:seen][key] = true
    count = state[:counts][key]
    times = count > 1 ? " (#{count} occurrences)" : ''
    "LaTeX Warning: Duplicate hyperlink destination '#{name}'#{times}; every link to it lands on the first occurrence.\n\n"
  end

  # Text typeset where no font is active (in a picture, outside any node) is
  # dropped character by character, one note each, in order: a run of
  # consecutive notes spells the dropped text, which is one fault (and one
  # error, located by that text) rather than a missing glyph per letter.
  def self.collapse_dropped_text(text)
    text.gsub(NULLFONT_RUN) do |block|
      # The engines add the code: ' ("73)' (pdfTeX), ' (U+0073)' (XeTeX, LuaTeX).
      glyphs = block.each_line.filter_map { |line| line[MISSING_CHARACTER, :glyph] }
      dropped = glyphs.map { |glyph| glyph.sub(/ \((?:"\h+|U\+\h+)\)\z/, '') }.join
      error("Text typeset with no font (nullfont) was dropped from the PDF: '#{dropped}'", note: false)
    end
  end

  def self.missing_character_counts(text)
    text.each_line.with_object(Hash.new(0)) do |line, counts|
      if (m = line.match(MISSING_CHARACTER))
        counts[[m[:glyph], m[:font]]] += 1
      elsif (m = line.match(DUPLICATE_DESTINATION))
        counts[[:destination, m[1]]] += 1
      end
    end
  end

  def self.error(what, line_no = nil, note: true)
    tail = line_no ? "\nl.#{line_no}\n" : "\n"
    suffix = note ? ' (TeX only notes this; leeni flags it as an error)' : ''
    "! [leeni] #{what}#{suffix}.#{tail}"
  end
end
