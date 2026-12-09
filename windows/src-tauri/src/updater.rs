//! Finds, verifies and installs new versions, as Sparkle does on the Mac. A new version found as
//! the app opens is downloaded quietly, its signature checked, and installed when the app quits,
//! so nothing running in a terminal is cut short. A copy built from source (version 0.0.0) never
//! updates itself.

use std::sync::Mutex;
use tauri::{AppHandle, Manager};
use tauri_plugin_updater::{Update, UpdaterExt};

/// A downloaded update waiting for the app to quit.
#[derive(Default)]
pub struct Pending(pub Mutex<Option<(Update, Vec<u8>)>>);

fn updates_itself(app: &AppHandle) -> bool {
    app.package_info().version.to_string() != "0.0.0"
}

/// Looks for a new version and downloads it, to install at quit.
pub fn check_on_launch(app: AppHandle) {
    if !updates_itself(&app) {
        return;
    }
    tauri::async_runtime::spawn(async move {
        let Ok(updater) = app.updater() else { return };
        let Ok(Some(update)) = updater.check().await else { return };
        if let Ok(bytes) = update.download(|_, _| {}, || {}).await {
            *app.state::<Pending>().0.lock().unwrap() = Some((update, bytes));
        }
    });
}

/// Installs a downloaded update as the app quits. On Windows the installer takes over from here.
pub fn install_pending(app: &AppHandle) {
    if let Some((update, bytes)) = app.state::<Pending>().0.lock().unwrap().take() {
        let _ = update.install(bytes);
    }
}

/// Check for Updates…: the new version's number, or None when this is the newest.
#[tauri::command]
pub async fn check_for_updates(app: AppHandle) -> Result<Option<String>, String> {
    if !updates_itself(&app) {
        return Err("A copy built from source doesn't update itself.".into());
    }
    if let Some((update, _)) = app.state::<Pending>().0.lock().unwrap().as_ref() {
        return Ok(Some(update.version.clone()));
    }
    let update = app.updater().map_err(|e| e.to_string())?.check().await.map_err(|e| e.to_string())?;
    Ok(update.map(|u| u.version))
}

/// Installs the new version now and starts it.
#[tauri::command]
pub async fn install_update(app: AppHandle) -> Result<(), String> {
    let pending = app.state::<Pending>().0.lock().unwrap().take();
    match pending {
        Some((update, bytes)) => update.install(bytes).map_err(|e| e.to_string())?,
        None => {
            let update = app.updater().map_err(|e| e.to_string())?.check().await.map_err(|e| e.to_string())?;
            let update = update.ok_or("This is the newest version.")?;
            update.download_and_install(|_, _| {}, || {}).await.map_err(|e| e.to_string())?;
        }
    }
    app.restart();
}
