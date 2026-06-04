# Smart Java Run Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build a Ruby CLI named `sjr` that starts, stops, restarts, inspects, and tails logs for Spring Boot jar applications with optional JRebel and daemon support.

**Architecture:** The CLI is a small Ruby application with focused service objects under `lib/sjr/`. `bin/sjr` parses arguments and delegates to `SJR::CLI`; config parsing, project detection, jar/build detection, JRebel resolution, command construction, and process management are isolated so they can be tested directly.

**Tech Stack:** Ruby, Bundler, Minitest, `OptionParser`, `Open3`, `FileUtils`, `Shellwords`, `Timeout`, and `toml-rb`.

---

## File Structure

- Create: `Gemfile` for dependencies.
- Create: `smart_java_run.gemspec` for packaging the `sjr` executable.
- Create: `bin/sjr` as the executable entrypoint.
- Create: `lib/sjr.rb` as the top-level require file.
- Create: `lib/sjr/version.rb` for versioning.
- Create: `lib/sjr/config.rb` for `sjr.toml` defaults and parsing.
- Create: `lib/sjr/project.rb` for upward project-root detection.
- Create: `lib/sjr/detectors.rb` for jar and build command detection.
- Create: `lib/sjr/jrebel.rb` for JRebel agent resolution.
- Create: `lib/sjr/command_builder.rb` for Java command assembly.
- Create: `lib/sjr/process_manager.rb` for pid, daemon, stop, status, and logs.
- Create: `lib/sjr/cli.rb` for command routing and user-facing output.
- Create: `test/test_helper.rb` and `test/sjr/*_test.rb` for Minitest coverage.
- Create: `README.md` for usage and `mise` integration.

## Task 1: Project Skeleton

**Files:**
- Create: `Gemfile`
- Create: `smart_java_run.gemspec`
- Create: `bin/sjr`
- Create: `lib/sjr.rb`
- Create: `lib/sjr/version.rb`
- Create: `test/test_helper.rb`

- [ ] **Step 1: Add skeleton files**

Implement a Bundler-based Ruby project with gem name `smart_java_run`, executable `sjr`, Ruby `>= 3.1`, runtime dependency `toml-rb`, and test dependencies `minitest` and `rake`. `bin/sjr` must load `lib/sjr` and exit with `SJR::CLI.new(ARGV, stdout: $stdout, stderr: $stderr).run`.

- [ ] **Step 2: Verify dependency installation**

Run: `bundle install`

Expected: exit 0 and installs dependencies.

- [ ] **Step 3: Verify test bootstrap**

Run: `bundle exec ruby -Itest -e 'Dir["test/**/*_test.rb"].each { |f| require_relative f }'`

Expected: exit 0. Before tests exist, 0 runs is acceptable.

- [ ] **Step 4: Make executable runnable**

Run: `chmod +x bin/sjr`

Expected: exit 0.

## Task 2: Config And Project Detection

**Files:**
- Modify: `lib/sjr.rb`
- Create: `lib/sjr/config.rb`
- Create: `lib/sjr/project.rb`
- Create: `test/sjr/config_test.rb`
- Create: `test/sjr/project_test.rb`

- [ ] **Step 1: Write failing config tests**

Cover these exact expectations: missing config gives `app_name = "app"`, `jar = nil`, `build = "auto"`, `daemon = nil`, `profiles = nil`, empty `java_opts`, empty `app_args`, JRebel disabled, `pid_file = ".sjr/app.pid"`, and `log_file = ".sjr/app.log"`. A populated `sjr.toml` must parse `[app]`, `[run]`, `[jrebel]`, and `[paths]`, splitting `java_opts` and `app_args` with shell-like quoting.

- [ ] **Step 2: Run config tests and confirm failure**

Run: `bundle exec ruby -Itest test/sjr/config_test.rb`

Expected: FAIL because `SJR::Config` is not implemented.

- [ ] **Step 3: Implement config parsing**

Create `SJR::Config` with `.load(path)` and reader methods for all configured fields. Use `TomlRB.load_file` when a path exists, standard defaults when path is nil, and `Shellwords.split` for string option fields.

- [ ] **Step 4: Verify config tests pass**

Run: `bundle exec ruby -Itest test/sjr/config_test.rb`

Expected: PASS.

- [ ] **Step 5: Write failing project detection tests**

Cover upward detection from child directories, `sjr.toml` taking precedence over build files, Maven detection via `pom.xml` or `mvnw`, and Gradle detection via `build.gradle`, `build.gradle.kts`, or `gradlew`.

- [ ] **Step 6: Implement project detection**

Create `SJR::Project.find(start_dir)` returning an object with `root`, `config_path`, and `type`. The closest `sjr.toml` root wins; otherwise the closest Maven or Gradle root wins.

- [ ] **Step 7: Verify project tests pass**

Run: `bundle exec ruby -Itest test/sjr/project_test.rb`

Expected: PASS.

## Task 3: Jar, Build, And JRebel Detection

**Files:**
- Modify: `lib/sjr.rb`
- Create: `lib/sjr/detectors.rb`
- Create: `lib/sjr/jrebel.rb`
- Create: `test/sjr/detectors_test.rb`
- Create: `test/sjr/jrebel_test.rb`

- [ ] **Step 1: Write failing detector tests**

Cover jar priority: explicit `--jar`, configured `app.jar`, `target/*.jar`, then `build/libs/*.jar`. Cover exclusion of `*-sources.jar`, `*-javadoc.jar`, `*-plain.jar`, and `original-*.jar`. Cover build command priority: `./mvnw package -DskipTests`, `mvn package -DskipTests`, `./gradlew bootJar`, then `gradle bootJar`.

- [ ] **Step 2: Implement detector logic**

Create `SJR::Detectors.find_jar(root:, explicit_jar:, config_jar:)` and `SJR::Detectors.build_command(root:)`. Return absolute jar paths and command arrays.

- [ ] **Step 3: Verify detector tests pass**

Run: `bundle exec ruby -Itest test/sjr/detectors_test.rb`

Expected: PASS.

- [ ] **Step 4: Write failing JRebel tests**

Cover disabled JRebel returning nil, configured `agent_path` winning, `JREBEL_JAR`, `JREBEL_HOME/jrebel.jar`, `~/.jrebel/jrebel.jar`, and `~/jrebel/jrebel.jar` lookup order. Cover enabled but missing agent raising a clear error.

- [ ] **Step 5: Implement JRebel resolver**

Create `SJR::JRebel.resolve(enabled:, agent_path:, env: ENV, home: Dir.home)` returning `nil` when disabled or an absolute jar path when enabled. Raise `SJR::JRebel::MissingAgent` with a message naming `jrebel.agent_path`, `JREBEL_JAR`, and disabling JRebel.

- [ ] **Step 6: Verify JRebel tests pass**

Run: `bundle exec ruby -Itest test/sjr/jrebel_test.rb`

Expected: PASS.

## Task 4: Java Command Construction

**Files:**
- Modify: `lib/sjr.rb`
- Create: `lib/sjr/command_builder.rb`
- Create: `test/sjr/command_builder_test.rb`

- [ ] **Step 1: Write failing command-builder tests**

Cover command shape `java [jrebel-agent] [java_opts] -jar <jar> [spring-profile] [app_args]`, `--profile` overriding config profiles, no duplicate `--spring.profiles.active` when app args already contain it, and no JRebel arg when disabled.

- [ ] **Step 2: Implement command builder**

Create `SJR::CommandBuilder.build(jar:, java_opts:, app_args:, profile:, jrebel_agent:)` returning an array suitable for `Process.spawn`. Add `-javaagent:<path>` only when JRebel agent is present.

- [ ] **Step 3: Verify command-builder tests pass**

Run: `bundle exec ruby -Itest test/sjr/command_builder_test.rb`

Expected: PASS.

## Task 5: Process Management

**Files:**
- Modify: `lib/sjr.rb`
- Create: `lib/sjr/process_manager.rb`
- Create: `test/sjr/process_manager_test.rb`

- [ ] **Step 1: Write failing process-manager tests**

Cover stale pid detection, active pid detection, refusing to stop a pid whose command line does not include the expected jar path, daemon start creating `.sjr`, pid file, and log file, graceful `TERM`, and `--force` sending `KILL` only after graceful stop fails.

- [ ] **Step 2: Implement process manager**

Create `SJR::ProcessManager` with `running?`, `status`, `start_daemon(command)`, `stop(force: false)`, and `log_path`. Use injectable process helpers in tests so tests do not kill real Java processes.

- [ ] **Step 3: Verify process-manager tests pass**

Run: `bundle exec ruby -Itest test/sjr/process_manager_test.rb`

Expected: PASS.

## Task 6: CLI Integration And Documentation

**Files:**
- Modify: `lib/sjr.rb`
- Create: `lib/sjr/cli.rb`
- Create: `test/sjr/cli_test.rb`
- Create: `README.md`

- [ ] **Step 1: Write failing CLI tests**

Cover `sjr init`, `start`, `stop`, `restart`, `status`, `logs`, unknown command, `--daemon`, `--foreground`, `--jrebel`, `--profile`, `--jar`, and `stop --force`. Tests should assert exit codes and user-facing messages, not private implementation details.

- [ ] **Step 2: Implement CLI**

Create `SJR::CLI` using `OptionParser`. Wire commands to config/project detection, detectors, JRebel resolver, command builder, and process manager. `init` writes a default `sjr.toml` and prints a `mise` task snippet when `mise.toml` or `.mise.toml` exists.

- [ ] **Step 3: Write README**

Document install-from-repo usage, `sjr init`, `sjr start/stop/restart/status/logs`, `sjr.toml`, JRebel configuration, daemon behavior, automatic build behavior, and `mise` task examples.

- [ ] **Step 4: Verify full suite**

Run: `bundle exec ruby -Itest -e 'Dir["test/**/*_test.rb"].each { |f| require_relative f }'`

Expected: PASS with all tests green.

- [ ] **Step 5: Verify executable help path**

Run: `bundle exec ruby bin/sjr --help`

Expected: exit 0 and output includes `start`, `stop`, `restart`, `status`, `logs`, and `init`.

## Final Verification

- [ ] Run: `bundle exec ruby -Itest -e 'Dir["test/**/*_test.rb"].each { |f| require_relative f }'`
- [ ] Run: `bundle exec ruby bin/sjr --help`
- [ ] Run: `git status --short` and verify only intended project files are changed under `smart-java-run/`.
- [ ] Do not commit unless the user explicitly asks for commits.

## Spec Coverage Check

- Project config via `sjr.toml`: Task 2 and Task 6.
- `mise` integration through documented tasks: Task 6.
- Spring Boot project and jar detection: Task 2 and Task 3.
- Auto build: Task 3 and Task 6.
- JRebel support: Task 3, Task 4, and Task 6.
- Foreground and daemon behavior: Task 5 and Task 6.
- Stop/status/logs from root or child directories: Task 2, Task 5, and Task 6.
- Actionable errors: Task 3, Task 5, and Task 6.
- Tests: every task starts with failing tests and ends with verification.
