# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'rbconfig'

module SJR
  class WatchManager
    class AlreadyRunning < StandardError; end
    class UnsafeProcess < StandardError; end

    attr_reader :log_path

    def initialize(root:, pid_file:, log_file:, process_helper: DefaultProcessHelper.new,
                   sleep_interval: 0.1, stop_checks: nil)
      @root = root
      @pid_file = File.expand_path(pid_file, root)
      @log_path = File.expand_path(log_file, root)
      @metadata_file = "#{@pid_file}.meta"
      @process_helper = process_helper
      @identity = SJR::ProcessIdentity.new(process_helper:)
      @shutdown = SJR::ProcessShutdown.new(process_helper:, sleep_interval:, stop_checks:)
    end

    def running?
      status == :running
    end

    def status
      managed_status.first
    end

    def status_details
      state, pid = managed_status
      { status: state, pid: }
    end

    def start_daemon(command, paths:, interval:, debounce:, env: {}, backend: 'sjr_polling')
      current_status = status
      raise AlreadyRunning, 'Watcher already running' if current_status == :running
      raise UnsafeProcess, 'Cannot verify managed watcher identity' if current_status == :unknown

      clear_state_files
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

    def stop(force: false)
      pid = read_pid
      unless pid && verify_for_stop(pid)
        clear_state_files
        return false
      end

      @shutdown.call(pid, force:, name: 'Watcher') { verify_for_stop(pid) }
      clear_state_files
      true
    end

    private

    def managed_status
      return [:stopped, nil] unless File.exist?(@pid_file)

      pid = read_pid
      return [:stale, nil] unless pid
      return [:stale, nil] unless @process_helper.alive?(pid)
      return [:unknown, nil] if metadata_file_present? && !identity_matches?(pid)

      process_matches?(pid) ? [:running, pid] : [:stale, nil]
    rescue StandardError
      [:unknown, nil]
    end

    def verify_for_stop(pid)
      return false unless @process_helper.alive?(pid)

      if metadata_file_present? && !identity_matches?(pid)
        raise UnsafeProcess, "Cannot verify watcher identity for PID #{pid}"
      end
      return true if process_matches?(pid)

      return false unless @process_helper.alive?(pid)

      raise UnsafeProcess, "PID #{pid} does not appear to be a managed watcher"
    end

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
      text = File.read(@pid_file).strip
      return nil unless text.match?(/\A[0-9]+\z/)

      pid = Integer(text, 10)
      pid if pid.positive?
    rescue ArgumentError, Errno::ENOENT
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

    DefaultProcessHelper = SJR::ProcessManager::DefaultProcessHelper
  end
end
