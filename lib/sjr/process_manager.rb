# frozen_string_literal: true

require 'fileutils'
require 'json'

module SJR
  class ProcessManager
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
      { status: state, pid:, listening_ports: pid ? SJR::ListeningPorts.call(pid) : [] }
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

      unless verify_for_stop(pid)
        clear_state_files
        return false
      end

      @shutdown.call(pid, force:, name: 'App') { verify_for_stop(pid) }
      clear_state_files
      true
    end

    private

    def managed_status
      pid = read_pid
      return [File.exist?(@pid_file) ? :stale : :stopped, nil] unless pid

      state, = process_state(pid)
      case state
      when :matching then [:running, pid]
      when :unverifiable then [:unknown, nil]
      else [:stale, nil]
      end
    end

    def verify_for_stop(pid)
      state, expected_jar = process_state(pid)
      case state
      when :dead then false
      when :matching then true
      when :mismatched then raise UnsafeProcess, "PID #{pid} does not appear to be #{expected_jar}"
      else raise UnsafeProcess, "Cannot verify managed process identity for PID #{pid}"
      end
    end

    def read_pid
      text = File.read(@pid_file).strip
      return nil unless text.match?(/\A[0-9]+\z/)

      pid = Integer(text, 10)
      pid.positive? ? pid : nil
    rescue ArgumentError, Errno::ENOENT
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

    def clear_state_files
      FileUtils.rm_f(@pid_file)
      FileUtils.rm_f(@jar_file)
      FileUtils.rm_f(@metadata_file)
    end

    class DefaultProcessHelper
      def alive?(pid)
        Process.kill(0, pid)
        state = proc_stat(pid)&.first || ps(pid, 'stat')
        !state.start_with?('Z')
      rescue Errno::ESRCH
        false
      rescue Errno::EPERM
        true
      end

      def start_token(pid)
        proc_stat(pid)&.fetch(19) || ps(pid, 'lstart')
      end

      def command_line(pid)
        if File.readable?("/proc/#{pid}/cmdline")
          File.read("/proc/#{pid}/cmdline").tr("\0", ' ')
        else
          ps(pid, 'command')
        end
      end

      def spawn(command, out:, err:, chdir:, env: {})
        executable, *args = command
        pid = Process.spawn(env, [executable, executable], *args, out:, err:, chdir:, pgroup: true)
        Process.detach(pid)
        pid
      end

      def kill(signal, pid)
        Process.kill(signal, pid)
      end

      private

      def proc_stat(pid)
        stat = File.read("/proc/#{pid}/stat")
        stat[stat.rindex(')') + 2..].split
      rescue Errno::ENOENT, Errno::EACCES
        nil
      end

      def ps(pid, field)
        IO.popen(['ps', '-ww', '-p', pid.to_s, '-o', "#{field}="], err: File::NULL, &:read).strip
      end
    end
  end
end
