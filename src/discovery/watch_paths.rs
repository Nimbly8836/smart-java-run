use std::collections::BTreeSet;
use std::fs;
use std::path::{Path, PathBuf};

use walkdir::WalkDir;

use crate::error::{Result, SjrError};
use crate::project::{ProjectType, expand_path};

pub const FALLBACK_PATHS: &[&str] = &["src/main/java", "src/main/resources"];
const EXCLUDED_SEGMENTS: &[&str] = &["target", "build", ".sjr"];

pub fn infer_watch_paths(root: &Path, project_type: ProjectType) -> Vec<String> {
    if project_type == ProjectType::Maven
        && let Some(candidates) = maven_source_candidates(root)
    {
        return existing_paths(&candidates, root);
    }

    let mut candidates = Vec::new();
    for entry in WalkDir::new(root)
        .follow_links(false)
        .into_iter()
        .filter_entry(|e| {
            if e.depth() == 0 {
                return true;
            }
            let name = e.file_name().to_string_lossy();
            !name.starts_with('.') && !EXCLUDED_SEGMENTS.contains(&name.as_ref())
        })
        .flatten()
    {
        if !entry.file_type().is_dir() {
            continue;
        }
        let path = entry.path();
        for suffix in FALLBACK_PATHS {
            if path.ends_with(suffix) {
                candidates.push(path.to_path_buf());
            }
        }
    }

    let paths = existing_paths(&candidates, root);
    if paths.is_empty() {
        FALLBACK_PATHS
            .iter()
            .filter_map(|p| safe_relative_path(&root.join(p), root))
            .collect()
    } else {
        paths
    }
}

pub fn validate_watch_paths(paths: &[String]) -> Result<()> {
    for path in paths {
        if is_dangerous_watch_path(path) {
            return Err(SjrError::WatchPathInvalid(format!(
                "Watch path '{path}' is not allowed because it can trigger compile loops"
            )));
        }
    }
    Ok(())
}

pub fn is_dangerous_watch_path(path: &str) -> bool {
    Path::new(path).components().any(|c| {
        let seg = c.as_os_str().to_string_lossy();
        EXCLUDED_SEGMENTS.contains(&seg.as_ref())
    })
}

fn maven_source_candidates(root: &Path) -> Option<Vec<PathBuf>> {
    let root_pom = expand_path(&root.join("pom.xml"));
    let mut pending = vec![root_pom.clone()];
    let mut visited = BTreeSet::new();
    let mut candidates = Vec::new();

    while let Some(pom) = pending.pop() {
        if !visited.insert(pom.clone()) {
            continue;
        }
        let is_root = pom == root_pom;
        let modules = read_maven_modules(&pom, root, !is_root);
        let Some(modules) = modules else {
            if is_root {
                return None;
            }
            continue;
        };

        let base = pom.parent().unwrap_or(root);
        for rel in FALLBACK_PATHS {
            candidates.push(base.join(rel));
        }

        for name in modules {
            if name.is_empty() || name.contains("${") || name.contains('\0') {
                continue;
            }
            let target = expand_path(&base.join(&name));
            if target != expand_path(root) && safe_relative_path(&target, root).is_none() {
                continue;
            }
            let next_pom = if target.is_dir() {
                target.join("pom.xml")
            } else {
                target
            };
            pending.push(next_pom);
        }
    }

    Some(candidates)
}

fn read_maven_modules(pom: &Path, root: &Path, allow_stub: bool) -> Option<Vec<String>> {
    safe_relative_path(pom, root)?;
    if !pom.is_file() {
        return None;
    }

    let raw = fs::read_to_string(pom).ok()?;
    let xml = raw.trim_start_matches('\u{feff}');
    if xml.contains('\0') {
        return None;
    }
    let upper = xml.to_ascii_uppercase();
    if upper.contains("<!DOCTYPE") || upper.contains("<!ENTITY") {
        return None;
    }
    if !allow_stub && is_empty_stub_pom(xml) {
        return None;
    }

    let doc = roxmltree::Document::parse(xml).ok()?;
    let model = doc.root_element();
    if model.tag_name().name() != "project" {
        return None;
    }
    let ns = model.tag_name().namespace();

    let mut modules = Vec::new();
    for node in model.children().filter(|n| n.is_element()) {
        if node.tag_name().name() == "modules" && node.tag_name().namespace() == ns {
            for mod_node in node.children().filter(|n| n.is_element()) {
                if mod_node.tag_name().name() == "module"
                    && mod_node.tag_name().namespace() == ns
                    && let Some(text) = mod_node.text()
                {
                    let trimmed = text.trim();
                    if !trimmed.is_empty() {
                        modules.push(trimmed.to_string());
                    }
                }
            }
        }
    }
    Some(modules)
}

fn is_empty_stub_pom(xml: &str) -> bool {
    let compact: String = xml.chars().filter(|c| !c.is_whitespace()).collect();
    compact == "<project/>"
}

fn existing_paths(candidates: &[PathBuf], root: &Path) -> Vec<String> {
    let mut set = BTreeSet::new();
    for path in candidates {
        if let Some(rel) = safe_relative_path(path, root)
            && path.is_dir()
        {
            set.insert(rel);
        }
    }
    set.into_iter().collect()
}

pub fn safe_relative_path(path: &Path, root: &Path) -> Option<String> {
    let expanded_root = expand_path(root);
    let expanded_path = expand_path(path);
    if expanded_path == expanded_root {
        return None;
    }
    let rel = expanded_path.strip_prefix(&expanded_root).ok()?;

    let mut cursor = expanded_root;
    for component in rel.components() {
        let seg = component.as_os_str().to_string_lossy();
        if seg.starts_with('.') || EXCLUDED_SEGMENTS.contains(&seg.as_ref()) {
            return None;
        }
        cursor.push(component.as_os_str());
        if cursor
            .symlink_metadata()
            .is_ok_and(|m| m.file_type().is_symlink())
        {
            return None;
        }
    }

    let rel_str = rel.to_string_lossy().into_owned();
    if rel_str.starts_with('~') {
        Some(format!("./{rel_str}"))
    } else {
        Some(rel_str)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    #[test]
    fn infers_maven_reactor_source_paths_and_rejects_dangerous_paths() {
        let dir = tempdir().unwrap();
        let root = dir.path();
        fs::write(
            root.join("pom.xml"),
            "<project><modules><module>biz</module></modules></project>",
        )
        .unwrap();
        fs::create_dir_all(root.join("biz/src/main/java")).unwrap();
        fs::create_dir_all(root.join("biz/src/main/resources")).unwrap();
        fs::write(root.join("biz/pom.xml"), "<project/>").unwrap();

        let paths = infer_watch_paths(root, ProjectType::Maven);
        assert_eq!(paths, vec!["biz/src/main/java", "biz/src/main/resources"]);

        assert!(validate_watch_paths(&paths).is_ok());
        assert!(validate_watch_paths(&["target/classes".to_string()]).is_err());
        assert!(validate_watch_paths(&[".sjr/logs".to_string()]).is_err());
    }
}
