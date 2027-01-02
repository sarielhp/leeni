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
end
