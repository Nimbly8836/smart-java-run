use std::fs;
use std::path::{Path, PathBuf};

use chrono::{SecondsFormat, Utc};
use serde::{Deserialize, Serialize};

use crate::project::canonical_path;

pub const REGISTRY_VERSION: u32 = 1;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct RegistryEntry {
    pub root: String,
    pub name: Option<String>,
    pub last_seen_at: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct RegistryFile {
    version: u32,
    projects: Vec<RegistryEntry>,
}

#[derive(Debug, Clone)]
pub struct ProjectRegistry {
    path: Option<PathBuf>,
}

impl ProjectRegistry {
    pub fn default_path() -> Option<PathBuf> {
        if let Ok(env_path) = std::env::var("SJR_REGISTRY_PATH") {
            let trimmed = env_path.trim();
            if !trimmed.is_empty() {
                return Some(PathBuf::from(trimmed));
            }
        }
        home_dir().map(|home| home.join(".sjr").join("projects.json"))
    }

    pub fn open_default() -> Self {
        Self {
            path: Self::default_path(),
        }
    }

    pub fn with_path(path: PathBuf) -> Self {
        Self { path: Some(path) }
    }

    pub fn path(&self) -> Option<&Path> {
        self.path.as_deref()
    }

    pub fn entries(&self) -> Vec<RegistryEntry> {
        let mut list = self.load_entries();
        list.sort_by(|a, b| a.root.cmp(&b.root));
        list
    }

    pub fn roots(&self) -> Vec<PathBuf> {
        self.entries()
            .into_iter()
            .map(|e| PathBuf::from(e.root))
            .collect()
    }

    pub fn register(&self, root: &Path, name: Option<&str>) -> Option<RegistryEntry> {
        let path = self.path.as_deref()?;
        if root.as_os_str().is_empty() {
            return None;
        }

        let canonical = canonical_path(root).to_string_lossy().into_owned();
        let mut current = self.load_entries();
        let existing_idx = current.iter().position(|e| e.root == canonical);
        let cleaned_name = name
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_string)
            .or_else(|| existing_idx.and_then(|idx| current[idx].name.clone()));

        let updated = RegistryEntry {
            root: canonical.clone(),
            name: cleaned_name,
            last_seen_at: Some(Utc::now().to_rfc3339_opts(SecondsFormat::Secs, true)),
        };

        if let Some(idx) = existing_idx {
            current[idx] = updated.clone();
        } else {
            current.push(updated.clone());
        }

        self.save_entries(path, &current).ok()?;
        Some(updated)
    }

    pub fn unregister(&self, root: &Path) -> bool {
        let Some(path) = self.path.as_deref() else {
            return false;
        };
        let canonical = canonical_path(root).to_string_lossy().into_owned();
        let current = self.load_entries();
        let remaining: Vec<_> = current
            .into_iter()
            .filter(|e| e.root != canonical)
            .collect();
        if remaining.len() == self.load_entries().len() {
            return false;
        }
        self.save_entries(path, &remaining).is_ok()
    }

    pub fn prune(&self) -> Vec<String> {
        let Some(path) = self.path.as_deref() else {
            return Vec::new();
        };
        let current = self.load_entries();
        let mut kept = Vec::new();
        let mut removed = Vec::new();
        for entry in current {
            if Path::new(&entry.root).is_dir() {
                kept.push(entry);
            } else {
                removed.push(entry.root);
            }
        }
        if !removed.is_empty() {
            let _ = self.save_entries(path, &kept);
        }
        removed
    }

    pub fn find_by_name(&self, name: &str) -> Vec<RegistryEntry> {
        self.entries()
            .into_iter()
            .filter(|entry| {
                if !Path::new(&entry.root).is_dir() {
                    return false;
                }
                let matches_name = entry.name.as_deref() == Some(name);
                let matches_dir = Path::new(&entry.root)
                    .file_name()
                    .and_then(|n| n.to_str())
                    == Some(name);
                matches_name || matches_dir
            })
            .collect()
    }

    fn load_entries(&self) -> Vec<RegistryEntry> {
        let Some(path) = self.path.as_deref() else {
            return Vec::new();
        };
        let Ok(raw) = fs::read_to_string(path) else {
            return Vec::new();
        };
        let Ok(parsed) = serde_json::from_str::<RegistryFile>(&raw) else {
            return Vec::new();
        };
        let mut seen = std::collections::BTreeSet::new();
        let mut out = Vec::new();
        for item in parsed.projects {
            let trimmed = item.root.trim();
            if trimmed.is_empty() {
                continue;
            }
            let canon = canonical_path(Path::new(trimmed))
                .to_string_lossy()
                .into_owned();
            if seen.insert(canon.clone()) {
                out.push(RegistryEntry {
                    root: canon,
                    name: item.name,
                    last_seen_at: item.last_seen_at,
                });
            }
        }
        out
    }

    fn save_entries(&self, path: &Path, entries: &[RegistryEntry]) -> std::io::Result<()> {
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent)?;
        }
        let mut sorted = entries.to_vec();
        sorted.sort_by(|a, b| a.root.cmp(&b.root));
        let payload = RegistryFile {
            version: REGISTRY_VERSION,
            projects: sorted,
        };
        let mut content = serde_json::to_string_pretty(&payload)
            .map_err(std::io::Error::other)?;
        content.push('\n');

        let tmp_name = format!(
            "{}.tmp.{}",
            path.file_name()
                .and_then(|n| n.to_str())
                .unwrap_or("projects.json"),
            std::process::id()
        );
        let tmp_path = path.with_file_name(tmp_name);
        fs::write(&tmp_path, content)?;
        if let Err(err) = fs::rename(&tmp_path, path) {
            let _ = fs::remove_file(&tmp_path);
            return Err(err);
        }
        Ok(())
    }
}

pub fn home_dir() -> Option<PathBuf> {
    std::env::var_os("HOME")
        .or_else(|| std::env::var_os("USERPROFILE"))
        .map(PathBuf::from)
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    #[test]
    fn registers_deduplicates_prunes_and_finds_by_name() {
        let dir = tempdir().expect("tempdir");
        let reg = ProjectRegistry::with_path(dir.path().join("projects.json"));
        let orders = dir.path().join("orders");
        let deleted = dir.path().join("deleted");
        fs::create_dir_all(&orders).expect("mkdir");
        fs::create_dir_all(&deleted).expect("mkdir");

        reg.register(&orders, Some("orders"));
        reg.register(&orders, Some("orders-v2"));
        reg.register(&deleted, Some("deleted"));
        fs::remove_dir_all(&deleted).expect("rm");

        let pruned = reg.prune();
        assert_eq!(pruned.len(), 1);
        assert_eq!(reg.entries().len(), 1);
        assert_eq!(reg.entries()[0].name.as_deref(), Some("orders-v2"));
        assert_eq!(reg.find_by_name("orders-v2").len(), 1);
        assert_eq!(reg.find_by_name("orders").len(), 1);
    }
}
