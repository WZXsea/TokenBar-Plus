use crate::{
    diagnostics,
    taskbar::{panel_position, Rect},
    AppState,
};
use serde_json::json;
use std::sync::{atomic::Ordering, Arc};
use tauri::{Manager, PhysicalPosition, PhysicalSize, WebviewWindow, WebviewWindowBuilder};

fn constrained(work: Rect, width: i32, height: i32, ratio: f64) -> (i32, i32) {
    let scale = |v: i32, limit: i32| ((v as f64 * ratio).round() as i32).clamp(1, limit.max(1));
    (scale(width, work.width()), scale(height, work.height()))
}

/// Use the destination monitor's work area and scale. A centered 760-point
/// panel can otherwise extend underneath the taskbar on a 768-pixel display.
pub fn fit_panel(window: &WebviewWindow, anchor: Option<Rect>) -> tauri::Result<()> {
    let monitor = match anchor {
        Some(a) => window.monitor_from_point(
            (a.left + a.right) as f64 / 2.0,
            (a.top + a.bottom) as f64 / 2.0,
        )?,
        None => window.current_monitor()?,
    };
    let Some(monitor) = monitor else {
        return Ok(());
    };
    let area = monitor.work_area();
    let work = Rect {
        left: area.position.x,
        top: area.position.y,
        right: area.position.x + area.size.width as i32,
        bottom: area.position.y + area.size.height as i32,
    };
    if work.width() <= 0 || work.height() <= 0 {
        return Ok(());
    }
    let size = window.outer_size()?;
    let scale = monitor.scale_factor();
    let (width, height) = constrained(
        work,
        size.width as i32,
        size.height as i32,
        scale / window.scale_factor()?,
    );
    let (min_w, min_h) = constrained(work, 360, 520, scale);
    let (width, height) = (width.max(min_w), height.max(min_h));
    let pos = window.outer_position()?;
    let (x, y) = match anchor {
        Some(a) => panel_position(a, work, width, height),
        None => (
            pos.x.clamp(work.left, work.right - width),
            pos.y.clamp(work.top, work.bottom - height),
        ),
    };
    window.set_min_size(Some(PhysicalSize::new(min_w as u32, min_h as u32)))?;
    if (x, y) != (pos.x, pos.y) {
        window.set_position(PhysicalPosition::new(x, y))?;
    }
    if (width as u32, height as u32) != (size.width, size.height) {
        window.set_size(PhysicalSize::new(width as u32, height as u32))?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn short_or_scaled_monitors_leave_the_bottom_controls_visible() {
        let work = Rect {
            left: -1366,
            top: 0,
            right: 0,
            bottom: 720,
        };
        assert_eq!(constrained(work, 384, 760, 1.0), (384, 720));
        assert_eq!(constrained(work, 384, 760, 1.5), (576, 720));
        assert_eq!(constrained(work, 360, 520, 1.5), (540, 720));
        let anchor = Rect {
            left: -160,
            top: 720,
            right: -95,
            bottom: 768,
        };
        assert_eq!(panel_position(anchor, work, 576, 720), (-576, 0));
    }
}

/// Recreate a lost panel on a worker thread; WebView2 creation can deadlock in an event handler.
pub fn with_panel(app: &tauri::AppHandle, ready: impl FnOnce(WebviewWindow) + Send + 'static) {
    if let Some(window) = app.get_webview_window("main") {
        ready(window);
        return;
    }
    let Some(state) = app.try_state::<Arc<AppState>>().map(|s| s.inner().clone()) else {
        return;
    };
    let app = app.clone();
    tauri::async_runtime::spawn(async move {
        let guard = state.panel_creation.lock().await;
        if state.exiting.load(Ordering::Acquire) {
            return;
        }
        let window = if let Some(window) = app.get_webview_window("main") {
            window
        } else {
            let build_app = app.clone();
            let built = tauri::async_runtime::spawn_blocking(move || {
                let config = build_app
                    .config()
                    .app
                    .windows
                    .iter()
                    .find(|w| w.label == "main")
                    .ok_or_else(|| "main window configuration is missing".to_string())?;
                WebviewWindowBuilder::from_config(&build_app, config)
                    .and_then(|builder| builder.visible(false).build())
                    .map_err(|e| e.to_string())
            })
            .await;
            match built {
                Ok(Ok(window)) => {
                    diagnostics::record("panel-recreated", json!({}));
                    window
                }
                Ok(Err(error)) => {
                    diagnostics::record(
                        "panel-recreation-failed",
                        json!({"error":error.chars().take(1024).collect::<String>()}),
                    );
                    return;
                }
                Err(error) => {
                    diagnostics::record(
                        "panel-recreation-worker-failed",
                        json!({"error":error.to_string().chars().take(1024).collect::<String>()}),
                    );
                    return;
                }
            }
        };
        drop(guard);
        let _ = app.run_on_main_thread(move || {
            if !state.exiting.load(Ordering::Acquire) {
                ready(window);
            }
        });
    });
}

pub fn quit(app: &tauri::AppHandle) {
    let Some(state) = app.try_state::<Arc<AppState>>().map(|s| s.inner().clone()) else {
        return;
    };
    if state.exiting.swap(true, Ordering::AcqRel) {
        return;
    }
    diagnostics::record("quit-selected", json!({}));
    state.taskbar.stop();
    state.refresh.reconfigure();
    let app = app.clone();
    tauri::async_runtime::spawn(async move {
        // Drop an in-flight serve request and close its pipes before exiting the WebView event loop.
        let _ = tokio::time::timeout(
            std::time::Duration::from_secs(2),
            state.refresh.stopped.notified(),
        )
        .await;
        let handle = app.clone();
        if app
            .run_on_main_thread(move || {
                handle.cleanup_before_exit();
                diagnostics::record("exit", json!({}));
                std::process::exit(0);
            })
            .is_err()
        {
            app.exit(0);
        }
    });
}

pub fn recover_panel(app: &tauri::AppHandle) {
    let app = app.clone();
    tauri::async_runtime::spawn(async move {
        // Let the destroyed-window event finish removing the old runtime handle.
        tokio::time::sleep(std::time::Duration::from_millis(150)).await;
        with_panel(&app, |_| {});
    });
}
