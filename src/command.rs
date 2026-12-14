use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use crate::error::{Result, SjrError};

pub fn build_java_command(
    jar: &Path,
    java_opts: &[String],
    app_args: &[String],
    profile: Option<&str>,
    jrebel_agent: Option<&Path>,
    env: &BTreeMap<String, String>,
) -> Result<Vec<String>> {
    let mut cmd = vec![resolve_java(env)];
    if let Some(agent) = jrebel_agent {
        cmd.push(jrebel_argument(agent)?);
    }
    cmd.extend(java_opts.iter().cloned());
    cmd.push("-jar".to_string());
    cmd.push(jar.to_string_lossy().into_owned());

    if let Some(profile) = profile.map(str::trim).filter(|s| !s.is_empty())
        && !spring_profile_set(app_args)
    {
        cmd.push(format!("--spring.profiles.active={profile}"));
    }

    cmd.extend(app_args.iter().cloned());
    Ok(cmd)
}

fn spring_profile_set(app_args: &[String]) -> bool {
    app_args
        .iter()
        .any(|arg| arg == "--spring.profiles.active" || arg.starts_with("--spring.profiles.active="))
}

pub fn resolve_java(env: &BTreeMap<String, String>) -> String {
    if let Some(java_home) = env
        .get("JAVA_HOME")
        .map(String::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        let candidate = PathBuf::from(java_home).join("bin").join("java");
        if is_executable(&candidate) {
            return candidate.to_string_lossy().into_owned();
        }
    }

    if let Some(path_var) = env.get("PATH")
        && let Some(found) = find_in_path("java", path_var)
    {
        return found.to_string_lossy().into_owned();
    }

    if let Ok(output) = Command::new("mise")
        .args(["which", "java"])
        .stderr(Stdio::null())
        .output()
        && output.status.success()
    {
        let mise_java = String::from_utf8_lossy(&output.stdout).trim().to_string();
        if !mise_java.is_empty() && is_executable(Path::new(&mise_java)) {
            return mise_java;
        }
    }

    "java".to_string()
}

fn find_in_path(binary: &str, path_var: &str) -> Option<PathBuf> {
    for dir in std::env::split_paths(path_var) {
        let candidate = dir.join(binary);
        if is_executable(&candidate) {
            return Some(candidate);
        }
    }
    None
}

#[cfg(unix)]
fn is_executable(path: &Path) -> bool {
    use std::os::unix::fs::PermissionsExt;
    path.is_file()
        && path
            .metadata()
            .is_ok_and(|m| m.permissions().mode() & 0o111 != 0)
}

#[cfg(not(unix))]
fn is_executable(path: &Path) -> bool {
    path.is_file()
}

pub fn jrebel_argument(agent: &Path) -> Result<String> {
    let ext = agent
        .extension()
        .and_then(|e| e.to_str())
        .map(str::to_ascii_lowercase)
        .unwrap_or_default();
    let path_str = agent.to_string_lossy();
    match ext.as_str() {
        "jar" => Ok(format!("-javaagent:{path_str}")),
        "dylib" | "so" | "dll" => Ok(format!("-agentpath:{path_str}")),
        _ => Err(SjrError::Validation(format!(
            "Unsupported JRebel agent path '{path_str}'. Use a .jar, .dylib, .so, or .dll agent."
        ))),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn builds_command_with_native_agent_profile_and_args() {
        let env = BTreeMap::new();
        let cmd = build_java_command(
            Path::new("/app/demo.jar"),
            &["-Xmx1g".to_string()],
            &["--server.port=8080".to_string()],
            Some("dev"),
            Some(Path::new("/tools/libjrebel64.dylib")),
            &env,
        )
        .unwrap();

        assert!(cmd.contains(&"-agentpath:/tools/libjrebel64.dylib".to_string()));
        assert!(cmd.contains(&"-Xmx1g".to_string()));
        assert!(cmd.contains(&"-jar".to_string()));
        assert!(cmd.contains(&"/app/demo.jar".to_string()));
        assert!(cmd.contains(&"--spring.profiles.active=dev".to_string()));
        assert!(cmd.contains(&"--server.port=8080".to_string()));
    }
}
