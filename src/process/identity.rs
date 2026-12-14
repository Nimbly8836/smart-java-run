use std::collections::BTreeMap;
use std::fs::{self, File};
use std::path::Path;
use std::process::{Command, Stdio};

use serde::{Deserialize, Serialize};

use crate::error::{Result, SjrError};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Signal {
    Term,
    Kill,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum IdentityState {
    Matching,
    Mismatched,
    Unverifiable,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ProcessMetadata {
    pub version: u32,
    pub pid: u32,
    pub jar: String,
    pub start_token: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub command: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub backend: Option<String>,
}

pub trait ProcessHelper: Send + Sync {
    fn alive(&self, pid: u32) -> bool;
    fn start_token(&self, pid: u32) -> Option<String>;
    fn command_line(&self, pid: u32) -> Result<String>;
    fn spawn_daemon(
        &self,
        command: &[String],
        log_file: File,
        chdir: &Path,
        env: &BTreeMap<String, String>,
    ) -> Result<u32>;
    fn kill(&self, signal: Signal, pid: u32, pgroup: bool) -> Result<()>;
}

#[derive(Debug, Default, Clone, Copy)]
pub struct SystemProcessHelper;

impl SystemProcessHelper {
    fn proc_stat_fields(pid: u32) -> Option<Vec<String>> {
        let stat = fs::read_to_string(format!("/proc/{pid}/stat")).ok()?;
        let rparen = stat.rfind(')')?;
        let rest = stat.get(rparen + 2..)?;
        Some(rest.split_whitespace().map(str::to_string).collect())
    }

    fn ps_field(pid: u32, field: &str) -> Option<String> {
        let output = Command::new("ps")
            .args(["-ww", "-p", &pid.to_string(), "-o", &format!("{field}=")])
            .stderr(Stdio::null())
            .output()
            .ok()?;
        if !output.status.success() {
            return None;
        }
        let text = String::from_utf8_lossy(&output.stdout).trim().to_string();
        if text.is_empty() { None } else { Some(text) }
    }
}

impl ProcessHelper for SystemProcessHelper {
    fn alive(&self, pid: u32) -> bool {
        #[cfg(unix)]
        {
            let res = unsafe { libc::kill(pid as libc::pid_t, 0) };
            if res != 0 {
                let err = std::io::Error::last_os_error();
                if err.raw_os_error() == Some(libc::ESRCH) {
                    return false;
                }
                if err.raw_os_error() != Some(libc::EPERM) {
                    return false;
                }
            }
            let state = Self::proc_stat_fields(pid)
                .and_then(|f| f.first().cloned())
                .or_else(|| Self::ps_field(pid, "stat"))
                .unwrap_or_default();
            !state.starts_with('Z')
        }
        #[cfg(not(unix))]
        {
            let _ = pid;
            false
        }
    }

    fn start_token(&self, pid: u32) -> Option<String> {
        Self::proc_stat_fields(pid)
            .and_then(|fields| fields.get(19).cloned())
            .or_else(|| Self::ps_field(pid, "lstart"))
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
    }

    fn command_line(&self, pid: u32) -> Result<String> {
        let proc_cmdline = format!("/proc/{pid}/cmdline");
        if let Ok(bytes) = fs::read(&proc_cmdline) {
            let text = String::from_utf8_lossy(&bytes).replace('\0', " ");
            return Ok(text.trim().to_string());
        }
        Ok(Self::ps_field(pid, "command").unwrap_or_default())
    }

    fn spawn_daemon(
        &self,
        command: &[String],
        log_file: File,
        chdir: &Path,
        env: &BTreeMap<String, String>,
    ) -> Result<u32> {
        let (executable, args) = command
            .split_first()
            .ok_or_else(|| SjrError::Validation("Empty command".to_string()))?;
        let stderr_file = log_file.try_clone()?;

        let mut cmd = Command::new(executable);
        cmd.args(args)
            .current_dir(chdir)
            .stdin(Stdio::null())
            .stdout(Stdio::from(log_file))
            .stderr(Stdio::from(stderr_file))
            .envs(env);

        #[cfg(unix)]
        {
            use std::os::unix::process::CommandExt;
            cmd.process_group(0);
        }

        let child = cmd
            .spawn()
            .map_err(|e| SjrError::Validation(format!("Failed to spawn '{executable}': {e}")))?;
        Ok(child.id())
    }

    fn kill(&self, signal: Signal, pid: u32, pgroup: bool) -> Result<()> {
        #[cfg(unix)]
        {
            let sig = match signal {
                Signal::Term => libc::SIGTERM,
                Signal::Kill => libc::SIGKILL,
            };
            let target = if pgroup {
                -(pid as libc::pid_t)
            } else {
                pid as libc::pid_t
            };
            let res = unsafe { libc::kill(target, sig) };
            if res == 0 {
                return Ok(());
            }
            let err = std::io::Error::last_os_error();
            if err.raw_os_error() == Some(libc::ESRCH) {
                if pgroup {
                    // Fallback to signaling direct PID if process is not a group leader.
                    let direct = unsafe { libc::kill(pid as libc::pid_t, sig) };
                    if direct == 0 {
                        return Ok(());
                    }
                    let direct_err = std::io::Error::last_os_error();
                    if direct_err.raw_os_error() == Some(libc::ESRCH) {
                        return Ok(());
                    }
                    return Err(SjrError::Io(direct_err));
                }
                return Ok(());
            }
            Err(SjrError::Io(err))
        }
        #[cfg(not(unix))]
        {
            let _ = (signal, pid, pgroup);
            Err(SjrError::Validation(
                "Process signaling is only supported on Unix".to_string(),
            ))
        }
    }
}

pub fn build_metadata(
    helper: &dyn ProcessHelper,
    pid: u32,
    jar: String,
    command: Option<String>,
    backend: Option<String>,
) -> Option<ProcessMetadata> {
    let token = helper.start_token(pid)?;
    Some(ProcessMetadata {
        version: 1,
        pid,
        jar,
        start_token: token,
        command,
        backend,
    })
}

pub fn verify_metadata(
    helper: &dyn ProcessHelper,
    record: &ProcessMetadata,
    pid: u32,
) -> IdentityState {
    if record.version != 1 || record.pid != pid || record.start_token.trim().is_empty() {
        return IdentityState::Mismatched;
    }
    let Some(current_token) = helper.start_token(pid) else {
        return IdentityState::Unverifiable;
    };
    if current_token == record.start_token {
        IdentityState::Matching
    } else {
        IdentityState::Mismatched
    }
}
