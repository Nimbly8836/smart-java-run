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

  def test_start_daemon_passes_env_to_spawn
    Dir.mktmpdir do |dir|
      helper = FakeProcessHelper.new(spawn_pid: 456)
      pid_file = File.join(dir, ".sjr", "app.pid")
      manager = manager(dir, pid_file:, helper:)

      manager.start_daemon(["java", "-jar", File.join(dir, "app.jar")], env: { "APP_ENV" => "daemon" })

      assert_equal({ "APP_ENV" => "daemon" }, helper.spawned_env)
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

  private

  def manager(dir, pid_file:, helper:, log_file: File.join(dir, ".sjr", "app.log"))
    SJR::ProcessManager.new(
      root: dir,
      pid_file:,
      log_file:,
      jar: File.join(dir, "app.jar"),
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
    attr_accessor :exit_after_term
    attr_reader :kills, :spawned_command, :spawned_chdir, :spawned_env

    def initialize(alive_pids: [], commands: {}, spawn_pid: 999)
      @alive_pids = alive_pids
      @commands = commands
      @spawn_pid = spawn_pid
      @kills = []
    end

    def alive?(pid)
      @alive_pids.include?(pid)
    end

    def command_line(pid)
      @commands[pid]
    end

    def spawn(command, out:, err:, chdir:, env: {})
      @spawned_command = command
      @spawned_chdir = chdir
      @spawned_env = env
      @spawned_out = out
      @spawned_err = err
      @spawn_pid
    end

    def kill(signal, pid)
      @kills << [signal, pid]
      @alive_pids.delete(pid) if signal == "KILL" || (signal == "TERM" && exit_after_term)
    end
  end
end
