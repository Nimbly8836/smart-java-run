# smart-java-run

`smart-java-run` provides the `sjr` single-binary CLI and stdio MCP server for running and managing Spring Boot applications. It detects Maven or Gradle projects, builds runnable JARs, manages background daemons with PID identity safety, watches source files via native OS events (FSEvents/inotify), integrates JRebel hot reload automatically, tracks all known projects and live TCP ports globally, and exposes structured MCP tools for AI agents.

## Install From This Repo

```sh
cargo install --path .
sjr --help
```

Or build a release binary directly:

```sh
cargo build --release
./target/release/sjr --help
```

## Commands

```sh
sjr init [TARGET] [--mode smart|basic] [--overwrite]
sjr start [TARGET] [--daemon|--foreground] [--jar PATH] [--module MODULE] [--profile NAME] [--jrebel] [--watch|--no-watch] [--watch-backend BACKEND]
sjr stop [TARGET] [--force]
sjr restart [TARGET] [--jar PATH] [--module MODULE] [--profile NAME] [--jrebel] [--watch|--no-watch] [--watch-backend BACKEND]
sjr list [PATH] [--global|-g|--all|-a] [--running] [--prune] [--format text|json]
sjr ps [--running] [--prune] [--format text|json]
sjr inspect [TARGET] [--format text|json] [--module MODULE] [--jar PATH] [--watch-backend BACKEND]
sjr status [TARGET] [--format text|json]
sjr logs [TARGET] [--watch] [--tail LINES] [--level LEVEL] [--follow]
sjr update [TARGET]
sjr version
sjr mcp
```

- **`[TARGET]`** is optional: omit it inside a project directory to operate on the current project, or pass a **project directory path** or **registered project name** from anywhere (e.g. `sjr stop orders`, `sjr logs orders --tail 100`, `sjr restart orders`).
- **`sjr ps`** is a shortcut for `sjr list --global`. Output is auto-aligned in interactive terminals, tab-separated (TSV) when piped, and structured JSON with `--format json`.

### Project Discovery & Ports (`sjr list` / `sjr ps`)

- `sjr list [PATH]` recursively scans `PATH` (current directory by default) for `sjr.toml` projects and auto-registers them in `~/.sjr/projects.json` (override via `SJR_REGISTRY_PATH`).
- `sjr ps` / `sjr list --global` (aliases `-g`, `--all`, `-a`) merges the global registry with all currently running SJR-managed processes across the machine, showing both running and stopped projects.
- **Ports**: for running apps, SJR queries actual listening TCP ports via `lsof` (including extra management ports). When stopped or no listener is open yet, it falls back to `--server.port` in `app_args`, `[env].SERVER_PORT`, or project `.env` `SERVER_PORT` (marked `(cfg)` while running).
- Use `--running` to filter active projects and `--prune` to remove deleted directories from the registry.

### Zero-Config & Minimal `sjr.toml`

`sjr` works without any `sjr.toml` at all: it defaults `app.name` to the project directory name, auto-detects Maven/Gradle builds (`skip_tests = true`), runs in daemon mode, stores runtime files in `.sjr/`, infers watch paths from Maven reactor POMs or source directories, and auto-detects JRebel agents.

`sjr init` writes a minimal `sjr.toml` (all existing v0.1 `sjr.toml` keys remain 100% compatible):

```toml
[app]
name = "my-service"

[run]
# profiles = "dev"
# java_opts = "-Xmx1g"
# app_args = "--server.port=8080"

[env]
# Overrides values from the project-root .env file.
# SPRING_PROFILES_ACTIVE = "dev"

[jrebel]
enabled = false
```

Optional overrides you can add when needed:

- `[app]`: `module = "service-api"`, `jar = "target/app.jar"`, `build = "auto" | "none"`, `skip_tests = true | false`
- `[run]`: `daemon = true | false`
- `[jrebel]`: `agent_path = "..."` (or top-level shorthand `jrebel = true`)
- `[watch]`: `enabled = true`, `paths = ["src/main/java"]`, `command = "mvn compile"`, `debounce = 1.0`, `backend = "auto" | "sjr_native" | "gradle_continuous"`
- `[paths]`: `pid_file = ".sjr/app.pid"`, `log_file = ".sjr/app.log"`

At startup, SJR loads `.env` from the project root if present. Precedence is `[env]` in `sjr.toml` > `.env` > shell environment.

### JRebel & Native Event Watcher

Enable JRebel with `--jrebel`, `[jrebel].enabled = true`, or `jrebel = true`. Agent lookup order:

1. `[jrebel].agent_path`
2. `JREBEL_LIB`
3. `JREBEL_JAR`
4. Native library or JAR under `JREBEL_HOME`
5. `~/.jrebel/jrebel.jar` and `~/jrebel/jrebel.jar`
6. **Automatic IntelliJ IDEA plugin detection** (newest installed JetBrains IDE under `~/Library/Application Support/JetBrains/*/plugins/jr-ide-idea/jrebel6/lib/` on macOS, `~/.local/share/JetBrains/` on Linux)

For Maven projects with `build = "auto"`, enabling JRebel writes `rebel.xml` into each standard Java reactor module's `target/classes` before `package` while preserving custom user mappings.

Enabling JRebel or `--watch` starts a lightweight native OS file-event watcher (macOS FSEvents / Linux inotify) with debounced compilation and zero idle polling. Pass `--no-watch` to temporarily skip starting the watcher. Stopping the watcher signals its entire process group (`killpg`) so any in-progress build child terminates cleanly.

### Daemon Safety & Backward Compatibility

- `.sjr/app.pid`, `.sjr/app.pid.jar`, `.sjr/app.pid.meta`, `.sjr/watch.pid`, and `.sjr/watch.pid.meta` remain 100% compatible with previous versions of `sjr`—already running processes are recognized and safely managed without restarting.
- `sjr stop` verifies PID start-token identity before sending `SIGTERM` (waits up to 10s), and re-verifies identity before `SIGKILL` under `--force`.
- `sjr restart` builds before stopping, leaving the running app untouched if compilation fails.

### MCP Server

Start the stdio MCP server with:

```sh
sjr mcp
```

Supports both newline-delimited JSON-RPC and `Content-Length` framing automatically. Exposed tools:

- `sjr_init`
- `sjr_start`
- `sjr_stop`
- `sjr_restart`
- `sjr_status`
- `sjr_logs`
- `sjr_discover`
- `sjr_list`
