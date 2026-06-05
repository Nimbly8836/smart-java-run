# Watch Auto Compile Design

## Goal

Add optional source watching to `sjr` so JRebel users can get automatic reloads after editing Java or resource files. `sjr` will compile changed sources in the background; JRebel will then reload the updated `.class` files from the normal build output directories.

## User Interface

`sjr` adds a command-line flag for start-like commands:

```sh
sjr start --watch
sjr restart --watch
```

The flag enables watch mode for that invocation. Existing behavior remains unchanged when watch mode is not enabled.

`sjr.toml` gains a `[watch]` section:

```toml
[watch]
enabled = false
command = ""
paths = ["src/main/java", "src/main/resources"]
interval = 1.0
```

Fields:

- `enabled`: default watch state for the project.
- `command`: custom compile command. When blank, `sjr` infers a compile command from the project build tool.
- `paths`: directories to monitor, relative to the project root unless absolute.
- `interval`: polling interval in seconds.

Command-line `--watch` overrides the disabled default by enabling watch for the current invocation. There is no `--no-watch` in this design.

## Compile Command Detection

When `[watch].command` is blank, `sjr` infers the command from project files:

- Maven wrapper: `./mvnw compile -DskipTests`
- Maven: `mvn compile -DskipTests`
- Gradle wrapper: `./gradlew classes -x test`
- Gradle: `gradle classes -x test`

This differs from the startup build command, which still creates the runnable jar. Watch mode compiles classes/resources for JRebel rather than rebuilding the boot jar.

## Runtime Behavior

Foreground mode:

1. Run the existing startup build.
2. Start a watcher thread or helper process.
3. Run the Java process in the foreground.
4. Stop the watcher when the foreground Java process exits.

Daemon mode:

1. Run the existing startup build.
2. Start the Java daemon and write the existing app pid file.
3. Start a separate watcher daemon and write `.sjr/watch.pid`.
4. Write watcher output to `.sjr/watch.log`.

`sjr stop` stops both the app process and the watcher process. `sjr restart --watch` stops the current app and watcher, then starts both again.

## Watcher Behavior

The watcher uses simple polling rather than a filesystem event dependency. On each interval, it scans configured paths and records file mtimes. It watches regular files under existing configured directories and ignores missing paths.

When a file mtime changes:

1. Debounce briefly by waiting until the next polling cycle before compiling.
2. Run the compile command in the project root.
3. Write compile output to the configured log target.
4. Avoid concurrent compile runs; if a compile is already running, defer the next run until the current one exits.

This creates the expected JRebel flow:

```text
edit .java or resource
  -> watcher detects changed file
  -> compile command updates target/classes or build/classes
  -> JRebel reloads updated classes/resources
```

## Components

Add focused components rather than expanding `SJR::CLI` heavily:

- `SJR::WatchConfig`-like config fields inside `SJR::Config` for enabled state, command, paths, interval, pid file, and log file.
- `SJR::Detectors.watch_command(root:, skip_tests:)` to infer compile commands.
- `SJR::Watcher` to run the polling loop and execute compile commands.
- Extend `SJR::ProcessManager` or add a small watcher process manager for starting/stopping the watcher daemon safely.

The public CLI dependency seam used by tests should expose watcher operations so CLI behavior remains testable without spawning real long-running processes.

## Error Handling

- Invalid or empty watch paths are ignored if they do not exist.
- If no watch compile command can be inferred and no custom command is configured, start fails with a clear error when watch mode is enabled.
- Compile failures do not stop the Java process; they are logged and the watcher keeps running.
- Watcher startup failure in daemon mode should return a non-zero command result if the app has not already been reported as successfully started. If the app was started first, the error message must make the partial state clear.

## Testing

Add or update tests for:

- Parsing `[watch]` defaults and configured values.
- `sjr init` and `sjr update` including `[watch]` defaults.
- `start --watch` enabling watcher startup.
- `[watch].enabled = true` enabling watcher startup.
- Current behavior unchanged when watch is disabled.
- `stop` stopping watcher state.
- Watch command detection for Maven, Maven wrapper, Gradle, and Gradle wrapper.
- Watcher polling triggering compile on changed files without overlapping compile runs.

## Out of Scope

- Generating or editing `rebel.xml` automatically.
- Adding a filesystem-event dependency such as `listen`.
- Adding `--no-watch`.
- Rebuilding boot jars on every file change.
- Managing JRebel licensing or activation.
