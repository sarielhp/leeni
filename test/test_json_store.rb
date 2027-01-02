#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative 'test_env'
require 'minitest/autorun'
require 'tmpdir'
require_relative '../lib/leeni/json_store'

class TestJsonStore < Minitest::Test
  def test_read_hash_and_write_hash_round_trip
    Dir.mktmpdir('leeni_json_store') do |dir|
      path = File.join(dir, 'state.json')
      assert_nil LeeniJsonStore.read_hash(path)
      assert_nil LeeniJsonStore.read_hash(nil)

      LeeniJsonStore.write_hash(path, { 'ok' => true, 'n' => 3 })
      assert_equal({ 'ok' => true, 'n' => 3 }, LeeniJsonStore.read_hash(path))

      LeeniJsonStore.write_hash(path, { 'pretty' => 1 }, pretty: true)
      assert_includes File.read(path), "\n"
      assert_equal({ 'pretty' => 1 }, LeeniJsonStore.read_hash(path))
    end
  end

  def test_rejects_non_hash_corrupt_oversize_and_symlink
    Dir.mktmpdir('leeni_json_store_guards') do |dir|
      array_file = File.join(dir, 'array.json')
      File.write(array_file, '[1, 2, 3]')
      assert_nil LeeniJsonStore.read_hash(array_file)

      bad_file = File.join(dir, 'bad.json')
      File.write(bad_file, '{not json')
      assert_nil LeeniJsonStore.read_hash(bad_file)

      big_file = File.join(dir, 'big.json')
      File.write(big_file, '{"k":"' + ('x' * 64) + '"}')
      assert_nil LeeniJsonStore.read_hash(big_file, max_bytes: 32)
      assert_equal({ 'k' => 'x' * 64 }, LeeniJsonStore.read_hash(big_file, max_bytes: 128))

      link = File.join(dir, 'link.json')
      File.symlink(big_file, link)
      assert_nil LeeniJsonStore.read_hash(link)
      assert_equal({ 'k' => 'x' * 64 }, LeeniJsonStore.read_hash(link, reject_symlink: false))
    end
  end
end
