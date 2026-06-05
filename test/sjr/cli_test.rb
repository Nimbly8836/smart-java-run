# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "stringio"
require "tmpdir"

class SJRCLITest < Minitest::Test
  def test_unknown_command_returns_error
    result = run_cli(["nope"])

    assert_equal 1, result.exit_code
    assert_includes result.stderr.string, "Unknown command"
  end

  def test_help_lists_commands
    result = run_cli(["--help"])

    assert_equal 0, result.exit_code
    %w[start stop restart status logs init update].each { |command| assert_includes result.stdout.string, command }
  end

  def test_init_writes_default_config_and_prints_mise_snippet
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "mise.toml"), "")
      result = run_cli(["init"], start_dir: dir)

      assert_equal 0, result.exit_code
      assert File.file?(File.join(dir, "sjr.toml"))
      assert_includes result.stdout.string, "mise"
      contents = File.read(File.join(dir, "sjr.toml"))
      assert_includes contents, "[app]"
      assert_includes contents, 'agent_path = ""'
      refute_includes contents, "Application\\ Support"
    end
  end

  def test_update_adds_missing_config_keys_without_overwriting_existing_values
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "sjr.toml"), <<~TOML)
        [app]
        name = "orders"
        build = "auto"

        [run]
        daemon = false
      TOML

      result = run_cli(["update"], start_dir: dir)
      contents = File.read(File.join(dir, "sjr.toml"))

      assert_equal 0, result.exit_code
      assert_includes contents, "name = \"orders\""
      assert_includes contents, "daemon = false"
      assert_includes contents, "skip_tests = true"
      assert_includes contents, "java_opts = \"\""
      assert_includes contents, "app_args = \"\""
      assert_includes contents, "[env]"
      assert_includes contents, "[jrebel]"
      assert_includes contents, "enabled = false"
      assert_includes contents, "agent_path = \"\""
      assert_includes contents, "[paths]"
      assert_includes contents, "pid_file = \".sjr/app.pid\""
      assert_includes contents, "log_file = \".sjr/app.log\""
      assert_includes contents, "[watch]"
      assert_includes contents, "command = \"\""
      assert_includes contents, "paths = [\"src/main/java\", \"src/main/resources\"]"
      assert_includes contents, "interval = 1.0"
      assert_includes contents, "pid_file = \".sjr/watch.pid\""
      assert_includes contents, "log_file = \".sjr/watch.log\""
      assert_includes result.stdout.string, "Added app.skip_tests"
      assert_includes result.stdout.string, "Added run.java_opts"
      assert_includes result.stdout.string, "Added jrebel.agent_path"
    end
  end

  def test_update_reports_up_to_date_config_without_rewriting
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "sjr.toml"), SJR::CLI::DEFAULT_CONFIG)
      before = File.read(File.join(dir, "sjr.toml"))

      result = run_cli(["update"], start_dir: dir)

      assert_equal 0, result.exit_code
      assert_equal before, File.read(File.join(dir, "sjr.toml"))
      assert_includes result.stdout.string, "sjr.toml is up to date"
    end
  end

  def test_update_requires_existing_config
    Dir.mktmpdir do |dir|
      result = run_cli(["update"], start_dir: dir)

      assert_equal 1, result.exit_code
      assert_includes result.stderr.string, "No sjr.toml found"
    end
  end

  def test_start_daemon_builds_and_starts_process
    Dir.mktmpdir do |dir|
      write_project(dir)
      deps = FakeDependencies.new(root: dir)
      result = run_cli(["start", "--daemon", "--jrebel", "--profile", "dev", "--jar", "custom.jar"], start_dir: dir, deps:)

      assert_equal 0, result.exit_code
      assert_equal ["./mvnw", "package", "-DskipTests"], deps.ran_command
      assert_equal true, deps.build_skip_tests
      assert_equal "custom.jar", deps.jar_request[:explicit]
      assert deps.jrebel_request[:enabled]
      assert_equal "dev", deps.command_request[:profile]
      assert_equal ["java", "-jar", deps.jar_path], deps.manager.started_command
      assert_includes result.stdout.string, "Started"
    end
  end

  def test_start_builds_before_finding_detected_jar
    Dir.mktmpdir do |dir|
      write_project(dir, jar: false)
      deps = FakeDependencies.new(root: dir, jar_available: false)
      result = run_cli(["start", "--daemon"], start_dir: dir, deps:)

      assert_equal 0, result.exit_code
      assert_equal ["./mvnw", "package", "-DskipTests"], deps.ran_command
      assert_equal ["java", "-jar", deps.jar_path], deps.manager.started_command
    end
  end

  def test_start_foreground_runs_command_without_daemon
    Dir.mktmpdir do |dir|
      write_project(dir)
      write_config(dir, <<~TOML)
        [env]
        SPRING_PROFILES_ACTIVE = "local"
        APP_ENV = "test"
      TOML
      deps = FakeDependencies.new(root: dir)
      result = run_cli(["start", "--foreground"], start_dir: dir, deps:)

      assert_equal 0, result.exit_code
      assert_equal ["java", "-jar", deps.jar_path], deps.ran_foreground
      assert_equal({ "SPRING_PROFILES_ACTIVE" => "local", "APP_ENV" => "test" }, deps.ran_foreground_env)
    end
  end

  def test_start_daemon_passes_configured_env_to_process_manager
    Dir.mktmpdir do |dir|
      write_project(dir)
      write_config(dir, <<~TOML)
        [env]
        SPRING_PROFILES_ACTIVE = "daemon"
      TOML
      deps = FakeDependencies.new(root: dir)
      result = run_cli(["start", "--daemon"], start_dir: dir, deps:)

      assert_equal 0, result.exit_code
      assert_equal({ "SPRING_PROFILES_ACTIVE" => "daemon" }, deps.manager.started_env)
    end
  end

  def test_stop_passes_force_option
    Dir.mktmpdir do |dir|
      write_project(dir)
      deps = FakeDependencies.new(root: dir)
      result = run_cli(["stop", "--force"], start_dir: dir, deps:)

      assert_equal 0, result.exit_code
      assert_equal true, deps.manager.stop_force
      assert_includes result.stdout.string, "Stopped"
    end
  end

  def test_restart_stops_then_starts
    Dir.mktmpdir do |dir|
      write_project(dir)
      write_config(dir, <<~TOML)
        [env]
        APP_ENV = "restart"
      TOML
      deps = FakeDependencies.new(root: dir)
      result = run_cli(["restart"], start_dir: dir, deps:)

      assert_equal 0, result.exit_code
      assert_equal true, deps.manager.stop_called
      assert_equal true, deps.manager.stop_force
      assert_equal ["java", "-jar", deps.jar_path], deps.manager.started_command
      assert_equal({ "APP_ENV" => "restart" }, deps.manager.started_env)
    end
  end

  def test_status_and_logs_report_process_state_and_log_path
    Dir.mktmpdir do |dir|
      write_project(dir)
      deps = FakeDependencies.new(root: dir)

      status = run_cli(["status"], start_dir: dir, deps:)
      logs = run_cli(["logs"], start_dir: dir, deps:)

      assert_equal 0, status.exit_code
      assert_includes status.stdout.string, "running"
      assert_equal 0, logs.exit_code
      assert_includes logs.stdout.string, deps.manager.log_path
    end
  end


  def test_start_watch_starts_watcher_in_daemon_mode
    Dir.mktmpdir do |dir|
      write_project(dir)
      deps = FakeDependencies.new(root: dir)
      result = run_cli(["start", "--daemon", "--watch"], start_dir: dir, deps:)

      assert_equal 0, result.exit_code
      assert_equal ["./mvnw", "compile", "-DskipTests"], deps.watch_command_request
      assert_equal ["./mvnw", "compile", "-DskipTests"], deps.watch_manager.started_command
      assert_equal ["src/main/java", "src/main/resources"], deps.watch_manager.started_paths
      assert_includes result.stdout.string, "Started watcher"
    end
  end

  def test_configured_watch_starts_watcher
    Dir.mktmpdir do |dir|
      write_project(dir)
      write_config(dir, <<~TOML)
        [watch]
        enabled = true
        command = "mvn compile"
      TOML
      deps = FakeDependencies.new(root: dir)
      result = run_cli(["start", "--daemon"], start_dir: dir, deps:)

      assert_equal 0, result.exit_code
      assert_equal ["mvn", "compile"], deps.watch_manager.started_command
    end
  end

  def test_stop_stops_watcher
    Dir.mktmpdir do |dir|
      write_project(dir)
      deps = FakeDependencies.new(root: dir)
      result = run_cli(["stop"], start_dir: dir, deps:)

      assert_equal 0, result.exit_code
      assert_equal true, deps.watch_manager.stop_called
    end
  end


  def test_internal_watcher_command_runs_watcher
    Dir.mktmpdir do |dir|
      deps = FakeDependencies.new(root: dir)
      result = run_cli([
        "watcher",
        "--command", "mvn\u0000compile",
        "--paths", "src/main/java\u0000src/main/resources",
        "--interval", "0.1"
      ], start_dir: dir, deps:)

      assert_equal 0, result.exit_code
      assert_equal ["mvn", "compile"], deps.started_watcher_command
      assert_equal ["src/main/java", "src/main/resources"], deps.started_watcher_paths
      assert_equal 0.1, deps.started_watcher_interval
    end
  end


  def test_start_watch_foreground_runs_foreground_with_watch
    Dir.mktmpdir do |dir|
      write_project(dir)
      deps = FakeDependencies.new(root: dir)
      result = run_cli(["start", "--foreground", "--watch"], start_dir: dir, deps:)

      assert_equal 0, result.exit_code
      assert_equal ["./mvnw", "compile", "-DskipTests"], deps.started_foreground_watch_command
      assert_equal ["java", "-jar", deps.jar_path], deps.ran_foreground
    end
  end

  private

  Result = Struct.new(:exit_code, :stdout, :stderr, keyword_init: true)

  def run_cli(argv, start_dir: Dir.pwd, deps: FakeDependencies.new(root: start_dir))
    stdout = StringIO.new
    stderr = StringIO.new
    cli = SJR::CLI.new(argv, stdout:, stderr:, start_dir:, dependencies: deps)
    Result.new(exit_code: cli.run, stdout:, stderr:)
  end

  def write_project(dir, jar: true)
    File.write(File.join(dir, "pom.xml"), "<project />")
    File.write(File.join(dir, "mvnw"), "#!/bin/sh\n")
    File.write(File.join(dir, "app.jar"), "jar") if jar
  end

  def write_config(dir, contents)
    File.write(File.join(dir, "sjr.toml"), contents)
  end

  class FakeDependencies
    attr_reader :jar_path, :manager, :jar_request, :jrebel_request, :command_request,
                :ran_command, :ran_foreground, :ran_foreground_env, :build_skip_tests,
                :watch_command_request, :watch_manager, :started_watcher_command,
                :started_watcher_paths, :started_watcher_interval, :started_foreground_watch_command

    def initialize(root:, jar_available: true)
      @root = root
      @jar_path = File.join(root, "app.jar")
      @jar_available = jar_available
      @manager = FakeManager.new(root)
      @watch_manager = FakeWatchManager.new
    end

    def find_project(start_dir)
      config_path = File.join(start_dir, "sjr.toml")
      SJR::Project.new(root: start_dir, config_path: File.exist?(config_path) ? config_path : nil, type: :maven)
    end

    def load_config(path)
      SJR::Config.load(path)
    end

    def find_jar(root:, explicit_jar:, config_jar:)
      @jar_request = { explicit: explicit_jar, config: config_jar }
      @jar_available ? @jar_path : nil
    end

    def build_command(root:, skip_tests: true)
      @build_skip_tests = skip_tests
      ["./mvnw", "package", "-DskipTests"]
    end

    def resolve_jrebel(enabled:, agent_path:)
      @jrebel_request = { enabled:, agent_path: }
      enabled ? "/tools/jrebel.jar" : nil
    end

    def build_java_command(jar:, java_opts:, app_args:, profile:, jrebel_agent:)
      @command_request = { jar:, java_opts:, app_args:, profile:, jrebel_agent: }
      ["java", "-jar", jar]
    end

    def process_manager(root:, pid_file:, log_file:, jar:)
      @manager
    end

    def watch_command(root:, skip_tests: true)
      @watch_command_request = ["./mvnw", "compile", "-DskipTests"]
    end

    def watch_manager(root: nil, pid_file: nil, log_file: nil)
      @watch_manager
    end

    def run_command(command, chdir:)
      @ran_command = command
      @jar_available = true
      true
    end

    def run_foreground(command, chdir:, env: {})
      @ran_foreground = command
      @ran_foreground_env = env
      0
    end

    def run_watcher(root:, command:, paths:, interval:)
      @started_watcher_command = command
      @started_watcher_paths = paths
      @started_watcher_interval = interval
      0
    end

    def with_foreground_watcher(root:, command:, paths:, interval:)
      @started_foreground_watch_command = command
      yield
    end
  end

  class FakeWatchManager
    attr_reader :started_command, :started_paths, :started_interval

    def start_daemon(command, paths:, interval:)
      @started_command = command
      @started_paths = paths
      @started_interval = interval
      456
    end

    def stop
      @stop_called = true
      true
    end

    def stop_called
      @stop_called == true
    end
  end

  class FakeManager
    attr_reader :log_path, :started_command, :started_env, :stop_force
    attr_accessor :status

    def initialize(root)
      @log_path = File.join(root, ".sjr", "app.log")
      @status = :running
    end

    def start_daemon(command, env: {})
      @started_command = command
      @started_env = env
      123
    end

    def stop(force: false)
      @stop_called = true
      @stop_force = force
      true
    end

    def stop_called
      @stop_called == true
    end
  end
end
