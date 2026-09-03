# Single-Instance Daemon And Debounced Watch Design

## Goal

Prevent `sjr` from accumulating duplicate daemon app/watcher processes, and make watch mode batch large AI-driven edits into a single compile after a quiet period.

## User-Facing Behavior

### Single-instance daemon protection

- `sjr start --daemon` refuses to start if the managed app process is already running.
- `sjr start --daemon --watch` also refuses to start if the managed watcher process is already running.
- Stale pid files do not block startup; they are cleaned up and replaced.
- `sjr restart` continues to stop the currently managed app/watcher and then starts new ones.
- `sjr stop` continues to stop only the currently managed app/watcher, not every matching process on the machine.

### Watch batching

Watch mode keeps polling, but no longer compiles immediately on the first changed file. Instead:

1. Any file change marks the watcher dirty.
2. The watcher waits until files have been quiet for `debounce` seconds.
3. It runs one compile.
4. If more changes happen during the compile, it schedules exactly one follow-up compile after the current compile finishes.

This matches AI workflows where many files are rewritten quickly and the user wants one compile after the burst ends.

## Configuration

Add a new `[watch]` field:

```toml
[watch]
enabled = false
command = ""
paths = ["src/main/java", "src/main/resources"]
interval = 1.0
debounce = 10.0
pid_file = ".sjr/watch.pid"
log_file = ".sjr/watch.log"
```

Semantics:

- `interval`: how often polling scans watched paths.
- `debounce`: how long files must remain unchanged before compile starts.

`debounce` defaults to `10.0` seconds.

## Dangerous Watch Paths

Watch mode must reject output directories that can create self-trigger loops. If configured watch paths include directories such as `target/classes`, `build/classes`, `target`, or `build`, watcher startup fails with a clear error instructing the user to remove those paths.

The check applies before watcher startup in both daemon and foreground modes.

## Internal Design

### Process managers

`SJR::ProcessManager` and `SJR::WatchManager` both gain:

- `running?`
- `status`
- stale pid cleanup during startup checks
- refusal to `start_daemon` when the matching managed process is already running

The app manager continues its jar-command safety check. The watch manager identifies its managed process by the watcher command line.

### Watcher state machine

`SJR::Watcher` tracks:

- current file snapshot
- whether any change has been seen (`dirty`)
- time of the most recent change
- whether a compile is in progress
- whether another compile is needed after the current one (`pending_compile`)

Polling loop behavior:

- Scan files
- If changed, update `dirty` and `last_change_at`
- If not compiling and `dirty` has been quiet for at least `debounce`, compile once
- If compiling and more changes appear, set `pending_compile`
- After compile ends, if `pending_compile` is set and the debounce window has elapsed, compile again; otherwise wait for quiet time

## Error Handling

- Duplicate daemon app start: fail with a clear "already running" message.
- Duplicate daemon watcher start: fail with a clear "watcher already running" message.
- Stale pid files: clean automatically.
- Dangerous watch paths: fail with a clear message naming the bad path.
- Compile failures do not kill the watcher; they are logged and normal watch behavior continues.

## Testing

Add or update tests for:

- app start refusal when app manager reports `running`
- watcher start refusal when watcher manager reports `running`
- stale pid status cleanup allowing startup
- watch config default/parsing for `debounce`
- watcher debounce delaying compile until quiet period
- watcher running exactly one compile for a burst of changes
- watcher scheduling one follow-up compile when more changes arrive during compile
- watch path rejection for `target/classes` / `build/classes`

## Out of Scope

- Global scavenging of every historical orphan process on the machine
- Switching from polling to filesystem-event watching
- Auto-correcting dangerous watch paths instead of failing fast
