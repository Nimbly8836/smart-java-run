use std::collections::BTreeMap;
use std::fs::{self, File};
use std::path::{Path, PathBuf};

use serde::Serialize;

use crate::error::{Result, SjrError};
use crate::process::ManagedStatus;
use crate::process::identity::{
    IdentityState, ProcessHelper, ProcessMetadata, Signal, SystemProcessHelper, build_metadata,
    verify_metadata,
};
use crate::process::ports::query_listening_ports;
use crate::process::shutdown::ProcessShutdown;
use crate::project::expand_path;

#[derive(Debug, Clone, Serialize)]
pub struct AppStatusDetails {
    pub status: ManagedStatus,
    pub pid: Option<u32>,
    pub listening_ports: Option<Vec<u16>>,
    pub log_path: PathBuf,
    pub jar: Option<PathBuf>,
}

pub struct AppManager<'a> {
    root: PathBuf,
    pid_file: PathBuf,
    log_path: PathBuf,
    jar: Option<PathBuf>,
    jar_file: PathBuf,
    metadata_file: PathBuf,
    helper: &'a dyn ProcessHelper,
}

impl AppManager<'static> {
    pub fn system(root: &Path, pid_file: &str, log_file: &str, jar: Option<PathBuf>) -> Self {
        static HELPER: SystemProcessHelper = SystemProcessHelper;
        Self::new(root, pid_file, log_file, jar, &HELPER)
    }
}

impl<'a> AppManager<'a> {
    pub fn new(
        root: &Path,
        pid_file: &str,
        log_file: &str,
        jar: Option<PathBuf>,
        helper: &'a dyn ProcessHelper,
    ) -> Self {
        let root_path = expand_path(root);
        let pid_path = resolve_in_root(&root_path, pid_file);
        let log_path = resolve_in_root(&root_path, log_file);
        let jar_path = jar.map(|j| resolve_path_in_root(&root_path, &j));
        let jar_file = append_ext(&pid_path, ".jar");
        let metadata_file = append_ext(&pid_path, ".meta");

        Self {
            root: root_path,
            pid_file: pid_path,
            log_path,
            jar: jar_path,
            jar_file,
            metadata_file,
            helper,
        }
    }

    pub fn log_path(&self) -> &Path {
        &self.log_path
    }

    pub fn recorded_jar(&self) -> Option<PathBuf> {
        let raw = fs::read_to_string(&self.jar_file).ok()?;
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            None
        } else {
            Some(PathBuf::from(trimmed))
        }
    }

    pub fn running(&self) -> bool {
        self.status() == ManagedStatus::Running
    }

    pub fn status(&self) -> ManagedStatus {
        self.managed_status().0
    }

    pub fn status_details(&self) -> AppStatusDetails {
        let (status, pid) = self.managed_status();
        let listening_ports = match pid {
            Some(p) => query_listening_ports(p),
            None => Some(Vec::new()),
        };
        let effective_jar = if status == ManagedStatus::Running {
            self.recorded_jar().or_else(|| self.jar.clone())
        } else {
            self.jar.clone()
        };

        AppStatusDetails {
            status,
            pid,
            listening_ports,
            log_path: self.log_path.clone(),
            jar: effective_jar,
        }
    }

    pub fn start_daemon(&self, command: &[String], env: &BTreeMap<String, String>) -> Result<u32> {
        match self.status() {
            ManagedStatus::Running => {
                return Err(SjrError::AlreadyRunning(
                    "Process already running".to_string(),
                ));
            }
            ManagedStatus::Unknown => {
                return Err(SjrError::UnsafeProcess(
                    "Cannot verify managed process identity".to_string(),
                ));
            }
            ManagedStatus::Stale => self.clear_state_files(),
            ManagedStatus::Stopped => {}
        }

        if let Some(parent) = self.pid_file.parent() {
            fs::create_dir_all(parent)?;
        }
        if let Some(parent) = self.log_path.parent() {
            fs::create_dir_all(parent)?;
        }

        let log_file = File::create(&self.log_path)?;
        let new_managed_jar = jar_from_command(command, &self.root).or_else(|| self.jar.clone());
        let _ = fs::remove_file(&self.jar_file);
        if let Some(ref jar) = new_managed_jar {
            fs::write(&self.jar_file, jar.to_string_lossy().as_bytes())?;
        }

        let pid = self
            .helper
            .spawn_daemon(command, log_file, &self.root, env)?;

        let write_result: Result<()> = (|| {
            if let Some(ref jar) = new_managed_jar
                && let Some(meta) = build_metadata(
                    self.helper,
                    pid,
                    jar.to_string_lossy().into_owned(),
                    None,
                    None,
                )
            {
                let json = serde_json::to_string(&meta).map_err(std::io::Error::other)?;
                fs::write(&self.metadata_file, json)?;
            }
            fs::write(&self.pid_file, pid.to_string())?;
            Ok(())
        })();

        if let Err(err) = write_result {
            let _ = self.helper.kill(Signal::Term, pid, false);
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

        let shutdown = ProcessShutdown::new(self.helper, false);
        shutdown.call(pid, force, "App", || self.verify_for_stop(pid))?;
        self.clear_state_files();
        Ok(true)
    }

    fn managed_status(&self) -> (ManagedStatus, Option<u32>) {
        let Some(pid) = self.read_pid() else {
            let state = if self.pid_file.exists() {
                ManagedStatus::Stale
            } else {
                ManagedStatus::Stopped
            };
            return (state, None);
        };

        match self.process_state(pid).0 {
            ProcessCheck::Matching => (ManagedStatus::Running, Some(pid)),
            ProcessCheck::Unverifiable => (ManagedStatus::Unknown, None),
            ProcessCheck::Dead | ProcessCheck::Mismatched => (ManagedStatus::Stale, None),
        }
    }

    fn verify_for_stop(&self, pid: u32) -> Result<bool> {
        let (state, expected_jar) = self.process_state(pid);
        match state {
            ProcessCheck::Dead => Ok(false),
            ProcessCheck::Matching => Ok(true),
            ProcessCheck::Mismatched => Err(SjrError::UnsafeProcess(format!(
                "PID {pid} does not appear to be {}",
                expected_jar.unwrap_or_default()
            ))),
            ProcessCheck::Unverifiable => Err(SjrError::UnsafeProcess(format!(
                "Cannot verify managed process identity for PID {pid}"
            ))),
        }
    }

    fn process_state(&self, pid: u32) -> (ProcessCheck, Option<String>) {
        if !self.helper.alive(pid) {
            return (ProcessCheck::Dead, None);
        }

        let Some(expected_jar) = self.managed_jar() else {
            return (ProcessCheck::Unverifiable, None);
        };
        let expected_str = expected_jar.to_string_lossy().into_owned();

        if let Some(meta) = self.read_metadata() {
            match verify_metadata(self.helper, &meta, pid) {
                IdentityState::Matching => {}
                IdentityState::Mismatched => {
                    return (ProcessCheck::Mismatched, Some(expected_str));
                }
                IdentityState::Unverifiable => {
                    return (ProcessCheck::Unverifiable, Some(expected_str));
                }
            }
        } else if self.metadata_file.exists() {
            return (ProcessCheck::Unverifiable, Some(expected_str));
        }

        let Ok(cmd_line) = self.helper.command_line(pid) else {
            return (ProcessCheck::Unverifiable, Some(expected_str));
        };
        if cmd_line.trim().is_empty() {
            return (ProcessCheck::Unverifiable, Some(expected_str));
        }

        if cmd_line.contains(&expected_str) {
            (ProcessCheck::Matching, Some(expected_str))
        } else {
            (ProcessCheck::Mismatched, Some(expected_str))
        }
    }

    fn managed_jar(&self) -> Option<PathBuf> {
        self.recorded_jar().or_else(|| self.jar.clone())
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
        let _ = fs::remove_file(&self.jar_file);
        let _ = fs::remove_file(&self.metadata_file);
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ProcessCheck {
    Dead,
    Matching,
    Mismatched,
    Unverifiable,
}

fn jar_from_command(command: &[String], root: &Path) -> Option<PathBuf> {
    let idx = command.iter().position(|arg| arg == "-jar")?;
    let raw = command.get(idx + 1)?;
    Some(resolve_in_root(root, raw))
}

pub fn resolve_in_root(root: &Path, path: &str) -> PathBuf {
    resolve_path_in_root(root, Path::new(path))
}

pub fn resolve_path_in_root(root: &Path, path: &Path) -> PathBuf {
    if path.is_absolute() {
        expand_path(path)
    } else {
        expand_path(&root.join(path))
    }
}

pub fn append_ext(path: &Path, suffix: &str) -> PathBuf {
    let mut os = path.as_os_str().to_os_string();
    os.push(suffix);
    PathBuf::from(os)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;
    use tempfile::tempdir;

    struct FakeHelper {
        alive: Mutex<Vec<u32>>,
        commands: BTreeMap<u32, String>,
        token: Option<String>,
        kills: Mutex<Vec<(Signal, u32)>>,
    }

    impl ProcessHelper for FakeHelper {
        fn alive(&self, pid: u32) -> bool {
            self.alive.lock().unwrap().contains(&pid)
        }
        fn start_token(&self, _pid: u32) -> Option<String> {
            self.token.clone()
        }
        fn command_line(&self, pid: u32) -> Result<String> {
            Ok(self.commands.get(&pid).cloned().unwrap_or_default())
        }
        fn spawn_daemon(
            &self,
            _command: &[String],
            _log_file: File,
            _chdir: &Path,
            _env: &BTreeMap<String, String>,
        ) -> Result<u32> {
            self.alive.lock().unwrap().push(999);
            Ok(999)
        }
        fn kill(&self, signal: Signal, pid: u32, _pgroup: bool) -> Result<()> {
            self.kills.lock().unwrap().push((signal, pid));
            self.alive.lock().unwrap().retain(|&p| p != pid);
            Ok(())
        }
    }

    #[test]
    fn recognizes_ruby_written_pid_jar_and_meta_files() {
        let dir = tempdir().unwrap();
        let jar = dir.path().join("target/demo.jar");
        let sjr_dir = dir.path().join(".sjr");
        fs::create_dir_all(&sjr_dir).unwrap();
        fs::write(sjr_dir.join("app.pid"), "4242").unwrap();
        fs::write(
            sjr_dir.join("app.pid.jar"),
            jar.to_string_lossy().as_bytes(),
        )
        .unwrap();
        fs::write(
            sjr_dir.join("app.pid.meta"),
            format!(
                r#"{{"version":1,"pid":4242,"jar":"{}","start_token":"Sat Dec 12 10:00:00 2026"}}"#,
                jar.to_string_lossy()
            ),
        )
        .unwrap();

        let mut commands = BTreeMap::new();
        commands.insert(4242, format!("java -jar {}", jar.to_string_lossy()));
        let helper = FakeHelper {
            alive: Mutex::new(vec![4242]),
            commands,
            token: Some("Sat Dec 12 10:00:00 2026".to_string()),
            kills: Mutex::new(Vec::new()),
        };

        let mgr = AppManager::new(dir.path(), ".sjr/app.pid", ".sjr/app.log", None, &helper);
        assert_eq!(mgr.status(), ManagedStatus::Running);
        assert!(mgr.stop(false).unwrap());
        assert!(!sjr_dir.join("app.pid").exists());
    }
}
