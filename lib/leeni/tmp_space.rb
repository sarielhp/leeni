# frozen_string_literal: true

# lib/leeni/tmp_space.rb: a copy of the standards template (ruby/templates/tmp_space.rb),
# kept identical to tools/tmp_space.rb, plus the two lines at the end.

# Temporary files of a project live in one tree, <tmpdir>/<user>/<project>/<purpose>/
# (see the standards README, "Temporary and cached files"); caches, which save
# work across runs, live in $XDG_CACHE_HOME/<project>/ instead (cache_dir). The
# temporary tree keeps the system temporary directory
# holds one entry per user and project instead of one per run. Making a temporary
# directory first removes entries of the tree older than 24 hours, except a lock
# file some process holds, and old-style <tmpdir>/<project>_* entries of the same
# user. Copy unchanged; tools/tooling.rb sets the project name from
# ToolSettings::PROJECT_NAME, and a project's own code sets ProjectTmp.project.
#
# Only this helper may use the system temporary directory directly; the gate
# rejects any other line that does unless it carries `tmp-exempt: <reason>`.

require 'etc'
require 'fileutils'
require 'tmpdir'

module ProjectTmp
  MAX_AGE = 24 * 3600
  MARKER = 'tmp-exempt:'
  LITERAL_TMP = %r{["']/tmp\b}
  # Ruby calls that use the system temporary directory directly.
  RUBY_CALLS = %r{Dir\.mktmpdir|Dir\.tmpdir|\bTempfile\b|["']/tmp\b}

  class << self
    attr_writer :project

    def project
      @project or raise 'ProjectTmp.project is not set'
    end

    # <tmpdir>/<user>/<project>. Both the user directory and the project
    # directory are verified owned by the current user and non-symlinked so
    # another local user on a shared /tmp cannot swap the parent directory.
    def root
      base = ensure_private_dir(File.join(Dir.tmpdir, user_name)) # tmp-exempt: the helper itself
      ensure_private_dir(File.join(base, project))
    end

    # Windows has no password database (getpwuid is nil and the uid is 0 for
    # everyone): the login name is the user there.
    def user_name
      Etc.getpwuid(Process.uid)&.name || Etc.getlogin || Process.uid.to_s
    rescue ArgumentError
      Etc.getlogin || Process.uid.to_s
    end

    # A long-lived private directory for one purpose, such as locks.
    def dir(purpose)
      ensure_private_dir(File.join(root, purpose))
    end

    # Dir.mktmpdir under root/<purpose>/, named by creation time. With a block
    # the directory is removed afterwards; without one the caller keeps it and
    # the 24-hour sweep removes it later.
    def mktmpdir(purpose, &)
      sweep!
      Dir.mktmpdir(Time.now.strftime('%Y%m%d-%H%M%S-'), dir(purpose), &) # tmp-exempt: the helper itself
    end

    # $XDG_CACHE_HOME/<project>/<purpose>/ (default ~/.cache): for files reused
    # across runs to save work. Losing one costs rework only; the project's own
    # policy removes stale entries, not the 24-hour sweep.
    def cache_dir(purpose)
      base = ENV.fetch('XDG_CACHE_HOME', '')
      base = File.join(Dir.home, '.cache') if base.empty?
      path = File.join(base, project, purpose)
      FileUtils.mkdir_p(path, mode: 0o700)
      path
    end

    # Runs the block with TMPDIR and XDG_CACHE_HOME set to fresh directories of
    # the tree (<dir>/tmp, <dir>/cache), so every program it starts (a test
    # runner, a compiler, a test's own files) neither writes to the system
    # temporary directory nor to the user's real cache; all of it goes when the
    # block ends.
    def with_test_env(purpose = 'test-run')
      mktmpdir(purpose) do |dir|
        env = { 'TMPDIR' => File.join(dir, 'tmp'), 'XDG_CACHE_HOME' => File.join(dir, 'cache') }
        FileUtils.mkdir_p(env.values, mode: 0o700)
        saved = env.keys.to_h { |key| [key, ENV.fetch(key, nil)] }
        begin
          ENV.update(env)
          yield dir
        ensure
          ENV.update(saved)
        end
      end
    end

    def sweep!(now: Time.now)
      entries = Dir.glob('*/*', File::FNM_DOTMATCH, base: root)
                   .reject { |rel| %w[. ..].include?(File.basename(rel)) }
                   .map { |rel| File.join(root, rel) }
      legacy_base = Dir.tmpdir # tmp-exempt: old-style entries of this project
      entries += Dir.glob("#{project}_*", base: legacy_base).map { |rel| File.join(legacy_base, rel) }
      entries.each { |path| remove_if_stale(path, now) }
    rescue SystemCallError
      nil
    end

    def remove_if_stale(path, now)
      stat = File.lstat(path)
      return if stat.uid != Process.uid || now - stat.mtime < MAX_AGE
      return unlink_if_unlocked(path, stat) unless stat.directory?
      return if holds_lock?(path)

      FileUtils.rm_rf(path)
    rescue SystemCallError
      nil
    end

    # Unlinks a stale regular file while holding LOCK_EX so another process
    # cannot acquire the lock between check and unlink.
    def unlink_if_unlocked(path, stat)
      return File.unlink(path) if stat.symlink?

      flags = File::RDWR | (defined?(File::NOFOLLOW) ? File::NOFOLLOW : 0)
      File.open(path, flags) do |fh|
        next unless fh.flock(File::LOCK_EX | File::LOCK_NB)

        current = File.lstat(path)
        File.unlink(path) if current.ino == fh.stat.ino && current.dev == fh.stat.dev
      end
    rescue SystemCallError
      nil
    end

    def holds_lock?(dir)
      Dir.glob('*.lock', base: dir).any? { |rel| locked?(File.join(dir, rel)) }
    end

    def locked?(file)
      flags = File::RDWR | (defined?(File::NOFOLLOW) ? File::NOFOLLOW : 0)
      File.open(file, flags) do |fh|
        return true unless fh.flock(File::LOCK_EX | File::LOCK_NB)

        fh.flock(File::LOCK_UN)
        false
      end
    rescue Errno::ENOENT
      false
    rescue SystemCallError
      true
    end

    # Lines of `files` that use the system temporary directory directly: a
    # `calls` match in a program file, a literal /tmp path in a test file. A
    # line carrying MARKER is exempt; `comment` strips the language's comments.
    def offenders(files, calls, comment:, test_file: ->(_) { false })
      files.uniq.flat_map do |file|
        pattern = test_file.call(file) ? LITERAL_TMP : calls
        File.foreach(file).with_index(1).filter_map do |line, number|
          next if line.include?(MARKER)

          "#{file}:#{number}: #{line.strip}" if line.sub(comment, '').match?(pattern)
        end
      end
    end

    # Creates `path` (mode 0700) if needed. The names are predictable and lock
    # files may be opened for writing inside, so a symlink or a directory owned
    # by someone else is refused; one of ours that is open to others is made
    # private (chmod 0700) rather than refused.
    def ensure_private_dir(path)
      begin
        Dir.mkdir(path, 0o700)
      rescue Errno::EEXIST
        nil
      end
      stat = File.lstat(path)
      unless stat.directory? && !stat.symlink? && stat.uid == Process.uid
        abort "#{project}: refusing to use #{path}: not a directory owned by uid #{Process.uid}"
      end
      File.chmod(0o700, path) unless stat.mode.nobits?(0o077)
      path
    end
  end
end

# leeni's temporary files: <tmpdir>/<user>/leeni/. The build locks live in
# LeeniTmp.dir('locks'); nothing else in leeni creates temporary files.
ProjectTmp.project = 'leeni'
LeeniTmp = ProjectTmp
