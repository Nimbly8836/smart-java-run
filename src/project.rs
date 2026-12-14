use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use walkdir::WalkDir;

const MAVEN_FILES: &[&str] = &["pom.xml", "mvnw"];
const GRADLE_FILES: &[&str] = &[
    "build.gradle",
    "build.gradle.kts",
    "gradlew",
    "settings.gradle",
    "settings.gradle.kts",
];

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ProjectType {
    Configured,
    Maven,
    Gradle,
}

impl ProjectType {
    pub fn as_str(&self) -> &'static str {
        match self {
            ProjectType::Configured => "configured",
            ProjectType::Maven => "maven",
            ProjectType::Gradle => "gradle",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Project {
    pub root: PathBuf,
    pub config_path: Option<PathBuf>,
    pub project_type: ProjectType,
}

impl Project {
    pub fn find(start_dir: &Path) -> Option<Self> {
        let expanded = expand_path(start_dir);
        let dirs = upward_directories(&expanded);

        if let Some(configured_root) = dirs.iter().find(|dir| dir.join("sjr.toml").is_file()) {
            return Some(Self {
                root: configured_root.clone(),
                config_path: Some(configured_root.join("sjr.toml")),
                project_type: ProjectType::Configured,
            });
        }

        let build_root = dirs.iter().find(|dir| is_maven(dir) || is_gradle(dir))?;
        Some(Self {
            root: build_root.clone(),
            config_path: None,
            project_type: if is_maven(build_root) {
                ProjectType::Maven
            } else {
                ProjectType::Gradle
            },
        })
    }

    pub fn build_type(&self) -> ProjectType {
        if self.project_type != ProjectType::Configured {
            return self.project_type;
        }
        if is_maven(&self.root) {
            ProjectType::Maven
        } else if is_gradle(&self.root) {
            ProjectType::Gradle
        } else {
            ProjectType::Configured
        }
    }

    pub fn find_all(start_dir: &Path) -> Vec<Self> {
        let root = expand_path(start_dir);
        if !root.is_dir() {
            return Vec::new();
        }

        let mut projects = Vec::new();
        for entry in WalkDir::new(&root)
            .follow_links(false)
            .into_iter()
            .filter_entry(|e| {
                if e.depth() == 0 {
                    return true;
                }
                let name = e.file_name().to_string_lossy();
                if e.file_type().is_dir() && name.starts_with('.') {
                    return false;
                }
                !matches!(name.as_ref(), "target" | "build" | "node_modules")
            })
            .flatten()
        {
            if entry.file_type().is_file()
                && entry.file_name() == "sjr.toml"
                && let Some(parent) = entry.path().parent()
            {
                projects.push(Self {
                    root: parent.to_path_buf(),
                    config_path: Some(entry.path().to_path_buf()),
                    project_type: ProjectType::Configured,
                });
            }
        }

        projects.sort_by(|a, b| a.root.cmp(&b.root));
        projects
    }
}

pub fn is_maven(dir: &Path) -> bool {
    MAVEN_FILES.iter().any(|f| dir.join(f).exists())
}

pub fn is_gradle(dir: &Path) -> bool {
    GRADLE_FILES.iter().any(|f| dir.join(f).exists())
}

pub fn expand_path(path: &Path) -> PathBuf {
    if path.is_absolute() {
        clean_path(path)
    } else if let Ok(cwd) = std::env::current_dir() {
        clean_path(&cwd.join(path))
    } else {
        path.to_path_buf()
    }
}

pub fn canonical_path(path: &Path) -> PathBuf {
    let expanded = expand_path(path);
    std::fs::canonicalize(&expanded).unwrap_or(expanded)
}

pub fn relative_path(path: &Path, base: &Path) -> String {
    let expanded_path = expand_path(path);
    let expanded_base = expand_path(base);
    if expanded_path == expanded_base {
        return ".".to_string();
    }
    if let Ok(rel) = expanded_path.strip_prefix(&expanded_base) {
        return rel.to_string_lossy().into_owned();
    }
    let canon_path = canonical_path(path);
    let canon_base = canonical_path(base);
    if canon_path == canon_base {
        return ".".to_string();
    }
    if let Ok(rel) = canon_path.strip_prefix(&canon_base) {
        return rel.to_string_lossy().into_owned();
    }
    expanded_path.to_string_lossy().into_owned()
}

fn upward_directories(start_dir: &Path) -> Vec<PathBuf> {
    let mut dirs = Vec::new();
    let mut current = if start_dir.is_dir() {
        start_dir.to_path_buf()
    } else {
        start_dir
            .parent()
            .map(Path::to_path_buf)
            .unwrap_or_else(|| start_dir.to_path_buf())
    };

    loop {
        dirs.push(current.clone());
        match current.parent() {
            Some(parent) if parent != current => current = parent.to_path_buf(),
            _ => break,
        }
    }
    dirs
}

fn clean_path(path: &Path) -> PathBuf {
    let mut out = PathBuf::new();
    for component in path.components() {
        match component {
            std::path::Component::CurDir => {}
            std::path::Component::ParentDir => {
                out.pop();
            }
            other => out.push(other.as_os_str()),
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use tempfile::tempdir;

    #[test]
    fn finds_configured_project_upward_before_build_markers() {
        let dir = tempdir().expect("tempdir");
        let root = dir.path();
        fs::write(root.join("sjr.toml"), "[app]\nname = \"demo\"\n").expect("write");
        let nested = root.join("service-a/src/main/java");
        fs::create_dir_all(&nested).expect("mkdir");
        fs::write(root.join("service-a/pom.xml"), "<project/>").expect("write pom");

        let found = Project::find(&nested).expect("should find project");
        assert_eq!(found.root, expand_path(root));
        assert_eq!(found.project_type, ProjectType::Configured);
    }

    #[test]
    fn finds_all_configured_projects_skipping_build_dirs() {
        let dir = tempdir().expect("tempdir");
        let root = dir.path();
        fs::create_dir_all(root.join("a")).expect("mkdir");
        fs::create_dir_all(root.join("b")).expect("mkdir");
        fs::create_dir_all(root.join("target/ignored")).expect("mkdir");
        fs::create_dir_all(root.join("a/.worktrees/feature")).expect("mkdir");
        fs::write(root.join("a/sjr.toml"), "").expect("write");
        fs::write(root.join("b/sjr.toml"), "").expect("write");
        fs::write(root.join("target/ignored/sjr.toml"), "").expect("write");
        fs::write(root.join("a/.worktrees/feature/sjr.toml"), "").expect("write");

        let found = Project::find_all(root);
        assert_eq!(found.len(), 2);
    }
}
