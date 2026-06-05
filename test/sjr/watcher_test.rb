# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "tmpdir"
require "stringio"

class SJRWatcherTest < Minitest::Test
  def test_tick_runs_command_after_file_changes
    Dir.mktmpdir do |dir|
      src = File.join(dir, "src/main/java")
      FileUtils.mkdir_p(src)
      file = File.join(src, "App.java")
      File.write(file, "class App {}")
      runner = FakeRunner.new
      watcher = SJR::Watcher.new(
        root: dir,
        paths: ["src/main/java"],
        command: ["mvn", "compile"],
        interval: 0.01,
        runner:,
        output: StringIO.new
      )

      watcher.tick
      sleep 0.02
      File.write(file, "class App { int x; }")
      watcher.tick

      assert_equal [["mvn", "compile"]], runner.commands
    end
  end

  def test_missing_paths_are_ignored
    Dir.mktmpdir do |dir|
      runner = FakeRunner.new
      watcher = SJR::Watcher.new(
        root: dir,
        paths: ["missing"],
        command: ["mvn", "compile"],
        interval: 0.01,
        runner:,
        output: StringIO.new
      )

      watcher.tick

      assert_empty runner.commands
    end
  end

  class FakeRunner
    attr_reader :commands

    def initialize
      @commands = []
    end

    def call(command, chdir:, output:)
      @commands << command
      output.puts "ran #{command.join(" ")} in #{chdir}"
      true
    end
  end
end
