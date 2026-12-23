# frozen_string_literal: true

# ==============================================================================
# lib/leeni/diagnostic_box_advice.rb
#
# Hints on overfull lines: XeLaTeX breaks them without microtype's font
# expansion, which LuaLaTeX has, and biblatex sets the bibliography without
# extra stretch.
# Part of LaTeXDiagnostics (lib/leeni/diagnostics.rb), which includes it.
# ==============================================================================

module LaTeXDiagnostics
  # The same paper can fit under LuaLaTeX and stick out under XeLaTeX, and
  # nothing in XeLaTeX's log says so. One box per build carries the hint, the
  # first in reading order: it is about the build, not about that line only.
  module BoxAdvice
    # Loaded by microtype under XeTeX only, where it can do no font expansion.
    MICROTYPE_ON_XETEX = %r{[/\\]microtype-xetex\.def\b}
    BIBLATEX_LOADED = %r{[/\\]biblatex\.sty\b}
    BIB_STRETCH_SET = /\\AtBeginBibliography\b[^%\n]*(?:\\emergencystretch|\\sloppy)/
    # A box this much too wide is a figure, a table or a rule, not a line break.
    MAX_LINE_BREAK_PT = 72.0

    ENGINE_HINT = 'XeLaTeX and LuaLaTeX break lines differently: microtype has no font expansion ' \
                  'under XeLaTeX, so this line may fit under LuaLaTeX'
    BIB_STRETCH_HINT = 'try \\AtBeginBibliography{\\emergencystretch=3em} in the preamble, ' \
                       'which lets TeX stretch the spaces of bibliography lines'

    def advise_overfull_lines!(items, content)
      lines = items.select { |item| overfull_text_line?(item) }
      return if lines.empty?

      bib_line = first_in_reading_order(lines.select { |item| item[:bib_key] }) if bib_stretch_missing?(content)
      hints = []
      hints << ENGINE_HINT if content.match?(MICROTYPE_ON_XETEX)
      hints << BIB_STRETCH_HINT if bib_line
      return if hints.empty?

      target = bib_line || first_in_reading_order(lines)
      target[:catalog] = (target[:catalog] || {}).merge(hint: hints.join('; '))
    end

    private

    def overfull_text_line?(item)
      overfull_hbox?(item) && item[:raw_text].to_s.include?(' in paragraph at lines ') &&
        item[:severity].to_f <= MAX_LINE_BREAK_PT
    end

    def bib_stretch_missing?(content)
      content.match?(BIBLATEX_LOADED) &&
        collect_source_candidates.none? { |file| LaTeXUtils.safe_read(file).match?(BIB_STRETCH_SET) }
    end

    # Alerts before warnings, then by file and line, as the reports list them.
    def first_in_reading_order(items)
      items.min_by { |item| [item[:tier] == 'alerts' ? 0 : 1, item[:file].to_s, item[:line].to_i] }
    end
  end
end
