use std::fs;
use std::path::{Path, PathBuf};

use serde_json::json;

use crate::error::{Result, SjrError};
use crate::project::expand_path;
use crate::registry::ProjectRegistry;
use crate::services::{
    ServiceResponse, prepare_app_manager, prepare_project_and_config, prepare_watch_manager,
};

#[derive(Debug, Clone)]
pub struct LogsOptions {
    pub target: String,
    pub tail: Option<usize>,
    pub level: Option<String>,
}

impl Default for LogsOptions {
    fn default() -> Self {
        Self {
            target: "app".to_string(),
            tail: None,
            level: None,
        }
    }
}

pub fn resolve_log_path(
    project_root: &Path,
    target: &str,
    registry: &ProjectRegistry,
) -> Result<(PathBuf, PathBuf)> {
    if !matches!(target, "app" | "watch") {
        return Err(SjrError::Validation(format!(
            "Unsupported log target: {target}"
        )));
    }
    let (project, config) = prepare_project_and_config(project_root, registry)?;
    let log_path = if target == "watch" {
        prepare_watch_manager(&project, &config)
            .log_path()
            .to_path_buf()
    } else {
        prepare_app_manager(&project, &config, None, None, true)?
            .0
            .log_path()
            .to_path_buf()
    };
    if !log_path.is_file() {
        return Err(SjrError::Validation(format!(
            "Log file not found: {}",
            log_path.display()
        )));
    }
    Ok((project.root, log_path))
}

pub fn run(
    project_root: &Path,
    options: &LogsOptions,
    registry: &ProjectRegistry,
) -> ServiceResponse {
    let root = expand_path(project_root);
    match run_inner(&root, options, registry) {
        Ok((resolved_root, data)) => ServiceResponse::ok("logs", &resolved_root, data, Vec::new()),
        Err(err) => ServiceResponse::from_err("logs", &root, &err),
    }
}

fn run_inner(
    root: &Path,
    options: &LogsOptions,
    registry: &ProjectRegistry,
) -> Result<(PathBuf, serde_json::Value)> {
    if let Some(0) = options.tail {
        return Err(SjrError::Validation(
            "--tail must be greater than 0".to_string(),
        ));
    }

    let (resolved_root, log_path) = resolve_log_path(root, &options.target, registry)?;
    let raw = fs::read_to_string(&log_path)?;
    let mut lines: Vec<String> = raw.lines().map(str::to_string).collect();

    if let Some(level) = options.level.as_deref().filter(|s| !s.is_empty()) {
        lines.retain(|line| matches_word_case_insensitive(line, level));
    }

    if let Some(tail) = options.tail
        && lines.len() > tail
    {
        lines = lines.split_off(lines.len() - tail);
    }

    Ok((
        resolved_root,
        json!({
            "target": options.target,
            "log_path": log_path,
            "lines": lines
        }),
    ))
}

fn matches_word_case_insensitive(line: &str, needle: &str) -> bool {
    let lower_line = line.to_ascii_lowercase();
    let lower_needle = needle.to_ascii_lowercase();
    let bytes = lower_line.as_bytes();
    let needle_len = lower_needle.len();
    let mut search_from = 0;

    while let Some(rel_idx) = lower_line[search_from..].find(&lower_needle) {
        let start = search_from + rel_idx;
        let end = start + needle_len;
        let left_ok = start == 0 || !is_word_byte(bytes[start - 1]);
        let right_ok = end == bytes.len() || !is_word_byte(bytes[end]);
        if left_ok && right_ok {
            return true;
        }
        search_from = start + 1;
    }
    false
}

fn is_word_byte(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_'
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn word_boundary_level_filter_works_case_insensitively() {
        assert!(matches_word_case_insensitive("2026 ERROR boom", "error"));
        assert!(matches_word_case_insensitive("error: failed", "ERROR"));
        assert!(!matches_word_case_insensitive("INFO errorCode=0", "ERROR"));
    }
}
