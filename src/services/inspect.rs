use std::path::Path;

use serde_json::json;

use crate::discovery::build::{
    apply_module_command, build_command, resolve_watch_backend, watch_command,
};
use crate::discovery::jars::{scan_jar_candidates, select_jar_from_candidates};
use crate::discovery::modules::{discover_modules, resolve_module};
use crate::discovery::watch_paths::infer_watch_paths;
use crate::env::{load_project_env, merged_process_env};
use crate::error::{Result, SjrError};
use crate::jrebel::{maven_automatic_mapping, resolve_agent};
use crate::project::expand_path;
use crate::registry::ProjectRegistry;
use crate::services::{ServiceResponse, prepare_project_and_config};

#[derive(Debug, Clone, Default)]
pub struct InspectOptions {
    pub module_selector: Option<String>,
    pub explicit_jar: Option<String>,
    pub watch_backend: Option<String>,
}

pub fn run(
    project_root: &Path,
    options: &InspectOptions,
    registry: &ProjectRegistry,
) -> ServiceResponse {
    let root = expand_path(project_root);
    match run_inner(&root, options, registry) {
        Ok((resolved_root, data, warnings)) => {
            ServiceResponse::ok("inspect", &resolved_root, data, warnings)
        }
        Err(err) => ServiceResponse::from_err("inspect", &root, &err),
    }
}

fn run_inner(
    root: &Path,
    options: &InspectOptions,
    registry: &ProjectRegistry,
) -> Result<(std::path::PathBuf, serde_json::Value, Vec<String>)> {
    let (project, config) = prepare_project_and_config(root, registry)?;
    let build_type = project.build_type();
    let modules = discover_modules(&project.root, build_type);
    let selector = options
        .module_selector
        .as_deref()
        .or(config.module_selector.as_deref());
    let selected_module = resolve_module(&project, selector)?;

    let scan_root = selected_module
        .as_ref()
        .map(|m| m.root.as_path())
        .unwrap_or(project.root.as_path());
    let candidates = scan_jar_candidates(
        scan_root,
        options.explicit_jar.as_deref(),
        config.jar.as_deref(),
    );
    let (selected_jar, selection_reason) = select_jar_from_candidates(
        &candidates,
        scan_root,
        options.explicit_jar.as_deref(),
        config.jar.as_deref(),
    );

    let base_build_cmd = build_command(&project.root, config.skip_tests);
    let effective_build_cmd = base_build_cmd
        .clone()
        .map(|c| apply_module_command(c, build_type, selected_module.as_ref()));

    let backend = resolve_watch_backend(
        build_type,
        &config.watch_backend,
        options.watch_backend.as_deref(),
    )?;

    let effective_watch_cmd = if let Some(custom) = config.watch_command.as_deref() {
        let mut parsed = shlex::split(custom)
            .ok_or_else(|| SjrError::Validation(format!("Invalid watch.command: {custom}")))?;
        if backend == "gradle_continuous" && !parsed.iter().any(|p| p == "--continuous") {
            parsed.push("--continuous".to_string());
        }
        Some(parsed)
    } else {
        watch_command(&project.root, config.skip_tests).map(|c| {
            let mut applied = apply_module_command(c, build_type, selected_module.as_ref());
            if backend == "gradle_continuous" {
                applied.push("--continuous".to_string());
            }
            applied
        })
    };

    let watch_inferred = !config.watch_paths_configured;
    let watch_paths = if watch_inferred {
        infer_watch_paths(&project.root, build_type)
    } else {
        config.watch_paths.clone()
    };

    let jrebel_mapping = if !config.jrebel_enabled {
        "disabled"
    } else if maven_automatic_mapping(
        effective_build_cmd.as_deref(),
        build_type,
        config.build == "auto",
    ) {
        "maven_classes"
    } else {
        "external"
    };

    let project_env = load_project_env(&project.root, &config.env).unwrap_or_default();
    let effective_env = merged_process_env(&project_env);
    let detected_agent = if config.jrebel_enabled {
        resolve_agent(true, config.jrebel_agent_path.as_deref(), &effective_env)
            .ok()
            .flatten()
    } else {
        None
    };

    let mut warnings = Vec::new();
    if jrebel_mapping == "external" {
        warnings.push("JRebel enabled: packaged JARs need existing rebel.xml mappings".to_string());
    }

    let data = json!({
        "project": {
            "name": config.app_name,
            "root": project.root,
            "type": build_type.as_str(),
            "config_path": project.config_path
        },
        "modules": modules,
        "selected_module": selected_module,
        "jars": {
            "candidates": candidates,
            "selected": selected_jar,
            "selection_reason": selection_reason
        },
        "build": {
            "tool": build_type.as_str(),
            "command": effective_build_cmd,
            "module_selector": selected_module.as_ref().map(|m| &m.selector)
        },
        "watch": {
            "enabled": config.watch_enabled || config.jrebel_enabled,
            "inferred": watch_inferred,
            "paths": watch_paths,
            "debounce": config.watch_debounce,
            "backend": backend,
            "compile_mode": backend,
            "command": effective_watch_cmd
        },
        "jrebel": {
            "enabled": config.jrebel_enabled,
            "mapping": jrebel_mapping,
            "agent_path": detected_agent
        }
    });

    Ok((project.root, data, warnings))
}
