# frozen_string_literal: true

require "fileutils"
require "rbconfig"

module SJR
  class WatchManager
    attr_reader :log_path

    def initialize(root:, pid_file:, log_file:, process_helper: DefaultProcessHelper.new)
      @root = root
      @pid_file = File.expand_path(pid_file, root)
      @log_path = File.expand_path(log_file, root)
      @process_helper = process_helper
    end

    def start_daemon(command, paths:, interval:)
      FileUtils.mkdir_p(File.dirname(@pid_file))
      FileUtils.mkdir_p(File.dirname(@log_path))

      File.open(@log_path, "w") do |log|
        pid = @process_helper.spawn(watcher_command(command, paths, interval), out: log, err: log, chdir: @root)
        File.write(@pid_file, pid.to_s)
        pid
      end
    end

    def stop
      pid = read_pid
      return false unless pid

      @process_helper.kill("TERM", pid)
      FileUtils.rm_f(@pid_file)
      true
    end

    private

    def watcher_command(command, paths, interval)
      [
        RbConfig.ruby,
        File.expand_path("../../bin/sjr", __dir__),
        "watcher",
        "--command",
        command.join("\\u0000"),
        "--paths",
        paths.join("\\u0000"),
        "--interval",
        interval.to_s
      ]
    end

    def read_pid
      return nil unless File.exist?(@pid_file)

      Integer(File.read(@pid_file).strip)
    rescue ArgumentError
      nil
    end

    class DefaultProcessHelper
      def spawn(command, out:, err:, chdir:)
        Process.spawn(*command, out:, err:, chdir:, pgroup: true)
      end

      def kill(signal, pid)
        Process.kill(signal, pid)
      rescue Errno::ESRCH
        nil
      end
    end
  end
end
