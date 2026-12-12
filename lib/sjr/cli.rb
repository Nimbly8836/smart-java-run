# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'English'
require 'optionparser'
require 'shellwords'

module SJR
  class CLI
    DEFAULT_CONFIG = <<~TOML
      [app]
      name = "app"
      module = ""
      build = "auto"
      skip_tests = true

      [run]
      daemon = true
      java_opts = ""
      app_args = ""

      [env]
      # Values here override variables from the project-root .env file.
      # SPRING_PROFILES_ACTIVE = "dev"
      # APP_ENV = "local"

      [jrebel]
      enabled = false
      agent_path = ""
      # Example native agent path: "/Users/me/Library/Application Support/JetBrains/IntelliJIdea2026.1/plugins/jr-ide-idea/jrebel6/lib/libjrebel64.dylib"

      [paths]
      pid_file = ".sjr/app.pid"
      log_file = ".sjr/app.log"
    TOML

    DEFAULT_CONFIG_SECTIONS = %w[app run env jrebel paths].freeze
    DEFAULT_CONFIG_ENTRIES = {
      'app' => [
        ['name', 'name = "app"'],
        ['module', 'module = ""'],
        ['build', 'build = "auto"'],
        ['skip_tests', 'skip_tests = true']
      ],
      'run' => [
        ['daemon', 'daemon = true'],
        ['java_opts', 'java_opts = ""'],
        ['app_args', 'app_args = ""']
      ],
      'env' => [],
      'jrebel' => [
        ['enabled', 'enabled = false'],
        ['agent_path', 'agent_path = ""']
      ],
      'paths' => [
        ['pid_file', 'pid_file = ".sjr/app.pid"'],
        ['log_file', 'log_file = ".sjr/app.log"']
      ]
    }.freeze

    def initialize(argv, stdout:, stderr:, start_dir: Dir.pwd, dependencies: Dependencies.new)
      @argv = argv.dup
      @stdout = stdout
      @stderr = stderr
      @start_dir = start_dir
      @dependencies = dependencies
    end

    def run
      return help if @argv.empty? || @argv.first == '--help' || @argv.first == '-h'

      command = @argv.shift
      case command
      when 'init' then init
      when 'update' then update
      when 'start' then start(@argv)
      when 'stop' then stop(@argv)
      when 'restart' then restart(@argv)
      when 'list' then list(@argv)
      when 'inspect' then inspect(@argv)
      when 'watcher' then internal_watcher(@argv)
      when 'status' then status
      when 'logs' then logs(@argv)
      when 'version' then version
      when 'mcp' then mcp
      else
        @stderr.puts "Unknown command: #{command}"
        1
      end
    rescue StandardError => e
      @stderr.puts e.message
      1
    end

    private

    def help
      @stdout.puts <<~HELP
        Usage: sjr <command> [options]

        Commands:
          start     Start the Spring Boot jar
          stop      Stop the daemon process
          restart   Stop then start the app
          list      List SJR projects, status, and ports (--global for all projects)
          inspect   Show project, JAR, build, and watch plan
          status    Show daemon status and listening TCP ports
          logs      Show daemon logs
          init      Write a default sjr.toml
          update    Add missing default keys to sjr.toml
          version   Show the smart-java-run version
          mcp       Start the stdio MCP server
      HELP
      0
    end

    def version
      @stdout.puts "smart-java-run #{SJR::VERSION}"
      0
    end

    def mcp
      @dependencies.run_mcp_server
    end

    def list(argv)
      options = { global: false, running_only: false, prune: false, format: 'text' }
      OptionParser.new do |parser|
        parser.on('-g', '--global') { options[:global] = true }
        parser.on('-a', '--all') { options[:global] = true }
        parser.on('--running') { options[:running_only] = true }
        parser.on('--prune') { options[:prune] = true }
        parser.on('--format FORMAT', %w[text json]) { |value| options[:format] = value }
      end.parse!(argv)

      raise 'list --global does not accept a directory argument' if options[:global] && !argv.empty?
      raise 'list accepts at most one directory argument' if !options[:global] && argv.length > 1

      root = File.expand_path(argv.first || @start_dir)
      result = SJR::Services::ListService.new(
        project_root: root,
        global: options[:global],
        running_only: options[:running_only],
        prune: options[:prune],
        dependencies: @dependencies
      ).call

      if options[:format] == 'json'
        @stdout.puts JSON.pretty_generate(stringify_keys(result))
        return result[:ok] == true ? 0 : 1
      end

      unless result[:ok]
        @stderr.puts result.dig(:error, :message) || 'Unable to list projects'
        return 1
      end

      warnings = Array(result[:warnings])
      warnings.each { |warning| @stderr.puts warning }

      pruned = Array(result.dig(:data, :pruned))
      progress("Pruned #{pruned.length} missing project(s)") if options[:prune] && !pruned.empty?

      projects = Array(result.dig(:data, :projects))
      if projects.empty?
        @stdout.puts empty_list_message(options, root)
        return warnings.empty? ? 0 : 1
      end

      @stdout.puts "NAME\tSTATUS\tWATCH\tPORT\tPID\tJAR\tROOT"
      projects.each do |item|
        jar_display = item[:jar] ? relative_path(item[:jar], item[:root]) : '-'
        root_display = options[:global] ? item[:root] : relative_path(item[:root], root)
        @stdout.puts [
          item[:name],
          item[:status],
          item[:watch_status],
          format_list_ports(item),
          item[:pid] || '-',
          jar_display,
          root_display
        ].join("\t")
      end
      warnings.empty? ? 0 : 1
    end

    def format_list_ports(item)
      ports = Array(item[:ports])
      case item[:port_source]
      when 'listening'
        ports.join(',')
      when 'configured'
        text = ports.join(',')
        item[:status] == 'running' ? "#{text} (cfg)" : text
      when 'unavailable'
        'unavailable'
      else
        '-'
      end
    end

    def empty_list_message(options, root)
      if options[:global]
        options[:running_only] ? 'No running SJR projects found' : 'No SJR projects found'
      elsif options[:running_only]
        "No running SJR projects found under #{root}"
      else
        "No SJR projects found under #{root}"
      end
    end

    def inspect(argv)
      options = { format: 'text', module: nil, jar: nil, watch_backend: nil }
      OptionParser.new do |parser|
        parser.on('--format FORMAT', %w[text json]) { |value| options[:format] = value }
        parser.on('--module MODULE') { |value| options[:module] = value }
        parser.on('--jar JAR') { |value| options[:jar] = value }
        parser.on('--watch-backend BACKEND') { |value| options[:watch_backend] = value }
      end.parse!(argv)
      raise 'inspect accepts no positional arguments' unless argv.empty?

      result = @dependencies.project_plan(
        project_root: @start_dir,
        module_selector: options[:module],
        explicit_jar: options[:jar],
        watch_backend: options[:watch_backend]
      ).call
      if options[:format] == 'json'
        @stdout.puts JSON.pretty_generate(stringify_keys(result))
      else
        print_inspection(result)
      end
      result[:ok] == true ? 0 : 1
    end

    def print_inspection(result)
      return @stdout.puts(result[:message]) unless result[:ok]

      data = result[:data]
      @stdout.puts "Project: #{data[:project][:root]} (#{data[:project][:type]})"
      @stdout.puts "Module: #{data[:selected_module] ? data[:selected_module][:selector] : '-'}"
      @stdout.puts "JAR: #{data[:jars][:selected] || '-'} (#{data[:jars][:selection_reason]})"
      @stdout.puts "Build: #{Array(data[:build][:command]).join(' ')}"
      @stdout.puts "Watch: #{data[:watch][:backend]} / compile=#{data[:watch][:compile_mode]} / restart=#{data[:watch][:restart_mode]} / reload=#{data[:watch][:reload_mode]}"
      @stdout.puts "Watch paths (#{data[:watch][:inferred] ? 'auto' : 'configured'}): #{data[:watch][:paths].length}"
      @stdout.puts "JRebel mapping: #{data[:jrebel][:mapping]}"
      Array(result[:warnings]).each { |warning| @stdout.puts "Warning: #{warning}" }
      @stdout.puts "JAR candidates: #{data[:jars][:candidates].length}"
    end

    def stringify_keys(value)
      case value
      when Array then value.map { |item| stringify_keys(item) }
      when Hash then value.to_h.transform_keys(&:to_s).transform_values { |item| stringify_keys(item) }
      else value
      end
    end

    def init
      path = File.join(@start_dir, 'sjr.toml')
      return @stderr.puts('sjr.toml already exists') || 1 if File.exist?(path)

      File.write(path, DEFAULT_CONFIG)
      register_project(@start_dir, name: 'app')
      @stdout.puts 'Created sjr.toml'
      print_mise_snippet if File.exist?(File.join(@start_dir,
                                                  'mise.toml')) || File.exist?(File.join(@start_dir, '.mise.toml'))
      0
    end

    def update
      path = File.join(@start_dir, 'sjr.toml')
      return @stderr.puts('No sjr.toml found') || 1 unless File.exist?(path)

      data = TomlRB.load_file(path)
      content = File.read(path)
      additions = []

      DEFAULT_CONFIG_SECTIONS.each do |section|
        next if data.key?(section) && !data.fetch(section).is_a?(Hash)

        entries = DEFAULT_CONFIG_ENTRIES.fetch(section)
        missing_lines = missing_default_lines(data, section, entries)

        if section_present?(content, section)
          next if missing_lines.empty?

          content = add_lines_to_section(content, section, missing_lines)
        else
          content = append_section(content, section, missing_lines)
        end

        additions.concat(missing_lines.map { |key, _line| "#{section}.#{key}" })
        additions << section if missing_lines.empty? && !data.key?(section)
      end

      if additions.empty?
        @stdout.puts 'sjr.toml is up to date'
      else
        File.write(path, content)
        additions.each { |key| @stdout.puts "Added #{key}" }
      end
      app_name = data['app'].is_a?(Hash) ? data['app']['name'] : nil
      register_project(@start_dir, name: app_name)
      0
    end

    def print_mise_snippet
      @stdout.puts <<~SNIPPET

        mise task example:
        [tasks.run]
        run = "sjr start"
      SNIPPET
    end

    def missing_default_lines(data, section, entries)
      section_data = data.fetch(section, {})
      return [] unless section_data.is_a?(Hash)

      entries.reject { |key, _line| section_data.key?(key) }
    end

    def section_present?(content, section)
      content.match?(/^\[#{Regexp.escape(section)}\]\s*$/)
    end

    def add_lines_to_section(content, section, missing_lines)
      lines = missing_lines.map { |_key, line| line }
      pattern = /^\[#{Regexp.escape(section)}\]\s*$.*?(?=^\[|\z)/m
      content.sub(pattern) do |section_content|
        section_content = "#{section_content}\n" unless section_content.end_with?("\n")
        "#{section_content}#{lines.join("\n")}\n"
      end
    end

    def append_section(content, section, missing_lines)
      lines = ["[#{section}]", *missing_lines.map { |_key, line| line }]
      separator = content.end_with?("\n") ? "\n" : "\n\n"
      "#{content}#{separator}#{lines.join("\n")}\n"
    end

    def split_internal_list(value)
      value.to_s.split(/\u0000|\\u0000/).reject(&:empty?)
    end

    def internal_watcher(argv)
      options = { command: nil, paths: nil, interval: '1.0', debounce: '30.0' }
      OptionParser.new do |parser|
        parser.on('--command VALUE') { |value| options[:command] = value }
        parser.on('--paths VALUE') { |value| options[:paths] = value }
        parser.on('--interval VALUE') { |value| options[:interval] = value }
        parser.on('--debounce VALUE') { |value| options[:debounce] = value }
      end.parse!(argv)

      command = split_internal_list(options[:command])
      paths = split_internal_list(options[:paths])
      raise 'watcher command is required' if command.empty?

      @dependencies.run_watcher(
        root: @start_dir,
        command:,
        paths:,
        interval: options[:interval].to_f,
        debounce: options[:debounce].to_f
      )
    end

    def start(argv)
      options = parse_start_options(argv)
      project, config = prepare_project_and_config
      module_selector = options[:module] || config.module_selector
      resolve_module(project, module_selector)
      watch_enabled = watch_enabled?(options, config)
      watch_backend = watch_enabled ? resolve_watch_backend(project, config, options[:watch_backend]) : 'sjr_polling'
      watch_paths = resolve_watch_paths(project, config, watch_enabled)
      validate_watch_paths!(watch_paths) if watch_enabled

      if daemon?(options, config)
        manager = prepare_manager_for(project, config, options[:jar], module_selector:, allow_missing_jar: true)
        ensure_app_not_running!(manager, config)
        ensure_watcher_not_running!(prepare_watch_manager(project, config)) if watch_enabled
      end

      env = environment_for(project, config)
      build(project, config, env:, module_selector:, jrebel: jrebel_enabled?(options, config))
      manager = prepare_manager_for(project, config, options[:jar], module_selector:)
      java_command = prepare_command(project, config, options, env:, module_selector:)

      if daemon?(options, config)
        pid = manager.start_daemon(java_command, env:)
        @stdout.puts "Started #{config.app_name} (pid #{pid})"
        if watch_enabled
          start_watch_daemon(project, config, watch_paths, env:, module_selector:, backend: watch_backend)
        end
        0
      elsif watch_enabled
        command = resolve_watch_command(project, config, module_selector:, backend: watch_backend)
        @dependencies.with_foreground_watcher(
          root: project.root,
          command:,
          paths: watch_paths,
          interval: config.watch_interval,
          debounce: config.watch_debounce,
          env:
        ) do
          @dependencies.run_foreground(java_command, chdir: project.root, env:)
        end
      else
        @dependencies.run_foreground(java_command, chdir: project.root, env:)
      end
    end

    def stop(argv)
      options = parse_stop_options(argv)
      project, config, manager = prepare_manager(allow_missing_jar: true)
      watch_manager = prepare_watch_manager(project, config)

      progress("Stopping #{config.app_name} and watcher (if running)...")
      watch_stopped = watch_manager.stop(force: options[:force])
      app_stopped = manager.stop(force: options[:force])
      @stdout.puts 'Stopped watcher' if watch_stopped
      @stdout.puts(app_stopped ? "Stopped #{config.app_name}" : 'Not running')
      0
    end

    def restart(argv)
      options = parse_start_options(argv)
      project, config = prepare_project_and_config
      module_selector = options[:module] || config.module_selector
      resolve_module(project, module_selector)
      watch_enabled = watch_enabled?(options, config)
      watch_backend = watch_enabled ? resolve_watch_backend(project, config, options[:watch_backend]) : 'sjr_polling'
      watch_paths = resolve_watch_paths(project, config, watch_enabled)
      validate_watch_paths!(watch_paths) if watch_enabled
      env = environment_for(project, config)
      progress("Building #{config.app_name} before restart...") if config.build == 'auto'
      build(project, config, env:, module_selector:, jrebel: jrebel_enabled?(options, config))
      manager = prepare_manager_for(project, config, options[:jar], module_selector:)
      watch_manager = prepare_watch_manager(project, config)
      java_command = prepare_command(project, config, options, env:, module_selector:)
      progress("Stopping #{config.app_name} and watcher (if running)...")
      watch_manager.stop
      manager.stop
      pid = manager.start_daemon(java_command, env:)
      @stdout.puts "Restarted #{config.app_name} (pid #{pid})"
      start_watch_daemon(project, config, watch_paths, env:, module_selector:, backend: watch_backend) if watch_enabled
      0
    rescue SJR::ProcessShutdown::TimedOut => error
      @stderr.puts "Restart aborted: #{error.message}"
      1
    end

    def progress(message)
      @stderr.puts message
      @stderr.flush
    end

    def status
      _project, _config, manager = prepare_manager(allow_missing_jar: true)
      details = manager.status_details
      @stdout.puts details[:status]
      if details[:pid]
        @stdout.puts "PID: #{details[:pid]}"
        ports = details[:listening_ports]
        text = ports.nil? ? 'unavailable (check lsof)' : ports.empty? ? 'none' : ports.join(', ')
        @stdout.puts "Listening TCP ports: #{text}"
      end
      0
    end

    def logs(argv)
      options = parse_logs_options(argv)
      project, _config, manager = prepare_manager(allow_missing_jar: true)
      log_path = manager.log_path
      raise "Log file not found: #{log_path}" unless File.file?(log_path)

      if options[:follow]
        command = ['tail', '-n', options[:tail].to_s, '-f', log_path]
        return @dependencies.run_attached(command, chdir: project.root)
      end

      lines = File.readlines(log_path)
      lines = filter_log_lines(lines, options[:level]) if options[:level]
      lines = lines.last(options[:tail]) if options[:tail]
      @stdout.print lines.join
      0
    end

    def parse_start_options(argv)
      options = { daemon: nil, jrebel: nil, profile: nil, jar: nil, module: nil, watch: nil, watch_backend: nil }
      OptionParser.new do |parser|
        parser.on('--daemon') { options[:daemon] = true }
        parser.on('--foreground') { options[:daemon] = false }
        parser.on('--jrebel') { options[:jrebel] = true }
        parser.on('--watch') { options[:watch] = true }
        parser.on('--profile PROFILE') { |value| options[:profile] = value }
        parser.on('--jar JAR') { |value| options[:jar] = value }
        parser.on('--module MODULE') { |value| options[:module] = value }
        parser.on('--watch-backend BACKEND') { |value| options[:watch_backend] = value }
      end.parse!(argv)
      options
    end

    def parse_stop_options(argv)
      options = { force: false }
      OptionParser.new { |parser| parser.on('--force') { options[:force] = true } }.parse!(argv)
      options
    end

    def parse_logs_options(argv)
      options = { tail: nil, level: nil, follow: false }
      OptionParser.new do |parser|
        parser.on('--tail LINES', Integer) { |value| options[:tail] = value }
        parser.on('--level LEVEL') { |value| options[:level] = value }
        parser.on('--follow') { options[:follow] = true }
      end.parse!(argv)
      options[:tail] = 50 if options[:follow] && options[:tail].nil?
      raise '--tail must be greater than 0' if options[:tail] && options[:tail] <= 0

      options
    end

    def filter_log_lines(lines, level)
      pattern = /\b#{Regexp.escape(level)}\b/i
      lines.select { |line| line.match?(pattern) }
    end

    def prepare_project_and_config
      project = @dependencies.find_project(@start_dir)
      raise 'No Spring Boot project found' unless project

      config = @dependencies.load_config(project.config_path)
      register_project(project.root, name: config.app_name)
      [project, config]
    end

    def register_project(root, name: nil)
      @dependencies.register_project(root, name:) if @dependencies.respond_to?(:register_project)
    end

    def prepare_command(project, config, options, env:, module_selector: nil)
      jrebel = @dependencies.resolve_jrebel(
        enabled: options[:jrebel].nil? ? config.jrebel_enabled : options[:jrebel],
        agent_path: config.jrebel_agent_path,
        env: ENV.to_h.merge(env)
      )
      @dependencies.build_java_command(
        jar: manager_jar(project.root, options[:jar], config.jar, module_selector:,
                                                                  project_type: project_type(project)),
        java_opts: config.java_opts,
        app_args: config.app_args,
        profile: options[:profile] || config.profiles,
        jrebel_agent: jrebel,
        env: ENV.to_h.merge(env)
      )
    end

    def prepare_manager_for(project, config, explicit_jar = nil, module_selector: nil, allow_missing_jar: false)
      module_selector ||= config.module_selector
      jar = if allow_missing_jar
              find_jar_for_module(project.root, explicit_jar, config.jar, module_selector:,
                                                                          project_type: project_type(project))
            else
              manager_jar(project.root, explicit_jar, config.jar, module_selector:, project_type: project_type(project))
            end
      @dependencies.process_manager(
        root: project.root,
        pid_file: config.pid_file,
        log_file: config.log_file,
        jar:
      )
    end

    def prepare_manager(explicit_jar = nil, allow_missing_jar: false)
      project, config = prepare_project_and_config
      manager = prepare_manager_for(project, config, explicit_jar, allow_missing_jar:)
      [project, config, manager]
    end

    def prepare_watch_manager(project, config)
      @dependencies.watch_manager(root: project.root, pid_file: config.watch_pid_file, log_file: config.watch_log_file)
    end

    def watch_enabled?(options, config)
      return options[:watch] unless options[:watch].nil?

      config.watch_enabled || jrebel_enabled?(options, config)
    end

    def jrebel_enabled?(options, config)
      options[:jrebel].nil? ? config.jrebel_enabled : options[:jrebel]
    end

    def resolve_watch_command(project, config, module_selector: nil, backend: nil)
      if config.watch_command
        command = Shellwords.split(config.watch_command)
        return backend == 'gradle_continuous' ? [*command, '--continuous'] : command
      end

      command = @dependencies.watch_command(root: module_root(project, module_selector), skip_tests: config.skip_tests)
      raise 'Watch is enabled but no compile command could be inferred' unless command

      command = apply_module_command(command, project_type(project), module_selector, root: project.root)
      backend == 'gradle_continuous' ? [*command, '--continuous'] : command
    end

    def resolve_watch_paths(project, config, watch_enabled)
      return [] unless watch_enabled
      return config.watch_paths if config.watch_paths_configured?

      inference = @dependencies.watch_inference(root: project.root)
      if inference.is_a?(Hash)
        raise inference.dig(:error, :message) unless inference[:ok]

        return inference.dig(:data, :paths) || []
      end

      Array(inference)
    end

    def start_watch_daemon(project, config, paths, env:, module_selector: nil, backend: 'sjr_polling')
      command = resolve_watch_command(project, config, module_selector:, backend:)
      manager = prepare_watch_manager(project, config)
      pid = manager.start_daemon(
        command,
        paths:,
        interval: config.watch_interval,
        debounce: config.watch_debounce,
        env:,
        backend:
      )
      @stdout.puts "Started watcher (pid #{pid})"
    end

    def manager_jar(root, explicit_jar, config_jar, module_selector: nil, project_type: :configured)
      jar = find_jar_for_module(root, explicit_jar, config_jar, module_selector:, project_type:)
      raise 'No runnable jar found' unless jar

      jar
    end

    def find_jar_for_module(root, explicit_jar, config_jar, module_selector: nil, project_type: :configured)
      search_root = module_root(SJR::Project.new(root:, type: project_type), module_selector)
      @dependencies.find_jar(root: search_root, explicit_jar:, config_jar:)
    end

    def relative_path(path, base)
      expanded_path = File.expand_path(path)
      expanded_base = File.expand_path(base)
      return '.' if expanded_path == expanded_base

      prefix = "#{expanded_base}#{File::SEPARATOR}"
      expanded_path.start_with?(prefix) ? expanded_path.delete_prefix(prefix) : expanded_path
    end

    def environment_for(project, config)
      SJR::EnvironmentLoader.load(root: project.root, overrides: config.env)
    end

    def build(project, config, env:, module_selector: nil, jrebel: false)
      return unless config.build == 'auto'

      command = @dependencies.build_command(root: project.root, skip_tests: config.skip_tests)
      return unless command

      type = project_type(project)
      command = apply_module_command(command, type, module_selector, root: project.root)
      SJR::MavenJRebel.prepare(project.root, command, project_type: type, enabled: jrebel)
      return if @dependencies.run_command(command, chdir: project.root, env:)

      raise 'Build failed; application was not started'
    end

    def ensure_app_not_running!(manager, config)
      raise "#{config.app_name} is already running" if manager.running?
    end

    def ensure_watcher_not_running!(manager)
      raise 'watcher is already running' if manager.running?
    end

    def validate_watch_paths!(paths)
      dangerous = paths.find { |path| dangerous_watch_path?(path) }
      return unless dangerous

      raise "Watch path '#{dangerous}' is not allowed because it can trigger compile loops"
    end

    def dangerous_watch_path?(path)
      path.to_s.split(File::SEPARATOR).any? { |segment| %w[target build].include?(segment) }
    end

    def project_type(project)
      project.respond_to?(:build_type) ? project.build_type : project.type
    end

    def resolve_module(project, selector)
      return nil if selector.nil? || selector.to_s.empty?

      modules = SJR::ModuleDiscovery.new(root: project.root, type: project_type(project)).call
      module_info = modules.find do |item|
        [item[:selector], item[:path], item[:name]].compact.map(&:to_s).include?(selector.to_s)
      end
      return module_info if module_info

      raise "Module '#{selector}' was not found"
    end

    def module_root(project, selector)
      resolve_module(project, selector)&.fetch(:root) || project.root
    end

    def apply_module_command(command, type, selector, root: @start_dir)
      return command if command.nil? || selector.nil? || selector.to_s.empty?

      module_info = resolve_module(SJR::Project.new(root:, type:), selector)
      case type.to_sym
      when :maven then [*command, '-pl', module_info[:selector], '-am']
      when :gradle
        command.map do |part|
          if part == 'bootJar'
            "#{module_info[:selector]}:bootJar"
          else
            (part == 'classes' ? "#{module_info[:selector]}:classes" : part)
          end
        end
      else command
      end
    end

    def resolve_watch_backend(project, config, override)
      backend = override || config.watch_backend
      return 'sjr_polling' if backend == 'auto'
      return backend if backend == 'sjr_polling'
      return backend if backend == 'gradle_continuous' && project_type(project).to_sym == :gradle

      raise "Watch backend '#{backend}' is not available for #{project_type(project)} projects"
    end

    def daemon?(options, config)
      return options[:daemon] unless options[:daemon].nil?

      config.daemon.nil? || config.daemon
    end

    class Dependencies
      def find_project(start_dir)
        SJR::Project.find(start_dir)
      end

      def find_projects(start_dir)
        SJR::Project.find_all(start_dir)
      end

      def project_plan(**args)
        SJR::ProjectPlan.new(**args)
      end

      def global_processes
        SJR::GlobalProcessScanner.new.call
      end

      def project_registry
        @project_registry ||= SJR::ProjectRegistry.new
      end

      def register_project(root, name: nil)
        project_registry.register(root, name:)
      end

      def load_config(path)
        SJR::Config.load(path)
      end

      def find_jar(root:, explicit_jar:, config_jar:)
        SJR::Detectors.find_jar(root:, explicit_jar:, config_jar:)
      end

      def build_command(root:, skip_tests: true)
        SJR::Detectors.build_command(root:, skip_tests:)
      end

      def watch_command(root:, skip_tests: true)
        SJR::Detectors.watch_command(root:, skip_tests:)
      end

      def resolve_jrebel(enabled:, agent_path:, env: ENV)
        SJR::JRebel.resolve(enabled:, agent_path:, env:)
      end

      def build_java_command(jar:, java_opts:, app_args:, profile:, jrebel_agent:, env: ENV)
        SJR::CommandBuilder.build(jar:, java_opts:, app_args:, profile:, jrebel_agent:, env:)
      end

      def process_manager(root:, pid_file:, log_file:, jar:)
        SJR::ProcessManager.new(root:, pid_file:, log_file:, jar:)
      end

      def watch_manager(root:, pid_file:, log_file:)
        SJR::WatchManager.new(root:, pid_file:, log_file:)
      end

      def watch_inference(root:)
        SJR::Services::WatchInferenceService.new(project_root: root).call
      end

      def run_command(command, chdir:, env: {})
        system(env, *command, chdir:)
      end

      def run_foreground(command, chdir:, env: {})
        system(env, *command, chdir:)
        $CHILD_STATUS&.exitstatus || 1
      end

      def run_mcp_server
        SJR::MCP::Server.new.run
        0
      end

      def run_attached(command, chdir:)
        system(*command, chdir:)
        $CHILD_STATUS&.exitstatus || 1
      end

      def run_watcher(root:, command:, paths:, interval:, debounce:)
        SJR::Watcher.new(root:, command:, paths:, interval:, debounce:).run
        0
      end

      def with_foreground_watcher(root:, command:, paths:, interval:, debounce:, env: {})
        stop = false
        thread = Thread.new do
          watcher = SJR::Watcher.new(root:, command:, paths:, interval:, debounce:, env:)
          until stop
            sleep interval
            watcher.tick
          end
        end
        yield
      ensure
        stop = true
        thread&.kill
        thread&.join
      end
    end
  end
end
