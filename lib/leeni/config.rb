# frozen_string_literal: true

# ==============================================================================
# lib/leeni/config.rb
#
# JSONC configuration loader and template generator for leeni.
# Supports ~/.config/leeni/config.jsonc and project-level .l.jsonc overrides.
# ==============================================================================

require 'fileutils'
require_relative 'jsonc_editor'
require_relative 'build_workspace'
require_relative 'option_specs'
require_relative 'project_templates'

module LaTeXConfig
  CONFIG_DIR = File.expand_path('~/.config/leeni')
  GLOBAL_CONFIG_FILE = File.join(CONFIG_DIR, 'config.jsonc')
  LEGACY_GLOBAL_CONFIG_FILE = File.expand_path('~/.config/latex_it/config.jsonc')
  LOCAL_CONFIG_CANDIDATES = ['.l.jsonc', '.leeni.jsonc', '.latex_it.jsonc'].freeze
  DEFAULT_CONFIG_TEMPLATE = LeeniProjectTemplates::DEFAULT_CONFIG_TEMPLATE
  VSCODE_TASK_LABEL = LeeniProjectTemplates::VSCODE_TASK_LABEL
  VSCODE_TOOL_NAME = LeeniProjectTemplates::VSCODE_TOOL_NAME
  GITIGNORE_LATEX_ENTRIES = LeeniProjectTemplates::GITIGNORE_LATEX_ENTRIES
  DEFAULT_GITIGNORE_TEMPLATE = LeeniProjectTemplates::DEFAULT_GITIGNORE_TEMPLATE

  def self.create_local_template!(dir = '.') = LeeniProjectTemplates.create_local_template!(dir)
  def self.default_vscode_task = LeeniProjectTemplates.default_vscode_task
  def self.write_vscode_tasks!(vscode_dir) = LeeniProjectTemplates.write_vscode_tasks!(vscode_dir, parser: method(:parse_jsonc))
  def self.merge_vscode_tool(tools) = LeeniProjectTemplates.merge_vscode_tool(tools)
  def self.merge_vscode_recipe(recipes) = LeeniProjectTemplates.merge_vscode_recipe(recipes)
  def self.write_vscode_settings!(vscode_dir) = LeeniProjectTemplates.write_vscode_settings!(vscode_dir, parser: method(:parse_jsonc))
  def self.create_vscode_template!(dir = '.') = LeeniProjectTemplates.create_vscode_template!(dir, parser: method(:parse_jsonc))
  def self.init_gitignore!(dir = '.') = LeeniProjectTemplates.init_gitignore!(dir)

  def self.ensure_global_config_exists!
    return if File.exist?(GLOBAL_CONFIG_FILE) || File.symlink?(GLOBAL_CONFIG_FILE)

    FileUtils.mkdir_p(CONFIG_DIR)
    content = File.file?(LEGACY_GLOBAL_CONFIG_FILE) ? File.read(LEGACY_GLOBAL_CONFIG_FILE) : DEFAULT_CONFIG_TEMPLATE
    LeeniPlatform.atomic_write(GLOBAL_CONFIG_FILE, content)
  rescue StandardError
    # Silently ignore if unable to create in restricted environments
  end

  def self.global_config_file
    return GLOBAL_CONFIG_FILE if File.file?(GLOBAL_CONFIG_FILE)
    return LEGACY_GLOBAL_CONFIG_FILE if File.file?(LEGACY_GLOBAL_CONFIG_FILE)

    GLOBAL_CONFIG_FILE
  end

  def self.json_scalar(val) = LeeniJsoncEditor.json_scalar(val)
  def self.update_jsonc_key(content, key, val) = LeeniJsoncEditor.update_key(content, key, val)
  def self.update_nested_jsonc_key(content, section, key, val) = LeeniJsoncEditor.update_nested_key(content, section, key, val)

  def self.save_settings!(settings, target_file)
    raise Errno::ELOOP, "Refusing to write config through symlink: #{target_file}" if File.symlink?(target_file)

    FileUtils.mkdir_p(File.dirname(target_file))
    content = File.exist?(target_file) ? File.read(target_file, mode: 'rb:UTF-8') : DEFAULT_CONFIG_TEMPLATE.dup
    settings.each do |k, v|
      content = if k == 'zip' && v.is_a?(Hash)
                  v.reduce(content) { |acc, (zk, zv)| update_nested_jsonc_key(acc, 'zip', zk, zv) }
                else
                  update_jsonc_key(content, k, v)
                end
    end
    JSON.parse(strip_comments(content))
    LeeniPlatform.atomic_write(target_file, content)
    true
  rescue StandardError => e
    warn " -- Warning: Could not persist settings to #{target_file}: #{e.message}"
    false
  end

  # [set when the option was given, config key, option holding the value, optional nested section]
  SAVABLE_CLI_MAPPINGS = LeeniOptionSpecs.savable_mappings
  UNSETTABLE_KEYS = LeeniOptionSpecs.unsettable_keys

  def self.resolve_config_target(scope, dir)
    return GLOBAL_CONFIG_FILE if scope == :global

    local_name = LOCAL_CONFIG_CANDIDATES.find { |name| File.file?(File.join(dir, name)) } || '.l.jsonc'
    File.join(dir, local_name)
  end

  def self.set_main_file!(file, scope: :local, dir: '.')
    target_file = resolve_config_target(scope, dir)
    success = save_settings!({ 'main_file' => file }, target_file)
    puts Rainbow(" -- Saved main_file = '#{file}' to #{scope} configuration: #{target_file}").green if success
    success
  end

  def self.unset_setting!(key, scope: :local, dir: '.')
    unless UNSETTABLE_KEYS.include?(key)
      warn "leeni: cannot unset unknown setting: #{key}"
      return false
    end

    file = resolve_config_target(scope, dir)
    unless File.file?(file)
      warn "leeni: configuration file does not exist: #{file}"
      return false
    end
    raise Errno::ELOOP, "Refusing to modify symlinked config: #{file}" if File.symlink?(file)

    content = File.read(file, mode: 'rb:UTF-8')
    unless JSON.parse(strip_comments(content)).key?(key)
      puts "#{key} is already unset in #{file}"
      return true
    end

    changed = remove_jsonc_setting(content, key)
    unless changed
      puts "#{key} is already unset in #{file}"
      return true
    end

    JSON.parse(strip_comments(changed))
    LeeniPlatform.atomic_write(file, changed)
    puts "Unset #{key} in #{file}"
    true
  rescue JSON::ParserError, Errno::ELOOP => e
    warn "leeni: refusing to write configuration after unsetting #{key}: #{e.message}"
    false
  end

  def self.remove_jsonc_setting(content, key)
    quoted = Regexp.escape(key)
    value = '(?:"(?:[^"\\\\]|\\\\.)*"|true|false|null|-?\\d+(?:\\.\\d+)?)'
    line = %r{^[ \t]*"#{quoted}"[ \t]*:[ \t]*#{value}[ \t]*,?[ \t]*(?://[^\n]*)?\n?}
    return remove_trailing_comma(content.sub(line, '')) if content.match?(line)

    after_comma = /,[ \t]*"#{quoted}"[ \t]*:[ \t]*#{value}/
    return content.sub(after_comma, '') if content.match?(after_comma)

    before_comma = /"#{quoted}"[ \t]*:[ \t]*#{value}[ \t]*,/
    return content.sub(before_comma, '') if content.match?(before_comma)

    sole_value = /"#{quoted}"[ \t]*:[ \t]*#{value}/
    return content.sub(sole_value, '') if content.match?(sole_value)

    nil
  end

  def self.remove_trailing_comma(content)
    content.sub(/,([ \t]*(?:(?:\/\/[^\n]*)?\n[ \t]*)*}\s*\z)/, '\\1')
  end

  def self.extract_savable_settings(options)
    settings = {}
    SAVABLE_CLI_MAPPINGS.each do |flag_key, config_key, option, section|
      next unless options[flag_key]

      val = options[option]
      if section
        (settings[section] ||= {})[config_key] = val
      else
        settings[config_key] = val
      end
    end
    settings
  end

  def self.save_cli_options!(options, dir = '.')
    return false unless options[:config_save]

    scope = options[:config_scope] || :local
    target_file = resolve_config_target(scope, dir)
    settings = extract_savable_settings(options)

    if settings.empty?
      warn ' -- Warning: --config-save specified but no configurable options were provided.'
      return false
    end

    success = save_settings!(settings, target_file)
    if success && !options[:score]
      saved_keys = settings.keys.map { |k| k == 'zip' ? 'styles_inject' : k }.join(', ')
      puts Rainbow(" -- Saved #{saved_keys} to #{scope} configuration: #{target_file}").green
    end
    success
  end

  def self.save_global_theme!(new_theme, config_file = GLOBAL_CONFIG_FILE)
    ensure_global_config_exists! if config_file == GLOBAL_CONFIG_FILE
    save_settings!({ 'theme' => new_theme }, config_file)
  end

  def self.skip_comment(content, i, len)
    if content[i, 2] == '//'
      content.index("\n", i) || len
    elsif content[i, 2] == '/*'
      end_idx = content.index('*/', i + 2)
      end_idx ? end_idx + 2 : len
    end
  end

  # Removes comments and trailing commas in a single string-aware pass so
  # escaped quotes, URLs, and commas inside strings stay intact.
  def self.strip_comments(content)
    state = { in_string: false, escaped: false, pending_comma: nil, last_code_end: nil }
    out = []
    i = 0
    len = content.length
    i = scan_jsonc_char(content, i, len, out, state) while i < len
    out << ',' if state[:pending_comma]
    out.join
  end

  def self.scan_jsonc_char(content, i, len, out, state)
    c = content[i]
    if state[:in_string]
      scan_inside_string(c, out, state)
      state[:last_code_end] = i + 1
      return i + 1
    end

    skip_to = skip_comment(content, i, len)
    return skip_to if skip_to

    flush_pending_comma(c, out, state)
    scan_outside_string(c, out, state)
    state[:last_code_end] = i + 1 unless c.match?(/\s/)
    i + 1
  end

  def self.scan_inside_string(c, out, state)
    out << c
    if state[:escaped]
      state[:escaped] = false
    elsif c == '\\'
      state[:escaped] = true
    elsif c == '"'
      state[:in_string] = false
    end
  end

  # A comma is held back until the next significant character is known: if that
  # turns out to be } or ] the comma was trailing and is dropped.
  def self.flush_pending_comma(c, out, state)
    return unless state[:pending_comma]
    return if c.match?(/\s/)

    out << ',' unless ['}', ']'].include?(c)
    state[:pending_comma] = nil
  end

  def self.scan_outside_string(c, out, state)
    if c == ','
      state[:pending_comma] = true
    elsif c == '"'
      state[:in_string] = true
      out << c
    else
      out << c
    end
  end

  def self.parse_jsonc(content)
    return {} if content.nil?

    cleaned = content.delete_prefix("\uFEFF")
    return {} if cleaned.strip.empty?

    parsed = JSON.parse(strip_comments(cleaned))
    return parsed if parsed.is_a?(Hash)

    warn ' -- Warning: JSONC config root must be a JSON object; using defaults.'
    {}
  rescue JSON::ParserError => e
    warn " -- Warning: Could not parse JSONC config (#{e.message}); using defaults."
    {}
  rescue StandardError
    {}
  end

  def self.load_global_only_config
    base_cfg = parse_jsonc(DEFAULT_CONFIG_TEMPLATE)
    global_cfg = File.file?(global_config_file) ? parse_jsonc(File.read(global_config_file)) : {}
    deep_merge(base_cfg, global_cfg)
  end

  def self.load_merged_config(dir = '.')
    ensure_global_config_exists!

    merged_global = load_global_only_config
    local_cfg = load_local_config(dir)
    deep_merge(merged_global, LeeniBuildWorkspace.sanitize_local_config(local_cfg, dir))
  end

  def self.load_local_config(dir)
    found = LOCAL_CONFIG_CANDIDATES.map { |c| File.join(dir, c) }.find { |p| File.file?(p) }
    found ? parse_jsonc(File.read(found)) : {}
  end

  def self.deep_merge(hash1, hash2)
    merged = hash1.dup
    hash2.each do |k, v|
      merged[k] = if v.is_a?(Hash) && merged[k].is_a?(Hash)
                    deep_merge(merged[k], v)
                  else
                    v
                  end
    end
    merged
  end

  def self.active_config_info(dir = '.')
    local_found = LOCAL_CONFIG_CANDIDATES.find { |c| File.file?(File.join(dir, c)) }
    local_path = local_found ? File.join(dir, local_found) : nil

    {
      global_file: global_config_file,
      global_exists: File.file?(global_config_file),
      local_file: local_path,
      merged_config: load_merged_config(dir)
    }
  end

  def self.format_active_config(dir = '.', scope: nil)
    info = active_config_info(dir)
    bar = '# ========================================================================='
    if scope == :global
      body = info[:global_exists] ? File.read(info[:global_file]) : JSON.pretty_generate(parse_jsonc(DEFAULT_CONFIG_TEMPLATE))
      return [bar, '# Global leeni Configuration', bar,
              "# Global file: #{info[:global_file]} (#{info[:global_exists] ? 'loaded' : 'not found'})", '', body].join("\n")
    elsif scope == :local
      loc = info[:local_file] ? "#{info[:local_file]} (loaded)" : 'none (no .l.jsonc found)'
      return [bar, '# Local leeni Configuration', bar, "# Local file: #{loc}", '',
              info[:local_file] ? File.read(info[:local_file]) : "{}\n"].join("\n")
    end

    [bar, '# Active leeni Configuration', bar,
     "# Global file: #{info[:global_file]} (#{info[:global_exists] ? 'loaded' : 'not found'})",
     "#  Local file: #{info[:local_file] ? "#{info[:local_file]} (loaded)" : 'none'}",
     "# Build directory: #{LeeniBuildWorkspace.resolve(dir, info[:merged_config]['junk_dir'])}",
     '', JSON.pretty_generate(info[:merged_config])].join("\n")
  end
end
