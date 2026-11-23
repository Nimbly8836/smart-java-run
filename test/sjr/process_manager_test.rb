# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "tmpdir"

class SJRProcessManagerTest < Minitest::Test
  def test_stale_pid_is_not_running
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      manager = manager(dir, pid_file:, helper: FakeProcessHelper.new)

      refute manager.running?
      assert_equal :stale, manager.status
    end
  end

  def test_active_pid_with_expected_jar_is_running
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      helper = FakeProcessHelper.new(alive_pids: [123], commands: { 123 => "java -jar #{File.join(dir, "app.jar")}" })
      manager = manager(dir, pid_file:, helper:)

      assert manager.running?
      assert_equal :running, manager.status
    end
  end

  def test_legacy_pid_without_sidecar_uses_constructor_jar_for_running_status
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      jar_file = "#{pid_file}.jar"
      current_jar = File.join(dir, "app.jar")
      helper = FakeProcessHelper.new(alive_pids: [123], commands: { 123 => "java -jar #{current_jar}" })
      manager = manager(dir, pid_file:, helper:, jar: current_jar)

      refute File.exist?(jar_file)
      assert manager.running?
      assert_equal :running, manager.status
    end
  end

  def test_live_pid_with_empty_command_line_has_unknown_status
    assert_unknown_status_for(command: "")
  end

  def test_live_pid_with_command_inspection_error_has_unknown_status
    assert_unknown_status_for(command: RuntimeError.new("ps unavailable"))
  end

  def test_live_pid_without_any_expected_jar_has_unknown_status
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      helper = FakeProcessHelper.new(alive_pids: [123], commands: { 123 => "java -jar app.jar" })
      manager = manager(dir, pid_file:, helper:, jar: nil)

      assert_equal :unknown, manager.status
    end
  end

  def test_running_uses_recorded_jar_when_current_jar_differs
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      recorded_jar = File.join(dir, "old.jar")
      File.write("#{pid_file}.jar", recorded_jar)
      helper = FakeProcessHelper.new(alive_pids: [123], commands: { 123 => "java -jar #{recorded_jar}" })
      manager = manager(dir, pid_file:, helper:, jar: File.join(dir, "new.jar"))

      assert manager.running?
    end
  end

  def test_recorded_jar_excludes_live_process_matching_only_current_jar
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      recorded_jar = File.join(dir, "old.jar")
      current_jar = File.join(dir, "new.jar")
      File.write("#{pid_file}.jar", recorded_jar)
      helper = FakeProcessHelper.new(alive_pids: [123], commands: { 123 => "java -jar #{current_jar}" })
      manager = manager(dir, pid_file:, helper:, jar: current_jar)

      refute manager.running?
      assert_equal :stale, manager.status
      error = assert_raises(SJR::ProcessManager::UnsafeProcess) { manager.stop }

      assert_includes error.message, recorded_jar
      assert_empty helper.kills
    end
  end

  def test_stop_refuses_live_pid_with_empty_command_line_and_preserves_state
    assert_unverifiable_stop_preserves_state(command: "")
  end

  def test_stop_refuses_live_pid_when_command_inspection_raises_and_preserves_state
    assert_unverifiable_stop_preserves_state(command: RuntimeError.new("ps unavailable"))
  end

  def test_stop_refuses_live_pid_without_expected_jar_and_preserves_state
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      helper = FakeProcessHelper.new(alive_pids: [123], commands: { 123 => "java -jar app.jar" })
      manager = manager(dir, pid_file:, helper:, jar: nil)

      error = assert_raises(SJR::ProcessManager::UnsafeProcess) { manager.stop }

      assert_includes error.message, "Cannot verify"
      assert_empty helper.kills
      assert File.exist?(pid_file)
    end
  end

  def test_stop_refuses_pid_whose_command_line_does_not_include_expected_jar
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      helper = FakeProcessHelper.new(alive_pids: [123], commands: { 123 => "java -jar other.jar" })
      manager = manager(dir, pid_file:, helper:)

      error = assert_raises(SJR::ProcessManager::UnsafeProcess) { manager.stop }

      assert_includes error.message, "does not appear to be"
      assert_empty helper.kills
    end
  end

  def test_start_daemon_refuses_when_process_is_already_running
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      File.write("#{pid_file}.jar", File.join(dir, "app.jar"))
      helper = FakeProcessHelper.new(alive_pids: [123], commands: { 123 => "java -jar #{File.join(dir, "app.jar")}" })
      manager = manager(dir, pid_file:, helper:)

      error = assert_raises(SJR::ProcessManager::AlreadyRunning) do
        manager.start_daemon(["java", "-jar", File.join(dir, "app.jar")])
      end

      assert_includes error.message, "already running"
      assert_nil helper.spawned_command
    end
  end

  def test_start_daemon_refuses_recorded_running_jar_when_current_jar_differs
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      recorded_jar = File.join(dir, "old.jar")
      jar_file = "#{pid_file}.jar"
      File.write(jar_file, recorded_jar)
      helper = FakeProcessHelper.new(alive_pids: [123], commands: { 123 => "java -jar #{recorded_jar}" })
      manager = manager(dir, pid_file:, helper:, jar: File.join(dir, "new.jar"))

      assert_raises(SJR::ProcessManager::AlreadyRunning) do
        manager.start_daemon(["java", "-jar", File.join(dir, "new.jar")])
      end

      assert_nil helper.spawned_command
      assert_equal "123", File.read(pid_file)
      assert_equal recorded_jar, File.read(jar_file)
    end
  end

  def test_start_daemon_refuses_unverifiable_live_pid_with_empty_command_line_and_preserves_state
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      jar_file = "#{pid_file}.jar"
      recorded_jar = File.join(dir, "app.jar")
      File.write(jar_file, recorded_jar)
      helper = FakeProcessHelper.new(alive_pids: [123], commands: { 123 => "" })
      manager = manager(dir, pid_file:, helper:)

      error = assert_raises(SJR::ProcessManager::UnsafeProcess) do
        manager.start_daemon(["java", "-jar", File.join(dir, "new.jar")])
      end

      assert_includes error.message, "Cannot verify"
      assert_nil helper.spawned_command
      assert_equal "123", File.read(pid_file)
      assert_equal recorded_jar, File.read(jar_file)
    end
  end

  def test_start_daemon_refuses_unverifiable_live_pid_when_command_inspection_raises_and_preserves_state
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      jar_file = "#{pid_file}.jar"
      recorded_jar = File.join(dir, "app.jar")
      File.write(jar_file, recorded_jar)
      helper = FakeProcessHelper.new(
        alive_pids: [123],
        commands: { 123 => RuntimeError.new("ps unavailable") }
      )
      manager = manager(dir, pid_file:, helper:)

      error = assert_raises(SJR::ProcessManager::UnsafeProcess) do
        manager.start_daemon(["java", "-jar", File.join(dir, "new.jar")])
      end

      assert_includes error.message, "Cannot verify"
      assert_nil helper.spawned_command
      assert_equal "123", File.read(pid_file)
      assert_equal recorded_jar, File.read(jar_file)
    end
  end

  def test_start_daemon_refuses_unverifiable_live_pid_without_sidecar_or_constructor_jar_and_preserves_state
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      jar_file = "#{pid_file}.jar"
      helper = FakeProcessHelper.new(alive_pids: [123], commands: { 123 => "java -jar app.jar" })
      manager = manager(dir, pid_file:, helper:, jar: nil)

      error = assert_raises(SJR::ProcessManager::UnsafeProcess) do
        manager.start_daemon(["java", "-jar", File.join(dir, "new.jar")])
      end

      assert_includes error.message, "Cannot verify"
      assert_nil helper.spawned_command
      assert_equal "123", File.read(pid_file)
      refute File.exist?(jar_file)
    end
  end

  def test_start_daemon_creates_state_directory_pid_file_and_log_file
    Dir.mktmpdir do |dir|
      helper = FakeProcessHelper.new(spawn_pid: 456)
      pid_file = File.join(dir, ".sjr", "app.pid")
      log_file = File.join(dir, ".sjr", "app.log")
      manager = manager(dir, pid_file:, log_file:, helper:)

      pid = manager.start_daemon(["java", "-jar", File.join(dir, "app.jar")])

      assert_equal 456, pid
      assert_equal "456", File.read(pid_file)
      assert File.file?(log_file)
      assert_equal ["java", "-jar", File.join(dir, "app.jar")], helper.spawned_command
      assert_equal dir, helper.spawned_chdir
      assert_equal log_file, manager.log_path
    end
  end

  def test_start_daemon_cleans_up_stale_pid_and_jar_files_before_starting
    Dir.mktmpdir do |dir|
      helper = FakeProcessHelper.new(spawn_pid: 456)
      pid_file = write_pid(dir, 123)
      jar_file = "#{pid_file}.jar"
      log_file = File.join(dir, ".sjr", "app.log")
      File.write(jar_file, File.join(dir, "old.jar"))
      manager = manager(dir, pid_file:, log_file:, helper:, jar: nil)

      manager.start_daemon(["java", "-jar", File.join(dir, "app.jar")])

      assert_equal "456", File.read(pid_file)
      assert_equal File.join(dir, "app.jar"), File.read(jar_file)
    end
  end

  def test_start_daemon_replaces_previous_log_contents
    Dir.mktmpdir do |dir|
      helper = FakeProcessHelper.new(spawn_pid: 456)
      pid_file = File.join(dir, ".sjr", "app.pid")
      log_file = File.join(dir, ".sjr", "app.log")
      FileUtils.mkdir_p(File.dirname(log_file))
      File.write(log_file, "old failure\n")
      manager = manager(dir, pid_file:, log_file:, helper:)

      manager.start_daemon(["java", "-jar", File.join(dir, "app.jar")])

      assert_equal "", File.read(log_file)
    end
  end

  def test_start_daemon_records_managed_jar_next_to_pid_file
    Dir.mktmpdir do |dir|
      helper = FakeProcessHelper.new(spawn_pid: 456)
      pid_file = File.join(dir, ".sjr", "app.pid")
      manager = manager(dir, pid_file:, helper:)

      manager.start_daemon(["java", "-jar", File.join(dir, "app.jar")])

      assert_equal File.join(dir, "app.jar"), File.read("#{pid_file}.jar")
    end
  end

  def test_start_daemon_records_command_jar_when_constructor_jar_differs
    Dir.mktmpdir do |dir|
      helper = FakeProcessHelper.new(spawn_pid: 456)
      pid_file = File.join(dir, ".sjr", "app.pid")
      command_jar = File.join(dir, "command.jar")
      manager = manager(dir, pid_file:, helper:, jar: File.join(dir, "detected.jar"))

      manager.start_daemon(["java", "-jar", command_jar])

      assert_equal command_jar, File.read("#{pid_file}.jar")
    end
  end

  def test_start_daemon_persists_managed_jar_before_spawn_and_pid_after_spawn
    Dir.mktmpdir do |dir|
      pid_file = File.join(dir, ".sjr", "app.pid")
      jar_file = "#{pid_file}.jar"
      command_jar = File.join(dir, "command.jar")
      state_during_spawn = nil
      helper = FakeProcessHelper.new(
        spawn_pid: 456,
        before_spawn: lambda do
          state_during_spawn = {
            managed_jar: File.file?(jar_file) && File.read(jar_file),
            pid_exists: File.exist?(pid_file)
          }
        end
      )
      manager = manager(dir, pid_file:, helper:)

      manager.start_daemon(["java", "-jar", command_jar])

      assert_equal({ managed_jar: command_jar, pid_exists: false }, state_during_spawn)
      assert_equal "456", File.read(pid_file)
    end
  end

  def test_start_daemon_does_not_spawn_or_publish_pid_when_sidecar_persistence_fails
    Dir.mktmpdir do |dir|
      pid_file = File.join(dir, ".sjr", "app.pid")
      jar_file = "#{pid_file}.jar"
      FileUtils.mkdir_p(jar_file)
      helper = FakeProcessHelper.new(spawn_pid: 456)
      manager = manager(dir, pid_file:, helper:)

      assert_raises(SystemCallError) do
        manager.start_daemon(["java", "-jar", File.join(dir, "app.jar")])
      end

      assert_nil helper.spawned_command
      refute File.exist?(pid_file)
    end
  end

  def test_start_daemon_replaces_orphan_jar_file_with_command_jar
    Dir.mktmpdir do |dir|
      helper = FakeProcessHelper.new(spawn_pid: 456)
      pid_file = File.join(dir, ".sjr", "app.pid")
      jar_file = "#{pid_file}.jar"
      FileUtils.mkdir_p(File.dirname(jar_file))
      File.write(jar_file, File.join(dir, "old.jar"))
      command_jar = File.join(dir, "command.jar")
      manager = manager(dir, pid_file:, helper:, jar: nil)

      manager.start_daemon(["java", "-jar", command_jar])

      assert_equal command_jar, File.read(jar_file)
    end
  end

  def test_start_daemon_removes_orphan_jar_file_when_new_start_has_no_jar
    Dir.mktmpdir do |dir|
      helper = FakeProcessHelper.new(spawn_pid: 456)
      pid_file = File.join(dir, ".sjr", "app.pid")
      jar_file = "#{pid_file}.jar"
      FileUtils.mkdir_p(File.dirname(jar_file))
      File.write(jar_file, File.join(dir, "old.jar"))
      manager = manager(dir, pid_file:, helper:, jar: nil)

      manager.start_daemon(["java", "Main"])

      assert_equal "456", File.read(pid_file)
      refute File.exist?(jar_file)
    end
  end

  def test_start_daemon_passes_env_to_spawn
    Dir.mktmpdir do |dir|
      helper = FakeProcessHelper.new(spawn_pid: 456)
      pid_file = File.join(dir, ".sjr", "app.pid")
      manager = manager(dir, pid_file:, helper:)

      manager.start_daemon(["java", "-jar", File.join(dir, "app.jar")], env: { "APP_ENV" => "daemon" })

      assert_equal({ "APP_ENV" => "daemon" }, helper.spawned_env)
    end
  end

  {
    empty: "",
    letters: "abc",
    zero: "0",
    negative: "-123",
    leading_plus: "+123",
    underscore: "1_23"
  }.each do |name, value|
    define_method("test_stop_cleans_#{name}_invalid_pid_without_process_calls") do
      assert_invalid_pid_is_cleaned(value)
    end
  end

  def test_stop_cleans_state_and_returns_false_when_pid_is_dead
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      File.write("#{pid_file}.jar", File.join(dir, "app.jar"))
      helper = FakeProcessHelper.new
      manager = manager(dir, pid_file:, helper:)

      refute manager.stop

      assert_equal [123], helper.alive_checks
      assert_empty helper.command_line_requests
      assert_empty helper.kills
      refute File.exist?(pid_file)
      refute File.exist?("#{pid_file}.jar")
    end
  end

  def test_stop_uses_recorded_jar_when_current_jar_is_unavailable
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      File.write("#{pid_file}.jar", File.join(dir, "app.jar"))
      helper = FakeProcessHelper.new(alive_pids: [123], commands: { 123 => "java -jar #{File.join(dir, "app.jar")}" })
      helper.exit_after_term = true
      manager = manager(dir, pid_file:, helper:, jar: nil)

      assert manager.stop

      assert_equal [["TERM", 123]], helper.kills
      refute File.exist?(pid_file)
      refute File.exist?("#{pid_file}.jar")
    end
  end

  def test_stop_uses_recorded_jar_when_current_jar_differs
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      recorded_jar = File.join(dir, "old.jar")
      File.write("#{pid_file}.jar", recorded_jar)
      helper = FakeProcessHelper.new(alive_pids: [123], commands: { 123 => "java -jar #{recorded_jar}" })
      helper.exit_after_term = true
      manager = manager(dir, pid_file:, helper:, jar: File.join(dir, "new.jar"))

      assert manager.stop

      assert_equal [["TERM", 123]], helper.kills
      refute File.exist?(pid_file)
      refute File.exist?("#{pid_file}.jar")
    end
  end

  def test_stop_sends_term_and_removes_pid_file_when_process_exits
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      helper = FakeProcessHelper.new(alive_pids: [123], commands: { 123 => "java -jar #{File.join(dir, "app.jar")}" })
      helper.exit_after_term = true
      manager = manager(dir, pid_file:, helper:)

      assert manager.stop

      assert_equal [["TERM", 123]], helper.kills
      refute File.exist?(pid_file)
    end
  end

  def test_force_stop_sends_kill_after_graceful_stop_fails
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      helper = FakeProcessHelper.new(alive_pids: [123], commands: { 123 => "java -jar #{File.join(dir, "app.jar")}" })
      manager = manager(dir, pid_file:, helper:)

      assert manager.stop(force: true)

      assert_equal [["TERM", 123], ["KILL", 123]], helper.kills
      refute File.exist?(pid_file)
    end
  end

  def test_force_stop_keeps_state_if_process_survives_kill
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      helper = FakeProcessHelper.new(alive_pids: [123], commands: { 123 => "java -jar #{File.join(dir, "app.jar")}" })
      helper.survive_kill = true
      manager = manager(dir, pid_file:, helper:)

      error = assert_raises(SJR::ProcessShutdown::TimedOut) { manager.stop(force: true) }

      assert_includes error.message, "still running"
      assert_equal [["TERM", 123], ["KILL", 123]], helper.kills
      assert File.exist?(pid_file)
    end
  end

  def test_force_stop_does_not_kill_reused_pid_with_identical_command
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      helper = FakeProcessHelper.new(alive_pids: [123], commands: { 123 => "java -jar #{File.join(dir, "app.jar")}" })
      helper.token = 'initial-token'
      helper.on_term = -> { helper.token = 'reused-token' }
      File.write("#{pid_file}.meta", JSON.generate(version: 1, pid: 123, start_token: helper.token))
      manager = manager(dir, pid_file:, helper:)

      assert_raises(SJR::ProcessManager::UnsafeProcess) { manager.stop(force: true) }

      assert_equal [["TERM", 123]], helper.kills
      assert File.exist?(pid_file)
    end
  end

  private

  def assert_unknown_status_for(command:)
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      File.write("#{pid_file}.jar", File.join(dir, "app.jar"))
      helper = FakeProcessHelper.new(alive_pids: [123], commands: { 123 => command })
      manager = manager(dir, pid_file:, helper:)

      assert_equal :unknown, manager.status
    end
  end

  def assert_unverifiable_stop_preserves_state(command:)
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      jar_file = "#{pid_file}.jar"
      File.write(jar_file, File.join(dir, "app.jar"))
      helper = FakeProcessHelper.new(alive_pids: [123], commands: { 123 => command })
      manager = manager(dir, pid_file:, helper:)

      error = assert_raises(SJR::ProcessManager::UnsafeProcess) { manager.stop }

      assert_includes error.message, "Cannot verify"
      assert_empty helper.kills
      assert File.exist?(pid_file)
      assert File.exist?(jar_file)
    end
  end

  def assert_invalid_pid_is_cleaned(value)
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, value)
      File.write("#{pid_file}.jar", File.join(dir, "app.jar"))
      helper = FakeProcessHelper.new
      manager = manager(dir, pid_file:, helper:)

      refute manager.stop, "expected #{value.inspect} to be stale"

      refute File.exist?(pid_file)
      refute File.exist?("#{pid_file}.jar")
      assert_empty helper.alive_checks
      assert_empty helper.command_line_requests
      assert_empty helper.kills
    end
  end

  def manager(dir, pid_file:, helper:, log_file: File.join(dir, ".sjr", "app.log"), jar: File.join(dir, "app.jar"))
    SJR::ProcessManager.new(
      root: dir,
      pid_file:,
      log_file:,
      jar:,
      process_helper: helper,
      sleep_interval: 0,
      stop_checks: 1
    )
  end

  def write_pid(root, pid)
    path = File.join(root, ".sjr", "app.pid")
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, pid.to_s)
    path
  end

  class FakeProcessHelper
    attr_accessor :exit_after_term, :survive_kill, :token, :on_term
    attr_reader :kills, :spawned_command, :spawned_chdir, :spawned_env,
                :alive_checks, :command_line_requests

    def initialize(alive_pids: [], commands: {}, spawn_pid: 999, before_spawn: nil)
      @alive_pids = alive_pids
      @commands = commands
      @spawn_pid = spawn_pid
      @before_spawn = before_spawn
      @kills = []
      @alive_checks = []
      @command_line_requests = []
    end

    def alive?(pid)
      @alive_checks << pid
      @alive_pids.include?(pid)
    end

    def command_line(pid)
      @command_line_requests << pid
      command = @commands[pid]
      raise command if command.is_a?(Exception)

      command
    end

    def spawn(command, out:, err:, chdir:, env: {})
      @before_spawn&.call
      @spawned_command = command
      @spawned_chdir = chdir
      @spawned_env = env
      @spawned_out = out
      @spawned_err = err
      @spawn_pid
    end

    def start_token(_pid)
      @token
    end

    def kill(signal, pid)
      @kills << [signal, pid]
      @on_term&.call if signal == "TERM"
      @alive_pids.delete(pid) if (signal == "KILL" && !survive_kill) || (signal == "TERM" && exit_after_term)
    end
  end
end
