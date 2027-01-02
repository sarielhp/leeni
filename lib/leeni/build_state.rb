# frozen_string_literal: true

# ==============================================================================
# lib/leeni/build_state.rb
#
# Racy-safe stat-cache helpers for build up-to-date checks and source snapshots:
# compares (size, mtime_ns, ctime_ns, ino) with a 2.1s racy window (covers FAT
# 2s granularity) and a wall-clock rollback guard before skipping SHA256.
# ==============================================================================

require 'digest'
require_relative 'json_store'

module LeeniBuildState
  RACY_STAT_WINDOW_NS = 2_100_000_000
  STATE_FILE = '.build_state.json'

  def self.state_path(junk_dir) = File.join(junk_dir, STATE_FILE)
  def self.read(junk_dir) = LeeniJsonStore.read_hash(state_path(junk_dir))
  def self.write(junk_dir, data) = LeeniJsonStore.write_hash(state_path(junk_dir), data)

  private

  def stat_mtime_ns(stat) = time_ns(stat.mtime)
  def stat_ctime_ns(stat) = time_ns(stat.ctime)
  def time_ns(time) = (time.tv_sec * 1_000_000_000) + time.tv_nsec

  def stat_identity(stat)
    [stat.size, stat_mtime_ns(stat), stat_ctime_ns(stat), stat.ino]
  end

  # Stat-cache fast path (racy-git safe): skips SHA256 when (size, mtime_ns,
  # ctime_ns, ino) match, wall clock has not rolled back, and the file predates
  # the saved state by at least 2.1s (covers FAT 2s granularity).
  def source_file_unchanged?(path, meta, saved_at_ns, now_ns = time_ns(Time.now))
    return false unless meta.is_a?(Hash) && meta['sha'] && File.file?(path)

    stat = File.stat(path)
    saved_size = meta['size']
    return false if saved_size.is_a?(Integer) && stat.size != saved_size
    return true if stat_cache_hit?(stat, meta, saved_at_ns, now_ns)

    Digest::SHA256.file(path).hexdigest == meta['sha']
  rescue SystemCallError, TypeError
    false
  end

  def stat_cache_hit?(stat, meta, saved_at_ns, now_ns)
    saved_size = meta['size']
    saved_mtime_ns = meta['mtime_ns']
    saved_ctime_ns = meta['ctime_ns']
    saved_ino = meta['ino']
    return false unless [saved_size, saved_mtime_ns, saved_ctime_ns, saved_ino, saved_at_ns].all?(Integer)
    return false unless now_ns >= saved_at_ns && (saved_at_ns - saved_mtime_ns) >= RACY_STAT_WINDOW_NS &&
                        (saved_at_ns - saved_ctime_ns) >= RACY_STAT_WINDOW_NS

    stat_identity(stat) == [saved_size, saved_mtime_ns, saved_ctime_ns, saved_ino]
  end

  def untracked_root_file_newer?(path, sources, build_time, saved_at_ns)
    return false if sources[path]

    stat = File.stat(path)
    cutoff_ns = saved_at_ns.is_a?(Integer) ? saved_at_ns : build_time * 1_000_000_000
    stat_mtime_ns(stat) > cutoff_ns
  rescue SystemCallError
    true
  end

  def inspect_source_snapshots(deps)
    tainted = false
    sources = {}
    deps.each do |dep|
      next unless File.file?(dep)

      sha, stat, changed = hash_and_stat(dep)
      next unless sha

      tainted = true if changed || snapshot_tainted?(dep, sha, stat)
      sources[dep] = {
        'mtime' => stat.mtime.to_i, 'mtime_ns' => stat_mtime_ns(stat),
        'ctime_ns' => stat_ctime_ns(stat), 'ino' => stat.ino,
        'size' => stat.size, 'sha' => sha
      }
    end
    [sources, tainted]
  end

  def hash_and_stat(path)
    File.open(path, 'rb') do |io|
      before = io.stat
      digest = Digest::SHA256.new
      buf = +''
      digest.update(buf) while io.read(65_536, buf)
      after = io.stat
      [digest.hexdigest, after, stat_identity(before) != stat_identity(after)]
    end
  rescue SystemCallError
    [nil, nil, false]
  end

  def snapshot_tainted?(dep, current_sha, stat)
    snap_sha = @input_snapshots&.dig(dep, :sha)
    return snap_sha != current_sha if snap_sha
    return false unless @build_start_time

    stat_mtime_ns(stat) >= time_ns(@build_start_time)
  end
end
