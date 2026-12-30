# frozen_string_literal: true

# ==============================================================================
# lib/leeni/utils.rb
#
# Core utility functions for LaTeX engine detection, main document resolution,
# noise filtering, environment sanitization, and cleanup.
# ==============================================================================

require 'fileutils'
require 'open3'
require 'io/console'
require 'pathname'
require_relative 'build_workspace'
require_relative 'platform'
require_relative 'project_record'
require_relative 'tex_trees'
require_relative 'log_promoter'
begin
  require 'unicode/display_width'
rescue LoadError
  # Optional dependency; fallback used in visible_width
end

module LaTeXUtils
  class << self
    attr_accessor :initial_pwd
  end

  @initial_pwd = Dir.pwd
  # `figs/bak` is deliberately absent: the packager treats it as a user-owned
  # backup directory to exclude from bundles, so cleaning must not delete it.
  JUNK_BUILD_DIRS = %w[junk .junk styles/junk styles/.junk figs/junk figs/.junk refs/junk refs/.junk].freeze

  # Scratch files live in the selected build directory, which is removed
  # wholesale when cleaning. These patterns therefore only ever run over
  # the project root, where a match can only be a TeX-generated artifact or a
  # file the user wrote by hand. Patterns that cannot distinguish the two --
  # `log.txt`, `err_*`, `*.err*` -- were removed for that reason; the tool's own
  # copies of those are `log.txt`, `log.txt.1` and `err_<engine>` there.
  JUNK_PATTERNS = [
    '*.{aux,blg,bcf,run.xml}',
    '*.{log,out,toc,lof,lot,thm,idx,ind,ilg}',
    '*.{nav,snm,vrb,synctex.gz,synctex,dvi,ps}',
    '*.{fls,fdb_latexmk,rel,vtc,axp,dpth,md5,soc,build_state.json}',
    '.build_state.json',
    'texput.log', 'missfont.log', 'mfput.log',
    'flycheck_*.tex'
  ].freeze

  TEX_ENV_VARS = %w[
    BIBINPUTS BSTINPUTS TEXINPUTS PDFTEXINPUTS XETEXINPUTS LUATEXINPUTS
    LUAINPUTS BBLINPUTS TEXMFOUTPUT TEXFORMATS TEXFONTS TFMFONTS T1FONTS
    OFMFONTS AFMFONTS TTFONTS OPENTYPEFONTS MFINPUTS MPINPUTS TEXPICTS
    TEXDOCS TEXSOURCES TEXPOOL INDEXSTYLE BIBTEX_PREFIX TEXMFHOME TEXMFVAR
    TEXMFCONFIG TEXMFLOCAL TEXMFSYSCONFIG TEXMFSYSVAR TEXMFCNF TEXMF
    TEXMFDBS TEXMFCACHE
  ].freeze

  DEFAULT_EXCLUDE_MAIN_PATTERNS = [
    'prefix*.tex', 'prelim*.tex', 'preamble*.tex',
    '*.num.tex', 'pratenddefaultcategory.tex'
  ].freeze

  # Bibliography documents routinely need latex, bib, latex, latex, latex, so the
  # old ceiling of 3 stopped short of convergence without saying so.
  DEFAULT_PASSES = 5
  MAX_PASSES = 10

  DEFAULT_EXCLUDE_SOURCE_PATTERNS = [
    'styles/*', 'macros/*', 'pkg/*', 'packages/*',
    '*prefix*.tex', '*preamble*.tex', '*macros*.tex', '*styles*.tex'
  ].freeze

  DEFAULT_BIB_DIRS = %w[refs bib bibliography].freeze
  DEFAULT_JUNK_SUBDIRS = %w[figs fragment].freeze
  DEFAULT_STRIP_HOST_PATTERNS = %w[computer local private].freeze

  # Engines this tool is willing to execute. The engine name reaches here from a
  # project-local .l.jsonc, from a `% !TEX program =` magic comment, and from
  # PDFBIN/LATEX_ENGINE -- all of which travel inside a repository or an
  # environment the user may not control. Anything outside this list is refused
  # rather than passed through to Open3 as a program name.
  KNOWN_ENGINES = %w[xelatex lualatex pdflatex latex tectonic].freeze

  def self.normalize_engine(engine, strict: false)
    return 'xelatex' if engine.nil? || engine.to_s.strip.empty?

    eng = engine.to_s.strip.downcase
    first_token = eng.split.first || ''
    base = File.basename(first_token, '.*')
    case base
    when 'l', 'lua', 'lualatex', 'luatex' then 'lualatex'
    when 'x', 'xe', 'xelatex', 'xetex' then 'xelatex'
    when 'p', 'pdf', 'pdflatex', 'pdftex' then 'pdflatex'
    when *KNOWN_ENGINES then base
    else
      raise OptionParser::InvalidArgument, "unknown LaTeX engine #{base.inspect} (expected xelatex, lualatex, or pdflatex)" if strict

      warn " -- Warning: unknown LaTeX engine #{base.inspect}; using xelatex."
      'xelatex'
    end
  end

  def self.detect_engine_from_file(path)
    return nil unless path && File.file?(path)

    raw_content = safe_read(path)
    return nil if raw_content.empty?

    engine = detect_engine_from_magic_comments(raw_content) || detect_engine_from_auctex(raw_content)
    return engine if engine

    active = strip_latex_comments(raw_content)
    return 'lualatex' if active_source_needs_lualatex?(active)
    return 'pdflatex' if active_source_needs_pdflatex?(active)

    nil
  end

  def self.detect_engine_from_magic_comments(content)
    (content.lines.first(50) || []).each do |line|
      return normalize_engine(Regexp.last_match(1).strip) if line =~ /^\s*%\s*!T[eE]X\s+(?:TS-)?(?:program|engine)\s*=\s*(\S+)/i
    end
    nil
  end

  def self.detect_engine_from_auctex(content)
    (content.lines.last(40) || []).each do |line|
      return normalize_engine(Regexp.last_match(1).strip) if line =~ /TeX-engine:\s*([a-zA-Z0-9_-]+)/i
    end
    nil
  end

  def self.active_source_needs_lualatex?(content)
    content =~ /\\usepackage(?:\[.*?\])?\{luacode\}/ ||
      content =~ /\\usepackage(?:\[.*?\])?\{luamplib\}/ ||
      content =~ /\\usepackage(?:\[.*?\])?\{luatex85\}/ ||
      content.include?('\\directlua')
  end

  def self.active_source_needs_pdflatex?(content)
    content.match?(/\\(?:usepackage|RequirePackage)\s*(?:\[[^\]]*\])?\s*\{\s*inputenc\s*\}/i)
  end

  def self.source_requires_pdflatex?(path)
    !source_pdflatex_reasons(path).empty?
  end

  def self.source_pdflatex_reasons(path)
    return [] unless path && File.file?(path)

    content = strip_latex_comments(safe_read(path))
    reasons = []
    reasons << 'inputenc' if active_source_needs_pdflatex?(content)
    if content.match?(/\\includegraphics\s*(?:\[[^\]]*\])?\s*\{[^}\n]*\.eps(?:\s*\})/i) ||
       content.match?(/\\epsfig\s*\{[^}\n]*\bfile\s*=\s*[^,}\n]*\.eps(?:\s*[,}])/i)
      reasons << 'EPS graphics'
    end
    reasons
  end

  def self.strip_latex_comments(content)
    return '' if content.nil? || content.empty?
    return content.dup unless content.match?(/[%\r]/)

    content.gsub(/\r\n?/, "\n").lines.map do |line|
      comment_at = latex_comment_start(line)
      if comment_at
        line[0...comment_at] + (line.end_with?("\n") ? "\n" : '')
      else
        line
      end
    end.join
  end

  # The first % after an even number of backslashes.
  def self.latex_comment_start(line)
    unescaped_char_index(line, '%')
  end

  def self.preceding_backslash_count(line, idx)
    cursor = idx
    cursor -= 1 while cursor.positive? && line[cursor - 1] == '\\'
    idx - cursor
  end

  def self.unescaped_char_index(line, char)
    index = -1
    while (index = line.index(char, index + 1))
      return index if preceding_backslash_count(line, index).even?
    end
    nil
  end

  def self.unescaped_char_indices(line, char)
    indices = []
    index = -1
    while (index = line.index(char, index + 1))
      indices << index if preceding_backslash_count(line, index).even?
    end
    indices
  end

  AUX_BIBDATA = /\\bibdata\{([^}]+)\}/
  AUX_BIBSTYLE = /\\bibstyle\{([^}]+)\}/

  def self.scrub_utf8(text)
    str = text.to_s
    str.valid_encoding? ? str : str.dup.force_encoding(Encoding::UTF_8).scrub
  end

  def self.compatible_engine(engine, path)
    normalized = normalize_engine(engine)
    return 'pdflatex' if %w[xelatex lualatex].include?(normalized) && source_requires_pdflatex?(path)

    normalized
  end

  def self.edit_distance(left, right)
    return 0 if left == right
    return right.length if left.empty?
    return left.length if right.empty?

    d = Array.new(left.length + 1) { Array.new(right.length + 1, 0) }
    (0..left.length).each { |i| d[i][0] = i }
    (0..right.length).each { |j| d[0][j] = j }

    (1..left.length).each do |i|
      (1..right.length).each do |j|
        cost = left[i - 1] == right[j - 1] ? 0 : 1
        d[i][j] = [d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost].min
        d[i][j] = [d[i][j], d[i - 2][j - 2] + 1].min if transposition?(left, right, i, j)
      end
    end

    d[left.length][right.length]
  end

  def self.transposition?(left, right, i, j)
    i > 1 && j > 1 && left[i - 1] == right[j - 2] && left[i - 2] == right[j - 1]
  end

  QWERTY_COORDS = {
    'q' => [0.0, 1.0], 'w' => [1.0, 1.0], 'e' => [2.0, 1.0], 'r' => [3.0, 1.0], 't' => [4.0, 1.0],
    'y' => [5.0, 1.0], 'u' => [6.0, 1.0], 'i' => [7.0, 1.0], 'o' => [8.0, 1.0], 'p' => [9.0, 1.0],
    'a' => [0.25, 2.0], 's' => [1.25, 2.0], 'd' => [2.25, 2.0], 'f' => [3.25, 2.0], 'g' => [4.25, 2.0],
    'h' => [5.25, 2.0], 'j' => [6.25, 2.0], 'k' => [7.25, 2.0], 'l' => [8.25, 2.0],
    'z' => [0.75, 3.0], 'x' => [1.75, 3.0], 'c' => [2.75, 3.0], 'v' => [3.75, 3.0], 'b' => [4.75, 3.0],
    'n' => [5.75, 3.0], 'm' => [6.75, 3.0]
  }.freeze

  def self.key_distance(c1, c2)
    p1 = QWERTY_COORDS[c1.downcase]
    p2 = QWERTY_COORDS[c2.downcase]
    return 1.0 unless p1 && p2

    dist = Math.hypot(p1[0] - p2[0], p1[1] - p2[1])
    [0.35 + (dist * 0.15), 1.0].min
  end

  # Exact up to `limit`; Float::INFINITY for a distance known to exceed it. Row
  # i is built from the two rows above it (a transposition skips one) and no
  # step is negative, so two rows in a row over the limit settle the matter.
  def self.keyboard_edit_distance(left, right, limit: Float::INFINITY)
    return 0.0 if left == right
    return right.length.to_f if left.empty?
    return left.length.to_f if right.empty?

    # Only an insertion or a deletion, 0.8 each, changes the length.
    return Float::INFINITY if (left.length - right.length).abs * 0.8 > limit

    left = left.chars
    right = right.chars
    d = Array.new(left.length + 1) { Array.new(right.length + 1, 0.0) }
    (0..left.length).each { |i| d[i][0] = i * 0.8 }
    (0..right.length).each { |j| d[0][j] = j * 0.8 }

    previous_over = false
    (1..left.length).each do |i|
      fill_keyboard_row(d, left, right, i)
      over = d[i].min > limit
      return Float::INFINITY if over && previous_over

      previous_over = over
    end

    d[left.length][right.length]
  end

  def self.fill_keyboard_row(rows, left, right, i)
    (1..right.length).each do |j|
      cost = left[i - 1] == right[j - 1] ? 0.0 : key_distance(left[i - 1], right[j - 1])
      rows[i][j] = [rows[i - 1][j] + 0.8, rows[i][j - 1] + 0.8, rows[i - 1][j - 1] + cost].min
      rows[i][j] = [rows[i][j], rows[i - 2][j - 2] + 0.5].min if transposition?(left, right, i, j)
    end
  end

  # Glob with `dir` taken literally: interpolating it into the pattern would let
  # [ ] { } * ? in a --junk-dir name match (and act on) unrelated directories.
  # Retries bounded Errno::EINTR when a detached child exits mid-readdir.
  def self.glob_under(dir, pattern, flags: 0)
    return [] unless dir && File.directory?(dir)

    attempts = 0
    begin
      Dir.glob(pattern, flags, base: dir).map { |rel| File.join(dir, rel) }
    rescue Errno::EINTR
      attempts += 1
      retry if attempts < 4
      raise
    end
  end

  def self.safe_read(path)
    return '' unless path && File.file?(path)

    raw = LeeniPlatform.retry_eintr { File.read(path, mode: 'r:binary', invalid: :replace, undef: :replace) }
    raw.force_encoding('UTF-8').scrub
  rescue StandardError
    ''
  end

  # The lines of a file, kept until the file changes: placing one error reads
  # its source several times, and a broken preamble has hundreds of errors.
  def self.source_lines(path)
    return [] unless path && File.file?(path)

    stat = File.stat(path)
    version = [stat.mtime, stat.size, stat.ino]
    key = File.expand_path(path)
    @source_lines ||= {}
    known, lines = @source_lines[key]
    return lines if known == version

    lines = safe_read(path).lines.freeze
    @source_lines[key] = [version, lines]
    lines
  rescue SystemCallError
    []
  end

  CLEAN_LOGS_KEPT = 4

  # The log as every reader of it expects it. The readers of one pass ask for
  # the same text again and again, so the last few results are kept.
  def self.filter_subcommand_noise(text)
    return '' if text.nil? || text.empty?

    @clean_logs ||= {}
    @clean_logs.fetch(text) do
      @clean_logs.shift if @clean_logs.size >= CLEAN_LOGS_KEPT
      @clean_logs[text] = clean_log(text).freeze
    end
  end

  def self.clean_log(text)
    sanitized = sanitize_terminal_text(text)
    filtered = sanitized.gsub(
      /(?:kpathsea: Running mktex\S+|mktex\S+: Running mf).*?(?:failed to make \S+|Transcript written on mfput\.log\.)\n?/m, ''
    )
    LaTeXLogPromoter.promote(unwrap_log_lines(filtered))
  end

  # Strips terminal escape sequences (OSC, CSI, DCS, APC, single ESC) and C0/C1
  # control characters so untrusted TeX logs, source lines, and filenames cannot
  # inject clickable OSC 8 links, OSC 52 clipboard writes, or CSI overrides.
  def self.sanitize_terminal_text(str, single_line: false)
    s = str.to_s.dup
    s = s.force_encoding(Encoding::UTF_8).scrub unless s.valid_encoding?
    s.gsub!(/\e\][^\a\e]*(?:\a|\e\\)/, '')
    s.gsub!(%r{\e\[[0-?]*[ -/]*[@-~]}, '')
    s.gsub!(/\e[PX^_].*?(?:\e\\|\z)/m, '')
    s.gsub!(/\e[@-Z\\-_]/, '')
    s.gsub!(/[\u0080-\u009f]/, '')
    pattern = single_line ? /[\x00-\x1f\x7f]/ : /[\x00-\x08\x0b-\x1f\x7f]/
    s.gsub!(pattern, '')
    s
  end

  def self.unwrap_log_lines(text, wrap_col = 79)
    return '' if text.nil? || text.empty?

    lines = text.lines
    result = []
    i = 0
    while i < lines.size
      line = lines[i].chomp
      # A line leeni promoted (text already unwrapped once) is never TeX's wrap.
      while line.length == wrap_col && !line.start_with?('! [leeni]') && i + 1 < lines.size &&
            !log_boundary_start?(lines[i + 1])
        i += 1
        line += lines[i].chomp
      end
      result << "#{line}\n"
      i += 1
    end
    result.join
  end

  def self.log_boundary_start?(next_line)
    str = next_line.to_s.strip
    return true if str.empty?
    return true if str.start_with?('(', ')', '!', '[')
    return true if str =~ /^(?:Package|Class|LaTeX|\*|\s*(?:Overfull|Underfull))\b/
    return true if str =~ /^(?:BIB_ENTRY|LIT_LBL|LEENI_FLOAT_IN_BOX):/
    return true if str =~ /^.+?:\d+:/
    return true if str =~ /^l\.\d+\b/
    return true if str.start_with?('Runaway argument?')

    false
  end

  BIBLATEX_BBL_HEADER = 'biblatex bbl format'
  BIBLATEX_STY_INPUT = %r{^INPUT\s+(?:\S*/)?biblatex\.sty\s*$}

  # A .bbl written by biber for biblatex (as opposed to BibTeX output).
  def self.biblatex_bbl?(path)
    File.file?(path) && safe_read(path).include?(BIBLATEX_BBL_HEADER)
  end

  # Whether the build loaded biblatex, from the engine's recorder file; nil
  # without one.
  def self.recorded_biblatex_load(fls)
    File.file?(fls) ? safe_read(fls).match?(BIBLATEX_STY_INPUT) : nil
  end

  def self.bbl_has_entries?(path)
    return false unless path && File.file?(path) && File.size(path).positive?

    content = safe_read(path)
    content.include?('\bibitem') || content.include?('\entry{')
  end

  def self.extract_citation_keys(aux_str, bcf_content = nil)
    keys = aux_str.to_s.scan(/\\citation\{([^}]+)\}/).flatten.flat_map { |s| s.split(',') }.map(&:strip)
    keys.concat(bcf_content.to_s.scan(%r{<bcf:citekey[^>]*>([^<]+)</bcf:citekey>}).flatten.map(&:strip)) if bcf_content
    keys.reject(&:empty?).sort.uniq
  end

  def self.bib_fatal_error?(tool, bib_out, status_ok)
    out = bib_out.to_s
    if tool == :bibtex
      return false if status_ok || LatexBibChecks.only_repeated_entries?(out)
      return false if out =~ /I found no \\citation commands/i && out !~ /Illegal end of database|syntax error|I couldn't open/i

      true
    elsif tool == :biber
      return false if status_ok && out !~ /> (?:FATAL|ERROR) -/i && out !~ /INFO - ERRORS: [1-9]/i
      return false if out =~ /does not contain any citations/i && out !~ /syntax error/i

      true
    else
      !status_ok
    end
  end

  def self.command_available?(cmd)
    !LeeniPlatform.which(cmd).nil?
  end

  def self.check_program(cmd)
    return if command_available?(cmd)

    warn "ERROR: #{cmd} could not be found in PATH"
    exit 1
  end

  def self.file_matches_patterns?(file, patterns)
    return false if file.to_s.empty? || patterns.nil? || patterns.empty?

    base = File.basename(file)
    patterns.any? { |pat| File.fnmatch?(pat, base, File::FNM_CASEFOLD | File::FNM_EXTGLOB) }
  end

  def self.candidate_tex_files(dir, exclude_patterns = nil)
    patterns = exclude_patterns || DEFAULT_EXCLUDE_MAIN_PATTERNS
    glob_under(dir, '*.tex').map { |f| File.basename(f) }.reject do |f|
      f.start_with?('flycheck_', '.') || f.end_with?('~', '.bak') ||
        file_matches_patterns?(f, patterns)
    end
  end

  def self.find_main_latex_file(dir = '.', exclude_patterns = nil, configured_main = nil)
    patterns = exclude_patterns || DEFAULT_EXCLUDE_MAIN_PATTERNS
    configured = resolve_configured_main_file(dir, configured_main, patterns)
    return configured if configured

    candidates = candidate_tex_files(dir, patterns)
    if candidates.empty?
      warn "Error: No LaTeX (.tex) files found in directory '#{File.expand_path(dir)}'."
      exit 1
    end
    return candidates.first if candidates.size == 1

    select_best_candidate(dir, candidates)
  end

  def self.resolve_configured_main_file(dir, configured_main, patterns)
    candidate = configured_main || load_configured_main_file(dir)
    return candidate if candidate_valid?(candidate, patterns, 'Configured main_file')

    nil
  end

  def self.candidate_valid?(file, patterns, label)
    return false if file.to_s.empty?
    return true unless file_matches_patterns?(file, patterns)

    warn "Warning: #{label} '#{file}' matches exclude_main_tex patterns and was ignored."
    false
  end

  def self.load_configured_main_file(dir)
    LaTeXConfig.load_merged_config(dir)['main_file']
  rescue StandardError
    nil
  end

  def self.select_best_candidate(dir, candidates)
    dir_match = "#{File.basename(File.expand_path(dir))}.tex"
    return dir_match if candidates.include?(dir_match)

    with_doc = candidates.select do |f|
      c = strip_latex_comments(safe_read(File.join(dir, f)))
      c.include?('\begin{document}') || c.include?('\documentclass')
    end
    return with_doc.first if with_doc.size == 1

    with_pdf = candidates.select do |f|
      base = File.basename(f, '.tex')
      File.exist?(File.join(dir, "#{base}.pdf")) ||
        File.exist?(File.join(LeeniBuildWorkspace.cache_dir(dir), "#{base}.pdf")) ||
        File.exist?(File.join(dir, 'junk', "#{base}.pdf")) ||
        File.exist?(File.join(dir, '.junk', "#{base}.pdf"))
    end
    return with_pdf.first if with_pdf.size == 1

    warn 'Error: Multiple candidate .tex files found. Please specify which file to compile, or'
    warn '       set main_file in .l.jsonc (or run: l --set-main-file <file>):'
    candidates.each { |f| warn "  #{f}" }
    exit 1
  end

  def self.relative_path_to_pwd(dir, base = initial_pwd || Dir.pwd)
    target_abs = File.expand_path(dir)
    base_abs   = File.expand_path(base)
    rel = Pathname.new(target_abs).relative_path_from(Pathname.new(base_abs)).to_s
    rel = '.' if rel.empty?
    rel
  rescue ArgumentError
    dir.to_s
  end

  def self.clean_directory(dir = '.', verbose = true, workspace_dir: nil)
    target_dir = File.expand_path(dir)
    return unless File.directory?(target_dir)

    rel_path = relative_path_to_pwd(target_dir)
    puts "Cleaning LaTeX auxiliary files in #{rel_path}..." if verbose

    Dir.chdir(target_dir) do
      JUNK_BUILD_DIRS.each do |d|
        parent = File.dirname(d)
        next if parent != '.' && LeeniPlatform.symlink_in_path?(parent, base: '.')

        FileUtils.rm_rf(d)
      end
      JUNK_PATTERNS.each do |pat|
        Dir.glob(pat).each { |f| FileUtils.rm_f(f) }
      end
    end

    remove_workspace(LeeniBuildWorkspace.cache_dir(target_dir))
    FileUtils.rm_rf(LeeniBuildWorkspace.sandbox_dir(target_dir))
    clean_custom_workspace(target_dir, workspace_dir) if workspace_dir
  end

  # The latex_clean personality also drops editor and build backups (*.bak,
  # including <file>.bbl.bak) in the directory itself; -C and the automatic
  # cleans keep them.
  def self.remove_backup_files(dir = '.')
    Dir.glob('*.bak', base: dir).each { |f| FileUtils.rm_f(File.join(dir, f)) }
  end

  # A clean resets the build, not the project's history: project.json survives.
  def self.remove_workspace(path)
    LeeniRelatexSynctex.stop(path) if defined?(LeeniRelatexSynctex) && File.directory?(path)
    record = LeeniProjectRecord.read(path)
    FileUtils.rm_rf(path)
    LeeniProjectRecord.write(path, record) if record
  end

  def self.clean_custom_workspace(target_dir, workspace_dir)
    path = File.expand_path(workspace_dir, target_dir)
    return if path == LeeniBuildWorkspace.cache_dir(target_dir)
    return if path == target_dir || target_dir.start_with?(path + File::SEPARATOR)
    return unless File.file?(File.join(path, '.leeni_workspace'))
    return unless File.read(File.join(path, '.leeni_workspace')).strip == LeeniBuildWorkspace.project_root(target_dir)

    remove_workspace(path)
  end

  # The TeX trees kpathsea still searches once --no-env has cleared the
  # user's variables: the distribution, not personal additions.
  def self.system_tex_trees
    @system_tex_trees ||= LeeniTexTrees.trees(TEX_ENV_VARS.to_h { |var| [var, nil] })
  end

  def self.system_tex_file?(path)
    expanded = File.expand_path(path)
    system_tex_trees.any? { |tree| LeeniPlatform.inside?(expanded, tree) }
  end

  def self.sanitized_latex_env(base = ENV.to_h)
    env = base.dup
    TEX_ENV_VARS.each { |var| env[var] = nil }
    env.each_key do |key|
      env[key] = nil if key =~ /\A(?:TEX|BIB|BST|LUA|MF|MP)INPUTS/i
    end
    env
  end

  def self.reset_latex_environment!
    TEX_ENV_VARS.each { |var| ENV.delete(var) }
    ENV.each_key do |key|
      ENV.delete(key) if key =~ /\A(?:TEX|BIB|BST|LUA|MF|MP)INPUTS/i
    end
  end

  def self.strip_ansi(str)
    str.to_s.gsub(/\e\]8;;[^\e]*\e\\/, '').gsub(/\e\[[0-9;]*[a-zA-Z]/, '')
  end

  def self.visible_width(str)
    plain = strip_ansi(str)
    width = if defined?(Unicode::DisplayWidth)
              Unicode::DisplayWidth.of(plain)
            else
              extra = plain.scan(/[\u{1F300}-\u{1FAFF}\u{2600}-\u{27BF}\u{2B50}]/).size
              plain.length + extra
            end
    width += plain.scan(/\u{26A0}\u{FE0F}/).size if defined?(Unicode::DisplayWidth)
    width
  end

  def self.terminal_width(default: 80, max: nil)
    w = if ENV.fetch('COLUMNS', nil) =~ /^\d+$/
          ENV['COLUMNS'].to_i
        else
          begin
            IO.console&.winsize&.last
          rescue StandardError
            nil
          end ||
            (if $stdout.tty?
               begin
                 $stdout.winsize[1]
               rescue StandardError
                 nil
               end
             else
               nil
             end)
        end
    return default unless w && w > 30

    max ? [w, max].min : w
  end

  def self.wrap_text(text, width: nil, prefix: nil, indent: nil)
    return '' if text.nil? || text.empty?

    width ||= terminal_width(default: 80)
    text.to_s.split("\n", -1).map do |line|
      wrap_single_line(line, width: width, prefix: prefix, indent: indent)
    end.join("\n")
  end

  def self.wrap_single_line(line, width: 80, prefix: nil, indent: nil)
    return line if line.strip.empty?

    first_pfx, sub_pfx, content = resolve_wrap_prefixes(line, prefix, indent)
    words = content.split(/\s+/)
    return "#{first_pfx}#{content}" if words.empty?

    assemble_wrapped_lines(words, width, first_pfx, sub_pfx)
  end

  def self.resolve_wrap_prefixes(line, prefix, indent)
    if prefix
      content = line.start_with?(prefix) ? line[prefix.length..] : line
      [prefix, indent || (' ' * visible_width(prefix)), content]
    elsif (m = strip_ansi(line).match(/\A(\s*(?:[▸•\-*]|\d+[.)])\s+)(.*)\z/m))
      pfx_len = m[1].length
      first_pfx = line[0...pfx_len]
      [first_pfx, indent || (' ' * visible_width(first_pfx)), line[pfx_len..]]
    elsif (m = strip_ansi(line).match(/\A(\s+)(.*)\z/m))
      pfx_len = m[1].length
      first_pfx = line[0...pfx_len]
      [first_pfx, indent || first_pfx, line[pfx_len..]]
    else
      ['', indent || '', line]
    end
  end

  def self.assemble_wrapped_lines(words, width, first_pfx, sub_pfx)
    first_avail = [width - visible_width(first_pfx), 10].max
    sub_avail = [width - visible_width(sub_pfx), 10].max
    wrapped = []
    curr = []
    curr_len = 0
    avail = first_avail

    words.each do |w|
      w_len = visible_width(w)
      if curr.empty?
        curr << w
        curr_len = w_len
      elsif curr_len + 1 + w_len <= avail
        curr << w
        curr_len += 1 + w_len
      else
        pfx = wrapped.empty? ? first_pfx : sub_pfx
        wrapped << "#{pfx}#{curr.join(' ')}"
        curr = [w]
        curr_len = w_len
        avail = sub_avail
      end
    end
    unless curr.empty?
      pfx = wrapped.empty? ? first_pfx : sub_pfx
      wrapped << "#{pfx}#{curr.join(' ')}"
    end
    wrapped.join("\n")
  end

  ProcessResultStatus = Struct.new(:exitstatus, :success, :termsig, :signaled) do
    def success?
      self[:success] == true
    end

    def signaled?
      self[:signaled] == true
    end
  end

  def self.shell_quote(str)
    s = str.to_s
    return s if s.match?(%r{\A[a-zA-Z0-9_.\-/=:]+\z})

    "'#{s.gsub("'", "'\\\\''")}'"
  end

  def self.format_trace_command(env, cmd_args, cwd = Dir.pwd)
    overrides = []
    tracked = %w[TEXINPUTS BIBINPUTS max_print_line]
    tracked.each do |k|
      overrides << "#{k}=#{shell_quote(env[k])}" if env[k] && env[k] != ENV[k]
    end
    (env.keys - ENV.keys).each do |k|
      next if tracked.include?(k)

      overrides << "#{k}=#{shell_quote(env[k])}"
    end
    (env.keys & ENV.keys).each do |k|
      next if tracked.include?(k) || env[k] == ENV[k]

      overrides << "#{k}=#{shell_quote(env[k])}"
    end

    cmd_str = cmd_args.map { |arg| shell_quote(arg.to_s) }.join(' ')
    prefix = overrides.empty? ? '' : "#{overrides.join(' ')} "
    "(cd #{shell_quote(cwd)} && #{prefix}#{cmd_str})"
  end

  def self.trace_command(env, cmd_args, cwd = Dir.pwd)
    puts Rainbow("[trace] #{format_trace_command(env, cmd_args, cwd)}").cyan
  end

  def self.trace_status(status)
    code = if status.nil?
             1
           else
             status.exitstatus || (status.respond_to?(:termsig) && status.termsig ? 128 + status.termsig : 1)
           end
    status_str = "[trace] => exit status #{code}"
    puts(code.zero? ? Rainbow(status_str).green : Rainbow(status_str).yellow)
  end
end

require_relative 'indicator'
