mod commands;
mod daemon;

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .plugin(tauri_plugin_store::Builder::new().build())
        .invoke_handler(tauri::generate_handler![
            commands::get_hwid,
            commands::vpn_connect,
            commands::vpn_disconnect,
            commands::get_vpn_status,
            commands::set_tunnel_mode,
            commands::set_app_list,
        ])
        .on_window_event(|_window, event| {
            if let tauri::WindowEvent::Destroyed = event {
                daemon::stop();
            }
        })
        .run(tauri::generate_context!())
        .expect("error while running tauri application");
}
