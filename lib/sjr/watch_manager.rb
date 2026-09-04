# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'rbconfig'

module SJR
  class WatchManager
    class AlreadyRunning < StandardError; end
    class UnsafeProcess < StandardError; end

    attr_reader :log_path

    def initialize(root:, pid_file:, log_file:, process_helper: DefaultProcessHelper.new)
      @root = root
      @pid_file = File.expand_path(pid_file, root)
      @log_path = File.expand_path(log_file, root)
      @metadata_file = "#{@pid_file}.meta"
      @process_helper = process_helper
      @identity = SJR::ProcessIdentity.new(process_helper:)
    end

    def running?
      pid = read_pid
      return false unless pid && @process_helper.alive?(pid)
      return false if metadata_file_present? && !identity_matches?(pid)

      process_matches?(pid)
    end

    def status
      return :stopped unless File.exist?(@pid_file)

      pid = read_pid
      return :stale unless pid
      return :stale unless @process_helper.alive?(pid)
      return :unknown if metadata_file_present? && !identity_matches?(pid)

      process_matches?(pid) ? :running : :stale
    rescue StandardError
      :unknown
    end

    def start_daemon(command, paths:, interval:, debounce:, env: {}, backend: 'sjr_polling')
      current_status = status
      raise AlreadyRunning, 'Watcher already running' if current_status == :running
      raise UnsafeProcess, 'Cannot verify managed watcher identity' if current_status == :unknown

      FileUtils.rm_f(@pid_file) if current_status == :stale
      FileUtils.mkdir_p(File.dirname(@pid_file))
      FileUtils.mkdir_p(File.dirname(@log_path))

      File.open(@log_path, 'w') do |log|
        process_command = backend == 'gradle_continuous' ? command : watcher_command(command, paths, interval, debounce)
        pid = @process_helper.spawn(
          process_command,
          out: log,
          err: log,
          chdir: @root,
          env:
        )
        begin
          write_metadata(pid, process_command, backend)
          File.write(@pid_file, pid.to_s)
        rescue StandardError
          begin
            @process_helper.kill('TERM', pid)
          rescue StandardError
            nil
          end
          clear_state_files
          raise
        end
        pid
      end
    end

    def stop
      pid = read_pid
      unless pid
        clear_state_files
        return false
      end
      unless @process_helper.alive?(pid)
        clear_state_files
        return false
      end
      raise UnsafeProcess, "Cannot verify watcher identity for PID #{pid}" if status == :unknown
      raise UnsafeProcess, "PID #{pid} does not appear to be a managed watcher" unless process_matches?(pid)

      @process_helper.kill('TERM', pid)
      clear_state_files
      true
    end

    private

    def watcher_command(command, paths, interval, debounce)
      [
        RbConfig.ruby,
        File.expand_path('../../bin/sjr', __dir__),
        'watcher',
        '--command',
        command.join('\\u0000'),
        '--paths',
        paths.join('\\u0000'),
        '--interval',
        interval.to_s,
        '--debounce',
        debounce.to_s
      ]
    end

    def read_pid
      return nil unless File.exist?(@pid_file)

      Integer(File.read(@pid_file).strip)
    rescue ArgumentError
      nil
    end

    def process_matches?(pid)
      return false unless @process_helper.alive?(pid)

      metadata = read_metadata
      recorded_command = metadata && metadata['command'].to_s
      expected = recorded_command.nil? || recorded_command.empty? ? watcher_script : recorded_command
      @process_helper.command_line(pid).to_s.include?(expected)
    end

    def identity_matches?(pid)
      metadata = read_metadata
      metadata && @identity.verify(metadata, pid) == :matching
    end

    def write_metadata(pid, command, backend)
      metadata = @identity.metadata(pid:, jar: command.join('\u0000'))
      return unless metadata

      metadata['command'] = command.join(' ')
      metadata['backend'] = backend
      File.write(@metadata_file, JSON.generate(metadata))
    end

    def read_metadata
      return nil unless metadata_file_present?

      data = JSON.parse(File.read(@metadata_file))
      data if data.is_a?(Hash) && data['version'].to_i == 1
    rescue JSON::ParserError, SystemCallError
      nil
    end

    def metadata_file_present?
      File.exist?(@metadata_file)
    end

    def clear_state_files
      FileUtils.rm_f(@pid_file)
      FileUtils.rm_f(@metadata_file)
      true
    end

    def watcher_script
      @watcher_script ||= File.expand_path('../../bin/sjr', __dir__)
    end

    class DefaultProcessHelper
      def spawn(command, out:, err:, chdir:, env: {})
        Process.spawn(env, *command, out:, err:, chdir:, pgroup: true)
      end

      def kill(signal, pid)
        Process.kill(signal, pid)
      rescue Errno::ESRCH
        nil
      end

      def alive?(pid)
        Process.kill(0, pid)
        true
      rescue Errno::ESRCH
        false
      rescue Errno::EPERM
        true
      end

      def start_token(pid)
        if File.readable?("/proc/#{pid}/stat")
          stat = File.read("/proc/#{pid}/stat")
          stat[stat.rindex(')') + 2..].to_s.split.fetch(19)
        else
          `ps -p #{pid} -o lstart=`.strip
        end
      end

      def command_line(pid)
        if File.readable?("/proc/#{pid}/cmdline")
          File.read("/proc/#{pid}/cmdline").tr("\0", ' ')
        else
          `ps -p #{pid} -o command=`.strip
        end
      end
    end
  end
end
