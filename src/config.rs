use std::collections::BTreeMap;
use std::fs;
use std::path::Path;

use crate::error::{Result, SjrError};

#[derive(Debug, Clone)]
pub struct Config {
    pub app_name: String,
    pub module_selector: Option<String>,
    pub jar: Option<String>,
    pub build: String,
    pub skip_tests: bool,
    pub daemon: Option<bool>,
    pub profiles: Option<String>,
    pub java_opts: Vec<String>,
    pub app_args: Vec<String>,
    pub env: BTreeMap<String, String>,
    pub jrebel_enabled: bool,
    pub jrebel_agent_path: Option<String>,
    pub pid_file: String,
    pub log_file: String,
    pub watch_enabled: bool,
    pub watch_backend: String,
    pub watch_command: Option<String>,
    pub watch_paths_configured: bool,
    pub watch_paths: Vec<String>,
    pub watch_debounce: f64,
    pub watch_pid_file: String,
    pub watch_log_file: String,
}

impl Config {
    pub fn load(config_path: Option<&Path>, project_root: &Path) -> Result<Self> {
        let default_name = project_root
            .file_name()
            .and_then(|n| n.to_str())
            .filter(|s| !s.is_empty())
            .unwrap_or("app")
            .to_string();

        let value = match config_path {
            Some(path) if path.is_file() => {
                let raw = fs::read_to_string(path)?;
                toml::from_str::<toml::Value>(&raw).map_err(|e| {
                    SjrError::Validation(format!("Invalid config {}: {}", path.display(), e))
                })?
            }
            _ => toml::Value::Table(toml::map::Map::new()),
        };

        Self::from_toml(&value, &default_name)
    }

    pub fn from_toml(root: &toml::Value, default_name: &str) -> Result<Self> {
        let table = root.as_table();
        let app = table.and_then(|t| t.get("app")).and_then(|v| v.as_table());
        let run = table.and_then(|t| t.get("run")).and_then(|v| v.as_table());
        let env_table = table.and_then(|t| t.get("env")).and_then(|v| v.as_table());
        let jrebel_val = table.and_then(|t| t.get("jrebel"));
        let paths = table
            .and_then(|t| t.get("paths"))
            .and_then(|v| v.as_table());
        let watch = table
            .and_then(|t| t.get("watch"))
            .and_then(|v| v.as_table());

        let app_name = optional_non_empty_string(app.and_then(|t| t.get("name")))
            .unwrap_or_else(|| default_name.to_string());
        let module_selector = optional_non_empty_string(app.and_then(|t| t.get("module")));
        let jar = optional_non_empty_string(app.and_then(|t| t.get("jar")));
        let build = optional_non_empty_string(app.and_then(|t| t.get("build")))
            .unwrap_or_else(|| "auto".to_string());
        let skip_tests = app
            .and_then(|t| t.get("skip_tests"))
            .and_then(|v| v.as_bool())
            .unwrap_or(true);

        let daemon = run.and_then(|t| t.get("daemon")).and_then(|v| v.as_bool());
        let profiles = optional_non_empty_string(run.and_then(|t| t.get("profiles")));
        let java_opts = split_options(run.and_then(|t| t.get("java_opts")))?;
        let app_args = split_options(run.and_then(|t| t.get("app_args")))?;

        let mut env = BTreeMap::new();
        if let Some(et) = env_table {
            for (k, v) in et {
                env.insert(k.clone(), toml_scalar_to_string(v));
            }
        }

        let (jrebel_enabled, jrebel_agent_path) = match jrebel_val {
            Some(toml::Value::Boolean(b)) => (*b, None),
            Some(toml::Value::Table(jt)) => (
                jt.get("enabled").and_then(|v| v.as_bool()).unwrap_or(false),
                optional_non_empty_string(jt.get("agent_path")),
            ),
            _ => (false, None),
        };

        let pid_file = optional_non_empty_string(paths.and_then(|t| t.get("pid_file")))
            .unwrap_or_else(|| ".sjr/app.pid".to_string());
        let log_file = optional_non_empty_string(paths.and_then(|t| t.get("log_file")))
            .unwrap_or_else(|| ".sjr/app.log".to_string());

        let watch_enabled = watch
            .and_then(|t| t.get("enabled"))
            .and_then(|v| v.as_bool())
            .unwrap_or(false);
        let watch_backend = optional_non_empty_string(watch.and_then(|t| t.get("backend")))
            .unwrap_or_else(|| "auto".to_string());
        let watch_command = optional_non_empty_string(watch.and_then(|t| t.get("command")));
        let watch_paths_configured = watch.is_some_and(|t| t.contains_key("paths"));
        let watch_paths = match watch.and_then(|t| t.get("paths")) {
            Some(toml::Value::Array(items)) => items
                .iter()
                .filter_map(|item| optional_non_empty_string(Some(item)))
                .collect(),
            Some(toml::Value::String(single)) if !single.is_empty() => vec![single.clone()],
            _ => vec![
                "src/main/java".to_string(),
                "src/main/resources".to_string(),
            ],
        };
        let watch_debounce = watch
            .and_then(|t| t.get("debounce"))
            .and_then(|v| v.as_float().or_else(|| v.as_integer().map(|i| i as f64)))
            .unwrap_or(1.0);
        let watch_pid_file = optional_non_empty_string(watch.and_then(|t| t.get("pid_file")))
            .unwrap_or_else(|| ".sjr/watch.pid".to_string());
        let watch_log_file = optional_non_empty_string(watch.and_then(|t| t.get("log_file")))
            .unwrap_or_else(|| ".sjr/watch.log".to_string());

        Ok(Self {
            app_name,
            module_selector,
            jar,
            build,
            skip_tests,
            daemon,
            profiles,
            java_opts,
            app_args,
            env,
            jrebel_enabled,
            jrebel_agent_path,
            pid_file,
            log_file,
            watch_enabled,
            watch_backend,
            watch_command,
            watch_paths_configured,
            watch_paths,
            watch_debounce,
            watch_pid_file,
            watch_log_file,
        })
    }

    pub fn render_minimal_template(project_name: &str) -> String {
        let escaped = project_name.replace('\\', "\\\\").replace('"', "\\\"");
        format!(
            r#"[app]
name = "{escaped}"

[run]
# profiles = "dev"
# java_opts = "-Xmx1g"
# app_args = "--server.port=8080"

[env]
# Overrides values from the project-root .env file.
# SPRING_PROFILES_ACTIVE = "dev"

[jrebel]
enabled = false
"#
        )
    }

    pub fn configured_port_from_args_or_env(&self) -> Option<String> {
        for (idx, arg) in self.app_args.iter().enumerate() {
            if let Some(val) = arg.strip_prefix("--server.port=") {
                let trimmed = val.trim();
                if !trimmed.is_empty() {
                    return Some(trimmed.to_string());
                }
            }
            if arg == "--server.port"
                && let Some(next) = self.app_args.get(idx + 1)
            {
                let trimmed = next.trim();
                if !trimmed.is_empty() {
                    return Some(trimmed.to_string());
                }
            }
        }
        self.env
            .get("SERVER_PORT")
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
    }
}

fn optional_non_empty_string(val: Option<&toml::Value>) -> Option<String> {
    let val = val?;
    let s = match val {
        toml::Value::String(s) => s.clone(),
        toml::Value::Integer(i) => i.to_string(),
        toml::Value::Float(f) => f.to_string(),
        toml::Value::Boolean(b) => b.to_string(),
        _ => return None,
    };
    if s.is_empty() { None } else { Some(s) }
}

fn toml_scalar_to_string(val: &toml::Value) -> String {
    match val {
        toml::Value::String(s) => s.clone(),
        toml::Value::Integer(i) => i.to_string(),
        toml::Value::Float(f) => f.to_string(),
        toml::Value::Boolean(b) => b.to_string(),
        other => other.to_string(),
    }
}

fn split_options(val: Option<&toml::Value>) -> Result<Vec<String>> {
    match val {
        None => Ok(Vec::new()),
        Some(toml::Value::String(s)) => {
            if s.trim().is_empty() {
                return Ok(Vec::new());
            }
            shlex::split(s).ok_or_else(|| {
                SjrError::Validation(format!("Invalid shell quoting in config option: {s}"))
            })
        }
        Some(toml::Value::Array(items)) => Ok(items
            .iter()
            .filter_map(|item| optional_non_empty_string(Some(item)))
            .collect()),
        _ => Ok(Vec::new()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    #[test]
    fn defaults_app_name_to_directory_name() {
        let cfg = Config::load(None, Path::new("/workspace/orders-service")).unwrap();
        assert_eq!(cfg.app_name, "orders-service");
        assert_eq!(cfg.build, "auto");
        assert!(cfg.skip_tests);
        assert_eq!(cfg.pid_file, ".sjr/app.pid");
        assert_eq!(cfg.watch_debounce, 1.0);
    }

    #[test]
    fn supports_top_level_jrebel_shortcut_and_shell_quoted_opts() {
        let raw = r#"
jrebel = true

[app]
name = "billing"

[run]
java_opts = '-Xmx1g "-Dgreeting=hello world"'
app_args = "--server.port=8081"

[env]
PORT = 9000
"#;
        let val: toml::Value = toml::from_str(raw).unwrap();
        let cfg = Config::from_toml(&val, "fallback").unwrap();
        assert_eq!(cfg.app_name, "billing");
        assert!(cfg.jrebel_enabled);
        assert_eq!(cfg.java_opts, vec!["-Xmx1g", "-Dgreeting=hello world"]);
        assert_eq!(cfg.env.get("PORT").map(String::as_str), Some("9000"));
        assert_eq!(
            cfg.configured_port_from_args_or_env().as_deref(),
            Some("8081")
        );
        let _ = PathBuf::from(".");
    }
}
