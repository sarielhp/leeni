#!/usr/bin/env ruby
# frozen_string_literal: true

# --max-errors (lib/leeni/error_limit.rb): counting errors in the engine's
# output, stopping the engine, and the generated files a stopped pass leaves.

require_relative 'test_env'
require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require 'stringio'

load File.expand_path('../leeni', __dir__)

class TestErrorLimit < Minitest::Test
  def tex_error(line, text = 'Undefined control sequence.') = "./a.tex:#{line}: #{text}\nl.#{line} \\foo\n          bar\n\n"

  def watch(limit) = LeeniErrorLimit::Watch.new(limit, ignore: LatexBuilder::TRANSIENT_ERROR_LINE)

  # Feeds TEXT through a pipe; returns [output, killed].
  def read_through(watch, text)
    output = +''
    killed = false
    IO.pipe do |reader, writer|
      writer.write(text)
      writer.close
      watch.read(reader, output) { killed = true }
    end
    [output, killed]
  end

  def test_output_is_cut_where_the_first_error_too_many_begins
    text = "Preamble\n#{(1..5).map { |n| tex_error(n) }.join}"
    output, killed = read_through(watch(3), text)
    assert killed
    assert_equal 3, output.scan(%r{^\./a\.tex:}).size
    assert_includes output, "l.3 \\foo\n          bar\n", 'the last error keeps its context'
    assert_equal 3, LeeniErrorLimit.stopped_after(output)
  end

  def test_exactly_the_limit_does_not_stop
    text = (1..3).map { |n| tex_error(n) }.join
    output, killed = read_through(watch(3), text)
    refute killed
    assert_equal text, output
    assert_nil LeeniErrorLimit.stopped_after(output)
  end

  def test_any_chunking_cuts_at_the_same_place
    text = (1..4).map { |n| tex_error(n, 'Bad é thing') }.join.b
    cuts = [1, 7, 64, text.bytesize].map do |size|
      w = watch(2)
      (0...text.bytesize).step(size).find { |at| w.feed(text.byteslice(at, size)) }
      w.instance_variable_get(:@cut)
    end
    assert_equal [text.index('./a.tex:3:'.b)], cuts.uniq
  end

  def test_runaway_lead_in_belongs_to_the_error_it_introduces
    text = "#{tex_error(1)}Runaway argument?\n{abc \n#{tex_error(2)}"
    output, = read_through(watch(1), text)
    refute_includes output, 'Runaway'
  end

  def test_document_text_and_warnings_never_count
    fake = "l.5 stray\n./a.tex:3: warning: x\nLIT_LBL:28:\\string\nnotes.txt:12: a line typeset by the document\n"
    output, killed = read_through(watch(1), (fake.lines.first(3).join * 50) + (fake.lines.last * 50))
    refute killed
    assert_nil LeeniErrorLimit.stopped_after(output)
  end

  def test_errors_the_next_pass_resolves_do_not_count
    text = (1..30).map { |n| tex_error(n, 'Package pgf Error: No shape named `x\' is known.') }.join
    _output, killed = read_through(watch(2), text)
    refute killed
  end

  def builder(dir, options = {})
    b = LatexBuilder.new('paper.tex', { lock: false, junk_dir: 'junk' }.merge(options))
    b.instance_variable_set(:@junk_dir, File.join(dir, 'junk'))
    b
  end

  def test_everything_modes_and_zero_run_to_the_end
    Dir.mktmpdir('leeni_limit') do |dir|
      assert builder(dir).send(:error_watch)
      [{ all: true }, { raw: true }, { score: true }, { max_errors: 0 }].each do |options|
        assert_nil builder(dir, options).send(:error_watch), options.inspect
      end
    end
  end

  def test_the_engine_is_killed_and_reported_as_a_plain_failure
    Dir.mktmpdir('leeni_limit') do |dir|
      script = '$stdout.sync = true; (1..).each { |n| printf("./a.tex:%d: Bad.\nl.%d x\n\n", n, n); sleep 0.001 }'
      [30, 0].each do |timeout|
        b = builder(dir, timeout: timeout)
        out, status = b.send(:capture_pass_output, [RbConfig.ruby, '-e', script], watch: watch(5))
        assert_equal 5, LeeniErrorLimit.stopped_after(out)
        assert_equal 1, status.exitstatus
        refute status.signaled?
      end
    end
  end

  def test_the_limit_in_the_target_directory_config_applies_unless_given
    Dir.mktmpdir('leeni_limit') do |dir|
      File.write(File.join(dir, '.l.jsonc'), '{ "max_errors": 7 }')
      target = File.join(dir, 'paper.tex')
      assert_equal 7, LatexCLI.apply_target_local_config(target, { max_errors: 20 })[:max_errors]
      given = { max_errors: 3, explicit_max_errors: true }
      assert_equal 3, LatexCLI.apply_target_local_config(target, given)[:max_errors]
    end
  end

  def test_files_from_before_the_pass_come_back_once_in_a_row
    Dir.mktmpdir('leeni_limit') do |dir|
      b = builder(dir)
      junk = File.join(dir, 'junk')
      FileUtils.mkdir_p(junk)
      aux = File.join(junk, 'paper.aux')
      stopped = Struct.new(:stopped?).new(true)
      stop_pass = lambda do
        before = b.send(:pass_outputs_before, stopped)
        since = Time.now - 1
        %w[aux toc fls].each { |ext| File.write(File.join(junk, "paper.#{ext}"), 'cut o') }
        b.send(:settle_pass_outputs, stopped, before, since)
      end
      File.write(aux, 'whole')
      old = Time.now - 100
      File.utime(old, old, aux)

      stop_pass.call
      assert_equal 'whole', File.read(aux)
      assert_in_delta old.to_f, File.mtime(aux).to_f, 0.01
      refute_path_exists File.join(junk, 'paper.toc'), 'a file the stopped pass created goes'
      assert_path_exists File.join(junk, 'paper.fls')

      stop_pass.call
      refute_path_exists aux, 'files that may cause the errors are not put back twice in a row'

      File.write(aux, 'whole')
      b.send(:settle_pass_outputs, nil, {}, Time.now)
      stop_pass.call
      assert_equal 'whole', File.read(aux)
    end
  end

  def test_error_limit_does_not_cut_on_unconfirmed_transient_or_stale_head
    # Error 1 followed by transient error or unconfirmed head must not stop
    transient = "./my paper.tex:2: Package pgf Error: No shape named `x' is known.\nl.2 \\draw\n\n"
    _out, killed = read_through(watch(1), tex_error(1) + transient + "notes.txt:12: prose\n\nl.5 stray\n")
    refute killed

    # Stale Runaway lead-in across blank line must not drop intervening lines
    text = "#{tex_error(1)}Runaway argument?\n\nKEEP_ME\n#{tex_error(2)}"
    out, killed = read_through(watch(1), text)
    assert killed
    assert_includes out, 'KEEP_ME'

    # Excluded lines: (see ...), Missing character:, Lua frame, []\TU/... echo, Emergency stop
    excluded = [
      "./a.tex:1: (see the transcript file)\nl.1 x\n\n",
      "./a.tex:2: Missing character: There is no U+00E9\nl.2 x\n\n" * 25,
      "./script.tlu:10: in function foo\nl.2 y\n\n",
      "[]\\TU/lmr/m/n/10 ./a.tex:3: prose\nl.3 z\n\n",
      "! Emergency stop.\nl.4 w\n\n"
    ].join
    _out, killed = read_through(watch(1), excluded)
    refute killed
  end

  def test_parse_marker_and_singular_note
    assert_equal 20, LeeniErrorLimit.parse(true)
    assert_equal 20, LeeniErrorLimit.parse(false)
    assert_equal 20, LeeniErrorLimit.parse('abc')
    assert_equal 0, LeeniErrorLimit.parse(-5)
    assert_equal 0, LeeniErrorLimit.parse('-5')
    assert_equal 7, LeeniErrorLimit.parse('7')
    assert_equal 0, LeeniErrorLimit.parse(0)
    assert_equal 1, LeeniErrorLimit.stopped_after("x\r\nleeni: LaTeX pass stopped after 1 error\r\n")
    assert_equal 5, LeeniErrorLimit.stopped_after("x\r\nleeni: LaTeX pass stopped after 5 errors\r\n")
    assert_includes LeeniErrorLimit.note(1), '1 error,'
  end

  def test_second_stopped_pass_drops_untouched_aux_and_catches_coarse_mtime
    Dir.mktmpdir('leeni_limit') do |dir|
      b = builder(dir)
      junk = File.join(dir, 'junk')
      FileUtils.mkdir_p(junk)
      aux = File.join(junk, 'paper.aux')
      fls_upper = File.join(junk, 'paper.FLS')
      stopped = Struct.new(:stopped?).new(true)

      old = Time.now - 100
      File.write(aux, 'whole')
      File.utime(old, old, aux)
      File.write(fls_upper, 'INPUT a.tex')

      # Simulate coarse FS mtime (< since) with mutated content
      before = b.send(:pass_outputs_before, stopped)
      File.write(aux, 'cut!!')
      File.utime(old, old, aux)
      b.send(:settle_pass_outputs, stopped, before, Time.now + 10)
      assert_equal 'whole', File.read(aux)
      assert_path_exists fls_upper

      # Second stopped pass that fails while READING aux (untouched during pass)
      before2 = b.send(:pass_outputs_before, stopped)
      b.send(:settle_pass_outputs, stopped, before2, Time.now + 10)
      refute_path_exists aux
      assert_path_exists fls_upper
    end
  end

  def test_eof_line_without_newline_and_binary_marker
    log = "preamble\n./doc.tex:1: First\nl.1 \\cmd\n./doc.tex:2: Second\nl.2 x"
    out, killed = read_through(watch(1), log)
    assert killed
    assert_equal 1, LeeniErrorLimit.stopped_after(out)

    # Invalid UTF-8 bytes before marker must not raise
    bin_log = "\xFF\nleeni: LaTeX pass stopped after 3 errors\n".dup.force_encoding('UTF-8')
    assert_equal 3, LeeniErrorLimit.stopped_after(bin_log)

    # Prefilled non-ASCII UTF-8 buffer with binary non-ASCII chunk must not raise
    r, w = IO.pipe
    t = Thread.new do
      w.write("é\n".b)
      w.close
    end
    buf = +'é'
    stopped = false
    watch(5).read(r, buf) { stopped = true }
    refute stopped
    t.join
    r.close

    # Ignored transient head between real head and l.<line> must not drop real head
    w2 = watch(0)
    assert w2.feed("./a.tex:1: Real error\n./a.tex:2: Package pgf Error: No shape named `x' is known.\nl.1 x\n")
  end

  def test_warning_heads_and_mismatched_line_context_do_not_stop_pass
    refute watch(0).feed("./main.tex:5: LaTeX Warning: Reference x undefined.\nl.5 \\ref{x}\n")
    refute watch(0).feed("See chap.tex:12: details\nl.99 text\n")
    refute watch(0).feed("./main.tex:5: Package foo Warning: Something.\nl.5 bar\n")
  end

  def test_missing_snapshot_preserves_pre_pass_output_and_marker
    Dir.mktmpdir('leeni_limit_missing_snap') do |dir|
      b = builder(dir)
      junk = File.join(dir, 'junk')
      FileUtils.mkdir_p(junk)
      aux = File.join(junk, 'paper.aux')
      File.write(aux, 'OLD')
      stopped = watch(0)
      stopped.feed("./a.tex:1: Boom\nl.1 x\n")

      before = b.send(:pass_outputs_before, stopped)
      FileUtils.rm_rf(before[:dir])
      File.write(aux, 'NEW')
      b.send(:settle_pass_outputs, stopped, before, Time.now + 10)

      assert_path_exists aux, 'must not delete pre-pass output when snapshot is missing'
      refute_path_exists File.join(junk, LeeniErrorLimit::RESTORED_MARK)
    end
  end
end
