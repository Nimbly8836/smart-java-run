# SJR MCP Design

## Goal

Expose `smart-java-run` as an MCP server so AI agents can initialize config, start/stop/restart services, inspect status, and read logs without parsing CLI text.

## Scope

Phase 1 of the MCP integration includes these tools:

- `sjr_init`
- `sjr_start`
- `sjr_stop`
- `sjr_restart`
- `sjr_status`
- `sjr_logs`

This phase also adds `sjr mcp` and `sjr-mcp` entrypoints.

## Architecture

Use a three-layer design:

1. **Core services** return structured Ruby hashes for init, start, stop, restart, status, logs, and watch inference.
2. **CLI adapter** remains available for humans and can gradually move to the new services.
3. **MCP adapter** exposes the services over stdio JSON-RPC with MCP `initialize`, `tools/list`, and `tools/call`.

## Smart init

`sjr_init` supports:

- `mode: "basic" | "smart"`
- `dryRun`
- `confirm`
- `overwrite`

`smart` mode detects Maven/Gradle projects, infers safe watch paths, and writes a recommended `sjr.toml` preview or file.

## Watch inference

When watch is enabled and `watch.paths` is not explicitly configured, infer source paths by scanning for:

- `**/src/main/java`
- `**/src/main/resources`

Always exclude dangerous paths under:

- `target`
- `build`
- `.sjr`

If no matching directories are found, fall back to root defaults:

- `src/main/java`
- `src/main/resources`

## MCP responses

Every tool returns a structured envelope:

```json
{
  "ok": true,
  "action": "start",
  "projectRoot": "/path/to/project",
  "data": {},
  "warnings": [],
  "error": null
}
```

Failures use machine-readable codes such as:

- `ALREADY_RUNNING`
- `NOT_RUNNING`
- `NO_PROJECT_FOUND`
- `NO_RUNNABLE_JAR`
- `WATCH_PATH_INVALID`
- `WATCH_COMMAND_UNAVAILABLE`
- `CONFIG_EXISTS`
- `CONFIRM_REQUIRED`
- `VALIDATION_ERROR`

## Entry points

Support both:

- `sjr mcp`
- `sjr-mcp`

Both start the same stdio MCP server.

## Testing

Add tests for:

- watch inference in nested Maven/Gradle modules
- smart init preview and write behavior
- structured start/status/logs/stop/restart service responses
- MCP `initialize`, `tools/list`, and `tools/call`

## Out of scope

- Full `sjr_configure` patch editing
- Streaming `logs --follow` over MCP
- Non-stdio transports
