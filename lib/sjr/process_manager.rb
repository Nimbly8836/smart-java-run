# frozen_string_literal: true

require "fileutils"

module SJR
  class ProcessManager
    class UnsafeProcess < StandardError; end

    attr_reader :log_path

    def initialize(root:, pid_file:, log_file:, jar:, process_helper: DefaultProcessHelper.new,
                   sleep_interval: 0.1, stop_checks: 20)
      @root = root
      @pid_file = File.expand_path(pid_file, root)
      @log_path = File.expand_path(log_file, root)
      @jar = File.expand_path(jar, root)
      @process_helper = process_helper
      @sleep_interval = sleep_interval
      @stop_checks = stop_checks
    end

    def running?
      pid = read_pid
      pid && process_matches?(pid)
    end

    def status
      return :stopped unless File.exist?(@pid_file)

      running? ? :running : :stale
    end

    def start_daemon(command, env: {})
      FileUtils.mkdir_p(File.dirname(@pid_file))
      FileUtils.mkdir_p(File.dirname(@log_path))

      File.open(@log_path, "w") do |log|
        pid = @process_helper.spawn(command, out: log, err: log, chdir: @root, env:)
        File.write(@pid_file, pid.to_s)
        pid
      end
    end

    def stop(force: false)
      pid = read_pid
      return false unless pid

      raise UnsafeProcess, "PID #{pid} does not appear to be #{@jar}" unless process_matches?(pid)

      @process_helper.kill("TERM", pid)
      return stopped(pid) if wait_until_stopped(pid)
      return false unless force

      @process_helper.kill("KILL", pid)
      stopped(pid)
    end

    private

    def read_pid
      return nil unless File.exist?(@pid_file)

      Integer(File.read(@pid_file).strip)
    rescue ArgumentError
      nil
    end

    def process_matches?(pid)
      @process_helper.alive?(pid) && @process_helper.command_line(pid).to_s.include?(@jar)
    end

    def wait_until_stopped(pid)
      @stop_checks.times do
        return true unless @process_helper.alive?(pid)

        sleep @sleep_interval
      end
      false
    end

    def stopped(pid)
      FileUtils.rm_f(@pid_file)
      !@process_helper.alive?(pid)
    end

    class DefaultProcessHelper
      def alive?(pid)
        Process.kill(0, pid)
        true
      rescue Errno::ESRCH
        false
      rescue Errno::EPERM
        true
      end

      def command_line(pid)
        if File.readable?("/proc/#{pid}/cmdline")
          File.read("/proc/#{pid}/cmdline").tr("\0", " ")
        else
          `ps -p #{pid} -o command=`.strip
        end
      end

      def spawn(command, out:, err:, chdir:, env: {})
        Process.spawn(env, *command, out:, err:, chdir:, pgroup: true)
      end

      def kill(signal, pid)
        Process.kill(signal, pid)
      end
    end
  end
end
