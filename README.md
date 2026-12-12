# smart-java-run

`smart-java-run` provides the `sjr` command for running Spring Boot jar applications from a project directory. It can detect Maven or Gradle projects, build jars, run in the foreground or as a daemon, stop a managed process, list configured projects, show status, and inspect daemon logs.

## Install From This Repo

```sh
bundle install
bundle exec ruby bin/sjr --help
```

For local development, run commands through Bundler:

```sh
bundle exec ruby bin/sjr start
```

## Commands

```sh
sjr init
sjr start [--daemon|--foreground] [--jar PATH] [--module MODULE] [--profile NAME] [--jrebel] [--watch] [--watch-backend BACKEND]
sjr stop [--force]
sjr restart [--jar PATH] [--module MODULE] [--profile NAME] [--jrebel] [--watch] [--watch-backend BACKEND]
sjr list [PATH] [--global|-g|--all|-a] [--running] [--prune] [--format text|json]
sjr inspect [--format text|json] [--module MODULE] [--jar PATH] [--watch-backend BACKEND]
sjr status
sjr logs [--tail LINES] [--level LEVEL] [--follow]
sjr update
sjr version
sjr mcp
```

`sjr list [PATH]` recursively lists configured SJR projects below `PATH` (the current directory by default). It reports each app name, application status, watcher status, port, PID, runnable JAR, and project root. For running applications, SJR queries actual listening TCP ports via `lsof` first; when stopped or when no listener is detected, it falls back to `--server.port` in `app_args`, `[env].SERVER_PORT`, or project `.env` `SERVER_PORT` (marked `(cfg)` while running), otherwise `-` (or `unavailable` if `lsof` fails). Listing never builds or starts an application.

Use `sjr list --global` (aliases `-g`, `--all`, `-a`) to view **all** known SJR projects across the machine—both running and stopped. SJR automatically records projects into `~/.sjr/projects.json` (override with `SJR_REGISTRY_PATH`) whenever you run `init`, `update`, `start`, `stop`, `restart`, `status`, `logs`, `inspect`, or `list`, and merges that registry with currently running SJR-managed processes discovered globally. Combine with `--running` to show only active projects, `--prune` to remove deleted directories from the registry, or `--format json` for machine-readable output.

`sjr inspect` is a read-only plan for the current project. It reports detected modules, JAR candidates and selection reasons, the build command, and the effective watch backend. Use `--format json` for automation. Select a Maven/Gradle module with `--module`; `--watch-backend sjr_polling` uses SJR's debounced watcher, while `gradle_continuous` delegates continuous compilation to Gradle.

`sjr start` searches upward from the current directory for `sjr.toml`, Maven files (`pom.xml`, `mvnw`), or Gradle files (`build.gradle`, `build.gradle.kts`, `gradlew`). If build mode is `auto`, it runs the detected build command before starting:

- Maven wrapper: `./mvnw package -DskipTests`
- Maven: `mvn package -DskipTests`
- Gradle wrapper: `./gradlew bootJar -x test`
- Gradle: `gradle bootJar -x test`

Jar detection prefers `--jar`, then `[app].jar`, then root `target/*.jar`, then root `build/libs/*.jar`, then nested module `**/target/*.jar` and `**/build/libs/*.jar`. With `[app].module` or `--module`, discovery is restricted to that module. Nested detection prefers Maven Spring Boot repackaged jars with a sibling `.jar.original` file. Source, javadoc, plain, and `original-*` jars are ignored.

## Configuration

Run `sjr init` to create `sjr.toml`:

```toml
[app]
name = "app"
# module = "service-api"
build = "auto"
skip_tests = true
# jar = "target/app.jar"

[run]
daemon = true
# profiles = "dev"
java_opts = "-Xmx1g"
app_args = "--server.port=8080"

[env]
# Values here override variables from the project-root .env file.
# SPRING_PROFILES_ACTIVE = "dev"
# APP_ENV = "local"

[jrebel]
enabled = false
agent_path = ""
# Example native agent path: "/Users/me/Library/Application Support/JetBrains/IntelliJIdea2026.1/plugins/jr-ide-idea/jrebel6/lib/libjrebel64.dylib"

[paths]
pid_file = ".sjr/app.pid"
log_file = ".sjr/app.log"
```

The entire `[watch]` section is optional. When omitted, sjr detects Java/resource source directories, selects the Maven or Gradle compile command, uses the polling backend, and applies `interval = 1.0` and `debounce = 1.0`. Add `[watch]` only when you need to override those defaults, for example:

```toml
[watch]
# enabled = true              # unnecessary when [jrebel].enabled = true
# paths = ["src/main/java"]   # auto-detected otherwise
# command = "mvn compile"     # inferred otherwise
# debounce = 1.0
```

Run `sjr update` to add newly introduced default keys to an existing `sjr.toml` without overwriting your current values.

## MCP

`smart-java-run` can run as a stdio MCP server for AI agents:

```sh
sjr mcp
# or
sjr-mcp
```

Phase 1 MCP tools:

- `sjr_init`
- `sjr_start`
- `sjr_stop`
- `sjr_restart`
- `sjr_status`
- `sjr_logs`
- `sjr_discover`
- `sjr_list`

`sjr_init` supports `mode: "basic" | "smart"`, `dryRun`, `confirm`, and `overwrite`. Smart mode detects Maven/Gradle projects and infers safe watch paths automatically.

`[app].skip_tests` defaults to `true` for fast starts. Set it to `false` to run tests during the automatic Maven or Gradle build. `java_opts` and `app_args` are split with shell-like quoting.

At startup, sjr automatically loads `.env` from the detected project root. The file is optional and supports standard dotenv syntax such as comments, quoted values, `export KEY=value`, and variable expansion. Environment precedence is `[env]` in `sjr.toml`, then `.env`, then the shell that launched sjr. The merged environment is passed to build commands, foreground and daemon Java processes, and watch compilation. Values are not printed by sjr. Keep secrets out of version control; add `.env` to the target project's `.gitignore` when it contains local credentials.

`--profile` overrides configured profiles and adds `--spring.profiles.active=<profile>` unless the argument is already present; if both `[env].SPRING_PROFILES_ACTIVE` and `[run].profiles` are set, Spring command-line profile arguments normally take precedence.

## JRebel

Enable JRebel with `--jrebel`, `[jrebel].enabled = true`, or the shorthand `jrebel = true`. `agent_path` supports both Java agents and native agents. `.jar` paths are passed as `-javaagent:<path>`, while `.dylib`, `.so`, and `.dll` paths are passed as `-agentpath:<path>`.

For example, either of these is valid:

```toml
jrebel = true
```

```toml
[jrebel]
enabled = true
```

Or configure an explicit agent path:

```toml
[jrebel]
enabled = true
agent_path = "/Users/me/.jrebel/jrebel.jar"
```

```toml
[jrebel]
enabled = true
agent_path = "/Users/me/Library/Application Support/JetBrains/IntelliJIdea2026.1/plugins/jr-ide-idea/jrebel6/lib/libjrebel64.dylib"
```

Agent lookup order is:

1. `[jrebel].agent_path`
2. `JREBEL_LIB` (direct path to a native library or JAR)
3. `JREBEL_JAR`
4. Native libraries under `JREBEL_HOME/lib/` for the current OS (`libjrebel64.dylib`, `libjrebel64.so`, or `jrebel64.dll`)
5. `JREBEL_HOME/jrebel.jar`
6. `JREBEL_HOME/lib/jrebel.jar`
7. `~/.jrebel/jrebel.jar`
8. `~/jrebel/jrebel.jar`

`JREBEL_LIB`, `JREBEL_JAR`, and `JREBEL_HOME` are read from the effective environment. That includes variables exported by the shell as well as values in the project `.env` file or `[env]` in `sjr.toml`. Therefore, with a standard JRebel installation, this is enough:

```env
JREBEL_HOME=/path/to/jrebel
```

No `agent_path` entry is needed.

For Maven projects with `[app].build = "auto"`, enabling JRebel writes a `rebel.xml` into each standard Java reactor module’s `target/classes` before `package`, preserving existing custom mappings. Automatic mappings expose only `.class` files, so tools such as MyBatis do not discover both packaged and workspace copies of mapper XML. Resource hot reload, custom Maven output directories, Gradle and prebuilt JARs need their own mappings. Use `sjr inspect --format json` or MCP `sjr_discover` to see the effective watcher paths and mapping mode. The generated files contain local paths: use a separate clean build without JRebel for distribution.

## Watch Auto Compile

When JRebel is enabled with `--jrebel` or `[jrebel].enabled = true`, `sjr start` and `sjr restart` automatically start the watcher. `--watch` or `[watch].enabled = true` also enables watching without JRebel. There is currently no `--no-watch` option. JRebel reloads compiled classes; `sjr` does not reload `.java` files directly.

Watch mode is debounced for bursty edits. When files keep changing, `sjr` waits until they have been quiet for `[watch].debounce` seconds, then runs a single compile. If more changes happen during that compile, `sjr` schedules one follow-up compile after the quiet window.

When `[watch].command` is empty, `sjr` infers a compile command:

- Maven wrapper: `./mvnw compile -DskipTests`
- Maven: `mvn compile -DskipTests`
- Gradle wrapper: `./gradlew classes -x test`
- Gradle: `gradle classes -x test`

Watcher output goes to `.sjr/watch.log` in daemon mode. Stop the watcher with `sjr stop`. `backend = "sjr_polling"` uses the SJR watcher and debounce settings; `backend = "gradle_continuous"` is available for Gradle projects and runs Gradle's continuous build mode instead.

Omit `watch.paths` for automatic discovery. For Maven, SJR follows the root POM and its nested, statically declared reactor modules, looking for `src/main/java` and `src/main/resources`. Modules activated only by Maven profiles and custom source directories can still be specified explicitly. Other project types use directory discovery. An explicit `watch.paths` remains an override, not an addition. Omit `watch.command` to use the inferred build-tool compile command. After changing the watcher configuration or adding JRebel mappings to a previously built JAR, restart once so the new configuration is loaded.

`sjr start --daemon` refuses to start a duplicate managed app or watcher when one is already running. Remove dangerous watch paths such as `target`, `target/classes`, `build`, or `build/classes`; those output directories can trigger compile loops and are rejected.

## Daemon Behavior

`sjr status` keeps the app state on the first line. For a running managed app it also shows the PID and the actual TCP ports listening on that process (including additional listeners, such as a separate management port). It does not guess from configuration. `none` means no listeners were found; `unavailable` means SJR could not query them with `lsof`. The MCP `sjr_status` tool exposes the same information in `data.app.pid` and `data.app.listening_ports` (null if the query is unavailable).

Daemon mode writes the pid to `.sjr/app.pid` and writes output to `.sjr/app.log`. A `.meta` sidecar records the PID start token and managed command identity; if identity cannot be verified, status reports `unknown` and stop/start fail closed rather than signaling an unrelated PID. Legacy pid files without metadata continue to use command-line verification. The log file is replaced on each daemon start or restart, so old startup failures do not mix with the latest run. `sjr logs` prints the log file contents, `sjr logs --tail 50` prints the last 50 lines, `sjr logs --level ERROR` filters matching log lines case-insensitively, and `sjr logs --follow` follows the log with `tail -f`. `sjr stop` only stops a process whose identity and command line match the managed process. SJR waits up to 10 seconds per managed process (app and watcher) after `TERM`. On timeout it reports the PID and retains the state files. With `sjr stop --force`, it rechecks the process identity, sends `KILL` and waits for exit before removing the state files. `sjr restart` shows build and shutdown progress, leaves the running app alone if the build fails, and aborts if graceful shutdown times out.

## mise

Example `mise.toml` tasks:

```toml
[tasks.start]
run = "bundle exec ruby bin/sjr start"

[tasks.stop]
run = "bundle exec ruby bin/sjr stop"

[tasks.logs]
run = "bundle exec ruby bin/sjr logs"
```
