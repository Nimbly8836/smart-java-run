# frozen_string_literal: true

require 'fileutils'
require 'json'

module SJR
  class ProcessManager
    DEFAULT_STOP_TIMEOUT = 10.0

    class UnsafeProcess < StandardError; end
    class AlreadyRunning < StandardError; end

    attr_reader :log_path

    def initialize(root:, pid_file:, log_file:, jar:, process_helper: DefaultProcessHelper.new,
                   sleep_interval: 0.1, stop_checks: nil)
      @root = root
      @pid_file = File.expand_path(pid_file, root)
      @log_path = File.expand_path(log_file, root)
      @jar = jar && File.expand_path(jar, root)
      @jar_file = "#{@pid_file}.jar"
      @metadata_file = "#{@pid_file}.meta"
      @process_helper = process_helper
      @identity = SJR::ProcessIdentity.new(process_helper:)
      @sleep_interval = sleep_interval
      @stop_checks = stop_checks || default_stop_checks(sleep_interval)
    end

    def running?
      status == :running
    end

    def status
      return :stopped unless File.exist?(@pid_file)

      pid = read_pid
      return :stale unless pid

      state, = process_state(pid)
      case state
      when :matching then :running
      when :unverifiable then :unknown
      else :stale
      end
    end

    def start_daemon(command, env: {})
      current_status = status
      raise AlreadyRunning, 'Process already running' if current_status == :running
      raise UnsafeProcess, 'Cannot verify managed process identity' if current_status == :unknown

      clear_state_files if current_status == :stale
      FileUtils.mkdir_p(File.dirname(@pid_file))
      FileUtils.mkdir_p(File.dirname(@log_path))

      File.open(@log_path, 'w') do |log|
        new_managed_jar = jar_from_command(command) || @jar
        FileUtils.rm_f(@jar_file)
        File.write(@jar_file, new_managed_jar) if new_managed_jar
        pid = @process_helper.spawn(command, out: log, err: log, chdir: @root, env:)
        begin
          write_metadata(pid, new_managed_jar)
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
      unless pid
        clear_state_files
        return false
      end

      state, expected_jar = process_state(pid)
      if state == :dead
        clear_state_files
        return false
      end
      raise UnsafeProcess, "Cannot verify managed process identity for PID #{pid}" if state == :unverifiable
      raise UnsafeProcess, "PID #{pid} does not appear to be #{expected_jar}" if state == :mismatched

      @process_helper.kill('TERM', pid)
      return stopped(pid) if wait_until_stopped(pid)
      return false unless force

      @process_helper.kill('KILL', pid)
      stopped(pid)
    end

    private

    def read_pid
      return nil unless File.exist?(@pid_file)

      text = File.read(@pid_file).strip
      return nil unless text.match?(/\A[0-9]+\z/)

      pid = Integer(text, 10)
      pid.positive? ? pid : nil
    rescue ArgumentError
      nil
    end

    def process_state(pid)
      return [:dead, nil] unless @process_helper.alive?(pid)

      expected_jar = managed_jar
      return [:unverifiable, nil] unless expected_jar

      metadata = read_metadata
      if metadata
        identity_state = @identity.verify(metadata, pid)
        return [identity_state, expected_jar] unless identity_state == :matching
      elsif @identity.available? && metadata_file_present?
        return [:unverifiable, expected_jar]
      end

      command_line = @process_helper.command_line(pid).to_s
      return [:unverifiable, expected_jar] if command_line.empty?

      state = command_line.include?(expected_jar) ? :matching : :mismatched
      [state, expected_jar]
    rescue StandardError
      [:unverifiable, nil]
    end

    def managed_jar
      read_jar_file || @jar
    end

    def read_jar_file
      return nil unless File.exist?(@jar_file)

      jar = File.read(@jar_file).strip
      jar.empty? ? nil : jar
    end

    def write_metadata(pid, jar)
      metadata = @identity.metadata(pid:, jar:)
      return unless metadata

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

    def jar_from_command(command)
      jar_index = command.index('-jar')
      return nil unless jar_index && command[jar_index + 1]

      File.expand_path(command[jar_index + 1], @root)
    end

    def default_stop_checks(sleep_interval)
      return 1 if sleep_interval <= 0

      (DEFAULT_STOP_TIMEOUT / sleep_interval).ceil
    end

    def wait_until_stopped(pid)
      @stop_checks.times do
        return true unless @process_helper.alive?(pid)

        sleep @sleep_interval
      end
      false
    end

    def stopped(pid)
      clear_state_files
      !@process_helper.alive?(pid)
    end

    def clear_state_files
      FileUtils.rm_f(@pid_file)
      FileUtils.rm_f(@jar_file)
      FileUtils.rm_f(@metadata_file)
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

      def spawn(command, out:, err:, chdir:, env: {})
        Process.spawn(env, *command, out:, err:, chdir:, pgroup: true)
      end

      def kill(signal, pid)
        Process.kill(signal, pid)
      end
    end
  end
end
