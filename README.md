# smart-java-run

`smart-java-run` provides the `sjr` single-binary CLI and stdio MCP server for running and managing Spring Boot applications. It detects Maven or Gradle projects, builds runnable JARs, manages background daemons with PID identity safety, watches source files via native OS events (FSEvents/inotify), integrates JRebel hot reload automatically, tracks all known projects and live TCP ports globally, and exposes structured MCP tools for AI agents.

## Install

### Install with an AI Agent

Paste one of the prompts below into your coding agent (Pi, Claude Code, Codex, Cursor, etc.):

**English:**

```text
Install smart-java-run (`sjr` and `sjr-mcp`) from https://github.com/Nimbly8836/smart-java-run:
1. Clone or pull the repo into a local directory and verify a Rust toolchain (`cargo`/`rustc`) is available (use `mise` or ask before installing if missing).
2. Run `cargo build --release` and install both `target/release/sjr` and `target/release/sjr-mcp` into a directory already on my `PATH` (prefer `~/.local/bin` or `~/.cargo/bin`).
3. Check `which -a sjr sjr-mcp` to make sure no older Ruby `smart_java_run` gem shim shadows the new binaries; if found, ask before uninstalling the old gem and running `mise reshim`.
4. Verify with `sjr version` and `sjr ps`, and ask whether I want to register my Java workspace with `sjr list <path>` or add `sjr-mcp` to my MCP client configuration.
```

**中文：**

```text
帮我从 https://github.com/Nimbly8836/smart-java-run 安装 smart-java-run（`sjr` 和 `sjr-mcp`）：
1. 拉取仓库到本地，检查是否已有 Rust 工具链（`cargo`/`rustc`，如有 `mise` 可直接用，缺少则先询问我再安装）。
2. 执行 `cargo build --release`，将 `target/release/sjr` 和 `target/release/sjr-mcp` 安装到已在 `PATH` 中的目录（优先 `~/.local/bin` 或 `~/.cargo/bin`）。
3. 检查 `which -a sjr sjr-mcp`，确认没有旧版 Ruby `smart_java_run` gem 的 shim 覆盖新版；如果存在旧版，询问我后卸载并执行 `mise reshim`。
4. 运行 `sjr version` 和 `sjr ps` 验证安装成功，然后询问我是否需要用 `sjr list <工作目录>` 登记现有 Java 项目，以及是否要为当前 AI 工具配置 `sjr-mcp`。
```

### Install Manually From Source

```sh
git clone https://github.com/Nimbly8836/smart-java-run.git
cd smart-java-run
cargo build --release
mkdir -p ~/.local/bin
install -m 755 target/release/sjr ~/.local/bin/sjr
install -m 755 target/release/sjr-mcp ~/.local/bin/sjr-mcp
sjr --help
```

Or install into Cargo's bin directory (`~/.cargo/bin`):

```sh
cargo install --path .
sjr --help
```

## Commands

```sh
sjr init [TARGET] [-m|--mode smart|basic] [-f|--overwrite]
sjr start [TARGET] [-d|--daemon|-f|--foreground] [-j|--jar PATH] [-m|--module MODULE] [-p|--profile NAME] [-r|--jrebel] [-w|--watch|--no-watch] [--watch-backend BACKEND]
sjr stop [TARGET] [-f|--force]
sjr restart [TARGET] [-j|--jar PATH] [-m|--module MODULE] [-p|--profile NAME] [-r|--jrebel] [-w|--watch|--no-watch] [--watch-backend BACKEND]
sjr list [PATH] [-g|--global|-a|--all] [-r|--running] [--prune] [-f|--format text|json]
sjr ps [-r|--running] [--prune] [-f|--format text|json]
sjr inspect [TARGET] [-f|--format text|json] [-m|--module MODULE] [-j|--jar PATH] [--watch-backend BACKEND]
sjr status [TARGET] [-f|--format text|json]
sjr logs [TARGET] [-w|--watch] [-n|--tail LINES] [-l|--level LEVEL] [-f|--follow]
sjr update [TARGET]
sjr version   # or sjr -V / --version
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
