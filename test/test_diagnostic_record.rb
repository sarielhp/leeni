# frozen_string_literal: true

require_relative 'test_env'
require 'minitest/autorun'
require_relative '../lib/leeni/diagnostic_record'

class TestDiagnosticRecord < Minitest::Test
  def test_record_initialization_and_helpers
    rec = Leeni::DiagnosticRecord.new(
      file: 'paper.tex',
      line: 42,
      col: 5,
      tier: 'errors',
      category: :undefined_control_sequence,
      message: 'undefined control sequence \\foo',
      token: '\\foo'
    )

    assert rec.error?
    refute rec.warning?
    refute rec.alert?
    refute rec.whatever?

    h = rec.to_h
    assert_equal 'paper.tex', h[:file]
    assert_equal 42, h[:line]
    assert_equal 5, h[:col]
    assert_equal 'errors', h[:tier]
    assert_equal :undefined_control_sequence, h[:category]
    assert_nil h[:hint] # compacted out
  end

  def test_result_serialization
    rec = Leeni::DiagnosticRecord.new(
      file: 'paper.tex',
      line: 10,
      tier: 'warnings',
      category: :undefined_citation,
      message: "undefined citation 'knuth1984'"
    )

    res = Leeni::DiagnosticResult.new(
      success: true,
      exit_code: 0,
      pdf_path: 'paper.pdf',
      records: [rec],
      summary: { errors: 0, alerts: 0, warnings: 1, whatevers: 0 },
      folded_counts: { undefined_citation: 5 }
    )

    json_str = res.to_json
    data = JSON.parse(json_str)

    assert_equal true, data['success']
    assert_equal 0, data['exit_code']
    assert_equal 'paper.pdf', data['pdf_path']
    assert_equal 1, data['summary']['warnings']
    assert_equal 1, data['diagnostics'].size
    assert_equal "undefined citation 'knuth1984'", data['diagnostics'][0]['message']
    assert_equal 5, data['folded_counts']['undefined_citation']
  end

  def test_diagnostic_item_struct_rejects_unknown_keys_and_supports_hash_ops
    item = Leeni::DiagnosticItem.new(file: 'paper.tex', line: 7, text: 'oops', tier: 'errors')
    assert_equal 'paper.tex', item[:file]
    assert_equal 7, item.line
    assert item.key?(:file)
    refute item.key?(:token)

    merged = item.merge(token: '\\foo')
    assert_equal '\\foo', merged[:token]
    assert_nil item[:token]

    item.merge!(col: 3, line_str: '7')
    assert_equal 3, item.delete(:col)
    assert_nil item[:col]
    assert_equal({ file: 'paper.tex', line: 7, line_str: '7', text: 'oops', tier: 'errors' }, item.to_h)

    assert_raises(NameError) { item[:typo_field] }
    assert_raises(NameError) { item[:typo_field] = 1 }
    assert_raises(ArgumentError) { Leeni::DiagnosticItem.new(typo_field: 1) }
  end
end
