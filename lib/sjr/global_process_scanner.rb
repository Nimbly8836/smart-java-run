# frozen_string_literal: true

module SJR
  class GlobalProcessScanner
    def initialize(process_enumerator: DefaultProcessEnumerator.new,
                   project_finder: SJR::Project.method(:find), config_loader: SJR::Config.method(:load),
                   jar_finder: SJR::Detectors.method(:find_jar),
                   process_manager_factory: SJR::ProcessManager.method(:new),
                   watch_manager_factory: SJR::WatchManager.method(:new))
      @process_enumerator = process_enumerator
      @project_finder = project_finder
      @config_loader = config_loader
      @jar_finder = jar_finder
      @process_manager_factory = process_manager_factory
      @watch_manager_factory = watch_manager_factory
    end

    def call
      projects = processes.filter_map do |process|
        root = process[:cwd]
        project = root && @project_finder.call(root)
        project && [project.root, project]
      end.to_h

      projects.values.flat_map { |project| running_entries(project) }.sort_by { |entry| [entry[:root], entry[:type]] }
    end

    class DefaultProcessEnumerator
      def call
        IO.popen(['ps', '-axo', 'pid=,command='], err: File::NULL, &:read).lines.filter_map do |line|
          match = line.match(/\A\s*(\d+)\s+(.+?)\s*\z/)
          next unless match

          { pid: match[1].to_i, command: match[2] }
        end
      rescue SystemCallError
        []
      end

      def cwd(pid)
        proc_cwd = "/proc/#{pid}/cwd"
        return File.realpath(proc_cwd) if File.exist?(proc_cwd)

        output = IO.popen(['lsof', '-a', '-p', pid.to_s, '-d', 'cwd', '-Fn'], err: File::NULL, &:read)
        path = output.lines.map(&:chomp).find { |line| line.start_with?('n') }&.delete_prefix('n')
        path && File.realpath(path)
      rescue SystemCallError
        nil
      end
    end

    private

    def processes
      @processes ||= @process_enumerator.call.select do |process|
        candidate_process?(process[:command])
      end.filter_map do |process|
        cwd = @process_enumerator.cwd(process[:pid])
        process.merge(cwd:)
      rescue SystemCallError
        nil
      end
    end

    def candidate_process?(command)
      text = command.to_s
      text.include?('-jar') || text.include?(' watcher') || text.include?('--continuous')
    end

    def running_entries(project)
      config = @config_loader.call(project.config_path)
      entries = []
      app_manager = @process_manager_factory.call(
        root: project.root,
        pid_file: config.pid_file,
        log_file: config.log_file,
        jar: @jar_finder.call(root: project.root, explicit_jar: nil, config_jar: config.jar)
      )
      app_details = status_details_for(app_manager, include_ports: true)
      entries << entry(project, config.app_name, 'app', app_manager, details: app_details) if app_details[:status] == :running

      watch_manager = @watch_manager_factory.call(
        root: project.root,
        pid_file: config.watch_pid_file,
        log_file: config.watch_log_file
      )
      watch_details = status_details_for(watch_manager, include_ports: false)
      entries << entry(project, config.app_name, 'watch', watch_manager, details: watch_details) if watch_details[:status] == :running
      entries
    rescue StandardError
      []
    end

    def status_details_for(manager, include_ports:)
      if manager.respond_to?(:status_details)
        details = manager.status_details
        {
          status: details[:status],
          pid: details[:pid] || read_pid(manager),
          listening_ports: include_ports ? details[:listening_ports] : []
        }
      else
        {
          status: manager.status,
          pid: read_pid(manager),
          listening_ports: []
        }
      end
    end

    def entry(project, name, type, manager, details:)
      {
        pid: details[:pid],
        type:,
        name:,
        status: details[:status],
        root: project.root,
        jar: type == 'app' ? read_jar(manager) : nil,
        listening_ports: type == 'app' ? details[:listening_ports] : []
      }
    end

    def read_jar(manager)
      jar_file = manager.instance_variable_get(:@jar_file)
      jar = jar_file && File.read(jar_file).strip
      jar unless jar.to_s.empty?
    rescue SystemCallError
      nil
    end

    def read_pid(manager)
      pid_file = manager.instance_variable_get(:@pid_file)
      Integer(File.read(pid_file).strip, 10)
    rescue ArgumentError, SystemCallError
      nil
    end
  end
end
