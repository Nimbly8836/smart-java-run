use std::fs;
use std::path::Path;

use serde_json::json;

use crate::config::Config;
use crate::discovery::watch_paths::{FALLBACK_PATHS, infer_watch_paths};
use crate::error::{Result, SjrError};
use crate::project::{Project, expand_path};
use crate::registry::ProjectRegistry;
use crate::services::ServiceResponse;

#[derive(Debug, Clone)]
pub struct InitOptions {
    pub mode: String,
    pub dry_run: bool,
    pub confirm: bool,
    pub overwrite: bool,
}

impl Default for InitOptions {
    fn default() -> Self {
        Self {
            mode: "smart".to_string(),
            dry_run: false,
            confirm: false,
            overwrite: false,
        }
    }
}

pub fn run(
    project_root: &Path,
    options: &InitOptions,
    registry: &ProjectRegistry,
) -> ServiceResponse {
    let root = expand_path(project_root);
    match run_inner(&root, options, registry) {
        Ok(data) => ServiceResponse::ok("init", &root, data, Vec::new()),
        Err(err) => ServiceResponse::from_err("init", &root, &err),
    }
}

fn run_inner(
    root: &Path,
    options: &InitOptions,
    registry: &ProjectRegistry,
) -> Result<serde_json::Value> {
    if !matches!(options.mode.as_str(), "basic" | "smart") {
        return Err(SjrError::Validation(format!(
            "Unsupported init mode: {}",
            options.mode
        )));
    }

    let config_path = root.join("sjr.toml");
    if config_path.exists() && !options.overwrite {
        return Err(SjrError::ConfigExists(format!(
            "Config already exists: {}",
            config_path.display()
        )));
    }
    if config_path.exists() && options.overwrite && !options.confirm && !options.dry_run {
        return Err(SjrError::ConfirmRequired(
            "confirm=true is required to overwrite sjr.toml".to_string(),
        ));
    }

    let project_name = root
        .file_name()
        .and_then(|n| n.to_str())
        .filter(|s| !s.is_empty())
        .unwrap_or("app");
    let generated_config = Config::render_minimal_template(project_name);

    let (project_type, watch_inferred, watch_paths) = if options.mode == "smart" {
        if let Some(proj) = Project::find(root) {
            let ptype = proj.build_type();
            let inferred = infer_watch_paths(&proj.root, ptype);
            (Some(ptype.as_str().to_string()), true, inferred)
        } else {
            (
                None,
                true,
                FALLBACK_PATHS.iter().map(|s| s.to_string()).collect(),
            )
        }
    } else {
        (
            None,
            false,
            FALLBACK_PATHS.iter().map(|s| s.to_string()).collect(),
        )
    };

    if !options.dry_run {
        fs::write(&config_path, &generated_config)?;
        let _ = registry.register(root, Some(project_name));
    }

    Ok(json!({
        "config_path": config_path,
        "project_type": project_type,
        "watch": {
            "inferred": watch_inferred,
            "paths": watch_paths,
            "debounce": 1.0
        },
        "generated_config": generated_config
    }))
}
