//! The external portal can never invoke TokenBar commands. The host polls two narrowly
//! scoped, shared website observers on the approved pages of a dedicated WebView2 profile.
use super::{Credits, LedgerPage, Overview, Saved, Summary, CACHE, MAX_RESPONSE};
use crate::{publish, state, AppState};
use std::{
    fs,
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc,
    },
    time::Duration,
};
use tauri::{
    webview::NewWindowResponse, AppHandle, Manager, Url, WebviewUrl, WebviewWindow,
    WebviewWindowBuilder,
};
use tokenbar_helper::{credits::Observation, StatisticsTimeZone};
use tokio::{
    sync::mpsc,
    time::{sleep, timeout, Instant},
};
use uuid::Uuid;

const PORTAL: &str = "https://www.workbuddy.cn/profile/credits-usage";
const DETAILS: &str = "https://www.workbuddy.cn/profile/plans-usage#usage-detail";
const BALANCE_SCRIPT: &str =
    include_str!("../../../../Sources/TokenBarCore/Portal/workbuddy-balance.js");
const LEDGER_SCRIPT: &str =
    include_str!("../../../../Sources/TokenBarCore/Portal/workbuddy-ledger.js");
const REQUIRED: &str = "请重新连接 WorkBuddy 官网。";
const UNAVAILABLE: &str = "暂时无法读取 WorkBuddy 官网，请稍后重试。";
const INVALID: &str = "官网积分格式已变化，已保留上次有效读数。";
const PROFILE_ERROR: &str = "WebView2 未使用独立账户目录，已停止连接。请检查用户数据目录设置。";

fn https(url: &Url) -> bool {
    url.scheme() == "https"
        && url.port_or_known_default() == Some(443)
        && url.username().is_empty()
        && url.password().is_none()
}

fn allowed_login(url: &Url) -> bool {
    https(url)
        && matches!(
            url.host_str(),
            Some(
                "www.workbuddy.cn"
                    | "workbuddy.cn"
                    | "open.weixin.qq.com"
                    | "login.weixin.qq.com"
                    | "login.work.weixin.qq.com"
                    | "work.weixin.qq.com"
                    | "graph.qq.com"
                    | "xui.ptlogin2.qq.com"
                    | "ssl.ptlogin2.qq.com"
                    | "cloud.tencent.com"
            )
        )
}

fn is_portal(url: &Url) -> bool {
    https(url)
        && url.host_str() == Some("www.workbuddy.cn")
        && matches!(
            url.path(),
            "/profile/credits-usage" | "/profile/credits-usage/"
        )
}
fn is_details(url: &Url) -> bool {
    url.as_str() == DETAILS
}

fn profile(dir: &Path, scope: Uuid) -> PathBuf {
    dir.join("WorkBuddy").join(scope.to_string())
}

// WebView2's environment or enterprise policy may override the requested user
// data folder. Confirm the actual folder before loading any remote document.
// Both callers run on a blocking thread, never on the window event loop.
#[cfg(windows)]
fn effective_profile(window: &WebviewWindow) -> Option<PathBuf> {
    use webview2_com::{take_pwstr, Microsoft::Web::WebView2::Win32::ICoreWebView2Environment7};
    use windows::core::{Interface, PWSTR};
    let (send, receive) = std::sync::mpsc::sync_channel(1);
    window
        .with_webview(move |webview| {
            let path = webview
                .environment()
                .cast::<ICoreWebView2Environment7>()
                .ok()
                .and_then(|environment| {
                    let mut folder = PWSTR::null();
                    // The COM getter allocates a string for the caller. take_pwstr frees it.
                    unsafe { environment.UserDataFolder(&mut folder) }.ok()?;
                    (!folder.is_null()).then(|| PathBuf::from(take_pwstr(folder)))
                });
            let _ = send.send(path);
        })
        .ok()?;
    receive.recv_timeout(Duration::from_secs(4)).ok().flatten()
}

fn uses_profile(window: &WebviewWindow, expected: &Path) -> bool {
    #[cfg(windows)]
    let verified = effective_profile(window)
        .and_then(|folder| folder.canonicalize().ok())
        .zip(expected.canonicalize().ok())
        .is_some_and(|(actual, expected)| actual.starts_with(expected));
    #[cfg(not(windows))]
    let verified = {
        let _ = expected;
        false
    };
    verified
}

fn navigate_in_profile(window: &WebviewWindow, expected: &Path) -> Result<(), &'static str> {
    if !uses_profile(window, expected) {
        let _ = window.destroy();
        return Err(PROFILE_ERROR);
    }
    if window.navigate(PORTAL.parse().unwrap()).is_err() {
        let _ = window.destroy();
        return Err(UNAVAILABLE);
    }
    Ok(())
}

#[derive(Default)]
pub struct Client {
    scope: Option<Uuid>,
    saved: Option<Saved>,
    authorizing: bool,
    reading: bool,
    dirty: bool,
    last_attempt: Option<Instant>,
}

impl Client {
    pub fn restore(dir: &Path, zone: StatisticsTimeZone) -> (Self, Option<Arc<Credits>>) {
        let Some(saved) = Saved::load(dir) else {
            return (Self::default(), None);
        };
        let Ok(scope) = Uuid::parse_str(&saved.state.account_scope) else {
            return (Self::default(), None);
        };
        if !profile(dir, scope).is_dir() {
            return (Self::default(), None);
        }
        let mut client = Self {
            scope: Some(scope),
            saved: Some(saved),
            ..Default::default()
        };
        let view = client.project(scope, zone, None, None).ok();
        (client, view)
    }

    pub fn connected(&self) -> bool {
        self.scope.is_some() && !self.authorizing
    }

    fn persist(&mut self, dir: &Path) -> Result<(), String> {
        if self.dirty {
            if let Some(saved) = self.saved.as_ref() {
                saved.save(dir)?;
                if let Some(scope) = self.scope {
                    let _ = fs::remove_file(profile(dir, scope).with_extension("pending"));
                }
            }
            self.dirty = false;
        }
        Ok(())
    }

    fn project(
        &mut self,
        scope: Uuid,
        zone: StatisticsTimeZone,
        balance: Option<(Summary, i64)>,
        ledger: Option<Observation>,
    ) -> Result<Arc<Credits>, &'static str> {
        if self.scope != Some(scope) {
            return Err("连接已变更。");
        }
        let observed = balance.is_some() || ledger.is_some();
        let (saved, view) = Saved::project(
            self.saved.as_ref(),
            scope,
            zone,
            chrono::Utc::now().timestamp_millis(),
            balance,
            ledger,
        )
        .map_err(|_| INVALID)?;
        self.saved = Some(saved);
        self.dirty |= observed;
        Ok(Arc::new(view))
    }
}

fn close_windows(app: &AppHandle, scope: Uuid, include_reader: bool) {
    let popup = format!("workbuddy-popup-{scope}-");
    let reader = format!("workbuddy-reader-{scope}");
    let login = format!("workbuddy-login-{scope}");
    for (name, window) in app.webview_windows() {
        if name.starts_with(&popup) || (include_reader && (name == reader || name == login)) {
            // Retire only our own directory. Never clear browsing data through
            // a window if a system override could point it at another profile.
            let _ = window.destroy();
        }
    }
}

fn retire(app: &AppHandle, dir: &Path, scope: Uuid) {
    close_windows(app, scope, true);
    let folder = profile(dir, scope);
    if !folder.is_dir() {
        return;
    }
    // A pending login already carries a durable marker for interrupted cleanup.
    if !folder.with_extension("pending").exists() {
        let _ = fs::write(folder.with_extension("retired"), []);
    }
    erase_profile(folder);
}

fn pending_profiles(dir: &Path, current: Option<Uuid>) -> Vec<PathBuf> {
    let Ok(entries) = fs::read_dir(dir.join("WorkBuddy")) else {
        return Vec::new();
    };
    entries
        .flatten()
        .filter_map(|entry| {
            let name = entry.file_name();
            let name = name.to_str()?;
            let id = name
                .strip_suffix(".retired")
                .or_else(|| name.strip_suffix(".pending"))?;
            let scope = Uuid::parse_str(id).ok()?;
            (Some(scope) != current && entry.file_type().ok()?.is_file())
                .then(|| profile(dir, scope))
        })
        .collect()
}

fn erase_profile(folder: PathBuf) {
    tauri::async_runtime::spawn(async move {
        // WebView2 can keep the profile locked briefly after the last window closes.
        for delay in [0, 1, 2, 5, 10] {
            sleep(Duration::from_secs(delay)).await;
            if let Err(e) = tokio::fs::remove_dir_all(&folder).await {
                if e.kind() != std::io::ErrorKind::NotFound {
                    continue;
                }
            }
            let _ = tokio::fs::remove_file(folder.with_extension("retired")).await;
            let _ = tokio::fs::remove_file(folder.with_extension("pending")).await;
            return;
        }
        crate::diagnostics::record("workbuddy-profile-cleanup-pending", serde_json::json!({}));
    });
}

async fn disconnect(app: &AppHandle, expected: Option<Uuid>, message: &str) -> Result<(), String> {
    let s = state(app);
    let old = {
        let mut client = s.portal.lock().await;
        if expected.is_some() && client.scope != expected {
            return Ok(());
        }
        match fs::remove_file(s.dir.join(CACHE)) {
            Ok(()) => {}
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => (),
            Err(_) => return Err("无法删除本机的 WorkBuddy 缓存。".into()),
        }
        let old = std::mem::take(&mut *client).scope;
        let mut dashboard = s.dashboard.lock().await;
        dashboard.credits = None;
        dashboard.workbuddy_connected = false;
        dashboard.workbuddy_loading = false;
        dashboard.workbuddy_status = message.into();
        old
    };
    if let Some(scope) = old {
        retire(app, &s.dir, scope);
    }
    s.sand.clear();
    publish(app, &s).await;
    Ok(())
}

#[tauri::command]
pub async fn disconnect_workbuddy(app: AppHandle) -> Result<(), String> {
    let s = state(&app);
    let _gate = s.portal_action.lock().await;
    disconnect(&app, None, "已断开连接。").await
}

fn login_window(app: &AppHandle, dir: &Path, scope: Uuid) -> Result<WebviewWindow, String> {
    let profile_dir = profile(dir, scope);
    fs::create_dir_all(&profile_dir).map_err(|_| "无法创建独立的 WorkBuddy 登录目录。")?;
    // Reclaim an interrupted login without scanning unrelated browser profiles.
    fs::write(profile_dir.with_extension("pending"), [])
        .map_err(|_| "无法保存本机 WorkBuddy 登录状态。")?;
    let owner = app.clone();
    let window = WebviewWindowBuilder::new(
        app,
        format!("workbuddy-login-{scope}"),
        WebviewUrl::External("about:blank".parse().unwrap()),
    )
    .visible(false)
    .title("WorkBuddy 官网账户 · 完成登录后关闭窗口以刷新积分")
    .inner_size(1050.0, 760.0)
    .center()
    .data_directory(profile_dir.clone())
    .disable_drag_drop_handler()
    .on_navigation(|url| url.as_str() == "about:blank" || allowed_login(url))
    .on_new_window(move |url, features| {
        if !allowed_login(&url) {
            return NewWindowResponse::Deny;
        }
        let label = format!("workbuddy-popup-{scope}-{}", Uuid::new_v4());
        let window = WebviewWindowBuilder::new(
            &owner,
            label,
            WebviewUrl::External("about:blank".parse().unwrap()),
        )
        .window_features(features)
        .data_directory(profile_dir.clone())
        .title("WorkBuddy · 账户授权")
        .disable_drag_drop_handler()
        .on_navigation(|url| url.as_str() == "about:blank" || allowed_login(url))
        .on_new_window(|_, _| NewWindowResponse::Deny)
        .build();
        match window {
            Ok(window) => NewWindowResponse::Create { window },
            Err(_) => NewWindowResponse::Deny,
        }
    })
    .build()
    .map_err(|_| "无法打开 WorkBuddy 登录窗口，请检查 WebView2。")?;
    navigate_in_profile(&window, &profile(dir, scope))?;
    window.show().map_err(|_| "无法显示登录窗口。")?;
    let _ = window.set_focus();
    Ok(window)
}

#[tauri::command]
pub async fn connect_workbuddy(app: AppHandle) -> Result<(), String> {
    let s = state(&app);
    let _gate = s.portal_action.lock().await;
    if !s.dashboard.lock().await.settings.show_workbuddy {
        return Err("请先启用 WorkBuddy。".into());
    }
    {
        let client = s.portal.lock().await;
        if client.authorizing {
            if let Some(scope) = client.scope {
                if let Some(window) = app.get_webview_window(&format!("workbuddy-login-{scope}")) {
                    let _ = window.set_focus();
                    return Ok(());
                }
            }
        }
    }
    // Explicit reconnection always starts with a different user data folder and account scope.
    disconnect(&app, None, "正在打开官网登录窗口…").await?;
    let scope = Uuid::new_v4();
    {
        let mut client = s.portal.lock().await;
        client.scope = Some(scope);
        client.authorizing = true;
        let mut dashboard = s.dashboard.lock().await;
        dashboard.workbuddy_loading = true;
        dashboard.workbuddy_status = "请在官网完成登录，然后关闭登录窗口。".into();
    }
    publish(&app, &s).await;
    let owner = app.clone();
    let dir = s.dir.clone();
    let result = tauri::async_runtime::spawn_blocking(move || login_window(&owner, &dir, scope))
        .await
        .unwrap_or_else(|_| Err("登录窗口创建失败。".into()));
    let window = match result {
        Ok(window) => window,
        Err(error) => {
            disconnect(&app, Some(scope), &error).await?;
            return Err(error);
        }
    };
    window.on_window_event(move |event| {
        if !matches!(event, tauri::WindowEvent::Destroyed) {
            return;
        }
        let app = app.clone();
        tauri::async_runtime::spawn(async move {
            let s = state(&app);
            {
                let mut client = s.portal.lock().await;
                if client.scope != Some(scope) || s.exiting.load(Ordering::Acquire) {
                    return;
                }
                client.authorizing = false;
                client.saved = Some(Saved::pending(scope));
                client.dirty = true;
                // Do not wait for pagination to remember which profile to reopen.
                // A failed write is retried and reported when this read completes.
                let _ = client.persist(&s.dir);
            }
            close_windows(&app, scope, false);
            if !s.dashboard.lock().await.settings.show_workbuddy {
                let _ = disconnect(&app, Some(scope), "").await;
                return;
            }
            refresh(&app, true).await;
        });
    });
    Ok(())
}

struct Page(WebviewWindow);
impl Drop for Page {
    fn drop(&mut self) {
        let _ = self.0.destroy();
    }
}

impl Page {
    fn open(
        app: &AppHandle,
        dir: &Path,
        scope: Uuid,
        needs_login: Arc<AtomicBool>,
    ) -> Result<Self, &'static str> {
        let window = WebviewWindowBuilder::new(
            app,
            format!("workbuddy-reader-{scope}"),
            WebviewUrl::External("about:blank".parse().unwrap()),
        )
        .visible(false)
        .focused(false)
        .skip_taskbar(true)
        .inner_size(1150.0, 820.0)
        .data_directory(profile(dir, scope))
        .disable_drag_drop_handler()
        .initialization_script(BALANCE_SCRIPT)
        .initialization_script(LEDGER_SCRIPT)
        .on_new_window(|_, _| NewWindowResponse::Deny)
        .on_navigation(move |url| {
            let allowed = url.as_str() == "about:blank" || is_portal(url) || is_details(url);
            if !allowed
                && allowed_login(url)
                && (url.host_str() != Some("www.workbuddy.cn") || url.path().starts_with("/login"))
            {
                needs_login.store(true, Ordering::Release);
            }
            allowed
        })
        .build()
        .map_err(|_| UNAVAILABLE)?;
        navigate_in_profile(&window, &profile(dir, scope))?;
        Ok(Self(window))
    }

    async fn read<T: serde::de::DeserializeOwned>(
        &self,
        url: &Url,
        expression: &str,
    ) -> Result<Option<T>, &'static str> {
        if !is_portal(url) && !is_details(url) {
            return Ok(None);
        }
        Self::evaluate(&self.0, url, expression).await
    }

    async fn evaluate<T: serde::de::DeserializeOwned>(
        window: &WebviewWindow,
        url: &Url,
        expression: &str,
    ) -> Result<Option<T>, &'static str> {
        let (tx, mut rx) = mpsc::channel(1);
        // Keep the observer's JSON text intact. WebView2 serializes a JS object
        // again and can turn 13-digit integer timestamps into floats ending in .0.
        window.eval_with_callback(
            format!("(() => {{ const data = {expression}; return typeof data === 'string' ? data : null; }})()"),
            move |encoded| { let _ = tx.try_send(encoded); }
        ).map_err(|_| UNAVAILABLE)?;
        let encoded = timeout(Duration::from_secs(3), rx.recv())
            .await
            .map_err(|_| UNAVAILABLE)?
            .ok_or(UNAVAILABLE)?;
        if window.url().ok().as_ref() != Some(url) {
            return Ok(None);
        }
        decode_observer(&encoded)
    }
}

fn decode_observer<T: serde::de::DeserializeOwned>(
    encoded: &str,
) -> Result<Option<T>, &'static str> {
    if encoded.is_empty() || encoded == "null" {
        return Ok(None);
    }
    if encoded.len() > 2 * MAX_RESPONSE + 2 {
        return Err(INVALID);
    }
    let text = serde_json::from_str::<String>(encoded).map_err(|_| INVALID)?;
    if text.len() > MAX_RESPONSE {
        return Err(INVALID);
    }
    serde_json::from_str(&text).map(Some).map_err(|_| INVALID)
}

// Open a real, offline secondary WebView2 controller to test profile selection.
// This probe never navigates to a remote origin.
#[cfg(all(windows, feature = "ui-test"))]
#[tauri::command]
pub async fn test_portal_directory(app: AppHandle) -> Result<(), String> {
    if !app
        .config()
        .identifier
        .starts_with("com.wuruoye.tokenbar.native.test.")
    {
        return Err("isolated test profile required".into());
    }
    tauri::async_runtime::spawn_blocking(move || {
        let main = app
            .get_webview_window("main")
            .ok_or("missing primary WebView2")?;
        let scope = Uuid::new_v4();
        let expected = profile(&state(&app).dir, scope);
        fs::create_dir_all(&expected).map_err(|e| e.to_string())?;
        let account = WebviewWindowBuilder::new(
            &app,
            format!("workbuddy-reader-{scope}"),
            WebviewUrl::External("about:blank".parse().unwrap()),
        )
        .visible(false)
        .focused(false)
        .skip_taskbar(true)
        .data_directory(expected.clone())
        .disable_drag_drop_handler()
        .on_navigation(|url| url.as_str() == "about:blank")
        .on_new_window(|_, _| NewWindowResponse::Deny)
        .build()
        .map_err(|e| e.to_string())?;
        let valid = uses_profile(&account, &expected);
        let shared = uses_profile(&main, &expected);
        let _ = account.destroy();
        erase_profile(expected);
        if !valid || shared {
            return Err(format!(
                "WebView2 data directory mismatch: isolated={valid}, shared={shared}"
            ));
        }
        Ok(())
    })
    .await
    .map_err(|e| e.to_string())?
}

// Available only in a separately compiled, disposable UI-test executable.
// Exercise the same JS observers, WebView2 return channel and Rust math without
// connecting to a website or substituting the panel's IPC implementation.
#[cfg(all(windows, feature = "ui-test"))]
#[tauri::command]
pub async fn test_portal_sample(app: AppHandle, phase: String) -> Result<(), String> {
    if !app
        .config()
        .identifier
        .starts_with("com.wuruoye.tokenbar.native.test.")
    {
        return Err("isolated test profile required".into());
    }
    #[derive(serde::Deserialize)]
    struct Observed {
        overview: Overview,
        ledger: LedgerPage,
    }
    let s = state(&app);
    let _gate = s.portal_action.lock().await;
    let scope = Uuid::from_u128(1);
    let at = now_ms();
    let charged = match phase.as_str() {
        "initial" => 150,
        "balance" | "confirmed" => 250,
        _ => return Err("unexpected phase".into()),
    };
    let window = app.get_webview_window("main").ok_or("missing panel")?;
    let url = window.url().map_err(|e| e.to_string())?;
    let sample = include_str!("../../../tests/portal.sample.js").replace(
        "/* observers */",
        &format!("{BALANCE_SCRIPT}\n{LEDGER_SCRIPT}"),
    );
    let expression = format!("(() => {{try {{return ({sample})({at}, {charged});}} catch (e) {{return JSON.stringify({{failure:String(e)}});}}}})()");
    let result = Page::evaluate::<serde_json::Value>(&window, &url, &expression)
        .await?
        .ok_or("missing WebView2 sample")?;
    if let Some(error) = result.get("failure") {
        return Err(format!("test observer failed: {error}"));
    }
    let mut observed: Observed = serde_json::from_value(result)
        .map_err(|error| format!("synthetic response did not decode: {error}"))?;
    let summary = observed
        .overview
        .summary
        .ok_or("missing synthetic summary")?;
    let ledger = observed
        .ledger
        .observation(scope, at)
        .ok_or("missing synthetic ledger")?;
    if phase == "initial" {
        let mut client = s.portal.lock().await;
        if client.scope.is_some() {
            return Err("test requires an empty profile".into());
        }
        client.scope = Some(scope);
        client.reading = true; // keep all automatic network readers off for this test
    }
    let balance = (phase != "confirmed").then_some((summary, at));
    let pages = if phase == "balance" {
        vec![]
    } else {
        vec![ledger]
    };
    record(&app, &s, scope, balance, pages).await?;
    {
        let mut dashboard = s.dashboard.lock().await;
        dashboard.workbuddy_loading = phase == "balance";
        dashboard.workbuddy_status = "合成数据 · 原生界面测试".into();
    }
    publish(&app, &s).await;
    Ok(())
}

fn now_ms() -> i64 {
    chrono::Utc::now().timestamp_millis()
}

async fn record(
    app: &AppHandle,
    s: &AppState,
    scope: Uuid,
    balance: Option<(Summary, i64)>,
    observations: Vec<Observation>,
) -> Result<(), &'static str> {
    {
        let mut client = s.portal.lock().await;
        if client.scope != Some(scope) || !client.reading {
            return Err(UNAVAILABLE);
        }
        let mut dashboard = s.dashboard.lock().await;
        if !dashboard.settings.show_workbuddy {
            return Err(UNAVAILABLE);
        }
        let zone = dashboard.settings.statistics_time_zone;
        let first_balance = balance.is_some()
            && client
                .saved
                .as_ref()
                .and_then(|v| v.state.reading.as_ref())
                .is_none();
        let mut view = client.project(scope, zone, balance, None)?;
        for page in observations {
            view = client.project(scope, zone, None, Some(page))?;
        }
        dashboard.credits = Some(view);
        dashboard.workbuddy_connected = true;
        dashboard.workbuddy_status = "正在读取近 7 天账单…".into();
        drop(dashboard);
        if first_balance {
            let _ = client.persist(&s.dir);
        }
    }
    publish(app, s).await;
    Ok(())
}

// A single read-only page covers the latest balance and the linked usage-detail view.
// The sample timestamp stays fixed while paginating, even if the UTC date changes.
async fn observe(app: &AppHandle, scope: Uuid) -> Result<(), &'static str> {
    let s = state(app);
    let login = Arc::new(AtomicBool::new(false));
    let owner = app.clone();
    let dir = s.dir.clone();
    let redirect = login.clone();
    let page =
        tauri::async_runtime::spawn_blocking(move || Page::open(&owner, &dir, scope, redirect))
            .await
            .map_err(|_| UNAVAILABLE)??;
    let start = Instant::now();
    let mut observed_at = None;
    let mut sampled_at = None;
    let mut recent = None;
    let mut detailed = None;
    let mut details_requested = false;
    while start.elapsed() < Duration::from_secs(30) {
        sleep(Duration::from_millis(350)).await;
        if s.exiting.load(Ordering::Acquire) || s.portal.lock().await.scope != Some(scope) {
            return Err(UNAVAILABLE);
        }
        if login.load(Ordering::Acquire) {
            return Err(REQUIRED);
        }
        let url = page.0.url().map_err(|_| UNAVAILABLE)?;
        if sampled_at.is_none() {
            if start.elapsed() >= Duration::from_secs(13) {
                return Err(UNAVAILABLE);
            }
            if !is_portal(&url) {
                continue;
            }
            let Some(observation) = page
                .read::<Overview>(&url, "window.__tokenBarReadWorkBuddyCredits?.()")
                .await?
            else {
                continue;
            };
            if observation.needs_login {
                return Err(REQUIRED);
            }
            if observation.invalid_response {
                return Err(INVALID);
            }
            let Some(summary) = observation.summary else {
                continue;
            };
            let at = *observed_at.get_or_insert_with(now_ms);
            if summary.displayed_remaining.is_none() && now_ms() - at < 1500 {
                continue;
            }
            record(app, &s, scope, Some((summary, at)), vec![]).await?;
            sampled_at = Some(at);
        }
        let Some(at) = sampled_at else {
            continue;
        };
        let details = is_details(&url);
        if (details_requested && !details) || (!details && !is_portal(&url)) {
            continue;
        }
        let query = format!(
            "window.__tokenBarReadWorkBuddyLedger?.({at},{})",
            start.elapsed() >= Duration::from_secs(5)
        );
        let Some(mut ledger) = page.read::<LedgerPage>(&url, &query).await? else {
            continue;
        };
        if ledger.needs_login {
            return Err(REQUIRED);
        }
        if let Some(observation) = ledger.observation(scope, at) {
            if details {
                detailed = Some(observation);
            } else {
                recent = Some(observation);
            }
        }
        if ledger.finished {
            break;
        }
        if !details_requested && !details && ledger.opens_details {
            details_requested = true;
            if page.0.navigate(DETAILS.parse().unwrap()).is_err() {
                break;
            }
        }
    }
    let pages: Vec<_> = recent.into_iter().chain(detailed).collect();
    if pages.is_empty() {
        return Err("余额已更新，暂未取到新的账单记录。");
    }
    record(app, &s, scope, None, pages).await
}

async fn refresh(app: &AppHandle, force: bool) {
    let s = state(app);
    let viewing = crate::get_active_platform(app.clone()) == "workbuddy"
        && app
            .get_webview_window("main")
            .is_some_and(|w| w.is_visible().unwrap_or(false));
    let scope = {
        let mut client = s.portal.lock().await;
        let Some(scope) = client.scope else { return };
        if !client.connected() || client.reading {
            return;
        }
        let mut dashboard = s.dashboard.lock().await;
        if !dashboard.settings.show_workbuddy {
            return;
        }
        let minimum = if viewing { 60 } else { 300 };
        let interval = Duration::from_secs(dashboard.settings.refresh_seconds.clamp(minimum, 3600));
        if !force
            && client
                .last_attempt
                .is_some_and(|last| last.elapsed() < interval)
        {
            return;
        }
        client.last_attempt = Some(Instant::now());
        client.reading = true;
        dashboard.workbuddy_loading = true;
        dashboard.workbuddy_status = "正在读取官网积分…".into();
        scope
    };
    publish(app, &s).await;
    let result = observe(app, scope).await;
    if result == Err(REQUIRED) && disconnect(app, Some(scope), REQUIRED).await.is_ok() {
        return;
    }
    {
        let mut client = s.portal.lock().await;
        if client.scope != Some(scope) {
            return;
        }
        client.reading = false;
        let mut status = result.err().unwrap_or_default().to_string();
        if let Err(error) = client.persist(&s.dir) {
            status = error;
        }
        let mut dashboard = s.dashboard.lock().await;
        dashboard.workbuddy_connected = true;
        dashboard.workbuddy_loading = false;
        dashboard.workbuddy_status = status;
    }
    publish(app, &s).await;
}

#[tauri::command]
pub async fn refresh_workbuddy(app: AppHandle) {
    refresh(&app, true).await;
}

pub fn schedule(app: AppHandle) {
    tauri::async_runtime::spawn(async move {
        let s = state(&app);
        for folder in pending_profiles(&s.dir, s.portal.lock().await.scope) {
            erase_profile(folder);
        }
        while !s.exiting.load(Ordering::Acquire) {
            // Update the calendar projection while offline and after a zone change.
            let mut projected = false;
            {
                let mut client = s.portal.lock().await;
                if let Some(scope) = client.scope {
                    let mut dashboard = s.dashboard.lock().await;
                    let zone = dashboard.settings.statistics_time_zone;
                    let date = zone.date_at_ms(now_ms()).map(|d| d.to_string());
                    let needs_projection = dashboard.credits.as_ref().is_some_and(|v| {
                        v.time_zone != zone.snapshot_name()
                            || v.days.last().map(|d| &d.date) != date.as_ref()
                    });
                    if needs_projection {
                        if let Ok(value) = client.project(scope, zone, None, None) {
                            dashboard.credits = Some(value);
                            projected = true;
                        }
                    }
                }
            }
            if projected {
                publish(&app, &s).await;
            }
            refresh(&app, false).await;
            tokio::select! {
                _ = s.portal_wakeup.notified() => {},
                _ = sleep(Duration::from_secs(60)) => {},
            }
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn webview2_keeps_millisecond_timestamps_in_the_observers_own_json_text() {
        let text = r#"{"coveredFrom":1796405746326,"coveredThrough":1797096946326,"rows":[{"timestamp":1797096946325,"charged":0.125}],"finished":true}"#;
        let wire = serde_json::to_string(text).unwrap();
        let mut page = decode_observer::<LedgerPage>(&wire).unwrap().unwrap();
        let observation = page.observation(Uuid::new_v4(), 1797096946326).unwrap();
        assert_eq!(observation.covered_from_ms, 1796405746326);
        assert_eq!(observation.as_of_ms, 1797096946326);
        assert_eq!(observation.events[0].at_ms, 1797096946325);
        assert_eq!(observation.events[0].charged, 0.125);
        assert!(decode_observer::<LedgerPage>("null").unwrap().is_none());
        assert!(decode_observer::<LedgerPage>(r#"{"coveredFrom":1796405746326.0}"#).is_err());
        assert!(decode_observer::<LedgerPage>(r#""not JSON""#).is_err());
    }

    #[test]
    fn cleanup_retries_explicit_retirements_only() {
        let dir = tempfile::tempdir().unwrap();
        let active = Uuid::new_v4();
        let old = Uuid::new_v4();
        let root = dir.path().join("WorkBuddy");
        fs::create_dir_all(profile(dir.path(), Uuid::new_v4())).unwrap();
        fs::write(root.join("other.retired"), []).unwrap();
        for scope in [active, old] {
            fs::write(profile(dir.path(), scope).with_extension("retired"), []).unwrap();
        }
        assert_eq!(
            pending_profiles(dir.path(), Some(active)),
            vec![profile(dir.path(), old)]
        );
    }

    #[test]
    fn unfinished_login_is_reclaimed_but_the_restored_profile_survives() {
        let dir = tempfile::tempdir().unwrap();
        let scope = Uuid::new_v4();
        let path = profile(dir.path(), scope);
        fs::create_dir_all(&path).unwrap();
        fs::write(path.with_extension("pending"), []).unwrap();
        assert_eq!(pending_profiles(dir.path(), None), vec![path.clone()]);
        assert!(pending_profiles(dir.path(), Some(scope)).is_empty());
        #[cfg(windows)]
        {
            let mut client = Client {
                scope: Some(scope),
                saved: Some(Saved::pending(scope)),
                dirty: true,
                ..Default::default()
            };
            client.persist(dir.path()).unwrap();
            assert!(pending_profiles(dir.path(), None).is_empty());
            assert!(path.is_dir());
        }
    }

    #[cfg(windows)]
    #[test]
    fn interrupted_initial_read_restores_the_profile_without_inventing_a_balance() {
        let dir = tempfile::tempdir().unwrap();
        let scope = Uuid::new_v4();
        let folder = profile(dir.path(), scope);
        fs::create_dir_all(&folder).unwrap();
        Saved::pending(scope).save(dir.path()).unwrap();
        let (client, view) = Client::restore(dir.path(), StatisticsTimeZone::Utc);
        assert!(view.is_none());
        assert!(client.connected());
        assert_eq!(client.scope, Some(scope));
        fs::remove_dir(folder).unwrap();
        assert!(!Client::restore(dir.path(), StatisticsTimeZone::Utc)
            .0
            .connected());
    }

    #[test]
    fn strict_main_frame_allowlists() {
        let url = |v: &str| Url::parse(v).unwrap();
        assert!(is_portal(&url(PORTAL)));
        assert!(is_details(&url(DETAILS)));
        assert!(allowed_login(&url(
            "https://open.weixin.qq.com/connect/qrconnect"
        )));
        assert!(!is_portal(&url(
            "https://open.weixin.qq.com/profile/credits-usage"
        )));
        assert!(!is_details(&url(
            "https://www.workbuddy.cn/profile/plans-usage?redirect=foo#usage-detail"
        )));
        for page in [
            "https://www.workbuddy.cn.evil.example/profile/credits-usage",
            "https://user@www.workbuddy.cn/profile/credits-usage",
            "https://www.workbuddy.cn:9000/profile/credits-usage",
            "http://www.workbuddy.cn/profile/credits-usage",
            "https://tauri.localhost/",
        ] {
            assert!(!is_portal(&url(page)));
            assert!(!allowed_login(&url(page)));
        }
    }
}
