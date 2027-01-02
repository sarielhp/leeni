# frozen_string_literal: true

# ==============================================================================
# lib/leeni/error_limit.rb
#
# Stops a LaTeX pass after --max-errors errors (config: max_errors). In
# nonstopmode TeX typesets the whole document however many errors it meets,
# and any error fails the build, so past the first few the rest of the pass is
# wasted time. The engine's output is watched while it runs; when error N+1
# is confirmed by its "l.<line>" context, the engine is killed and the output
# cut where error N+1 began, so the pass log holds exactly N whole errors
# however late the kill arrives. -a, --raw and --score ask for everything and
# run to the end.
#
# The killed pass leaves its .aux, .toc, ... cut off. The files from before the
# pass are put back, so the build after the fix does not start from nothing;
# but only once in a row: if they are what causes the errors, the next stopped
# pass drops them and the build heals itself.
# ==============================================================================

require 'digest'
require 'fileutils'
require 'set'
require_relative 'tmp_space'

module LeeniErrorLimit
  DEFAULT = 20
  RESTORED_MARK = '.aux_restored'
  MARKER = /^leeni: LaTeX pass stopped after (\d+) errors?\r?$/n

  module_function

  # The number of errors after which the pass that wrote this log was stopped, or nil.
  def stopped_after(log) = log.to_s.b[MARKER, 1]&.to_i

  def error_word(count) = count == 1 ? 'error' : 'errors'

  def note(count)
    "TeX was stopped after #{count} #{error_word(count)}, so later ones are not listed ('l -a' compiles to the end; --max-errors NUM)."
  end

  def format_stopped_note(count, plain:, width: nil)
    text = note(count.to_i)
    return "leeni: note: #{text}" if plain

    body = width ? LaTeXUtils.wrap_text("▸ #{text}", width: width) : "▸ #{text}"
    Rainbow(body).yellow
  end

  # Coerces a config/CLI value to a non-negative integer, falling back to `default`
  # for booleans or non-numeric strings rather than crashing or silently disabling.
  def parse(value, default: DEFAULT)
    num = case value
          when Integer then value
          when String then value.strip.match?(/\A-?\d+\z/) ? value.to_i : nil
          end
    return default if num.nil?

    [num, 0].max
  end

  # Counts the errors in the engine's output as it arrives.
  class Watch
    # Two things make an error: its first line, and the "l.<line>" context TeX
    # prints below it. A document can typeset or \typeout text like the first
    # line; without the second it never counts or stops a pass.
    ERROR_HEAD = /\A(?:! |(?:[A-Za-z]:)?[^\s:][^:]*\.\w+:\d+: (?!warnings?\b|\(see\b|(?:LaTeX|(?:Package|Class)\s+\S+)\s+Warning:))/in
    FILE_LINE_HEAD = /\A(?:[A-Za-z]:)?[^\s:][^:]*\.\w+:(\d+): /n
    ERROR_CONTEXT = /\Al\.(\d+) /n
    LEAD_IN = /\ARunaway argument\?/n
    EXCLUDED_HEAD = /\A(?:! Emergency stop\.|==> Fatal error occurred|!  ==> Fatal error)/n
    MISSING_CHAR = /\A(?:! |(?:[A-Za-z]:)?[^\s:][^:]*\.\w+:\d+: )Missing character:/n
    LUA_FRAME = /\A\t?\.\.\.[^\n]*:\d+: in /n
    ECHO_PREFIX = %r{\A\s*(?:\[\])?\\[A-Z][A-Z0-9]*/\S+\s}n
    BLANK_LINE = /\A\s*\z/n
    MAX_HEAD_LINES = 14
    MAX_LEAD_IN_LINES = 10

    # `ignore` matches errors that do not count: the next pass may resolve them.
    def initialize(limit, ignore: nil)
      @limit = limit
      @ignore = ignore
      @count = @offset = 0
      @partial = ''.b
      @head_offset = @head_line = @lead_in = @cut = nil
      @head_lines = @lead_in_lines = 0
    end

    def stopped? = !@cut.nil?

    # Reads STREAM into OUTPUT until it ends or the limit is passed; then yields
    # (to kill the engine) and cuts OUTPUT where the first error too many begins.
    def read(stream, output, &)
      stopped = false
      loop do
        chunk = LeeniPlatform.retry_eintr { stream.readpartial(65_536) }
        append_bytes(output, chunk)
        next unless feed(chunk)

        stopped = true
        break
      end
    rescue EOFError
      stopped = flush
    rescue IOError, Errno::EIO, Errno::EPIPE, Errno::ECONNRESET
      nil
    ensure
      finish_stopped(output, &) if stopped
    end

    def append_bytes(output, chunk)
      bin = chunk.b
      output.force_encoding(Encoding::BINARY) if output.encoding != Encoding::BINARY && !bin.ascii_only? && !output.ascii_only?
      output << bin
    end

    def finish_stopped(output)
      yield
      marker = "leeni: LaTeX pass stopped after #{@limit} #{LeeniErrorLimit.error_word(@limit)}"
      output.replace("#{output.byteslice(0, @cut)}\n#{marker}\n")
    end

    # Processes any trailing line lacking a newline at EOF.
    def flush
      return false if @partial.empty?

      line = @partial
      @partial = ''.b
      scan(line)
      @offset += line.bytesize
      stopped?
    end

    # Returns true once the limit is passed.
    def feed(chunk)
      lines = (@partial << chunk.b).lines
      @partial = lines.empty? || lines.last.end_with?("\n") ? ''.b : lines.pop
      lines.each do |line|
        scan(line)
        return true if stopped?

        @offset += line.bytesize
      end
      false
    end

    private

    def scan(line)
      age_pending(line)
      if line.match?(LEAD_IN)
        @lead_in = @offset
        @lead_in_lines = 0
      elsif line.match?(ERROR_HEAD) && !excluded_head?(line)
        handle_error_head(line)
      elsif @head_offset && (ctx = line.match(ERROR_CONTEXT))
        confirm_error if @head_line.nil? || ctx[1].to_i == @head_line
      end
    end

    def age_pending(line)
      blank = line.match?(BLANK_LINE)
      if @lead_in
        @lead_in_lines += 1
        @lead_in = nil if blank || @lead_in_lines > MAX_LEAD_IN_LINES
      end
      return unless @head_offset

      @head_lines += 1
      return unless blank || @head_lines > MAX_HEAD_LINES

      @head_offset = @head_line = nil
    end

    def handle_error_head(line)
      return if @ignore && line.match?(@ignore)

      @head_offset = @lead_in || @offset
      @head_line = line.match(FILE_LINE_HEAD)&.[](1)&.to_i
      @head_lines = 0
      @lead_in = nil
    end

    def confirm_error
      return @cut = @head_offset if @count >= @limit

      @head_offset = @head_line = nil
      @count += 1
    end

    def excluded_head?(line)
      line.match?(EXCLUDED_HEAD) || line.match?(MISSING_CHAR) || line.match?(LUA_FRAME) || line.match?(ECHO_PREFIX)
    end
  end

  # The builder's side: which passes are watched, and the files a stopped one leaves.
  module Hooks
    private

    def error_watch
      limit = LeeniErrorLimit.parse(@options[:max_errors], default: DEFAULT)
      return if limit <= 0 || @options[:all] || @options[:raw] || @options[:score]

      Watch.new(limit, ignore: self.class::TRANSIENT_ERROR_LINE)
    end

    # The .fls is left alone: it tells which packages the failed pass loaded.
    def pass_outputs
      LaTeXUtils.glob_under(@junk_dir, '**/*').select do |path|
        !File.symlink?(path) && File.file?(path) &&
          !path.downcase.end_with?('.fls') && LeeniQuarantine.generated_file?(path)
      end
    end

    # Copies generated files to a private temp snapshot directory before a pass
    # so large .bbl/.bcf files never sit in Ruby heap memory.
    def pass_outputs_before(watch)
      return nil unless watch

      dir = LeeniTmp.mktmpdir('error-limit')
      files = {}
      failed = Set.new
      pass_outputs.each_with_index { |path, idx| snapshot_output(path, File.join(dir, idx.to_s), files, failed) }
      { dir: dir, files: files, failed: failed }
    end

    def snapshot_output(path, dest, files, failed)
      stat = File.stat(path)
      FileUtils.cp(path, dest, preserve: true)
      files[path] = { snap: dest, mtime: stat.mtime, size: stat.size, sha: Digest::SHA256.file(path).hexdigest }
    rescue SystemCallError
      failed << path
    end

    def discard_pass_snapshot(snapshot)
      FileUtils.rm_rf(snapshot[:dir]) if snapshot && snapshot[:dir]
    end

    # After every pass: a stopped one gets its files settled (unless killed by
    # timeout/signal), any other ends the "once in a row" count.
    def settle_pass_outputs(watch, before, since, killed: false)
      if watch&.stopped? && !killed
        restore_pass_outputs(before, since)
      elsif !killed
        FileUtils.rm_f(restored_mark)
      end
    ensure
      discard_pass_snapshot(before)
    end

    def restored_mark = File.join(@junk_dir, RESTORED_MARK)

    def restore_pass_outputs(before, since)
      files = before ? before[:files] : {}
      failed = before ? Array(before[:failed]).to_set : Set.new
      again = File.exist?(restored_mark)
      unrestorable = again ? Set.new : unrestorable_paths(files, failed)
      remove_affected_outputs(files, since, drop_all: again, skip: unrestorable)
      return FileUtils.rm_f(restored_mark) if again

      files.each do |path, meta|
        next if File.exist?(path) || !File.file?(meta[:snap])

        LeeniPlatform.atomic_copy(meta[:snap], path, preserve_mtime: true)
      end
      FileUtils.touch(restored_mark) if unrestorable.empty?
    rescue SystemCallError
      nil
    end

    def unrestorable_paths(files, failed)
      failed | files.reject { |_, meta| File.file?(meta[:snap]) }.keys
    end

    def remove_affected_outputs(files, since, drop_all:, skip: Set.new)
      keep_bbl = drop_all && respond_to?(:regenerable_bibliography?, true) && !regenerable_bibliography?
      pass_outputs.each do |path|
        next if skip.include?(path) || (keep_bbl && path.downcase.end_with?('.bbl'))
        next unless drop_all || output_changed?(path, files[path], since)

        FileUtils.rm_f(path)
      end
    end

    def output_changed?(path, meta, since)
      return true unless meta

      stat = File.stat(path)
      stat.size != meta[:size] || stat.mtime != meta[:mtime] || stat.mtime >= since ||
        Digest::SHA256.file(path).hexdigest != meta[:sha]
    rescue SystemCallError
      true
    end
  end
end
