use std::collections::BTreeSet;
use std::process::Command;

/// Queries local TCP listening ports for a verified PID via `lsof`.
/// Returns:
/// - `Some(vec![...])` when `lsof` succeeded (empty if no listeners)
/// - `None` when `lsof` is unavailable or returned an error
pub fn query_listening_ports(pid: u32) -> Option<Vec<u16>> {
    let output = Command::new("lsof")
        .args([
            "-nP",
            "-a",
            "-p",
            &pid.to_string(),
            "-iTCP",
            "-sTCP:LISTEN",
            "-Fn",
        ])
        .output()
        .ok()?;

    if output.status.code() == Some(1) && output.stdout.is_empty() && output.stderr.is_empty() {
        return Some(Vec::new());
    }
    if !output.status.success() {
        return None;
    }

    let stdout = String::from_utf8_lossy(&output.stdout);
    Some(parse_lsof_ports(&stdout))
}

pub fn parse_lsof_ports(output: &str) -> Vec<u16> {
    let mut ports = BTreeSet::new();
    for raw_line in output.lines() {
        let line = raw_line.trim_end_matches(['\r', '\n']);
        let Some(rest) = line.strip_prefix('n') else {
            continue;
        };
        let rest = rest.strip_suffix(" (LISTEN)").unwrap_or(rest);
        // Ignore connected sockets (`->`) or lines with spaces
        if rest.contains('>') || rest.contains(' ') {
            continue;
        }
        if let Some((_, port_str)) = rest.rsplit_once(':')
            && let Ok(port) = port_str.parse::<u16>()
            && port >= 1
        {
            ports.insert(port);
        }
    }
    ports.into_iter().collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_ipv4_ipv6_and_deduplicates_ports() {
        let sample = "p1234\nf12\nn*:8080\nf13\nn[::1]:9000 (LISTEN)\nf14\nn127.0.0.1:8080\nf15\nn127.0.0.1:8080->127.0.0.1:54321\n";
        assert_eq!(parse_lsof_ports(sample), vec![8080, 9000]);
    }
}
