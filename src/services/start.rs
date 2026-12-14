use std::path::Path;
use std::process::Command;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread;

use serde_json::json;

use crate::command::build_java_command;
use crate::discovery::modules::resolve_module;
use crate::env::merged_process_env;
use crate::error::{Result, SjrError};
use crate::jrebel::resolve_agent;
use crate::project::expand_path;
use crate::registry::ProjectRegistry;
use crate::services::{
    ServiceResponse, environment_for, prepare_app_manager, prepare_project_and_config,
    prepare_watch_manager, resolve_watch_plan, run_build,
};

#[derive(Debug, Clone, Default)]
pub struct StartOptions {
    pub daemon: Option<bool>,
    pub watch: Option<bool>,
    pub profile: Option<String>,
    pub jar: Option<String>,
    pub jrebel: Option<bool>,
    pub module_selector: Option<String>,
    pub watch_backend: Option<String>,
    pub quiet_build: bool,
    pub require_daemon: bool,
}

pub fn run(
    project_root: &Path,
    options: &StartOptions,
    registry: &ProjectRegistry,
) -> ServiceResponse {
    let root = expand_path(project_root);
    match run_inner(&root, options, registry) {
        Ok((resolved_root, data)) => ServiceResponse::ok("start", &resolved_root, data, Vec::new()),
        Err(err) => ServiceResponse::from_err("start", &root, &err),
    }
}

fn run_inner(
    root: &Path,
    options: &StartOptions,
    registry: &ProjectRegistry,
) -> Result<(std::path::PathBuf, serde_json::Value)> {
    let (project, config) = prepare_project_and_config(root, registry)?;
    let daemon = options.daemon.or(config.daemon).unwrap_or(true);
    if options.require_daemon && !daemon {
        return Err(SjrError::Validation(
            "MCP start only supports daemon mode".to_string(),
        ));
    }

    let module_selector = options
        .module_selector
        .as_deref()
        .or(config.module_selector.as_deref());
    resolve_module(&project, module_selector)?;

    let jrebel_enabled = options.jrebel.unwrap_or(config.jrebel_enabled);
    let watch_plan = resolve_watch_plan(
        &project,
        &config,
        options.watch,
        options.jrebel,
        module_selector,
        options.watch_backend.as_deref(),
    )?;

    if daemon {
        let (pre_mgr, _) = prepare_app_manager(
            &project,
            &config,
            options.jar.as_deref(),
            module_selector,
            true,
        )?;
        if pre_mgr.running() {
            return Err(SjrError::AlreadyRunning(format!(
                "{} is already running",
                config.app_name
            )));
        }
        if watch_plan.enabled {
            let watch_mgr = prepare_watch_manager(&project, &config);
            if watch_mgr.running() {
                return Err(SjrError::AlreadyRunning(
                    "watcher is already running".to_string(),
                ));
            }
        }
    }

    let project_env = environment_for(&project, &config)?;
    let effective_env = merged_process_env(&project_env);

    run_build(
        &project,
        &config,
        &project_env,
        module_selector,
        jrebel_enabled,
        options.quiet_build,
    )?;

    let (app_mgr, jar_opt) = prepare_app_manager(
        &project,
        &config,
        options.jar.as_deref(),
        module_selector,
        false,
    )?;
    let jar =
        jar_opt.ok_or_else(|| SjrError::NoRunnableJar("No runnable jar found".to_string()))?;

    let jrebel_agent = resolve_agent(
        jrebel_enabled,
        config.jrebel_agent_path.as_deref(),
        &effective_env,
    )?;
    let profile = options.profile.as_deref().or(config.profiles.as_deref());
    let java_command = build_java_command(
        &jar,
        &config.java_opts,
        &config.app_args,
        profile,
        jrebel_agent.as_deref(),
        &effective_env,
    )?;

    if daemon {
        let app_pid = app_mgr.start_daemon(&java_command, &effective_env)?;
        let watch_data = if watch_plan.enabled {
            let watch_mgr = prepare_watch_manager(&project, &config);
            let watch_pid = watch_mgr.start_daemon(
                &watch_plan.command,
                &watch_plan.paths,
                config.watch_debounce,
                &effective_env,
                &watch_plan.backend,
            )?;
            json!({
                "enabled": true,
                "started": true,
                "inferred": watch_plan.inferred,
                "backend": watch_plan.backend,
                "pid": watch_pid,
                "log_path": watch_mgr.log_path(),
                "paths": watch_plan.paths
            })
        } else {
            json!({
                "enabled": false,
                "started": false,
                "inferred": false,
                "backend": null,
                "paths": []
            })
        };

        let data = json!({
            "app": {
                "name": config.app_name,
                "started": true,
                "daemon": true,
                "pid": app_pid,
                "log_path": app_mgr.log_path(),
                "jar": jar
            },
            "watch": watch_data
        });
        return Ok((project.root, data));
    }

    // Foreground execution
    let exit_code = run_foreground_with_optional_watch(
        &project.root,
        &java_command,
        &effective_env,
        &watch_plan,
        config.watch_debounce,
    )?;
    if exit_code != 0 {
        return Err(SjrError::Validation(format!(
            "Application exited with status {exit_code}"
        )));
    }

    let data = json!({
        "app": {
            "name": config.app_name,
            "started": true,
            "daemon": false,
            "exit_code": exit_code,
            "jar": jar
        },
        "watch": {
            "enabled": watch_plan.enabled,
            "started": watch_plan.enabled,
            "backend": if watch_plan.enabled { Some(&watch_plan.backend) } else { None },
            "paths": watch_plan.paths
        }
    });
    Ok((project.root, data))
}

fn run_foreground_with_optional_watch(
    root: &Path,
    java_command: &[String],
    env: &std::collections::BTreeMap<String, String>,
    watch_plan: &crate::services::ResolvedWatchPlan,
    debounce_secs: f64,
) -> Result<i32> {
    let stop_flag = Arc::new(AtomicBool::new(false));
    let handle = if watch_plan.enabled && watch_plan.backend != "gradle_continuous" {
        let root_clone = root.to_path_buf();
        let cmd_clone = watch_plan.command.clone();
        let paths_clone = watch_plan.paths.clone();
        let env_clone = env.clone();
        let flag_clone = Arc::clone(&stop_flag);
        Some(thread::spawn(move || {
            let _ = crate::watcher::run_watcher(
                &root_clone,
                &cmd_clone,
                &paths_clone,
                debounce_secs,
                &env_clone,
                Some(flag_clone),
            );
        }))
    } else {
        None
    };

    let (exe, args) = java_command
        .split_first()
        .ok_or_else(|| SjrError::Validation("Empty Java command".to_string()))?;
    let status = Command::new(exe)
        .args(args)
        .current_dir(root)
        .envs(env)
        .status()
        .map_err(|e| SjrError::Validation(format!("Failed to start '{exe}': {e}")))?;

    stop_flag.store(true, Ordering::Relaxed);
    if let Some(h) = handle {
        let _ = h.join();
    }

    Ok(status.code().unwrap_or(1))
}
