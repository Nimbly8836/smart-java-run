use std::fs;
use std::path::{Path, PathBuf};

use serde::Serialize;

use crate::error::{Result, SjrError};
use crate::project::{Project, ProjectType, expand_path, is_gradle, is_maven};

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct ModuleInfo {
    pub path: String,
    pub root: PathBuf,
    pub selector: String,
    pub name: String,
}

pub fn discover_modules(root: &Path, project_type: ProjectType) -> Vec<ModuleInfo> {
    let resolved_type = if project_type == ProjectType::Configured {
        if is_maven(root) {
            ProjectType::Maven
        } else if is_gradle(root) {
            ProjectType::Gradle
        } else {
            ProjectType::Configured
        }
    } else {
        project_type
    };

    match resolved_type {
        ProjectType::Maven => discover_maven_modules(root),
        ProjectType::Gradle => discover_gradle_modules(root),
        ProjectType::Configured => Vec::new(),
    }
}

pub fn resolve_module(project: &Project, selector: Option<&str>) -> Result<Option<ModuleInfo>> {
    let Some(sel) = selector.map(str::trim).filter(|s| !s.is_empty()) else {
        return Ok(None);
    };

    let modules = discover_modules(&project.root, project.build_type());
    if let Some(found) = modules
        .into_iter()
        .find(|m| m.selector == sel || m.path == sel || m.name == sel)
    {
        return Ok(Some(found));
    }

    Err(SjrError::ModuleNotFound(format!(
        "Module '{sel}' was not found"
    )))
}

pub fn module_root(project: &Project, selector: Option<&str>) -> Result<PathBuf> {
    Ok(resolve_module(project, selector)?
        .map(|m| m.root)
        .unwrap_or_else(|| project.root.clone()))
}

fn discover_maven_modules(root: &Path) -> Vec<ModuleInfo> {
    let pom = root.join("pom.xml");
    let Ok(xml) = fs::read_to_string(&pom) else {
        return Vec::new();
    };
    let Ok(doc) = roxmltree::Document::parse(&xml) else {
        return Vec::new();
    };
    let root_elem = doc.root_element();
    if root_elem.tag_name().name() != "project" {
        return Vec::new();
    }

    let mut modules = Vec::new();
    for child in root_elem.children().filter(|n| n.is_element()) {
        if child.tag_name().name() == "modules" {
            for mod_node in child.children().filter(|n| n.is_element()) {
                if mod_node.tag_name().name() == "module"
                    && let Some(text) = mod_node.text()
                {
                    let relative = text.trim();
                    if relative.is_empty() {
                        continue;
                    }
                    let mod_path = expand_path(&root.join(relative));
                    let name = maven_artifact_id(&mod_path).unwrap_or_else(|| relative.to_string());
                    modules.push(ModuleInfo {
                        path: relative.to_string(),
                        root: mod_path,
                        selector: relative.to_string(),
                        name,
                    });
                }
            }
        }
    }
    modules
}

fn maven_artifact_id(module_root: &Path) -> Option<String> {
    let xml = fs::read_to_string(module_root.join("pom.xml")).ok()?;
    let doc = roxmltree::Document::parse(&xml).ok()?;
    let root_elem = doc.root_element();
    for child in root_elem.children().filter(|n| n.is_element()) {
        if child.tag_name().name() == "artifactId"
            && let Some(text) = child.text()
        {
            let trimmed = text.trim();
            if !trimmed.is_empty() {
                return Some(trimmed.to_string());
            }
        }
    }
    None
}

fn discover_gradle_modules(root: &Path) -> Vec<ModuleInfo> {
    let settings = ["settings.gradle", "settings.gradle.kts"]
        .into_iter()
        .map(|name| root.join(name))
        .find(|p| p.is_file());
    let Some(settings_path) = settings else {
        return Vec::new();
    };
    let Ok(content) = fs::read_to_string(&settings_path) else {
        return Vec::new();
    };

    let mut selectors = Vec::new();
    let mut seen = std::collections::BTreeSet::new();
    for line in content.lines() {
        let trimmed = line.trim();
        if !(trimmed.starts_with("include ")
            || trimmed.starts_with("include(")
            || trimmed.starts_with("includeProject ")
            || trimmed.starts_with("includeProject("))
        {
            continue;
        }
        for token in extract_quoted_strings(trimmed) {
            let normalized = if token.starts_with(':') {
                token
            } else {
                format!(":{token}")
            };
            if seen.insert(normalized.clone()) {
                selectors.push(normalized);
            }
        }
    }

    selectors
        .into_iter()
        .map(|selector| {
            let relative = selector
                .trim_start_matches(':')
                .replace(':', std::path::MAIN_SEPARATOR_STR);
            let mod_root = expand_path(&root.join(&relative));
            ModuleInfo {
                path: relative,
                root: mod_root,
                name: selector.clone(),
                selector,
            }
        })
        .collect()
}

fn extract_quoted_strings(line: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut chars = line.chars();
    while let Some(c) = chars.next() {
        if c == '\'' || c == '"' {
            let quote = c;
            let mut buf = String::new();
            for ch in chars.by_ref() {
                if ch == quote {
                    break;
                }
                buf.push(ch);
            }
            if !buf.is_empty() {
                out.push(buf);
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    #[test]
    fn discovers_maven_and_gradle_modules() {
        let dir = tempdir().unwrap();
        fs::write(
            dir.path().join("pom.xml"),
            "<project><modules><module>api</module></modules></project>",
        )
        .unwrap();
        fs::create_dir_all(dir.path().join("api")).unwrap();
        fs::write(
            dir.path().join("api/pom.xml"),
            "<project><artifactId>orders-api</artifactId></project>",
        )
        .unwrap();

        let mods = discover_modules(dir.path(), ProjectType::Maven);
        assert_eq!(mods.len(), 1);
        assert_eq!(mods[0].selector, "api");
        assert_eq!(mods[0].name, "orders-api");

        let gdir = tempdir().unwrap();
        fs::write(
            gdir.path().join("settings.gradle.kts"),
            "include(\":services:billing\", \"web\")\n",
        )
        .unwrap();
        let gmods = discover_modules(gdir.path(), ProjectType::Gradle);
        assert_eq!(gmods.len(), 2);
        assert_eq!(gmods[0].selector, ":services:billing");
        assert_eq!(gmods[1].selector, ":web");
    }
}
