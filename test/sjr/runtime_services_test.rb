# frozen_string_literal: true

require 'test_helper'
require 'tmpdir'
require 'fileutils'

class SJRRuntimeServicesTest < Minitest::Test
  Project = Struct.new(:root, :config_path, :type, keyword_init: true)

  def test_status_returns_structured_app_and_watch_state
    Dir.mktmpdir do |dir|
      deps = FakeDependencies.new(root: dir)
      deps.app_manager.status = :running
      deps.watch_manager_instance.status = :stopped

      result = SJR::Services::StatusService.new(project_root: dir, dependencies: deps).call

      assert_equal true, result[:ok]
      assert_equal 'running', result[:data][:app][:status]
      assert_equal 123, result[:data][:app][:pid]
      assert_equal [8081], result[:data][:app][:listening_ports]
      assert_equal 'stopped', result[:data][:watch][:status]
      assert_equal File.join(dir, 'sjr.toml'), result[:data][:config][:path]
    end
  end

  def test_logs_returns_filtered_lines_for_watch_target
    Dir.mktmpdir do |dir|
      deps = FakeDependencies.new(root: dir)
      FileUtils.mkdir_p(File.dirname(deps.watch_manager_instance.log_path))
      File.write(deps.watch_manager_instance.log_path, "INFO warmup\nERROR boom\n")

      result = SJR::Services::LogsService.new(project_root: dir, target: 'watch', tail: 1, level: 'ERROR',
                                              dependencies: deps).call

      assert_equal true, result[:ok]
      assert_equal ['ERROR boom'], result[:data][:lines]
      assert_equal deps.watch_manager_instance.log_path, result[:data][:log_path]
    end
  end

  def test_start_uses_inferred_watch_paths_when_not_configured
    Dir.mktmpdir do |dir|
      deps = FakeDependencies.new(root: dir)
      inference = lambda { |*|
        { ok: true,
          data: { inferred: true, project_type: :maven,
                  paths: ['zxkj-server/src/main/java', 'zxkj-server/src/main/resources'] } }
      }

      result = SJR::Services::StartService.new(
        project_root: dir,
        watch: true,
        dependencies: deps,
        watch_inference: inference
      ).call

      assert_equal true, result[:ok]
      assert_equal true, result[:data][:app][:started]
      assert_equal ['zxkj-server/src/main/java', 'zxkj-server/src/main/resources'],
                   deps.watch_manager_instance.started_paths
      assert_equal true, result[:data][:watch][:inferred]
      assert_equal true, result[:data][:watch][:started]
    end
  end

  def test_start_passes_dotenv_and_config_to_build_app_and_watcher
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, '.env'), "DOTENV_ONLY=file\nPRECEDENCE=dotenv\n")
      deps = FakeDependencies.new(root: dir)
      deps.config.env = { 'PRECEDENCE' => 'configured' }
      deps.config.watch_enabled = true
      inference = ->(*) { { ok: true, data: { inferred: true, project_type: :maven, paths: ['src/main/java'] } } }

      result = SJR::Services::StartService.new(
        project_root: dir,
        dependencies: deps,
        watch_inference: inference
      ).call

      expected = { 'DOTENV_ONLY' => 'file', 'PRECEDENCE' => 'configured' }
      assert_equal true, result[:ok]
      assert_equal expected, deps.ran_command_env
      assert_equal expected, deps.app_manager.started_env
      assert_equal expected, deps.watch_manager_instance.started_env
      assert_equal 'file', deps.java_env['DOTENV_ONLY']
      assert_equal 'configured', deps.java_env['PRECEDENCE']
      assert_equal expected, deps.jrebel_env.slice('DOTENV_ONLY', 'PRECEDENCE')
    end
  end

  def test_start_enables_watch_automatically_when_jrebel_enabled
    Dir.mktmpdir do |dir|
      deps = FakeDependencies.new(root: dir)
      deps.config.jrebel_enabled = true
      File.write(File.join(dir, 'pom.xml'), '<project><modules><module>zxkj-server</module></modules></project>')
      FileUtils.mkdir_p(File.join(dir, 'zxkj-server/src/main/java'))
      File.write(File.join(dir, 'zxkj-server/pom.xml'), '<project/>')
      inference = lambda { |*|
        { ok: true,
          data: { inferred: true, project_type: :maven,
                  paths: ['zxkj-server/src/main/java', 'zxkj-server/src/main/resources'] } }
      }

      result = SJR::Services::StartService.new(
        project_root: dir,
        dependencies: deps,
        watch_inference: inference
      ).call

      assert_equal true, result[:ok]
      assert_equal true, result[:data][:watch][:started]
      mapping = REXML::Document.new(File.read(File.join(dir, 'zxkj-server/target/classes/rebel.xml')))
      assert_equal File.join(dir, 'zxkj-server/target/classes'), mapping.root.elements['classpath/dir']['name']
      assert_equal '**/*.class', mapping.root.elements['classpath/dir/include']['name']
      assert_equal ['zxkj-server/src/main/java', 'zxkj-server/src/main/resources'],
                   deps.watch_manager_instance.started_paths
    end
  end

  def test_stop_requires_confirm
    Dir.mktmpdir do |dir|
      deps = FakeDependencies.new(root: dir)

      result = SJR::Services::StopService.new(project_root: dir, dependencies: deps).call

      assert_equal false, result[:ok]
      assert_equal 'CONFIRM_REQUIRED', result[:error][:code]
    end
  end

  def test_stop_returns_an_error_when_app_does_not_exit
    Dir.mktmpdir do |dir|
      deps = FakeDependencies.new(root: dir)
      deps.app_manager.stop_error = SJR::ProcessShutdown::TimedOut.new('App is still running')

      result = SJR::Services::StopService.new(project_root: dir, confirm: true, dependencies: deps).call

      refute result[:ok]
      assert_equal 'STOP_TIMEOUT', result[:error][:code]
      assert_equal 'App is still running', result[:error][:message]
    end
  end

  def test_restart_stops_then_starts_app_and_watch
    Dir.mktmpdir do |dir|
      deps = FakeDependencies.new(root: dir)
      deps.config.watch_enabled = true
      inference = lambda { |*|
        { ok: true, data: { inferred: true, project_type: :maven, paths: ['src/main/java', 'src/main/resources'] } }
      }

      result = SJR::Services::RestartService.new(
        project_root: dir,
        confirm: true,
        dependencies: deps,
        watch_inference: inference
      ).call

      assert_equal true, result[:ok]
      assert_equal true, deps.app_manager.stop_called
      assert_equal true, deps.watch_manager_instance.stop_called
      assert_equal true, result[:data][:app][:restarted]
      assert_equal true, result[:data][:watch][:restarted]
    end
  end

  def test_runtime_run_command_does_not_write_command_output_to_stdio
    Dir.mktmpdir do |dir|
      runtime = SJR::Runtime.new
      command = [Gem.ruby, '-e', "STDOUT.write 'build noise'; STDERR.write 'build error'"]

      stdout, stderr = capture_subprocess_io do
        runtime.run_command(command, chdir: dir)
      end

      assert_equal '', stdout
      assert_equal '', stderr
    end
  end

  class FakeConfig
    attr_accessor :app_name, :jar, :build, :skip_tests, :daemon, :profiles, :java_opts, :app_args,
                  :env, :jrebel_enabled, :jrebel_agent_path, :pid_file, :log_file,
                  :watch_enabled, :watch_command, :watch_paths, :watch_interval,
                  :watch_debounce, :watch_pid_file, :watch_log_file

    def initialize
      @app_name = 'app'
      @jar = nil
      @build = 'auto'
      @skip_tests = true
      @daemon = true
      @profiles = nil
      @java_opts = []
      @app_args = []
      @env = {}
      @jrebel_enabled = false
      @jrebel_agent_path = nil
      @pid_file = '.sjr/app.pid'
      @log_file = '.sjr/app.log'
      @watch_enabled = false
      @watch_command = nil
      @watch_paths = ['src/main/java', 'src/main/resources']
      @watch_interval = 1.0
      @watch_debounce = 1.0
      @watch_pid_file = '.sjr/watch.pid'
      @watch_log_file = '.sjr/watch.log'
    end

    def watch_paths_configured?
      false
    end
  end

  class FakeDependencies
    attr_reader :config, :app_manager, :watch_manager_instance, :ran_command_env, :java_env, :jrebel_env

    def initialize(root:)
      @root = root
      @config = FakeConfig.new

      @app_manager = FakeProcessManager.new(File.join(root, '.sjr/app.log'), 123)
      @watch_manager_instance = FakeWatchManager.new(File.join(root, '.sjr/watch.log'), 456)
    end

    def find_project(start_dir)
      Project.new(root: start_dir, config_path: File.join(start_dir, 'sjr.toml'), type: :maven)
    end

    def load_config(_path)
      @config
    end

    def find_jar(root:, **_options)
      File.join(root, 'app.jar')
    end

    def build_command(**_options)
      ['./mvnw', 'package', '-DskipTests']
    end

    def watch_command(**_options)
      ['./mvnw', 'compile', '-DskipTests']
    end

    def resolve_jrebel(**options)
      @jrebel_env = options.fetch(:env, ENV)
      nil
    end

    def build_java_command(jar:, env: ENV, **_options)
      @java_env = env
      ['java', '-jar', jar]
    end

    def process_manager(**_options)
      @app_manager
    end

    def watch_manager(**_options)
      @watch_manager_instance
    end

    def run_command(command, env: {}, **_options)
      @ran_command = command
      @ran_command_env = env
      true
    end
  end

  class FakeProcessManager
    attr_reader :log_path, :started_command, :started_env
    attr_accessor :status, :stop_error

    def initialize(log_path, pid)
      @log_path = log_path
      @pid = pid
      @status = :stopped
    end

    def running?
      @status == :running
    end

    def start_daemon(command, env: {})
      @started_command = command
      @started_env = env
      @status = :running
      @pid
    end

    def status_details
      { status: @status, pid: @pid, listening_ports: [8081] }
    end

    def stop(**_options)
      raise @stop_error if @stop_error

      @stop_called = true
      @status = :stopped
      true
    end

    def stop_called
      @stop_called == true
    end
  end

  class FakeWatchManager
    attr_reader :log_path, :started_command, :started_paths, :started_env, :started_backend
    attr_accessor :status

    def initialize(log_path, pid)
      @log_path = log_path
      @pid = pid
      @status = :stopped
    end

    def running?
      @status == :running
    end

    def start_daemon(command, paths:, env: {}, backend: 'sjr_polling', **_options)
      @started_command = command
      @started_paths = paths
      @started_env = env
      @started_backend = backend
      @status = :running
      @pid
    end

    def stop(**_options)
      @stop_called = true
      @status = :stopped
      true
    end

    def stop_called
      @stop_called == true
    end
  end
end
