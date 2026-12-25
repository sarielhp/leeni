# frozen_string_literal: true

# ==============================================================================
# lib/leeni/diagnostic_record.rb
#
# Canonical structured diagnostic data models.
# ==============================================================================

require 'json'

module Leeni
  DiagnosticRecord = Struct.new(
    :file,
    :line,
    :col,
    :tier,
    :category,
    :message,
    :token,
    :root_cause,
    :did_you_mean,
    :hint,
    :why,
    :fix,
    :doc_slug,
    :index,
    :repeat_count,
    keyword_init: true
  ) do
    def to_h
      super.compact
    end

    def error?
      t = tier.to_s
      %w[error errors].include?(t)
    end

    def alert?
      t = tier.to_s
      %w[alert alerts].include?(t)
    end

    def warning?
      t = tier.to_s
      %w[warning warnings].include?(t)
    end

    def whatever?
      t = tier.to_s
      %w[whatever whatevers].include?(t)
    end
  end

  DiagnosticResult = Struct.new(
    :success,
    :exit_code,
    :pdf_path,
    :records,
    :summary,
    :folded_counts,
    :log_tail,
    :build,
    keyword_init: true
  ) do
    def initialize(*)
      super
      self.records ||= []
      self.summary ||= { errors: 0, alerts: 0, warnings: 0, whatevers: 0 }
      self.folded_counts ||= {}
    end

    def to_h
      {
        success: success,
        exit_code: exit_code,
        pdf_path: pdf_path,
        summary: summary,
        diagnostics: records.map(&:to_h),
        folded_counts: folded_counts,
        log_tail: log_tail,
        build: build
      }.compact
    end

    def to_json(*args)
      JSON.generate(to_h, *args)
    end
  end

  # Structured internal diagnostic item passed between log parsing, alert
  # collectors, cascade filters, source confinement, and terminal/JSON renderers.
  # Supports Hash-style item[:key] access while raising NameError on unknown keys.
  DiagnosticItem = Struct.new(
    :file, :line, :line_end, :col, :line_str,
    :root_line, :root_col,
    :text, :raw_text, :formatted, :err_block, :extra_lines, :runaway_text,
    :tier, :type, :category, :alert_type, :base_color,
    :catalog, :catalog_id, :token, :severity,
    :index, :log_index, :item_count, :repeat_count, :repeat_lines,
    :source, :synthetic, :has_alert, :unplaced,
    :bib_entry, :bib_key, :citekey, :companion_to,
    keyword_init: true
  ) do
    def self.wrap(obj)
      obj.is_a?(self) ? obj : new(**obj)
    end

    def merge!(attrs)
      attrs.each { |key, value| self[key] = value }
      self
    end

    def merge(attrs)
      dup.merge!(attrs)
    end

    def delete(key)
      old = self[key]
      self[key] = nil
      old
    end

    def key?(key)
      members.include?(key.to_sym) && !self[key].nil?
    end

    def to_h
      super.compact
    end
  end

  # What one compiler log says, decided before anything is printed: the four
  # tiers as DiagnosticItem structs (errors already prepared), the error count,
  # and the pre-flight brace errors among them. `records` caches, per tier, the
  # normalised records the machine-readable renderers (--json, -llm) share.
  DiagnosticAnalysis = Struct.new(:errors, :alerts, :warnings, :whatevers, :error_count, :brace_errors, :records,
                                  keyword_init: true)
end

LaTeXDiagnosticItem = Leeni::DiagnosticItem
LaTeXDiagnosticRecord = Leeni::DiagnosticRecord
LaTeXDiagnosticResult = Leeni::DiagnosticResult
