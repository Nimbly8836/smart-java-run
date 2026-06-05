# frozen_string_literal: true

require "fileutils"
require "English"
require "optionparser"
require "shellwords"

module SJR
  class CLI
    DEFAULT_CONFIG = <<~TOML
      [app]
      name = "app"
      build = "auto"
      skip_tests = true

      [run]
      daemon = true
      java_opts = ""
      app_args = ""

      [env]
      # SPRING_PROFILES_ACTIVE = "dev"
      # APP_ENV = "local"

      [jrebel]
      enabled = false
      agent_path = ""
      # Example native agent path: "/Users/me/Library/Application Support/JetBrains/IntelliJIdea2026.1/plugins/jr-ide-idea/jrebel6/lib/libjrebel64.dylib"

      [watch]
      enabled = false
      command = ""
      paths = ["src/main/java", "src/main/resources"]
      interval = 1.0
      pid_file = ".sjr/watch.pid"
      log_file = ".sjr/watch.log"

      [paths]
      pid_file = ".sjr/app.pid"
      log_file = ".sjr/app.log"
    TOML

    DEFAULT_CONFIG_SECTIONS = %w[app run env jrebel watch paths].freeze
    DEFAULT_CONFIG_ENTRIES = {
      "app" => [
        ["name", 'name = "app"'],
        ["build", 'build = "auto"'],
        ["skip_tests", "skip_tests = true"]
      ],
      "run" => [
        ["daemon", "daemon = true"],
        ["java_opts", 'java_opts = ""'],
        ["app_args", 'app_args = ""']
      ],
      "env" => [],
      "jrebel" => [["enabled", "enabled = false"]],
      "watch" => [
        ["enabled", "enabled = false"],
        ["command", 'command = ""'],
        ["paths", 'paths = ["src/main/java", "src/main/resources"]'],
        ["interval", "interval = 1.0"],
        ["pid_file", 'pid_file = ".sjr/watch.pid"'],
        ["log_file", 'log_file = ".sjr/watch.log"']
      ],
      "paths" => [
        ["pid_file", 'pid_file = ".sjr/app.pid"'],
        ["log_file", 'log_file = ".sjr/app.log"']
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
      return help if @argv.empty? || @argv.first == "--help" || @argv.first == "-h"

      command = @argv.shift
      case command
      when "init" then init
      when "update" then update
      when "start" then start(@argv)
      when "stop" then stop(@argv)
      when "restart" then restart(@argv)
      when "watcher" then internal_watcher(@argv)
      when "status" then status
      when "logs" then logs
      else
        @stderr.puts "Unknown command: #{command}"
        1
      end
    rescue StandardError => error
      @stderr.puts error.message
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
          status    Show daemon status
          logs      Print the daemon log path
          init      Write a default sjr.toml
          update    Add missing default keys to sjr.toml
      HELP
      0
    end

    def init
      path = File.join(@start_dir, "sjr.toml")
      return @stderr.puts("sjr.toml already exists") || 1 if File.exist?(path)

      File.write(path, DEFAULT_CONFIG)
      @stdout.puts "Created sjr.toml"
      print_mise_snippet if File.exist?(File.join(@start_dir, "mise.toml")) || File.exist?(File.join(@start_dir, ".mise.toml"))
      0
    end

    def update
      path = File.join(@start_dir, "sjr.toml")
      return @stderr.puts("No sjr.toml found") || 1 unless File.exist?(path)

      data = TomlRB.load_file(path)
      content = File.read(path)
      additions = []

      DEFAULT_CONFIG_SECTIONS.each do |section|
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
        @stdout.puts "sjr.toml is up to date"
      else
        File.write(path, content)
        additions.each { |key| @stdout.puts "Added #{key}" }
      end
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
      value.to_s.split(/\u0000|\\\\u0000/).reject(&:empty?)
    end

    def internal_watcher(argv)
      options = { command: nil, paths: nil, interval: "1.0" }
      OptionParser.new do |parser|
        parser.on("--command VALUE") { |value| options[:command] = value }
        parser.on("--paths VALUE") { |value| options[:paths] = value }
        parser.on("--interval VALUE") { |value| options[:interval] = value }
      end.parse!(argv)

      command = split_internal_list(options[:command])
      paths = split_internal_list(options[:paths])
      raise "watcher command is required" if command.empty?

      @dependencies.run_watcher(root: @start_dir, command:, paths:, interval: options[:interval].to_f)
    end

    def start(argv)
      options = parse_start_options(argv)
      project, config = prepare_project_and_config
      build(project, config)
      manager = prepare_manager_for(project, config, options[:jar])
      java_command = prepare_command(project, config, options)

      if daemon?(options, config)
        pid = manager.start_daemon(java_command, env: config.env)
        @stdout.puts "Started #{config.app_name} (pid #{pid})"
        start_watch_daemon(project, config) if watch_enabled?(options, config)
        0
      else
        if watch_enabled?(options, config)
          command = resolve_watch_command(project, config)
          @dependencies.with_foreground_watcher(
            root: project.root,
            command:,
            paths: config.watch_paths,
            interval: config.watch_interval
          ) do
            @dependencies.run_foreground(java_command, chdir: project.root, env: config.env)
          end
        else
          @dependencies.run_foreground(java_command, chdir: project.root, env: config.env)
        end
      end
    end

    def stop(argv)
      options = parse_stop_options(argv)
      _project, config, manager = prepare_manager

      watch_manager = prepare_watch_manager(_project, config)
      watch_manager.stop

      if manager.stop(force: options[:force])
        @stdout.puts "Stopped #{config.app_name}"
        0
      else
        @stdout.puts "Not running"
        0
      end
    end

    def restart(argv)
      options = parse_start_options(argv)
      project, config = prepare_project_and_config
      build(project, config)
      manager = prepare_manager_for(project, config, options[:jar])
      java_command = prepare_command(project, config, options)
      manager.stop(force: true)
      pid = manager.start_daemon(java_command, env: config.env)
      @stdout.puts "Restarted #{config.app_name} (pid #{pid})"
      start_watch_daemon(project, config) if watch_enabled?(options, config)
      0
    end

    def status
      _project, _config, manager = prepare_manager
      @stdout.puts manager.status
      0
    end

    def logs
      _project, _config, manager = prepare_manager
      @stdout.puts manager.log_path
      0
    end

    def parse_start_options(argv)
      options = { daemon: nil, jrebel: nil, profile: nil, jar: nil, watch: nil }
      OptionParser.new do |parser|
        parser.on("--daemon") { options[:daemon] = true }
        parser.on("--foreground") { options[:daemon] = false }
        parser.on("--jrebel") { options[:jrebel] = true }
        parser.on("--watch") { options[:watch] = true }
        parser.on("--profile PROFILE") { |value| options[:profile] = value }
        parser.on("--jar JAR") { |value| options[:jar] = value }
      end.parse!(argv)
      options
    end

    def parse_stop_options(argv)
      options = { force: false }
      OptionParser.new { |parser| parser.on("--force") { options[:force] = true } }.parse!(argv)
      options
    end

    def prepare_project_and_config
      project = @dependencies.find_project(@start_dir)
      raise "No Spring Boot project found" unless project

      config = @dependencies.load_config(project.config_path)
      [project, config]
    end

    def prepare_command(project, config, options)
      jrebel = @dependencies.resolve_jrebel(
        enabled: options[:jrebel].nil? ? config.jrebel_enabled : options[:jrebel],
        agent_path: config.jrebel_agent_path
      )
      command = @dependencies.build_java_command(
        jar: manager_jar(project.root, options[:jar], config.jar),
        java_opts: config.java_opts,
        app_args: config.app_args,
        profile: options[:profile] || config.profiles,
        jrebel_agent: jrebel
      )
      command
    end

    def prepare_manager_for(project, config, explicit_jar = nil)
      jar = manager_jar(project.root, explicit_jar, config.jar)
      @dependencies.process_manager(
        root: project.root,
        pid_file: config.pid_file,
        log_file: config.log_file,
        jar:
      )
    end

    def prepare_manager(explicit_jar = nil)
      project, config = prepare_project_and_config
      manager = prepare_manager_for(project, config, explicit_jar)
      [project, config, manager]
    end

    def prepare_watch_manager(project, config)
      @dependencies.watch_manager(root: project.root, pid_file: config.watch_pid_file, log_file: config.watch_log_file)
    end

    def watch_enabled?(options, config)
      options[:watch].nil? ? config.watch_enabled : options[:watch]
    end

    def resolve_watch_command(project, config)
      return Shellwords.split(config.watch_command) if config.watch_command

      command = @dependencies.watch_command(root: project.root, skip_tests: config.skip_tests)
      raise "Watch is enabled but no compile command could be inferred" unless command

      command
    end

    def start_watch_daemon(project, config)
      command = resolve_watch_command(project, config)
      manager = prepare_watch_manager(project, config)
      pid = manager.start_daemon(command, paths: config.watch_paths, interval: config.watch_interval)
      @stdout.puts "Started watcher (pid #{pid})"
    end

    def manager_jar(root, explicit_jar, config_jar)
      jar = @dependencies.find_jar(root:, explicit_jar:, config_jar:)
      raise "No runnable jar found" unless jar

      jar
    end

    def build(project, config)
      return unless config.build == "auto"

      command = @dependencies.build_command(root: project.root, skip_tests: config.skip_tests)
      return unless command

      @dependencies.run_command(command, chdir: project.root)
    end

    def daemon?(options, config)
      return options[:daemon] unless options[:daemon].nil?

      config.daemon.nil? ? true : config.daemon
    end

    class Dependencies
      def find_project(start_dir)
        SJR::Project.find(start_dir)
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

      def resolve_jrebel(enabled:, agent_path:)
        SJR::JRebel.resolve(enabled:, agent_path:)
      end

      def build_java_command(jar:, java_opts:, app_args:, profile:, jrebel_agent:)
        SJR::CommandBuilder.build(jar:, java_opts:, app_args:, profile:, jrebel_agent:)
      end

      def process_manager(root:, pid_file:, log_file:, jar:)
        SJR::ProcessManager.new(root:, pid_file:, log_file:, jar:)
      end

      def watch_manager(root:, pid_file:, log_file:)
        SJR::WatchManager.new(root:, pid_file:, log_file:)
      end

      def run_command(command, chdir:, env: {})
        system(env, *command, chdir:)
      end

      def run_foreground(command, chdir:, env: {})
        system(env, *command, chdir:)
        $CHILD_STATUS&.exitstatus || 1
      end

      def run_watcher(root:, command:, paths:, interval:)
        SJR::Watcher.new(root:, command:, paths:, interval:).run
        0
      end

      def with_foreground_watcher(root:, command:, paths:, interval:)
        stop = false
        thread = Thread.new do
          watcher = SJR::Watcher.new(root:, command:, paths:, interval:)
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
