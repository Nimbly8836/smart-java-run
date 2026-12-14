use std::collections::BTreeMap;
use std::path::Path;

use crate::error::{Result, SjrError};

pub fn load_project_env(
    root: &Path,
    overrides: &BTreeMap<String, String>,
) -> Result<BTreeMap<String, String>> {
    let mut merged = BTreeMap::new();
    let dotenv_path = root.join(".env");

    if dotenv_path.is_file() {
        let iter = dotenvy::from_path_iter(&dotenv_path).map_err(|e| {
            SjrError::Validation(format!(
                "Unable to read environment file {}: {}",
                dotenv_path.display(),
                e
            ))
        })?;

        for item in iter {
            let (key, value) = item.map_err(|e| {
                SjrError::Validation(format!(
                    "Unable to parse environment file {}: {}",
                    dotenv_path.display(),
                    e
                ))
            })?;
            merged.insert(key, value);
        }
    }

    for (k, v) in overrides {
        merged.insert(k.clone(), v.clone());
    }

    Ok(merged)
}

pub fn load_dotenv_key(root: &Path, key: &str) -> Option<String> {
    let dotenv_path = root.join(".env");
    if !dotenv_path.is_file() {
        return None;
    }
    let iter = dotenvy::from_path_iter(&dotenv_path).ok()?;
    let mut found = None;
    for item in iter {
        if let Ok((k, v)) = item
            && k == key
        {
            found = Some(v);
        }
    }
    found
}

pub fn merged_process_env(project_env: &BTreeMap<String, String>) -> BTreeMap<String, String> {
    let mut combined: BTreeMap<String, String> = std::env::vars().collect();
    for (k, v) in project_env {
        combined.insert(k.clone(), v.clone());
    }
    combined
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use tempfile::tempdir;

    #[test]
    fn merges_dotenv_with_config_overrides() {
        let dir = tempdir().expect("tempdir");
        fs::write(
            dir.path().join(".env"),
            "DOTENV_ONLY=from_file\nPRECEDENCE=dotenv\n",
        )
        .expect("write .env");
        let mut overrides = BTreeMap::new();
        overrides.insert("PRECEDENCE".to_string(), "configured".to_string());

        let env = load_project_env(dir.path(), &overrides).expect("load env");
        assert_eq!(
            env.get("DOTENV_ONLY").map(String::as_str),
            Some("from_file")
        );
        assert_eq!(
            env.get("PRECEDENCE").map(String::as_str),
            Some("configured")
        );
    }
}
