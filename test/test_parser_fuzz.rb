# frozen_string_literal: true

require_relative 'test_env'
require_relative 'leeni_test_support'
require 'fileutils'
require 'tmpdir'

# Deterministic fuzz tests for leeni's custom parsers: Bibkit::Scanner,
# LaTeXBraceChecker, LaTeXFlattener, and LeeniDiagnosticEngine log extraction.
# Runs in FAST_TESTS (<1s) with fixed seeds so failures are reproducible.
class TestParserFuzz < LeeniTestBase
  BIB_TOKENS = [
    '@article{', '@book(', '@string{', '@preamble{', '@comment{', '@',
    'key1,', 'key_2,', 'title = ', 'author = ', 'year = ', ' = ', ' # ',
    '{', '}', '(', ')', '"', ',', '%', "\n", ' ', "\t", '\\"', '\\\\',
    "{\\'e}", "alpha\n", "% @fake{k, a={1}}\n", "\xE9".b, "\xFF\xFE".b, "\x00".b
  ].freeze

  TEX_TOKENS = [
    '{', '}', '[', ']', '\\[', '\\]', '\\{', '\\}', '\\\\', '\\%', '%',
    '\begin{verbatim}', '\end{verbatim}', '\begin{Verbatim}', '\end{Verbatim}',
    '\begin{figure}', '\end{figure}', '\begin{equation}', '\end{equation}',
    '\caption{x}', '\label{a}', '\cite{}', '\cite{}[p.1]', '\verb|{|',
    '\lstinline{a={1}}', '\mintinline{c++}|}|', '\url{http://a%b}',
    '\newcommand{\foo}[1]{\begin{bar}#1}', "\u200B", "\u00A0", "\n", ' text '
  ].freeze

  LOG_TOKENS = [
    '(./main.tex', '(./sub/a.tex', '("utf8")', ')', ')))',
    "! Undefined control sequence.\nl.12 \\foo\n",
    "./main.tex:7: Missing $ inserted.\nl.7 x_1\n",
    "[]\\TU/lmr/m/n/10 Error: fake:99: echo\n",
    "Overfull \\hbox (12.3pt too wide) in paragraph at lines 4--5\n",
    "Package hyperref Warning: token on input line 9.\n",
    "BIB_ENTRY: k1\n", "\e]8;;https://evil/\e\\x\e]8;;\e\\", "\n"
  ].freeze

  def test_fuzz_bibkit_scanner_never_crashes_and_preserves_bytes
    rng = Random.new(20_261_224)
    200.times do
      raw = random_bytes(rng, BIB_TOKENS, rng.rand(1..45))
      items, problems = Bibkit::Scanner.scan(raw, 'fuzz.bib')
      assert_kind_of Array, items
      assert_kind_of Array, problems
      items.each do |item|
        assert_kind_of Bibkit::Item, item
        assert_includes raw, item.text, 'Item#text must remain an exact slice of input bytes'
      end
      problems.each { |prob| assert_kind_of Bibkit::Problem, prob }
    end
  end

  def test_fuzz_bibkit_scanner_round_trips_valid_generated_entries
    rng = Random.new(20_261_225)
    50.times do |idx|
      body = "@article{k#{idx},\n  author = {Name #{rng.rand(100)}},\n  title = {{Nested #{rng.rand(100)}}}\n}\n"
      items, problems = Bibkit::Scanner.scan(body, 'ok.bib')
      assert_empty problems
      assert_equal 1, items.size
      assert_equal body.strip.b, items.first.text
    end
  end

  def test_fuzz_brace_checker_and_source_scanners_return_diagnostic_items
    rng = Random.new(20_261_226)
    Dir.mktmpdir('leeni-fuzz-brace-') do |dir|
      path = File.join(dir, 'fuzz.tex')
      150.times do
        src = random_text(rng, TEX_TOKENS, rng.rand(1..40))
        File.binwrite(path, "#{src}\xFF\n".b)
        verify_items(LaTeXBraceChecker.check_file(path))
        verify_items(LaTeXBraceChecker.check_inverted_labels(path))
        verify_items(LaTeXBraceChecker.check_empty_citations(path))
        verify_items(LaTeXBraceChecker.check_invisible_characters(path))
        verify_items(LaTeXFinalChecks.scan(path))
      end
    end
  end

  def test_fuzz_flattener_handles_dags_cycles_and_traversal_safely
    rng = Random.new(20_261_227)
    Dir.mktmpdir('leeni-fuzz-flat-') do |dir|
      File.write(File.join(dir, 'secret.txt'), 'OUTSIDE_SECRET')
      work = File.join(dir, 'work')
      FileUtils.mkdir_p(work)

      60.times do |round|
        write_random_tex_graph(work, rng, round)
        result = LaTeXFlattener.flatten('main.tex', work)
        assert_kind_of String, result
        refute_includes result, 'OUTSIDE_SECRET'
      end

      File.write(File.join(work, 'cyc_a.tex'), "\\input{cyc_b}\n")
      File.write(File.join(work, 'cyc_b.tex'), "\\input{cyc_a}\n")
      assert_raises(RuntimeError) { LaTeXFlattener.flatten('cyc_a.tex', work) }
    end
  end

  def test_fuzz_diagnostic_engine_log_extraction_never_crashes
    rng = Random.new(20_261_228)
    diag = LeeniDiagnosticEngine.new('main.tex', options: { color: false })
    100.times do
      log = random_text(rng, LOG_TOKENS, rng.rand(1..30))
      errors = diag.extract_errors(log)
      warnings = diag.extract_warnings(log)
      verify_items(errors)
      verify_items(warnings)
      assert_operator diag.count_latex_errors(log, 0), :>=, 0
    end
  end

  private

  def random_bytes(rng, pool, count)
    Array.new(count) { pool[rng.rand(pool.size)].b }.join
  end

  def random_text(rng, pool, count)
    Array.new(count) { pool[rng.rand(pool.size)] }.join
  end

  def verify_items(items)
    assert_kind_of Array, items
    items.each do |item|
      assert_kind_of Leeni::DiagnosticItem, item
      assert_kind_of Integer, item[:line] if item[:line]
      refute_nil item[:text]
    end
  end

  def write_random_tex_graph(dir, rng, round)
    nodes = %w[a b c]
    nodes.each_with_index do |name, idx|
      lines = ["% round #{round} node #{name}"]
      lines << "\\input{#{nodes[idx + 1]}}" if idx < nodes.size - 1 && rng.rand < 0.6
      lines << "% \\input{../secret.txt}\n\\begin{verbatim}\n\\input{../secret.txt}\n\\end{verbatim}" if rng.rand < 0.5
      lines << '\input{missing_file}' if rng.rand < 0.3
      File.binwrite(File.join(dir, "#{name}.tex"), "#{lines.join("\n")}\n")
    end
    File.write(File.join(dir, 'main.tex'), "\\documentclass{article}\n\\begin{document}\n\\input{a}\n\\end{document}\n")
  end
end
