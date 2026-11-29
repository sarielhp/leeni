# frozen_string_literal: true

require_relative 'test_env'
require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require 'open3'

# --figs-archive-unused: build, then move the files under figs/ the paper did
# not read (keeping the sources of those it did) and the directories left
# empty to archive/figs/.
class TestFigsArchive < Minitest::Test
  BIN = File.expand_path('../leeni', __dir__)
  PAPER = <<~'TEX'
    \documentclass{article}
    \usepackage{graphicx}
    \begin{document}
    \includegraphics[width=1cm]{figs/plot}
    \includegraphics[width=1cm]{figs/sub/used.pdf}
    \includegraphics[width=1cm]{figs/view-2}
    \input{figs/label.tex}
    \end{document}
  TEX
  KEPT = %w[figs/plot.pdf figs/plot.ipe figs/sub/used.pdf figs/sub/used.svg figs/view-2.pdf figs/view.ipe
            figs/label.tex figs/sub/.keep].freeze
  MOVED = %w[figs/unused.pdf figs/unused.ipe figs/gen.rb figs/old/a.pdf figs/sub/deep/x.pdf].freeze

  def test_unused_files_and_emptied_directories_move_to_the_archive
    in_project do |dir|
      output, status = run_archive(dir)
      assert status.success?, output
      KEPT.each { |rel| assert_path_exists File.join(dir, rel), rel }
      MOVED.each do |rel|
        refute_path_exists File.join(dir, rel)
        assert_path_exists File.join(dir, 'archive', rel), rel
      end
      %w[figs/old figs/sub/deep figs/empty].each do |rel|
        refute_path_exists File.join(dir, rel)
        assert File.directory?(File.join(dir, 'archive', rel)), rel
      end
      assert_equal "*.log\n\n# leeni archive (backups, unused figures)\narchive/\n", File.read(File.join(dir, '.gitignore'))

      output, status = run_archive(dir)
      assert status.success?, output
      assert_includes output, 'nothing to archive'
    end
  end

  def test_dry_run_changes_nothing
    in_project do |dir|
      output, status = run_archive(dir, '--dry-run')
      assert status.success?, output
      assert_includes output, ' -- figs/unused.pdf'
      assert_includes output, ' -- figs/old/ (left empty)'
      refute_includes output, 'figs/plot.ipe'
      MOVED.each { |rel| assert_path_exists File.join(dir, rel) }
      refute_path_exists File.join(dir, 'archive')
      assert_equal "*.log\n", File.read(File.join(dir, '.gitignore'))
    end
  end

  # A second unused file of an already archived name keeps both.
  def test_archived_names_are_not_overwritten
    in_project do |dir|
      FileUtils.mkdir_p(File.join(dir, 'archive', 'figs'))
      File.write(File.join(dir, 'archive', 'figs', 'gen.rb'), "old\n")
      output, status = run_archive(dir)
      assert status.success?, output
      assert_equal "old\n", File.read(File.join(dir, 'archive', 'figs', 'gen.rb'))
      assert_equal "new\n", File.read(File.join(dir, 'archive', 'figs', 'gen-2.rb'))
    end
  end

  def test_failed_build_moves_nothing
    in_project do |dir|
      File.write(File.join(dir, 'paper.tex'), "\\documentclass{article}\n\\begin{document}\\undefinedmacro\\end{document}\n")
      output, status = run_archive(dir)
      assert_equal 1, status.exitstatus, output
      MOVED.each { |rel| assert_path_exists File.join(dir, rel) }
      refute_path_exists File.join(dir, 'archive')
    end
  end

  private

  def in_project
    Dir.mktmpdir('figs_archive') do |dir|
      write_project(dir)
      yield dir
    end
  end

  def write_project(dir)
    %w[figs/sub/deep figs/old figs/empty].each { |sub| FileUtils.mkdir_p(File.join(dir, sub)) }
    File.write(File.join(dir, 'paper.tex'), PAPER)
    File.write(File.join(dir, '.gitignore'), "*.log\n")
    pdf = minimal_pdf
    %w[plot sub/used view-2 unused old/a sub/deep/x].each { |stem| File.binwrite(File.join(dir, 'figs', "#{stem}.pdf"), pdf) }
    %w[plot.ipe sub/used.svg view.ipe unused.ipe sub/.keep].each { |rel| File.write(File.join(dir, 'figs', rel), "x\n") }
    File.write(File.join(dir, 'figs', 'gen.rb'), "new\n")
    File.write(File.join(dir, 'figs', 'label.tex'), "label\n")
  end

  def run_archive(dir, *extra)
    Open3.capture2e(BIN, '-e', 'p', '--figs-archive-unused', *extra, 'paper.tex', chdir: dir)
  end

  def minimal_pdf
    @minimal_pdf ||= Dir.mktmpdir('figs_archive_pdf') do |dir|
      File.write(File.join(dir, 'f.tex'), "\\documentclass{article}\\pagestyle{empty}\\begin{document}x\\end{document}\n")
      Open3.capture2e('pdflatex', '-interaction=nonstopmode', 'f.tex', chdir: dir)
      File.binread(File.join(dir, 'f.pdf'))
    end
  end
end
