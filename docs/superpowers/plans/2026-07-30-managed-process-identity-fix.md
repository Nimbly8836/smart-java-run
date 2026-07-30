# Managed Process Identity Fix Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Preserve the identity of an existing SJR-managed Java process across multi-module JAR detection changes, safely clean invalid or dead PID state, and refuse destructive action when a live process cannot be verified.

**Architecture:** Refactor `SJR::ProcessManager` around an internal four-state classification (`dead`, `matching`, `mismatched`, `unverifiable`). Existing-state identity comes from the JAR sidecar before the current detector result, while new-start identity comes from the actual `-jar` command before the detector result. Public construction and start/stop signatures remain unchanged; `status` gains `unknown` for unverifiable live state.

**Tech Stack:** Ruby 4.0, Minitest, Rake, native `Process` APIs.

---

## 中文实施摘要

本计划只修改 `ProcessManager` 及其单元测试，并在自动化验证后执行一次受控的遗留进程清理。实现使用严格 TDD：JAR 身份优先级、PID 合法性、四状态分类、unknown 启动保护分别经历独立 RED→GREEN。

当前工作区已经存在未提交改动，且全量测试目前有 6 个位于 `command_builder_test.rb` 的已知基线失败。实施前将保存目标文件副本和测试基线；最终要求 `process_manager_test.rb` 全绿，并且全量测试不增加任何失败。不会把既有源码改动混入自动提交。

关键安全约束：PID 必须是正十进制整数；dead 检查发生在 sidecar/命令行读取之前；无法验证的活动 PID 不得被停止、覆盖或伴随新进程启动；遗留进程只允许通过完整 JAR 路径精确识别并发送 `TERM`。

## File Structure

- Modify `lib/sjr/process_manager.rb`: validate PID values, separate existing/new-start JAR identity, classify process state, and apply safe start/stop behavior.
- Modify `test/sjr/process_manager_test.rb`: add focused regression tests and observability to `FakeProcessHelper`.
- No production files are created.
- CLI, services, detectors, watchers, and configuration remain unchanged.

---

### Task 0: Capture Dirty-Workspace and Test Baselines

**Files:**
- Snapshot: `/tmp/sjr-process-manager.before.rb`
- Snapshot: `/tmp/sjr-process-manager-test.before.rb`
- Record: `/tmp/sjr-test-baseline.log`

- [ ] **Step 1: Save exact pre-implementation copies**

Run:

```bash
cp lib/sjr/process_manager.rb /tmp/sjr-process-manager.before.rb
cp test/sjr/process_manager_test.rb /tmp/sjr-process-manager-test.before.rb
shasum -a 256 /tmp/sjr-process-manager.before.rb /tmp/sjr-process-manager-test.before.rb
```

Expected: two hashes are printed. These copies, rather than `git status`, define the changes introduced by this implementation.

- [ ] **Step 2: Run the focused baseline**

Run:

```bash
bundle exec ruby -Itest test/sjr/process_manager_test.rb
```

Expected before new tests: the existing process-manager tests pass. If they do not, stop and diagnose the new baseline before implementation.

- [ ] **Step 3: Capture the full-suite baseline**

Run under context-mode and save complete output to `/tmp/sjr-test-baseline.log`:

```bash
bundle exec rake test > /tmp/sjr-test-baseline.log 2>&1
printf 'EXIT=%s\n' "$?"
```

Expected from the reviewed workspace: 111 runs and 6 failures, all in `test/sjr/command_builder_test.rb`, caused by expected `"java"` versus an absolute Java executable. Record the exact failing test names. If the observed baseline differs, use the observed result as the comparison baseline and do not attribute unexplained failures to this task.

---

### Task 1: Separate Existing-State and New-Start JAR Identity

**Files:**
- Modify: `test/sjr/process_manager_test.rb`
- Modify: `lib/sjr/process_manager.rb`

- [ ] **Step 1: Add tests for recorded identity precedence**

Add near the existing recorded-JAR tests:

```ruby
  def test_recorded_jar_wins_over_currently_detected_jar_for_running_process
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      recorded_jar = File.join(dir, "old-admin", "target", "old-admin.jar")
      detected_jar = File.join(dir, "new-admin", "target", "new-admin.jar")
      File.write("#{pid_file}.jar", recorded_jar)
      helper = FakeProcessHelper.new(
        alive_pids: [123],
        commands: { 123 => "java -jar #{recorded_jar}" }
      )
      manager = manager(dir, pid_file:, helper:, jar: detected_jar)

      assert manager.running?
      assert_equal :running, manager.status
    end
  end

  def test_start_refuses_to_overwrite_process_matching_recorded_jar
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      recorded_jar = File.join(dir, "old-admin", "target", "old-admin.jar")
      detected_jar = File.join(dir, "new-admin", "target", "new-admin.jar")
      File.write("#{pid_file}.jar", recorded_jar)
      helper = FakeProcessHelper.new(
        alive_pids: [123],
        commands: { 123 => "java -jar #{recorded_jar}" }
      )
      manager = manager(dir, pid_file:, helper:, jar: detected_jar)

      assert_raises(SJR::ProcessManager::AlreadyRunning) do
        manager.start_daemon(["java", "-jar", detected_jar])
      end

      assert_nil helper.spawned_command
      assert_equal "123", File.read(pid_file)
      assert_equal recorded_jar, File.read("#{pid_file}.jar")
    end
  end

  def test_stop_uses_recorded_jar_when_currently_detected_jar_differs
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      recorded_jar = File.join(dir, "old-admin", "target", "old-admin.jar")
      detected_jar = File.join(dir, "new-admin", "target", "new-admin.jar")
      File.write("#{pid_file}.jar", recorded_jar)
      helper = FakeProcessHelper.new(
        alive_pids: [123],
        commands: { 123 => "java -jar #{recorded_jar}" }
      )
      helper.exit_after_term = true
      manager = manager(dir, pid_file:, helper:, jar: detected_jar)

      assert manager.stop
      assert_equal [["TERM", 123]], helper.kills
    end
  end
```

- [ ] **Step 2: Verify RED for existing-state identity**

Run:

```bash
bundle exec ruby -Itest test/sjr/process_manager_test.rb \
  --name '/recorded_jar_wins|start_refuses_to_overwrite|stop_uses_recorded_jar_when_currently/'
```

Expected: failures show that `managed_jar` currently prefers `@jar` and misclassifies the recorded process.

- [ ] **Step 3: Prefer the sidecar for existing state**

Change only:

```ruby
    def managed_jar
      read_jar_file || @jar
    end
```

- [ ] **Step 4: Verify GREEN for existing-state identity**

Run the Step 2 command. Expected: all three tests pass.

- [ ] **Step 5: Add tests for command-authoritative new-start identity**

Add:

```ruby
  def test_start_records_jar_from_actual_command_instead_of_detected_jar
    Dir.mktmpdir do |dir|
      helper = FakeProcessHelper.new(spawn_pid: 456)
      pid_file = File.join(dir, ".sjr", "app.pid")
      detected_jar = File.join(dir, "detected.jar")
      command_jar = File.join(dir, "actual.jar")
      manager = manager(dir, pid_file:, helper:, jar: detected_jar)

      manager.start_daemon(["java", "-jar", command_jar])

      assert_equal command_jar, File.read("#{pid_file}.jar")
    end
  end

  def test_new_start_replaces_old_sidecar_with_actual_command_jar
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      File.write("#{pid_file}.jar", File.join(dir, "old.jar"))
      command_jar = File.join(dir, "new.jar")
      helper = FakeProcessHelper.new(spawn_pid: 456)
      manager = manager(dir, pid_file:, helper:, jar: File.join(dir, "detected.jar"))

      manager.start_daemon(["java", "-jar", command_jar])

      assert_equal "456", File.read(pid_file)
      assert_equal command_jar, File.read("#{pid_file}.jar")
    end
  end

  def test_new_start_removes_orphaned_sidecar_when_no_identity_is_available
    Dir.mktmpdir do |dir|
      pid_file = File.join(dir, ".sjr", "app.pid")
      jar_file = "#{pid_file}.jar"
      FileUtils.mkdir_p(File.dirname(pid_file))
      File.write(jar_file, File.join(dir, "old.jar"))
      helper = FakeProcessHelper.new(spawn_pid: 456)
      manager = manager(dir, pid_file:, helper:, jar: nil)

      manager.start_daemon(["custom-java-launcher"])

      assert_equal "456", File.read(pid_file)
      refute File.exist?(jar_file)
    end
  end
```

- [ ] **Step 6: Verify RED for new-start identity**

Run:

```bash
bundle exec ruby -Itest test/sjr/process_manager_test.rb \
  --name '/actual_command|replaces_old_sidecar|removes_orphaned_sidecar/'
```

Expected: identified sidecars contain `detected.jar`, and the no-identity start retains `old.jar`, proving both that `@jar` incorrectly overrides the actual command and that previous sidecar state can leak into a new start.

- [ ] **Step 7: Record new-start identity independently**

Change the recording block to:

```ruby
        new_managed_jar = jar_from_command(command) || @jar
        FileUtils.rm_f(@jar_file)
        File.write(@jar_file, new_managed_jar) if new_managed_jar
```

Do not call `managed_jar` here; that helper is only for existing state and may read an old sidecar. Removing the sidecar before the conditional write guarantees that a previous identity cannot survive when the new command exposes no JAR identity.

- [ ] **Step 8: Verify Task 1 GREEN**

Run:

```bash
bundle exec ruby -Itest test/sjr/process_manager_test.rb
```

Expected: all process-manager tests pass.

---

### Task 2: Reject Invalid PIDs and Clean Dead State

**Files:**
- Modify: `test/sjr/process_manager_test.rb`
- Modify: `lib/sjr/process_manager.rb`

- [ ] **Step 1: Add helper-call observability**

Replace the relevant `FakeProcessHelper` members with:

```ruby
    attr_accessor :exit_after_term
    attr_reader :kills, :spawned_command, :spawned_chdir, :spawned_env,
                :alive_checks, :command_line_requests

    def initialize(alive_pids: [], commands: {}, spawn_pid: 999)
      @alive_pids = alive_pids
      @commands = commands
      @spawn_pid = spawn_pid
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
```

- [ ] **Step 2: Add tests for invalid and dead PID cleanup**

Add:

```ruby
  def test_stop_cleans_invalid_pid_values_without_process_calls
    ["", "abc", "0", "-123"].each do |value|
      Dir.mktmpdir do |dir|
        pid_file = write_pid(dir, value)
        File.write("#{pid_file}.jar", File.join(dir, "app.jar"))
        helper = FakeProcessHelper.new
        manager = manager(dir, pid_file:, helper:)

        refute manager.stop, "expected #{value.inspect} to be stale"

        assert_empty helper.alive_checks
        assert_empty helper.command_line_requests
        assert_empty helper.kills
        refute File.exist?(pid_file)
        refute File.exist?("#{pid_file}.jar")
      end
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
```

- [ ] **Step 3: Verify RED**

Run:

```bash
bundle exec ruby -Itest test/sjr/process_manager_test.rb \
  --name '/invalid_pid_values|pid_is_dead/'
```

Expected: invalid state is not removed, zero/negative values reach `alive?`, and a dead PID raises `UnsafeProcess` rather than cleaning state.

- [ ] **Step 4: Restrict PID parsing to positive decimal integers**

Replace `read_pid` with:

```ruby
    def read_pid
      return nil unless File.exist?(@pid_file)

      pid = Integer(File.read(@pid_file).strip, 10)
      pid.positive? ? pid : nil
    rescue ArgumentError
      nil
    end
```

- [ ] **Step 5: Add minimal invalid/dead cleanup to stop**

Change the beginning of `stop`, leaving existing identity validation and signal logic below it:

```ruby
    def stop(force: false)
      pid = read_pid
      unless pid
        clear_state_files
        return false
      end

      unless @process_helper.alive?(pid)
        clear_state_files
        return false
      end

      expected_jar = managed_jar
      raise UnsafeProcess, "No managed jar recorded for PID #{pid}" unless expected_jar
      raise UnsafeProcess, "PID #{pid} does not appear to be #{expected_jar}" unless process_matches?(pid, expected_jar)
```

- [ ] **Step 6: Verify GREEN**

Run the Step 3 command. Expected: both tests pass, invalid values produce no process-helper calls, and dead state is removed.

- [ ] **Step 7: Run all process-manager tests**

Run:

```bash
bundle exec ruby -Itest test/sjr/process_manager_test.rb
```

Expected: all tests pass. A matching stop may temporarily call `alive?` once before and once inside `process_matches?`; Task 3 removes that duplication.

---

### Task 3: Implement Dead-First Four-State Classification

**Files:**
- Modify: `test/sjr/process_manager_test.rb`
- Modify: `lib/sjr/process_manager.rb`

- [ ] **Step 1: Add status tests for every unverifiable identity source**

Add:

```ruby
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
```

Add this private test helper above `manager`:

```ruby
  def assert_unknown_status_for(command:)
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      File.write("#{pid_file}.jar", File.join(dir, "app.jar"))
      helper = FakeProcessHelper.new(alive_pids: [123], commands: { 123 => command })
      manager = manager(dir, pid_file:, helper:)

      assert_equal :unknown, manager.status
    end
  end
```

- [ ] **Step 2: Add stop tests for empty, failing, and missing identity**

Add:

```ruby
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
```

Add this private helper:

```ruby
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
```

- [ ] **Step 3: Verify RED for classification and stop behavior**

Run:

```bash
bundle exec ruby -Itest test/sjr/process_manager_test.rb \
  --name '/unknown_status|without_expected_jar|empty_command_line_and_preserves_state|inspection_raises_and_preserves_state/'
```

Expected: status is `stale` or raises the inspection exception; empty command lines produce the old mismatch message; missing identity produces the old “No managed jar” message.

- [ ] **Step 4: Replace boolean matching with dead-first classification**

Remove `process_matches?` and add:

```ruby
    def process_state(pid)
      return [:dead, nil] unless @process_helper.alive?(pid)

      expected_jar = managed_jar
      return [:unverifiable, nil] unless expected_jar

      command_line = @process_helper.command_line(pid).to_s
      return [:unverifiable, expected_jar] if command_line.empty?

      state = command_line.include?(expected_jar) ? :matching : :mismatched
      [state, expected_jar]
    rescue StandardError
      [:unverifiable, nil]
    end
```

Identity resolution intentionally occurs after `alive?` and inside the rescue boundary. This ensures a dead PID never reads an unreadable sidecar and sidecar/command inspection failures become `unverifiable`.

- [ ] **Step 5: Route running/status through classification**

Replace the methods with:

```ruby
    def running?
      status == :running
    end

    def status
      return :stopped unless File.exist?(@pid_file)

      pid = read_pid
      return :stale unless pid

      state, = process_state(pid)
      case state
      when :matching then :running
      when :unverifiable then :unknown
      else :stale
      end
    end
```

- [ ] **Step 6: Route stop through the same classification**

Replace `stop` with:

```ruby
    def stop(force: false)
      pid = read_pid
      unless pid
        clear_state_files
        return false
      end

      state, expected_jar = process_state(pid)
      if state == :dead
        clear_state_files
        return false
      end
      if state == :unverifiable
        raise UnsafeProcess, "Cannot verify managed process identity for PID #{pid}"
      end
      if state == :mismatched
        raise UnsafeProcess, "PID #{pid} does not appear to be #{expected_jar}"
      end

      @process_helper.kill("TERM", pid)
      return stopped(pid) if wait_until_stopped(pid)
      return false unless force

      @process_helper.kill("KILL", pid)
      stopped(pid)
    end
```

- [ ] **Step 7: Verify GREEN for four-state behavior**

Run the Step 3 command. Expected: all focused tests pass; all unverifiable cases preserve state and receive no signal.

- [ ] **Step 8: Run all process-manager tests**

Run:

```bash
bundle exec ruby -Itest test/sjr/process_manager_test.rb
```

Expected: all tests pass, including dead/invalid cleanup and live mismatch refusal.

---

### Task 4: Block Startup for Unknown Live State

**Files:**
- Modify: `test/sjr/process_manager_test.rb`
- Modify: `lib/sjr/process_manager.rb`

- [ ] **Step 1: Add startup-refusal tests for every unverifiable case**

Add:

```ruby
  def test_start_refuses_live_pid_with_empty_command_line
    assert_unverifiable_start_preserves_state(command: "", jar: File.join(Dir.tmpdir, "app.jar"))
  end

  def test_start_refuses_live_pid_when_command_inspection_raises
    assert_unverifiable_start_preserves_state(
      command: RuntimeError.new("ps unavailable"),
      jar: File.join(Dir.tmpdir, "app.jar")
    )
  end

  def test_start_refuses_live_pid_without_expected_jar
    assert_unverifiable_start_preserves_state(command: "java -jar app.jar", jar: nil, write_sidecar: false)
  end
```

Add this private helper:

```ruby
  def assert_unverifiable_start_preserves_state(command:, jar:, write_sidecar: true)
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      jar_file = "#{pid_file}.jar"
      expected_jar = File.join(dir, "app.jar")
      File.write(jar_file, expected_jar) if write_sidecar
      helper = FakeProcessHelper.new(alive_pids: [123], commands: { 123 => command })
      manager = manager(dir, pid_file:, helper:, jar:)

      error = assert_raises(SJR::ProcessManager::UnsafeProcess) do
        manager.start_daemon(["java", "-jar", expected_jar])
      end

      assert_includes error.message, "Cannot verify"
      assert_nil helper.spawned_command
      assert_equal "123", File.read(pid_file)
      assert_equal expected_jar, File.read(jar_file) if write_sidecar
    end
  end
```

- [ ] **Step 2: Verify RED for startup protection**

Run:

```bash
bundle exec ruby -Itest test/sjr/process_manager_test.rb \
  --name '/start_refuses_live_pid_(with_empty|when_command|without_expected)/'
```

Expected after Task 3: `status` returns `unknown`, but `start_daemon` still proceeds because it only rejects `running`; tests fail because a process is spawned or state is overwritten.

- [ ] **Step 3: Switch startup on current status**

Replace the beginning of `start_daemon` with:

```ruby
    def start_daemon(command, env: {})
      current_status = status
      raise AlreadyRunning, "Process already running" if current_status == :running
      if current_status == :unknown
        raise UnsafeProcess, "Cannot verify managed process identity"
      end

      clear_state_files if current_status == :stale
      FileUtils.mkdir_p(File.dirname(@pid_file))
      FileUtils.mkdir_p(File.dirname(@log_path))
```

Keep the spawn block and `jar_from_command(command) || @jar` recording logic unchanged.

- [ ] **Step 4: Verify GREEN for startup protection**

Run the Step 2 command. Expected: all three tests pass; no spawn occurs and existing state remains unchanged.

- [ ] **Step 5: Add and run legacy fallback coverage**

Add:

```ruby
  def test_legacy_pid_without_sidecar_uses_current_jar_as_identity
    Dir.mktmpdir do |dir|
      pid_file = write_pid(dir, 123)
      current_jar = File.join(dir, "app.jar")
      helper = FakeProcessHelper.new(
        alive_pids: [123],
        commands: { 123 => "java -jar #{current_jar}" }
      )
      manager = manager(dir, pid_file:, helper:, jar: current_jar)

      assert manager.running?
      assert_equal :running, manager.status
    end
  end
```

Run:

```bash
bundle exec ruby -Itest test/sjr/process_manager_test.rb \
  --name '/legacy_pid_without_sidecar/'
```

Expected: PASS immediately because Task 1 preserved `@jar` as the legacy fallback. This is an explicit compatibility characterization, not a new production behavior.

- [ ] **Step 6: Run the complete process-manager test file**

Run:

```bash
bundle exec ruby -Itest test/sjr/process_manager_test.rb
```

Expected: zero failures and zero errors.

---

### Task 5: Regression Verification and Fail-Closed Operational Cleanup

**Files:**
- Verify all Ruby sources/tests.
- Operational state: `/Users/leat/Works/Codes/RuoYi-Vue-Plus-v5.6.2/.sjr/app.pid`
- Operational state: `/Users/leat/Works/Codes/RuoYi-Vue-Plus-v5.6.2/.sjr/app.pid.jar`

- [ ] **Step 1: Run syntax and focused verification**

Run:

```bash
ruby -c lib/sjr/process_manager.rb
ruby -c test/sjr/process_manager_test.rb
bundle exec ruby -Itest test/sjr/process_manager_test.rb
```

Expected: two `Syntax OK` lines and zero test failures/errors.

- [ ] **Step 2: Compare only implementation-session changes**

Run:

```bash
diff -u /tmp/sjr-process-manager.before.rb lib/sjr/process_manager.rb || true
diff -u /tmp/sjr-process-manager-test.before.rb test/sjr/process_manager_test.rb || true
git diff --check -- lib/sjr/process_manager.rb test/sjr/process_manager_test.rb
```

Verify every delta maps to Tasks 1–4. This comparison excludes ambiguity from pre-existing dirty work.

- [ ] **Step 3: Run the full suite and compare with baseline**

Run:

```bash
bundle exec rake test > /tmp/sjr-test-final.log 2>&1
printf 'EXIT=%s\n' "$?"
```

Compare the logs with this exact parser:

```bash
bundle exec ruby <<'RUBY'
def summary(path)
  text = File.read(path)
  counts = text.match(/(\d+) runs, (\d+) assertions, (\d+) failures, (\d+) errors/)
  abort "missing Minitest summary in #{path}" unless counts
  names = text.scan(/^\s*([A-Za-z0-9_:]+#test_[^\s]+).*$/).flatten.sort.uniq
  {
    runs: Integer(counts[1], 10),
    failures: Integer(counts[3], 10),
    errors: Integer(counts[4], 10),
    names: names
  }
end
baseline = summary("/tmp/sjr-test-baseline.log")
final = summary("/tmp/sjr-test-final.log")
puts "BASELINE #{baseline.inspect}"
puts "FINAL    #{final.inspect}"
new_names = final[:names] - baseline[:names]
abort "new failing tests: #{new_names.join(', ')}" unless new_names.empty?
abort "failure count increased" if final[:failures] > baseline[:failures]
abort "error count increased" if final[:errors] > baseline[:errors]
puts "NO_NEW_FULL_SUITE_FAILURES"
RUBY
```

Acceptance criteria are enforced by the script: no new failing test names and no increase in failure/error counts. The focused suite must separately prove all new `ProcessManager` tests pass. If the six known command-builder failures remain, report them explicitly as pre-existing instead of claiming the full suite is green.

- [ ] **Step 4: Discover exactly one orphan Java process**

Run this fail-closed script:

```bash
bundle exec ruby <<'RUBY'
require "shellwords"
expected = "/Users/leat/Works/Codes/RuoYi-Vue-Plus-v5.6.2/ruoyi-admin/target/ruoyi-admin.jar"
matches = `ps axww -o pid=,command=`.lines.filter_map do |line|
  pid_text, command = line.strip.split(/\s+/, 2)
  next unless pid_text&.match?(/\A\d+\z/) && command
  argv = Shellwords.split(command)
  jar_index = argv.index("-jar")
  next unless File.basename(argv.first.to_s) == "java" && jar_index && argv[jar_index + 1] == expected
  pid = Integer(pid_text, 10)
  [pid, command] if pid.positive?
rescue ArgumentError
  nil
end
abort "expected exactly one orphan, found #{matches.length}" unless matches.length == 1
pid, command = matches.first
File.write("/tmp/sjr-approved-orphan.pid", "#{pid}\n")
puts "VERIFIED PID=#{pid} COMMAND=#{command}"
RUBY
```

Expected: exactly one verified PID is written. Zero or multiple matches abort without sending a signal.

- [ ] **Step 5: Revalidate, TERM, and poll in one bounded script**

Run:

```bash
bundle exec ruby <<'RUBY'
require "shellwords"
expected = "/Users/leat/Works/Codes/RuoYi-Vue-Plus-v5.6.2/ruoyi-admin/target/ruoyi-admin.jar"
pid = Integer(File.read("/tmp/sjr-approved-orphan.pid").strip, 10)
abort "invalid PID" unless pid.positive?
command = `ps -p #{pid} -o command=`.strip
argv = Shellwords.split(command)
jar_index = argv.index("-jar")
valid = File.basename(argv.first.to_s) == "java" && jar_index && argv[jar_index + 1] == expected
abort "PID identity changed; refusing TERM" unless valid
Process.kill("TERM", pid)
exited = 20.times.any? do
  sleep 0.25
  begin
    Process.kill(0, pid)
    false
  rescue Errno::ESRCH
    true
  end
end
abort "PID #{pid} did not exit after TERM; KILL requires new confirmation" unless exited
File.delete("/tmp/sjr-approved-orphan.pid") if File.exist?("/tmp/sjr-approved-orphan.pid")
puts "STOPPED PID=#{pid}"
RUBY
```

Expected: the exact verified PID exits within five seconds. The script never sends `KILL`.

- [ ] **Step 6: Clean stale SJR files through the fixed local code**

Run:

```bash
bundle exec ruby -Ilib <<'RUBY'
require "sjr"
root = "/Users/leat/Works/Codes/RuoYi-Vue-Plus-v5.6.2"
manager = SJR::ProcessManager.new(
  root: root,
  pid_file: ".sjr/app.pid",
  log_file: ".sjr/app.log",
  jar: nil
)
result = manager.stop
abort "expected stale stop to return false, got #{result.inspect}" unless result == false
pid_file = File.join(root, ".sjr/app.pid")
jar_file = "#{pid_file}.jar"
abort "stale state remains" if File.exist?(pid_file) || File.exist?(jar_file)
puts "STALE_STATE_CLEANED"
RUBY
```

Expected: `STALE_STATE_CLEANED`. If the PID has been reused by a live process, the fixed code refuses cleanup rather than signaling it.

- [ ] **Step 7: Run final focused verification**

Run:

```bash
bundle exec ruby -Itest test/sjr/process_manager_test.rb
```

Expected: zero failures and zero errors.

- [ ] **Step 8: Report without committing pre-existing work**

Run:

```bash
git status --short
diff -u /tmp/sjr-process-manager.before.rb lib/sjr/process_manager.rb || true
diff -u /tmp/sjr-process-manager-test.before.rb test/sjr/process_manager_test.rb || true
```

Report implementation deltas separately from pre-existing changes. Do not create a source commit that captures unrelated uncommitted work.

## Technical Vocabulary / 技术词汇

- **four-state classification** — 四状态分类
- **dead-first evaluation** — 优先判断进程是否已退出
- **existing-state identity** — 已有状态的进程身份
- **new-start identity** — 新启动进程的身份
- **process-group signaling** — 向整个进程组发送信号
- **unverifiable state** — 无法安全验证的状态
- **fail-closed** — 条件不明确时拒绝继续的安全策略
- **baseline failure** — 修改前已经存在的测试失败
- **bounded polling** — 有明确次数/时长上限的轮询
- **operational cleanup** — 与代码实现分离的运行环境清理

## 中文审查清单

- [ ] 是否先保存目标文件和全量测试基线？
- [ ] 每个生产行为变化前是否都有独立、按预期失败的测试？
- [ ] 是否覆盖 sidecar、当前探测 JAR、实际命令 JAR 三种身份来源？
- [ ] 是否证明 `0` 和负 PID 不会进入任何进程 API？
- [ ] 是否覆盖空命令行、命令检查异常和缺少 expected JAR？
- [ ] 是否确保 dead 判断早于 sidecar/命令行读取？
- [ ] 是否确保 unknown 状态不删除文件、不启动进程、不发送信号？
- [ ] 是否区分新增失败和 6 个已知全量测试基线失败？
- [ ] 是否只向完整路径再次核对后的唯一 PID 发送 `TERM`？
- [ ] 是否避免把工作区既有改动误提交？
