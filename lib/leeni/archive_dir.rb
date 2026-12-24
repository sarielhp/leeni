# frozen_string_literal: true

# ==============================================================================
# lib/leeni/archive_dir.rb
#
# The project's archive/ directory, where -I keeps its backups and
# --figs-archive-unused moves unused figures. It never goes into git: a
# project .gitignore that does not already ignore archive/ gets a line for
# the whole directory. A project without a .gitignore is left alone.
# ==============================================================================

require 'open3'
require_relative 'platform'

module LeeniArchiveDir
  DIR = 'archive'
  IGNORE_LINE = "#{DIR}/".freeze
  # .gitignore lines (leading and trailing / dropped) that already keep the
  # whole archive/ directory out of git.
  IGNORE_COVERS = %w[archive archive/* **/archive].freeze

  # Runs in the project directory.
  def self.keep_out_of_git
    return unless File.file?('.gitignore')

    if File.symlink?('.gitignore')
      warn Rainbow('[WARN] .gitignore is a symbolic link; refusing to modify it.').yellow
      return
    end
    return if ignored?

    content = LaTeXUtils.safe_read('.gitignore')
    separator = content.empty? || content.end_with?("\n") ? '' : "\n"
    LeeniPlatform.atomic_write('.gitignore', "#{content}#{separator}\n# leeni archive (backups, unused figures)\n#{IGNORE_LINE}\n")
    puts " -- Added #{IGNORE_LINE} to .gitignore"
  rescue SystemCallError => e
    warn Rainbow("[WARN] Could not add #{IGNORE_LINE} to .gitignore: #{e.message}").yellow
  end

  def self.ignored?
    lines = LaTeXUtils.safe_read('.gitignore').lines.map { |line| line.strip.delete_prefix('/').delete_suffix('/') }
    return true if lines.any? { |l| IGNORE_COVERS.include?(l) }

    _, status = Open3.capture2e('git', 'check-ignore', '-q', IGNORE_LINE)
    status.success?
  rescue SystemCallError
    false
  end
end
