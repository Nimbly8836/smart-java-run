use std::path::Path;

use serde_json::json;

use crate::error::Result;
use crate::project::expand_path;
use crate::registry::ProjectRegistry;
use crate::services::{
    ServiceResponse, prepare_app_manager, prepare_project_and_config, prepare_watch_manager,
};

pub fn run(project_root: &Path, registry: &ProjectRegistry) -> ServiceResponse {
    let root = expand_path(project_root);
    match run_inner(&root, registry) {
        Ok((resolved_root, data)) => {
            ServiceResponse::ok("status", &resolved_root, data, Vec::new())
        }
        Err(err) => ServiceResponse::from_err("status", &root, &err),
    }
}

fn run_inner(
    root: &Path,
    registry: &ProjectRegistry,
) -> Result<(std::path::PathBuf, serde_json::Value)> {
    let (project, config) = prepare_project_and_config(root, registry)?;
    let (app_mgr, _) = prepare_app_manager(&project, &config, None, None, true)?;
    let watch_mgr = prepare_watch_manager(&project, &config);
    let app = app_mgr.status_details();
    let watch = watch_mgr.status_details();
    let config_path = project
        .config_path
        .clone()
        .unwrap_or_else(|| project.root.join("sjr.toml"));

    let data = json!({
        "app": {
            "name": config.app_name,
            "status": app.status.as_str(),
            "pid": app.pid,
            "listening_ports": app.listening_ports,
            "log_path": app.log_path,
            "jar": app.jar
        },
        "watch": {
            "status": watch.status.as_str(),
            "pid": watch.pid,
            "log_path": watch.log_path,
            "enabled": config.watch_enabled || config.jrebel_enabled
        },
        "config": {
            "path": config_path,
            "exists": project.config_path.is_some()
        }
    });

    Ok((project.root, data))
}
