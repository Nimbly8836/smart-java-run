use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use serde_json::json;

use crate::config::Config;
use crate::discovery::jars::find_jar;
use crate::discovery::modules::module_root;
use crate::env::load_dotenv_key;
use crate::process::ManagedStatus;
use crate::process::app_manager::AppManager;
use crate::process::global_scanner::{GlobalProcessEntry, scan_global_processes};
use crate::process::watch_manager::WatchManager;
use crate::project::{Project, ProjectType, canonical_path, expand_path};
use crate::registry::ProjectRegistry;
use crate::services::ServiceResponse;

#[derive(Debug, Clone, Default)]
pub struct ListOptions {
    pub project_root: Option<PathBuf>,
    pub global: bool,
    pub running_only: bool,
    pub prune: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(untagged)]
pub enum PortValue {
    Number(u16),
    Text(String),
}

impl PortValue {
    pub fn display(&self) -> String {
        match self {
            PortValue::Number(n) => n.to_string(),
            PortValue::Text(s) => s.clone(),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ProjectListItem {
    pub name: String,
    pub root: PathBuf,
    pub config_path: Option<PathBuf>,
    pub status: String,
    pub pid: Option<u32>,
    pub watch_status: String,
    pub watch_pid: Option<u32>,
    pub ports: Vec<PortValue>,
    pub port_source: String,
    pub listening_ports: Option<Vec<u16>>,
    pub configured_port: Option<PortValue>,
    pub jar: Option<PathBuf>,
}

pub fn run(options: &ListOptions, registry: &ProjectRegistry) -> ServiceResponse {
    let scope_root = options
        .project_root
        .as_deref()
        .map(expand_path)
        .unwrap_or_else(|| std::env::current_dir().unwrap_or_else(|_| PathBuf::from(".")));

    let pruned = if options.prune {
        registry.prune()
    } else {
        Vec::new()
    };

    let mut warnings = Vec::new();
    let mut items = if options.global {
        collect_global_items(registry, &mut warnings)
    } else {
        collect_directory_items(&scope_root, registry, &mut warnings)
    };

    if options.running_only {
        items.retain(|item| item.status == "running" || item.watch_status == "running");
    }
    items.sort_by(|a, b| a.root.cmp(&b.root));

    let running = items.iter().filter(|i| i.status == "running").count();
    let watching = items.iter().filter(|i| i.watch_status == "running").count();
    let total = items.len();
    let stopped = total.saturating_sub(running);

    ServiceResponse::ok(
        "list",
        &scope_root,
        json!({
            "scope": if options.global { "global" } else { "directory" },
            "projects": items,
            "summary": {
                "total": total,
                "running": running,
                "stopped": stopped,
                "watching": watching
            },
            "pruned": pruned
        }),
        warnings,
    )
}

fn collect_directory_items(
    root: &Path,
    registry: &ProjectRegistry,
    warnings: &mut Vec<String>,
) -> Vec<ProjectListItem> {
    Project::find_all(root)
        .into_iter()
        .filter_map(|project| match inspect_project(&project, &[]) {
            Ok(item) => {
                let _ = registry.register(&project.root, Some(&item.name));
                Some(item)
            }
            Err(err) => {
                warnings.push(format!(
                    "Unable to list {}: {}",
                    project.root.display(),
                    err
                ));
                None
            }
        })
        .collect()
}

fn collect_global_items(
    registry: &ProjectRegistry,
    warnings: &mut Vec<String>,
) -> Vec<ProjectListItem> {
    let running_entries = scan_global_processes();
    let mut running_by_root: BTreeMap<PathBuf, Vec<GlobalProcessEntry>> = BTreeMap::new();
    for entry in running_entries {
        running_by_root
            .entry(canonical_path(&entry.root))
            .or_default()
            .push(entry);
    }

    let mut candidates: BTreeMap<PathBuf, Project> = BTreeMap::new();
    for entry in registry.entries() {
        let root = PathBuf::from(&entry.root);
        if !root.is_dir() {
            continue;
        }
        if let Some(proj) = resolve_registered_project(&root) {
            candidates.insert(canonical_path(&root), proj);
        }
    }

    let mut synthetic = Vec::new();
    for (canon, entries) in &running_by_root {
        if candidates.contains_key(canon) {
            continue;
        }
        let root = &entries[0].root;
        if root.is_dir() {
            let proj = resolve_registered_project(root).unwrap_or_else(|| Project {
                root: root.clone(),
                config_path: None,
                project_type: ProjectType::Configured,
            });
            candidates.insert(canon.clone(), proj);
        } else {
            synthetic.push(item_from_process_entries(entries));
        }
    }

    let mut items = Vec::new();
    for (canon, project) in candidates {
        let proc_entries = running_by_root
            .get(&canon)
            .map(Vec::as_slice)
            .unwrap_or(&[]);
        match inspect_project(&project, proc_entries) {
            Ok(item) => {
                if !proc_entries.is_empty() {
                    let _ = registry.register(&project.root, Some(&item.name));
                }
                items.push(item);
            }
            Err(err) => {
                warnings.push(format!(
                    "Unable to list {}: {}",
                    project.root.display(),
                    err
                ));
            }
        }
    }

    items.extend(synthetic);
    items
}

fn resolve_registered_project(root: &Path) -> Option<Project> {
    let cfg = root.join("sjr.toml");
    if cfg.is_file() {
        return Some(Project {
            root: root.to_path_buf(),
            config_path: Some(cfg),
            project_type: ProjectType::Configured,
        });
    }
    let found = Project::find(root)?;
    if canonical_path(&found.root) == canonical_path(root) {
        Some(found)
    } else {
        None
    }
}

fn inspect_project(
    project: &Project,
    process_entries: &[GlobalProcessEntry],
) -> crate::error::Result<ProjectListItem> {
    let config = Config::load(project.config_path.as_deref(), &project.root)?;
    let jar_search_root = module_root(project, config.module_selector.as_deref())
        .unwrap_or_else(|_| project.root.clone());
    let detected_jar = find_jar(&jar_search_root, None, config.jar.as_deref());

    let app_mgr = AppManager::system(
        &project.root,
        &config.pid_file,
        &config.log_file,
        detected_jar.clone(),
    );
    let watch_mgr = WatchManager::system(
        &project.root,
        &config.watch_pid_file,
        &config.watch_log_file,
    );

    let app_details = app_mgr.status_details();
    let watch_details = watch_mgr.status_details();

    let app_entry_jar = process_entries
        .iter()
        .find(|e| e.entry_type == "app")
        .and_then(|e| e.jar.clone());
    let effective_jar = if app_details.status == ManagedStatus::Running {
        app_details.jar.or(app_entry_jar).or(detected_jar)
    } else {
        detected_jar
    };

    let configured = configured_port(project, &config);
    let (ports, port_source, listening_ports) = resolve_ports(
        app_details.status,
        app_details.listening_ports,
        configured.clone(),
    );

    Ok(ProjectListItem {
        name: config.app_name,
        root: project.root.clone(),
        config_path: project.config_path.clone(),
        status: app_details.status.as_str().to_string(),
        pid: app_details.pid,
        watch_status: watch_details.status.as_str().to_string(),
        watch_pid: watch_details.pid,
        ports,
        port_source,
        listening_ports,
        configured_port: configured,
        jar: effective_jar,
    })
}

fn item_from_process_entries(entries: &[GlobalProcessEntry]) -> ProjectListItem {
    let app_entry = entries.iter().find(|e| e.entry_type == "app");
    let watch_entry = entries.iter().find(|e| e.entry_type == "watch");
    let primary = app_entry.or(watch_entry).unwrap_or(&entries[0]);
    let app_status = app_entry
        .map(|e| e.status)
        .unwrap_or(ManagedStatus::Stopped);
    let watch_status = watch_entry
        .map(|e| e.status)
        .unwrap_or(ManagedStatus::Stopped);
    let raw_ports = app_entry
        .and_then(|e| e.listening_ports.clone())
        .or_else(|| Some(Vec::new()));
    let (ports, port_source, listening_ports) = resolve_ports(app_status, raw_ports, None);

    ProjectListItem {
        name: primary.name.clone(),
        root: primary.root.clone(),
        config_path: None,
        status: app_status.as_str().to_string(),
        pid: app_entry.and_then(|e| e.pid),
        watch_status: watch_status.as_str().to_string(),
        watch_pid: watch_entry.and_then(|e| e.pid),
        ports,
        port_source,
        listening_ports,
        configured_port: None,
        jar: app_entry.and_then(|e| e.jar.clone()),
    }
}

fn configured_port(project: &Project, config: &Config) -> Option<PortValue> {
    if let Some(raw) = config.configured_port_from_args_or_env() {
        return parse_port_value(&raw);
    }
    let dotenv_port = load_dotenv_key(&project.root, "SERVER_PORT")?;
    parse_port_value(&dotenv_port)
}

fn parse_port_value(raw: &str) -> Option<PortValue> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    if let Ok(num) = trimmed.parse::<u16>() {
        Some(PortValue::Number(num))
    } else {
        Some(PortValue::Text(trimmed.to_string()))
    }
}

pub fn resolve_ports(
    app_status: ManagedStatus,
    listening_ports: Option<Vec<u16>>,
    configured_port: Option<PortValue>,
) -> (Vec<PortValue>, String, Option<Vec<u16>>) {
    if app_status == ManagedStatus::Running {
        if let Some(ref live) = listening_ports
            && !live.is_empty()
        {
            let vals = live.iter().copied().map(PortValue::Number).collect();
            return (vals, "listening".to_string(), listening_ports);
        }
        if let Some(cfg) = configured_port {
            return (vec![cfg], "configured".to_string(), listening_ports);
        }
        let source = if listening_ports.is_none() {
            "unavailable"
        } else {
            "none"
        };
        return (Vec::new(), source.to_string(), listening_ports);
    }

    if let Some(cfg) = configured_port {
        (vec![cfg], "configured".to_string(), Some(Vec::new()))
    } else {
        (Vec::new(), "none".to_string(), Some(Vec::new()))
    }
}

pub fn format_port_column(item: &ProjectListItem) -> String {
    let joined = item
        .ports
        .iter()
        .map(PortValue::display)
        .collect::<Vec<_>>()
        .join(",");
    match item.port_source.as_str() {
        "listening" => joined,
        "configured" => {
            if item.status == "running" {
                format!("{joined} (cfg)")
            } else {
                joined
            }
        }
        "unavailable" => "unavailable".to_string(),
        _ => "-".to_string(),
    }
}
