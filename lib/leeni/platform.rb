# frozen_string_literal: true

# ==============================================================================
# lib/leeni/platform.rb
#
# The few places where Windows and POSIX differ for leeni, kept in one module:
# finding a program on PATH (Windows adds PATHEXT extensions), starting a
# compiler so that it and the processes it starts can be killed together (a
# process group on POSIX, `taskkill /T` on Windows), and telling an absolute
# path ("C:/x" as well as "/x").
# ==============================================================================

require 'fileutils'
require 'open3'
require 'securerandom'

module LeeniPlatform
  module_function

  # file:// URI of `path`, made absolute and RFC 3986/8089 percent-encoded by byte
  # (safe on invalid UTF-8, escapes `?`/`#`, and adds the third `/` for Windows drives).
  def file_uri(path)
    abs = File.expand_path(path.to_s).tr('\\', '/')
    drive = abs.sub!(/\A([A-Za-z]:)/, '') ? Regexp.last_match(1) : ''
    encoded = abs.split('/', -1).map do |seg|
      seg.b.gsub(/[^A-Za-z0-9\-._~]/) { |c| format('%%%02X', c.ord) }
    end.join('/')
    encoded = "/#{encoded}" unless encoded.start_with?('/')
    prefix = drive.empty? ? '' : "/#{drive}"
    "file://#{prefix}#{encoded}"
  end

  def windows?
    Gem.win_platform?
  end

  # Full path of `cmd` on PATH, or nil. On Windows a bare name also matches
  # name + each PATHEXT extension (pdflatex -> pdflatex.exe).
  def which(cmd)
    exts = executable_extensions(cmd.to_s)
    ENV['PATH'].to_s.split(File::PATH_SEPARATOR).each do |dir|
      next if dir.empty?

      exts.each do |ext|
        bin = File.join(dir.delete('"'), "#{cmd}#{ext}")
        return bin if File.file?(bin) && File.executable?(bin)
      end
    end
    nil
  end

  def executable_extensions(cmd)
    return [''] unless windows?

    exts = ENV.fetch('PATHEXT', '.COM;.EXE;.BAT;.CMD').split(';').reject(&:empty?)
    File.extname(cmd).empty? ? exts.map(&:downcase) : ['']
  end

  # Spawn options that let kill_tree reach every process the child starts.
  def group_spawn_options
    windows? ? {} : { pgroup: true }
  end

  # Kills `pid` and all of its descendants, then reaps it if it is our child.
  def kill_tree(pid)
    if windows?
      system('taskkill', '/T', '/F', '/PID', pid.to_s, out: File::NULL, err: File::NULL)
    else
      kill_group(pid)
    end
  ensure
    reap(pid)
  end

  def kill_group(pid)
    # Process was spawned with pgroup: true; if the leader already exited while
    # descendants (e.g. xdvipdfmx) survive, getpgid raises ESRCH and PGID == pid.
    pgid = begin
      Process.getpgid(pid)
    rescue Errno::ESRCH
      pid
    end
    Process.kill('-KILL', pgid)
  rescue Errno::ESRCH, Errno::ECHILD, Errno::EPERM
    nil
  end

  def reap(pid)
    begin
      Process.kill('KILL', pid)
    rescue Errno::ESRCH, Errno::EINVAL, Errno::EPERM
      nil
    end
    begin
      Process.waitpid(pid, Process::WNOHANG)
    rescue Errno::ECHILD
      nil
    end
  end

  # Whether a process of the group led by `pgid` is alive. Windows has no
  # process groups to ask about, so the answer there is yes: the caller then
  # reads until EOF, which comes once every descendant holding the pipe (such
  # as xdvipdfmx writing its fatal message late) has exited, or until its limit.
  def group_alive?(pgid)
    return true if windows?

    Process.kill(0, -pgid)
    true
  rescue Errno::ESRCH
    false
  rescue Errno::EPERM
    true
  end

  # A path for comparing with others. Windows paths ignore case, and nothing
  # normalises it there (File.realpath keeps c: as given): TeX and kpsewhich
  # print c:/Users/... where Ruby gives C:/Users/....
  def path_key(path)
    windows? ? path.to_s.downcase : path.to_s
  end

  # Whether `path` lies under directory `dir` (both expanded).
  def inside?(path, dir)
    prefix = dir.end_with?('/', File::SEPARATOR) ? dir : dir + File::SEPARATOR
    path_key(path).start_with?(path_key(prefix))
  end

  # "/x", and on Windows also "C:/x", "C:\x" and "\\server\share".
  def absolute_path?(path)
    path = path.to_s
    path.start_with?('/') || (windows? && (path.match?(%r{\A[A-Za-z]:[/\\]}) || path.start_with?('\\\\')))
  end

  # Prevents external tools from parsing a leading-`-` filename as a CLI flag.
  def safe_arg_path(path)
    str = path.to_s
    str.start_with?('-') ? "./#{str}" : str
  end

  # True if any existing component from `base` down to `rel` is a symbolic link.
  # Anchors at `/` (or Windows drive root) when `rel` is absolute.
  def symlink_in_path?(rel, base: '.')
    raw = rel.to_s
    current, rest = if raw.match?(%r{\A([A-Za-z]:)[/\\]})
                      [Regexp.last_match(1), raw[2..]]
                    elsif raw.start_with?('/', '\\')
                      [File::SEPARATOR, raw]
                    else
                      [base.to_s, raw]
                    end
    parts = rest.split(%r{[/\\]}).reject { |part| part.empty? || part == '.' }
    parts.any? do |part|
      current = current == '.' ? part : File.join(current, part)
      File.symlink?(current)
    end
  end

  # Writes `content` atomically to `path` via a sibling temp file created with
  # O_CREAT|O_EXCL, preserving existing file permissions and replacing any
  # symlink at `path` rather than writing through it.
  def atomic_write(path, content, mode: nil)
    dir = File.dirname(path)
    FileUtils.mkdir_p(dir)
    perm = resolve_atomic_mode(path, mode)
    tmp = create_sibling_temp(dir, File.basename(path), perm) { |f| f.write(content) }
    retry_eintr { File.rename(tmp, path) }
    tmp = nil
    path
  ensure
    FileUtils.rm_f(tmp) if tmp
  end

  # Writes `content` atomically to `rel_path` strictly under `base_dir`,
  # rejecting absolute paths, '..' traversal, and any symlinked component.
  def safe_write_under(base_dir, rel_path, content, mode: nil)
    raw = rel_path.to_s
    raise ArgumentError, "Unsafe relative path: #{rel_path}" if raw.empty? || absolute_path?(raw) ||
                                                                raw.split(%r{[/\\]}).include?('..')

    target = File.join(base_dir, raw)
    raise Errno::ELOOP, "Refusing to write through symlink: #{target}" if symlink_in_path?(raw, base: base_dir)

    atomic_write(target, content, mode: mode)
  end

  # Copies `src` to `dst` atomically via a same-directory temp file + rename.
  def atomic_copy(src, dst, preserve_mtime: false)
    dir = File.dirname(dst)
    FileUtils.mkdir_p(dir)
    src_stat = retry_eintr { File.stat(src) }
    tmp = create_sibling_temp(dir, File.basename(dst), src_stat.mode & 0o777) do |f|
      File.open(src, 'rb') { |inp| IO.copy_stream(inp, f) }
    end
    retry_eintr { File.utime(src_stat.atime, src_stat.mtime, tmp) } if preserve_mtime
    retry_eintr { File.rename(tmp, dst) }
    tmp = nil
    dst
  ensure
    FileUtils.rm_f(tmp) if tmp
  end

  def resolve_atomic_mode(path, explicit_mode)
    return explicit_mode if explicit_mode
    return File.stat(path).mode & 0o777 if File.file?(path) && !File.symlink?(path)

    0o644
  rescue SystemCallError
    0o644
  end

  def create_sibling_temp(dir, base, perm, &)
    flags = File::WRONLY | File::CREAT | File::EXCL | File::BINARY
    attempts = 0
    begin
      tmp = File.join(dir, ".#{base}.leeni.#{Process.pid}.#{SecureRandom.hex(4)}")
      retry_eintr { File.open(tmp, flags, perm, &) }
      retry_eintr { File.chmod(perm, tmp) } unless windows?
      tmp
    rescue Errno::EEXIST
      attempts += 1
      retry if attempts < 8
      raise
    end
  end

  def retry_eintr(max_attempts = 4)
    attempts = 0
    begin
      yield
    rescue Errno::EINTR
      attempts += 1
      retry if attempts < max_attempts
      raise
    end
  end

  # Runs a subprocess in its own process group so timeouts and SIGTERM cleanly
  # terminate the child and all its descendants without hanging Open3.
  def capture_group(env, *cmd, chdir: nil, timeout: 0)
    opts = group_spawn_options.dup
    opts[:chdir] = chdir if chdir
    Open3.popen2e(env, *cmd, **opts) do |stdin, stdout_err, wait_thread|
      stdin.close
      output = +''
      done = false
      reader = Thread.new { read_stream_safely(stdout_err, output) }
      completed = timeout.positive? ? wait_thread.join(timeout) : wait_thread.join
      unless completed
        kill_tree(wait_thread.pid)
        stop_reader(reader)
        return [output, nil]
      end
      reader.join(5)
      stop_reader(reader)
      status = wait_thread.value
      done = true
      [output, status]
    ensure
      kill_tree(wait_thread.pid) if wait_thread && (!done || (!windows? && group_alive?(wait_thread.pid)))
      stop_reader(reader)
    end
  end

  # Like capture_group, keeping stdout and stderr separate (for callers parsing
  # --json stdout from a child leeni invocation).
  def capture_group3(env, *cmd, chdir: nil, timeout: 0)
    opts = group_spawn_options.dup
    opts[:chdir] = chdir if chdir
    Open3.popen3(env, *cmd, **opts) do |stdin, stdout, stderr, wait_thread|
      stdin.close
      out = +''
      err = +''
      done = false
      out_reader = Thread.new { read_stream_safely(stdout, out) }
      err_reader = Thread.new { read_stream_safely(stderr, err) }
      completed = timeout.positive? ? wait_thread.join(timeout) : wait_thread.join
      unless completed
        kill_tree(wait_thread.pid)
        stop_reader(out_reader)
        stop_reader(err_reader)
        return [out, err, nil]
      end
      out_reader.join(5)
      err_reader.join(5)
      stop_reader(out_reader)
      stop_reader(err_reader)
      status = wait_thread.value
      done = true
      [out, err, status]
    ensure
      kill_tree(wait_thread.pid) if wait_thread && (!done || (!windows? && group_alive?(wait_thread.pid)))
      stop_reader(out_reader)
      stop_reader(err_reader)
    end
  end

  def read_stream_safely(stream, output)
    loop do
      output << stream.readpartial(65_536)
    rescue Errno::EINTR
      retry
    end
  rescue IOError, Errno::EIO, Errno::EPIPE, Errno::ECONNRESET
    nil
  end

  def stop_reader(reader)
    return unless reader

    reader.kill
    reader.join(1)
  end
end
