#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative 'test_env'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../tools/tooling'

class TestBump < Minitest::Test
  BUMP_BIN = File.expand_path('../tools/bump', __dir__)

  def test_version_levels
    assert_equal '1.0.54', Tooling.next_version('1.0.53', 'patch')
    assert_equal '1.1.0', Tooling.next_version('1.0.53', 'minor')
    assert_equal '2.0.0', Tooling.next_version('1.0.53', 'major')
  end

  def test_unknown_level_rejected
    assert_raises(RuntimeError) { Tooling.next_version('1.0.53', 'other') }
  end

  def test_unknown_argument_rejected_before_release
    out, status = Open3.capture2e(BUMP_BIN, 'other')
    refute status.success?
    assert_includes out, 'Usage: tools/bump [major|minor|patch|--resume|--abandon]'
  end

  # tools/commit --help once committed the pending version bump as "--help".
  def test_help_runs_nothing
    %w[bump commit release snapshot gate install].each do |name|
      out, status = Open3.capture2e(File.expand_path("../tools/#{name}", __dir__), '--help')
      assert status.success?, out
      assert_match(%r{\AUsage: tools/#{name}}, out)
    end
  end

  def test_publish_syncs_tracking_ref_and_ignores_missing_remote
    Dir.mktmpdir('bump-sync-') do |dir|
      remote = File.join(dir, 'origin.git')
      clone = File.join(dir, 'work')
      assert system('git', 'init', '--bare', '-b', 'master', remote, out: File::NULL, err: File::NULL)
      assert system('git', 'clone', remote, clone, out: File::NULL, err: File::NULL)
      Dir.chdir(clone) do
        assert system('git', 'config', 'user.email', 'test@example.com')
        assert system('git', 'config', 'user.name', 'Test')
        File.write('README.md', "init\n")
        assert system('git', 'add', 'README.md')
        assert system('git', 'commit', '-m', 'init', out: File::NULL)
        assert system('git', 'push', '-u', 'origin', 'master', out: File::NULL, err: File::NULL)

        File.write('README.md', "release\n")
        assert system('git', 'commit', '-am', 'release', out: File::NULL)
        destination, ref, remote_name = Tooling.upstream
        commit = Tooling.head
        data = { version: '1.0.1', commit: commit, destination: destination, ref: ref, remote: remote_name, tag: 'v1.0.1' }
        capture_io { Tooling.publish(data) }

        tracking, = Open3.capture2('git', 'rev-parse', 'refs/remotes/origin/master')
        assert_equal commit, tracking.strip
        status, = Open3.capture2('git', 'status', '-sb')
        refute_includes status, 'ahead'

        assert_nil Tooling.sync_tracking_ref(destination: destination, ref: ref, commit: commit)
      end
    end
  end
end
