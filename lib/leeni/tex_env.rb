# frozen_string_literal: true

# ==============================================================================
# lib/leeni/tex_env.rb
#
# TeX distribution tree discovery and environment sanitization for --no-env.
# Extracted from lib/leeni/utils.rb.
# ==============================================================================

require_relative 'platform'
require_relative 'tex_trees'

module LeeniTexEnv
  TEX_ENV_VARS = %w[
    BIBINPUTS BSTINPUTS TEXINPUTS PDFTEXINPUTS XETEXINPUTS LUATEXINPUTS
    LUAINPUTS BBLINPUTS TEXMFOUTPUT TEXFORMATS TEXFONTS TFMFONTS T1FONTS
    OFMFONTS AFMFONTS TTFONTS OPENTYPEFONTS MFINPUTS MPINPUTS TEXPICTS
    TEXDOCS TEXSOURCES TEXPOOL INDEXSTYLE BIBTEX_PREFIX TEXMFHOME TEXMFVAR
    TEXMFCONFIG TEXMFLOCAL TEXMFSYSCONFIG TEXMFSYSVAR TEXMFCNF TEXMF
    TEXMFDBS TEXMFCACHE
  ].freeze

  module_function

  # The TeX trees kpathsea still searches once --no-env has cleared the
  # user's variables: the distribution, not personal additions.
  def system_tex_trees
    @system_tex_trees ||= LeeniTexTrees.trees(TEX_ENV_VARS.to_h { |var| [var, nil] })
  end

  def system_tex_file?(path)
    expanded = File.expand_path(path)
    system_tex_trees.any? { |tree| LeeniPlatform.inside?(expanded, tree) }
  end

  def sanitized_latex_env(base = ENV.to_h)
    env = base.dup
    TEX_ENV_VARS.each { |var| env[var] = nil }
    env.each_key do |key|
      env[key] = nil if key =~ /\A(?:TEX|BIB|BST|LUA|MF|MP)INPUTS/i
    end
    env
  end

  def reset_latex_environment!
    TEX_ENV_VARS.each { |var| ENV.delete(var) }
    ENV.each_key do |key|
      ENV.delete(key) if key =~ /\A(?:TEX|BIB|BST|LUA|MF|MP)INPUTS/i
    end
  end

  # Builds BIBINPUTS (and optionally BSTINPUTS) anchored at `root`.
  def bibliography_search_env(root: Dir.pwd, bib_dirs: nil, include_styles: false, include_bst: false,
                              no_env: false, expand_env_dirs: false)
    dirs = [root]
    dirs << File.join(root, 'styles') if include_styles
    dirs.concat(Array(bib_dirs).map { |d| File.expand_path(d.to_s.strip, root) })
    dirs = dirs.uniq.select { |dir| File.directory?(dir) }

    bib_val = build_bib_search_path(dirs, no_env ? '' : ENV.fetch('BIBINPUTS', nil), expand_env_dirs)
    env = { 'BIBINPUTS' => bib_val }
    env['BSTINPUTS'] = append_search_path(dirs, no_env ? '' : ENV.fetch('BSTINPUTS', nil)) if include_bst
    env
  end

  def build_bib_search_path(dirs, current, expand_env_dirs)
    return append_search_path(dirs, current) unless expand_env_dirs

    env_dirs = current.to_s.split(File::PATH_SEPARATOR).filter_map do |d|
      expanded = File.expand_path(d.strip, dirs.first)
      expanded if File.directory?(expanded)
    end
    "#{(dirs + env_dirs).uniq.join(File::PATH_SEPARATOR)}#{File::PATH_SEPARATOR}"
  end

  # An unset variable keeps the default search after the project directories
  # (trailing separator); a set one is appended unchanged.
  def append_search_path(dirs, current)
    current = current.to_s
    return "#{dirs.join(File::PATH_SEPARATOR)}#{File::PATH_SEPARATOR}" if current.empty?

    (dirs + [current]).join(File::PATH_SEPARATOR)
  end
end
