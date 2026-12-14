use std::collections::BTreeMap;
use std::fs::{self, File};
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::error::{Result, SjrError};
use crate::process::ManagedStatus;
use crate::process::app_manager::{append_ext, resolve_in_root};
use crate::process::identity::{
    IdentityState, ProcessHelper, ProcessMetadata, Signal, SystemProcessHelper, build_metadata,
    verify_metadata,
};
use crate::process::shutdown::ProcessShutdown;
use crate::project::expand_path;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct WatcherSpec {
    pub root: PathBuf,
    pub command: Vec<String>,
    pub paths: Vec<String>,
    pub debounce_secs: f64,
}

#[derive(Debug, Clone, Serialize)]
pub struct WatchStatusDetails {
    pub status: ManagedStatus,
    pub pid: Option<u32>,
    pub log_path: PathBuf,
}

pub struct WatchManager<'a> {
    root: PathBuf,
    pid_file: PathBuf,
    log_path: PathBuf,
    metadata_file: PathBuf,
    spec_file: PathBuf,
    helper: &'a dyn ProcessHelper,
}

impl WatchManager<'static> {
    pub fn system(root: &Path, pid_file: &str, log_file: &str) -> Self {
        static HELPER: SystemProcessHelper = SystemProcessHelper;
        Self::new(root, pid_file, log_file, &HELPER)
    }
}

impl<'a> WatchManager<'a> {
    pub fn new(
        root: &Path,
        pid_file: &str,
        log_file: &str,
        helper: &'a dyn ProcessHelper,
    ) -> Self {
        let root_path = expand_path(root);
        let pid_path = resolve_in_root(&root_path, pid_file);
        let log_path = resolve_in_root(&root_path, log_file);
        let metadata_file = append_ext(&pid_path, ".meta");
        let spec_file = append_ext(&pid_path, ".spec.json");

        Self {
            root: root_path,
            pid_file: pid_path,
            log_path,
            metadata_file,
            spec_file,
            helper,
        }
    }

    pub fn log_path(&self) -> &Path {
        &self.log_path
    }

    pub fn running(&self) -> bool {
        self.status() == ManagedStatus::Running
    }

    pub fn status(&self) -> ManagedStatus {
        self.managed_status().0
    }

    pub fn status_details(&self) -> WatchStatusDetails {
        let (status, pid) = self.managed_status();
        WatchStatusDetails {
            status,
            pid,
            log_path: self.log_path.clone(),
        }
    }

    pub fn start_daemon(
        &self,
        command: &[String],
        paths: &[String],
        debounce_secs: f64,
        env: &BTreeMap<String, String>,
        backend: &str,
    ) -> Result<u32> {
        match self.status() {
            ManagedStatus::Running => {
                return Err(SjrError::AlreadyRunning(
                    "Watcher already running".to_string(),
                ));
            }
            ManagedStatus::Unknown => {
                return Err(SjrError::UnsafeProcess(
                    "Cannot verify managed watcher identity".to_string(),
                ));
            }
            ManagedStatus::Stale | ManagedStatus::Stopped => self.clear_state_files(),
        }

        if let Some(parent) = self.pid_file.parent() {
            fs::create_dir_all(parent)?;
        }
        if let Some(parent) = self.log_path.parent() {
            fs::create_dir_all(parent)?;
        }

        let process_command = if backend == "gradle_continuous" {
            command.to_vec()
        } else {
            let spec = WatcherSpec {
                root: self.root.clone(),
                command: command.to_vec(),
                paths: paths.to_vec(),
                debounce_secs,
            };
            let spec_json = serde_json::to_string_pretty(&spec).map_err(std::io::Error::other)?;
            fs::write(&self.spec_file, spec_json)?;

            let exe = std::env::current_exe()
                .unwrap_or_else(|_| PathBuf::from("sjr"))
                .to_string_lossy()
                .into_owned();
            vec![
                exe,
                "_watcher".to_string(),
                "--spec".to_string(),
                self.spec_file.to_string_lossy().into_owned(),
            ]
        };

        let log_file = File::create(&self.log_path)?;
        let pid = self
            .helper
            .spawn_daemon(&process_command, log_file, &self.root, env)?;

        let write_result: Result<()> = (|| {
            if let Some(meta) = build_metadata(
                self.helper,
                pid,
                process_command.join("\0"),
                Some(process_command.join(" ")),
                Some(backend.to_string()),
            ) {
                let json = serde_json::to_string(&meta).map_err(std::io::Error::other)?;
                fs::write(&self.metadata_file, json)?;
            }
            fs::write(&self.pid_file, pid.to_string())?;
            Ok(())
        })();

        if let Err(err) = write_result {
            let _ = self.helper.kill(Signal::Term, pid, true);
            self.clear_state_files();
            return Err(err);
        }

        Ok(pid)
    }

    pub fn stop(&self, force: bool) -> Result<bool> {
        let Some(pid) = self.read_pid() else {
            self.clear_state_files();
            return Ok(false);
        };

        if !self.verify_for_stop(pid)? {
            self.clear_state_files();
            return Ok(false);
        }

        // Signal the entire watcher process group so any active `mvn compile` / `gradle classes` child exits too.
        let shutdown = ProcessShutdown::new(self.helper, true);
        shutdown.call(pid, force, "Watcher", || self.verify_for_stop(pid))?;
        self.clear_state_files();
        Ok(true)
    }

    fn managed_status(&self) -> (ManagedStatus, Option<u32>) {
        if !self.pid_file.exists() {
            return (ManagedStatus::Stopped, None);
        }
        let Some(pid) = self.read_pid() else {
            return (ManagedStatus::Stale, None);
        };
        if !self.helper.alive(pid) {
            return (ManagedStatus::Stale, None);
        }
        if self.metadata_file.exists() && !self.identity_matches(pid) {
            return (ManagedStatus::Unknown, None);
        }
        if self.process_matches(pid) {
            (ManagedStatus::Running, Some(pid))
        } else {
            (ManagedStatus::Stale, None)
        }
    }

    fn verify_for_stop(&self, pid: u32) -> Result<bool> {
        if !self.helper.alive(pid) {
            return Ok(false);
        }
        if self.metadata_file.exists() && !self.identity_matches(pid) {
            return Err(SjrError::UnsafeProcess(format!(
                "Cannot verify watcher identity for PID {pid}"
            )));
        }
        if self.process_matches(pid) {
            return Ok(true);
        }
        if !self.helper.alive(pid) {
            return Ok(false);
        }
        Err(SjrError::UnsafeProcess(format!(
            "PID {pid} does not appear to be a managed watcher"
        )))
    }

    fn identity_matches(&self, pid: u32) -> bool {
        self.read_metadata()
            .is_some_and(|meta| verify_metadata(self.helper, &meta, pid) == IdentityState::Matching)
    }

    fn process_matches(&self, pid: u32) -> bool {
        if !self.helper.alive(pid) {
            return false;
        }
        let Ok(cmd_line) = self.helper.command_line(pid) else {
            return false;
        };
        if let Some(meta) = self.read_metadata()
            && let Some(recorded) = meta.command.as_deref()
            && !recorded.is_empty()
        {
            return cmd_line.contains(recorded);
        }
        // Fallback for legacy PID files without metadata
        cmd_line.contains("_watcher") || cmd_line.contains(" watcher")
    }

    fn read_pid(&self) -> Option<u32> {
        let text = fs::read_to_string(&self.pid_file).ok()?;
        let trimmed = text.trim();
        if !trimmed.chars().all(|c| c.is_ascii_digit()) || trimmed.is_empty() {
            return None;
        }
        let pid: u32 = trimmed.parse().ok()?;
        (pid > 0).then_some(pid)
    }

    fn read_metadata(&self) -> Option<ProcessMetadata> {
        if !self.metadata_file.is_file() {
            return None;
        }
        let raw = fs::read_to_string(&self.metadata_file).ok()?;
        let meta: ProcessMetadata = serde_json::from_str(&raw).ok()?;
        (meta.version == 1).then_some(meta)
    }

    fn clear_state_files(&self) {
        let _ = fs::remove_file(&self.pid_file);
        let _ = fs::remove_file(&self.metadata_file);
        let _ = fs::remove_file(&self.spec_file);
    }
}
