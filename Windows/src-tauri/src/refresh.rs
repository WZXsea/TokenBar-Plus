//! One consumer per workload. A Notify stores a single pending wakeup while a scan is running.
use crate::{
    activity, diagnostics, publish, quota,
    settings::Settings,
    snapshot_worker::{self, SnapshotWorker},
    source_watch::SourceWatch,
    state, sync_state, update_receiver, AppState,
};
use std::{
    sync::{atomic::Ordering, Arc},
    time::Duration,
};
use tauri::AppHandle;
use tokio::{
    sync::{watch, Mutex, Notify},
    time::Instant,
};

pub struct Scheduler {
    revision: watch::Sender<u64>,
    local: Notify,
    quotas: Notify,
    sync: Notify,
    pub stopped: Notify,
    pub settings_lock: Mutex<()>,
    pub sync_lock: Mutex<()>,
}

impl Scheduler {
    pub fn new() -> Self {
        Self {
            revision: watch::channel(0).0,
            local: Notify::new(),
            quotas: Notify::new(),
            sync: Notify::new(),
            stopped: Notify::new(),
            settings_lock: Mutex::new(()),
            sync_lock: Mutex::new(()),
        }
    }
    pub fn revision(&self) -> u64 {
        *self.revision.borrow()
    }

    pub fn reconfigure(&self) {
        self.revision
            .send_modify(|value| *value = value.wrapping_add(1));
    }

    pub fn request(&self) {
        self.local.notify_one();
        self.quotas.notify_one();
    }
}

pub fn start(app: AppHandle) {
    let s = state(&app);
    tauri::async_runtime::spawn(local_loop(app.clone(), s.clone()));
    tauri::async_runtime::spawn(quota_loop(app.clone(), s.clone()));
    tauri::async_runtime::spawn(sync_loop(app, s.clone()));
    tauri::async_runtime::spawn(catalog_loop(s));
}

async fn local_loop(app: AppHandle, s: Arc<AppState>) {
    let mut version = s.refresh.revision.subscribe();
    let mut worker = SnapshotWorker::default();
    while !s.exiting.load(Ordering::Acquire) {
        let (settings, revision) = {
            let dashboard = s.dashboard.lock().await;
            (dashboard.settings.clone(), *version.borrow_and_update())
        };
        let changed = Arc::new(Notify::new());
        let _watch = SourceWatch::start(&settings, changed.clone());
        loop {
            let run = scan(&app, &s, &settings, revision, &mut worker);
            let sample = tokio::select! {
                biased;
                _ = version.changed() => break,
                sample = run => sample,
            };
            let interval = activity::scan_delay(
                settings.refresh_seconds,
                sample,
                chrono::Utc::now().timestamp_millis(),
            );
            // Give a completed scan a full pause. A source write during it queues just one follow-up.
            let earliest = Instant::now()
                + interval.min(Duration::from_secs(if interval.as_secs() >= 300 {
                    1
                } else {
                    30
                }));
            tokio::select! {
                _ = version.changed() => break,
                _ = s.refresh.local.notified() => {},
                _ = tokio::time::sleep(interval) => {},
                _ = async { changed.notified().await; tokio::time::sleep_until(earliest).await; } => {},
            }
        }
    }
    worker.stop().await;
    if let Some(mut receiver) = s.receiver.lock().await.take() {
        let _ = receiver.kill().await;
    }
    s.refresh.stopped.notify_one();
}

async fn scan(
    app: &AppHandle,
    s: &AppState,
    settings: &Settings,
    revision: u64,
    worker: &mut SnapshotWorker,
) -> Option<i64> {
    let started = Instant::now();
    let resets = {
        let mut dashboard = s.dashboard.lock().await;
        if s.refresh.revision() != revision {
            return None;
        }
        dashboard.refreshing = true;
        activity::reset_args(&dashboard.quotas, chrono::Utc::now().timestamp_millis())
    };
    let memory = update_receiver(s, settings).await;
    let args = activity::snapshot_args(&s.dir, settings, None, resets);
    // The resident reader and one-shot recovery share the same time budget.
    // A hung reader must not make the user wait for two full timeouts.
    let deadline = Instant::now() + snapshot_worker::SNAPSHOT_TIMEOUT;
    let result = match worker.snapshot(&s.helper, settings, &args).await {
        Ok(snapshot) => Ok(snapshot),
        Err(error) if Instant::now() >= deadline => Err(error),
        Err(_) => {
            diagnostics::record("snapshot-retry", serde_json::json!({"mode":"one-shot"}));
            tokio::time::timeout_at(
                deadline,
                snapshot_worker::capture_snapshot(&s.helper, settings, &args),
            )
            .await
            .unwrap_or_else(|_| Err("本地数据读取超时，请稍后重试。".into()))
        }
    }
    .and_then(|snapshot| activity::ensure_zone(snapshot, settings));
    let now = chrono::Utc::now().timestamp_millis();
    let reports = result
        .as_ref()
        .ok()
        .map(|snapshot| activity::reports(snapshot, settings, now));
    let last_main = {
        let mut dashboard = s.dashboard.lock().await;
        if s.refresh.revision() != revision {
            return None;
        }
        dashboard.memory_status = memory;
        dashboard.refreshing = false;
        diagnostics::record(
            "refresh-finished",
            serde_json::json!({"success":result.is_ok(),"elapsedMs":started.elapsed().as_millis()}),
        );
        match result {
            Ok(snapshot) => {
                dashboard.snapshot = Some(Arc::new(snapshot));
                dashboard.speeds = Arc::new(reports.unwrap_or_default());
                dashboard.error = None;
            }
            Err(error) => dashboard.error = Some(error),
        }
        activity::latest_main(&dashboard.speeds)
    };
    if settings.sync_enabled {
        s.refresh.sync.notify_one();
    }
    publish(app, s).await;
    last_main
}

async fn quota_loop(app: AppHandle, s: Arc<AppState>) {
    let mut version = s.refresh.revision.subscribe();
    let mut due = Instant::now();
    let mut next_manual = due;
    'round: while !s.exiting.load(Ordering::Acquire) {
        tokio::select! {
            _ = version.changed() => { due = Instant::now(); continue; },
            _ = s.refresh.quotas.notified() => {
                if Instant::now() < next_manual { continue; }
            },
            _ = tokio::time::sleep_until(due) => {},
        }
        let (settings, previous, revision) = {
            let dashboard = s.dashboard.lock().await;
            (
                dashboard.settings.clone(),
                dashboard.quotas.clone(),
                *version.borrow_and_update(),
            )
        };
        let mut tasks = tokio::task::JoinSet::new();
        for platform in quota::PROVIDERS.into_iter().filter(|p| settings.shows(p)) {
            let settings = settings.clone();
            let old = previous.get(platform).cloned();
            tasks.spawn(async move {
                (
                    platform,
                    quota::fetch_platform(platform, &settings, old.as_ref()).await,
                )
            });
        }
        next_manual = Instant::now() + Duration::from_secs(10);
        due = Instant::now() + Duration::from_secs(settings.refresh_seconds.clamp(60, 3600));
        loop {
            let Some(result) = (tokio::select! {
                _ = version.changed() => { due = Instant::now(); continue 'round; },
                result = tasks.join_next() => result,
            }) else {
                break;
            };
            let Ok((platform, quota)) = result else {
                continue;
            };
            let changed = {
                let mut dashboard = s.dashboard.lock().await;
                if s.refresh.revision() != revision {
                    continue 'round;
                }
                let now = chrono::Utc::now().timestamp_millis();
                let resets = activity::reset_args(&dashboard.quotas, now);
                dashboard.quotas.insert(platform.to_owned(), quota);
                activity::reset_args(&dashboard.quotas, now) != resets
            };
            if changed {
                s.refresh.local.notify_one();
            }
            publish(&app, &s).await;
        }
        let _guard = s.refresh.settings_lock.lock().await;
        if revision == s.refresh.revision() {
            let bytes = serde_json::to_vec(&s.dashboard.lock().await.quotas);
            if let Ok(bytes) = bytes {
                let tmp = s.dir.join("quota-cache.tmp");
                if tokio::fs::write(&tmp, bytes).await.is_ok() {
                    let _ = tokio::fs::rename(tmp, s.dir.join("quota-cache.json")).await;
                }
            }
        }
    }
}

async fn sync_loop(app: AppHandle, s: Arc<AppState>) {
    let mut due = Instant::now();
    let mut version = s.refresh.revision.subscribe();
    while !s.exiting.load(Ordering::Acquire) {
        tokio::select! {
            _ = version.changed() => { due = Instant::now(); continue; },
            _ = async { s.refresh.sync.notified().await; tokio::time::sleep_until(due).await; } => {}
        }
        let sync_guard = s.refresh.sync_lock.lock().await;
        let (settings, snapshot, revision) = {
            let mut dashboard = s.dashboard.lock().await;
            if !dashboard.settings.sync_enabled {
                continue;
            }
            dashboard.sync_status = "正在同步设备记录…".into();
            let fresh = if dashboard.error.is_none() {
                dashboard.snapshot.clone()
            } else {
                None
            };
            (
                dashboard.settings.clone(),
                fresh,
                *version.borrow_and_update(),
            )
        };
        publish(&app, &s).await;
        let dir = s.dir.clone();
        // No account data, speed report or mixed-device dashboard enters the upload.
        let result = tauri::async_runtime::spawn_blocking(move || {
            sync_state::round(&dir, &settings, snapshot.as_deref())
        })
        .await;
        drop(sync_guard);
        due = Instant::now() + Duration::from_secs(60);
        {
            let mut dashboard = s.dashboard.lock().await;
            if revision != s.refresh.revision() {
                continue;
            }
            match result {
                Ok(Ok(outcome)) => {
                    dashboard.sync_status = outcome.status;
                    dashboard.remote_snapshots = Arc::new(outcome.remotes);
                }
                Ok(Err(error)) => dashboard.sync_status = error,
                Err(_) => dashboard.sync_status = "同步任务未完成。".into(),
            }
        }
        publish(&app, &s).await;
    }
}

async fn catalog_loop(s: Arc<AppState>) {
    let Some(dir) = tokenbar_helper::openrouter::default_cache_dir() else {
        return;
    };
    while !s.exiting.load(Ordering::Acquire) {
        let cache = dir.clone();
        let status = tauri::async_runtime::spawn_blocking(move || {
            tokenbar_helper::openrouter::refresh(&cache, false)
                .status
                .status
        })
        .await;
        if status.as_deref().is_ok_and(|value| value == "updated") {
            s.refresh.local.notify_one();
        }
        tokio::time::sleep(Duration::from_secs(3600)).await;
    }
}
