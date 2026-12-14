use std::path::PathBuf;

use clap::Parser;
use smart_java_run::cli::{self, Cli};
use smart_java_run::registry::ProjectRegistry;

fn main() {
    let parsed = Cli::parse();
    let start_dir = std::env::current_dir().unwrap_or_else(|_| PathBuf::from("."));
    let registry = ProjectRegistry::open_default();
    let exit_code = cli::run(parsed, &start_dir, &registry);
    std::process::exit(exit_code);
}
