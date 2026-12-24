# frozen_string_literal: true

# ==============================================================================
# lib/leeni/cli_options.rb
#
# OptionParser registration driven by LeeniOptionSpecs.
# ==============================================================================

require 'optparse'
require_relative 'option_specs'

module LatexCLI
  def self.add_compilation_options_pass(opts, options) = add_option_group(opts, options, :pass)
  def self.add_compilation_options_target(opts, options) = add_option_group(opts, options, :target)
  def self.add_compilation_options_diag(opts, options) = add_option_group(opts, options, :diag)
  def self.add_compilation_options_bundle(opts, options) = add_option_group(opts, options, :bundle)
  def self.add_compilation_options_env(opts, options) = add_option_group(opts, options, :env)
  def self.add_arxiv_options(opts, options) = add_option_group(opts, options, :arxiv)
  def self.add_general_options(opts, options) = add_option_group(opts, options, :general)

  def self.add_option_group(opts, options, group)
    title = LeeniOptionSpecs::GROUPS.assoc(group)&.last
    if title
      opts.separator ''
      opts.separator title
    end
    LeeniOptionSpecs.by_group(group).each { |spec| register_option_spec(opts, options, spec) }
  end

  def self.register_option_spec(opts, options, spec)
    desc = spec.desc.respond_to?(:call) ? spec.desc.call : spec.desc
    if spec.custom_switch
      sw = OptionParser::Switch::NoArgument.new(nil, proc { options[spec.key] = true }, [spec.short], [spec.long], nil, [desc])
      opts.top.append(sw, [], [spec.long.delete_prefix('--')])
      return
    end

    args = build_optparse_args(spec, desc)
    opts.on(*args) { |val| apply_option_spec(options, spec, val) }
  end

  def self.build_optparse_args(spec, desc)
    args = []
    args << spec.short if spec.short
    args << (spec.arg ? "#{spec.long} #{spec.arg}" : spec.long)
    args << spec.type if spec.type
    args << spec.allowed if spec.allowed
    args << desc
    args
  end

  def self.apply_option_spec(options, spec, val)
    return spec.apply.call(options, val) if spec.apply

    options[spec.key] = spec.value.nil? ? val : spec.value
    options[spec.explicit] = true if spec.explicit && spec.explicit != spec.key
  end
end
