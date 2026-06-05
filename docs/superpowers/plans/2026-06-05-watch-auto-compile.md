# Watch Auto Compile Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add optional `sjr start --watch` / `[watch].enabled` support that compiles changed Java/resource files so JRebel can reload them.

**Architecture:** Extend config and detectors with watch-specific fields and compile command inference. Add a focused `SJR::Watcher` for polling and a `SJR::WatchManager` for foreground/daemon lifecycle, then wire them through `SJR::CLI` dependency seams.

**Tech Stack:** Ruby, Minitest, TOML via `toml-rb`, no new runtime gem dependencies.

---

## File Structure

- Modify `lib/sjr/config.rb`: parse `[watch]` fields: enabled, command, paths, interval, pid/log files.
- Modify `lib/sjr/detectors.rb`: add `watch_command(root:, skip_tests:)` for Maven/Gradle class compilation.
- Create `lib/sjr/watcher.rb`: polling loop, snapshot mtimes, debounce by polling cycle, non-overlapping compile runs.
- Create `lib/sjr/watch_manager.rb`: start/stop watcher in daemon mode and foreground thread mode.
- Modify `lib/sjr.rb`: require new files.
- Modify `lib/sjr/cli.rb`: parse `--watch`, resolve watch settings, start/stop watcher lifecycle.
- Modify `README.md`: document `[watch]`, `--watch`, logs/pids.
- Add/modify tests under `test/sjr/*`.

---

### Task 1: Config Parsing For `[watch]`

**Files:**
- Modify: `lib/sjr/config.rb`
- Modify: `lib/sjr/cli.rb`
- Test: `test/sjr/config_test.rb`
- Test: `test/sjr/cli_test.rb`

- [ ] **Step 1: Write failing config tests**

Add to `test/sjr/config_test.rb`:

```ruby
def test_default_watch_config
  config = SJR::Config.load(nil)

  refute config.watch_enabled
  assert_nil config.watch_command
  assert_equal ["src/main/java", "src/main/resources"], config.watch_paths
  assert_equal 1.0, config.watch_interval
  assert_equal ".sjr/watch.pid", config.watch_pid_file
  assert_equal ".sjr/watch.log", config.watch_log_file
end

def test_parses_watch_config
  Dir.mktmpdir do |dir|
    path = File.join(dir, "sjr.toml")
    File.write(path, <<~TOML)
      [watch]
      enabled = true
      command = "mvn compile"
      paths = ["src/main/java", "config"]
      interval = 0.5
      pid_file = ".sjr/custom-watch.pid"
      log_file = ".sjr/custom-watch.log"
    TOML

    config = SJR::Config.load(path)

    assert_equal true, config.watch_enabled
    assert_equal "mvn compile", config.watch_command
    assert_equal ["src/main/java", "config"], config.watch_paths
    assert_equal 0.5, config.watch_interval
    assert_equal ".sjr/custom-watch.pid", config.watch_pid_file
    assert_equal ".sjr/custom-watch.log", config.watch_log_file
  end
end
```

- [ ] **Step 2: Run test to verify failure**

Run:

```bash
bundle exec ruby -Itest test/sjr/config_test.rb
```

Expected: FAIL with missing `watch_enabled`/related methods.

- [ ] **Step 3: Implement minimal config fields**

In `lib/sjr/config.rb`, update attr_reader and initializer:

```ruby
attr_reader :app_name, :jar, :build, :skip_tests, :daemon, :profiles, :java_opts, :app_args, :env,
            :jrebel_enabled, :jrebel_agent_path, :pid_file, :log_file,
            :watch_enabled, :watch_command, :watch_paths, :watch_interval, :watch_pid_file, :watch_log_file
```

Inside `initialize` after `paths = ...` add:

```ruby
watch = data.fetch("watch", {})
```

After existing path assignments add:

```ruby
@watch_enabled = watch.fetch("enabled", false)
@watch_command = optional_string(watch["command"])
@watch_paths = array_or_default(watch["paths"], ["src/main/java", "src/main/resources"])
@watch_interval = numeric_or_default(watch["interval"], 1.0)
@watch_pid_file = value_or_default(watch["pid_file"], ".sjr/watch.pid")
@watch_log_file = value_or_default(watch["log_file"], ".sjr/watch.log")
```

Add private helpers:

```ruby
def array_or_default(value, default)
  return default if value.nil?

  Array(value).map(&:to_s).reject(&:empty?)
end

def numeric_or_default(value, default)
  return default if value.nil? || value.to_s.empty?

  value.to_f
end
```

- [ ] **Step 4: Update default config/update sections tests**

In `test/sjr/cli_test.rb`, update `test_update_adds_missing_config_keys_without_overwriting_existing_values` assertions:

```ruby
assert_includes contents, "[watch]"
assert_includes contents, "command = \"\""
assert_includes contents, "paths = [\"src/main/java\", \"src/main/resources\"]"
assert_includes contents, "interval = 1.0"
assert_includes contents, "pid_file = \".sjr/watch.pid\""
assert_includes contents, "log_file = \".sjr/watch.log\""
```

- [ ] **Step 5: Implement CLI default config entries**

In `lib/sjr/cli.rb`, add to `DEFAULT_CONFIG` after `[jrebel]` section:

```toml
[watch]
enabled = false
command = ""
paths = ["src/main/java", "src/main/resources"]
interval = 1.0
pid_file = ".sjr/watch.pid"
log_file = ".sjr/watch.log"
```

Add to `DEFAULT_CONFIG_SECTIONS` the string `watch` and to `DEFAULT_CONFIG_ENTRIES`:

```ruby
"watch" => [
  ["enabled", "enabled = false"],
  ["command", "command = \"\""],
  ["paths", "paths = [\"src/main/java\", \"src/main/resources\"]"],
  ["interval", "interval = 1.0"],
  ["pid_file", "pid_file = \".sjr/watch.pid\""],
  ["log_file", "log_file = \".sjr/watch.log\""]
]
```

- [ ] **Step 6: Verify tests pass and commit**

Run:

```bash
bundle exec ruby -Itest test/sjr/config_test.rb test/sjr/cli_test.rb
```

Expected: PASS.

Commit:

```bash
git add lib/sjr/config.rb lib/sjr/cli.rb test/sjr/config_test.rb test/sjr/cli_test.rb
git commit -m "feat: parse watch configuration"
```

---

### Task 2: Watch Compile Command Detection

**Files:**
- Modify: `lib/sjr/detectors.rb`
- Test: `test/sjr/detectors_test.rb`

- [ ] **Step 1: Write failing detector tests**

Add to `test/sjr/detectors_test.rb`:

```ruby
def test_watch_command_uses_maven_wrapper
  Dir.mktmpdir do |dir|
    File.write(File.join(dir, "mvnw"), "#!/bin/sh\n")

    assert_equal ["./mvnw", "compile", "-DskipTests"], SJR::Detectors.watch_command(root: dir)
  end
end

def test_watch_command_uses_maven_without_skip_tests
  Dir.mktmpdir do |dir|
    File.write(File.join(dir, "pom.xml"), "<project />")

    assert_equal ["mvn", "compile"], SJR::Detectors.watch_command(root: dir, skip_tests: false)
  end
end

def test_watch_command_uses_gradle_wrapper
  Dir.mktmpdir do |dir|
    File.write(File.join(dir, "gradlew"), "#!/bin/sh\n")

    assert_equal ["./gradlew", "classes", "-x", "test"], SJR::Detectors.watch_command(root: dir)
  end
end

def test_watch_command_uses_gradle_build_file
  Dir.mktmpdir do |dir|
    File.write(File.join(dir, "build.gradle.kts"), "plugins {}\n")

    assert_equal ["gradle", "classes", "-x", "test"], SJR::Detectors.watch_command(root: dir)
  end
end
```

- [ ] **Step 2: Run detector tests to verify failure**

Run:

```bash
bundle exec ruby -Itest test/sjr/detectors_test.rb
```

Expected: FAIL with missing `watch_command`.

- [ ] **Step 3: Implement watch command detection**

In `lib/sjr/detectors.rb`, add public method:

```ruby
def watch_command(root:, skip_tests: true)
  return maven_compile_command("./mvnw", skip_tests:) if File.file?(File.join(root, "mvnw"))
  return maven_compile_command("mvn", skip_tests:) if File.file?(File.join(root, "pom.xml"))
  return gradle_classes_command("./gradlew", skip_tests:) if File.file?(File.join(root, "gradlew"))

  if File.file?(File.join(root, "build.gradle")) || File.file?(File.join(root, "build.gradle.kts"))
    return gradle_classes_command("gradle", skip_tests:)
  end

  nil
end
```

Add private methods:

```ruby
def maven_compile_command(executable, skip_tests:)
  command = [executable, "compile"]
  command << "-DskipTests" if skip_tests
  command
end
private_class_method :maven_compile_command

def gradle_classes_command(executable, skip_tests:)
  command = [executable, "classes"]
  command.concat(["-x", "test"]) if skip_tests
  command
end
private_class_method :gradle_classes_command
```

- [ ] **Step 4: Verify and commit**

Run:

```bash
bundle exec ruby -Itest test/sjr/detectors_test.rb
```

Expected: PASS.

Commit:

```bash
git add lib/sjr/detectors.rb test/sjr/detectors_test.rb
git commit -m "feat: detect watch compile commands"
```

---

### Task 3: Polling Watcher

**Files:**
- Create: `lib/sjr/watcher.rb`
- Modify: `lib/sjr.rb`
- Test: `test/sjr/watcher_test.rb`

- [ ] **Step 1: Write failing watcher tests**

Create `test/sjr/watcher_test.rb`:

```ruby
# frozen_string_literal: true

require "test_helper"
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
```

- [ ] **Step 2: Run watcher tests to verify failure**

Run:

```bash
bundle exec ruby -Itest test/sjr/watcher_test.rb
```

Expected: FAIL because `SJR::Watcher` is not defined.

- [ ] **Step 3: Implement watcher**

Create `lib/sjr/watcher.rb`:

```ruby
# frozen_string_literal: true

module SJR
  class Watcher
    def initialize(root:, paths:, command:, interval:, runner: method(:default_run), output: $stdout)
      @root = root
      @paths = paths
      @command = command
      @interval = interval
      @runner = runner
      @output = output
      @snapshot = snapshot
      @compiling = false
    end

    def run
      loop do
        sleep @interval
        tick
      end
    end

    def tick
      current = snapshot
      changed = changed?(current)
      @snapshot = current
      compile if changed
    end

    private

    def snapshot
      files.each_with_object({}) { |file, mtimes| mtimes[file] = File.mtime(file).to_f }
    end

    def files
      @paths.flat_map do |path|
        absolute = File.expand_path(path, @root)
        next [] unless File.directory?(absolute)

        Dir.glob(File.join(absolute, "**", "*"), File::FNM_DOTMATCH).select { |candidate| File.file?(candidate) }
      end
    end

    def changed?(current)
      current != @snapshot
    end

    def compile
      return if @compiling

      @compiling = true
      @output.puts "[sjr-watch] running #{@command.join(" ")}"
      @runner.call(@command, chdir: @root, output: @output)
    ensure
      @compiling = false
    end

    def default_run(command, chdir:, output:)
      system(*command, chdir:, out: output, err: output)
    end
  end
end
```

Modify `lib/sjr.rb`:

```ruby
require_relative "sjr/watcher"
```

- [ ] **Step 4: Verify and commit**

Run:

```bash
bundle exec ruby -Itest test/sjr/watcher_test.rb
```

Expected: PASS.

Commit:

```bash
git add lib/sjr.rb lib/sjr/watcher.rb test/sjr/watcher_test.rb
git commit -m "feat: add polling watcher"
```

---

### Task 4: Watch Manager Lifecycle

**Files:**
- Create: `lib/sjr/watch_manager.rb`
- Modify: `lib/sjr.rb`
- Test: `test/sjr/watch_manager_test.rb`

- [ ] **Step 1: Write failing manager tests**

Create `test/sjr/watch_manager_test.rb`:

```ruby
# frozen_string_literal: true

require "test_helper"
require "tmpdir"

class SJRWatchManagerTest < Minitest::Test
  def test_start_daemon_writes_pid_and_log_dir
    Dir.mktmpdir do |dir|
      helper = FakeProcessHelper.new
      manager = SJR::WatchManager.new(root: dir, pid_file: ".sjr/watch.pid", log_file: ".sjr/watch.log", process_helper: helper)

      pid = manager.start_daemon(["mvn", "compile"], paths: ["src/main/java"], interval: 1.0)

      assert_equal 456, pid
      assert_equal "456", File.read(File.join(dir, ".sjr/watch.pid"))
      assert_equal ["mvn", "compile"], helper.spawned_command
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
```

- [ ] **Step 2: Run tests to verify failure**

Run:

```bash
bundle exec ruby -Itest test/sjr/watch_manager_test.rb
```

Expected: FAIL because `SJR::WatchManager` is not defined.

- [ ] **Step 3: Implement watch manager**

Create `lib/sjr/watch_manager.rb`:

```ruby
# frozen_string_literal: true

require "fileutils"

module SJR
  class WatchManager
    attr_reader :log_path

    def initialize(root:, pid_file:, log_file:, process_helper: DefaultProcessHelper.new)
      @root = root
      @pid_file = File.expand_path(pid_file, root)
      @log_path = File.expand_path(log_file, root)
      @process_helper = process_helper
    end

    def start_daemon(command, paths:, interval:)
      FileUtils.mkdir_p(File.dirname(@pid_file))
      FileUtils.mkdir_p(File.dirname(@log_path))

      File.open(@log_path, "w") do |log|
        ruby = RbConfig.ruby
        script = File.expand_path("../../bin/sjr", __dir__)
        watcher_command = [ruby, script, "watcher", "--command", command.join("\u0000"), "--paths", paths.join("\u0000"), "--interval", interval.to_s]
        pid = @process_helper.spawn(watcher_command, out: log, err: log, chdir: @root)
        File.write(@pid_file, pid.to_s)
        pid
      end
    end

    def stop
      pid = read_pid
      return false unless pid

      @process_helper.kill("TERM", pid)
      FileUtils.rm_f(@pid_file)
      true
    end

    private

    def read_pid
      return nil unless File.exist?(@pid_file)

      Integer(File.read(@pid_file).strip)
    rescue ArgumentError
      nil
    end

    class DefaultProcessHelper
      def spawn(command, out:, err:, chdir:)
        Process.spawn(*command, out:, err:, chdir:, pgroup: true)
      end

      def kill(signal, pid)
        Process.kill(signal, pid)
      rescue Errno::ESRCH
        nil
      end
    end
  end
end
```

Modify `lib/sjr.rb`:

```ruby
require_relative "sjr/watch_manager"
```

- [ ] **Step 4: Verify and commit**

Run:

```bash
bundle exec ruby -Itest test/sjr/watch_manager_test.rb
```

Expected: PASS.

Commit:

```bash
git add lib/sjr.rb lib/sjr/watch_manager.rb test/sjr/watch_manager_test.rb
git commit -m "feat: manage watcher process"
```

---

### Task 5: CLI Wiring

**Files:**
- Modify: `lib/sjr/cli.rb`
- Test: `test/sjr/cli_test.rb`

- [ ] **Step 1: Write failing CLI tests**

Add to `test/sjr/cli_test.rb`:

```ruby
def test_start_watch_starts_watcher_in_daemon_mode
  Dir.mktmpdir do |dir|
    write_project(dir)
    deps = FakeDependencies.new(root: dir)
    result = run_cli(["start", "--daemon", "--watch"], start_dir: dir, deps:)

    assert_equal 0, result.exit_code
    assert_equal ["./mvnw", "compile", "-DskipTests"], deps.watch_command_request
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
```

Extend `FakeDependencies` with:

```ruby
attr_reader :watch_command_request, :watch_manager
```

In `initialize` add:

```ruby
@watch_manager = FakeWatchManager.new
```

Add methods:

```ruby
def watch_command(root:, skip_tests: true)
  @watch_command_request = ["./mvnw", "compile", "-DskipTests"]
end

def watch_manager(root:, pid_file:, log_file:)
  @watch_manager
end
```

Add fake class:

```ruby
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
```

- [ ] **Step 2: Run CLI tests to verify failure**

Run:

```bash
bundle exec ruby -Itest test/sjr/cli_test.rb
```

Expected: FAIL because `--watch` is unknown or watcher methods are not called.

- [ ] **Step 3: Implement CLI watch parsing and daemon lifecycle**

In `parse_start_options`, include `watch: nil` and parser line:

```ruby
parser.on("--watch") { options[:watch] = true }
```

Add helper methods:

```ruby
def watch_enabled?(options, config)
  options[:watch].nil? ? config.watch_enabled : options[:watch]
end

def resolve_watch_command(project, config)
  return Shellwords.split(config.watch_command) if config.watch_command

  command = @dependencies.watch_command(root: project.root, skip_tests: config.skip_tests)
  raise "Watch is enabled but no compile command could be inferred" unless command

  command
end

def prepare_watch_manager(project, config)
  @dependencies.watch_manager(root: project.root, pid_file: config.watch_pid_file, log_file: config.watch_log_file)
end

def start_watch_daemon(project, config)
  command = resolve_watch_command(project, config)
  manager = prepare_watch_manager(project, config)
  pid = manager.start_daemon(command, paths: config.watch_paths, interval: config.watch_interval)
  @stdout.puts "Started watcher (pid #{pid})"
end
```

In daemon branches of `start` and `restart`, after app start add:

```ruby
start_watch_daemon(project, config) if watch_enabled?(options, config)
```

In `stop`, after app stop logic add:

```ruby
watch_manager = prepare_watch_manager(_project, config)
watch_manager.stop
```

Add dependency methods:

```ruby
def watch_command(root:, skip_tests: true)
  SJR::Detectors.watch_command(root:, skip_tests:)
end

def watch_manager(root:, pid_file:, log_file:)
  SJR::WatchManager.new(root:, pid_file:, log_file:)
end
```

- [ ] **Step 4: Verify and commit**

Run:

```bash
bundle exec ruby -Itest test/sjr/cli_test.rb
```

Expected: PASS.

Commit:

```bash
git add lib/sjr/cli.rb test/sjr/cli_test.rb
git commit -m "feat: wire watcher into cli"
```

---

### Task 6: Internal Watcher CLI Command For Daemon Process

**Files:**
- Modify: `lib/sjr/cli.rb`
- Test: `test/sjr/cli_test.rb`

- [ ] **Step 1: Write failing internal command test**

Add to `test/sjr/cli_test.rb`:

```ruby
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
  end
end
```

Extend `FakeDependencies`:

```ruby
attr_reader :started_watcher_command, :started_watcher_paths, :started_watcher_interval

def run_watcher(root:, command:, paths:, interval:)
  @started_watcher_command = command
  @started_watcher_paths = paths
  @started_watcher_interval = interval
  0
end
```

- [ ] **Step 2: Run test to verify failure**

Run:

```bash
bundle exec ruby -Itest test/sjr/cli_test.rb
```

Expected: FAIL with unknown command `watcher`.

- [ ] **Step 3: Implement internal command**

In `run`, add branch for `"watcher"` that calls `internal_watcher(argv)`.

Add method:

```ruby
def internal_watcher(argv)
  options = { command: nil, paths: nil, interval: "1.0" }
  OptionParser.new do |parser|
    parser.on("--command VALUE") { |value| options[:command] = value }
    parser.on("--paths VALUE") { |value| options[:paths] = value }
    parser.on("--interval VALUE") { |value| options[:interval] = value }
  end.parse!(argv)

  command = options[:command].to_s.split("\u0000")
  paths = options[:paths].to_s.split("\u0000")
  raise "watcher command is required" if command.empty?

  @dependencies.run_watcher(root: @start_dir, command:, paths:, interval: options[:interval].to_f)
end
```

Add dependency method:

```ruby
def run_watcher(root:, command:, paths:, interval:)
  SJR::Watcher.new(root:, command:, paths:, interval:).run
  0
end
```

- [ ] **Step 4: Verify and commit**

Run:

```bash
bundle exec ruby -Itest test/sjr/cli_test.rb test/sjr/watch_manager_test.rb
```

Expected: PASS.

Commit:

```bash
git add lib/sjr/cli.rb test/sjr/cli_test.rb
git commit -m "feat: add internal watcher command"
```

---

### Task 7: Foreground Watch Lifecycle

**Files:**
- Modify: `lib/sjr/cli.rb`
- Test: `test/sjr/cli_test.rb`

- [ ] **Step 1: Write failing foreground test**

Add to `test/sjr/cli_test.rb`:

```ruby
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
```

Extend fake dependencies:

```ruby
attr_reader :started_foreground_watch_command

def with_foreground_watcher(root:, command:, paths:, interval:)
  @started_foreground_watch_command = command
  yield
end
```

- [ ] **Step 2: Run test to verify failure**

Run:

```bash
bundle exec ruby -Itest test/sjr/cli_test.rb
```

Expected: FAIL because foreground path does not start watcher.

- [ ] **Step 3: Implement foreground lifecycle seam**

In foreground branch of `start`, replace direct `run_foreground` with:

```ruby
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
```

Add dependency implementation:

```ruby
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
```

- [ ] **Step 4: Verify and commit**

Run:

```bash
bundle exec ruby -Itest test/sjr/cli_test.rb
```

Expected: PASS.

Commit:

```bash
git add lib/sjr/cli.rb test/sjr/cli_test.rb
git commit -m "feat: support foreground watcher"
```

---

### Task 8: README Documentation And Full Verification

**Files:**
- Modify: `README.md`

- [ ] **Step 1: Update README**

Edit command usage:

```markdown
sjr start [--daemon|--foreground] [--jar PATH] [--profile NAME] [--jrebel] [--watch]
sjr restart [--jar PATH] [--profile NAME] [--jrebel] [--watch]
```

Add to config example:

```toml
[watch]
enabled = false
command = ""
paths = ["src/main/java", "src/main/resources"]
interval = 1.0
pid_file = ".sjr/watch.pid"
log_file = ".sjr/watch.log"
```

Add section:

```markdown
## Watch Auto Compile

Use `--watch` or `[watch].enabled = true` with JRebel to compile changed sources automatically. JRebel reloads compiled classes; `sjr` does not reload `.java` files directly.

When `[watch].command` is empty, `sjr` infers a compile command:

- Maven wrapper: `./mvnw compile -DskipTests`
- Maven: `mvn compile -DskipTests`
- Gradle wrapper: `./gradlew classes -x test`
- Gradle: `gradle classes -x test`

Watcher output goes to `.sjr/watch.log` in daemon mode. Stop the watcher with `sjr stop`.
```

- [ ] **Step 2: Run full test suite**

Run:

```bash
bundle exec ruby -Itest test/sjr/config_test.rb test/sjr/detectors_test.rb test/sjr/watcher_test.rb test/sjr/watch_manager_test.rb test/sjr/cli_test.rb test/sjr/command_builder_test.rb test/sjr/jrebel_test.rb test/sjr/process_manager_test.rb test/sjr/project_test.rb
```

Expected: PASS.

- [ ] **Step 3: Run package-level test command if available**

Run:

```bash
bundle exec rake test
```

Expected: PASS.

- [ ] **Step 4: Commit docs and final verification**

Commit:

```bash
git add README.md
git commit -m "docs: document watch auto compile"
```

Then run:

```bash
git status --short
```

Expected: clean working tree.

---

## Self-Review

- Spec coverage: config, `--watch`, command detection, daemon lifecycle, foreground lifecycle, stop behavior, watcher polling, logs/pids, docs, and tests are covered.
- Placeholder scan: no TBD/TODO placeholders remain in implementation steps.
- Type consistency: planned names are consistent: `watch_enabled`, `watch_command`, `watch_paths`, `watch_interval`, `watch_pid_file`, `watch_log_file`, `SJR::Watcher`, and `SJR::WatchManager`.
