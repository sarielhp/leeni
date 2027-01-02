# frozen_string_literal: true

# ==============================================================================
# lib/leeni/tex_trees.rb
#
# The TeX trees of the distribution (LaTeXUtils.system_tex_trees), cached on
# disk: finding them takes one kpsewhich run, 1.4 s where TeX runs emulated
# (x86 TeX Live on Windows ARM64), and they change only with the installation.
# ==============================================================================

require 'json'
require 'open3'
require_relative 'build_workspace'
require_relative 'platform'

# One kpsewhich run answers both what the trees are and which texmf.cnf files
# defined them; the cached answer holds while kpsewhich and those files are
# unchanged. The user's TeX variables are cleared for the run (`env`), so
# kpathsea reads only the installation's own configuration.
require_relative 'json_store'

module LeeniTexTrees
  module_function

  # Joined as kpsewhich prints a path list (';' on Windows), so the output splits back.
  VARIABLES = %w[$TEXMFDIST $TEXMFLOCAL $TEXMFSYSVAR $TEXMFSYSCONFIG $TEXMFVAR $TEXMFMAIN].join(File::PATH_SEPARATOR)

  def trees(env)
    kpsewhich = LeeniPlatform.which('kpsewhich')
    return [] unless kpsewhich

    cached = read_cache(kpsewhich)
    return cached if cached

    query(env, kpsewhich)
  end

  def cache_file = File.join(LeeniBuildWorkspace.cache_home, 'leeni', 'tex-trees.json')

  def query(env, kpsewhich)
    out, status = Open3.capture2e(env, kpsewhich, "--expand-var=#{VARIABLES}", '-all', 'texmf.cnf')
    return [] unless status.success?

    listed, *cnf_files = out.lines.map(&:strip).reject(&:empty?)
    found = listed.to_s.split(File::PATH_SEPARATOR).map { |tree| File.expand_path(tree.delete_prefix('!!')) }
    found = found.reject { |tree| tree == '/' }.uniq
    write_cache(kpsewhich, cnf_files, found)
    found
  rescue SystemCallError
    []
  end

  # The files a cached answer depends on, each with its modification time.
  def stamps(paths) = paths.to_h { |path| [path, File.mtime(path).to_f] }

  def read_cache(kpsewhich)
    data = LeeniJsonStore.read_hash(cache_file)
    return nil unless data && data['kpsewhich'] == kpsewhich && data['stamps'].is_a?(Hash)
    return nil unless data['stamps'] == stamps(data['stamps'].keys)

    data['trees']
  rescue SystemCallError, TypeError
    nil
  end

  def write_cache(kpsewhich, cnf_files, found)
    data = { 'kpsewhich' => kpsewhich, 'stamps' => stamps([kpsewhich, *cnf_files]), 'trees' => found }
    LeeniJsonStore.write_hash(cache_file, data)
  rescue SystemCallError
    nil
  end
end
