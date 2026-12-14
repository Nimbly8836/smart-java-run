use std::path::Path;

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
pub struct RestartOptions {
    pub watch: Option<bool>,
    pub profile: Option<String>,
    pub jar: Option<String>,
    pub jrebel: Option<bool>,
    pub module_selector: Option<String>,
    pub watch_backend: Option<String>,
    pub confirm: bool,
    pub require_confirm: bool,
    pub quiet_build: bool,
}

pub fn run(
    project_root: &Path,
    options: &RestartOptions,
    registry: &ProjectRegistry,
) -> ServiceResponse {
    let root = expand_path(project_root);
    match run_inner(&root, options, registry) {
        Ok((resolved_root, data)) => {
            ServiceResponse::ok("restart", &resolved_root, data, Vec::new())
        }
        Err(SjrError::StopTimeout(msg)) => {
            let wrapped = SjrError::StopTimeout(format!("Restart aborted: {msg}"));
            ServiceResponse::from_err("restart", &root, &wrapped)
        }
        Err(err) => ServiceResponse::from_err("restart", &root, &err),
    }
}

fn run_inner(
    root: &Path,
    options: &RestartOptions,
    registry: &ProjectRegistry,
) -> Result<(std::path::PathBuf, serde_json::Value)> {
    if options.require_confirm && !options.confirm {
        return Err(SjrError::ConfirmRequired(
            "confirm=true is required for restart".to_string(),
        ));
    }

    let (project, config) = prepare_project_and_config(root, registry)?;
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

    let project_env = environment_for(&project, &config)?;
    let effective_env = merged_process_env(&project_env);

    // Build BEFORE stopping existing processes so a broken build leaves running services untouched.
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

    let watch_mgr = prepare_watch_manager(&project, &config);
    watch_mgr.stop(false)?;
    app_mgr.stop(false)?;

    let app_pid = app_mgr.start_daemon(&java_command, &effective_env)?;
    let watch_data = if watch_plan.enabled {
        let watch_pid = watch_mgr.start_daemon(
            &watch_plan.command,
            &watch_plan.paths,
            config.watch_debounce,
            &effective_env,
            &watch_plan.backend,
        )?;
        json!({
            "restarted": true,
            "enabled": true,
            "inferred": watch_plan.inferred,
            "backend": watch_plan.backend,
            "pid": watch_pid,
            "paths": watch_plan.paths,
            "log_path": watch_mgr.log_path()
        })
    } else {
        json!({
            "restarted": false,
            "enabled": false,
            "inferred": false,
            "backend": null,
            "paths": []
        })
    };

    Ok((
        project.root,
        json!({
            "app": {
                "name": config.app_name,
                "restarted": true,
                "pid": app_pid,
                "log_path": app_mgr.log_path(),
                "jar": jar
            },
            "watch": watch_data
        }),
    ))
}
