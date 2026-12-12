# frozen_string_literal: true

require 'test_helper'
require 'fileutils'
require 'stringio'
require 'tmpdir'

class SJRCLITest < Minitest::Test
  def test_unknown_command_returns_error
    result = run_cli(['nope'])

    assert_equal 1, result.exit_code
    assert_includes result.stderr.string, 'Unknown command'
  end

  def test_help_lists_commands
    result = run_cli(['--help'])

    assert_equal 0, result.exit_code
    %w[start stop restart list inspect status logs init update version mcp].each do |command|
      assert_includes result.stdout.string, command
    end
  end

  def test_version_prints_current_version
    result = run_cli(['version'])

    assert_equal 0, result.exit_code
    assert_equal "smart-java-run #{SJR::VERSION}\n", result.stdout.string
    assert_empty result.stderr.string
  end

  def test_mcp_runs_server
    deps = FakeDependencies.new(root: Dir.pwd)
    result = run_cli(['mcp'], deps:)

    assert_equal 0, result.exit_code
    assert_equal true, deps.mcp_server_started
  end

  def test_init_writes_default_config_and_prints_mise_snippet
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'mise.toml'), '')
      result = run_cli(['init'], start_dir: dir)

      assert_equal 0, result.exit_code
      assert File.file?(File.join(dir, 'sjr.toml'))
      assert_includes result.stdout.string, 'mise'
      contents = File.read(File.join(dir, 'sjr.toml'))
      assert_includes contents, '[app]'
      assert_includes contents, 'agent_path = ""'
      refute_includes contents, 'Application\\ Support'
    end
  end

  def test_update_adds_missing_config_keys_without_overwriting_existing_values
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'sjr.toml'), <<~TOML)
        [app]
        name = "orders"
        build = "auto"

        [run]
        daemon = false
      TOML

      result = run_cli(['update'], start_dir: dir)
      contents = File.read(File.join(dir, 'sjr.toml'))

      assert_equal 0, result.exit_code
      assert_includes contents, 'name = "orders"'
      assert_includes contents, 'daemon = false'
      assert_includes contents, 'skip_tests = true'
      assert_includes contents, 'java_opts = ""'
      assert_includes contents, 'app_args = ""'
      assert_includes contents, '[env]'
      assert_includes contents, '[jrebel]'
      assert_includes contents, 'enabled = false'
      assert_includes contents, 'agent_path = ""'
      assert_includes contents, '[paths]'
      assert_includes contents, 'pid_file = ".sjr/app.pid"'
      assert_includes contents, 'log_file = ".sjr/app.log"'
      refute_includes contents, '[watch]'
      assert_includes result.stdout.string, 'Added app.skip_tests'
      assert_includes result.stdout.string, 'Added run.java_opts'
      assert_includes result.stdout.string, 'Added jrebel.agent_path'
    end
  end

  def test_update_accepts_top_level_jrebel_shortcut
    Dir.mktmpdir do |dir|
      write_config(dir, "jrebel = true\n")

      result = run_cli(['update'], start_dir: dir)

      contents = File.read(File.join(dir, 'sjr.toml'))
      assert_equal 0, result.exit_code
      assert_includes contents, "jrebel = true\n"
      refute_includes contents, "[jrebel]\n"
    end
  end

  def test_update_reports_up_to_date_config_without_rewriting
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'sjr.toml'), SJR::CLI::DEFAULT_CONFIG)
      before = File.read(File.join(dir, 'sjr.toml'))

      result = run_cli(['update'], start_dir: dir)

      assert_equal 0, result.exit_code
      assert_equal before, File.read(File.join(dir, 'sjr.toml'))
      assert_includes result.stdout.string, 'sjr.toml is up to date'
    end
  end

  def test_update_requires_existing_config
    Dir.mktmpdir do |dir|
      result = run_cli(['update'], start_dir: dir)

      assert_equal 1, result.exit_code
      assert_includes result.stderr.string, 'No sjr.toml found'
    end
  end

  def test_start_daemon_builds_and_starts_process
    Dir.mktmpdir do |dir|
      write_project(dir)
      deps = FakeDependencies.new(root: dir)
      result = run_cli(['start', '--daemon', '--jrebel', '--profile', 'dev', '--jar', 'custom.jar'], start_dir: dir,
                                                                                                     deps:)

      assert_equal 0, result.exit_code
      assert_equal ['./mvnw', 'package', '-DskipTests'], deps.ran_command
      assert_equal true, deps.build_skip_tests
      assert_equal 'custom.jar', deps.jar_request[:explicit]
      assert deps.jrebel_request[:enabled]
      assert_equal 'dev', deps.command_request[:profile]
      assert_equal ['java', '-jar', deps.jar_path], deps.manager.started_command
      assert_includes result.stdout.string, 'Started'
    end
  end

  def test_start_builds_before_finding_detected_jar
    Dir.mktmpdir do |dir|
      write_project(dir, jar: false)
      deps = FakeDependencies.new(root: dir, jar_available: false)
      result = run_cli(['start', '--daemon'], start_dir: dir, deps:)

      assert_equal 0, result.exit_code
      assert_equal ['./mvnw', 'package', '-DskipTests'], deps.ran_command
      assert_equal ['java', '-jar', deps.jar_path], deps.manager.started_command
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
      result = run_cli(['start', '--foreground'], start_dir: dir, deps:)

      assert_equal 0, result.exit_code
      assert_equal ['java', '-jar', deps.jar_path], deps.ran_foreground
      assert_equal({ 'SPRING_PROFILES_ACTIVE' => 'local', 'APP_ENV' => 'test' }, deps.ran_foreground_env)
    end
  end

  def test_start_daemon_refuses_when_app_is_already_running
    Dir.mktmpdir do |dir|
      write_project(dir)
      deps = FakeDependencies.new(root: dir)
      deps.manager.status = :running

      result = run_cli(['start', '--daemon'], start_dir: dir, deps:)

      assert_equal 1, result.exit_code
      assert_includes result.stderr.string, 'already running'
      assert_nil deps.manager.started_command
      assert_nil deps.ran_command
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
      result = run_cli(['start', '--daemon'], start_dir: dir, deps:)

      assert_equal 0, result.exit_code
      assert_equal({ 'SPRING_PROFILES_ACTIVE' => 'daemon' }, deps.manager.started_env)
    end
  end

  def test_start_merges_dotenv_and_config_for_build_app_and_daemon_watcher
    Dir.mktmpdir do |dir|
      write_project(dir)
      File.write(File.join(dir, '.env'), "DOTENV_ONLY=file\nPRECEDENCE=dotenv\n")
      write_config(dir, <<~TOML)
        [env]
        PRECEDENCE = "configured"
      TOML
      deps = FakeDependencies.new(root: dir)

      result = run_cli(['start', '--daemon', '--watch'], start_dir: dir, deps:)

      expected = { 'DOTENV_ONLY' => 'file', 'PRECEDENCE' => 'configured' }
      assert_equal 0, result.exit_code
      assert_equal expected, deps.ran_command_env
      assert_equal expected, deps.manager.started_env
      assert_equal expected, deps.watch_manager.started_env
      assert_equal 'file', deps.command_request[:env]['DOTENV_ONLY']
      assert_equal 'configured', deps.command_request[:env]['PRECEDENCE']
      assert_equal expected, deps.jrebel_env.slice('DOTENV_ONLY', 'PRECEDENCE')
    end
  end

  def test_stop_passes_force_option
    Dir.mktmpdir do |dir|
      write_project(dir)
      deps = FakeDependencies.new(root: dir)
      result = run_cli(['stop', '--force'], start_dir: dir, deps:)

      assert_equal 0, result.exit_code
      assert_equal true, deps.manager.stop_force
      assert_equal true, deps.watch_manager.stop_force
      assert_includes result.stdout.string, 'Stopped'
    end
  end

  def test_stop_uses_last_known_jar_when_current_jar_detection_fails
    Dir.mktmpdir do |dir|
      write_project(dir)
      deps = FakeDependencies.new(root: dir, jar_available: false)
      result = run_cli(['stop'], start_dir: dir, deps:)

      assert_equal 0, result.exit_code
      assert_equal true, deps.manager.stop_called
      assert_nil deps.manager_jar
      assert_includes result.stdout.string, 'Stopped'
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
      result = run_cli(['restart'], start_dir: dir, deps:)

      assert_equal 0, result.exit_code
      assert_equal true, deps.manager.stop_called
      assert_equal false, deps.manager.stop_force
      assert_equal true, deps.watch_manager.stop_called
      assert_equal ['java', '-jar', deps.jar_path], deps.manager.started_command
      assert_equal({ 'APP_ENV' => 'restart' }, deps.manager.started_env)
    end
  end

  def test_stop_does_not_report_not_running_when_process_stop_times_out
    Dir.mktmpdir do |dir|
      write_project(dir)
      write_config(dir, "[app]\n")
      deps = FakeDependencies.new(root: dir)
      deps.manager.status = :running
      deps.manager.stop_error = SJR::ProcessShutdown::TimedOut.new('App is still running; stop timed out')

      result = run_cli(['stop'], start_dir: dir, deps:)

      assert_equal 1, result.exit_code
      assert_includes result.stderr.string, 'still running'
      refute_includes result.stdout.string, 'Not running'
    end
  end

  def test_restart_aborts_when_watcher_does_not_stop
    Dir.mktmpdir do |dir|
      write_project(dir)
      deps = FakeDependencies.new(root: dir)
      deps.watch_manager.stop_error = SJR::ProcessShutdown::TimedOut.new('Watcher is still running')

      result = run_cli(['restart'], start_dir: dir, deps:)

      assert_equal 1, result.exit_code
      assert_includes result.stderr.string, 'Building app before restart'
      assert_includes result.stderr.string, 'Restart aborted: Watcher is still running'
      assert_nil deps.manager.started_command
    end
  end

  def test_restart_leaves_processes_alone_when_build_fails
    Dir.mktmpdir do |dir|
      write_project(dir)
      deps = FakeDependencies.new(root: dir)
      deps.build_result = false

      result = run_cli(['restart'], start_dir: dir, deps:)

      assert_equal 1, result.exit_code
      assert_includes result.stderr.string, 'Build failed'
      refute deps.manager.stop_called
      refute deps.watch_manager.stop_called
      assert_nil deps.manager.started_command
    end
  end

  def test_status_reports_process_state
    Dir.mktmpdir do |dir|
      write_project(dir)
      deps = FakeDependencies.new(root: dir)
      deps.manager.status = :running

      status = run_cli(['status'], start_dir: dir, deps:)

      assert_equal 0, status.exit_code
      assert_equal "running\nPID: 123\nListening TCP ports: 8081, 9000\n", status.stdout.string
      deps.manager.listening_ports = nil
      assert_includes run_cli(['status'], start_dir: dir, deps:).stdout.string, 'unavailable (check lsof)'
    end
  end

  def test_list_reports_configured_projects_and_statuses_without_building
    Dir.mktmpdir do |dir|
      write_project(dir)
      write_config(dir, <<~TOML)
        [app]
        name = "orders"

        [run]
        app_args = "--server.port=8081"
      TOML
      nested = File.join(dir, 'nested')
      FileUtils.mkdir_p(nested)
      write_project(nested)
      write_config(nested, <<~TOML)
        [app]
        name = "billing"
      TOML
      deps = FakeDependencies.new(root: dir)
      deps.manager.status = :running
      deps.watch_manager.status = :running

      result = run_cli(['list'], start_dir: dir, deps:)

      assert_equal 0, result.exit_code
      assert_empty result.stderr.string
      assert_includes result.stdout.string, "NAME\tSTATUS\tWATCH\tPORT\tPID\tJAR\tROOT"
      assert_includes result.stdout.string, "orders\trunning\trunning\t8081,9000\t123"
      assert_includes result.stdout.string, "billing\trunning\trunning\t8081,9000\t123"
      assert_nil deps.ran_command
    end
  end

  def test_global_list_reports_all_projects_with_ports_and_pids
    deps = FakeDependencies.new(root: Dir.pwd)
    deps.global_entries = [
      { pid: 123, type: 'app', name: 'orders', status: :running, root: '/workspace/orders',
        jar: '/workspace/orders/target/orders.jar', listening_ports: [8080, 9000] },
      { pid: 124, type: 'watch', name: 'orders', status: :running, root: '/workspace/orders', jar: nil }
    ]

    result = run_cli(['list', '--global'], deps:)

    assert_equal 0, result.exit_code
    assert_includes result.stdout.string, "NAME\tSTATUS\tWATCH\tPORT\tPID\tJAR\tROOT"
    assert_includes result.stdout.string, "orders\trunning\trunning\t8080,9000\t123\ttarget/orders.jar\t/workspace/orders"
  end

  def test_global_list_shows_registered_stopped_projects_and_supports_json_and_prune
    Dir.mktmpdir do |dir|
      stopped_dir = File.join(dir, 'billing')
      deleted_dir = File.join(dir, 'removed')
      FileUtils.mkdir_p([stopped_dir, deleted_dir])
      write_project(stopped_dir)
      write_config(stopped_dir, <<~TOML)
        [app]
        name = "billing"

        [env]
        SERVER_PORT = "8082"
      TOML

      registry = SJR::ProjectRegistry.new(path: File.join(dir, 'projects.json'))
      registry.register(stopped_dir, name: 'billing')
      registry.register(deleted_dir, name: 'removed')
      FileUtils.rm_rf(deleted_dir)

      deps = FakeDependencies.new(root: dir, project_registry: registry)
      deps.manager.status = :stopped

      text_result = run_cli(['list', '-g', '--prune'], start_dir: dir, deps:)
      assert_equal 0, text_result.exit_code
      assert_includes text_result.stdout.string, "billing\tstopped\tstopped\t8082\t-\t"
      assert_includes text_result.stderr.string, 'Pruned 1 missing project(s)'

      json_result = run_cli(['list', '--all', '--format', 'json'], start_dir: dir, deps:)
      assert_equal 0, json_result.exit_code
      parsed = JSON.parse(json_result.stdout.string)
      assert_equal true, parsed['ok']
      assert_equal 'global', parsed.dig('data', 'scope')
      assert_equal 1, parsed.dig('data', 'summary', 'total')
      assert_equal [8082], parsed.dig('data', 'projects', 0, 'ports')
      assert_equal 'configured', parsed.dig('data', 'projects', 0, 'port_source')

      running_only = run_cli(['list', '--global', '--running'], start_dir: dir, deps:)
      assert_equal 0, running_only.exit_code
      assert_includes running_only.stdout.string, 'No running SJR projects found'
    end
  end

  def test_list_formats_configured_port_fallback_while_running
    Dir.mktmpdir do |dir|
      write_project(dir)
      write_config(dir, <<~TOML)
        [app]
        name = "orders"

        [run]
        app_args = "--server.port=8081"
      TOML
      deps = FakeDependencies.new(root: dir)
      deps.manager.status = :running
      deps.manager.listening_ports = []

      result = run_cli(['list'], start_dir: dir, deps:)

      assert_equal 0, result.exit_code
      assert_includes result.stdout.string, "orders\trunning\tstopped\t8081 (cfg)\t123"
    end
  end

  def test_init_and_status_register_project_in_registry
    Dir.mktmpdir do |dir|
      registry = SJR::ProjectRegistry.new(path: File.join(dir, 'projects.json'))
      project_dir = File.join(dir, 'orders')
      FileUtils.mkdir_p(project_dir)
      deps = FakeDependencies.new(root: project_dir, project_registry: registry)

      assert_equal 0, run_cli(['init'], start_dir: project_dir, deps:).exit_code
      assert_equal [File.realpath(project_dir)], registry.roots

      write_config(project_dir, "[app]\nname = \"orders\"\n")
      assert_equal 0, run_cli(['status'], start_dir: project_dir, deps:).exit_code
      assert_equal 'orders', registry.entries.first[:name]
    end
  end

  def test_list_accepts_a_directory_argument_and_reports_when_empty
    Dir.mktmpdir do |dir|
      result = run_cli(['list', dir], start_dir: Dir.pwd, deps: FakeDependencies.new(root: dir))

      assert_equal 0, result.exit_code
      assert_includes result.stdout.string, "No SJR projects found under #{dir}"
    end
  end

  def test_logs_prints_log_contents
    Dir.mktmpdir do |dir|
      write_project(dir)
      deps = FakeDependencies.new(root: dir)
      FileUtils.mkdir_p(File.dirname(deps.manager.log_path))
      File.write(deps.manager.log_path, "INFO started\nERROR failed\n")

      logs = run_cli(['logs'], start_dir: dir, deps:)

      assert_equal 0, logs.exit_code
      assert_equal "INFO started\nERROR failed\n", logs.stdout.string
    end
  end

  def test_logs_tails_last_lines_after_level_filter
    Dir.mktmpdir do |dir|
      write_project(dir)
      deps = FakeDependencies.new(root: dir)
      FileUtils.mkdir_p(File.dirname(deps.manager.log_path))
      File.write(deps.manager.log_path, <<~LOG)
        ERROR first
        INFO skipped
        error second
        WARN skipped
        ERROR third
      LOG

      logs = run_cli(['logs', '--tail', '2', '--level', 'ERROR'], start_dir: dir, deps:)

      assert_equal 0, logs.exit_code
      assert_equal "error second\nERROR third\n", logs.stdout.string
    end
  end

  def test_logs_follow_runs_tail_command
    Dir.mktmpdir do |dir|
      write_project(dir)
      deps = FakeDependencies.new(root: dir)
      FileUtils.mkdir_p(File.dirname(deps.manager.log_path))
      File.write(deps.manager.log_path, "INFO started\n")

      logs = run_cli(['logs', '--follow', '--tail', '20'], start_dir: dir, deps:)

      assert_equal 0, logs.exit_code
      assert_equal ['tail', '-n', '20', '-f', deps.manager.log_path], deps.ran_attached
    end
  end

  def test_start_daemon_refuses_when_watcher_is_already_running
    Dir.mktmpdir do |dir|
      write_project(dir)
      write_config(dir, <<~TOML)
        [watch]
        enabled = true
      TOML
      deps = FakeDependencies.new(root: dir)
      deps.watch_manager.status = :running

      result = run_cli(['start', '--daemon'], start_dir: dir, deps:)

      assert_equal 1, result.exit_code
      assert_includes result.stderr.string, 'watcher'
      assert_nil deps.manager.started_command
      assert_nil deps.watch_manager.started_command
    end
  end

  def test_start_watch_starts_watcher_in_daemon_mode
    Dir.mktmpdir do |dir|
      write_project(dir)
      deps = FakeDependencies.new(root: dir)
      result = run_cli(['start', '--daemon', '--watch'], start_dir: dir, deps:)

      assert_equal 0, result.exit_code
      assert_equal ['./mvnw', 'compile', '-DskipTests'], deps.watch_command_request
      assert_equal ['./mvnw', 'compile', '-DskipTests'], deps.watch_manager.started_command
      assert_equal ['src/main/java', 'src/main/resources'], deps.watch_manager.started_paths
      assert_equal 1.0, deps.watch_manager.started_debounce
      assert_includes result.stdout.string, 'Started watcher'
    end
  end

  def test_start_with_jrebel_automatically_starts_watcher
    Dir.mktmpdir do |dir|
      write_project(dir)
      deps = FakeDependencies.new(root: dir)

      result = run_cli(['start', '--daemon', '--jrebel'], start_dir: dir, deps:)

      assert_equal 0, result.exit_code
      assert_equal({ enabled: true, agent_path: nil }, deps.jrebel_request)
      assert_equal ['./mvnw', 'compile', '-DskipTests'], deps.watch_manager.started_command
      assert_equal ['src/main/java', 'src/main/resources'], deps.watch_manager.started_paths
      assert_equal 1.0, deps.watch_manager.started_debounce
      assert_includes result.stdout.string, 'Started watcher'
    end
  end

  def test_start_watch_rejects_dangerous_paths
    Dir.mktmpdir do |dir|
      write_project(dir)
      write_config(dir, <<~TOML)
        [watch]
        enabled = true
        paths = ["src/main/java", "target/classes"]
      TOML
      deps = FakeDependencies.new(root: dir)

      result = run_cli(['start', '--daemon'], start_dir: dir, deps:)

      assert_equal 1, result.exit_code
      assert_includes result.stderr.string, 'target/classes'
      assert_nil deps.watch_manager.started_command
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
      result = run_cli(['start', '--daemon'], start_dir: dir, deps:)

      assert_equal 0, result.exit_code
      assert_equal %w[mvn compile], deps.watch_manager.started_command
    end
  end

  def test_stop_stops_watcher
    Dir.mktmpdir do |dir|
      write_project(dir)
      deps = FakeDependencies.new(root: dir)
      result = run_cli(['stop'], start_dir: dir, deps:)

      assert_equal 0, result.exit_code
      assert_equal true, deps.watch_manager.stop_called
    end
  end

  def test_internal_watcher_command_runs_watcher
    Dir.mktmpdir do |dir|
      deps = FakeDependencies.new(root: dir)
      result = run_cli([
                         'watcher',
                         '--command', "mvn\u0000compile",
                         '--paths', "src/main/java\u0000src/main/resources",
                         '--interval', '0.1',
                         '--debounce', '10.0'
                       ], start_dir: dir, deps:)

      assert_equal 0, result.exit_code
      assert_equal %w[mvn compile], deps.started_watcher_command
      assert_equal ['src/main/java', 'src/main/resources'], deps.started_watcher_paths
      assert_equal 0.1, deps.started_watcher_interval
      assert_equal 10.0, deps.started_watcher_debounce
    end
  end

  def test_internal_watcher_accepts_literal_unicode_escape_separator_from_daemon
    Dir.mktmpdir do |dir|
      deps = FakeDependencies.new(root: dir)
      result = run_cli([
                         'watcher',
                         '--command', 'mvn\\u0000compile',
                         '--paths', 'src/main/java\\u0000src/main/resources',
                         '--interval', '0.1',
                         '--debounce', '10.0'
                       ], start_dir: dir, deps:)

      assert_equal 0, result.exit_code
      assert_equal %w[mvn compile], deps.started_watcher_command
      assert_equal ['src/main/java', 'src/main/resources'], deps.started_watcher_paths
    end
  end

  def test_start_watch_foreground_runs_foreground_with_watch
    Dir.mktmpdir do |dir|
      write_project(dir)
      File.write(File.join(dir, '.env'), "WATCH_ENV=foreground\n")
      deps = FakeDependencies.new(root: dir)
      result = run_cli(['start', '--foreground', '--watch'], start_dir: dir, deps:)

      assert_equal 0, result.exit_code
      assert_equal ['./mvnw', 'compile', '-DskipTests'], deps.started_foreground_watch_command
      assert_equal 1.0, deps.started_foreground_watch_debounce
      assert_equal({ 'WATCH_ENV' => 'foreground' }, deps.started_foreground_watch_env)
      assert_equal ['java', '-jar', deps.jar_path], deps.ran_foreground
      assert_equal({ 'WATCH_ENV' => 'foreground' }, deps.ran_foreground_env)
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
    File.write(File.join(dir, 'pom.xml'), '<project />')
    File.write(File.join(dir, 'mvnw'), "#!/bin/sh\n")
    File.write(File.join(dir, 'app.jar'), 'jar') if jar
  end

  def write_config(dir, contents)
    File.write(File.join(dir, 'sjr.toml'), contents)
  end

  class FakeDependencies
    attr_reader :jar_path, :manager, :jar_request, :jrebel_request, :jrebel_env, :command_request,
                :ran_command, :ran_command_env, :ran_foreground, :ran_foreground_env, :build_skip_tests,
                :watch_command_request, :started_watcher_command,
                :started_watcher_paths, :started_watcher_interval, :started_watcher_debounce,
                :started_foreground_watch_command, :started_foreground_watch_debounce,
                :started_foreground_watch_env,
                :ran_attached, :manager_jar, :mcp_server_started
    attr_accessor :global_entries, :build_result, :project_registry

    def initialize(root:, jar_available: true, project_registry: nil)
      @root = root
      @jar_path = File.join(root, 'app.jar')
      @jar_available = jar_available
      @build_result = true
      @project_registry = project_registry
      @manager = FakeManager.new(root)
      @watch_manager = FakeWatchManager.new
    end

    def register_project(root, name: nil)
      @project_registry&.register(root, name:)
    end

    def find_project(start_dir)
      config_path = File.join(start_dir, 'sjr.toml')
      SJR::Project.new(root: start_dir, config_path: File.exist?(config_path) ? config_path : nil, type: :maven)
    end

    def find_projects(start_dir)
      SJR::Project.find_all(start_dir)
    end

    def global_processes
      @global_entries || []
    end

    def load_config(path)
      SJR::Config.load(path)
    end

    def find_jar(explicit_jar:, config_jar:, **_options)
      @jar_request = { explicit: explicit_jar, config: config_jar }
      @jar_available ? @jar_path : nil
    end

    def build_command(skip_tests: true, **_options)
      @build_skip_tests = skip_tests
      ['./mvnw', 'package', '-DskipTests']
    end

    def resolve_jrebel(enabled:, agent_path:, env: ENV)
      @jrebel_request = { enabled:, agent_path: }
      @jrebel_env = env
      enabled ? '/tools/jrebel.jar' : nil
    end

    def build_java_command(jar:, java_opts:, app_args:, profile:, jrebel_agent:, env: ENV)
      @command_request = { jar:, java_opts:, app_args:, profile:, jrebel_agent:, env: }
      ['java', '-jar', jar]
    end

    def process_manager(jar:, **_options)
      @manager_jar = jar
      @manager
    end

    def watch_command(**_options)
      @watch_command_request = ['./mvnw', 'compile', '-DskipTests']
    end

    def watch_manager(**_options)
      @watch_manager
    end

    def watch_inference(**_options)
      { ok: true, data: { paths: ['src/main/java', 'src/main/resources'] } }
    end

    def run_command(command, env: {}, **_options)
      @ran_command = command
      @ran_command_env = env
      @jar_available = true if @build_result
      @build_result
    end

    def run_foreground(command, env: {}, **_options)
      @ran_foreground = command
      @ran_foreground_env = env
      0
    end

    def run_mcp_server
      @mcp_server_started = true
      0
    end

    def run_attached(command, **_options)
      @ran_attached = command
      0
    end

    def run_watcher(command:, paths:, interval:, debounce:, **_options)
      @started_watcher_command = command
      @started_watcher_paths = paths
      @started_watcher_interval = interval
      @started_watcher_debounce = debounce
      0
    end

    def with_foreground_watcher(command:, debounce:, env: {}, **_options)
      @started_foreground_watch_command = command
      @started_foreground_watch_debounce = debounce
      @started_foreground_watch_env = env
      yield
    end
  end

  class FakeWatchManager
    attr_reader :started_command, :started_paths, :started_interval, :started_debounce, :started_env, :started_backend,
                :stop_force
    attr_accessor :status, :stop_error

    def initialize
      @status = :stopped
    end

    def start_daemon(command, paths:, interval:, debounce:, env: {}, backend: 'sjr_polling')
      @started_command = command
      @started_paths = paths
      @started_interval = interval
      @started_debounce = debounce
      @started_env = env
      @started_backend = backend
      456
    end

    def running?
      @status == :running
    end

    def stop(force: false)
      @stop_called = true
      @stop_force = force
      raise @stop_error if @stop_error

      true
    end

    def stop_called
      @stop_called == true
    end
  end

  class FakeManager
    attr_reader :log_path, :started_command, :started_env, :stop_force
    attr_accessor :stop_error, :status, :listening_ports

    def initialize(root)
      @log_path = File.join(root, '.sjr', 'app.log')
      @status = :stopped
      @listening_ports = [8081, 9000]
    end

    def status_details
      { status: @status, pid: 123, listening_ports: @listening_ports }
    end

    def running?
      @status == :running
    end

    def start_daemon(command, env: {})
      @started_command = command
      @started_env = env
      123
    end

    def stop(force: false)
      @stop_called = true
      @stop_force = force
      raise @stop_error if @stop_error

      true
    end

    def stop_called
      @stop_called == true
    end
  end
end
