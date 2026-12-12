# frozen_string_literal: true

module SJR
  module Services
    class ListService
      include RuntimeHelpers

      def initialize(project_root: nil, global: false, running_only: false, prune: false,
                     dependencies: SJR::Runtime.new, registry: nil)
        @project_root = project_root ? File.expand_path(project_root) : nil
        @global = global == true
        @running_only = running_only == true
        @prune = prune == true
        @dependencies = dependencies
        @registry = registry
      end

      def call
        pruned_roots = @prune ? prune_registry : []
        warnings = []
        items = @global ? collect_global_items(warnings) : collect_directory_items(warnings)
        items = items.select { |item| running_item?(item) } if @running_only
        items = items.sort_by { |item| item[:root] }

        SJR::ServiceResponse.ok(
          action: 'list',
          project_root: scope_root,
          data: {
            scope: @global ? 'global' : 'directory',
            projects: items,
            summary: {
              total: items.length,
              running: items.count { |item| item[:status] == 'running' },
              stopped: items.count { |item| item[:status] != 'running' },
              watching: items.count { |item| item[:watch_status] == 'running' }
            },
            pruned: pruned_roots
          },
          warnings:
        )
      rescue StandardError => e
        SJR::ServiceResponse.error(
          action: 'list',
          project_root: scope_root,
          code: 'VALIDATION_ERROR',
          message: e.message
        )
      end

      private

      def scope_root
        @project_root || File.expand_path(Dir.pwd)
      end

      def collect_directory_items(warnings)
        projects = @dependencies.find_projects(scope_root)
        projects.filter_map do |project|
          item = inspect_project(project)
          register_project(project.root, name: item[:name])
          item
        rescue StandardError => e
          warnings << "Unable to list #{project.root}: #{e.message}"
          nil
        end
      end

      def collect_global_items(warnings)
        running_by_root = group_running_processes
        candidates = {}

        registry_entries.each do |entry|
          root = entry[:root]
          next unless File.directory?(root)

          project = resolve_registered_project(root)
          next unless project

          candidates[canonical_path(root)] = project
        end

        synthetic_items = []
        running_by_root.each do |canonical, entries|
          next if candidates.key?(canonical)

          root = entries.first[:root]
          if File.directory?(root)
            candidates[canonical] = resolve_running_project(root)
          else
            synthetic_items << item_from_process_entries(entries)
          end
        end

        inspected_items = candidates.filter_map do |canonical, project|
          process_entries = running_by_root[canonical] || []
          item = inspect_project(project, process_entries:)
          register_project(project.root, name: item[:name]) unless process_entries.empty?
          item
        rescue StandardError => e
          warnings << "Unable to list #{project.root}: #{e.message}"
          nil
        end

        inspected_items + synthetic_items
      end

      def group_running_processes
        return {} unless @dependencies.respond_to?(:global_processes)

        Array(@dependencies.global_processes).group_by { |entry| canonical_path(entry[:root]) }
      end

      def resolve_registered_project(root)
        config_path = File.join(root, 'sjr.toml')
        return SJR::Project.new(root:, config_path:, type: :configured) if File.file?(config_path)

        found = @dependencies.find_project(root)
        return found if found && canonical_path(found.root) == canonical_path(root)

        nil
      end

      def resolve_running_project(root)
        resolve_registered_project(root) || SJR::Project.new(root:, config_path: nil, type: :configured)
      end

      def inspect_project(project, process_entries: [])
        config = @dependencies.load_config(project.config_path)
        jar_root = module_root(project, config.module_selector)
        jar = @dependencies.find_jar(root: jar_root, explicit_jar: nil, config_jar: config.jar)
        app_manager = @dependencies.process_manager(
          root: project.root,
          pid_file: config.pid_file,
          log_file: config.log_file,
          jar:
        )
        watch_manager = @dependencies.watch_manager(
          root: project.root,
          pid_file: config.watch_pid_file,
          log_file: config.watch_log_file
        )

        app_details = app_status_details(app_manager)
        watch_details = watch_status_details(watch_manager)
        app_entry = process_entries.find { |entry| entry[:type].to_s == 'app' }
        running_jar = if app_details[:status] == :running
                        read_recorded_jar(app_manager) || app_entry&.fetch(:jar, nil)
                      end
        jar = running_jar || jar

        configured = configured_port(project, config)
        port_info = resolve_ports(
          app_status: app_details[:status],
          listening_ports: app_details[:listening_ports],
          configured_port: configured
        )

        {
          name: config.app_name,
          root: project.root,
          config_path: project.config_path,
          status: normalize_status(app_details[:status]),
          pid: app_details[:pid],
          watch_status: normalize_status(watch_details[:status]),
          watch_pid: watch_details[:pid],
          ports: port_info[:ports],
          port_source: port_info[:port_source],
          listening_ports: port_info[:listening_ports],
          configured_port: port_info[:configured_port],
          jar:
        }
      end

      def item_from_process_entries(entries)
        app_entry = entries.find { |entry| entry[:type].to_s == 'app' }
        watch_entry = entries.find { |entry| entry[:type].to_s == 'watch' }
        primary = app_entry || watch_entry
        app_status = app_entry ? app_entry[:status].to_sym : :stopped
        watch_status = watch_entry ? watch_entry[:status].to_sym : :stopped
        listening_ports = app_entry && app_entry.key?(:listening_ports) ? app_entry[:listening_ports] : []
        port_info = resolve_ports(
          app_status:,
          listening_ports:,
          configured_port: nil
        )

        {
          name: primary[:name],
          root: primary[:root],
          config_path: nil,
          status: normalize_status(app_status),
          pid: app_entry ? app_entry[:pid] : nil,
          watch_status: normalize_status(watch_status),
          watch_pid: watch_entry ? watch_entry[:pid] : nil,
          ports: port_info[:ports],
          port_source: port_info[:port_source],
          listening_ports: port_info[:listening_ports],
          configured_port: nil,
          jar: app_entry ? app_entry[:jar] : nil
        }
      end

      def app_status_details(manager)
        if manager.respond_to?(:status_details)
          details = manager.status_details
          status = details[:status].to_sym
          if status == :running
            { status:, pid: details[:pid], listening_ports: details[:listening_ports] }
          else
            { status:, pid: nil, listening_ports: [] }
          end
        else
          { status: manager.status.to_sym, pid: nil, listening_ports: [] }
        end
      end

      def watch_status_details(manager)
        if manager.respond_to?(:status_details)
          details = manager.status_details
          status = details[:status].to_sym
          { status:, pid: status == :running ? details[:pid] : nil }
        else
          { status: manager.status.to_sym, pid: nil }
        end
      end

      def read_recorded_jar(manager)
        jar_file = manager.instance_variable_get(:@jar_file)
        return nil unless jar_file && File.file?(jar_file)

        value = File.read(jar_file).strip
        value.empty? ? nil : value
      rescue SystemCallError
        nil
      end

      def configured_port(project, config)
        inline = config.app_args.find { |arg| arg.start_with?('--server.port=') }
        return parse_port(inline.split('=', 2).last) if inline

        index = config.app_args.index('--server.port')
        return parse_port(config.app_args[index + 1]) if index && config.app_args[index + 1]

        env_port = config.env['SERVER_PORT']
        return parse_port(env_port) unless env_port.nil? || env_port.to_s.strip.empty?

        dotenv_port = load_dotenv_port(project.root)
        return parse_port(dotenv_port) unless dotenv_port.nil? || dotenv_port.to_s.strip.empty?

        nil
      end

      def load_dotenv_port(root)
        return nil unless root && File.file?(File.join(root, '.env'))

        SJR::EnvironmentLoader.load(root:, overrides: {})['SERVER_PORT']
      rescue SJR::EnvironmentLoader::LoadError
        nil
      end

      def parse_port(value)
        text = value.to_s.strip
        return nil if text.empty?
        return text.to_i if text.match?(/\A[0-9]+\z/)

        text
      end

      def resolve_ports(app_status:, listening_ports:, configured_port:)
        if app_status == :running
          if listening_ports.is_a?(Array) && !listening_ports.empty?
            return {
              ports: listening_ports,
              port_source: 'listening',
              listening_ports:,
              configured_port:
            }
          end

          if configured_port
            return {
              ports: [configured_port],
              port_source: 'configured',
              listening_ports:,
              configured_port:
            }
          end

          return {
            ports: [],
            port_source: listening_ports.nil? ? 'unavailable' : 'none',
            listening_ports:,
            configured_port: nil
          }
        end

        if configured_port
          {
            ports: [configured_port],
            port_source: 'configured',
            listening_ports: [],
            configured_port:
          }
        else
          {
            ports: [],
            port_source: 'none',
            listening_ports: [],
            configured_port: nil
          }
        end
      end

      def running_item?(item)
        item[:status] == 'running' || item[:watch_status] == 'running'
      end

      def active_registry
        return @registry if @registry
        return @dependencies.project_registry if @dependencies.respond_to?(:project_registry)

        nil
      end

      def registry_entries
        registry = active_registry
        registry ? registry.entries : []
      end

      def prune_registry
        registry = active_registry
        registry ? registry.prune! : []
      end

      def register_project(root, name: nil)
        registry = active_registry
        registry&.register(root, name:)
      end

      def canonical_path(path)
        expanded = File.expand_path(path.to_s)
        File.exist?(expanded) ? File.realpath(expanded) : expanded
      rescue SystemCallError
        File.expand_path(path.to_s)
      end
    end
  end
end
