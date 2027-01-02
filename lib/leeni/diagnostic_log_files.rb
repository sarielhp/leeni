# frozen_string_literal: true

# ==============================================================================
# lib/leeni/diagnostic_log_files.rb
#
# File-stack tracking and diagnostic boundary predicates for TeX engine logs.
# Included by LaTeXDiagnostics::LogParsing.
# ==============================================================================

module LaTeXDiagnostics
  module LogFiles
    PKG_WARNING_CONT = /\A\([-\w.@*]+\)\s/

    def track_log_file(line, file_stack)
      return if skip_log_file_tracking?(line)

      pos = -1
      while (pos = line.index(/[()]/, pos + 1))
        if line[pos] == ')'
          file_stack.pop if file_stack.size > 1
        elsif (m = line[pos..].match(LOG_FILE_PATTERN))
          file_stack.push(m[1] || m[2])
          pos += m[0].length - 1
        else
          file_stack.push(nil)
        end
      end
    end

    def skip_log_file_tracking?(line)
      line =~ WARNING_LINE_PATTERN ||
        line =~ /^(?:Overfull|Underfull)/ || line =~ /^!\s+/ || line =~ /^Error:\s+/i ||
        line =~ /^Missing character:/ || line =~ /^(?:LIT_LBL|BIB_ENTRY|LEENI_FLOAT_IN_BOX):/ ||
        line =~ /^l\.\d+\b/ || line =~ /^<(?:argument|inserted text|to be read again|recently read|read \d+)>/ ||
        line.match?(%r{^\s*(?:\[\])?\\[A-Z][A-Z0-9]*/\S+\s})
    end

    def current_log_file(file_stack)
      file_stack.reverse_each.find { |f| !f.nil? } || @filename
    end

    def file_open_line?(line)
      line.match?(%r{^\s*\((?:"|\.[\\/]|#{LOG_FILE_DRIVE}[a-zA-Z0-9_\-./]+?\.(?:tex|sty|cls|aux|bbl|bib))})
    end

    def diagnostic_boundary_line?(line)
      return false if line.match?(PKG_WARNING_CONT)

      line.strip.empty? || line =~ /^(?:BIB_ENTRY|LIT_LBL|LEENI_FLOAT_IN_BOX):/ ||
        line =~ WARNING_LINE_PATTERN || line =~ /^(?:Overfull|Underfull)/ || line =~ /^\[\d+\]/ ||
        line =~ /^!\s+/ || line =~ /^.+:\d+:/ || line =~ /^Runaway argument\?/ || line =~ /^\s*\)/ ||
        file_open_line?(line)
    end
  end
end
