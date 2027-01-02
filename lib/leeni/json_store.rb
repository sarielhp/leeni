# frozen_string_literal: true

# ==============================================================================
# lib/leeni/json_store.rb
#
# Guarded JSON hash persistence helper: rejects symlinks, enforces a byte cap,
# verifies the root value is a Hash, and writes atomically via LeeniPlatform.
# ==============================================================================

require 'json'
require_relative 'platform'

module LeeniJsonStore
  DEFAULT_MAX_BYTES = 16 * 1024 * 1024

  module_function

  # Reads a JSON object from `path`, returning nil when missing, symlinked
  # (unless opted out), oversized, corrupt, or not a Hash.
  def read_hash(path, max_bytes: DEFAULT_MAX_BYTES, reject_symlink: true)
    return nil if path.nil? || path.to_s.empty?
    return nil if reject_symlink && File.symlink?(path)
    return nil unless File.file?(path) && File.size(path) <= max_bytes

    data = JSON.parse(File.binread(path))
    data.is_a?(Hash) ? data : nil
  rescue JSON::ParserError, SystemCallError, TypeError, ArgumentError
    nil
  end

  def write_hash(path, data, pretty: false)
    payload = pretty ? JSON.pretty_generate(data) : JSON.generate(data)
    LeeniPlatform.atomic_write(path, payload)
  end
end
