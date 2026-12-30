# frozen_string_literal: true

require_relative 'color'

class LaTeXIndicator
  @mutex = Mutex.new
  @cv = ConditionVariable.new
  @thr = nil
  @t0 = nil
  @active = false
  @stop_requested = false

  def self.start(label, enabled: true, delay: 0.2)
    return unless enabled

    stop(clear: false, enabled: true)
    already_active = @mutex.synchronize do
      @stop_requested = false
      @t0 ||= Process.clock_gettime(Process::CLOCK_MONOTONIC)
      @active
    end

    safe_print("\r\e[2K#{Rainbow('  ▸ ').cyan}#{label}") if already_active
    @thr = Thread.new { run_spinner(label, already_active, delay) }
  end

  def self.stop(clear: false, enabled: true)
    return unless enabled

    thr = @mutex.synchronize do
      @stop_requested = true
      @cv.broadcast
      t = @thr
      @thr = nil
      t
    end
    thr&.join(0.5)
    return unless clear

    was_active = @mutex.synchronize do
      a = @active
      @active = false
      @t0 = nil
      a
    end
    safe_print("\r\e[2K") if was_active
  end

  def self.run_spinner(label, already_active, delay)
    unless already_active
      return if wait_or_stop(delay)

      @mutex.synchronize { @active = true }
      safe_print("\r\e[2K#{Rainbow('  ▸ ').cyan}#{label}")
    end

    until wait_or_stop(1.0)
      elapsed = @mutex.synchronize { (Process.clock_gettime(Process::CLOCK_MONOTONIC) - @t0).round }
      safe_print("\r\e[2K#{Rainbow('  ▸ ').cyan}#{label} [#{elapsed}s]")
    end
  rescue StandardError
    nil
  end

  def self.wait_or_stop(seconds)
    @mutex.synchronize do
      return true if @stop_requested

      @cv.wait(@mutex, seconds)
      @stop_requested
    end
  end

  def self.safe_print(text)
    print text
    $stdout.flush
  rescue IOError, SystemCallError
    nil
  end

  private_class_method :run_spinner, :wait_or_stop, :safe_print
end
