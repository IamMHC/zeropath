use std::os::unix::io::FromRawFd;
use std::time::Duration;

#[cfg(unix)]
use std::os::unix::net::UnixStream;

pub const SOCK: &str = "/tmp/zeropath.sock";

pub fn is_alive() -> bool {
    #[cfg(unix)]
    {
        UnixStream::connect(SOCK).is_ok()
    }
    #[cfg(not(unix))]
    {
        false
    }
}

/// Ensure daemon is running, spawning it with privilege elevation if needed.
pub fn ensure_started() -> Result<(), String> {
    if is_alive() {
        return Ok(());
    }
    let bin = find_binary()?;
    spawn_elevated(&bin)?;
    // Poll up to 5s for IPC socket
    for _ in 0..50 {
        std::thread::sleep(Duration::from_millis(100));
        if is_alive() {
            return Ok(());
        }
    }
    Err("daemon launched but IPC socket not available".into())
}

pub fn stop() {
    #[cfg(unix)]
    {
        let _ = std::process::Command::new("pkill")
            .args(["-f", "zeropath-daemon"])
            .output();
    }
    #[cfg(windows)]
    {
        let _ = std::process::Command::new("taskkill")
            .args(["/F", "/IM", "zeropath-daemon.exe"])
            .output();
    }
}

fn find_binary() -> Result<String, String> {
    let exe = std::env::current_exe().map_err(|e| e.to_string())?;
    let exe_dir = exe.parent().ok_or("no parent dir")?;

    // Bundled: next to the app binary (production)
    let bundled = exe_dir.join("zeropath-daemon");
    if bundled.exists() {
        return Ok(bundled.to_string_lossy().into());
    }

    // Dev/bundle: walk up from exe location to find bin/zeropath-daemon
    let mut p = exe_dir.to_path_buf();
    for _ in 0..12 {
        let candidate = p.join("bin/zeropath-daemon");
        if candidate.exists() {
            return Ok(candidate.canonicalize().unwrap_or(candidate).to_string_lossy().into());
        }
        if !p.pop() {
            break;
        }
    }

    Err("zeropath-daemon binary not found — run `make build-core` first".into())
}

#[cfg(target_os = "macos")]
fn spawn_elevated(bin: &str) -> Result<(), String> {
    // Daemon needs root to create utun interfaces. Use osascript for elevation.
    let script = format!(
        "do shell script \"nohup {} > /tmp/zeropath-daemon.log 2>&1 &\" with administrator privileges",
        bin.replace('"', "\\\"")
    );
    std::process::Command::new("osascript")
        .args(["-e", &script])
        .output()
        .map_err(|e| format!("osascript failed: {e}"))?;
    Ok(())
}

#[cfg(target_os = "linux")]
fn spawn_elevated(bin: &str) -> Result<(), String> {
    std::process::Command::new("pkexec")
        .arg(bin)
        .spawn()
        .map_err(|e| format!("pkexec failed: {e}"))?;
    Ok(())
}

#[cfg(windows)]
fn spawn_elevated(bin: &str) -> Result<(), String> {
    // Spawn directly; the app manifest requests highest available privilege
    std::process::Command::new(bin)
        .spawn()
        .map(|_| ())
        .map_err(|e| format!("spawn failed: {e}"))
}
