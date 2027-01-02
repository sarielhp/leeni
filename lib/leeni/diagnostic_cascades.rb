# frozen_string_literal: true

# ==============================================================================
# lib/leeni/diagnostic_cascades.rb
#
# Error cascade suppression, repeated-fault merging, and runaway retagging.
# Extracted from lib/leeni/diagnostic_summary.rb; included by LaTeXDiagnostics.
# ==============================================================================

module LaTeXDiagnostics
  module Cascades
    SAME_LINE_CASCADE_PRIMARIES = %i[improper_hyphenation tikz_external_failed siunitx_incompatible_package].freeze
    BRACKET_IN_OPTION = /\[[^\]\[]*=\s*(\[[^\]\[]*\][^,\]]*)/
    RUNAWAY_IDS = %i[file_ended_while_scanning paragraph_ended_before_complete].freeze

    def suppress_unlocated_dropped_text(errors, brace_errors = [])
      unlocated = errors.select { |error| error[:catalog_id] == :dropped_text && error[:line].to_i <= 0 }
      unlocated.size == errors.size && brace_errors.empty? ? errors : errors - unlocated
    end

    def merge_repeated_faults(errors)
      seen = {}
      errors.reject do |error|
        key = repeated_fault_key(error)
        key && seen.key?(key).tap { seen[key] = true }
      end
    end

    def repeated_fault_key(error)
      case error[:catalog_id]
      when :illegal_parameter_number then [format_display_path(error[:file]), error[:line]]
      when :unknown_package_option then error[:text].to_s[/Unknown option [`'][^']+'/]
      when :siunitx_incompatible_package then error[:text].to_s[/Package [`'][^']+' incompatible/]
      end
    end

    def suppress_ampersand_cascades(errors)
      primary = errors.select { |error| error[:catalog_id] == :wrong_catcode_ampersand }
      return errors if primary.empty?

      last = primary.map { |error| error[:line].to_i }.max
      errors.reject do |error|
        next true if error[:catalog_id] == :undefined_control_sequence && error[:token].to_s.start_with?('\pgf@matrix@')

        error[:catalog_id] == :dropped_text && error[:line].to_i.between?(last - 20, last)
      end
    end

    def suppress_hyphenation_cascades(errors)
      primaries = errors.select { |error| SAME_LINE_CASCADE_PRIMARIES.include?(error[:catalog_id]) }
                        .uniq { |error| [format_display_path(error[:file]), error[:line]] }
      return errors if primaries.empty?

      errors.reject do |error|
        next false if primaries.any? { |primary| error.equal?(primary) }

        place = [format_display_path(error[:file]), error[:line]]
        primaries.any? do |primary|
          [format_display_path(primary[:file]), primary[:line]] == place || external_cascade?(primary, error)
        end
      end
    end

    def suppress_runaway_group_notes(errors)
      ends = errors.select { |error| error[:catalog_id] == :paragraph_ended_before_complete }
      return errors if ends.empty?

      errors.reject do |error|
        error[:catalog_id] == :unclosed_group_at_end && ends.any? { |stop| opened_in_paragraph?(error, stop) }
      end
    end

    def opened_in_paragraph?(note, stop)
      return false unless format_display_path(note[:file]) == format_display_path(stop[:file])

      opened = note[:line].to_i
      ended = stop[:line].to_i
      return false unless opened.positive? && opened <= ended

      lines = LaTeXUtils.source_lines(stop[:file])
      ((opened + 1)...ended).none? { |no| lines[no - 1].to_s.strip.empty? }
    end

    def retag_verbatim_runaways(errors)
      candidates = respond_to?(:collect_source_candidates, true) ? collect_source_candidates : [@filename]
      verbatims = candidates.each_with_object({}) do |file, map|
        v = scan_environments(LaTeXUtils.safe_read(file))[:verbatim]
        map[format_display_path(file)] = v if v
      end
      return errors if verbatims.empty?

      entry = LaTeXErrorCatalog.find_by_id(:verbatim_environment_unclosed)
      primaries = []
      errors.each do |error|
        next unless error[:catalog_id] == :file_ended_while_scanning

        verbatim = verbatims[format_display_path(error[:file])]
        next unless verbatim && verbatim[:line] == error[:line].to_i

        error[:catalog] = (error[:catalog] || {}).merge(
          hint: LaTeXErrorCatalog.resolve_hint(entry[:hint], "{#{verbatim[:name]}}, \\end{#{verbatim[:end]}}")
        )
        primaries << error
      end
      return errors if primaries.empty?

      places = primaries.map { |p| error_place(p) }.uniq
      errors.reject { |error| primaries.none? { |p| error.equal?(p) } && places.include?(error_place(error)) }
    end

    def retag_bracket_runaways(errors)
      errors.each do |error|
        next unless RUNAWAY_IDS.include?(error[:catalog_id])

        src = error[:file] && File.file?(error[:file].to_s) ? error[:file] : @filename
        lines = LaTeXUtils.source_lines(src)
        root = error.dig(:catalog, :root_line).to_i
        value = bracket_option_value(lines, root.positive? ? root : error[:line].to_i)
        next unless value

        error[:catalog] = (error[:catalog] || {}).merge(
          hint: "The ] of '#{value}' ends the optional argument early; brace the value ({#{value}})"
        )
      end
    end

    def bracket_option_value(lines, line)
      return nil unless line.positive?

      [line - 1, line].map { |no| lines[no - 1] }.compact.each do |text|
        found = LaTeXUtils.strip_latex_comments(text)[BRACKET_IN_OPTION, 1]
        return found.strip if found
      end
      nil
    end
  end
end
