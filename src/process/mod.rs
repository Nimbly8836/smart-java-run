pub mod app_manager;
pub mod global_scanner;
pub mod identity;
pub mod ports;
pub mod shutdown;
pub mod watch_manager;

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ManagedStatus {
    Running,
    Stopped,
    Stale,
    Unknown,
}

impl ManagedStatus {
    pub fn as_str(&self) -> &'static str {
        match self {
            ManagedStatus::Running => "running",
            ManagedStatus::Stopped => "stopped",
            ManagedStatus::Stale => "stale",
            ManagedStatus::Unknown => "unknown",
        }
    }
}
