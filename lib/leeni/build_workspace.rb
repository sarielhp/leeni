# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'pathname'
require 'time'
require_relative 'tmp_space'
require_relative 'platform'

module LeeniBuildWorkspace
  GLOB_META = /[*?\[\]{}]/
  HOST_ONLY_LOCAL_DEFAULTS = { 'bib_fix_sources' => [], 'cache_days' => 10 }.freeze

  module_function

  def project_root(dir = '.')
    File.realpath(File.expand_path(dir || '.'))
  end

  # Resolves the deepest existing ancestor of `path` with File.realpath and
  # rejoins any not-yet-created trailing segments, so symlinks cannot mask root
  # or ancestor paths.
  def canonical_path(path)
    expanded = File.expand_path(path)
    tail = []
    cur = expanded
    until File.exist?(cur) || cur == File.dirname(cur)
      tail.unshift(File.basename(cur))
      cur = File.dirname(cur)
    end
    base = File.exist?(cur) ? File.realpath(cur) : cur
    tail.empty? ? base : File.join(base, *tail)
  rescue SystemCallError
    File.expand_path(path)
  end

  def filesystem_root?(path)
    Pathname.new(path).root?
  rescue ArgumentError
    path == File::SEPARATOR
  end

  def cache_home
    configured = ENV['XDG_CACHE_HOME'].to_s
    return configured if LeeniPlatform.absolute_path?(configured)

    File.join(Dir.home, '.cache')
  end

  # A project that itself lives in leeni's temporary tree (a sandbox, an -I
  # check, an arXiv verification) builds there too, in builds/, and goes with
  # the 24-hour sweep; any other project builds in the cache.
  def cache_dir(dir = '.')
    root = project_root(dir)
    name = File.basename(root).gsub(/[^a-zA-Z0-9._-]/, '_')
    hash = Digest::SHA256.hexdigest(root)[0, 16]
    return File.join(LeeniTmp.dir('builds'), "#{name}-#{hash}") if temporary_project?(root)

    File.join(cache_home, 'leeni', 'projects', "#{name}-#{hash}")
  end

  # Inside <tmpdir>/<user>/leeni/, without creating that tree to find out.
  def temporary_project?(root)
    tree = File.join(Dir.tmpdir, LeeniTmp.user_name, 'leeni') # tmp-exempt: compares with the tree, creates nothing
    tree = File.realpath(tree) if File.directory?(tree)
    root.start_with?("#{tree}#{File::SEPARATOR}")
  end

  # --sandbox and --zip-alone keep their sandbox beside the build caches, so
  # the build's own *.aux scans never see the sandbox build's files.
  def sandbox_dir(dir = '.')
    File.join(cache_home, 'leeni', 'sandboxes', File.basename(cache_dir(dir)))
  end

  def lock_path(dir = '.')
    root = project_root(dir)
    hash = Digest::SHA256.hexdigest(root)[0, 16]
    File.join(LeeniTmp.dir('locks'), "#{hash}_build.lock")
  end

  # Acquires the per-project advisory lock, verifying the locked descriptor's
  # inode still matches the path on disk (defeating unlink/recreate races).
  def with_project_lock(dir = '.', wait_message: nil, target: nil)
    path = lock_path(dir)
    nofollow = defined?(File::NOFOLLOW) ? File::NOFOLLOW : 0
    warned = false
    loop do
      File.open(path, File::RDWR | File::CREAT | nofollow, 0o600) do |file|
        warned = lock_file_handle(file, wait_message, warned)
        next unless same_lock_inode?(path, file)

        write_lock_metadata(file, target) if target
        return yield
      ensure
        file.flock(File::LOCK_UN)
      end
    end
  end

  def lock_file_handle(file, wait_message, warned)
    return warned if file.flock(File::LOCK_EX | File::LOCK_NB)

    if wait_message && !warned
      puts wait_message
      warned = true
    end
    file.flock(File::LOCK_EX)
    warned
  end

  def same_lock_inode?(path, file)
    return true if LeeniPlatform.windows?

    on_disk = File.stat(path)
    fd_stat = file.stat
    on_disk.ino == fd_stat.ino && on_disk.dev == fd_stat.dev
  rescue Errno::ENOENT
    false
  end

  def write_lock_metadata(file, target)
    file.truncate(0)
    file.puts "pid: #{Process.pid}\nstarted: #{Time.now.iso8601}\ntarget: #{File.expand_path(target)}"
    file.flush
  end

  def ancestor_or_root?(candidate, root)
    return true if filesystem_root?(candidate)

    ckey = LeeniPlatform.path_key(candidate)
    rkey = LeeniPlatform.path_key(root)
    ckey == rkey || LeeniPlatform.inside?(root, candidate)
  end

  def resolve(dir = '.', configured = nil)
    dir ||= '.'
    value = configured.to_s.strip
    value = value.delete_suffix('/') while value.length > 1 && value.end_with?('/')
    value = value.delete_prefix('./')
    return cache_dir(dir) if value.empty?

    expanded = File.expand_path(value, dir)
    real_expanded = canonical_path(expanded)
    root = project_root(dir)
    symlinked = LeeniPlatform.symlink_in_path?(LeeniPlatform.absolute_path?(value) ? expanded : value, base: dir)
    if symlinked || ancestor_or_root?(expanded, root) || ancestor_or_root?(real_expanded, root)
      abort 'leeni: build directory cannot be the project directory, a symlink, or an ancestor'
    end

    value
  end

  # True if `value` is a safe project-local relative path (no ~, no .., no
  # absolute prefix, optional glob-meta rejection, no symlink escape) lying
  # strictly inside `dir`.
  def safe_local_path?(value, dir = '.', allow_glob: false, strict_inside: true)
    str = value.to_s.strip
    return false if str.empty? || str.start_with?('~') || LeeniPlatform.absolute_path?(str)
    return false if !allow_glob && str.match?(GLOB_META)
    return false if str.split(%r{[/\\]}).include?('..')
    return false if !allow_glob && LeeniPlatform.symlink_in_path?(str, base: dir)

    root = project_root(dir)
    target = allow_glob ? File.expand_path(str, root) : canonical_path(File.expand_path(str, root))
    inside = LeeniPlatform.inside?(target, root)
    strict_inside ? inside : (inside || LeeniPlatform.path_key(target) == LeeniPlatform.path_key(root))
  end

  # True if `dir` is an existing non-empty external directory not already owned
  # by this project (refuses stamping .leeni_workspace onto foreign directories).
  def external_non_empty_foreign?(dir, project_dir = '.')
    expanded = canonical_path(dir)
    root = project_root(project_dir)
    return false if LeeniPlatform.inside?(expanded, root)
    return false if LeeniPlatform.inside?(expanded, File.join(cache_home, 'leeni')) || temporary_project?(expanded)
    return false unless File.directory?(dir) && !Dir.empty?(dir)

    marker = File.join(dir, '.leeni_workspace')
    !(File.file?(marker) && !File.symlink?(marker) && File.read(marker).strip == root)
  end

  def sanitize_local_config(cfg, dir)
    return {} unless cfg.is_a?(Hash) && !cfg.empty?

    clean = cfg.dup
    strip_host_only_local_keys!(clean)
    sanitize_local_paths!(clean, dir)
    clean
  end

  def strip_host_only_local_keys!(clean)
    HOST_ONLY_LOCAL_DEFAULTS.each do |key, default_val|
      next unless clean.key?(key)

      val = clean.delete(key)
      warn " -- Warning: ignoring host-only key '#{key}' in project-local config." unless val == default_val
    end
    return unless clean['revtex4'].is_a?(Hash) && clean['revtex4'].key?('texmf_dirs')

    dirs = clean['revtex4']['texmf_dirs']
    warn " -- Warning: ignoring host-only key 'revtex4.texmf_dirs' in project-local config." unless Array(dirs).empty?
    clean['revtex4'] = clean['revtex4'].except('texmf_dirs')
  end

  def sanitize_local_paths!(clean, dir)
    %w[junk_dir main_file].each do |key|
      next unless clean.key?(key) && !clean[key].nil?
      next if safe_local_path?(clean[key], dir)

      warn " -- Warning: ignoring unsafe project-local '#{key}': #{clean[key].inspect}"
      clean.delete(key)
    end
    filter_local_path_array!(clean, 'junk_subdirs', dir)
    filter_local_path_array!(clean, 'bib_dirs', dir)
    return unless clean['zip'].is_a?(Hash) && clean['zip']['include'].is_a?(Array)

    clean['zip'] = clean['zip'].merge('include' => clean['zip']['include'].select do |pat|
      safe_local_path?(pat, dir, allow_glob: true)
    end)
  end

  def filter_local_path_array!(clean, key, dir)
    return unless clean[key].is_a?(Array)

    clean[key] = clean[key].select { |entry| safe_local_path?(entry, dir) }
  end

  # A clean resets the build, not the project's history: project.json survives,
  # and an owned external workspace keeps its .leeni_workspace marker.
  def reset_workspace(path, marker: nil)
    LeeniRelatexSynctex.stop(path) if defined?(LeeniRelatexSynctex) && File.directory?(path)
    record = defined?(LeeniProjectRecord) ? LeeniProjectRecord.read(path) : nil
    FileUtils.rm_rf(path)
    return unless record

    LeeniProjectRecord.write(path, record)
    LeeniPlatform.atomic_write(File.join(path, '.leeni_workspace'), "#{marker}\n") if marker
  end

  def clean_custom_workspace(target_dir, workspace_dir)
    path = File.expand_path(workspace_dir, target_dir)
    return if path == cache_dir(target_dir)
    return if path == target_dir || target_dir.start_with?(path + File::SEPARATOR)

    marker_path = File.join(path, '.leeni_workspace')
    return unless File.file?(marker_path)

    marker = File.read(marker_path).strip
    return unless marker == project_root(target_dir)

    reset_workspace(path, marker: marker)
  end
end
