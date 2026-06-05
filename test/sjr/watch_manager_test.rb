# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "tmpdir"

class SJRWatchManagerTest < Minitest::Test
  def test_start_daemon_writes_pid_and_log_dir
    Dir.mktmpdir do |dir|
      helper = FakeProcessHelper.new
      manager = SJR::WatchManager.new(root: dir, pid_file: ".sjr/watch.pid", log_file: ".sjr/watch.log", process_helper: helper)

      pid = manager.start_daemon(["mvn", "compile"], paths: ["src/main/java"], interval: 1.0)

      assert_equal 456, pid
      assert_equal "456", File.read(File.join(dir, ".sjr/watch.pid"))
      assert_includes helper.spawned_command, "watcher"
      assert_includes helper.spawned_command, "--command"
      assert_includes helper.spawned_command, "mvn\\u0000compile"
      assert_equal dir, helper.spawned_chdir
    end
  end

  def test_stop_removes_pid_file
    Dir.mktmpdir do |dir|
      helper = FakeProcessHelper.new
      FileUtils.mkdir_p(File.join(dir, ".sjr"))
      File.write(File.join(dir, ".sjr/watch.pid"), "456")
      manager = SJR::WatchManager.new(root: dir, pid_file: ".sjr/watch.pid", log_file: ".sjr/watch.log", process_helper: helper)

      assert_equal true, manager.stop
      refute File.exist?(File.join(dir, ".sjr/watch.pid"))
      assert_equal ["TERM", 456], helper.killed
    end
  end

  class FakeProcessHelper
    attr_reader :spawned_command, :spawned_chdir, :killed

    def spawn(command, out:, err:, chdir:)
      @spawned_command = command
      @spawned_chdir = chdir
      456
    end

    def alive?(_pid)
      false
    end

    def kill(signal, pid)
      @killed = [signal, pid]
    end
  end
end
