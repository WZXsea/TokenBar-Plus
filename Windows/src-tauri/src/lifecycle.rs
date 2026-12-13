use crate::{
    diagnostics,
    taskbar::{panel_position, Rect},
    AppState,
};
use serde_json::json;
use std::sync::{atomic::Ordering, Arc, Mutex};
use tauri::{
    window::Monitor, Manager, PhysicalPosition, PhysicalSize, WebviewWindow, WebviewWindowBuilder,
};

fn constrained(work: Rect, width: i32, height: i32, ratio: f64) -> (i32, i32) {
    let scale = |v: i32, limit: i32| ((v as f64 * ratio).round() as i32).clamp(1, limit.max(1));
    (scale(width, work.width()), scale(height, work.height()))
}

fn work_area(monitor: &Monitor) -> Rect {
    let area = monitor.work_area();
    Rect {
        left: area.position.x,
        top: area.position.y,
        right: area.position.x + area.size.width as i32,
        bottom: area.position.y + area.size.height as i32,
    }
}

fn bounds_at(window: &WebviewWindow) -> tauri::Result<Rect> {
    let position = window.outer_position()?;
    let size = window.outer_size()?;
    Ok(Rect {
        left: position.x,
        top: position.y,
        right: position.x + size.width as i32,
        bottom: position.y + size.height as i32,
    })
}

fn clamped_bounds(work: Rect, prior: Rect, width: i32, height: i32) -> Rect {
    let width = width.clamp(1, work.width().max(1));
    let height = height.clamp(1, work.height().max(1));
    let left = prior
        .left
        .clamp(work.left, (work.right - width).max(work.left));
    let top = prior
        .top
        .clamp(work.top, (work.bottom - height).max(work.top));
    Rect {
        left,
        top,
        right: left + width,
        bottom: top + height,
    }
}

fn settings_bounds(work: Rect, prior: Rect, scale: f64, frame_width: i32) -> Rect {
    let width = ((820.0 * scale).round() as i32 + frame_width).max(prior.width());
    clamped_bounds(work, prior, width, prior.height())
}

fn apply_bounds(window: &WebviewWindow, target: Rect) -> tauri::Result<()> {
    let prior = bounds_at(window)?;
    let reposition = || -> tauri::Result<()> {
        if prior.left != target.left || prior.top != target.top {
            window.set_position(PhysicalPosition::new(target.left, target.top))?;
        }
        Ok(())
    };
    let resize = || -> tauri::Result<()> {
        let before = bounds_at(window)?;
        if before.width() != target.width() || before.height() != target.height() {
            let inner = window.inner_size()?;
            let width =
                (target.width() - (before.width() - inner.width as i32).max(0)).max(1) as u32;
            let height =
                (target.height() - (before.height() - inner.height as i32).max(0)).max(1) as u32;
            window.set_size(PhysicalSize::new(width, height))?;
        }
        Ok(())
    };
    if target.width() <= prior.width() {
        resize()?;
    }
    reposition()?;
    resize()?;
    Ok(())
}

#[derive(Default)]
pub struct SettingsWindowBounds(Mutex<Option<Rect>>);

impl SettingsWindowBounds {
    pub fn expand(&self, window: &WebviewWindow) -> tauri::Result<()> {
        let expanded = self.0.lock().unwrap().is_some();
        if expanded || !window.is_visible()? || window.is_maximized()? {
            return Ok(());
        }
        let Some(monitor) = window.current_monitor()? else {
            return Ok(());
        };
        let work = work_area(&monitor);
        if work.width() <= 0 || work.height() <= 0 {
            return Ok(());
        }
        let prior = bounds_at(window)?;
        let frame_width = (prior.width() - window.inner_size()?.width as i32).max(0);
        let target = settings_bounds(work, prior, monitor.scale_factor(), frame_width);
        if target != prior {
            *self.0.lock().unwrap() = Some(prior);
            if let Err(error) = apply_bounds(window, target) {
                let _ = self.restore(window);
                return Err(error);
            }
        }
        Ok(())
    }

    pub fn restore(&self, window: &WebviewWindow) -> tauri::Result<()> {
        let Some(prior) = self.0.lock().unwrap().take() else {
            return Ok(());
        };
        let restored = (|| {
            let original_monitor = window.monitor_from_point(
                prior.left as f64 + prior.width() as f64 / 2.0,
                prior.top as f64 + prior.height() as f64 / 2.0,
            )?;
            let monitor = match original_monitor {
                Some(monitor) => Some(monitor),
                None => window.current_monitor()?,
            };
            if let Some(monitor) = monitor {
                let work = work_area(&monitor);
                let target = clamped_bounds(work, prior, prior.width(), prior.height());
                if window.is_maximized()? {
                    window.unmaximize()?;
                }
                apply_bounds(window, target)?;
            }
            Ok(())
        })();
        if restored.is_err() {
            *self.0.lock().unwrap() = Some(prior);
        }
        restored
    }

    pub fn clear(&self) {
        *self.0.lock().unwrap() = None;
    }
}

#[cfg(all(windows, feature = "ui-test"))]
pub fn test_geometry(window: &WebviewWindow) -> Option<serde_json::Value> {
    let monitor = window.current_monitor().ok()??;
    Some(json!({
        "bounds": bounds_at(window).ok()?,
        "work": work_area(&monitor),
        "clientWidth": window.inner_size().ok()?.width,
        "scale": monitor.scale_factor()
    }))
}

/// Use the destination monitor's work area and scale. A centered 760-point
/// panel can otherwise extend underneath the taskbar on a 768-pixel display.
pub fn fit_panel(window: &WebviewWindow, anchor: Option<Rect>) -> tauri::Result<Option<[f64; 2]>> {
    let monitor = match anchor {
        Some(a) => window.monitor_from_point(
            (a.left + a.right) as f64 / 2.0,
            (a.top + a.bottom) as f64 / 2.0,
        )?,
        None => window.current_monitor()?,
    };
    let Some(monitor) = monitor else {
        return Ok(None);
    };
    let work = work_area(&monitor);
    if work.width() <= 0 || work.height() <= 0 {
        return Ok(None);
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
    Ok(anchor.map(|anchor| panel_entry_origin(anchor, x, y, width, height)))
}

fn panel_entry_origin(anchor: Rect, x: i32, y: i32, width: i32, height: i32) -> [f64; 2] {
    let horizontal = f64::from(anchor.left) + f64::from(anchor.width()) / 2.0 - f64::from(x);
    let vertical = f64::from(anchor.top) + f64::from(anchor.height()) / 2.0 - f64::from(y);
    [
        (horizontal / f64::from(width)).clamp(0.0, 1.0),
        (vertical / f64::from(height)).clamp(0.0, 1.0),
    ]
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

    #[test]
    fn entry_origin_tracks_the_trigger_on_each_work_area_edge() {
        let work = Rect {
            left: -1000,
            top: 40,
            right: 0,
            bottom: 840,
        };
        let cases = [
            ([-120, 840, -80, 880], [0.75, 1.0]),
            ([-520, 0, -480, 40], [0.5, 0.0]),
            ([-1040, 240, -1000, 280], [0.0, 0.04]),
            ([0, 240, 40, 280], [1.0, 0.04]),
        ];
        for ([left, top, right, bottom], expected) in cases {
            let anchor = Rect {
                left,
                top,
                right,
                bottom,
            };
            let (x, y) = panel_position(anchor, work, 400, 500);
            assert_eq!(panel_entry_origin(anchor, x, y, 400, 500), expected);
        }
    }

    #[test]
    fn settings_expand_inward_and_adapt_to_small_or_scaled_screens() {
        let work = Rect {
            left: -1600,
            top: 30,
            right: 0,
            bottom: 900,
        };
        let right = Rect {
            left: -400,
            top: 140,
            right: -16,
            bottom: 790,
        };
        let expected = Rect {
            left: -1230,
            top: 140,
            right: 0,
            bottom: 790,
        };
        assert_eq!(settings_bounds(work, right, 1.5, 0), expected);
        let narrow = Rect { left: -500, ..work };
        assert_eq!(
            settings_bounds(narrow, right, 1.0, 0),
            Rect {
                left: -500,
                ..expected
            }
        );
        let custom = Rect {
            left: -1500,
            right: -570,
            ..right
        };
        assert_eq!(settings_bounds(work, custom, 1.0, 0), custom);
        assert_eq!(
            clamped_bounds(work, right, right.width(), right.height()),
            right
        );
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
