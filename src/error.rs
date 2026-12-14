use thiserror::Error;

#[derive(Debug, Error)]
pub enum SjrError {
    #[error("{0}")]
    NoProjectFound(String),

    #[error("{0}")]
    NoRunnableJar(String),

    #[error("{0}")]
    ModuleNotFound(String),

    #[error("{0}")]
    ConfigExists(String),

    #[error("{0}")]
    ConfirmRequired(String),

    #[error("{0}")]
    AlreadyRunning(String),

    #[error("{0}")]
    UnsafeProcess(String),

    #[error("{0}")]
    StopTimeout(String),

    #[error("{0}")]
    WatchPathInvalid(String),

    #[error("{0}")]
    WatchCommandUnavailable(String),

    #[error("{0}")]
    Validation(String),

    #[error("{0}")]
    Io(#[from] std::io::Error),
}

impl SjrError {
    pub fn code(&self) -> &'static str {
        match self {
            SjrError::NoProjectFound(_) => "NO_PROJECT_FOUND",
            SjrError::NoRunnableJar(_) => "NO_RUNNABLE_JAR",
            SjrError::ModuleNotFound(_) => "MODULE_NOT_FOUND",
            SjrError::ConfigExists(_) => "CONFIG_EXISTS",
            SjrError::ConfirmRequired(_) => "CONFIRM_REQUIRED",
            SjrError::AlreadyRunning(_) => "ALREADY_RUNNING",
            SjrError::UnsafeProcess(_) => "UNSAFE_PROCESS",
            SjrError::StopTimeout(_) => "STOP_TIMEOUT",
            SjrError::WatchPathInvalid(_) => "WATCH_PATH_INVALID",
            SjrError::WatchCommandUnavailable(_) => "WATCH_COMMAND_UNAVAILABLE",
            SjrError::Validation(_) => "VALIDATION_ERROR",
            SjrError::Io(_) => "IO_ERROR",
        }
    }
}

pub type Result<T> = std::result::Result<T, SjrError>;
