#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod activity;
mod appearance;
mod diagnostics;
mod lifecycle;
#[cfg(all(windows, feature = "ui-test", not(debug_assertions)))]
compile_error!("The UI test driver must never be included in a release build");
#[cfg(all(windows, feature = "ui-test"))]
mod native_verification;
mod process;
mod queries;
mod quota;
mod refresh;
mod sand;
mod settings;
mod snapshot_worker;
mod source_watch;
mod sync;
mod sync_state;
mod taskbar;
#[cfg(windows)]
mod taskbar_render;
mod updates;
mod workbuddy;

use serde::Serialize;
use std::{
    path::PathBuf,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc,
    },
    time::Duration,
};
use tauri::{
    menu::{Menu, MenuItem},
    tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent},
    Emitter, Manager,
};
use tauri_plugin_autostart::ManagerExt;
use tauri_plugin_clipboard_manager::ClipboardExt;
use tauri_plugin_opener::OpenerExt;
use tokenbar_helper::{ActivitySnapshot, RequestDetail, RequestSummary};
use tokio::sync::Mutex;

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct Dashboard {
    settings: settings::Settings,
    snapshot: Option<Arc<ActivitySnapshot>>,
    speeds: Arc<std::collections::BTreeMap<String, tokenbar_helper::speed::SpeedReport>>,
    credits: Option<Arc<workbuddy::Credits>>,
    workbuddy_connected: bool,
    workbuddy_loading: bool,
    workbuddy_status: String,
    update: Option<updates::Update>,
    update_status: String,
    quotas: quota::Quotas,
    refreshing: bool,
    error: Option<String>,
    memory_status: String,
    remote_snapshots: Arc<Vec<sync::Remote>>,
    sync_status: String,
}
impl Dashboard {
    fn credit_balance(&self) -> Option<f64> {
        self.credits.as_ref().map(|credits| credits.remaining)
    }
}

struct AppState {
    dashboard: Mutex<Dashboard>,
    refresh: refresh::Scheduler,
    portal: Mutex<workbuddy::portal::Client>,
    portal_action: Mutex<()>,
    portal_wakeup: tokio::sync::Notify,
    sand: sand::Controller,
    history: Mutex<Option<queries::History>>,
    update_lock: Mutex<()>,
    publish_lock: Mutex<()>,
    receiver: Mutex<Option<tokio::process::Child>>,
    pinned: AtomicBool,
    settings_requested: AtomicBool,
    exiting: AtomicBool,
    panel_creation: Mutex<()>,
    settings_bounds: lifecycle::SettingsWindowBounds,
    taskbar: taskbar::Controller,
    panel_platform: std::sync::Mutex<String>,
    dir: PathBuf,
    helper: PathBuf,
}

fn state(app: &tauri::AppHandle) -> Arc<AppState> {
    app.state::<Arc<AppState>>().inner().clone()
}
fn show(app: &tauri::AppHandle) {
    let handle = app.clone();
    lifecycle::with_panel(app, move |window| show_panel(&handle, &window, None));
}
fn show_settings(app: &tauri::AppHandle) {
    state(app).settings_requested.store(true, Ordering::Release);
    let owner = app.clone();
    lifecycle::with_panel(app, move |window| {
        show_panel(&owner, &window, None);
        // On a new WebView the JS listener may still be loading. Its startup read
        // consumes this same request, so the menu action is delivered exactly once.
        let _ = owner.emit_to("main", "open-settings", ());
    });
}

#[tauri::command]
fn consume_settings_request(app: tauri::AppHandle) -> bool {
    state(&app).settings_requested.swap(false, Ordering::AcqRel)
}
fn show_panel(
    app: &tauri::AppHandle,
    window: &tauri::WebviewWindow,
    anchor: Option<taskbar::Rect>,
) {
    let was_hidden = window.is_visible().is_ok_and(|visible| !visible);
    if anchor.is_some() {
        restore_panel_bounds(app, window);
    }
    let origin = lifecycle::fit_panel(window, anchor).ok().flatten();
    let shown = window.show().is_ok();
    let _ = window.set_focus();
    diagnostics::record("panel-opened", serde_json::json!({"shown":shown}));
    let entry_origin = (was_hidden && shown).then(|| origin.unwrap_or([0.5, 1.0]));
    let _ = app.emit_to("main", "panel-opened", entry_origin);
    if get_active_platform(app.clone()) == "workbuddy" {
        state(app).portal_wakeup.notify_one();
    }
}

fn restore_panel_bounds(app: &tauri::AppHandle, window: &tauri::WebviewWindow) {
    if let Err(error) = state(app).settings_bounds.restore(window) {
        diagnostics::record(
            "settings-bounds-restore-failed",
            serde_json::json!({"error":error.to_string()}),
        );
    }
}

fn panel_closed(app: &tauri::AppHandle) {
    state(app).sand.clear();
    if let Some(window) = app.get_webview_window("main") {
        restore_panel_bounds(app, &window);
    }
    let _ = app.emit_to("main", "panel-closed", ());
}

async fn panel_action(
    window: tauri::WebviewWindow,
    action: impl FnOnce(&tauri::WebviewWindow) -> tauri::Result<()> + Send + 'static,
) -> Result<(), String> {
    let (reply, result) = tokio::sync::oneshot::channel();
    let panel = window.clone();
    window
        .run_on_main_thread(move || {
            let _ = reply.send(action(&panel).map_err(|error| error.to_string()));
        })
        .map_err(|error| error.to_string())?;
    result.await.map_err(|error| error.to_string())?
}

#[tauri::command]
async fn set_settings_window(window: tauri::WebviewWindow, open: bool) -> Result<(), String> {
    panel_action(window, move |panel| {
        let state = state(panel.app_handle());
        if open {
            state.settings_bounds.expand(panel)
        } else {
            state.settings_bounds.restore(panel)
        }
    })
    .await
}

#[tauri::command]
async fn hide_panel(window: tauri::WebviewWindow) -> Result<(), String> {
    panel_action(window, |panel| {
        panel.hide()?;
        panel_closed(panel.app_handle());
        Ok(())
    })
    .await
}

#[tauri::command]
async fn sand_frame(
    app: tauri::AppHandle,
    request: sand::Request,
) -> Result<tauri::ipc::Response, String> {
    let s = state(&app);
    s.sand.frame(request).await.map(tauri::ipc::Response::new)
}
async fn publish(app: &tauri::AppHandle, state: &AppState) {
    let _publishing = state.publish_lock.lock().await;
    let dashboard = state.dashboard.lock().await.clone();
    state.taskbar.update(&dashboard);
    if let Some(tray) = app.tray_by_id("tokenbar") {
        let mut lines = vec!["TokenBar".to_string()];
        if let Some(snapshot) = &dashboard.snapshot {
            for source in &snapshot.sources {
                if !dashboard.settings.shows(&source.platform) {
                    continue;
                }
                let total = sync::displayed_today(&dashboard, &source.platform).unwrap_or(0);
                lines.push(format!(
                    "{}: 今日 {:.2}M tokens",
                    source.platform,
                    total as f64 / 1_000_000.0
                ));
            }
        }
        let _ = tray.set_tooltip(Some(lines.join("\n")));
    }
    if let Some(panel) = app
        .get_webview_window("main")
        .filter(|w| w.is_visible().unwrap_or(false))
    {
        let _ = panel.emit_to("main", "dashboard-updated", dashboard);
    }
}

fn toggle_panel(app: &tauri::AppHandle, platform: &str, anchor: taskbar::Rect) {
    let handle = app.clone();
    let platform = platform.to_string();
    lifecycle::with_panel(app, move |window| {
        toggle_existing_panel(&handle, &window, &platform, anchor)
    });
}
fn toggle_existing_panel(
    app: &tauri::AppHandle,
    window: &tauri::WebviewWindow,
    platform: &str,
    anchor: taskbar::Rect,
) {
    let state = state(app);
    let mut active = state
        .panel_platform
        .lock()
        .unwrap_or_else(|e| e.into_inner());
    #[cfg(feature = "ui-test")]
    eprintln!(
        "taskbar toggle: platform={platform} active={active} visible={:?}",
        window.is_visible()
    );
    if taskbar::hides_on_click(window.is_visible().unwrap_or(false), &active, platform) {
        let result = window.hide();
        #[cfg(feature = "ui-test")]
        eprintln!(
            "taskbar hide returned {result:?}; visible={:?}",
            window.is_visible()
        );
        if result.is_ok() {
            panel_closed(app);
        }
        return;
    }
    *active = platform.to_string();
    drop(active);
    let _ = app.emit_to("main", "open-platform", platform);
    show_panel(app, window, Some(anchor));
}

#[tauri::command]
fn get_taskbar_status(app: tauri::AppHandle) -> taskbar::Status {
    state(&app).taskbar.status()
}
#[tauri::command]
fn get_active_platform(app: tauri::AppHandle) -> String {
    state(&app)
        .panel_platform
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .clone()
}
#[tauri::command]
fn set_active_platform(app: tauri::AppHandle, platform: String) -> Result<(), String> {
    if !settings::PLATFORMS.contains(&platform.as_str()) {
        return Err("平台无效。".into());
    }
    if platform == "workbuddy" {
        state(&app).portal_wakeup.notify_one();
    }
    *state(&app)
        .panel_platform
        .lock()
        .unwrap_or_else(|e| e.into_inner()) = platform;
    Ok(())
}

async fn update_receiver(state: &AppState, settings: &settings::Settings) -> String {
    let mut receiver = state.receiver.lock().await;
    if !settings.memory_enabled {
        if let Some(mut child) = receiver.take() {
            let _ = child.kill().await;
            let _ = child.wait().await;
        }
        return "未启用".into();
    }
    if let Some(child) = receiver.as_mut() {
        if matches!(child.try_wait(), Ok(None)) {
            return "接收中 · 127.0.0.1:4318".into();
        }
        *receiver = None;
    }
    let mut command = process::command(&state.helper, settings);
    command
        .arg("memory-receiver")
        .arg("--database")
        .arg(state.dir.join("memory-telemetry.sqlite"))
        .arg("--status-file")
        .arg(state.dir.join("memory-status.json"))
        .arg("--parent-pid")
        .arg(std::process::id().to_string());
    match command.spawn() {
        Ok(mut child) => {
            tokio::time::sleep(Duration::from_millis(250)).await;
            if matches!(child.try_wait(), Ok(None)) {
                *receiver = Some(child);
                "接收中 · 127.0.0.1:4318".into()
            } else {
                "接收器启动失败，请检查 4318 端口是否被占用。".into()
            }
        }
        Err(_) => "Memory 接收器启动失败。".into(),
    }
}

#[tauri::command]
async fn get_dashboard(app: tauri::AppHandle) -> Dashboard {
    state(&app).dashboard.lock().await.clone()
}
#[tauri::command]
fn refresh_dashboard(app: tauri::AppHandle) {
    state(&app).refresh.request();
}
#[tauri::command]
async fn save_settings(
    app: tauri::AppHandle,
    settings: settings::Settings,
    sync_token: Option<String>,
) -> Result<(), String> {
    settings.validate()?;
    let state = state(&app);
    let _guard = state.refresh.settings_lock.lock().await;
    let old = state.dashboard.lock().await.settings.clone();
    let token_changed = sync_token.as_ref().is_some_and(|v| !v.is_empty());
    if settings.sync_enabled
        && !sync::has_token(&state.dir)
        && sync_token.as_ref().is_none_or(|v| v.is_empty())
    {
        return Err("启用同步前请填写访问令牌。".into());
    }
    let credentials_changed = old.sync_endpoint != settings.sync_endpoint
        || token_changed
        || old.sync_enabled != settings.sync_enabled;
    // Serialize credential replacement with the old endpoint's final transaction.
    let _sync = if credentials_changed {
        Some(state.refresh.sync_lock.lock().await)
    } else {
        None
    };
    let manager = app.autolaunch();
    if settings.autostart != old.autostart {
        if settings.autostart {
            manager.enable()
        } else {
            manager.disable()
        }
        .map_err(|_| "无法更新开机启动设置。")?;
    }
    if let Err(error) = settings::save(&state.dir, &settings) {
        if old.autostart {
            let _ = manager.enable();
        } else {
            let _ = manager.disable();
        }
        return Err(error);
    }
    if let Some(token) = sync_token.filter(|v| !v.is_empty()) {
        if let Err(error) = sync::save_token(&state.dir, token) {
            let _ = settings::save(&state.dir, &old);
            if old.autostart {
                let _ = manager.enable();
            } else {
                let _ = manager.disable();
            }
            return Err(error);
        }
    }
    {
        let mut dashboard = state.dashboard.lock().await;
        let zone_changed = old.statistics_time_zone != settings.statistics_time_zone;
        let roots_changed = !old.same_roots(&settings);
        if roots_changed || zone_changed || old.custom_pricing != settings.custom_pricing {
            dashboard.snapshot = None;
            dashboard.speeds = Arc::default();
        }
        if roots_changed || zone_changed || old.codex_binary != settings.codex_binary {
            dashboard.quotas.clear();
            let _ = std::fs::remove_file(state.dir.join("quota-cache.json"));
        }
        if !settings.check_for_updates && old.check_for_updates {
            dashboard.update = None;
            dashboard.update_status.clear();
        }
        if !settings.sync_enabled || credentials_changed || zone_changed {
            dashboard.remote_snapshots = Arc::default();
            dashboard.sync_status = if settings.sync_enabled {
                "等待同步".into()
            } else {
                "未启用".into()
            };
        }
        let mut active = state
            .panel_platform
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        if !settings.shows(&active) {
            *active = "codex".to_string();
        }
        if !settings.show_workbuddy {
            state.sand.clear();
        }
        let refresh_changed = credentials_changed
            || old.sync_device_name != settings.sync_device_name
            || roots_changed
            || zone_changed
            || old.custom_pricing != settings.custom_pricing
            || old.codex_binary != settings.codex_binary
            || old.refresh_seconds != settings.refresh_seconds
            || old.memory_enabled != settings.memory_enabled
            || settings::PLATFORMS
                .iter()
                .any(|p| old.shows(p) != settings.shows(p));
        let portal_changed = zone_changed || old.show_workbuddy != settings.show_workbuddy;
        dashboard.settings = settings;
        if refresh_changed {
            state.refresh.reconfigure();
        }
        if portal_changed {
            state.portal_wakeup.notify_one();
        }
    }
    drop(_sync);
    drop(_guard);
    publish(&app, &state).await;
    Ok(())
}

#[tauri::command]
async fn set_sync_scope(app: tauri::AppHandle, all_devices: bool) -> Result<(), String> {
    let state = state(&app);
    let _guard = state.refresh.settings_lock.lock().await;
    {
        let mut dashboard = state.dashboard.lock().await;
        let mut settings = dashboard.settings.clone();
        settings.sync_all_devices = all_devices;
        settings::save(&state.dir, &settings)?;
        dashboard.settings = settings;
    }
    publish(&app, &state).await;
    Ok(())
}
#[tauri::command]
fn set_pinned(app: tauri::AppHandle, pinned: bool) -> Result<(), String> {
    state(&app).pinned.store(pinned, Ordering::Relaxed);
    app.get_webview_window("main")
        .ok_or("窗口不可用。")?
        .set_always_on_top(pinned)
        .map_err(|e| e.to_string())
}

fn find_request<'a>(requests: &'a [RequestSummary], id: &str) -> Option<&'a RequestSummary> {
    for request in requests {
        if request.id == id {
            return Some(request);
        }
        if let Some(found) = find_request(&request.contributions, id) {
            return Some(found);
        }
    }
    None
}
#[tauri::command]
async fn request_detail(
    app: tauri::AppHandle,
    platform: String,
    session_id: String,
    request_id: String,
) -> Result<RequestDetail, String> {
    let state = state(&app);
    let (settings, request) = {
        let dashboard = state.dashboard.lock().await;
        let session = dashboard
            .snapshot
            .as_ref()
            .and_then(|s| {
                s.sessions
                    .iter()
                    .find(|s| s.platform == platform && s.id == session_id)
            })
            .ok_or("会话已更新，请重新打开。")?;
        let request =
            find_request(&session.requests, &request_id).ok_or("请求已更新，请重新打开。")?;
        (dashboard.settings.clone(), request.clone())
    };
    let path = request
        .session_path
        .as_ref()
        .ok_or("此请求没有本地详情。")?;
    let mut command = process::command(&state.helper, &settings);
    command
        .args([
            "request-detail",
            "--platform",
            &platform,
            "--session-path",
            path,
            "--start-ms",
        ])
        .arg(request.started_at_ms.to_string())
        .arg("--end-ms")
        .arg(request.ended_at_ms.to_string());
    let bytes = process::capture(command, 30).await?;
    serde_json::from_slice(&bytes).map_err(|_| "请求详情格式无效。".into())
}
#[tauri::command]
fn copy_text(app: tauri::AppHandle, text: String) -> Result<(), String> {
    if text.len() > 4 * 1024 * 1024 {
        return Err("复制内容过长。".into());
    }
    app.clipboard()
        .write_text(text)
        .map_err(|_| "无法写入剪贴板。".into())
}
#[tauri::command]
async fn open_session(
    app: tauri::AppHandle,
    platform: String,
    session_id: String,
) -> Result<(), String> {
    let state = state(&app);
    let dashboard = state.dashboard.lock().await;
    let session = dashboard
        .snapshot
        .as_ref()
        .and_then(|s| {
            s.sessions
                .iter()
                .find(|s| s.platform == platform && s.id == session_id)
        })
        .ok_or("会话不可用。")?;
    match platform.as_str() {
        "codex" => {
            let id = session
                .id
                .get(session.id.len().saturating_sub(36)..)
                .ok_or("会话标识无效。")?;
            if id.len() != 36 || !id.chars().all(|c| c.is_ascii_hexdigit() || c == '-') {
                return Err("会话标识无效。".into());
            }
            app.opener()
                .open_url(format!("codex://threads/{id}"), None::<&str>)
                .map_err(|_| "无法打开客户端，请确认已安装并注册应用链接。".into())
        }
        "claude" => app
            .opener()
            .open_url("claude://claude.ai/local_sessions", None::<&str>)
            .map_err(|_| "无法打开客户端，请确认已安装并注册应用链接。".into()),
        "antigravity" => {
            let workspace = session
                .workspace_path
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .ok_or("此会话未记录可打开的工作区目录。")?;
            if !std::path::Path::new(workspace).exists() {
                return Err("会话记录的工作区目录不存在。".into());
            }
            if let Some(exe) = find_antigravity_binary() {
                let mut cmd = std::process::Command::new(exe);
                cmd.arg(workspace);
                #[cfg(windows)]
                {
                    use std::os::windows::process::CommandExt;
                    cmd.creation_flags(0x08000000); // CREATE_NO_WINDOW
                }
                cmd.spawn().map_err(|_| "无法启动 Antigravity。")?;
                return Ok(());
            }
            app.opener()
                .open_path(workspace, None::<&str>)
                .map_err(|_| "无法打开工作区目录。".into())
        }
        "zcode" | "workbuddy" => open_desktop_client(&platform),
        _ => Err("请复制会话标识，在 Grok Build 中使用 --resume 恢复会话。".into()),
    }
}

fn open_desktop_client(platform: &str) -> Result<(), String> {
    let name = match platform {
        "workbuddy" => "WorkBuddy",
        "zcode" => "ZCode",
        _ => return Err("无法识别客户端。".into()),
    };
    // Use the application's installed binary. Never interpret a session field as a command.
    for base in ["LOCALAPPDATA", "ProgramFiles", "ProgramFiles(x86)"]
        .into_iter()
        .filter_map(std::env::var_os)
    {
        for rel in [
            format!("Programs/{name}/{name}.exe"),
            format!("{name}/{name}.exe"),
        ] {
            let candidate = PathBuf::from(&base).join(rel);
            if candidate.is_file() {
                return std::process::Command::new(candidate)
                    .spawn()
                    .map(|_| ())
                    .map_err(|_| format!("无法启动 {name}。"));
            }
        }
    }
    Err(format!("未找到 {name}，请从开始菜单打开客户端。"))
}

fn find_antigravity_binary() -> Option<PathBuf> {
    if let Some(local) = std::env::var_os("LOCALAPPDATA") {
        let candidate = PathBuf::from(local).join("Programs/antigravity/Antigravity.exe");
        if candidate.is_file() {
            return Some(candidate);
        }
    }
    if let Some(program_files) = std::env::var_os("ProgramFiles") {
        let candidate = PathBuf::from(program_files).join("Antigravity/Antigravity.exe");
        if candidate.is_file() {
            return Some(candidate);
        }
    }
    let paths: Vec<PathBuf> = std::env::var_os("PATH")
        .map(|p| std::env::split_paths(&p).collect())
        .unwrap_or_default();
    for parent in paths {
        let candidate = parent.join("antigravity.exe");
        if candidate.is_file() {
            return Some(candidate);
        }
    }
    None
}

fn main() {
    let previously_launched = diagnostics::init();
    macro_rules! command_handler {
        ($($extra:path),*) => {
            tauri::generate_handler![
                get_dashboard, refresh_dashboard, save_settings, set_pinned, sand_frame,
                workbuddy::portal::connect_workbuddy, workbuddy::portal::refresh_workbuddy, workbuddy::portal::disconnect_workbuddy,
                queries::get_year_history, queries::price_quote, queries::check_for_updates, queries::open_release,
                queries::open_update_asset, consume_settings_request,
                set_settings_window, hide_panel,
                request_detail, copy_text, open_session,
                get_taskbar_status, get_active_platform, set_active_platform, set_sync_scope,
                appearance::get_appearance, appearance::save_appearance
                $(,$extra)*
            ]
        };
    }
    #[cfg(all(windows, feature = "ui-test"))]
    let handler: Box<dyn Fn(tauri::ipc::Invoke<tauri::Wry>) -> bool + Send + Sync> =
        Box::new(command_handler![
            workbuddy::portal::test_portal_directory,
            workbuddy::portal::test_portal_sample,
            test_taskbar_click,
            test_lifecycle_action,
            test_lifecycle_status
        ]);
    #[cfg(not(all(windows, feature = "ui-test")))]
    let handler: Box<dyn Fn(tauri::ipc::Invoke<tauri::Wry>) -> bool + Send + Sync> =
        Box::new(command_handler![]);
    tauri::Builder::default()
        .plugin(tauri_plugin_single_instance::init(|app, _, _| {
            diagnostics::record("second-instance-activation", serde_json::json!({}));
            show(app);
        }))
        .plugin(
            tauri_plugin_autostart::Builder::new()
                .arg("--background")
                .build(),
        )
        .plugin(tauri_plugin_clipboard_manager::init())
        .plugin(tauri_plugin_opener::init())
        .invoke_handler(move |invoke| {
            // The external login window and hidden billing page never receive host IPC.
            if invoke.message.webview_ref().label() != "main" {
                invoke.resolver.reject("该窗口不可调用本机命令。");
                return true;
            }
            handler(invoke)
        })
        .setup(move |app| {
            // A redirected or just-created Windows profile may not yet have a
            // shell known-folder mapping. Use its explicit per-user data root.
            let dir = app.path().app_local_data_dir().or_else(|err| {
                std::env::var_os("LOCALAPPDATA")
                    .map(PathBuf::from)
                    .filter(|base| base.is_absolute() && base.is_dir())
                    .map(|base| base.join(&app.config().identifier))
                    .ok_or(err)
            })?;
            std::fs::create_dir_all(&dir)?;
            settings::migrate_from_packaged_peer(&dir);
            let previously_launched = previously_launched && app.config().identifier == "com.wuruoye.tokenbar.windows";
            app.manage(appearance::Store::open(&dir, previously_launched));
            let (mut settings, error) = match settings::load(&dir) {
                Ok(settings) => (settings, None),
                Err(error) => (settings::Settings::default(), Some(error)),
            };
            let error = settings::export_prices(&dir, &settings).err().or(error);
            settings.autostart = app.autolaunch().is_enabled().unwrap_or(settings.autostart);
            diagnostics::record(
                "settings-loaded",
                serde_json::json!({
                    "syncEnabled": settings.sync_enabled,
                    "syncEndpointConfigured": !settings.sync_endpoint.is_empty(),
                    "syncTokenConfigured": sync::has_token(&dir),
                    "loadError": error.is_some(),
                }),
            );
            let sibling = std::env::current_exe()?
                .parent()
                .unwrap()
                .join("tokenbar-helper.exe");
            let helper = if sibling.is_file() {
                sibling
            } else {
                PathBuf::from(env!("CARGO_MANIFEST_DIR"))
                    .join("binaries/tokenbar-helper-x86_64-pc-windows-msvc.exe")
            };
            let quotas = std::fs::read(dir.join("quota-cache.json"))
                .ok()
                .and_then(|b| serde_json::from_slice(&b).ok())
                .unwrap_or_default();
            let cached_remotes = sync_state::cached_remotes(&dir, &settings);
            let sync_status = if !settings.sync_enabled {
                "未启用"
            } else if cached_remotes.is_empty() {
                "等待同步"
            } else {
                "已载入上次同步记录"
            }
            .to_string();
            let (portal, credits) =
                workbuddy::portal::Client::restore(&dir, settings.statistics_time_zone);
            let connected = portal.connected();
            app.manage(Arc::new(AppState {
                dashboard: Mutex::new(Dashboard {
                    settings,
                    snapshot: None,
                    speeds: Default::default(),
                    credits,
                    workbuddy_connected: connected,
                    workbuddy_loading: false,
                    workbuddy_status: String::new(),
                    update: None,
                    update_status: String::new(),
                    quotas,
                    refreshing: true,
                    error,
                    memory_status: "未启用".into(),
                    remote_snapshots: Arc::new(cached_remotes),
                    sync_status,
                }),
                refresh: refresh::Scheduler::new(),
                portal: Mutex::new(portal),
                portal_action: Mutex::new(()),
                portal_wakeup: tokio::sync::Notify::new(),
                sand: sand::Controller::default(),
                history: Mutex::new(None),
                update_lock: Mutex::new(()),
                publish_lock: Mutex::new(()),
                receiver: Mutex::new(None),
                pinned: AtomicBool::new(false),
                settings_requested: AtomicBool::new(false),
                exiting: AtomicBool::new(false),
                panel_creation: Mutex::new(()),
                settings_bounds: lifecycle::SettingsWindowBounds::default(),
                taskbar: taskbar::Controller::new(),
                panel_platform: std::sync::Mutex::new("codex".into()),
                dir,
                helper,
            }));
            state(app.handle()).taskbar.start(app.handle().clone());
            let open = MenuItem::with_id(app, "open", "打开 TokenBar", true, None::<&str>)?;
            let refresh_item = MenuItem::with_id(app, "refresh", "刷新", true, None::<&str>)?;
            let settings_item = MenuItem::with_id(app, "settings", "设置", true, None::<&str>)?;
            let quit = MenuItem::with_id(app, "quit", "退出 TokenBar", true, None::<&str>)?;
            let menu = Menu::with_items(app, &[&open, &refresh_item, &settings_item, &quit])?;
            TrayIconBuilder::with_id("tokenbar")
                .icon(app.default_window_icon().unwrap().clone())
                .tooltip("TokenBar")
                .menu(&menu)
                .show_menu_on_left_click(false)
                .on_menu_event(|app, event| match event.id.as_ref() {
                    "open" => show(app),
                    "refresh" => {
                        state(app).refresh.request();
                    }
                    "settings" => show_settings(app),
                    "quit" => lifecycle::quit(app),
                    _ => {}
                })
                .on_tray_icon_event(|tray, event| {
                    if let TrayIconEvent::Click {
                        button: MouseButton::Left,
                        button_state: MouseButtonState::Up,
                        position,
                        ..
                    } = event
                    {
                        let app = tray.app_handle();
                        let platform = get_active_platform(app.clone());
                        toggle_panel(
                            app,
                            &platform,
                            taskbar::Rect {
                                left: position.x as i32 - 12,
                                right: position.x as i32 + 12,
                                top: position.y as i32 - 12,
                                bottom: position.y as i32 + 12,
                            },
                        );
                    }
                })
                .build(app)?;
            if let Some(window) = app.get_webview_window("main") {
                if std::env::args().any(|a| a == "--background") {
                    let _ = window.hide();
                } else {
                    let _ = lifecycle::fit_panel(&window, None);
                }
            }
            let handle = app.handle().clone();
            diagnostics::record("primary-ready", serde_json::json!({}));
            let health_app = handle.clone();
            tauri::async_runtime::spawn(async move {
                loop {
                    tokio::time::sleep(Duration::from_secs(60)).await;
                    let state = state(&health_app);
                    if state.exiting.load(Ordering::Acquire) {
                        break;
                    }
                    let bar = state.taskbar.status();
                    diagnostics::record(
                        "heartbeat",
                        serde_json::json!({
                            "panelExists":health_app.get_webview_window("main").is_some(),
                            "trayExists":health_app.tray_by_id("tokenbar").is_some(),
                            "taskbarAttached":bar.attached, "taskbarPainted":bar.painted,
                        }),
                    );
                }
            });
            #[cfg(all(windows, feature = "ui-test"))]
            native_verification::start(handle.clone());
            refresh::start(handle.clone());
            workbuddy::portal::schedule(handle.clone());
            queries::schedule_update_checks(handle);
            Ok(())
        })
        .on_window_event(|window, event| {
            if window.label() != "main" {
                return;
            }
            match event {
                tauri::WindowEvent::CloseRequested { api, .. } => {
                    api.prevent_close();
                    let _ = window.hide();
                    panel_closed(window.app_handle());
                    diagnostics::record("panel-close-hidden", serde_json::json!({}));
                }
                tauri::WindowEvent::Destroyed => {
                    state(window.app_handle()).sand.clear();
                    state(window.app_handle()).settings_bounds.clear();
                    diagnostics::record(
                        "panel-destroyed",
                        serde_json::json!({"label":window.label()}),
                    );
                    state(window.app_handle())
                        .pinned
                        .store(false, Ordering::Relaxed);
                }
                tauri::WindowEvent::Focused(false)
                    if !state(window.app_handle()).pinned.load(Ordering::Relaxed)
                        && !state(window.app_handle()).taskbar.pointer_pressed() =>
                {
                    let _ = window.hide();
                    panel_closed(window.app_handle());
                }
                _ => {}
            }
        })
        .build(tauri::generate_context!())
        .expect("TokenBar could not start")
        .run(|app, event| match event {
            tauri::RunEvent::ExitRequested { api, code, .. } => {
                diagnostics::record(
                    "exit-requested",
                    serde_json::json!({"code":code,"prevented":code.is_none()}),
                );
                // Losing the last panel must not terminate a resident tray application.
                if code.is_none() {
                    api.prevent_exit();
                    lifecycle::recover_panel(app);
                } else {
                    state(app).exiting.store(true, Ordering::Release);
                }
            }
            tauri::RunEvent::Exit => {
                diagnostics::record("exit", serde_json::json!({}));
                if let Some(state) = app.try_state::<Arc<AppState>>() {
                    state.taskbar.stop();
                }
            }
            _ => {}
        });
}

#[cfg(all(windows, feature = "ui-test"))]
#[tauri::command]
async fn test_lifecycle_action(app: tauri::AppHandle, action: String) -> Result<(), String> {
    match action.as_str() {
        "open-panel" => {
            show(&app);
            Ok(())
        }
        "open-settings" => {
            show_settings(&app);
            Ok(())
        }
        "destroy-panel" => app
            .get_webview_window("main")
            .ok_or("missing panel")?
            .destroy()
            .map_err(|e| e.to_string()),
        "close-panel" => app
            .get_webview_window("main")
            .ok_or("missing panel")?
            .close()
            .map_err(|e| e.to_string()),
        "customize-panel" => {
            let window = app.get_webview_window("main").ok_or("missing panel")?;
            panel_action(window, |panel| {
                panel.set_size(tauri::LogicalSize::new(480.0, 620.0))?;
                lifecycle::fit_panel(panel, None).map(|_| ())
            })
            .await
        }
        "quit" => {
            lifecycle::quit(&app);
            Ok(())
        }
        _ => Err("invalid lifecycle test action".into()),
    }
}

#[cfg(all(windows, feature = "ui-test"))]
#[tauri::command]
fn test_lifecycle_status(app: tauri::AppHandle) -> serde_json::Value {
    let panel = app.get_webview_window("main");
    serde_json::json!({"pid":std::process::id(),"panelExists":panel.is_some(),
        "geometry":panel.as_ref().and_then(lifecycle::test_geometry),
        "sand":state(&app).sand.counters(),
        "trayExists":app.tray_by_id("tokenbar").is_some(),"taskbar":state(&app).taskbar.status()})
}

#[cfg(all(windows, feature = "ui-test"))]
#[tauri::command]
fn test_taskbar_click(app: tauri::AppHandle, index: usize) -> Result<(), String> {
    if index >= state(&app).taskbar.status().segment_count {
        return Err("无效的任务栏按钮索引。".into());
    }
    state(&app).taskbar.test_click(index);
    Ok(())
}
