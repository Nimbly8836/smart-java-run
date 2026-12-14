use std::path::Path;

use crate::discovery::modules::ModuleInfo;
use crate::error::{Result, SjrError};
use crate::project::ProjectType;

pub fn build_command(root: &Path, skip_tests: bool) -> Option<Vec<String>> {
    if root.join("mvnw").is_file() {
        return Some(maven_command("./mvnw", "package", skip_tests));
    }
    if root.join("pom.xml").is_file() {
        return Some(maven_command("mvn", "package", skip_tests));
    }
    if root.join("gradlew").is_file() {
        return Some(gradle_command("./gradlew", "bootJar", skip_tests));
    }
    if root.join("build.gradle").is_file() || root.join("build.gradle.kts").is_file() {
        return Some(gradle_command("gradle", "bootJar", skip_tests));
    }
    None
}

pub fn watch_command(root: &Path, skip_tests: bool) -> Option<Vec<String>> {
    if root.join("mvnw").is_file() {
        return Some(maven_command("./mvnw", "compile", skip_tests));
    }
    if root.join("pom.xml").is_file() {
        return Some(maven_command("mvn", "compile", skip_tests));
    }
    if root.join("gradlew").is_file() {
        return Some(gradle_command("./gradlew", "classes", skip_tests));
    }
    if root.join("build.gradle").is_file() || root.join("build.gradle.kts").is_file() {
        return Some(gradle_command("gradle", "classes", skip_tests));
    }
    None
}

pub fn apply_module_command(
    command: Vec<String>,
    project_type: ProjectType,
    module: Option<&ModuleInfo>,
) -> Vec<String> {
    let Some(module) = module else {
        return command;
    };
    match project_type {
        ProjectType::Maven => {
            let mut out = command;
            out.push("-pl".to_string());
            out.push(module.selector.clone());
            out.push("-am".to_string());
            out
        }
        ProjectType::Gradle => command
            .into_iter()
            .map(|part| {
                if part == "bootJar" {
                    format!("{}:bootJar", module.selector)
                } else if part == "classes" {
                    format!("{}:classes", module.selector)
                } else {
                    part
                }
            })
            .collect(),
        ProjectType::Configured => command,
    }
}

pub fn resolve_watch_backend(
    project_type: ProjectType,
    configured: &str,
    override_backend: Option<&str>,
) -> Result<String> {
    let backend = override_backend.unwrap_or(configured);
    match backend {
        "auto" | "sjr_native" | "sjr_polling" => Ok("sjr_native".to_string()),
        "gradle_continuous" if project_type == ProjectType::Gradle => {
            Ok("gradle_continuous".to_string())
        }
        other => Err(SjrError::Validation(format!(
            "Watch backend '{other}' is not available for {} projects",
            project_type.as_str()
        ))),
    }
}

fn maven_command(executable: &str, goal: &str, skip_tests: bool) -> Vec<String> {
    let mut cmd = vec![executable.to_string(), goal.to_string()];
    if skip_tests {
        cmd.push("-DskipTests".to_string());
    }
    cmd
}

fn gradle_command(executable: &str, task: &str, skip_tests: bool) -> Vec<String> {
    let mut cmd = vec![executable.to_string(), task.to_string()];
    if skip_tests {
        cmd.push("-x".to_string());
        cmd.push("test".to_string());
    }
    cmd
}
