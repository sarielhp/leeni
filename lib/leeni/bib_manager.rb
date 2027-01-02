# frozen_string_literal: true

# ==============================================================================
# lib/leeni/bib_manager.rb
#
# Manages bibliography tool detection (Biber / BibTeX), citation extraction,
# dependency discovery, execution lifecycle, and staleness detection.
# ==============================================================================

require 'fileutils'
require 'open3'
require 'digest'
require 'set'

require_relative 'color'
require_relative 'utils'
require_relative 'bib_checks'
require_relative 'bbl_provenance'
require_relative 'key_suggester'

class LaTeXBibManager
  attr_reader :builder, :bib_fatal, :bib_fatal_detail
  attr_accessor :last_bib_citations, :last_bib_sources, :last_bcf_sha

  def initialize(builder)
    @builder = builder
    @bib_fatal = false
    @last_bib_citations = nil
    @last_bib_sources = nil
    @last_bcf_sha = nil
  end

  def options = @builder.options
  def junk_dir = @builder.junk_dir
  def bfilename = @builder.bfilename
  def biberr = @builder.biberr

  def bib_files_on_disk
    dirs = options[:bib_dirs] || LaTeXUtils::DEFAULT_BIB_DIRS
    found = Dir.glob('*.bib')
    dirs.each { |d| found.concat(LaTeXUtils.glob_under(d.to_s.chomp('/'), '*.bib')) }
    found.select { |f| File.file?(f) }.uniq
  end

  # Whether a failing pass read a .bbl its inputs have since outdated. The
  # verdict is bib_database_changed?'s, so the rerun decision and the
  # stale-.bbl recovery cannot disagree; it used to keep its own copy of that
  # logic, which had drifted (no style check, timestamps only).
  def bib_files_newer_than_bbl?
    fnbbl = File.join(junk_dir, "#{bfilename}.bbl")
    return false unless File.exist?(fnbbl) && File.size(fnbbl).positive?
    return false unless File.exist?(File.join(junk_dir, "#{bfilename}.aux")) || File.exist?(File.join(junk_dir, "#{bfilename}.bcf"))

    bib_database_changed?
  end

  def detect_bib_tool(aux_contents = nil)
    return nil if options[:bib] == false

    aux_contents ||= compute_aux_hash
    discard_stale_biber_control_files(aux_contents)
    return :biber if detect_biber_control_file

    return (options[:bib] == true ? :bibtex : nil) if aux_contents.empty?

    detect_bib_tool_from_aux(aux_contents)
  end

  BIBLATEX_AUX_MARKER = '\\abx@aux@'

  # The build directory persists across builds, so a .bcf left by an earlier biblatex build
  # outlives a switch to bibtex. Biblatex always writes \abx@aux@ lines to the
  # aux, so an aux that has content but none of them proves the control files
  # are stale; trusting them makes biber overwrite the bbl in biblatex format.
  def discard_stale_biber_control_files(aux_contents)
    return if aux_contents.empty? || aux_contents.include?(BIBLATEX_AUX_MARKER)
    return if File.symlink?(junk_dir)

    %w[bcf run.xml].each do |ext|
      path = File.join(junk_dir, "#{bfilename}.#{ext}")
      FileUtils.rm_f(path) unless File.symlink?(path)
    end
  end

  def detect_biber_control_file
    bcf_path = File.join(junk_dir, "#{bfilename}.bcf")
    return true if File.exist?(bcf_path) && (LaTeXUtils.safe_read(bcf_path).include?('<bcf:citekey') || options[:bib] == true)

    run_xml_path = File.join(junk_dir, "#{bfilename}.run.xml")
    if File.exist?(run_xml_path)
      content = LaTeXUtils.safe_read(run_xml_path)
      return true if content =~ /biber/i && (content =~ /active="1"/ || options[:bib] == true)
    end

    false
  end

  def detect_bib_tool_from_aux(aux_contents)
    aux_contents = LeeniTexLex.scrub_utf8(aux_contents)
    return :biber if detect_biber_aux(aux_contents)
    return :bibtex if detect_bibtex_aux(aux_contents)

    options[:bib] == true ? :bibtex : nil
  end

  def detect_biber_aux(aux_contents)
    return false unless aux_contents.include?(BIBLATEX_AUX_MARKER)

    bcf_path = File.join(junk_dir, "#{bfilename}.bcf")
    return options[:bib] == true unless File.exist?(bcf_path)

    LaTeXUtils.safe_read(bcf_path).include?('<bcf:citekey') || options[:bib] == true
  end

  def detect_bibtex_aux(aux_contents)
    has_bibdata = aux_contents =~ /\\bibdata\{/
    needs_bib = aux_contents =~ /\\citation/ || options[:bib] == true
    return false unless has_bibdata && needs_bib
    return true if options[:bib] == true

    has_bbl = LaTeXUtils.bbl_has_entries?(File.join(junk_dir, "#{bfilename}.bbl")) || LaTeXUtils.bbl_has_entries?("#{bfilename}.bbl")
    return false if has_bbl && !bib_files_exist_for_bibdata?(aux_contents)

    true
  end

  def bib_files_exist_for_bibdata?(aux_contents)
    targets = LeeniTexLex.scrub_utf8(aux_contents)
                         .scan(LaTeXUtils::AUX_BIBDATA).flatten
                         .flat_map { |s| s.split(',') }.map(&:strip)
    return true if targets.empty?

    configured_dirs = options[:bib_dirs] || LaTeXUtils::DEFAULT_BIB_DIRS
    bib_dirs = ['.', 'styles'] + configured_dirs
    bib_dirs += ENV['BIBINPUTS'].to_s.split(File::PATH_SEPARATOR) unless options[:no_env]
    bib_dirs.reject! { |d| d.empty? || d.include?("\0") }
    targets.any? do |target|
      next false if target.empty? || target.include?("\0")

      bib_dirs.any? { |d| File.file?(File.join(d, "#{target}.bib")) || File.file?(File.join(d, target)) }
    end
  end

  def run_bib_pass(tool, aux_contents = nil)
    puts '' if options[:trace] || options[:raw]
    t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC) if options[:time]
    fnbbl = File.join(junk_dir, "#{bfilename}.bbl")
    root_bbl = "#{bfilename}.bbl"
    previous = bibliography_source(root_bbl, fnbbl)
    preserve_bibliography_backup(previous, root_bbl)
    FileUtils.rm_f(fnbbl)

    result = execute_bib_and_verify(tool, fnbbl, previous, root_bbl)
    @last_bib_citations = current_citation_keys(aux_contents)
    update_bcf_snapshot if tool == :biber

    if options[:time]
      t1 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      printf(' [%s]', Rainbow(format('%.2fs', t1 - t0)).green)
    end
    result
  end

  def update_bcf_snapshot
    bcf = File.join(junk_dir, "#{bfilename}.bcf")
    @last_bcf_sha = Digest::SHA256.file(bcf).hexdigest if File.file?(bcf)
  end

  def execute_bib_and_verify(tool, fnbbl, previous, root_bbl)
    @bib_fatal = false
    bib_out, status = invoke_bibliography_command(tool, fnbbl, previous)
    return false unless bib_out

    status_ok = status.respond_to?(:success?) ? status.success? : status.zero?
    has_entries = LaTeXUtils.bbl_has_entries?(fnbbl)
    if LaTeXUtils.bib_fatal_error?(tool, bib_out, status_ok)
      restore_bibliography(fnbbl, previous)
      detail = bibliography_failure_detail(bib_out)
      @bib_fatal_detail = detail.strip
      # -cc, -llm and --json report it as an error at the end of the build instead.
      warn "\nBibliography process failed or produced no valid entries.#{detail} See #{biberr}." unless options[:compile]
      @bib_fatal = true
      return false
    end

    unless has_entries
      restore_bibliography(fnbbl, previous) if previous
      warn "\nBibliography process failed or produced no valid entries. See #{biberr}." if options[:verbose] || options[:trace]
      return false
    end

    record_bbl_inputs(tool, fnbbl)
    @builder.update_target_file(fnbbl, root_bbl) if !options[:no_export] && (options[:trace] || File.exist?(root_bbl))
    true
  end

  # The record speaks only for the databases it lists: when the document now
  # names one the last run did not read (a renamed \bibliography), nil sends
  # the caller back to modification times.
  def recorded_bbl_verdict(fnbbl, aux_contents = nil)
    verdict = LeeniBblProvenance.stale_verdict(junk_dir, fnbbl)
    return verdict unless verdict == false

    declared = extract_aux_bib_files(aux_contents) + extract_bcf_bib_files
    LeeniBblProvenance.covers?(junk_dir, declared, bbl: fnbbl) ? false : nil
  end

  def record_bbl_inputs(tool, fnbbl)
    blg = File.join(junk_dir, "#{bfilename}.blg")
    inputs = LeeniBblProvenance.logged_inputs(tool, blg, File.expand_path(junk_dir), bibliography_search_env)
    LeeniBblProvenance.record(junk_dir, fnbbl, inputs)
  end

  def bibliography_failure_detail(output)
    # BibTeX reports every database fault as "<message>---line N of file F".
    output = LeeniTexLex.scrub_utf8(output)
    detail = output.each_line.find do |line|
      line.match?(/I couldn't open database file|(?:ERROR|FATAL)\s+-|---line \d+ of file|#{MISSING_AUX_COMMAND}/i)
    end
    return '' unless detail

    detail = biber_source_path(output, detail)
    " #{detail.strip}.#{missing_database_hint(detail)}#{missing_aux_command_hint(detail)}#{LatexBibChecks.percent_hint(detail)}"
  end

  # BibTeX stops when the .aux lacks the style or the database list, e.g.
  # "I found no \bibstyle command---while reading file paper.aux" when every
  # \bibliographystyle is commented out.
  MISSING_AUX_COMMAND = /I found no \\(bibstyle|bibdata) command/
  AUX_COMMAND_HINTS = {
    'bibstyle' => ' Add \bibliographystyle{plain} (or the style the venue asks for) before \bibliography.',
    'bibdata' => ' Add \bibliography{name}, naming your .bib file, where the bibliography should appear.'
  }.freeze

  def missing_aux_command_hint(detail)
    AUX_COMMAND_HINTS.fetch(detail[MISSING_AUX_COMMAND, 1], '')
  end

  MISSING_DATABASE = /I couldn't open database file (\S+)|Cannot find (?:file )?'([^']+)'/i

  # \bibliography{ref} for refs.bib: names the .bib it probably meant.
  def missing_database_hint(detail)
    match = detail.match(MISSING_DATABASE)
    name = match && (match[1] || match[2])
    found = name ? LeeniKeySuggester.suggest_file(name).select { |f| f.end_with?('.bib') } : []
    found.empty? ? '' : " Did you mean #{found.map { |f| "'#{f}'" }.join(' or ')}?"
  end

  # Biber parses a line-for-line UTF-8 copy of each data source under a temporary
  # name; the error names the .bib it last reported finding instead.
  def biber_source_path(output, detail)
    source = output.to_s.partition(detail).first.scan(/Found BibTeX data source '([^']+)'/).last&.first
    return detail unless source && !source.include?("\0")

    detail.sub(%r{\S*/biber_tmp_\w+/\S+?\.utf8}) { File.basename(source) }
  end

  def invoke_bibliography_command(tool, fnbbl, previous)
    bib_out, status = execute_bibliography(tool)
    LeeniPlatform.atomic_write(biberr, bib_out)
    [bib_out, status]
  rescue Errno::ENOENT => e
    LeeniPlatform.atomic_write(biberr, e.message)
    restore_bibliography(fnbbl, previous)
    warn "\nBibliography tool unavailable: #{e.message}"
    @bib_fatal = true
    nil
  end

  def bibliography_source(primary, secondary) = [primary, secondary].find { |f| LaTeXUtils.bbl_has_entries?(f) }

  def preserve_bibliography_backup(previous, root_bbl)
    return unless previous

    backup = "#{root_bbl}.bak"
    LeeniPlatform.atomic_copy(previous, backup, preserve_mtime: true) unless options[:no_export] || File.symlink?(backup)
    LeeniPlatform.atomic_copy(previous, File.join(junk_dir, File.basename(backup)), preserve_mtime: true)
  end

  # The old timestamp stays: a restored .bbl must still look older than the .bib
  # files, or the next build trusts it.
  def restore_bibliography(junk_bbl, previous)
    return FileUtils.rm_f(junk_bbl) unless previous

    junk_backup = File.join(junk_dir, "#{bfilename}.bbl.bak")
    root_backup = "#{bfilename}.bbl.bak"
    source = [junk_backup, root_backup, previous].find { |cand| cand && File.file?(cand) }
    LeeniPlatform.atomic_copy(source, junk_bbl, preserve_mtime: true) if source && source != junk_bbl
  end

  def discover_bib_files(aux_contents = nil)
    bibs = bib_files_on_disk
    bibs.concat(extract_aux_bib_files(aux_contents))
    bibs.concat(extract_bcf_bib_files)
    bibs.uniq
  end

  def extract_bcf_bib_files
    bcf_path = File.join(junk_dir, "#{bfilename}.bcf")
    return [] unless File.exist?(bcf_path)

    files = []
    LatexBibChecks.recorded_bcf_datasources(bcf_path).each { |ds| collect_bib_candidates(ds, files) }
    files
  end

  def extract_aux_bib_files(aux_contents = nil)
    files = []
    sources = aux_contents ? [LeeniTexLex.scrub_utf8(aux_contents)] : current_aux_files.map { |aux| LaTeXUtils.safe_read(aux) }
    sources.each { |content| content.scan(LaTeXUtils::AUX_BIBDATA) { |m| collect_bib_candidates(m.first, files) } }
    files
  end

  def collect_bib_candidates(bibdata_str, files)
    configured_dirs = options[:bib_dirs] || LaTeXUtils::DEFAULT_BIB_DIRS
    prefixes = ['', 'styles/'] + configured_dirs.map { |d| "#{d.chomp('/')}/" }
    prefixes += ENV['BIBINPUTS'].to_s.split(File::PATH_SEPARATOR).reject(&:empty?).map { |d| "#{d.chomp('/')}/" } unless options[:no_env]
    prefixes.reject! { |pfx| pfx.include?("\0") }
    bibdata_str.split(',').map(&:strip).each do |name|
      next if name.empty? || name.include?("\0")

      stem = name.delete_suffix('.bib')
      match = prefixes.map { |pfx| "#{pfx}#{stem}.bib" }.find { |cand| File.file?(cand) }
      files << match if match
    end
  end

  def execute_bibliography(tool)
    search_env = bibliography_search_env
    if tool == :biber
      cmd = biber_command # resolves the project directory, so before the chdir
      return Dir.chdir(junk_dir) { @builder.capture_pass_output(cmd, search_env) }
    end

    with_absolute_bibdata do
      Dir.chdir(junk_dir) { @builder.capture_pass_output(['bibtex', LeeniPlatform.safe_arg_path(bfilename)], search_env) }
    end
  end

  # BibTeX runs inside the build directory and has no --input-directory: a
  # \bibdata entry with an explicit relative path (./refs, ../shared/refs)
  # bypasses BIBINPUTS and would be resolved there. For the run, such entries
  # become absolute project paths; the .aux is restored afterwards so the
  # convergence hash never sees the rewrite.
  def with_absolute_bibdata
    aux = File.join(junk_dir, "#{bfilename}.aux")
    original = File.file?(aux) ? LeeniPlatform.retry_eintr { File.binread(aux) } : nil
    rewritten = original && absolute_bibdata(original)
    return yield if rewritten.nil? || rewritten == original

    LeeniPlatform.retry_eintr { File.binwrite(aux, rewritten) }
    begin
      yield
    ensure
      LeeniPlatform.retry_eintr { File.binwrite(aux, original) }
    end
  end

  def absolute_bibdata(content)
    root = File.expand_path('.')
    content.b.gsub(/\\bibdata\{([^}]*)\}/n) do
      names = Regexp.last_match(1).split(',').map do |name|
        stripped = name.strip
        !stripped.include?("\0") && stripped.match?(%r{\A\.\.?/}n) ? File.expand_path(stripped, root).b : name
      end
      "\\bibdata{#{names.join(',')}}".b
    end
  end

  # Biber runs inside the build directory, but a datasource with an explicit
  # relative path (\addbibresource{./book.bib}, {../shared/x.bib}) bypasses the
  # kpathsea search and is resolved against --input-directory, so that must be
  # the project. The .bcf is named by absolute path so a stale one left in the
  # project by a direct lualatex run is never read instead.
  def biber_command
    bcf = File.expand_path("#{bfilename}.bcf", junk_dir)
    ['biber', *biber_encoding_options, '--input-directory', File.expand_path('.'), '--output-directory', '.', bcf]
  end

  # pdfLaTeX reads the .bbl best as TeX accent macros. LuaLaTeX and XeLaTeX read UTF-8, and
  # there the macros break biblatex's case changes: a sentence-cased {\'e} prints as É
  # ("FrÉchet").
  def biber_encoding_options
    @builder.engine_name == 'pdflatex' ? ['--output_safechars'] : []
  end

  # BibTeX and Biber run inside the build directory. Their search paths are
  # pointed at the project instead of copying styles, .bst and .bib files
  # there: copies go stale, and TeX reads its output directory first.
  def bibliography_search_env
    LeeniTexEnv.bibliography_search_env(
      root: File.expand_path('.'),
      bib_dirs: options[:bib_dirs] || LaTeXUtils::DEFAULT_BIB_DIRS,
      include_styles: true,
      include_bst: true,
      no_env: options[:no_env] == true
    )
  end

  def search_path(dirs, current)
    LeeniTexEnv.append_search_path(dirs, current)
  end

  BIBTEX_STYLE_USED = /^The style file: (\S+)\r?$/
  AUX_BIBSTYLE = LaTeXUtils::AUX_BIBSTYLE

  # True when the document now asks for another \bibliographystyle than the
  # one the last BibTeX run used (its .blg names it). The hashes of the run's
  # inputs cannot tell: the new style is a different file, and neither file
  # changed. Biber logs no style file, so this is BibTeX only. The .blg is the
  # main .aux's run, so the main .aux is the one compared: bibunits and
  # chapterbib give their own .aux files other styles.
  def bibtex_style_changed?
    blg = File.join(junk_dir, "#{bfilename}.blg")
    return false unless File.file?(blg)

    used = LaTeXUtils.safe_read(blg)[BIBTEX_STYLE_USED, 1]
    wanted = LaTeXUtils.safe_read(File.join(junk_dir, "#{bfilename}.aux"))[AUX_BIBSTYLE, 1]
    return false unless used && wanted && !used.include?("\0") && !wanted.include?("\0")

    File.basename(used.strip, '.bst') != File.basename(wanted.strip, '.bst')
  end

  def compute_aux_hash
    current_aux_files.map { |f| "#{f}:#{LaTeXUtils.safe_read(f)}" }.join("\n")
  end

  AUX_MTIME_SLACK = 2

  # The build directory persists, so it also holds aux files of renamed or earlier documents
  # that are never rewritten; feeding those to bib detection can start a
  # spurious bibtex run. The current document's aux tree is the main aux plus
  # everything it \@input's, plus any aux written during this build (bibunits
  # and similar write aux files the main one does not link).
  def current_aux_files
    all = LaTeXUtils.glob_under(junk_dir, '**/*.aux')
    since = @builder.build_start_time
    return all.sort unless since

    real_junk = File.realpath(junk_dir) + File::SEPARATOR
    fresh = all.select do |f|
      !File.symlink?(f) && File.realpath(f).start_with?(real_junk) && fresh_file?(f, since)
    rescue SystemCallError
      false
    end
    (linked_aux_files(File.join(junk_dir, "#{bfilename}.aux")) + fresh).uniq.sort
  rescue SystemCallError
    []
  end

  def fresh_file?(path, since)
    begin
      File.mtime(path)
    rescue StandardError
      Time.at(0)
    end >= since - AUX_MTIME_SLACK
  end

  # Containment is checked on canonical paths so a symlinked directory inside
  # Aux traversal cannot lead the closure to files outside the build directory.
  def linked_aux_files(main)
    root = begin
      File.realpath(junk_dir)
    rescue StandardError
      File.expand_path(junk_dir)
    end + File::SEPARATOR
    queue = [File.expand_path(main)]
    found = {}
    until queue.empty?
      file = queue.shift
      real = begin
        File.realpath(file)
      rescue StandardError
        nil
      end
      next if real.nil? || found.key?(real) || !real.start_with?(root) || !File.file?(real)

      found[real] = File.join(junk_dir, file.delete_prefix(File.expand_path(junk_dir) + File::SEPARATOR))
      LaTeXUtils.safe_read(real).scan(/\\@input\{([^}]+\.aux)\}/) do |m|
        queue << File.expand_path(m.first, junk_dir) unless m.first.include?("\0")
      end
    end
    found.values
  end

  def current_citation_keys(aux_contents = nil)
    aux_str = aux_contents ? LeeniTexLex.scrub_utf8(aux_contents) : compute_aux_hash
    bcf_path = File.join(junk_dir, "#{bfilename}.bcf")
    bcf = File.file?(bcf_path) ? LaTeXUtils.safe_read(bcf_path) : nil
    LaTeXUtils.extract_citation_keys(aux_str, bcf)
  end

  def bbl_coverage(fnbbl)
    return [Set.new, Set.new] unless fnbbl && File.file?(fnbbl)

    content = LaTeXUtils.safe_read(fnbbl)
    provided = content.scan(/\\bibitem(?:\[[^\]]*\])?\{([^}]+)\}/).flatten +
               content.scan(/\\entry\{([^}]+)\}/).flatten
    missing = content.scan(/\\missing\{([^}]+)\}/).flatten

    blg_path = File.join(junk_dir, "#{bfilename}.blg")
    if File.file?(blg_path)
      blg = LaTeXUtils.safe_read(blg_path)
      missing += blg.scan(/Warning--I didn't find a database entry for "([^"]+)"/).flatten
      missing += blg.scan(/WARN - I didn't find a database entry for '([^']+)'/).flatten
    end

    [provided.map(&:strip).reject(&:empty?).to_set, missing.map(&:strip).reject(&:empty?).to_set]
  end

  def bbl_satisfies_citations?(fnbbl, aux_contents = nil)
    return false unless fnbbl && File.file?(fnbbl) && File.size(fnbbl).positive?

    cites = current_citation_keys(aux_contents).reject { |k| k == '*' }.to_set
    return true if cites.empty?

    provided, missing = bbl_coverage(fnbbl)
    return false unless cites.subset?(provided | missing)
    return false unless (missing - cites).empty?

    true
  end

  # Sources shipped with their .bbl but without the databases (an arXiv
  # download, a package's sandbox): the .bbl covers every citation and none of
  # the databases the document names can be found, so a bibliography run could
  # only fail. The .bbl is used as is; biblatex's first-pass "Please (re)run
  # Biber" is not a reason to run.
  def bbl_without_databases?(fnbbl, aux_contents = nil)
    names = LatexBibChecks.bibliography_sources(junk_dir, bfilename)
    return false if names.empty? || !bbl_satisfies_citations?(fnbbl, aux_contents)

    bib_dirs = options[:bib_dirs] || LaTeXUtils::DEFAULT_BIB_DIRS
    names.none? { |name| LatexBibChecks.locate(name, bib_dirs) }
  end

  def needs_bib_pass?(tool, loga, aux_contents = nil)
    return false if options[:bib] == false
    return true if options[:bib] == true

    fnbbl = File.join(junk_dir, "#{bfilename}.bbl")
    return true unless File.exist?(fnbbl)
    return false if bbl_without_databases?(fnbbl, aux_contents)

    log = LaTeXUtils.safe_read(loga)
    return true if (tool == :biber && log =~ /Please \(re\)run Biber/i) || log =~ /Package natbib Warning: Citation\(s\) may have changed/i
    return true unless bbl_satisfies_citations?(fnbbl, aux_contents)

    bcf = File.join(junk_dir, "#{bfilename}.bcf")
    return true if tool == :biber && bcf_changed?(bcf)

    return true if bib_database_changed?(aux_contents)

    @last_bib_citations && current_citation_keys(aux_contents) != @last_bib_citations
  end

  # True when a file the last bib run read (per its log) has changed since; without
  # that record, when a database the document names is newer than the .bbl or
  # differs from what the last bib run read. It depends on inputs only, so it
  # is known before a LaTeX pass runs (draft passes rely on that).
  def bib_database_changed?(aux_contents = nil)
    fnbbl = File.join(junk_dir, "#{bfilename}.bbl")
    return false unless File.file?(fnbbl)
    return true if bibtex_style_changed?

    verdict = recorded_bbl_verdict(fnbbl, aux_contents)
    return verdict unless verdict.nil?

    bbl_mtime = File.mtime(fnbbl)
    discover_bib_files(aux_contents).any? { |b| bib_file_changed?(b, bbl_mtime) }
  end

  # True when what the last bibtex/biber run consumed no longer matches what the
  # document now asks for: uncovered citations, a changed citation set, or (biber)
  # a changed control file. Unlike needs_bib_pass? it ignores the natbib/biblatex
  # "may have changed" warnings, which appear after every successful bib run.
  def bib_stale_since_last_run?(tool, aux_contents = nil)
    fnbbl = File.join(junk_dir, "#{bfilename}.bbl")
    return true unless bbl_satisfies_citations?(fnbbl, aux_contents)
    return true if tool == :biber && bcf_changed?(File.join(junk_dir, "#{bfilename}.bcf"))

    !@last_bib_citations.nil? && current_citation_keys(aux_contents) != @last_bib_citations
  end

  def bcf_changed?(bcf_path)
    return false unless @last_bcf_sha && File.file?(bcf_path)

    Digest::SHA256.file(bcf_path).hexdigest != @last_bcf_sha
  rescue SystemCallError
    false
  end

  def bib_file_changed?(path, bbl_mtime)
    mtime = safe_file_mtime(path)
    return true if mtime.nil? || mtime > bbl_mtime

    last_sha = @last_bib_sources&.dig(path, 'sha')
    return false unless last_sha

    current_sha = @builder.input_snapshots&.dig(path, :sha) || begin
      Digest::SHA256.file(path).hexdigest
    rescue StandardError
      nil
    end
    current_sha != last_sha
  end

  def safe_file_mtime(path)
    File.mtime(path)
  rescue SystemCallError
    nil
  end
end
