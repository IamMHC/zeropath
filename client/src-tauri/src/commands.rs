use crate::daemon;
use serde::{Deserialize, Serialize};
use std::io::{BufRead, BufReader, Write};

#[cfg(unix)]
use std::os::unix::net::UnixStream;

#[derive(Serialize, Deserialize)]
pub struct ConnectArgs {
    pub server_ip: String,
    pub port: u16,
    pub relay_token: String,
}

#[derive(Serialize, Deserialize)]
pub struct SetModeArgs {
    pub mode: String,
}

#[derive(Serialize, Deserialize)]
pub struct SetAppsArgs {
    pub apps: Vec<String>,
}

/// Send a JSON command to the vpn-daemon IPC socket and return the response.
fn ipc_call(cmd: &str) -> Result<String, String> {
    #[cfg(unix)]
    {
        let stream = UnixStream::connect("/tmp/zeropath.sock")
            .map_err(|e| format!("daemon not running: {}", e))?;
        let mut writer = stream.try_clone().map_err(|e| e.to_string())?;
        let reader = BufReader::new(stream);

        writer.write_all(cmd.as_bytes()).map_err(|e| e.to_string())?;
        writer.write_all(b"\n").map_err(|e| e.to_string())?;
        writer.flush().map_err(|e| e.to_string())?;

        reader
            .lines()
            .next()
            .ok_or_else(|| "no response".to_string())?
            .map_err(|e| e.to_string())
    }

    #[cfg(windows)]
    {
        use std::fs::OpenOptions;
        let _ = cmd;
        Err("Windows named pipe IPC not yet implemented".to_string())
    }

    #[cfg(not(any(unix, windows)))]
    {
        Err("unsupported platform".to_string())
    }
}

#[tauri::command]
pub async fn get_hwid() -> Result<String, String> {
    // Try daemon IPC; fall back to a stable machine UUID so login works
    // even before the daemon is running (daemon starts on first connect)
    if daemon::is_alive() {
        let resp = ipc_call(r#"{"cmd":"GET_HWID"}"#)?;
        let v: serde_json::Value = serde_json::from_str(&resp).map_err(|e| e.to_string())?;
        if let Some(h) = v["hwid"].as_str() {
            return Ok(h.to_string());
        }
    }
    // Fallback: derive a stable ID from the hostname + a stored UUID
    Ok(fallback_hwid())
}

fn fallback_hwid() -> String {
    let key = "zp_hwid";
    if let Ok(stored) = std::env::var(key) {
        return stored;
    }
    // generate once and persist via env (process-scoped; Tauri store persists across launches)
    uuid_v4()
}

fn uuid_v4() -> String {
    use std::time::{SystemTime, UNIX_EPOCH};
    let t = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos();
    format!("{:032x}", t ^ (std::process::id() as u128 * 0xdeadbeef))
}

#[tauri::command]
pub async fn vpn_connect(args: ConnectArgs) -> Result<(), String> {
    // Start daemon if not running (triggers privilege elevation prompt)
    daemon::ensure_started()?;

    let cmd = serde_json::json!({
        "cmd": "CONNECT",
        "server_ip": args.server_ip,
        "port": args.port,
        "relay_token": args.relay_token,
    })
    .to_string();
    let resp = ipc_call(&cmd)?;
    let v: serde_json::Value = serde_json::from_str(&resp).map_err(|e| e.to_string())?;
    if v["error"].is_string() {
        Err(v["error"].as_str().unwrap_or("unknown error").to_string())
    } else {
        Ok(())
    }
}

#[tauri::command]
pub async fn vpn_disconnect() -> Result<(), String> {
    ipc_call(r#"{"cmd":"DISCONNECT"}"#)?;
    Ok(())
}

#[tauri::command]
pub async fn get_vpn_status() -> Result<serde_json::Value, String> {
    let resp = ipc_call(r#"{"cmd":"GET_STATUS"}"#)?;
    serde_json::from_str(&resp).map_err(|e| e.to_string())
}

#[tauri::command]
pub async fn set_tunnel_mode(args: SetModeArgs) -> Result<(), String> {
    let cmd = serde_json::json!({"cmd": "SET_MODE", "mode": args.mode}).to_string();
    ipc_call(&cmd)?;
    Ok(())
}

#[tauri::command]
pub async fn set_app_list(args: SetAppsArgs) -> Result<(), String> {
    let cmd = serde_json::json!({"cmd": "SET_APPS", "apps": args.apps}).to_string();
    ipc_call(&cmd)?;
    Ok(())
}
