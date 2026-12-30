# frozen_string_literal: true

# ==============================================================================
# lib/leeni/error_limit.rb
#
# Stops a LaTeX pass after --max-errors errors (config: max_errors). In
# nonstopmode TeX typesets the whole document however many errors it meets,
# and any error fails the build, so past the first few the rest of the pass is
# wasted time. The engine's output is watched while it runs; when error N+1
# begins, the engine is killed and the output cut there, so the pass log holds
# exactly N whole errors however late the kill arrives. -a, --raw and --score
# ask for everything and run to the end.
#
# The killed pass leaves its .aux, .toc, ... cut off. The files from before the
# pass are put back, so the build after the fix does not start from nothing;
# but only once in a row: if they are what causes the errors, the next stopped
# pass drops them and the build heals itself.
# ==============================================================================

require 'fileutils'

module LeeniErrorLimit
  DEFAULT = 20
  RESTORED_MARK = '.aux_restored'
  MARKER = /^leeni: LaTeX pass stopped after (\d+) errors$/

  module_function

  # The number of errors after which the pass that wrote this log was stopped, or nil.
  def stopped_after(log) = log.to_s[MARKER, 1]&.to_i

  def note(count)
    "TeX was stopped after #{count} errors, so later ones are not listed ('l -a' compiles to the end; --max-errors NUM)."
  end

  # Counts the errors in the engine's output as it arrives.
  class Watch
    # Two things make an error: its first line, and the "l.<line>" context TeX
    # prints below it. A document can typeset or \typeout text like the first
    # line; without the second it never stops a pass.
    ERROR_HEAD = /\A(?:! |(?:[A-Za-z]:)?[^\s:][^:]*\.\w+:\d+: (?!warning\b))/in
    ERROR_CONTEXT = /\Al\.\d+ /n
    LEAD_IN = /\ARunaway argument\?/n

    # `ignore` matches errors that do not count: the next pass may resolve them.
    def initialize(limit, ignore: nil)
      @limit = limit
      @ignore = ignore
      @count = @offset = 0
      @partial = ''.b
      @head = false
      @lead_in = @cut = nil
    end

    def stopped? = !@cut.nil?

    # Reads STREAM into OUTPUT until it ends or the limit is passed; then yields
    # (to kill the engine) and cuts OUTPUT where the first error too many begins.
    def read(stream, output)
      loop do
        chunk = LeeniPlatform.retry_eintr { stream.readpartial(65_536) }
        output << chunk
        next unless feed(chunk)

        yield
        output.replace("#{output.byteslice(0, @cut)}\nleeni: LaTeX pass stopped after #{@limit} errors\n")
        break
      end
    rescue IOError, Errno::EIO, Errno::EPIPE, Errno::ECONNRESET
      nil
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
      if line.match?(LEAD_IN)
        @lead_in = @offset
      elsif line.match?(ERROR_HEAD)
        return @cut = @lead_in || @offset if @count >= @limit

        @lead_in = nil
        @head = !(@ignore && line.match?(@ignore))
      elsif @head && line.match?(ERROR_CONTEXT)
        @head = false
        @count += 1
      end
    end
  end

  # The builder's side: which passes are watched, and the files a stopped one leaves.
  module Hooks
    private

    def error_watch
      limit = (@options[:max_errors] || DEFAULT).to_i
      return if limit <= 0 || @options[:all] || @options[:raw] || @options[:score]

      Watch.new(limit, ignore: self.class::TRANSIENT_ERROR_LINE)
    end

    # The .fls is left alone: it tells which packages the failed pass loaded.
    def pass_outputs
      LaTeXUtils.glob_under(@junk_dir, '**/*').select do |path|
        File.file?(path) && !path.end_with?('.fls') && LeeniQuarantine.generated_file?(path)
      end
    end

    # The generated files as they are before a pass: path => [content, mtime].
    def pass_outputs_before(watch)
      return {} unless watch

      pass_outputs.to_h { |path| [path, [File.binread(path), File.mtime(path)]] }
    end

    # After every pass: a stopped one gets its files settled, any other ends
    # the "once in a row" count.
    def settle_pass_outputs(watch, before, since)
      return restore_pass_outputs(before, since) if watch&.stopped?

      FileUtils.rm_f(restored_mark)
    end

    def restored_mark = File.join(@junk_dir, RESTORED_MARK)

    def restore_pass_outputs(before, since)
      again = File.exist?(restored_mark)
      pass_outputs.each { |path| FileUtils.rm_f(path) if File.mtime(path) >= since }
      return FileUtils.rm_f(restored_mark) if again

      before.each do |path, (content, mtime)|
        next if File.exist?(path)

        LeeniPlatform.atomic_write(path, content)
        File.utime(mtime, mtime, path)
      end
      FileUtils.touch(restored_mark)
    end
  end
end
