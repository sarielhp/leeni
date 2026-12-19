#!/usr/bin/env ruby
# frozen_string_literal: true

# LeeniTexTrees (lib/leeni/tex_trees.rb): the distribution's TeX trees are
# asked of kpsewhich once and cached until kpsewhich or a texmf.cnf it read
# changes.

require_relative 'test_env'
require 'minitest/autorun'
require 'minitest/mock'
require 'tmpdir'
require 'fileutils'

load File.expand_path('../leeni', __dir__)

class TestTexTrees < Minitest::Test
  def setup
    @dir = Dir.mktmpdir('tex_trees')
    @kpsewhich = File.join(@dir, 'kpsewhich')
    @cnf = File.join(@dir, 'texmf.cnf')
    File.binwrite(@kpsewhich, '')
    File.binwrite(@cnf, '')
    @dist = File.join(@dir, 'texmf-dist')
    @calls = 0
  end

  def teardown
    FileUtils.rm_rf(@dir)
  end

  def test_trees_are_asked_once_and_then_read_from_the_cache
    assert_equal [@dist], trees
    assert_equal [@dist], trees
    assert_equal 1, @calls
  end

  def test_an_edited_texmf_cnf_asks_again
    trees
    File.utime(Time.now + 10, Time.now + 10, @cnf)
    trees
    assert_equal 2, @calls
  end

  def test_another_kpsewhich_asks_again
    trees
    @kpsewhich = File.join(@dir, 'other-kpsewhich')
    File.binwrite(@kpsewhich, '')
    trees
    assert_equal 2, @calls
  end

  def test_a_failed_run_is_not_cached
    assert_equal [], trees(success: false)
    assert_equal [@dist], trees
    assert_equal 2, @calls
  end

  private

  def trees(success: true)
    status = Struct.new(:success?).new(success)
    kpsewhich = lambda do |_env, *args|
      @calls += 1
      assert_includes args, 'texmf.cnf'
      ["#{@dist}#{File::PATH_SEPARATOR}/\n#{@cnf}\n", status]
    end
    with_cache_home do
      LeeniPlatform.stub(:which, @kpsewhich) do
        Open3.stub(:capture2e, kpsewhich) { LeeniTexTrees.trees({}) }
      end
    end
  end

  def with_cache_home(&)
    LeeniBuildWorkspace.stub(:cache_home, File.join(@dir, 'cache'), &)
  end
end
