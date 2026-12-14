use std::fs;
use std::io::Write;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::Value;
use tempfile::tempdir;

fn sjr_bin() -> PathBuf {
    PathBuf::from(env!("CARGO_BIN_EXE_sjr"))
}

fn run_sjr(
    args: &[&str],
    cwd: &Path,
    registry: &Path,
    extra_env: &[(&str, &str)],
) -> std::process::Output {
    let mut cmd = Command::new(sjr_bin());
    cmd.args(args)
        .current_dir(cwd)
        .env("SJR_REGISTRY_PATH", registry);
    for (k, v) in extra_env {
        cmd.env(k, v);
    }
    cmd.output().expect("execute sjr")
}

#[test]
fn init_creates_minimal_config_with_directory_name_and_registers_project() {
    let dir = tempdir().unwrap();
    let registry = dir.path().join("registry.json");
    let proj = dir.path().join("order-service");
    fs::create_dir_all(&proj).unwrap();

    let out = run_sjr(&["init"], &proj, &registry, &[]);
    assert!(
        out.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&out.stderr)
    );

    let content = fs::read_to_string(proj.join("sjr.toml")).unwrap();
    assert!(content.contains("name = \"order-service\""));
    assert!(!content.contains("pid_file"));
    assert!(!content.contains("log_file"));

    let ps = run_sjr(&["ps", "--format", "json"], dir.path(), &registry, &[]);
    assert!(ps.status.success());
    let parsed: Value = serde_json::from_slice(&ps.stdout).unwrap();
    let projects = parsed["data"]["projects"].as_array().unwrap();
    assert!(projects.iter().any(|p| p["name"] == "order-service"));
}

#[test]
fn inspect_reports_maven_reactor_watch_paths_and_jrebel_mapping_without_writing() {
    let dir = tempdir().unwrap();
    let registry = dir.path().join("registry.json");
    let proj = dir.path().join("multi-app");
    fs::create_dir_all(proj.join("biz/src/main/java")).unwrap();
    fs::write(
        proj.join("pom.xml"),
        "<project><modules><module>biz</module></modules></project>",
    )
    .unwrap();
    fs::write(proj.join("biz/pom.xml"), "<project/>").unwrap();
    fs::write(proj.join("sjr.toml"), "jrebel = true\n").unwrap();

    let out = run_sjr(&["inspect", "--format", "json"], &proj, &registry, &[]);
    assert!(
        out.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&out.stderr)
    );

    let parsed: Value = serde_json::from_slice(&out.stdout).unwrap();
    assert_eq!(parsed["ok"], true);
    assert_eq!(parsed["data"]["project"]["name"], "multi-app");
    assert_eq!(parsed["data"]["watch"]["backend"], "sjr_native");
    assert_eq!(
        parsed["data"]["watch"]["paths"],
        serde_json::json!(["biz/src/main/java"])
    );
    assert_eq!(parsed["data"]["jrebel"]["mapping"], "maven_classes");
    assert!(!proj.join("biz/target/classes/rebel.xml").exists());
}

#[test]
fn daemon_lifecycle_live_ports_cross_dir_commands_and_prune() {
    let dir = tempdir().unwrap();
    let registry = dir.path().join("registry.json");
    let proj = dir.path().join("orders");
    let deleted = dir.path().join("gone");
    let elsewhere = dir.path().join("elsewhere");
    let fake_bin = dir.path().join("fake-bin");
    fs::create_dir_all(proj.join("target")).unwrap();
    fs::create_dir_all(&deleted).unwrap();
    fs::create_dir_all(&elsewhere).unwrap();
    fs::create_dir_all(&fake_bin).unwrap();

    fs::write(proj.join("target/orders.jar"), "fake-jar").unwrap();
    fs::write(
        proj.join("sjr.toml"),
        "[app]\nname = \"orders\"\nbuild = \"none\"\n[run]\napp_args = \"--server.port=0\"\n",
    )
    .unwrap();
    fs::write(deleted.join("sjr.toml"), "[app]\nname = \"gone\"\n").unwrap();

    // Fake `java` executable that writes logs, binds a real TCP listener on 127.0.0.1:0, and stays alive.
    let fake_java = fake_bin.join("java");
    fs::write(
        &fake_java,
        r#"#!/bin/sh
echo "INFO booting orders"
echo "ERROR simulated warning line"
exec python3 -c "import socket, time; s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(('127.0.0.1', 0)); s.listen(1); print('LISTENING', s.getsockname()[1], flush=True); time.sleep(30)" "$@"
"#,
    )
    .unwrap();
    let mut perms = fs::metadata(&fake_java).unwrap().permissions();
    perms.set_mode(0o755);
    fs::set_permissions(&fake_java, perms).unwrap();

    let path_env = format!(
        "{}:{}",
        fake_bin.display(),
        std::env::var("PATH").unwrap_or_default()
    );

    // Seed registry with both projects via `sjr list`
    let seed = run_sjr(
        &["list", dir.path().to_str().unwrap()],
        &elsewhere,
        &registry,
        &[],
    );
    assert!(seed.status.success());
    fs::remove_dir_all(&deleted).unwrap();

    // Start `orders` from an unrelated directory using its registered name!
    let start = run_sjr(
        &["start", "orders"],
        &elsewhere,
        &registry,
        &[("PATH", &path_env), ("JAVA_HOME", "")],
    );
    assert!(
        start.status.success(),
        "start failed: stdout={} stderr={}",
        String::from_utf8_lossy(&start.stdout),
        String::from_utf8_lossy(&start.stderr)
    );

    // Wait briefly for python socket to bind
    let deadline = Instant::now() + Duration::from_secs(5);
    let mut found_port = false;
    while Instant::now() < deadline {
        let st = run_sjr(
            &["status", "orders", "--format", "json"],
            &elsewhere,
            &registry,
            &[],
        );
        if st.status.success() {
            let v: Value = serde_json::from_slice(&st.stdout).unwrap();
            if v["data"]["app"]["status"] == "running"
                && v["data"]["app"]["listening_ports"]
                    .as_array()
                    .is_some_and(|a| !a.is_empty())
            {
                found_port = true;
                break;
            }
        }
        thread::sleep(Duration::from_millis(100));
    }
    assert!(
        found_port,
        "expected live listening TCP port to be detected"
    );

    // Verify `sjr ps --running --prune --format json` shows live listening port and prunes deleted project
    let ps = run_sjr(
        &["ps", "--running", "--prune", "--format", "json"],
        &elsewhere,
        &registry,
        &[],
    );
    assert!(ps.status.success());
    let ps_json: Value = serde_json::from_slice(&ps.stdout).unwrap();
    assert_eq!(ps_json["data"]["pruned"].as_array().unwrap().len(), 1);
    let orders_item = ps_json["data"]["projects"]
        .as_array()
        .unwrap()
        .iter()
        .find(|p| p["name"] == "orders")
        .expect("orders present");
    assert_eq!(orders_item["status"], "running");
    assert_eq!(orders_item["port_source"], "listening");
    assert!(!orders_item["ports"].as_array().unwrap().is_empty());

    // Cross-directory logs with level filter
    let logs = run_sjr(
        &["logs", "orders", "--level", "ERROR", "--tail", "1"],
        &elsewhere,
        &registry,
        &[],
    );
    assert!(logs.status.success());
    assert_eq!(
        String::from_utf8_lossy(&logs.stdout).trim(),
        "ERROR simulated warning line"
    );

    // Stop `orders` from elsewhere by name
    let stop = run_sjr(&["stop", "orders"], &elsewhere, &registry, &[]);
    assert!(
        stop.status.success(),
        "stop failed: {}",
        String::from_utf8_lossy(&stop.stderr)
    );
    assert!(String::from_utf8_lossy(&stop.stdout).contains("Stopped orders"));

    // Confirm status is now stopped
    let final_status = run_sjr(&["status", "orders"], &elsewhere, &registry, &[]);
    assert!(final_status.status.success());
    assert_eq!(
        String::from_utf8_lossy(&final_status.stdout).trim(),
        "stopped"
    );
}

#[test]
fn native_watcher_triggers_compile_on_file_edit_and_stops_cleanly() {
    let dir = tempdir().unwrap();
    let registry = dir.path().join("registry.json");
    let proj = dir.path().join("watch-demo");
    let fake_bin = dir.path().join("fake-bin");
    fs::create_dir_all(proj.join("src/main/java")).unwrap();
    fs::create_dir_all(proj.join("target")).unwrap();
    fs::create_dir_all(&fake_bin).unwrap();

    fs::write(proj.join("target/demo.jar"), "jar").unwrap();
    let marker = proj.join("compiled.txt");
    fs::write(
        proj.join("sjr.toml"),
        format!(
            "[app]\nname = \"watch-demo\"\nbuild = \"none\"\n[watch]\nenabled = true\ndebounce = 0.1\ncommand = \"sh -c 'echo compiled >> {}'\"\n",
            marker.display()
        ),
    )
    .unwrap();

    let fake_java = fake_bin.join("java");
    fs::write(&fake_java, "#!/bin/sh\nsleep 30\n").unwrap();
    let mut perms = fs::metadata(&fake_java).unwrap().permissions();
    perms.set_mode(0o755);
    fs::set_permissions(&fake_java, perms).unwrap();

    let path_env = format!(
        "{}:{}",
        fake_bin.display(),
        std::env::var("PATH").unwrap_or_default()
    );

    let start = run_sjr(
        &["start"],
        &proj,
        &registry,
        &[("PATH", &path_env), ("JAVA_HOME", "")],
    );
    assert!(
        start.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&start.stderr)
    );
    let stdout = String::from_utf8_lossy(&start.stdout);
    assert!(stdout.contains("Started watch-demo"));
    assert!(stdout.contains("Started watcher"));

    // Give OS watcher a moment to subscribe, then modify a source file
    thread::sleep(Duration::from_millis(250));
    fs::write(proj.join("src/main/java/App.java"), "class App {}").unwrap();

    let deadline = Instant::now() + Duration::from_secs(5);
    while Instant::now() < deadline && !marker.is_file() {
        thread::sleep(Duration::from_millis(100));
    }
    assert!(
        marker.is_file(),
        "expected native watcher to run compile command on source edit; watch log: {}",
        fs::read_to_string(proj.join(".sjr/watch.log")).unwrap_or_default()
    );

    let stop = run_sjr(&["stop"], &proj, &registry, &[]);
    assert!(stop.status.success());
    let stop_out = String::from_utf8_lossy(&stop.stdout);
    assert!(stop_out.contains("Stopped watcher"));
    assert!(stop_out.contains("Stopped watch-demo"));
}

#[test]
fn mcp_server_supports_both_newline_and_content_length_framing() {
    let dir = tempdir().unwrap();
    let registry = dir.path().join("registry.json");

    // 1. Newline-delimited JSON framing
    let mut child = Command::new(sjr_bin())
        .arg("mcp")
        .env("SJR_REGISTRY_PATH", &registry)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    {
        let stdin = child.stdin.as_mut().unwrap();
        writeln!(
            stdin,
            r#"{{"jsonrpc":"2.0","id":1,"method":"initialize","params":{{}}}}"#
        )
        .unwrap();
        writeln!(
            stdin,
            r#"{{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{{"name":"sjr_stop","arguments":{{"projectRoot":"{}"}}}}}}"#,
            dir.path().display()
        )
        .unwrap();
    }
    let output = child.wait_with_output().unwrap();
    assert!(output.status.success());
    let lines: Vec<&str> = std::str::from_utf8(&output.stdout)
        .unwrap()
        .lines()
        .filter(|l| !l.trim().is_empty())
        .collect();
    assert_eq!(lines.len(), 2);
    let init: Value = serde_json::from_str(lines[0]).unwrap();
    assert_eq!(init["result"]["serverInfo"]["name"], "sjr-mcp");
    let stop: Value = serde_json::from_str(lines[1]).unwrap();
    assert_eq!(
        stop["result"]["structuredContent"]["error"]["code"],
        "CONFIRM_REQUIRED"
    );

    // 2. Content-Length framing
    let mut child2 = Command::new(sjr_bin())
        .arg("mcp")
        .env("SJR_REGISTRY_PATH", &registry)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    {
        let stdin = child2.stdin.as_mut().unwrap();
        let req = r#"{"jsonrpc":"2.0","id":10,"method":"tools/list","params":{}}"#;
        write!(stdin, "Content-Length: {}\r\n\r\n{}", req.len(), req).unwrap();
    }
    let output2 = child2.wait_with_output().unwrap();
    assert!(output2.status.success());
    let raw = String::from_utf8_lossy(&output2.stdout);
    assert!(raw.starts_with("Content-Length:"));
    assert!(raw.contains("sjr_list"));
}
