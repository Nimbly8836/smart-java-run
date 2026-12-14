use std::path::Path;

use serde_json::json;

use crate::error::{Result, SjrError};
use crate::project::expand_path;
use crate::registry::ProjectRegistry;
use crate::services::{
    ServiceResponse, prepare_app_manager, prepare_project_and_config, prepare_watch_manager,
};

#[derive(Debug, Clone, Default)]
pub struct StopOptions {
    pub force: bool,
    pub confirm: bool,
    pub require_confirm: bool,
}

pub fn run(
    project_root: &Path,
    options: &StopOptions,
    registry: &ProjectRegistry,
) -> ServiceResponse {
    let root = expand_path(project_root);
    match run_inner(&root, options, registry) {
        Ok((resolved_root, data)) => ServiceResponse::ok("stop", &resolved_root, data, Vec::new()),
        Err(err) => ServiceResponse::from_err("stop", &root, &err),
    }
}

fn run_inner(
    root: &Path,
    options: &StopOptions,
    registry: &ProjectRegistry,
) -> Result<(std::path::PathBuf, serde_json::Value)> {
    if options.require_confirm && !options.confirm {
        return Err(SjrError::ConfirmRequired(
            "confirm=true is required for stop".to_string(),
        ));
    }

    let (project, config) = prepare_project_and_config(root, registry)?;
    let (app_mgr, _) = prepare_app_manager(&project, &config, None, None, true)?;
    let watch_mgr = prepare_watch_manager(&project, &config);

    let watch_stopped = watch_mgr.stop(options.force)?;
    let app_stopped = app_mgr.stop(options.force)?;

    Ok((
        project.root,
        json!({
            "app": { "name": config.app_name, "stopped": app_stopped },
            "watch": { "stopped": watch_stopped }
        }),
    ))
}
