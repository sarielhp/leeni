# frozen_string_literal: true

# ==============================================================================
# lib/leeni/diagnostic_source_confinement.rb
#
# The invariant on diagnostic locations: when the pass left a recorder file,
# a diagnostic may only point into a file TeX read (LeeniDocumentSources).
# Part of LaTeXDiagnostics (lib/leeni/diagnostics.rb), which includes it.
# ==============================================================================

require_relative 'document_sources'

module LaTeXDiagnostics
  # TeX is reading some file whenever it reports, and -recorder lists every
  # file it opens, so a location outside the .fls is a leeni bug: the log's
  # file stack was misparsed or a source search guessed. Strict mode (the
  # tests) raises; otherwise the location is dropped, since a wrong one sends
  # the author to the wrong place, and the message says so.
  module SourceConfinement
    TIERS = %i[errors alerts warnings whatevers].freeze
    UNPLACED_NOTE = ' [leeni could not place this message: a leeni bug, please report it]'
    # Every field that carries a location; the catalog keeps its own copy.
    LOCATION_KEYS = %i[line line_end col root_line root_col].freeze

    def confine_to_document_sources!(analysis)
      sources = document_sources
      return analysis unless sources

      TIERS.each do |tier|
        analysis[tier].each { |item| unplace_foreign_location!(item, sources) unless sources.allows?(item[:file]) }
      end
      analysis
    end

    private

    def unplace_foreign_location!(item, sources)
      if LeeniDocumentSources.strict?
        raise LeeniDocumentSources::ForeignLocation,
              "#{item[:file]}:#{item[:line]} is not in #{sources.fls_path}: #{item[:text].to_s.lines.first}"
      end

      strip_location_prefix!(item)
      item[:text] = "#{item[:text].to_s.chomp}#{UNPLACED_NOTE}"
      item[:err_block] = ["#{item[:err_block].first}#{UNPLACED_NOTE}", *item[:err_block].drop(1)] if item[:err_block]&.any?
      LOCATION_KEYS.each { |key| item[key] = nil }
      if item[:catalog].is_a?(Hash)
        item[:catalog] = item[:catalog].dup
        item[:catalog].delete(:root_line)
        item[:catalog].delete(:root_col)
      end
      item.merge!(file: LeeniDocumentSources::UNPLACED_FILE, line_str: '', unplaced: true)
      color = item[:base_color] || (item[:tier].to_s.start_with?('error') ? :red : :yellow)
      item[:formatted] = format_diagnostic_line('', item[:text], color)
    end

    # TeX's file-line-error form starts the message with the location itself.
    def strip_location_prefix!(item)
      bare = item[:file].to_s.delete_prefix('./')
      prefix = %r{\A(?:\./)?#{Regexp.escape(bare)}:\d+:\s*}
      item[:text] = item[:text].to_s.sub(prefix, '')
      item[:err_block] = [item[:err_block].first.to_s.sub(prefix, ''), *item[:err_block].drop(1)] if item[:err_block]&.any?
    end
  end
end
