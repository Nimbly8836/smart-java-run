use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use crate::config::Config;
use crate::discovery::jars::find_jar;
use crate::discovery::modules::module_root;
use crate::process::ManagedStatus;
use crate::process::app_manager::AppManager;
use crate::process::watch_manager::WatchManager;
use crate::project::{Project, canonical_path};

#[derive(Debug, Clone)]
pub struct GlobalProcessEntry {
    pub pid: Option<u32>,
    pub entry_type: String,
    pub name: String,
    pub status: ManagedStatus,
    pub root: PathBuf,
    pub jar: Option<PathBuf>,
    pub listening_ports: Option<Vec<u16>>,
}

pub fn scan_global_processes() -> Vec<GlobalProcessEntry> {
    let mut projects_by_root: BTreeMap<PathBuf, Project> = BTreeMap::new();

    for (pid, command) in enumerate_candidate_processes() {
        if let Some(cwd) = process_cwd(pid)
            && let Some(project) = Project::find(&cwd)
        {
            let canon = canonical_path(&project.root);
            projects_by_root.entry(canon).or_insert(project);
        }
        let _ = command;
    }

    let mut entries = Vec::new();
    for project in projects_by_root.values() {
        entries.extend(running_entries_for_project(project));
    }

    entries.sort_by(|a, b| a.root.cmp(&b.root).then(a.entry_type.cmp(&b.entry_type)));
    entries
}

fn running_entries_for_project(project: &Project) -> Vec<GlobalProcessEntry> {
    let Ok(config) = Config::load(project.config_path.as_deref(), &project.root) else {
        return Vec::new();
    };
    let jar_search_root = module_root(project, config.module_selector.as_deref())
        .unwrap_or_else(|_| project.root.clone());
    let jar = find_jar(&jar_search_root, None, config.jar.as_deref());

    let mut out = Vec::new();
    let app_mgr = AppManager::system(&project.root, &config.pid_file, &config.log_file, jar);
    let app_details = app_mgr.status_details();
    if app_details.status == ManagedStatus::Running {
        out.push(GlobalProcessEntry {
            pid: app_details.pid,
            entry_type: "app".to_string(),
            name: config.app_name.clone(),
            status: app_details.status,
            root: project.root.clone(),
            jar: app_details.jar,
            listening_ports: app_details.listening_ports,
        });
    }

    let watch_mgr = WatchManager::system(
        &project.root,
        &config.watch_pid_file,
        &config.watch_log_file,
    );
    let watch_details = watch_mgr.status_details();
    if watch_details.status == ManagedStatus::Running {
        out.push(GlobalProcessEntry {
            pid: watch_details.pid,
            entry_type: "watch".to_string(),
            name: config.app_name,
            status: watch_details.status,
            root: project.root.clone(),
            jar: None,
            listening_ports: Some(Vec::new()),
        });
    }

    out
}

fn enumerate_candidate_processes() -> Vec<(u32, String)> {
    let Ok(output) = Command::new("ps")
        .args(["-axo", "pid=,command="])
        .stderr(Stdio::null())
        .output()
    else {
        return Vec::new();
    };
    if !output.status.success() {
        return Vec::new();
    }

    let stdout = String::from_utf8_lossy(&output.stdout);
    stdout
        .lines()
        .filter_map(|line| {
            let trimmed = line.trim();
            let (pid_str, cmd) = trimmed.split_once(char::is_whitespace)?;
            let pid = pid_str.parse::<u32>().ok()?;
            let cmd = cmd.trim();
            if is_candidate_command(cmd) {
                Some((pid, cmd.to_string()))
            } else {
                None
            }
        })
        .collect()
}

pub fn is_candidate_command(cmd: &str) -> bool {
    cmd.contains("-jar")
        || cmd.contains(" watcher")
        || cmd.contains(" _watcher")
        || cmd.contains("--continuous")
}

fn process_cwd(pid: u32) -> Option<PathBuf> {
    let proc_cwd = format!("/proc/{pid}/cwd");
    if Path::new(&proc_cwd).exists() {
        return fs::canonicalize(&proc_cwd).ok();
    }

    let output = Command::new("lsof")
        .args(["-a", "-p", &pid.to_string(), "-d", "cwd", "-Fn"])
        .stderr(Stdio::null())
        .output()
        .ok()?;
    if !output.status.success() {
        return None;
    }

    let stdout = String::from_utf8_lossy(&output.stdout);
    let raw_path = stdout.lines().find_map(|line| line.strip_prefix('n'))?;
    fs::canonicalize(raw_path)
        .ok()
        .or_else(|| Some(PathBuf::from(raw_path)))
}
