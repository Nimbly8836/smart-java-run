use std::thread;
use std::time::Duration;

use crate::error::{Result, SjrError};
use crate::process::identity::{ProcessHelper, Signal};

pub const DEFAULT_TIMEOUT_SECS: f64 = 10.0;
pub const FORCE_TIMEOUT_SECS: f64 = 2.0;

pub struct ProcessShutdown<'a> {
    helper: &'a dyn ProcessHelper,
    sleep_interval: Duration,
    stop_checks: Option<usize>,
    pgroup: bool,
}

impl<'a> ProcessShutdown<'a> {
    pub fn new(helper: &'a dyn ProcessHelper, pgroup: bool) -> Self {
        Self {
            helper,
            sleep_interval: Duration::from_millis(100),
            stop_checks: None,
            pgroup,
        }
    }

    pub fn with_timing(
        helper: &'a dyn ProcessHelper,
        sleep_interval: Duration,
        stop_checks: Option<usize>,
        pgroup: bool,
    ) -> Self {
        Self {
            helper,
            sleep_interval,
            stop_checks,
            pgroup,
        }
    }

    pub fn call<F>(&self, pid: u32, force: bool, name: &str, mut verify_identity: F) -> Result<()>
    where
        F: FnMut() -> Result<bool>,
    {
        if self.signal_and_wait(Signal::Term, pid, DEFAULT_TIMEOUT_SECS)? {
            return Ok(());
        }

        if !force {
            return Err(SjrError::StopTimeout(format!(
                "{name} (PID {pid}) is still running; stop timed out (use sjr stop --force)"
            )));
        }

        // Re-verify process identity before escalating to SIGKILL in case PID was recycled.
        if !verify_identity()? {
            return Ok(());
        }

        if self.signal_and_wait(Signal::Kill, pid, FORCE_TIMEOUT_SECS)? {
            return Ok(());
        }

        Err(SjrError::StopTimeout(format!(
            "{name} (PID {pid}) is still running after KILL; stop timed out"
        )))
    }

    fn signal_and_wait(&self, signal: Signal, pid: u32, timeout_secs: f64) -> Result<bool> {
        self.helper.kill(signal, pid, self.pgroup)?;
        let checks = self.stop_checks.unwrap_or_else(|| {
            let secs = self.sleep_interval.as_secs_f64();
            if secs > 0.0 {
                (timeout_secs / secs).ceil() as usize
            } else {
                1
            }
        });

        for _ in 0..checks {
            if !self.helper.alive(pid) {
                return Ok(true);
            }
            if !self.sleep_interval.is_zero() {
                thread::sleep(self.sleep_interval);
            }
        }
        Ok(!self.helper.alive(pid))
    }
}
