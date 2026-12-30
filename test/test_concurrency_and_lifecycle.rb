#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative 'test_env'
require_relative 'leeni_test_support'
require 'fileutils'
require 'json'
require 'tmpdir'

# Regression tests for Commit 6: per-project inode-verified locks, canonical @bdir,
# CachePruner busy/recent protection, chronological Quarantine pruning,
# Mutex+CV Indicator, and relatex lifecycle cleanup.
class TestConcurrencyAndLifecycle < LeeniTestBase
  def setup
    super
    @dir = Dir.mktmpdir('leeni-conc-')
    @cache = Dir.mktmpdir('leeni-conc-cache-')
    @saved_xdg = ENV.fetch('XDG_CACHE_HOME', nil)
    ENV['XDG_CACHE_HOME'] = @cache
  end

  def teardown
    ENV['XDG_CACHE_HOME'] = @saved_xdg
    FileUtils.rm_rf(@dir) if @dir
    FileUtils.rm_rf(@cache) if @cache
    super
  end

  def test_builder_canonicalizes_bdir_at_initialize
    Dir.chdir(@dir) do
      File.write('paper.tex', "\\documentclass{article}\\begin{document}x\\end{document}\n")
      b = legacy_builder('paper.tex', {})
      assert_equal File.expand_path(@dir), b.bdir
    end
  end

  def test_project_lock_handles_unlinked_lock_file_safely
    path = LeeniBuildWorkspace.lock_path(@dir)
    FileUtils.rm_f(path)
    seen = []
    LeeniBuildWorkspace.with_project_lock(@dir) do
      seen << :first
      FileUtils.rm_f(path)
    end
    LeeniBuildWorkspace.with_project_lock(@dir) { seen << :second }
    assert_equal %i[first second], seen
  end

  def test_cache_pruner_preserves_recent_and_locked_sandboxes
    sandbox = File.join(LeeniCachePruner.sandboxes_dir, 'paper-0123456789abcdef')
    FileUtils.mkdir_p(sandbox)
    warm_sandbox = File.join(LeeniCachePruner.sandboxes_dir, 'warm-1111111111111111')
    FileUtils.mkdir_p(warm_sandbox)
    warm_time = Time.now - (3 * 3600)
    File.utime(warm_time, warm_time, warm_sandbox)
    old_sandbox = File.join(LeeniCachePruner.sandboxes_dir, 'old-fedcba9876543210')
    FileUtils.mkdir_p(old_sandbox)
    old_time = Time.now - ((LeeniCachePruner::DEFAULT_DAYS + 1) * 86_400)
    File.utime(old_time, old_time, old_sandbox)

    LeeniCachePruner.remove_orphan_sandboxes(days: 0, now: Time.now)
    assert File.directory?(old_sandbox), 'days: 0 must keep orphan sandboxes'

    LeeniCachePruner.remove_orphan_sandboxes(now: Time.now)
    assert File.directory?(sandbox), 'recent orphan sandbox must be preserved'
    assert File.directory?(warm_sandbox), '3-hour-old sandbox must be preserved under default cache_days'
    refute File.exist?(old_sandbox), 'orphan sandbox older than cache_days should be pruned'
  end

  def test_quarantine_sorts_and_prunes_chronologically_not_alphabetically
    qroot = LeeniQuarantine.root
    FileUtils.mkdir_p(qroot)
    base_time = Time.utc(2026, 1, 1, 0, 0, 0)
    # Create 12 cases where lexicographically largest names are OLDEST
    12.times do |i|
      prefix = format('%<letter>c_proj', letter: ('z'.ord - i).chr)
      cdir = File.join(qroot, "#{prefix}-20260101-0000#{format('%02d', i)}")
      FileUtils.mkdir_p(cdir)
      ts = (base_time + (i * 60)).iso8601
      File.write(File.join(cdir, 'manifest.json'), JSON.generate('project' => "/projects/#{prefix}", 'created_at' => ts))
    end

    ordered = LeeniQuarantine.cases
    assert_equal 12, ordered.size
    assert_equal '/projects/o_proj', ordered.first.last['project'], 'newest case chronologically must come first'

    LeeniQuarantine.prune!
    remaining = LeeniQuarantine.cases
    assert_equal LeeniQuarantine::MAX_CASES, remaining.size
    kept_projects = remaining.map { |_, m| m['project'] }
    refute_includes kept_projects, '/projects/z_proj', 'oldest case chronologically must be pruned'
    assert_includes kept_projects, '/projects/o_proj', 'newest case chronologically must be kept'
  end

  def test_indicator_start_and_stop_cleans_up_without_errors
    capture_io do
      LaTeXIndicator.start('Testing', enabled: true, delay: 0.01)
      sleep 0.03
      LaTeXIndicator.stop(clear: true, enabled: true)
    end
    assert_nil LaTeXIndicator.instance_variable_get(:@thr)
    refute LaTeXIndicator.instance_variable_get(:@active)
  end
end
