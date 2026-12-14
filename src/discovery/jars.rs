use std::collections::BTreeSet;
use std::path::{Path, PathBuf};

use serde::Serialize;
use walkdir::WalkDir;

use crate::project::expand_path;

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct JarCandidate {
    pub path: PathBuf,
    pub name: String,
    pub kind: String,
    pub boot_repackaged: bool,
    pub accepted: bool,
    pub reason: String,
}

pub fn find_jar(
    root: &Path,
    explicit_jar: Option<&str>,
    config_jar: Option<&str>,
) -> Option<PathBuf> {
    for candidate in [explicit_jar, config_jar].into_iter().flatten() {
        let trimmed = candidate.trim();
        if trimmed.is_empty() {
            continue;
        }
        let path = resolve_relative(root, trimmed);
        if path.is_file() {
            return Some(path);
        }
    }

    find_runnable_in_dir(&root.join("target"), false)
        .or_else(|| find_runnable_in_dir(&root.join("build/libs"), false))
        .or_else(|| find_runnable_nested(root, "target", true))
        .or_else(|| find_runnable_nested(root, "build/libs", true))
}

pub fn scan_jar_candidates(
    root: &Path,
    explicit_jar: Option<&str>,
    config_jar: Option<&str>,
) -> Vec<JarCandidate> {
    let mut paths = BTreeSet::new();

    for configured in [explicit_jar, config_jar].into_iter().flatten() {
        let trimmed = configured.trim();
        if !trimmed.is_empty() {
            paths.insert(resolve_relative(root, trimmed));
        }
    }

    for jar in jars_in_dir(&root.join("target")) {
        paths.insert(jar);
    }
    for jar in jars_in_dir(&root.join("build/libs")) {
        paths.insert(jar);
    }
    for jar in jars_nested(root, "target") {
        paths.insert(jar);
    }
    for jar in jars_nested(root, "build/libs") {
        paths.insert(jar);
    }

    paths.into_iter().map(|p| classify_jar(&p)).collect()
}

pub fn select_jar_from_candidates(
    candidates: &[JarCandidate],
    root: &Path,
    explicit_jar: Option<&str>,
    config_jar: Option<&str>,
) -> (Option<PathBuf>, String) {
    let accepted: Vec<&JarCandidate> = candidates.iter().filter(|c| c.accepted).collect();
    if accepted.is_empty() {
        return (None, "no runnable JAR found".to_string());
    }

    if let Some(exp) = explicit_jar.map(str::trim).filter(|s| !s.is_empty()) {
        let exp_path = resolve_relative(root, exp);
        if accepted.iter().any(|c| c.path == exp_path) {
            return (Some(exp_path), "explicit --jar".to_string());
        }
    }

    if let Some(cfg) = config_jar.map(str::trim).filter(|s| !s.is_empty()) {
        let cfg_path = resolve_relative(root, cfg);
        if accepted.iter().any(|c| c.path == cfg_path) {
            return (Some(cfg_path), "configured [app].jar".to_string());
        }
    }

    if let Some(boot) = accepted.iter().find(|c| c.boot_repackaged) {
        return (
            Some(boot.path.clone()),
            "Spring Boot repackaged JAR".to_string(),
        );
    }

    (
        Some(accepted[0].path.clone()),
        "first stable runnable JAR".to_string(),
    )
}

fn resolve_relative(root: &Path, path_str: &str) -> PathBuf {
    let p = Path::new(path_str);
    if p.is_absolute() {
        expand_path(p)
    } else {
        expand_path(&root.join(p))
    }
}

fn find_runnable_in_dir(dir: &Path, prefer_boot: bool) -> Option<PathBuf> {
    let mut jars: Vec<PathBuf> = jars_in_dir(dir)
        .into_iter()
        .filter(|p| excluded_kind(p).is_none())
        .collect();
    jars.sort();
    pick_jar(&jars, prefer_boot)
}

fn find_runnable_nested(root: &Path, suffix: &str, prefer_boot: bool) -> Option<PathBuf> {
    let mut jars: Vec<PathBuf> = jars_nested(root, suffix)
        .into_iter()
        .filter(|p| excluded_kind(p).is_none())
        .collect();
    jars.sort();
    pick_jar(&jars, prefer_boot)
}

fn pick_jar(jars: &[PathBuf], prefer_boot: bool) -> Option<PathBuf> {
    if prefer_boot
        && let Some(boot) = jars.iter().find(|p| is_boot_repackaged(p))
    {
        return Some(boot.clone());
    }
    jars.first().cloned()
}

fn jars_in_dir(dir: &Path) -> Vec<PathBuf> {
    let Ok(read_dir) = std::fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut jars = Vec::new();
    for entry in read_dir.flatten() {
        let path = entry.path();
        if path.is_file() && path.extension().and_then(|e| e.to_str()) == Some("jar") {
            jars.push(expand_path(&path));
        }
    }
    jars.sort();
    jars
}

fn jars_nested(root: &Path, dir_suffix: &str) -> Vec<PathBuf> {
    let mut jars = Vec::new();
    let suffix_parts: Vec<&str> = dir_suffix.split('/').collect();
    for entry in WalkDir::new(root)
        .follow_links(false)
        .into_iter()
        .filter_entry(|e| {
            let name = e.file_name().to_string_lossy();
            !matches!(name.as_ref(), ".git" | "node_modules" | ".sjr")
        })
        .flatten()
    {
        if !entry.file_type().is_file() {
            continue;
        }
        let path = entry.path();
        if path.extension().and_then(|e| e.to_str()) != Some("jar") {
            continue;
        }
        if parent_ends_with(path, &suffix_parts) {
            jars.push(expand_path(path));
        }
    }
    jars.sort();
    jars
}

fn parent_ends_with(file: &Path, suffix_parts: &[&str]) -> bool {
    let Some(mut cur) = file.parent() else {
        return false;
    };
    for part in suffix_parts.iter().rev() {
        if cur.file_name().and_then(|n| n.to_str()) != Some(*part) {
            return false;
        }
        match cur.parent() {
            Some(p) => cur = p,
            None => return false,
        }
    }
    true
}

fn excluded_kind(path: &Path) -> Option<&'static str> {
    let name = path.file_name().and_then(|n| n.to_str()).unwrap_or("");
    if name.ends_with("-sources.jar") {
        Some("sources")
    } else if name.ends_with("-javadoc.jar") {
        Some("javadoc")
    } else if name.ends_with("-plain.jar") {
        Some("plain")
    } else if name.starts_with("original-") && name.ends_with(".jar") {
        Some("original")
    } else {
        None
    }
}

fn is_boot_repackaged(path: &Path) -> bool {
    let mut os = path.as_os_str().to_os_string();
    os.push(".original");
    PathBuf::from(os).is_file()
}

fn classify_jar(path: &Path) -> JarCandidate {
    let expanded = expand_path(path);
    let name = expanded
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("")
        .to_string();
    let excluded = excluded_kind(&expanded);
    let boot_repackaged = is_boot_repackaged(&expanded);
    let exists = expanded.is_file();
    let accepted = excluded.is_none() && exists;
    let reason = if !exists {
        "file not found".to_string()
    } else if let Some(kind) = excluded {
        format!("{kind} JAR")
    } else if boot_repackaged {
        "Spring Boot repackaged JAR (.jar.original present)".to_string()
    } else {
        "runnable JAR".to_string()
    };

    JarCandidate {
        path: expanded,
        name,
        kind: excluded.unwrap_or("runnable").to_string(),
        boot_repackaged,
        accepted,
        reason,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use tempfile::tempdir;

    #[test]
    fn prefers_nested_boot_repackaged_jar_and_skips_plain_and_sources() {
        let dir = tempdir().unwrap();
        let root = dir.path();
        fs::create_dir_all(root.join("lib/target")).unwrap();
        fs::create_dir_all(root.join("web/target")).unwrap();
        fs::write(root.join("lib/target/lib-1.0.jar"), "jar").unwrap();
        fs::write(root.join("web/target/web-1.0-sources.jar"), "src").unwrap();
        fs::write(root.join("web/target/web-1.0-plain.jar"), "plain").unwrap();
        fs::write(root.join("web/target/web-1.0.jar"), "boot").unwrap();
        fs::write(root.join("web/target/web-1.0.jar.original"), "orig").unwrap();

        let found = find_jar(root, None, None).unwrap();
        assert!(found.ends_with("web/target/web-1.0.jar"));
    }
}
