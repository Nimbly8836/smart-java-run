# frozen_string_literal: true

require 'test_helper'
require 'fileutils'
require 'tmpdir'
require 'stringio'

class SJRWatcherTest < Minitest::Test
  def test_tick_debounces_burst_of_changes_until_quiet_period
    Dir.mktmpdir do |dir|
      src = File.join(dir, 'src/main/java')
      FileUtils.mkdir_p(src)
      file = File.join(src, 'App.java')
      touch_at(file, 'class App {}', 0.0)
      clock = FakeClock.new
      runner = FakeRunner.new
      watcher = SJR::Watcher.new(
        root: dir,
        paths: ['src/main/java'],
        command: %w[mvn compile],
        interval: 0.01,
        debounce: 10.0,
        env: { 'WATCH_ENV' => 'test' },
        clock: -> { clock.now },
        runner:,
        output: StringIO.new
      )

      clock.now = 1.0
      touch_at(file, 'class App { int a; }', 1.0)
      watcher.tick
      assert_empty runner.commands

      clock.now = 5.0
      touch_at(file, 'class App { int b; }', 5.0)
      watcher.tick
      assert_empty runner.commands

      clock.now = 14.0
      watcher.tick
      assert_empty runner.commands

      clock.now = 15.0
      watcher.tick
      assert_equal [%w[mvn compile]], runner.commands
      assert_equal [{ 'WATCH_ENV' => 'test' }], runner.environments
    end
  end

  def test_compile_schedules_follow_up_when_file_changes_during_compile
    Dir.mktmpdir do |dir|
      src = File.join(dir, 'src/main/java')
      FileUtils.mkdir_p(src)
      file = File.join(src, 'App.java')
      touch_at(file, 'class App {}', 0.0)
      clock = FakeClock.new
      runner = FollowUpRunner.new(file:, clock:)
      watcher = SJR::Watcher.new(
        root: dir,
        paths: ['src/main/java'],
        command: %w[mvn compile],
        interval: 0.01,
        debounce: 10.0,
        clock: -> { clock.now },
        runner:,
        output: StringIO.new
      )

      clock.now = 1.0
      touch_at(file, 'class App { int a; }', 1.0)
      watcher.tick

      clock.now = 11.0
      watcher.tick
      assert_equal 1, runner.commands.length

      clock.now = 20.0
      watcher.tick
      assert_equal 1, runner.commands.length

      clock.now = 21.2
      watcher.tick
      assert_equal 2, runner.commands.length
    end
  end

  def test_changes_in_build_outputs_and_sjr_state_are_ignored
    Dir.mktmpdir do |dir|
      clock = FakeClock.new
      runner = FakeRunner.new
      watcher = SJR::Watcher.new(
        root: dir,
        paths: ['.'],
        command: %w[mvn compile],
        interval: 0.01,
        debounce: 10.0,
        clock: -> { clock.now },
        runner:,
        output: StringIO.new
      )

      target_file = File.join(dir, 'target/classes/App.class')
      FileUtils.mkdir_p(File.dirname(target_file))
      clock.now = 1.0
      touch_at(target_file, 'bytecode', 1.0)
      watcher.tick

      sjr_log = File.join(dir, '.sjr/watch.log')
      FileUtils.mkdir_p(File.dirname(sjr_log))
      clock.now = 2.0
      touch_at(sjr_log, 'compile output', 2.0)
      watcher.tick

      clock.now = 20.0
      watcher.tick

      assert_empty runner.commands
    end
  end

  def test_missing_paths_are_ignored
    Dir.mktmpdir do |dir|
      runner = FakeRunner.new
      watcher = SJR::Watcher.new(
        root: dir,
        paths: ['missing'],
        command: %w[mvn compile],
        interval: 0.01,
        debounce: 10.0,
        clock: -> { 0.0 },
        runner:,
        output: StringIO.new
      )

      watcher.tick

      assert_empty runner.commands
    end
  end

  private

  def touch_at(path, contents, seconds)
    File.write(path, contents)
    timestamp = Time.at(seconds)
    File.utime(timestamp, timestamp, path)
  end

  class FakeClock
    attr_accessor :now

    def initialize
      @now = 0.0
    end
  end

  class FakeRunner
    attr_reader :commands, :environments

    def initialize
      @commands = []
      @environments = []
    end

    def call(command, chdir:, output:, env: {})
      @commands << command
      @environments << env
      output.puts "ran #{command.join(' ')} in #{chdir}"
      true
    end
  end

  class FollowUpRunner < FakeRunner
    def initialize(file:, clock:)
      super()
      @file = file
      @clock = clock
    end

    def call(command, chdir:, output:, env: {})
      super
      return true unless @commands.length == 1

      @clock.now = 11.1
      File.write(@file, 'class App { int c; }')
      timestamp = Time.at(@clock.now)
      File.utime(timestamp, timestamp, @file)
      true
    end
  end
end
