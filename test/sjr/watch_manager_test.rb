# frozen_string_literal: true

require 'test_helper'
require 'fileutils'
require 'tmpdir'
require 'timeout'

class SJRWatchManagerTest < Minitest::Test
  def test_start_daemon_refuses_when_watcher_is_already_running
    Dir.mktmpdir do |dir|
      helper = FakeProcessHelper.new(alive_pids: [456], commands: { 456 => watcher_command_line })
      FileUtils.mkdir_p(File.join(dir, '.sjr'))
      File.write(File.join(dir, '.sjr/watch.pid'), '456')
      manager = SJR::WatchManager.new(root: dir, pid_file: '.sjr/watch.pid', log_file: '.sjr/watch.log',
                                      process_helper: helper)

      error = assert_raises(SJR::WatchManager::AlreadyRunning) do
        manager.start_daemon(%w[mvn compile], paths: ['src/main/java'], interval: 1.0, debounce: 10.0)
      end

      assert_includes error.message, 'already running'
      assert_nil helper.spawned_command
    end
  end

  def test_start_daemon_writes_pid_and_log_dir
    Dir.mktmpdir do |dir|
      helper = FakeProcessHelper.new
      manager = SJR::WatchManager.new(root: dir, pid_file: '.sjr/watch.pid', log_file: '.sjr/watch.log',
                                      process_helper: helper)

      pid = manager.start_daemon(
        %w[mvn compile],
        paths: ['src/main/java'],
        interval: 1.0,
        debounce: 10.0,
        env: { 'WATCH_ENV' => 'daemon' }
      )

      assert_equal 456, pid
      assert_equal '456', File.read(File.join(dir, '.sjr/watch.pid'))
      assert_includes helper.spawned_command, 'watcher'
      assert_includes helper.spawned_command, '--command'
      assert_includes helper.spawned_command, 'mvn\\u0000compile'
      assert_includes helper.spawned_command, '--debounce'
      assert_includes helper.spawned_command, '10.0'
      assert_equal dir, helper.spawned_chdir
      assert_equal({ 'WATCH_ENV' => 'daemon' }, helper.spawned_env)
    end
  end

  def test_status_reports_running_and_stale_states
    Dir.mktmpdir do |dir|
      helper = FakeProcessHelper.new(alive_pids: [456], commands: { 456 => watcher_command_line })
      FileUtils.mkdir_p(File.join(dir, '.sjr'))
      File.write(File.join(dir, '.sjr/watch.pid'), '456')
      manager = SJR::WatchManager.new(root: dir, pid_file: '.sjr/watch.pid', log_file: '.sjr/watch.log',
                                      process_helper: helper)

      assert_equal :running, manager.status

      File.write(File.join(dir, '.sjr/watch.pid'), '789')
      assert_equal :stale, manager.status
    end
  end

  def test_stop_accepts_matching_watcher_started_by_previous_gem_version
    Dir.mktmpdir do |dir|
      old_script = '/gems/smart_java_run-0.1.1/bin/sjr'
      command = "#{RbConfig.ruby} #{old_script} watcher --command mvn\\u0000compile"
      helper = FakeProcessHelper.new(
        alive_pids: [456],
        commands: { 456 => command },
        start_tokens: { 456 => 'same-process' }
      )
      FileUtils.mkdir_p(File.join(dir, '.sjr'))
      File.write(File.join(dir, '.sjr/watch.pid'), '456')
      File.write(
        File.join(dir, '.sjr/watch.pid.meta'),
        JSON.generate(
          'version' => 1,
          'pid' => 456,
          'start_token' => 'same-process',
          'command' => command,
          'backend' => 'sjr_polling'
        )
      )
      manager = SJR::WatchManager.new(root: dir, pid_file: '.sjr/watch.pid', log_file: '.sjr/watch.log',
                                      process_helper: helper)

      assert_equal true, manager.stop
      assert_equal ['TERM', 456], helper.killed
    end
  end

  def test_stop_removes_pid_file
    Dir.mktmpdir do |dir|
      helper = FakeProcessHelper.new(alive_pids: [456], commands: { 456 => watcher_command_line })
      FileUtils.mkdir_p(File.join(dir, '.sjr'))
      File.write(File.join(dir, '.sjr/watch.pid'), '456')
      manager = SJR::WatchManager.new(root: dir, pid_file: '.sjr/watch.pid', log_file: '.sjr/watch.log',
                                      process_helper: helper)

      assert_equal true, manager.stop
      refute File.exist?(File.join(dir, '.sjr/watch.pid'))
      assert_equal ['TERM', 456], helper.killed
    end
  end

  def test_stop_waits_for_the_watcher_to_finish_shutdown
    Dir.mktmpdir do |dir|
      manager = SJR::WatchManager.new(root: dir, pid_file: 'watch.pid', log_file: 'watch.log')
      script = File.join(dir, 'watch.rb')
      File.write(script, <<~RUBY)
        trap('TERM') { sleep 0.2; File.write('exited', 'yes'); exit }
        File.write('ready', 'yes')
        sleep
      RUBY
      pid = manager.start_daemon([RbConfig.ruby, script], paths: [], interval: 1, debounce: 1, backend: 'gradle_continuous')
      Timeout.timeout(3) { sleep 0.01 until File.exist?(File.join(dir, 'ready')) }

      assert manager.stop
      pid = nil
      assert File.exist?(File.join(dir, 'exited')), 'stop returned before the watcher finished shutting down'
      refute File.exist?(File.join(dir, 'watch.pid'))
    ensure
      begin
        Process.kill('KILL', pid) if pid
      rescue Errno::ESRCH
        # The fixture process has already exited.
      end
    end
  end

  def watcher_command_line
    "#{RbConfig.ruby} #{File.expand_path('../../bin/sjr', __dir__)} watcher --command mvn\\u0000compile"
  end

  class FakeProcessHelper
    attr_reader :spawned_command, :spawned_chdir, :spawned_env, :killed

    def initialize(alive_pids: [], commands: {}, start_tokens: {})
      @alive_pids = alive_pids
      @commands = commands
      @start_tokens = start_tokens
    end

    def spawn(command, out:, err:, chdir:, env: {})
      @spawned_command = command
      @spawned_chdir = chdir
      @spawned_env = env
      456
    end

    def alive?(pid)
      @alive_pids.include?(pid)
    end

    def command_line(pid)
      @commands[pid]
    end

    def start_token(pid)
      @start_tokens[pid]
    end

    def kill(signal, pid)
      @killed = [signal, pid]
      @alive_pids.delete(pid)
    end
  end
end
