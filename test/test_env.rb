# frozen_string_literal: true

# Load first in every test file, before minitest (whose at_exit runs the
# tests). tools/test already points TMPDIR and XDG_CACHE_HOME into
# <tmpdir>/<user>/leeni/test-run/ and sets LEENI_TEST_ENV; a test file run on
# its own (ruby test/test_x.rb) gets the same here, so no test writes to the
# system temporary directory or to the user's real cache.
unless ENV['LEENI_TEST_ENV']
  require 'fileutils'
  require_relative '../lib/leeni/tmp_space'

  # biber (a PAR-packed Perl program) unpacks itself, about 100 s on a slow
  # Windows machine, into a cache under the temporary directory. With a fresh
  # TMPDIR per run every biber call would unpack again: give it one cache.
  ENV['PAR_GLOBAL_TMPDIR'] ||= LeeniTmp.dir('biber-par') if Gem.win_platform?

  leeni_test_run = LeeniTmp.mktmpdir('test-run')
  ENV['TMPDIR'] = File.join(leeni_test_run, 'tmp')
  ENV['XDG_CACHE_HOME'] = File.join(leeni_test_run, 'cache')
  ENV['LEENI_TEST_ENV'] = '1'
  FileUtils.mkdir_p([ENV.fetch('TMPDIR'), ENV.fetch('XDG_CACHE_HOME')], mode: 0o700)
  at_exit { FileUtils.rm_rf(leeni_test_run) }
end

require 'etc'

# Timing-sensitive tests (short timeouts, elapsed-time bounds, sleeps that a
# background thread must outlast) stretch their waits by this factor: the
# one-minute load average per CPU, at least 1 and at most 10. On a quiet
# machine the tests stay as strict as written; on a loaded one a child that
# merely starts slowly no longer fails them.
module LeeniTestLoad
  module_function

  def factor
    load1 = File.read('/proc/loadavg').split.first.to_f
    (load1 / Etc.nprocessors).clamp(1.0, 10.0)
  rescue SystemCallError
    1.0
  end

  def scale(seconds, factor = self.factor)
    (seconds * factor).round(3)
  end
end

# A TeX search path (TEXINPUTS, BIBINPUTS, ...) from its entries: TeX splits it
# at File::PATH_SEPARATOR, ':' on POSIX and ';' on Windows. An empty last
# entry (a trailing separator) adds the default path.
module LeeniTestPaths
  def self.join(*entries) = entries.join(File::PATH_SEPARATOR)
end

# A diagnostic that points into a file the TeX pass never read (not in its
# .fls) raises in tests instead of being shown without a location.
ENV['LEENI_STRICT_SOURCES'] ||= '1'

# Windows cannot start a script through its shebang line, and the tests run
# leeni and tools/* directly (Open3.capture2e(BIN, ...)). There, a command
# whose program is a Ruby script runs under this Ruby instead.
if Gem.win_platform?
  require 'rbconfig'

  module LeeniWindowsScripts
    module_function

    def ruby_script?(path)
      File.file?(path) && File.extname(path).empty? && File.open(path, 'rb') { |f| f.read(64).to_s }.match?(/\A#!.*\bruby\b/)
    rescue SystemCallError
      false
    end

    # [env,] prog, args..., [opts] with prog a Ruby script -> [env,] ruby, prog, args..., [opts]
    def rewrite(args)
      i = args.first.is_a?(Hash) ? 1 : 0
      prog = args[i]
      prog = prog.first if prog.is_a?(Array)
      return args unless prog.is_a?(String) && args.length > i && ruby_script?(prog)

      [*args[0...i], RbConfig.ruby, prog, *args[(i + 1)..]]
    end
  end

  module LeeniWindowsSpawn
    def spawn(*args) = super(*LeeniWindowsScripts.rewrite(args))
    def system(*args) = super(*LeeniWindowsScripts.rewrite(args))
  end
  Kernel.prepend(LeeniWindowsSpawn)
  Process.singleton_class.prepend(LeeniWindowsSpawn)
  Kernel.singleton_class.prepend(LeeniWindowsSpawn)

  # Fixtures are written as on Linux: File.write in text mode would turn each
  # "\n" into "\r\n". leeni itself writes in binary mode (File.binwrite).
  # Defined on File itself (not prepended) so that File.stub(:write) still wins.
  class << File
    alias leeni_text_write write

    def write(path, data, *rest, **opts)
      return leeni_text_write(path, data, *rest, **opts) unless rest.empty? && (opts.keys - [:mode]).empty?

      File.open(path, "#{opts.fetch(:mode, 'w').delete('bt')}b") { |file| file.write(data) }
    end
  end
end

require 'fileutils'
if defined?(FileUtils::Entry_)
  module LeeniTestEintrEntries
    def entries
      attempts = 0
      begin
        super
      rescue Errno::EINTR
        attempts += 1
        retry if attempts < 4
        raise
      end
    end
  end
  FileUtils::Entry_.prepend(LeeniTestEintrEntries)
end
