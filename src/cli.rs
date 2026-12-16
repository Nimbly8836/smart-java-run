use std::io::IsTerminal;
use std::path::{Path, PathBuf};
use std::process::Command;

use clap::{Parser, Subcommand, ValueEnum};

use crate::config::Config;
use crate::project::{Project, expand_path, relative_path};
use crate::registry::ProjectRegistry;
use crate::services::init::{self, InitOptions};
use crate::services::inspect::{self, InspectOptions};
use crate::services::list::{self, ListOptions, ProjectListItem, format_port_column};
use crate::services::logs::{self, LogsOptions};
use crate::services::restart::{self, RestartOptions};
use crate::services::start::{self, StartOptions};
use crate::services::status;
use crate::services::stop::{self, StopOptions};
use crate::services::{ServiceResponse, resolve_target_dir};

#[derive(Debug, Parser)]
#[command(
    name = "sjr",
    version,
    about = "Lightweight CLI and MCP server for running and managing Spring Boot applications"
)]
pub struct Cli {
    #[command(subcommand)]
    pub command: Option<Commands>,
}

#[derive(Debug, Clone, Copy, ValueEnum, PartialEq, Eq)]
pub enum OutputFormat {
    Text,
    Json,
}

#[derive(Debug, Subcommand)]
pub enum Commands {
    /// Start the Spring Boot jar
    Start {
        /// Optional project directory path or registered project name
        target: Option<String>,
        #[arg(short = 'd', long, conflicts_with = "foreground")]
        daemon: bool,
        #[arg(short = 'f', long, conflicts_with = "daemon")]
        foreground: bool,
        #[arg(short = 'r', long)]
        jrebel: bool,
        #[arg(short = 'w', long, conflicts_with = "no_watch")]
        watch: bool,
        #[arg(long = "no-watch", conflicts_with = "watch")]
        no_watch: bool,
        #[arg(short = 'p', long)]
        profile: Option<String>,
        #[arg(short = 'j', long)]
        jar: Option<String>,
        #[arg(short = 'm', long)]
        module: Option<String>,
        #[arg(long = "watch-backend")]
        watch_backend: Option<String>,
    },
    /// Stop the managed app and watcher
    Stop {
        /// Optional project directory path or registered project name
        target: Option<String>,
        #[arg(short = 'f', long)]
        force: bool,
    },
    /// Build, stop, and start the app
    Restart {
        /// Optional project directory path or registered project name
        target: Option<String>,
        #[arg(short = 'r', long)]
        jrebel: bool,
        #[arg(short = 'w', long, conflicts_with = "no_watch")]
        watch: bool,
        #[arg(long = "no-watch", conflicts_with = "watch")]
        no_watch: bool,
        #[arg(short = 'p', long)]
        profile: Option<String>,
        #[arg(short = 'j', long)]
        jar: Option<String>,
        #[arg(short = 'm', long)]
        module: Option<String>,
        #[arg(long = "watch-backend")]
        watch_backend: Option<String>,
    },
    /// List SJR projects, status, and ports (--global for all known projects)
    List {
        /// Optional directory to scan recursively (omitted with --global)
        path: Option<String>,
        #[arg(short = 'g', long = "global", short_alias = 'a', alias = "all")]
        global: bool,
        #[arg(short = 'r', long)]
        running: bool,
        #[arg(long)]
        prune: bool,
        #[arg(short = 'f', long, value_enum, default_value_t = OutputFormat::Text)]
        format: OutputFormat,
    },
    /// Shortcut for `sjr list --global`
    Ps {
        #[arg(short = 'r', long)]
        running: bool,
        #[arg(long)]
        prune: bool,
        #[arg(short = 'f', long, value_enum, default_value_t = OutputFormat::Text)]
        format: OutputFormat,
    },
    /// Show project, JAR, build, watch, and JRebel plan
    Inspect {
        /// Optional project directory path or registered project name
        target: Option<String>,
        #[arg(short = 'f', long, value_enum, default_value_t = OutputFormat::Text)]
        format: OutputFormat,
        #[arg(short = 'm', long)]
        module: Option<String>,
        #[arg(short = 'j', long)]
        jar: Option<String>,
        #[arg(long = "watch-backend")]
        watch_backend: Option<String>,
    },
    /// Show daemon status and listening TCP ports
    Status {
        /// Optional project directory path or registered project name
        target: Option<String>,
        #[arg(short = 'f', long, value_enum, default_value_t = OutputFormat::Text)]
        format: OutputFormat,
    },
    /// Show app or watcher logs
    Logs {
        /// Optional project directory path or registered project name
        target: Option<String>,
        /// Show watcher logs instead of app logs
        #[arg(short = 'w', long)]
        watch: bool,
        /// Show only the last N lines
        #[arg(short = 'n', long)]
        tail: Option<usize>,
        /// Filter log lines by level (case-insensitive)
        #[arg(short = 'l', long)]
        level: Option<String>,
        /// Follow log output continuously
        #[arg(short = 'f', long)]
        follow: bool,
    },
    /// Write a minimal sjr.toml
    Init {
        /// Optional target project directory
        target: Option<String>,
        #[arg(short = 'm', long, default_value = "smart")]
        mode: String,
        #[arg(short = 'f', long)]
        overwrite: bool,
    },
    /// Validate an existing sjr.toml (defaults are built-in)
    Update {
        /// Optional target project directory or registered project name
        target: Option<String>,
    },
    /// Show the smart-java-run version
    Version,
    /// Start the stdio MCP server
    Mcp,
    /// Internal native file watcher daemon
    #[command(name = "_watcher", hide = true)]
    InternalWatcher {
        #[arg(long)]
        spec: PathBuf,
    },
}

pub fn run(cli: Cli, start_dir: &Path, registry: &ProjectRegistry) -> i32 {
    let Some(command) = cli.command else {
        let mut cmd = <Cli as clap::CommandFactory>::command();
        let _ = cmd.print_help();
        println!();
        return 0;
    };

    match command {
        Commands::Version => {
            println!("smart-java-run {}", env!("CARGO_PKG_VERSION"));
            0
        }
        Commands::Mcp => {
            if let Err(err) = crate::mcp::run_stdio(registry) {
                eprintln!("{err}");
                return 1;
            }
            0
        }
        Commands::InternalWatcher { spec } => {
            if let Err(err) = crate::watcher::run_from_spec(&spec) {
                eprintln!("{err}");
                return 1;
            }
            0
        }
        Commands::Init {
            target,
            mode,
            overwrite,
        } => {
            let root = target
                .as_deref()
                .map(|t| expand_path(&start_dir.join(t)))
                .unwrap_or_else(|| expand_path(start_dir));
            let res = init::run(
                &root,
                &InitOptions {
                    mode,
                    dry_run: false,
                    confirm: overwrite,
                    overwrite,
                },
                registry,
            );
            if !res.ok {
                print_error(&res);
                return 1;
            }
            println!("Created sjr.toml");
            if root.join("mise.toml").is_file() || root.join(".mise.toml").is_file() {
                println!("\nmise task example:\n[tasks.run]\nrun = \"sjr start\"");
            }
            0
        }
        Commands::Update { target } => {
            let root = match resolve_target_dir(target.as_deref(), start_dir, registry) {
                Ok(p) => p,
                Err(err) => {
                    eprintln!("{err}");
                    return 1;
                }
            };
            let config_path = root.join("sjr.toml");
            if !config_path.is_file() {
                eprintln!("No sjr.toml found");
                return 1;
            }
            match Config::load(Some(&config_path), &root) {
                Ok(cfg) => {
                    let _ = registry.register(&root, Some(&cfg.app_name));
                    println!("sjr.toml is up to date (all unspecified keys use built-in defaults)");
                    0
                }
                Err(err) => {
                    eprintln!("{err}");
                    1
                }
            }
        }
        Commands::Start {
            target,
            daemon,
            foreground,
            jrebel,
            watch,
            no_watch,
            profile,
            jar,
            module,
            watch_backend,
        } => {
            let root = match resolve_target_dir(target.as_deref(), start_dir, registry) {
                Ok(p) => p,
                Err(err) => {
                    eprintln!("{err}");
                    return 1;
                }
            };
            let opts = StartOptions {
                daemon: if daemon {
                    Some(true)
                } else if foreground {
                    Some(false)
                } else {
                    None
                },
                watch: if watch {
                    Some(true)
                } else if no_watch {
                    Some(false)
                } else {
                    None
                },
                profile,
                jar,
                jrebel: if jrebel { Some(true) } else { None },
                module_selector: module,
                watch_backend,
                quiet_build: false,
                require_daemon: false,
            };
            let res = start::run(&root, &opts, registry);
            if !res.ok {
                print_error(&res);
                return 1;
            }
            if res.data["app"]["daemon"].as_bool() == Some(true) {
                let name = res.data["app"]["name"].as_str().unwrap_or("app");
                if let Some(pid) = res.data["app"]["pid"].as_u64() {
                    println!("Started {name} (pid {pid})");
                }
                if res.data["watch"]["started"].as_bool() == Some(true)
                    && let Some(wpid) = res.data["watch"]["pid"].as_u64()
                {
                    println!("Started watcher (pid {wpid})");
                }
            }
            0
        }
        Commands::Stop { target, force } => {
            let root = match resolve_target_dir(target.as_deref(), start_dir, registry) {
                Ok(p) => p,
                Err(err) => {
                    eprintln!("{err}");
                    return 1;
                }
            };
            if let Some(proj) = Project::find(&root)
                && let Ok(cfg) = Config::load(proj.config_path.as_deref(), &proj.root)
            {
                eprintln!("Stopping {} and watcher (if running)...", cfg.app_name);
            }
            let res = stop::run(
                &root,
                &StopOptions {
                    force,
                    confirm: true,
                    require_confirm: false,
                },
                registry,
            );
            if !res.ok {
                print_error(&res);
                return 1;
            }
            if res.data["watch"]["stopped"].as_bool() == Some(true) {
                println!("Stopped watcher");
            }
            let name = res.data["app"]["name"].as_str().unwrap_or("app");
            if res.data["app"]["stopped"].as_bool() == Some(true) {
                println!("Stopped {name}");
            } else {
                println!("Not running");
            }
            0
        }
        Commands::Restart {
            target,
            jrebel,
            watch,
            no_watch,
            profile,
            jar,
            module,
            watch_backend,
        } => {
            let root = match resolve_target_dir(target.as_deref(), start_dir, registry) {
                Ok(p) => p,
                Err(err) => {
                    eprintln!("{err}");
                    return 1;
                }
            };
            if let Some(proj) = Project::find(&root)
                && let Ok(cfg) = Config::load(proj.config_path.as_deref(), &proj.root)
            {
                if cfg.build == "auto" {
                    eprintln!("Building {} before restart...", cfg.app_name);
                }
                eprintln!("Stopping {} and watcher (if running)...", cfg.app_name);
            }
            let opts = RestartOptions {
                watch: if watch {
                    Some(true)
                } else if no_watch {
                    Some(false)
                } else {
                    None
                },
                profile,
                jar,
                jrebel: if jrebel { Some(true) } else { None },
                module_selector: module,
                watch_backend,
                confirm: true,
                require_confirm: false,
                quiet_build: false,
            };
            let res = restart::run(&root, &opts, registry);
            if !res.ok {
                print_error(&res);
                return 1;
            }
            let name = res.data["app"]["name"].as_str().unwrap_or("app");
            if let Some(pid) = res.data["app"]["pid"].as_u64() {
                println!("Restarted {name} (pid {pid})");
            }
            if res.data["watch"]["restarted"].as_bool() == Some(true)
                && let Some(wpid) = res.data["watch"]["pid"].as_u64()
            {
                println!("Started watcher (pid {wpid})");
            }
            0
        }
        Commands::List {
            path,
            global,
            running,
            prune,
            format,
        } => {
            if global && path.is_some() {
                eprintln!("list --global does not accept a directory argument");
                return 1;
            }
            let scope = path
                .as_deref()
                .map(|p| expand_path(&start_dir.join(p)))
                .unwrap_or_else(|| expand_path(start_dir));
            run_list_command(&scope, global, running, prune, format, registry)
        }
        Commands::Ps {
            running,
            prune,
            format,
        } => run_list_command(
            &expand_path(start_dir),
            true,
            running,
            prune,
            format,
            registry,
        ),
        Commands::Inspect {
            target,
            format,
            module,
            jar,
            watch_backend,
        } => {
            let root = match resolve_target_dir(target.as_deref(), start_dir, registry) {
                Ok(p) => p,
                Err(err) => {
                    eprintln!("{err}");
                    return 1;
                }
            };
            let res = inspect::run(
                &root,
                &InspectOptions {
                    module_selector: module,
                    explicit_jar: jar,
                    watch_backend,
                },
                registry,
            );
            if format == OutputFormat::Json {
                println!(
                    "{}",
                    serde_json::to_string_pretty(&res).unwrap_or_else(|_| "{}".to_string())
                );
                return if res.ok { 0 } else { 1 };
            }
            if !res.ok {
                print_error(&res);
                return 1;
            }
            print_inspection(&res);
            0
        }
        Commands::Status { target, format } => {
            let root = match resolve_target_dir(target.as_deref(), start_dir, registry) {
                Ok(p) => p,
                Err(err) => {
                    eprintln!("{err}");
                    return 1;
                }
            };
            let res = status::run(&root, registry);
            if format == OutputFormat::Json {
                println!(
                    "{}",
                    serde_json::to_string_pretty(&res).unwrap_or_else(|_| "{}".to_string())
                );
                return if res.ok { 0 } else { 1 };
            }
            if !res.ok {
                print_error(&res);
                return 1;
            }
            let app = &res.data["app"];
            println!("{}", app["status"].as_str().unwrap_or("unknown"));
            if let Some(pid) = app["pid"].as_u64() {
                println!("PID: {pid}");
                let ports_text = match &app["listening_ports"] {
                    serde_json::Value::Null => "unavailable (check lsof)".to_string(),
                    serde_json::Value::Array(arr) if arr.is_empty() => "none".to_string(),
                    serde_json::Value::Array(arr) => arr
                        .iter()
                        .filter_map(|v| v.as_u64().map(|n| n.to_string()))
                        .collect::<Vec<_>>()
                        .join(", "),
                    _ => "none".to_string(),
                };
                println!("Listening TCP ports: {ports_text}");
            }
            0
        }
        Commands::Logs {
            target,
            watch,
            tail,
            level,
            follow,
        } => {
            let root = match resolve_target_dir(target.as_deref(), start_dir, registry) {
                Ok(p) => p,
                Err(err) => {
                    eprintln!("{err}");
                    return 1;
                }
            };
            let log_target = if watch { "watch" } else { "app" };
            if follow {
                let tail_n = tail.unwrap_or(50);
                if tail_n == 0 {
                    eprintln!("--tail must be greater than 0");
                    return 1;
                }
                let (proj_root, log_path) =
                    match logs::resolve_log_path(&root, log_target, registry) {
                        Ok(pair) => pair,
                        Err(err) => {
                            eprintln!("{err}");
                            return 1;
                        }
                    };
                let status = Command::new("tail")
                    .args(["-n", &tail_n.to_string(), "-f"])
                    .arg(&log_path)
                    .current_dir(&proj_root)
                    .status();
                return status.ok().and_then(|s| s.code()).unwrap_or(1);
            }

            let res = logs::run(
                &root,
                &LogsOptions {
                    target: log_target.to_string(),
                    tail,
                    level,
                },
                registry,
            );
            if !res.ok {
                print_error(&res);
                return 1;
            }
            if let Some(lines) = res.data["lines"].as_array() {
                for line in lines {
                    if let Some(text) = line.as_str() {
                        println!("{text}");
                    }
                }
            }
            0
        }
    }
}

fn run_list_command(
    scope: &Path,
    global: bool,
    running_only: bool,
    prune: bool,
    format: OutputFormat,
    registry: &ProjectRegistry,
) -> i32 {
    let res = list::run(
        &ListOptions {
            project_root: Some(scope.to_path_buf()),
            global,
            running_only,
            prune,
        },
        registry,
    );

    if format == OutputFormat::Json {
        println!(
            "{}",
            serde_json::to_string_pretty(&res).unwrap_or_else(|_| "{}".to_string())
        );
        return if res.ok { 0 } else { 1 };
    }

    if !res.ok {
        print_error(&res);
        return 1;
    }

    for warning in &res.warnings {
        eprintln!("{warning}");
    }

    if prune
        && let Some(pruned) = res.data["pruned"].as_array()
        && !pruned.is_empty()
    {
        eprintln!("Pruned {} missing project(s)", pruned.len());
    }

    let items: Vec<ProjectListItem> =
        serde_json::from_value(res.data["projects"].clone()).unwrap_or_default();

    if items.is_empty() {
        if global {
            if running_only {
                println!("No running SJR projects found");
            } else {
                println!("No SJR projects found");
            }
        } else if running_only {
            println!("No running SJR projects found under {}", scope.display());
        } else {
            println!("No SJR projects found under {}", scope.display());
        }
        return if res.warnings.is_empty() { 0 } else { 1 };
    }

    let mut rows: Vec<[String; 7]> = Vec::with_capacity(items.len() + 1);
    rows.push([
        "NAME".into(),
        "STATUS".into(),
        "WATCH".into(),
        "PORT".into(),
        "PID".into(),
        "JAR".into(),
        "ROOT".into(),
    ]);
    for item in &items {
        let jar_display = item
            .jar
            .as_deref()
            .map(|j| relative_path(j, &item.root))
            .unwrap_or_else(|| "-".to_string());
        let root_display = if global {
            item.root.to_string_lossy().into_owned()
        } else {
            relative_path(&item.root, scope)
        };
        let pid_display = item
            .pid
            .map(|p| p.to_string())
            .unwrap_or_else(|| "-".to_string());
        rows.push([
            item.name.clone(),
            item.status.clone(),
            item.watch_status.clone(),
            format_port_column(item),
            pid_display,
            jar_display,
            root_display,
        ]);
    }

    print_table(&rows, std::io::stdout().is_terminal());
    if res.warnings.is_empty() { 0 } else { 1 }
}

fn print_table(rows: &[[String; 7]], aligned: bool) {
    if !aligned {
        for row in rows {
            println!("{}", row.join("\t"));
        }
        return;
    }

    let mut widths = [0usize; 7];
    for row in rows {
        for (idx, cell) in row.iter().enumerate() {
            widths[idx] = widths[idx].max(cell.chars().count());
        }
    }

    for row in rows {
        let mut line = String::new();
        for (idx, cell) in row.iter().enumerate() {
            line.push_str(cell);
            if idx < 6 {
                let pad = widths[idx].saturating_sub(cell.chars().count()) + 2;
                for _ in 0..pad {
                    line.push(' ');
                }
            }
        }
        println!("{line}");
    }
}

fn print_inspection(res: &ServiceResponse) {
    let data = &res.data;
    println!(
        "Project: {} ({})",
        data["project"]["root"].as_str().unwrap_or("-"),
        data["project"]["type"].as_str().unwrap_or("-")
    );
    println!(
        "Module: {}",
        data["selected_module"]["selector"].as_str().unwrap_or("-")
    );
    println!(
        "JAR: {} ({})",
        data["jars"]["selected"].as_str().unwrap_or("-"),
        data["jars"]["selection_reason"].as_str().unwrap_or("-")
    );
    let build_cmd = data["build"]["command"]
        .as_array()
        .map(|arr| {
            arr.iter()
                .filter_map(|v| v.as_str())
                .collect::<Vec<_>>()
                .join(" ")
        })
        .unwrap_or_default();
    println!("Build: {build_cmd}");
    println!(
        "Watch: {} / debounce={}s",
        data["watch"]["backend"].as_str().unwrap_or("-"),
        data["watch"]["debounce"].as_f64().unwrap_or(1.0)
    );
    let watch_kind = if data["watch"]["inferred"].as_bool() == Some(true) {
        "auto"
    } else {
        "configured"
    };
    let watch_count = data["watch"]["paths"]
        .as_array()
        .map(|a| a.len())
        .unwrap_or(0);
    println!("Watch paths ({watch_kind}): {watch_count}");
    println!(
        "JRebel mapping: {}",
        data["jrebel"]["mapping"].as_str().unwrap_or("disabled")
    );
    if let Some(agent) = data["jrebel"]["agent_path"].as_str() {
        println!("JRebel agent: {agent}");
    }
    for warning in &res.warnings {
        println!("Warning: {warning}");
    }
    let candidates_count = data["jars"]["candidates"]
        .as_array()
        .map(|a| a.len())
        .unwrap_or(0);
    println!("JAR candidates: {candidates_count}");
}

fn print_error(res: &ServiceResponse) {
    if let Some(err) = &res.error {
        eprintln!("{}", err.message);
    } else {
        eprintln!("Command failed");
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use clap::CommandFactory;

    #[test]
    fn cli_definition_has_no_flag_conflicts() {
        Cli::command().debug_assert();
    }

    #[test]
    fn parses_common_short_flags() {
        let logs = Cli::try_parse_from(["sjr", "logs", "-w", "-f", "-n", "100", "-l", "ERROR", "orders"])
            .expect("parse logs short flags");
        match logs.command {
            Some(Commands::Logs {
                target,
                watch,
                tail,
                level,
                follow,
            }) => {
                assert_eq!(target.as_deref(), Some("orders"));
                assert!(watch);
                assert!(follow);
                assert_eq!(tail, Some(100));
                assert_eq!(level.as_deref(), Some("ERROR"));
            }
            other => panic!("unexpected command: {other:?}"),
        }

        let start = Cli::try_parse_from([
            "sjr", "start", "-d", "-r", "-w", "-p", "dev", "-m", "api", "-j", "app.jar",
        ])
        .expect("parse start short flags");
        match start.command {
            Some(Commands::Start {
                daemon,
                jrebel,
                watch,
                profile,
                module,
                jar,
                ..
            }) => {
                assert!(daemon);
                assert!(jrebel);
                assert!(watch);
                assert_eq!(profile.as_deref(), Some("dev"));
                assert_eq!(module.as_deref(), Some("api"));
                assert_eq!(jar.as_deref(), Some("app.jar"));
            }
            other => panic!("unexpected command: {other:?}"),
        }

        let stop = Cli::try_parse_from(["sjr", "stop", "-f", "orders"]).expect("parse stop -f");
        assert!(matches!(
            stop.command,
            Some(Commands::Stop {
                target: Some(_),
                force: true
            })
        ));

        let ps = Cli::try_parse_from(["sjr", "ps", "-r", "-f", "json"]).expect("parse ps short flags");
        assert!(matches!(
            ps.command,
            Some(Commands::Ps {
                running: true,
                format: OutputFormat::Json,
                ..
            })
        ));
    }
}
