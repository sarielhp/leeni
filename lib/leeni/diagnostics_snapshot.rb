# frozen_string_literal: true

# ==============================================================================
# lib/leeni/diagnostics_snapshot.rb
#
# Per-target diagnostic snapshot (`diagnostics.<stem>.<8hex>.json`) stored
# alongside `project.json` in each build directory. Captures all four tiers
# unfiltered so `l --diagnostics` and external tools can inspect or re-format
# the last build's diagnostics without invoking TeX.
# ==============================================================================

require 'digest'
require 'json'
require 'time'
require_relative 'version'
require_relative 'json_store'
require_relative 'platform'
require_relative 'build_workspace'

module LeeniDiagnosticsSnapshot
  FORMAT = 1
  MAX_SNAPSHOT_BYTES = 16 * 1024 * 1024
  PREFIX = 'diagnostics.'
  TIERS = %i[errors alerts warnings whatevers].freeze
  EXCLUDING_OPTIONS = %i[
    zip zip_alone verify sandbox arxiv make_indep dry_run
    analyze_log bib_missing deps meta_only
  ].freeze

  module_function

  def filename_for(main_file)
    name = File.basename(main_file.to_s)
    base = File.basename(name, '.tex')
    safe = base.gsub(/[^a-zA-Z0-9._-]/, '_')
    safe = 'document' if safe.empty?
    digest = Digest::SHA256.hexdigest(name)[0, 8]
    "#{PREFIX}#{safe}.#{digest}.json"
  end

  def path(build_dir, main_file)
    File.join(build_dir, filename_for(main_file))
  end

  def exist?(build_dir, main_file)
    return false if build_dir.nil? || build_dir.to_s.empty?

    p = path(build_dir, main_file)
    !File.symlink?(p) && File.file?(p)
  end

  def skip?(options, build_dir)
    return true if ENV['LEENI_NO_SNAPSHOT'] == '1'
    return true if build_dir.nil? || build_dir.to_s.empty? || !File.directory?(build_dir)
    return true if options && EXCLUDING_OPTIONS.any? { |k| options[k] }

    false
  end

  def read(build_dir, main_file)
    return nil unless exist?(build_dir, main_file)

    data = LeeniJsonStore.read_hash(path(build_dir, main_file), max_bytes: MAX_SNAPSHOT_BYTES)
    valid_snapshot?(data) ? data : nil
  end

  def valid_snapshot?(data)
    data.is_a?(Hash) && data['format'] == FORMAT && data['diagnostics'].is_a?(Array) &&
      data['diagnostics'].all?(Hash)
  end

  def failed?(error_present:, alerts:, warnings:, werror:)
    error_present || (werror == true && (alerts.any? || warnings.any?))
  end

  def write!(build_dir:, main_file:, payload:)
    return nil unless build_dir && File.directory?(build_dir)

    LeeniPlatform.atomic_write(path(build_dir, main_file), JSON.pretty_generate(payload))
    payload
  rescue SystemCallError, JSON::GeneratorError
    nil
  end

  def build_payload(project_dir:, main_file:, build_dir:, engine:, pdf_path:, status:,
                    success:, exit_code:, final_profile:, sources:, records_by_tier:, log_tail: nil)
    payload = {
      format: FORMAT,
      leeni_version: Leeni::VERSION,
      generated_at: Time.now.utc.iso8601(3),
      build_id: Random.urandom(16).unpack1('H*'),
      project_dir: LeeniBuildWorkspace.canonical_path(project_dir),
      main_file: File.basename(main_file.to_s),
      build_dir: LeeniBuildWorkspace.canonical_path(build_dir),
      engine: engine,
      pdf_path: pdf_path,
      status: status,
      success: success,
      exit_code: exit_code,
      final_profile: final_profile == true,
      sources: Array(sources).uniq,
      summary: tier_summary(records_by_tier),
      diagnostics: TIERS.flat_map { |tier| Array(records_by_tier[tier]) }
    }
    payload[:log_tail] = log_tail unless log_tail.nil?
    payload
  end

  def tier_summary(records_by_tier)
    TIERS.to_h { |tier| [tier, Array(records_by_tier[tier]).size] }
  end
end
