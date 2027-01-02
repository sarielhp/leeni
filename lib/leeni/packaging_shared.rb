# frozen_string_literal: true

require 'fileutils'
require 'open3'
require 'set'
require_relative 'document_sources'
require_relative 'bib_checks'

module LaTeXPackagingShared
  STYLE_EXTS = LeeniDocumentSources::STYLE_EXTS
  STYLE_EXT_PATTERN = LeeniDocumentSources::STYLE_EXT_PATTERN

  module_function

  def sandbox_environment(tmpdir)
    home = File.join(tmpdir, 'home')
    texmf_home = File.join(tmpdir, 'texmf-home')
    texmf_var = File.join(tmpdir, 'texmf-var')
    texmf_config = File.join(tmpdir, 'texmf-config')
    texmf_cache = File.join(tmpdir, 'texmf-cache')
    xdg_config = File.join(tmpdir, 'config')
    xdg_cache = File.join(tmpdir, 'cache')
    [home, texmf_home, texmf_var, texmf_config, texmf_cache, xdg_config, xdg_cache].each { |dir| FileUtils.mkdir_p(dir) }
    ENV.to_h.merge(
      'HOME' => home,
      'TEXMFHOME' => texmf_home,
      'TEXMFVAR' => texmf_var,
      'TEXMFCONFIG' => texmf_config,
      'TEXMFCACHE' => texmf_cache,
      'XDG_CONFIG_HOME' => xdg_config,
      'XDG_CACHE_HOME' => xdg_cache,
      'LEENI_DISABLE_BUNDLED_REVTeX' => '1'
    )
  end

  def copy_preserving_path(src, dest_root, recursive: false)
    return unless File.exist?(src)

    cwd = Dir.pwd
    real_cwd = realpath_or(cwd, cwd)
    real_src = realpath_or(src, nil)
    return unless real_src && (real_src == real_cwd || real_src.start_with?(real_cwd + File::SEPARATOR))

    expanded = File.expand_path(src)
    rel_path = if expanded.start_with?(cwd + File::SEPARATOR)
                 expanded.sub(cwd + File::SEPARATOR, '')
               elsif real_src.start_with?(real_cwd + File::SEPARATOR)
                 real_src.sub(real_cwd + File::SEPARATOR, '')
               else
                 return
               end

    dest = File.join(dest_root, rel_path)
    FileUtils.mkdir_p(File.dirname(dest))
    recursive ? copy_tree_confined(src, dest, real_cwd) : FileUtils.cp(src, dest)
  end

  # Recursively copies `src` to `dest`, verifying every nested entry's realpath
  # stays inside `real_cwd` so symlinks inside a bundled directory cannot leak
  # host files into a zip archive, and guarding against symlink loops.
  def copy_tree_confined(src, dest, real_cwd, visited = Set.new)
    return FileUtils.cp(src, dest) unless File.directory?(src)

    real_src = realpath_or(src, nil)
    added = real_src && visited.add?(real_src)
    return unless added

    FileUtils.mkdir_p(dest)
    Dir.children(src).sort.each do |entry|
      child = File.join(src, entry)
      real_child = realpath_or(child, nil)
      next unless real_child && (real_child == real_cwd || LeeniPlatform.inside?(real_child, real_cwd))

      copy_tree_confined(child, File.join(dest, entry), real_cwd, visited)
    end
  ensure
    visited.delete(real_src) if added
  end

  def confined_output_file?(path, real_cwd, real_junk = nil)
    return false unless path && File.file?(path)

    real = realpath_or(path, nil)
    return false unless real

    real == real_cwd || LeeniPlatform.inside?(real, real_cwd) ||
      (real_junk && (real == real_junk || LeeniPlatform.inside?(real, real_junk)))
  end

  # The bibliography pass copies styles/ into the build directory, and TeX
  # reads files from its output directory first, so the recorder lists those
  # copies. Maps such a copy back to the project file it came from.
  def project_twin(path, junk_dir, exts)
    workspace = File.expand_path(junk_dir) + File::SEPARATOR
    expanded = File.expand_path(path)
    return path unless expanded.start_with?(workspace)

    twin = expanded.delete_prefix(workspace)
    exts.include?(File.extname(twin).downcase) && File.file?(twin) ? twin : path
  end

  # Archives never carry other archives: old_ver_*.zip backups, earlier
  # bundles or report zips picked up through a directory or a glob.
  def drop_nested_archives!(stage_dir)
    LaTeXUtils.glob_under(stage_dir, '**/*.zip', flags: File::FNM_CASEFOLD).each do |path|
      File.delete(path)
      puts " -- Left out archive #{path.delete_prefix(stage_dir + File::SEPARATOR)}"
    end
  end

  # A package ships the .bbl the PDF was built with, from the build directory.
  # A successful build exports it to the working tree, but that copy can change
  # afterwards (a checkout, a copy from another version, a failed build, or
  # --no-export), possibly to the other bibliography system's format; it ships
  # only when the build directory has none. Returns the path (nil for none)
  # and any warnings.
  def shipped_bbl(bfilename, junk_dir)
    root = "#{bfilename}.bbl"
    built = File.join(junk_dir, root)
    source = [built, root].find { |f| LaTeXUtils.bbl_has_entries?(f) }
    return [nil, []] unless source

    warnings = []
    if source == built && File.file?(root) && !FileUtils.identical?(root, built)
      warnings << "#{root} in the working tree differs from the bibliography the PDF was built with; " \
                  'shipping the build\'s copy'
    end
    [source, warnings + bbl_format_warnings(source, root, File.join(junk_dir, "#{bfilename}.fls"))]
  end

  BIB_SOURCE_EXTS = %w[.bib .bst].freeze

  # The bibliography databases and BibTeX styles the build read, as existing
  # paths: biblatex datasources from the .bcf, \bibdata and \bibstyle from the
  # .aux files, and the data sources the .blg reports. A copy in the build
  # directory maps back to its project file. Callers decide which paths lie in
  # the project tree (copy_preserving_path ships only those).
  def bibliography_sources(bfilename, junk_dir)
    names = recorded_bcf_datasources(File.join(junk_dir, "#{bfilename}.bcf"))
    names += LatexBibChecks.aux_bibdata(junk_dir).map { |s| with_ext(s, '.bib') }
    aux = LaTeXUtils.glob_under(junk_dir, '**/*.aux').map { |f| LaTeXUtils.safe_read(f) }.join("\n")
    names += aux.scan(LaTeXUtils::AUX_BIBSTYLE).flatten.map { |s| with_ext(s, '.bst') }
    names += LaTeXUtils.safe_read(File.join(junk_dir, "#{bfilename}.blg"))
                       .scan(/(?:Found BibTeX data source|Looking for bibtex file)\s+'([^']+)'|Database file #\d+:\s*(\S+)/)
                       .flatten.compact
    names.map { |n| project_twin(n, junk_dir, BIB_SOURCE_EXTS) }.uniq.select { |p| File.file?(p) }
  end

  def recorded_bcf_datasources(bcf)
    LatexBibChecks.recorded_bcf_datasources(bcf)
  end

  def with_ext(name, ext)
    name = name.strip
    File.extname(name).casecmp?(ext) ? name : "#{name}#{ext}"
  end

  def bbl_format_warnings(source, root, fls)
    loaded = LaTeXUtils.recorded_biblatex_load(fls)
    written_by_biber = LaTeXUtils.biblatex_bbl?(source)
    return [] if loaded.nil? || written_by_biber == loaded

    ["the shipped #{root} was written for #{written_by_biber ? 'biblatex' : 'BibTeX'}, but the document " \
     "#{loaded ? 'loads' : 'does not load'} biblatex; rebuild with l -c before submitting"]
  end

  def archive_candidate_path(zip_filename)
    absolute = File.expand_path(zip_filename)
    File.join(File.dirname(absolute), ".#{File.basename(absolute, '.zip')}.tmp.#{Process.pid}.zip")
  end

  # Injects `\input@path` before the first \documentclass/\RequirePackage/\input line.
  def inject_input_path(content, path_expr, skip_if_present: false)
    return content if skip_if_present && content.include?('input@path')

    definition = if content.include?('input@path')
                   "\\providecommand\\input@path{}\n\\g@addto@macro\\input@path{#{path_expr}}"
                 else
                   "\\def\\input@path{#{path_expr}}"
                 end
    lines = content.lines
    index = lines.find_index { |line| line =~ /^\s*\\(documentclass|RequirePackage|input)/ } || 0
    lines.insert(index, "\\makeatletter\n#{definition}\n\\makeatother\n").join
  end

  # Zips `stage_dir` into a temp candidate archive alongside `zip_filename`.
  # Returns [candidate_path, nil, nil] on success or [false, reason, output] on failure.
  def create_zip_from_dir(stage_dir, zip_filename, excluded: [], drop_nested: false)
    return [false, :missing_zip, nil] unless LaTeXUtils.command_available?('zip')

    candidate = archive_candidate_path(zip_filename)
    FileUtils.rm_f(candidate)
    drop_nested_archives!(stage_dir) if drop_nested
    args = excluded.empty? ? [] : ['-x', *excluded]
    out, status = Open3.capture2e('zip', '-q', '-r', candidate, '.', *args, chdir: stage_dir)
    valid = status.success? && File.file?(candidate) && File.size(candidate).positive?
    return [candidate, nil, nil] if valid

    [false, :zip_failed, out]
  ensure
    FileUtils.rm_f(candidate) if candidate && !valid && File.file?(candidate)
  end

  def realpath_or(path, fallback)
    File.realpath(path)
  rescue StandardError
    fallback
  end

  # Single confined staging boundary for archive builders: verifies realpaths
  # stay inside project_root (or junk_dir, or system TeX trees when opted in)
  # before copying or writing into stage_dir.
  class Stager
    attr_reader :stage_dir, :real_cwd, :real_junk

    def initialize(stage_dir:, project_root: Dir.pwd, junk_dir: nil)
      @stage_dir = stage_dir
      @real_cwd = File.realpath(project_root)
      @real_junk = junk_dir && File.exist?(junk_dir) ? File.realpath(junk_dir) : nil
    end

    def copy_preserving_path(src, recursive: false)
      LaTeXPackagingShared.copy_preserving_path(src, @stage_dir, recursive: recursive)
    end

    def copy_confined_file(src, dest_name = File.basename(src), allow_system_tex: false)
      return false unless src && File.file?(src)

      real = LaTeXPackagingShared.realpath_or(src, nil)
      return false unless real && allowed_file?(src, real, allow_system_tex: allow_system_tex)

      dest = File.join(@stage_dir, dest_name)
      FileUtils.cp(real, dest) unless File.exist?(dest)
      true
    end

    def stage_local_style(src)
      return false unless src && File.file?(src)

      real = LaTeXPackagingShared.realpath_or(src, nil)
      return false unless real && (real == @real_cwd || LeeniPlatform.inside?(real, @real_cwd))

      copy_preserving_path(src)
      root_dest = File.join(@stage_dir, File.basename(src))
      FileUtils.cp(real, root_dest) unless File.exist?(root_dest)
      true
    end

    def write_file(rel_path, content)
      LeeniPlatform.safe_write_under(@stage_dir, rel_path, content)
    end

    private

    def allowed_file?(src, real, allow_system_tex:)
      (allow_system_tex && LaTeXUtils.system_tex_file?(real)) ||
        LaTeXPackagingShared.confined_output_file?(src, @real_cwd, @real_junk)
    end
  end
end
