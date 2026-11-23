# frozen_string_literal: true

module SJR
  class ProcessShutdown
    DEFAULT_TIMEOUT = 10.0
    FORCE_TIMEOUT = 2.0

    class TimedOut < StandardError; end

    def initialize(process_helper:, sleep_interval:, stop_checks: nil)
      @process_helper = process_helper
      @sleep_interval = sleep_interval
      @stop_checks = stop_checks
    end

    def call(pid, force:, name:)
      return if signal_and_wait('TERM', pid, DEFAULT_TIMEOUT)

      unless force
        raise TimedOut, "#{name} (PID #{pid}) is still running; stop timed out (use sjr stop --force)"
      end

      # The PID may have been reused while waiting for TERM. Verify it again before KILL.
      return unless yield
      return if signal_and_wait('KILL', pid, FORCE_TIMEOUT)

      raise TimedOut, "#{name} (PID #{pid}) is still running after KILL; stop timed out"
    end

    private

    def signal_and_wait(signal, pid, timeout)
      @process_helper.kill(signal, pid)
      checks = @stop_checks || (@sleep_interval.positive? ? (timeout / @sleep_interval).ceil : 1)
      checks.times do
        return true unless @process_helper.alive?(pid)

        sleep @sleep_interval
      end
      !@process_helper.alive?(pid)
    rescue Errno::ESRCH
      true
    end
  end
end
