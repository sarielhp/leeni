# frozen_string_literal: true

# ==============================================================================
# lib/leeni/diagnostic_engine.rb
#
# Composed diagnostic collaborator for LatexBuilder and standalone callers.
# Holds the explicit BuildContext struct and diagnostic-only caches so
# LatexBuilder no longer mixes in the 13 LaTeXDiagnostics modules directly.
# ==============================================================================

require_relative 'diagnostics'

class LeeniDiagnosticEngine
  include LaTeXDiagnostics

  BuildContext = Struct.new(
    :filename, :bfilename, :junk_dir, :options, :pdferr, :biberr,
    :orig_stdout, :pass_started_at, :host,
    keyword_init: true
  )

  attr_reader :context, :filename, :bfilename, :junk_dir, :options,
              :pdferr, :biberr, :orig_stdout, :host
  attr_accessor :pass_started_at

  def self.for_builder(builder)
    new(context_for_builder(builder))
  end

  def self.context_for_builder(builder)
    BuildContext.new(
      filename: builder.filename,
      bfilename: builder.bfilename,
      junk_dir: builder.junk_dir,
      options: builder.options,
      pdferr: builder.pdferr,
      biberr: builder.biberr,
      orig_stdout: builder.orig_stdout,
      pass_started_at: builder.pass_started_at,
      host: builder
    )
  end

  def initialize(context_or_filename = nil, **attrs)
    ctx = if context_or_filename.is_a?(BuildContext)
            context_or_filename
          else
            build_context_from_args(context_or_filename, attrs)
          end
    apply_context!(ctx)
    @explained_categories = {}
  end

  def sync_from_builder!(builder)
    apply_context!(self.class.context_for_builder(builder))
    self
  end

  private

  def build_context_from_args(filename, attrs)
    file = filename || attrs[:filename]
    base = attrs[:bfilename] || (file ? File.basename(file, '.*') : nil)
    junk = attrs[:junk_dir] || 'junk'
    BuildContext.new(
      filename: file,
      bfilename: base,
      junk_dir: junk,
      options: (attrs[:options] || {}).dup,
      pdferr: attrs[:pdferr] || File.join(junk, "err_#{attrs[:engine] || 'xelatex'}"),
      biberr: attrs[:biberr] || File.join(junk, 'err_bib'),
      orig_stdout: attrs[:orig_stdout] || $stdout,
      pass_started_at: attrs[:pass_started_at],
      host: attrs[:host]
    )
  end

  def apply_context!(ctx)
    @context = ctx
    @filename = ctx.filename
    @bfilename = ctx.bfilename
    @junk_dir = ctx.junk_dir
    @options = ctx.options
    @pdferr = ctx.pdferr
    @biberr = ctx.biberr
    @orig_stdout = ctx.orig_stdout
    @pass_started_at = ctx.pass_started_at
    @host = ctx.host
  end
end
