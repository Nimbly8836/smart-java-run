# Smart Java Run Design

## Context

This repository will provide a Ruby command line tool named `sjr` for starting, stopping, and inspecting Spring Boot Java applications with minimal parameters. The current project directory is empty, so this is a new CLI implementation.

The tool should support normal Java execution, optional JRebel execution, daemon mode, project-local state files, and `mise` integration through tasks. Project configuration lives in `sjr.toml`; `mise` is only a convenient task runner and is not the primary configuration source.

## Goals

- Provide a small command surface for daily Spring Boot development.
- Auto-detect Maven and Gradle Spring Boot projects where possible.
- Auto-build runnable jars when configured to do so.
- Support optional JRebel through config or command line flags.
- Support foreground and daemon execution.
- Allow `start`, `stop`, `restart`, `status`, and `logs` from the project root or child directories.
- Store pid and log files under project-local `.sjr/` by default.
- Integrate with `mise` by documenting task entries that call `sjr`.

## Non-Goals

- Do not require `mise` to use the CLI.
- Do not manage JRebel licensing or activation.
- Do not implement a full production process supervisor.
- Do not support non-Spring Java applications in the first version beyond generic `java -jar` behavior.
- Do not mutate existing `mise.toml` automatically in the first version.

## Recommended Approach

Build a Ruby CLI plus project-local `sjr.toml` configuration. `sjr` owns project detection, config parsing, build detection, command construction, daemon handling, pid management, logs, and JRebel resolution. `mise` integration is implemented as documented task snippets that call the CLI.

This keeps configuration clear and avoids coupling the tool to `mise` internals while still giving projects short commands such as `mise run start`.

## Command Surface

```bash
sjr init
sjr start [--daemon | --foreground] [--jrebel] [--profile dev] [--jar target/app.jar]
sjr stop [--force]
sjr restart [same options as start]
sjr status
sjr logs [--follow]
```

## Configuration

`sjr.toml` is the primary project config file.

```toml
[app]
name = "demo-service"
jar = ""
build = "auto"

[run]
daemon = false
profiles = "dev"
java_opts = "-Xms512m -Xmx1024m"
app_args = "--server.port=8080"

[jrebel]
enabled = false
agent_path = ""

[paths]
pid_file = ".sjr/app.pid"
log_file = ".sjr/app.log"
```

### Configuration Behavior

- `app.jar` empty means auto-detect the jar from `target/*.jar` or `build/libs/*.jar`.
- `app.build = "auto"` means build automatically when no runnable jar is found.
- `run.daemon` controls default start mode; if absent, foreground mode is used.
- Command line flags override `sjr.toml` values.
- `jrebel.enabled = false` means no JRebel handling occurs.
- `paths.pid_file` and `paths.log_file` default to `.sjr/app.pid` and `.sjr/app.log` under the project root.

## Mise Integration

`mise` integration is documented rather than required. A project can add tasks like this:

```toml
[tasks.start]
run = "sjr start"

[tasks.stop]
run = "sjr stop"

[tasks.restart]
run = "sjr restart"

[tasks.status]
run = "sjr status"

[tasks.dev]
run = "sjr start --jrebel"
```

`sjr init` may print this snippet when it detects `mise.toml` or `.mise.toml`, but it should not edit those files automatically in the first version.

## Project Detection

When invoked, `sjr` searches upward from the current directory for a project root. It considers a directory a candidate root when it contains one of:

- `sjr.toml`
- `pom.xml`
- `build.gradle`
- `build.gradle.kts`
- `mvnw`
- `gradlew`

If multiple candidates exist, the closest directory containing `sjr.toml` wins. Otherwise, the closest Maven or Gradle project root wins.

## Build And Jar Detection

Jar detection order:

1. Explicit `--jar` argument.
2. `app.jar` from `sjr.toml`.
3. Spring Boot-like jars under `target/*.jar`.
4. Spring Boot-like jars under `build/libs/*.jar`.

The detector should avoid obvious source, javadoc, plain, and original jars where possible.

If no jar is found and `app.build = "auto"`, build command detection order is:

1. `./mvnw package -DskipTests`
2. `mvn package -DskipTests`
3. `./gradlew bootJar`
4. `gradle bootJar`

After a successful build, jar detection runs again. If still no jar is found, `sjr` returns an actionable error.

## Java Command Construction

The final command shape is:

```bash
java [jrebel-agent] [java_opts] -jar <jar> [spring-profile] [app_args]
```

Profile handling:

- `--profile dev` overrides `run.profiles`.
- A configured or provided profile becomes `--spring.profiles.active=<value>`.
- If `app_args` already contains `--spring.profiles.active`, the explicit app arg should not be duplicated.

## JRebel Support

JRebel is disabled by default. It is enabled only when one of these is true:

- `sjr start --jrebel`
- `jrebel.enabled = true` in `sjr.toml`

When enabled, agent resolution order is:

1. `jrebel.agent_path` from `sjr.toml`.
2. `JREBEL_JAR` environment variable.
3. `JREBEL_HOME/jrebel.jar`.
4. `~/.jrebel/jrebel.jar`.
5. `~/jrebel/jrebel.jar`.

If JRebel is enabled but no agent jar is found, `sjr` exits with a clear message explaining how to set `jrebel.agent_path`, set `JREBEL_JAR`, or disable JRebel.

## Daemon And Process Management

Foreground mode is the safe default when `run.daemon` is absent. If `run.daemon` is present, it controls the default behavior. `--daemon` and `--foreground` override config.

Daemon mode behavior:

- Create `.sjr/` if needed.
- Redirect stdout and stderr to `paths.log_file`.
- Write the child process id to `paths.pid_file`.
- Refuse to start if an active pid already exists for the current project.

Stop behavior:

- Read the pid file.
- Verify the process exists.
- Verify the command line appears to match the current project's jar before terminating.
- Send `TERM` first.
- If the process does not exit within a timeout, report that `sjr stop --force` can be used.
- `--force` may send `KILL` after the normal graceful attempt fails.

Stale pid behavior:

- If the pid file exists but the process is gone, remove the stale pid file.
- `start` may then continue.
- `status` should report not running.

## Status And Logs

`sjr status` displays:

- Project name.
- Project root.
- Running state.
- pid, when running.
- Jar path.
- Daemon mode.
- JRebel enabled state.
- Log file path.

`sjr logs` displays the configured log path and recent log output when available. `sjr logs --follow` tails the log file until interrupted.

## Error Handling

Errors should be concise and actionable.

- No Spring Boot project found: suggest running from a Maven or Gradle project or using `sjr init`.
- Build command unavailable: explain which files or commands were checked.
- Build failed: show the actual command and preserve its output.
- Jar not found after build: explain jar search locations and suggest `--jar` or `app.jar`.
- JRebel enabled but missing: suggest `jrebel.agent_path`, `JREBEL_JAR`, or disabling JRebel.
- Already running: show pid, jar, and log path.
- Stop mismatch: refuse to kill and explain that the pid does not match this project.

## Testing Strategy

Unit tests should cover:

- TOML config parsing and defaults.
- Project root detection.
- Maven and Gradle build command detection.
- Jar selection and jar exclusion rules.
- Java command construction.
- Profile argument deduplication.
- JRebel agent resolution.
- Daemon option precedence.
- Stale pid detection.

Integration tests should cover:

- `sjr init` creates `sjr.toml`.
- `sjr status` works with no running process.
- Missing jar error is actionable.
- Daemon start writes pid and log files.
- Stop removes or invalidates the pid for a managed process.

## Open Implementation Notes

- Use the smallest practical Ruby dependency set.
- Prefer the Ruby standard library for CLI parsing and process handling where reasonable.
- A TOML parser dependency may be needed unless a minimal parser is implemented for this config shape.
- Keep the first version focused on local development and Spring Boot jar startup.
