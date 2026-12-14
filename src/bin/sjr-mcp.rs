use smart_java_run::mcp;
use smart_java_run::registry::ProjectRegistry;

fn main() {
    let registry = ProjectRegistry::open_default();
    if let Err(err) = mcp::run_stdio(&registry) {
        eprintln!("{err}");
        std::process::exit(1);
    }
}
