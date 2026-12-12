//! On-demand queries must never wait for the live snapshot reader's queue.
use crate::{activity, process, publish, settings::PLATFORMS, snapshot_worker, state, updates};
use std::{
    sync::Arc,
    time::{Duration, Instant},
};
use tauri::AppHandle;
use tauri_plugin_opener::OpenerExt;
use tokenbar_helper::ActivitySnapshot;

#[derive(PartialEq, Eq)]
struct HistoryKey {
    revision: u64,
    end: String,
    timezone: String,
    catalog_at: Option<i64>,
    last_request: Option<i64>,
    request_count: Option<usize>,
}

pub struct History {
    key: HistoryKey,
    cached_at: Instant,
    result: Arc<ActivitySnapshot>,
}

#[tauri::command]
pub async fn get_year_history(app: AppHandle) -> Result<Arc<ActivitySnapshot>, String> {
    let s = state(&app);
    let mut cached = s.history.lock().await;
    let (settings, key) = {
        let dashboard = s.dashboard.lock().await;
        let settings = dashboard.settings.clone();
        let zone = settings.statistics_time_zone;
        let today = zone
            .date_at_ms(chrono::Utc::now().timestamp_millis())
            .ok_or("无法确定统计日期。")?;
        let current = dashboard.snapshot.as_deref();
        (
            settings,
            HistoryKey {
                revision: s.refresh.revision(),
                end: today.to_string(),
                timezone: zone.snapshot_name(),
                catalog_at: current.and_then(|v| v.pricing_catalog.as_ref()?.updated_at_ms),
                last_request: current.and_then(|v| v.sessions.iter().map(|s| s.ended_at_ms).max()),
                request_count: current.map(|v| v.today.request_count),
            },
        )
    };
    if let Some(previous) = cached
        .as_ref()
        .filter(|h| h.key == key && h.cached_at.elapsed() < Duration::from_secs(300))
    {
        return Ok(previous.result.clone());
    }
    let args = activity::snapshot_args(&s.dir, &settings, Some(&key.end), vec![]);
    let snapshot = snapshot_worker::capture_snapshot(&s.helper, &settings, &args).await?;
    if s.refresh.revision() != key.revision {
        return Err("统计设置已变化，请重新加载历史。".into());
    }
    let mut snapshot = activity::ensure_zone(snapshot, &settings)?;
    // Only the daily history goes to the annual view. Do not keep extra copies of request details.
    snapshot.sessions = Vec::new();
    let result = Arc::new(snapshot);
    *cached = Some(History {
        key,
        cached_at: Instant::now(),
        result: result.clone(),
    });
    Ok(result)
}

#[tauri::command]
pub async fn price_quote(
    app: AppHandle,
    platform: String,
    model_id: String,
    service_tier: String,
) -> Result<serde_json::Value, String> {
    if !PLATFORMS.contains(&platform.as_str())
        || platform == "workbuddy"
        || !matches!(service_tier.as_str(), "standard" | "fast")
        || model_id.trim().is_empty()
        || model_id.chars().count() > 200
        || model_id.chars().any(char::is_control)
    {
        return Err("请检查平台、模型名称和服务档位。".into());
    }
    let s = state(&app);
    let settings = s.dashboard.lock().await.settings.clone();
    let mut command = process::command(&s.helper, &settings);
    command.args([
        "price-quote",
        "--platform",
        &platform,
        "--model",
        model_id.trim(),
        "--service-tier",
        &service_tier,
        "--offline-pricing",
    ]);
    let bytes = process::capture(command, 10).await?;
    serde_json::from_slice(&bytes).map_err(|_| "无法读取自动报价。".into())
}

#[tauri::command]
pub async fn check_for_updates(app: AppHandle) {
    run_update(&app, true).await;
}

async fn run_update(app: &AppHandle, manual: bool) {
    let s = state(app);
    let Ok(_checking) = s.update_lock.try_lock() else {
        return;
    };
    {
        let mut dashboard = s.dashboard.lock().await;
        if !manual && !dashboard.settings.check_for_updates {
            return;
        }
        dashboard.update_status = "正在检查更新…".into();
    }
    publish(app, &s).await;
    let result = updates::check().await;
    {
        let mut dashboard = s.dashboard.lock().await;
        if !manual && !dashboard.settings.check_for_updates {
            dashboard.update_status.clear();
        } else {
            match result {
                Ok(update) => {
                    dashboard.update_status = if update.is_some() {
                        "发现新版"
                    } else {
                        "当前已是最新的 Windows 版本"
                    }
                    .into();
                    dashboard.update = update;
                }
                Err(e) => dashboard.update_status = e,
            }
        }
    }
    publish(app, &s).await;
}

pub fn schedule_update_checks(app: AppHandle) {
    tauri::async_runtime::spawn(async move {
        // Give local statistics priority on startup.
        tokio::time::sleep(Duration::from_secs(15)).await;
        loop {
            run_update(&app, false).await;
            tokio::time::sleep(Duration::from_secs(24 * 60 * 60)).await;
        }
    });
}

#[tauri::command]
pub async fn open_update_asset(app: AppHandle, tag: String) -> Result<(), String> {
    // The panel only selects an already verified release. It never supplies a URL or a filename.
    let url = {
        let s = state(&app);
        let dashboard = s.dashboard.lock().await;
        let selected = dashboard
            .update
            .as_ref()
            .filter(|update| update.tag == tag)
            .ok_or("请先检查当前可用的 Windows 版本。")?;
        updates::asset_url(selected)?
    };
    app.opener()
        .open_url(url, None::<&str>)
        .map_err(|_| "无法在浏览器中打开 Windows 安装包。".into())
}

#[tauri::command]
pub async fn open_release(app: AppHandle, tag: String) -> Result<(), String> {
    if !state(&app)
        .dashboard
        .lock()
        .await
        .update
        .as_ref()
        .is_some_and(|u| u.tag == tag)
    {
        return Err("请先检查当前可用的 Windows 版本。".into());
    }
    app.opener()
        .open_url(updates::release_url(&tag)?, None::<&str>)
        .map_err(|_| "无法打开发行说明。".into())
}
