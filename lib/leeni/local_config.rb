# frozen_string_literal: true

# ==============================================================================
# lib/leeni/local_config.rb
#
# The project's own config file (.l.jsonc or one of its older names), read
# without the global settings and written by leeni itself: a setting leeni
# records carries a comment saying why.
# ==============================================================================

require 'json'
require_relative 'config'

module LeeniLocalConfig
  module_function

  # The first of LaTeXConfig::LOCAL_CONFIG_CANDIDATES in DIR, or nil.
  def file(dir = '.')
    name = LaTeXConfig::LOCAL_CONFIG_CANDIDATES.find { |candidate| File.file?(File.join(dir, candidate)) }
    name && File.join(dir, name)
  end

  def settings(dir = '.')
    path = file(dir)
    path ? LaTeXConfig.parse_jsonc(File.read(path, mode: 'rb:UTF-8')) : {}
  end

  # Sets KEY with COMMENT on the line above it; a project without a local
  # config gets a .l.jsonc holding only this key. Nothing is written that
  # would not parse. Returns the file written, or nil.
  def record!(key, value, comment:, dir: '.')
    path = file(dir) || File.join(dir, '.l.jsonc')
    changed = if File.file?(path)
                annotate(LaTeXConfig.update_jsonc_key(File.read(path, mode: 'rb:UTF-8'), key, value), key, comment)
              else
                "{\n  // #{comment}\n  #{key.to_json}: #{value.to_json}\n}\n"
              end
    JSON.parse(LaTeXConfig.strip_comments(changed))
    File.binwrite(path, changed)
    path
  rescue JSON::ParserError, SystemCallError => e
    warn "leeni: could not record #{key} in #{path}: #{e.message}"
    nil
  end

  # A comment above KEY that starts like COMMENT (its first three words, as
  # leeni writes it) is replaced, not stacked.
  def annotate(content, key, comment)
    lead = Regexp.escape(comment.split.first(3).join(' '))
    content.sub(%r{^([ \t]*)(?://[ \t]*#{lead}[^\n]*\n[ \t]*)?("#{Regexp.escape(key)}"\s*:)}) do
      "#{Regexp.last_match(1)}// #{comment}\n#{Regexp.last_match(1)}#{Regexp.last_match(2)}"
    end
  end
end
