pub mod init;
pub mod inspect;
pub mod list;
pub mod logs;
pub mod restart;
pub mod start;
pub mod status;
pub mod stop;

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use serde::Serialize;
use serde_json::Value;

use crate::config::Config;
use crate::discovery::build::{
    apply_module_command, build_command, resolve_watch_backend, watch_command,
};
use crate::discovery::jars::find_jar;
use crate::discovery::modules::{ModuleInfo, module_root, resolve_module};
use crate::discovery::watch_paths::{infer_watch_paths, validate_watch_paths};
use crate::env::{load_project_env, merged_process_env};
use crate::error::{Result, SjrError};
use crate::jrebel::prepare_maven_rebel_mappings;
use crate::process::app_manager::AppManager;
use crate::process::watch_manager::WatchManager;
use crate::project::{Project, expand_path};
use crate::registry::ProjectRegistry;

#[derive(Debug, Clone, Serialize)]
pub struct ServiceErrorPayload {
    pub code: String,
    pub message: String,
}

#[derive(Debug, Clone, Serialize)]
pub struct ServiceResponse {
    pub ok: bool,
    pub action: String,
    pub project_root: PathBuf,
    pub data: Value,
    pub warnings: Vec<String>,
    pub error: Option<ServiceErrorPayload>,
}

impl ServiceResponse {
    pub fn ok(action: &str, project_root: &Path, data: Value, warnings: Vec<String>) -> Self {
        Self {
            ok: true,
            action: action.to_string(),
            project_root: expand_path(project_root),
            data,
            warnings,
            error: None,
        }
    }

    pub fn from_err(action: &str, project_root: &Path, err: &SjrError) -> Self {
        Self {
            ok: false,
            action: action.to_string(),
            project_root: expand_path(project_root),
            data: serde_json::json!({}),
            warnings: Vec::new(),
            error: Some(ServiceErrorPayload {
                code: err.code().to_string(),
                message: err.to_string(),
            }),
        }
    }
}

/// Resolves a CLI/MCP target into a starting directory path:
/// - `None` -> `start_dir`
/// - existing path -> that path
/// - registered project name -> unique registered project root
pub fn resolve_target_dir(
    target: Option<&str>,
    start_dir: &Path,
    registry: &ProjectRegistry,
) -> Result<PathBuf> {
    let Some(raw) = target.map(str::trim).filter(|s| !s.is_empty()) else {
        return Ok(expand_path(start_dir));
    };

    let as_path = Path::new(raw);
    let candidate = if as_path.is_absolute() {
        expand_path(as_path)
    } else {
        expand_path(&start_dir.join(as_path))
    };
    if candidate.exists() {
        return Ok(candidate);
    }

    let matches = registry.find_by_name(raw);
    match matches.len() {
        0 => Err(SjrError::NoProjectFound(format!(
            "Project '{raw}' was not found (checked path and global registry)"
        ))),
        1 => Ok(PathBuf::from(&matches[0].root)),
        _ => {
            let roots: Vec<&str> = matches.iter().map(|m| m.root.as_str()).collect();
            Err(SjrError::Validation(format!(
                "Multiple registered projects match '{raw}': {}. Pass the project directory path instead.",
                roots.join(", ")
            )))
        }
    }
}

pub fn prepare_project_and_config(
    project_root: &Path,
    registry: &ProjectRegistry,
) -> Result<(Project, Config)> {
    let project = Project::find(project_root)
        .ok_or_else(|| SjrError::NoProjectFound("No Spring Boot project found".to_string()))?;
    let config = Config::load(project.config_path.as_deref(), &project.root)?;
    let _ = registry.register(&project.root, Some(&config.app_name));
    Ok((project, config))
}

pub fn prepare_app_manager(
    project: &Project,
    config: &Config,
    explicit_jar: Option<&str>,
    module_selector: Option<&str>,
    allow_missing_jar: bool,
) -> Result<(AppManager<'static>, Option<PathBuf>)> {
    let selector = module_selector.or(config.module_selector.as_deref());
    let search_root = module_root(project, selector)?;
    let jar = find_jar(&search_root, explicit_jar, config.jar.as_deref());
    if !allow_missing_jar && jar.is_none() {
        return Err(SjrError::NoRunnableJar("No runnable jar found".to_string()));
    }
    let manager = AppManager::system(
        &project.root,
        &config.pid_file,
        &config.log_file,
        jar.clone(),
    );
    Ok((manager, jar))
}

pub fn prepare_watch_manager(project: &Project, config: &Config) -> WatchManager<'static> {
    WatchManager::system(
        &project.root,
        &config.watch_pid_file,
        &config.watch_log_file,
    )
}

#[derive(Debug, Clone)]
pub struct ResolvedWatchPlan {
    pub enabled: bool,
    pub inferred: bool,
    pub backend: String,
    pub paths: Vec<String>,
    pub command: Vec<String>,
}

pub fn resolve_watch_plan(
    project: &Project,
    config: &Config,
    watch_override: Option<bool>,
    jrebel_override: Option<bool>,
    module_selector: Option<&str>,
    backend_override: Option<&str>,
) -> Result<ResolvedWatchPlan> {
    let jrebel_enabled = jrebel_override.unwrap_or(config.jrebel_enabled);
    let enabled = watch_override.unwrap_or(config.watch_enabled || jrebel_enabled);
    if !enabled {
        return Ok(ResolvedWatchPlan {
            enabled: false,
            inferred: false,
            backend: "sjr_native".to_string(),
            paths: Vec::new(),
            command: Vec::new(),
        });
    }

    let (inferred, paths) = if config.watch_paths_configured {
        (false, config.watch_paths.clone())
    } else {
        (true, infer_watch_paths(&project.root, project.build_type()))
    };
    validate_watch_paths(&paths)?;

    let project_type = project.build_type();
    let backend = resolve_watch_backend(project_type, &config.watch_backend, backend_override)?;
    let module_info = resolve_module(project, module_selector)?;
    let command = resolve_watch_command(project, config, module_info.as_ref(), &backend)?;

    Ok(ResolvedWatchPlan {
        enabled: true,
        inferred,
        backend,
        paths,
        command,
    })
}

pub fn resolve_watch_command(
    project: &Project,
    config: &Config,
    module_info: Option<&ModuleInfo>,
    backend: &str,
) -> Result<Vec<String>> {
    let mut cmd = if let Some(custom) = config.watch_command.as_deref() {
        shlex::split(custom).ok_or_else(|| {
            SjrError::WatchCommandUnavailable(format!("Invalid watch.command quoting: {custom}"))
        })?
    } else {
        let search_root = module_info
            .map(|m| m.root.as_path())
            .unwrap_or(project.root.as_path());
        let base = watch_command(search_root, config.skip_tests)
            .or_else(|| watch_command(&project.root, config.skip_tests))
            .ok_or_else(|| {
                SjrError::WatchCommandUnavailable(
                    "Watch is enabled but no compile command could be inferred".to_string(),
                )
            })?;
        apply_module_command(base, project.build_type(), module_info)
    };

    if backend == "gradle_continuous" && !cmd.iter().any(|p| p == "--continuous") {
        cmd.push("--continuous".to_string());
    }
    Ok(cmd)
}

pub fn run_build(
    project: &Project,
    config: &Config,
    project_env: &BTreeMap<String, String>,
    module_selector: Option<&str>,
    jrebel_enabled: bool,
    quiet: bool,
) -> Result<()> {
    if config.build != "auto" {
        return Ok(());
    }
    let Some(base_cmd) = build_command(&project.root, config.skip_tests) else {
        return Ok(());
    };
    let module_info = resolve_module(project, module_selector)?;
    let project_type = project.build_type();
    let cmd = apply_module_command(base_cmd, project_type, module_info.as_ref());

    prepare_maven_rebel_mappings(&project.root, Some(&cmd), project_type, jrebel_enabled)?;

    let Some((exe, args)) = cmd.split_first() else {
        return Ok(());
    };
    let effective_env = merged_process_env(project_env);
    let mut process = Command::new(exe);
    process
        .args(args)
        .current_dir(&project.root)
        .envs(&effective_env);
    if quiet {
        process.stdout(Stdio::null()).stderr(Stdio::null());
    }

    let status = process
        .status()
        .map_err(|e| SjrError::Validation(format!("Failed to run build command '{exe}': {e}")))?;
    if !status.success() {
        return Err(SjrError::Validation(
            "Build failed; application was not started".to_string(),
        ));
    }
    Ok(())
}

pub fn environment_for(project: &Project, config: &Config) -> Result<BTreeMap<String, String>> {
    load_project_env(&project.root, &config.env)
}
