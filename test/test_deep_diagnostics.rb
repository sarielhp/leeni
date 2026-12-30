#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative 'test_env'
require 'minitest/autorun'
require 'minitest/mock'
require 'tmpdir'
require 'open3'
require 'stringio'
require 'zlib'

load File.expand_path('../leeni', __dir__)

class TestDeepDiagnostics < Minitest::Test
  def test_type3_glyph_classification_is_conservative
    assert_equal :vector, LaTeXPdfChecks.classify_type3_glyph("500 0 0 0 500 700 d1\n0 0 m 500 700 l f")
    assert_equal :vector, LaTeXPdfChecks.classify_type3_glyph("500 0 d0 % BI in comment\n")
    assert_equal :bitmap, LaTeXPdfChecks.classify_type3_glyph('500 0 d0 BI /W 1 /H 1 ID x EI')
    assert_equal :unknown, LaTeXPdfChecks.classify_type3_glyph('500 0 d0 /Image1 Do')
    assert_equal :unknown, LaTeXPdfChecks.classify_type3_glyph('500 0 d0 /Sh1 sh')
    assert_equal :unknown, LaTeXPdfChecks.classify_type3_glyph('')
  end

  def test_mutool_checks_compressed_vector_and_bitmap_glyphs
    skip 'mutool not installed' unless LaTeXUtils.command_available?('mutool')

    Dir.mktmpdir('leeni_glyphs_') do |dir|
      path = File.join(dir, 'fonts.pdf')
      write_glyph_pdf(path, ['500 0 d0 0 0 m 100 100 l f', '500 0 d0'])
      assert_equal :vector, LaTeXPdfChecks.classify_type3_fonts(path, ['1'])
      write_glyph_pdf(path, ['500 0 d0 0 0 m 100 100 l f', '500 0 d0 BI /W 1 /H 1 ID x EI'])
      assert_equal :bitmap, LaTeXPdfChecks.classify_type3_fonts(path, ['1'])
      write_glyph_pdf(path, ['500 0 d0 /Image1 Do'])
      assert_equal :unknown, LaTeXPdfChecks.classify_type3_fonts(path, ['1'])
      assert_equal :unknown, LaTeXPdfChecks.classify_type3_fonts(path, ['99'])
    end
  end

  def write_glyph_pdf(path, glyphs)
    references = glyphs.each_index.map { |i| "/g#{i} #{i + 3} 0 R" }.join(' ')
    objects = ['<< /Type /Font /Subtype /Type3 /CharProcs 2 0 R >>', "<< #{references} >>"]
    glyphs.each do |glyph|
      compressed = Zlib::Deflate.deflate(glyph)
      objects << ("<< /Length #{compressed.bytesize} /Filter /FlateDecode >>\nstream\n".b + compressed + "\nendstream")
    end
    # A real xref avoids MuPDF repair warnings, which deliberately prevent a downgrade.
    pdf = "%PDF-1.4\n".b
    offsets = objects.each_with_index.map do |object, i|
      offset = pdf.bytesize
      pdf << "#{i + 1} 0 obj\n" << object << "\nendobj\n"
      offset
    end
    xref = pdf.bytesize
    pdf << "xref\n0 #{objects.size + 1}\n0000000000 65535 f \n"
    offsets.each { |offset| pdf << format("%010d 00000 n \n", offset) }
    pdf << "trailer\n<< /Size #{objects.size + 1} >>\nstartxref\n#{xref}\n%%EOF\n"
    File.binwrite(path, pdf)
  end

  def test_missing_and_failed_mutool_keep_font_inspection_unverified
    LaTeXUtils.stub(:command_available?, false) do
      assert_equal :unavailable, LaTeXPdfChecks.classify_type3_fonts('paper.pdf', ['1'])
    end
    LaTeXUtils.stub(:command_available?, true) do
      Open3.stub(:capture3, ->(*) { raise Errno::ENOENT }) do
        assert_equal :unknown, LaTeXPdfChecks.classify_type3_fonts('paper.pdf', ['1'])
      end
    end
    message = LaTeXPdfChecks.type3_font_message(fonts: ['test'], pages: [1], glyph_kind: :unavailable)
    assert_includes message, 'Install MuPDF'
    assert_includes message, 'alert_as_warning'
    refute_includes message, 'will reject'
  end

  def test_font_severity_and_persistent_category_overrides
    builder = LatexBuilder.new('main.tex', alert_as_warning: ['inverted_label'], color: false)
    items = [
      { text: 'Type 3 vector', alert_type: :type3_font, tier: 'warnings', base_color: :yellow },
      { text: 'Alert: inverted label', alert_type: :inverted_label, base_color: :red },
      { text: 'Unnumbered label', alert_type: :unnumbered_label, base_color: :red }
    ]
    diag = builder.diagnostics
    diag.stub(:extract_alerts, items) do
      alerts, warnings, whatevers = diag.partition_diagnostics('', [])
      assert_equal([:unnumbered_label], alerts.map { |item| item[:alert_type] })
      assert_equal(%i[type3_font inverted_label], warnings.map { |item| item[:alert_type] })
      assert(warnings.all? { |item| item[:tier] == 'warnings' && item[:base_color] == :yellow })
      assert_equal 'Warning: inverted label', warnings.last[:text]
      assert_empty whatevers
      records = diag.collect_compile_records(errors: [], alerts: alerts, warnings: warnings, whatevers: [])
      assert_equal(%w[alerts warnings warnings], records.map { |record| record[:tier] })
    end
  end

  def test_local_alert_overrides_replace_global_preferences
    cfg = LaTeXConfig.deep_merge({ 'alert_as_warning' => ['inverted_label'] }, 'alert_as_warning' => ['type3_font'])
    options = LatexCLI.build_default_options(cfg, 'leeni', [])
    assert_equal ['type3_font'], options[:alert_as_warning]
    assert_equal [], LaTeXConfig.parse_jsonc(LaTeXConfig::DEFAULT_CONFIG_TEMPLATE)['alert_as_warning']
  end

  def test_inverted_label_detected_when_before_caption
    Dir.mktmpdir('leeni_test_label_') do |dir|
      path = File.join(dir, 'test.tex')
      File.write(path, <<~TEX)
        \\documentclass{article}
        \\begin{document}
        \\begin{figure}
          \\includegraphics{cat.png}
          \\label{fig:cat}
          \\caption{A cat}
        \\end{figure}
        \\end{document}
      TEX

      alerts = LaTeXBraceChecker.check_inverted_labels(path)
      assert_equal 1, alerts.size
      assert_equal :inverted_label, alerts.first[:alert_type]
      assert_equal 5, alerts.first[:line]
      assert_includes alerts.first[:text], 'fig:cat'
    end
  end

  def test_inverted_label_not_flagged_when_after_or_inside_caption
    Dir.mktmpdir('leeni_test_label_') do |dir|
      path = File.join(dir, 'test.tex')
      File.write(path, <<~TEX)
        \\documentclass{article}
        \\begin{document}
        \\begin{figure}
          \\includegraphics{cat.png}
          \\caption{A cat}
          \\label{fig:cat}
        \\end{figure}
        \\begin{table}
          \\caption{A table\\label{tab:inside}}
          \\begin{tabular}{c} 1 \\end{tabular}
        \\end{table}
        \\end{document}
      TEX

      alerts = LaTeXBraceChecker.check_inverted_labels(path)
      assert_empty alerts
    end
  end

  def test_label_in_unnumbered_math_detected
    Dir.mktmpdir('leeni_test_label_') do |dir|
      path = File.join(dir, 'test.tex')
      File.write(path, <<~TEX)
        \\documentclass{article}
        \\begin{document}
        \\begin{equation*}
          x = y + 1
          \\label{eq:unnumbered}
        \\end{equation*}
        \\end{document}
      TEX

      alerts = LaTeXBraceChecker.check_inverted_labels(path)
      assert_equal 1, alerts.size
      assert_equal :unnumbered_label, alerts.first[:alert_type]
      assert_includes alerts.first[:text], 'eq:unnumbered'
    end
  end

  def test_inverted_label_ignored_inside_verbatim_or_lstlisting
    Dir.mktmpdir('leeni_test_verbatim_label_') do |dir|
      path = File.join(dir, 'test.tex')
      File.write(path, <<~TEX)
        \\documentclass{article}
        \\begin{document}
        \\begin{lstlisting}
        \\begin{figure}[h]
          \\label{fig:example}
          \\caption{An example figure.}
        \\end{figure}
        \\end{lstlisting}
        \\begin{verbatim}
        \\begin{figure}[h]
          \\label{fig:example_verb}
          \\caption{Another example.}
        \\end{figure}
        \\end{verbatim}
        \\begin{figure}[h]
          \\label{fig:real_inverted}
          \\caption{A real figure}
        \\end{figure}
        \\end{document}
      TEX

      alerts = LaTeXBraceChecker.check_inverted_labels(path)
      assert_equal 1, alerts.size
      assert_equal :inverted_label, alerts.first[:alert_type]
      assert_includes alerts.first[:text], 'fig:real_inverted'
      refute_includes alerts.first[:text], 'fig:example'
    end
  end

  def test_type3_font_detection_from_pdffonts_output
    pdffonts_clean = <<~OUT
      name                                 type              encoding         emb sub uni object ID
      ------------------------------------ ----------------- ---------------- --- --- --- ---------
      LNCPKM+LMRoman10-Regular             CID Type 0C       Identity-H       yes yes yes      4  0
    OUT

    pdffonts_with_type3 = <<~OUT
      name                                 type              encoding         emb sub uni object ID
      ------------------------------------ ----------------- ---------------- --- --- --- ---------
      LNCPKM+LMRoman10-Regular             CID Type 0C       Identity-H       yes yes yes      4  0
      [none]                               Type 3            Custom           yes no  no      12  0
    OUT

    fake_stat = Struct.new(:success?).new(true)

    Dir.mktmpdir('leeni_test_font_') do |dir|
      pdf_path = File.join(dir, 'paper.pdf')
      File.write(pdf_path, '%PDF-1.4 dummy')

      LaTeXUtils.stub(:command_available?, true) do
        Open3.stub(:capture2e, [pdffonts_clean, fake_stat]) do
          assert_nil LaTeXPdfChecks.check_type3_fonts(pdf_path)
        end

        Open3.stub(:capture2e, [pdffonts_with_type3, fake_stat]) do
          LaTeXPdfChecks.stub(:find_type3_font_pages, [1]) do
            res = LaTeXPdfChecks.check_type3_fonts(pdf_path)
            refute_nil res
            assert_includes res[:fonts], '[none]'
            assert_equal [1], res[:pages]
          end
        end
      end
    end
  end

  def test_explanations_exist_for_new_alert_categories
    assert LaTeXDiagnostics::DIAGNOSTIC_EXPLANATIONS.key?(:inverted_label)
    assert LaTeXDiagnostics::DIAGNOSTIC_EXPLANATIONS.key?(:unnumbered_label)
    assert LaTeXDiagnostics::DIAGNOSTIC_EXPLANATIONS.key?(:type3_font)

    expl = LaTeXDiagnostics::DIAGNOSTIC_EXPLANATIONS[:inverted_label]
    assert_includes expl[:title], 'Inverted'
    assert_includes expl[:why], 'Section number'

    expl_font = LaTeXDiagnostics::DIAGNOSTIC_EXPLANATIONS[:type3_font]
    assert_includes expl_font[:title], 'Type 3'
    assert_includes expl_font[:fix], 'scalable'
  end

  def test_report_errors_routes_to_stderr_stream
    Dir.mktmpdir('leeni_test_stderr_') do |dir|
      log_file = File.join(dir, 'err_xelatex_1')
      File.write(log_file, <<~LOG)
        This is XeTeX, Version 3.141592653
        (./main.tex
        ! LaTeX Error: File `missing.sty` not found.
        )
      LOG

      builder = LatexBuilder.new('main.tex', {})
      out, err = capture_io do
        assert_raises(LatexBuildRuntime::BuildFailed) do
          builder.report_errors(log_file)
        end
      end

      assert_empty out
      assert_includes err, 'LaTeX Error: File `missing.sty` not found.'
      assert_includes err, 'Errors: 1'
    end
  end

  def test_report_errors_accepts_custom_io
    Dir.mktmpdir('leeni_test_custom_io_') do |dir|
      log_file = File.join(dir, 'err_xelatex_1')
      File.write(log_file, <<~LOG)
        This is XeTeX, Version 3.141592653
        (./main.tex
        ! LaTeX Error: File `missing.sty` not found.
        )
      LOG

      custom_io = StringIO.new
      builder = LatexBuilder.new('main.tex', verbose: true)
      assert_raises(LatexBuildRuntime::BuildFailed) do
        builder.report_errors(log_file, io: custom_io)
      end

      content = custom_io.string
      assert_includes content, 'LaTeX Error: File `missing.sty` not found.'
      assert_includes content, "See #{log_file} for full error details."
      assert_includes content, 'Errors: 1'
    end
  end

  def test_condense_biblatex_missing_entry_warning
    builder = LatexBuilder.new('main.tex', {})
    raw_warning = "Package biblatex Warning: The following entry could not be found\n" \
                  "(biblatex)                in the database:\n" \
                  "(biblatex)                w-nfm-74\n" \
                  "(biblatex)                Please verify the spelling and rerun\n" \
                  '(biblatex)                LaTeX afterwards.'
    condensed = builder.diagnostics.condense_package_warning(raw_warning.lines.map(&:strip).join(' '))
    assert_equal "Package biblatex Warning: Entry 'w-nfm-74' not found in database.", condensed
  end

  def test_alerts_and_bib_messages_fuzz3_regressions
    diag = LatexBuilder.new('main.tex', {}).diagnostics
    # C03: multiple \newlabel on one LIT_LBL line
    locs = diag.collect_runtime_label_locations(["LIT_LBL:12:\\newlabel{first}{{1}{1}}\\newlabel{second}{{2}{1}}\n"])
    assert_equal %w[first second], locs.keys.sort
    # C06: missing key in plain Hash
    assert_equal [], diag.resolve_duplicate_label_locations('missing_key_xyz', {})
    # C12: spaces and apostrophes in multiply-defined label keys
    assert_equal 'my key', diag.extract_multiply_defined_label_key("LaTeX Warning: Label `my key' multiply defined.")
    assert_equal "it's", diag.extract_multiply_defined_label_key("LaTeX Warning: Label `it's' multiply defined.")
    # C15/C40: invalid UTF-8 bytes
    bad = "bad\xFFline\n".dup.force_encoding(Encoding::UTF_8)
    assert_equal [], diag.extract_label_alerts(bad)
    assert_equal [], diag.bib_error_lines(bad)
    assert_nil diag.biber_duplicate_item(bad, 0)
    # C45/C48/C51/C54: Biber duplicate with apostrophe, NUL path, missing bib path, missing entry apostrophe
    assert_nil diag.biber_duplicate_item("Duplicate entry key: 'k' in file 'a\0b.bib'", 0)
    dup = diag.biber_duplicate_item("Duplicate entry key: 'it's' in file 'missing_fuzz3.bib'", 0)
    refute_nil dup
    assert_includes dup[:text], "it's"
    assert_equal 'missing_fuzz3.bib', diag.display_bib_path('missing_fuzz3.bib')
    warns = [{ file: 'main.blg', line: 0, text: "WARN - I didn't find a database entry for 'it's'" }]
    diag.consolidate_missing_bib_entries!(warns)
    assert_includes warns.first[:text], "it's"
    # C17/C18/C19: source label definitions with trailing dot, escaped %, and unreadable file
    Dir.mktmpdir('leeni_alerts_fuzz3') do |dir|
      tex = File.join(dir, 'main.tex')
      File.write(tex, "\\ref{sec:1.}\n\\label{sec:1.}\ntext\\\\% \\label{sec:1.}\ntext\\% \\label{sec:1.}\n")
      d = LatexBuilder.new(tex, {}).diagnostics
      d.stub(:collect_source_candidates, [tex]) do
        assert_equal([2, 4], d.find_source_label_definitions('sec:1.').map { |l| l[:line] })
      end
    end
  end

  def test_unescaped_char_parity_and_scrub_utf8
    assert_nil LaTeXUtils.unescaped_char_index('a\&b', '&')
    assert_equal 3, LaTeXUtils.unescaped_char_index('a\\\\&b', '&')
    assert_equal [2, 7], LaTeXUtils.unescaped_char_indices('\\\\&a\&b&', '&')
    assert_equal [2, 7], LaTeXUtils.unescaped_char_indices('\\\\$a\$b$', '$')
    valid = 'ok'
    assert_same valid, LaTeXUtils.scrub_utf8(valid)
    bad = "a\xFFb".dup.force_encoding(Encoding::UTF_8)
    assert LaTeXUtils.scrub_utf8(bad).valid_encoding?
  end
end
