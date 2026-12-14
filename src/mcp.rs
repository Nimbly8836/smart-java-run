use std::io::{self, BufRead, BufReader, Write};
use std::path::{Path, PathBuf};

use serde_json::{Value, json};

use crate::registry::ProjectRegistry;
use crate::services::init::{self, InitOptions};
use crate::services::inspect::{self, InspectOptions};
use crate::services::list::{self, ListOptions};
use crate::services::logs::{self, LogsOptions};
use crate::services::restart::{self, RestartOptions};
use crate::services::start::{self, StartOptions};
use crate::services::status;
use crate::services::stop::{self, StopOptions};
use crate::services::{ServiceResponse, resolve_target_dir};

pub const PROTOCOL_VERSION: &str = "2024-11-05";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Framing {
    ContentLength,
    Newline,
}

pub fn run_stdio(registry: &ProjectRegistry) -> io::Result<()> {
    let stdin = io::stdin();
    let stdout = io::stdout();
    let mut reader = BufReader::new(stdin.lock());
    let mut writer = stdout.lock();
    serve(&mut reader, &mut writer, registry)
}

pub fn serve<R: BufRead, W: Write>(
    reader: &mut R,
    writer: &mut W,
    registry: &ProjectRegistry,
) -> io::Result<()> {
    while let Some((message, framing)) = read_message(reader)? {
        if let Some(response) = handle_request(&message, registry) {
            write_message(writer, &response, framing)?;
        }
    }
    Ok(())
}

pub fn handle_request(message: &Value, registry: &ProjectRegistry) -> Option<Value> {
    let id = message.get("id").cloned();
    let method = message.get("method").and_then(Value::as_str).unwrap_or("");

    match method {
        "initialize" => Some(success_response(
            id,
            json!({
                "protocolVersion": PROTOCOL_VERSION,
                "capabilities": { "tools": {} },
                "serverInfo": {
                    "name": "sjr-mcp",
                    "version": env!("CARGO_PKG_VERSION")
                }
            }),
        )),
        "notifications/initialized" => None,
        "tools/list" => Some(success_response(id, json!({ "tools": tools_list() }))),
        "tools/call" => Some(handle_tool_call(id, message, registry)),
        other => Some(error_response(
            id,
            -32_601,
            &format!("Method not found: {other}"),
        )),
    }
}

fn handle_tool_call(id: Option<Value>, message: &Value, registry: &ProjectRegistry) -> Value {
    let params = message.get("params").cloned().unwrap_or_else(|| json!({}));
    let name = params.get("name").and_then(Value::as_str).unwrap_or("");
    let args = params
        .get("arguments")
        .cloned()
        .unwrap_or_else(|| json!({}));

    let result = match dispatch_tool(name, &args, registry) {
        Ok(res) => res,
        Err(msg) => return error_response(id, -32_000, &msg),
    };

    let structured = serde_json::to_value(&result).unwrap_or_else(|_| json!({}));
    let text = serde_json::to_string(&structured).unwrap_or_else(|_| "{}".to_string());
    success_response(
        id,
        json!({
            "content": [{ "type": "text", "text": text }],
            "structuredContent": structured,
            "isError": !result.ok
        }),
    )
}

fn dispatch_tool(
    name: &str,
    args: &Value,
    registry: &ProjectRegistry,
) -> Result<ServiceResponse, String> {
    let cwd = std::env::current_dir().unwrap_or_else(|_| PathBuf::from("."));

    match name {
        "sjr_init" => {
            let root = resolve_mcp_root(args, &cwd, registry, false)?;
            let opts = InitOptions {
                mode: opt_str(args, &["mode"]).unwrap_or_else(|| "basic".to_string()),
                dry_run: opt_bool(args, &["dryRun", "dry_run"]).unwrap_or(false),
                confirm: opt_bool(args, &["confirm"]).unwrap_or(false),
                overwrite: opt_bool(args, &["overwrite"]).unwrap_or(false),
            };
            Ok(init::run(&root, &opts, registry))
        }
        "sjr_start" => {
            let root = resolve_mcp_root(args, &cwd, registry, true)?;
            let opts = StartOptions {
                daemon: opt_bool(args, &["daemon"]).or(Some(true)),
                watch: opt_bool(args, &["watch"]),
                profile: opt_str(args, &["profile"]),
                jar: opt_str(args, &["jar"]),
                jrebel: opt_bool(args, &["jrebel"]),
                module_selector: opt_str(args, &["module", "moduleSelector"]),
                watch_backend: opt_str(args, &["watchBackend", "watch_backend"]),
                quiet_build: true,
                require_daemon: true,
            };
            Ok(start::run(&root, &opts, registry))
        }
        "sjr_stop" => {
            let root = resolve_mcp_root(args, &cwd, registry, true)?;
            let opts = StopOptions {
                force: opt_bool(args, &["force"]).unwrap_or(false),
                confirm: opt_bool(args, &["confirm"]).unwrap_or(false),
                require_confirm: true,
            };
            Ok(stop::run(&root, &opts, registry))
        }
        "sjr_restart" => {
            let root = resolve_mcp_root(args, &cwd, registry, true)?;
            let opts = RestartOptions {
                watch: opt_bool(args, &["watch"]),
                profile: opt_str(args, &["profile"]),
                jar: opt_str(args, &["jar"]),
                jrebel: opt_bool(args, &["jrebel"]),
                module_selector: opt_str(args, &["module", "moduleSelector"]),
                watch_backend: opt_str(args, &["watchBackend", "watch_backend"]),
                confirm: opt_bool(args, &["confirm"]).unwrap_or(false),
                require_confirm: true,
                quiet_build: true,
            };
            Ok(restart::run(&root, &opts, registry))
        }
        "sjr_status" => {
            let root = resolve_mcp_root(args, &cwd, registry, true)?;
            Ok(status::run(&root, registry))
        }
        "sjr_logs" => {
            let root = resolve_mcp_root(args, &cwd, registry, true)?;
            let opts = LogsOptions {
                target: opt_str(args, &["target"]).unwrap_or_else(|| "app".to_string()),
                tail: opt_usize(args, &["tail"]),
                level: opt_str(args, &["level"]),
            };
            Ok(logs::run(&root, &opts, registry))
        }
        "sjr_discover" => {
            let root = resolve_mcp_root(args, &cwd, registry, true)?;
            let opts = InspectOptions {
                module_selector: opt_str(args, &["module", "moduleSelector"]),
                explicit_jar: opt_str(args, &["jar"]),
                watch_backend: opt_str(args, &["watchBackend", "watch_backend"]),
            };
            Ok(inspect::run(&root, &opts, registry))
        }
        "sjr_list" => {
            let explicit_root = opt_str(args, &["projectRoot", "project_root"]);
            let global = opt_bool(args, &["global"]).unwrap_or(explicit_root.is_none());
            let project_root = explicit_root.map(PathBuf::from).or(Some(cwd));
            let opts = ListOptions {
                project_root,
                global,
                running_only: opt_bool(args, &["runningOnly", "running_only"]).unwrap_or(false),
                prune: opt_bool(args, &["prune"]).unwrap_or(false),
            };
            Ok(list::run(&opts, registry))
        }
        other => Err(format!("Unknown tool: {other}")),
    }
}

fn resolve_mcp_root(
    args: &Value,
    cwd: &Path,
    registry: &ProjectRegistry,
    allow_registry_name: bool,
) -> Result<PathBuf, String> {
    let raw = opt_str(args, &["projectRoot", "project_root"]);
    if !allow_registry_name {
        return Ok(raw.map(PathBuf::from).unwrap_or_else(|| cwd.to_path_buf()));
    }
    resolve_target_dir(raw.as_deref(), cwd, registry).map_err(|e| e.to_string())
}

fn opt_str(args: &Value, keys: &[&str]) -> Option<String> {
    for key in keys {
        if let Some(val) = args.get(*key).and_then(Value::as_str) {
            return Some(val.to_string());
        }
    }
    None
}

fn opt_bool(args: &Value, keys: &[&str]) -> Option<bool> {
    for key in keys {
        if let Some(val) = args.get(*key).and_then(Value::as_bool) {
            return Some(val);
        }
    }
    None
}

fn opt_usize(args: &Value, keys: &[&str]) -> Option<usize> {
    for key in keys {
        if let Some(val) = args.get(*key).and_then(Value::as_u64) {
            return Some(val as usize);
        }
    }
    None
}

fn tools_list() -> Value {
    json!([
        {
            "name": "sjr_init",
            "description": "Initialize minimal sjr.toml with basic or smart defaults",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "projectRoot": { "type": "string" },
                    "mode": { "type": "string", "enum": ["basic", "smart"] },
                    "dryRun": { "type": "boolean" },
                    "confirm": { "type": "boolean" },
                    "overwrite": { "type": "boolean" }
                }
            }
        },
        {
            "name": "sjr_start",
            "description": "Start the Spring Boot app in daemon mode",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "projectRoot": { "type": "string" },
                    "watch": { "type": "boolean" },
                    "profile": { "type": "string" },
                    "daemon": { "type": "boolean" },
                    "jrebel": { "type": "boolean" },
                    "jar": { "type": ["string", "null"] },
                    "module": { "type": ["string", "null"] },
                    "watchBackend": { "type": ["string", "null"] }
                }
            }
        },
        {
            "name": "sjr_stop",
            "description": "Stop the managed app and watcher",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "projectRoot": { "type": "string" },
                    "force": { "type": "boolean" },
                    "confirm": { "type": "boolean" }
                }
            }
        },
        {
            "name": "sjr_restart",
            "description": "Restart the managed app and watcher",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "projectRoot": { "type": "string" },
                    "watch": { "type": "boolean" },
                    "profile": { "type": "string" },
                    "jar": { "type": ["string", "null"] },
                    "jrebel": { "type": "boolean" },
                    "module": { "type": ["string", "null"] },
                    "watchBackend": { "type": ["string", "null"] },
                    "confirm": { "type": "boolean" }
                }
            }
        },
        {
            "name": "sjr_status",
            "description": "Inspect managed app and watcher status",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "projectRoot": { "type": "string" }
                }
            }
        },
        {
            "name": "sjr_logs",
            "description": "Read recent app or watcher logs",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "projectRoot": { "type": "string" },
                    "target": { "type": "string", "enum": ["app", "watch"] },
                    "tail": { "type": "integer" },
                    "level": { "type": "string" }
                }
            }
        },
        {
            "name": "sjr_discover",
            "description": "Inspect project, JARs, build, inferred watch paths, and JRebel mapping plan",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "projectRoot": { "type": "string" },
                    "module": { "type": ["string", "null"] },
                    "jar": { "type": ["string", "null"] },
                    "watchBackend": { "type": ["string", "null"] }
                }
            }
        },
        {
            "name": "sjr_list",
            "description": "List SJR projects with status, watcher state, PIDs, and listening/configured ports",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "projectRoot": { "type": ["string", "null"] },
                    "global": { "type": "boolean" },
                    "runningOnly": { "type": "boolean" },
                    "prune": { "type": "boolean" }
                }
            }
        }
    ])
}

fn read_message<R: BufRead>(reader: &mut R) -> io::Result<Option<(Value, Framing)>> {
    loop {
        let mut line = String::new();
        let bytes = reader.read_line(&mut line)?;
        if bytes == 0 {
            return Ok(None);
        }
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        if trimmed.starts_with('{') {
            let msg: Value = serde_json::from_str(trimmed)
                .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
            return Ok(Some((msg, Framing::Newline)));
        }

        // Content-Length header framing
        let mut content_length: Option<usize> = parse_content_length(trimmed);
        loop {
            let mut header_line = String::new();
            let n = reader.read_line(&mut header_line)?;
            if n == 0 {
                return Ok(None);
            }
            let h = header_line.trim();
            if h.is_empty() {
                break;
            }
            if content_length.is_none() {
                content_length = parse_content_length(h);
            }
        }

        let len = match content_length {
            Some(l) if l > 0 => l,
            _ => return Ok(None),
        };
        let mut buf = vec![0u8; len];
        reader.read_exact(&mut buf)?;
        let msg: Value = serde_json::from_slice(&buf)
            .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
        return Ok(Some((msg, Framing::ContentLength)));
    }
}

fn parse_content_length(line: &str) -> Option<usize> {
    let (key, val) = line.split_once(':')?;
    if key.trim().eq_ignore_ascii_case("content-length") {
        val.trim().parse::<usize>().ok()
    } else {
        None
    }
}

fn write_message<W: Write>(writer: &mut W, message: &Value, framing: Framing) -> io::Result<()> {
    let body = serde_json::to_string(message).map_err(io::Error::other)?;
    match framing {
        Framing::ContentLength => {
            write!(writer, "Content-Length: {}\r\n\r\n{}", body.len(), body)?;
        }
        Framing::Newline => {
            writeln!(writer, "{body}")?;
        }
    }
    writer.flush()
}

fn success_response(id: Option<Value>, result: Value) -> Value {
    json!({
        "jsonrpc": "2.0",
        "id": id.unwrap_or(Value::Null),
        "result": result
    })
}

fn error_response(id: Option<Value>, code: i32, message: &str) -> Value {
    json!({
        "jsonrpc": "2.0",
        "id": id.unwrap_or(Value::Null),
        "error": {
            "code": code,
            "message": message
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use tempfile::tempdir;

    #[test]
    fn lists_all_8_tools_and_handles_sjr_list() {
        let dir = tempdir().unwrap();
        let orders = dir.path().join("orders");
        fs::create_dir_all(&orders).unwrap();
        fs::write(
            orders.join("sjr.toml"),
            "[app]\nname = \"orders\"\n[run]\napp_args = \"--server.port=8085\"\n",
        )
        .unwrap();
        let registry = ProjectRegistry::with_path(dir.path().join("projects.json"));

        let list_resp = handle_request(
            &json!({ "id": 1, "method": "tools/list", "params": {} }),
            &registry,
        )
        .unwrap();
        let names: Vec<&str> = list_resp["result"]["tools"]
            .as_array()
            .unwrap()
            .iter()
            .filter_map(|t| t["name"].as_str())
            .collect();
        for expected in [
            "sjr_init",
            "sjr_start",
            "sjr_stop",
            "sjr_restart",
            "sjr_status",
            "sjr_logs",
            "sjr_discover",
            "sjr_list",
        ] {
            assert!(names.contains(&expected), "missing tool {expected}");
        }

        let call_resp = handle_request(
            &json!({
                "id": 2,
                "method": "tools/call",
                "params": {
                    "name": "sjr_list",
                    "arguments": { "projectRoot": dir.path().to_string_lossy() }
                }
            }),
            &registry,
        )
        .unwrap();
        let data = &call_resp["result"]["structuredContent"]["data"];
        assert_eq!(data["scope"], "directory");
        assert_eq!(data["summary"]["total"], 1);
        assert_eq!(data["projects"][0]["name"], "orders");
        assert_eq!(data["projects"][0]["ports"][0], 8085);
    }
}
