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

module LeeniPlatform
  module_function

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
    Process.kill('-KILL', Process.getpgid(pid))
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
end
