use std::collections::BTreeMap;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, mpsc};
use std::time::{Duration, Instant};

use notify::{Event, RecommendedWatcher, RecursiveMode, Watcher as NotifyWatcher};

use crate::error::{Result, SjrError};
use crate::process::watch_manager::WatcherSpec;

const EXCLUDED_SEGMENTS: &[&str] = &["target", "build", ".sjr", ".git"];

pub fn run_from_spec(spec_path: &Path) -> Result<()> {
    let raw = std::fs::read_to_string(spec_path)?;
    let spec: WatcherSpec = serde_json::from_str(&raw).map_err(|e| {
        SjrError::Validation(format!("Invalid watcher spec {}: {e}", spec_path.display()))
    })?;
    let env: BTreeMap<String, String> = std::env::vars().collect();
    run_watcher(&spec.root, &spec.command, &spec.paths, spec.debounce_secs, &env, None)
}

pub fn run_watcher(
    root: &Path,
    command: &[String],
    paths: &[String],
    debounce_secs: f64,
    env: &BTreeMap<String, String>,
    stop_flag: Option<Arc<AtomicBool>>,
) -> Result<()> {
    if command.is_empty() {
        return Err(SjrError::Validation(
            "watcher command is required".to_string(),
        ));
    }

    let debounce = Duration::from_secs_f64(debounce_secs.max(0.05));
    let (tx, rx) = mpsc::channel::<notify::Result<Event>>();

    let mut watcher: RecommendedWatcher = notify::recommended_watcher(move |res| {
        let _ = tx.send(res);
    })
    .map_err(|e| SjrError::Validation(format!("Failed to initialize file watcher: {e}")))?;

    let mut watched_count = 0usize;
    for rel in paths {
        let abs = if Path::new(rel).is_absolute() {
            PathBuf::from(rel)
        } else {
            root.join(rel)
        };
        if abs.exists() {
            watcher
                .watch(&abs, RecursiveMode::Recursive)
                .map_err(|e| {
                    SjrError::Validation(format!(
                        "Failed to watch path '{}': {e}",
                        abs.display()
                    ))
                })?;
            watched_count += 1;
        }
    }

    println!(
        "[sjr-watch] watching {watched_count} source paths (native OS events, debounce {:.2}s)",
        debounce.as_secs_f64()
    );
    let _ = std::io::stdout().flush();

    let mut last_change: Option<Instant> = None;

    loop {
        if stop_flag
            .as_ref()
            .is_some_and(|flag| flag.load(Ordering::Relaxed))
        {
            break;
        }

        let wait_timeout = match last_change {
            Some(since) => {
                let elapsed = since.elapsed();
                if elapsed >= debounce {
                    Duration::from_millis(0)
                } else {
                    (debounce - elapsed).min(Duration::from_millis(250))
                }
            }
            None => Duration::from_millis(500),
        };

        match rx.recv_timeout(wait_timeout) {
            Ok(Ok(event)) => {
                if is_relevant_event(&event, root) {
                    last_change = Some(Instant::now());
                }
            }
            Ok(Err(err)) => {
                eprintln!("[sjr-watch] watcher error: {err}");
            }
            Err(mpsc::RecvTimeoutError::Timeout) => {}
            Err(mpsc::RecvTimeoutError::Disconnected) => break,
        }

        if let Some(since) = last_change
            && since.elapsed() >= debounce
        {
            last_change = None;
            run_compile(root, command, env);

            // Drain events that arrived during compilation; if any were relevant, schedule one follow-up compile.
            let mut changed_during_compile = false;
            while let Ok(res) = rx.try_recv() {
                if let Ok(event) = res
                    && is_relevant_event(&event, root)
                {
                    changed_during_compile = true;
                }
            }
            if changed_during_compile {
                last_change = Some(Instant::now());
            }
        }
    }

    Ok(())
}

fn is_relevant_event(event: &Event, root: &Path) -> bool {
    use notify::EventKind;
    match event.kind {
        EventKind::Create(_) | EventKind::Modify(_) | EventKind::Remove(_) => {}
        _ => return false,
    }
    if event.paths.is_empty() {
        return false;
    }
    event.paths.iter().any(|p| !is_ignored_path(p, root))
}

fn is_ignored_path(path: &Path, root: &Path) -> bool {
    let rel = path.strip_prefix(root).unwrap_or(path);
    rel.components().any(|c| {
        let seg = c.as_os_str().to_string_lossy();
        EXCLUDED_SEGMENTS.contains(&seg.as_ref())
    })
}

fn run_compile(root: &Path, command: &[String], env: &BTreeMap<String, String>) {
    println!("[sjr-watch] running {}", command.join(" "));
    let _ = std::io::stdout().flush();

    let Some((exe, args)) = command.split_first() else {
        return;
    };
    let status = Command::new(exe)
        .args(args)
        .current_dir(root)
        .envs(env)
        .stdin(Stdio::null())
        .status();

    match status {
        Ok(s) if s.success() => println!("[sjr-watch] compile succeeded"),
        Ok(_) => println!("[sjr-watch] compile failed"),
        Err(err) => println!("[sjr-watch] compile failed: {err}"),
    }
    let _ = std::io::stdout().flush();
}
