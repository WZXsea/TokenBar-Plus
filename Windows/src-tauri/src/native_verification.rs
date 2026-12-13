//! Only the disposable debug build can run this driver. The test parent uses
//! the child's pipes and the main WebView2 controller, without a debugging port.
use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    io::{self, BufRead, Write},
    sync::mpsc,
    time::Duration,
};
use tauri::{AppHandle, Manager};
use webview2_com::{
    CallDevToolsProtocolMethodCompletedHandler,
    Microsoft::Web::WebView2::Win32::{ICoreWebView2Controller2, COREWEBVIEW2_COLOR},
};
use windows::core::{Interface, HSTRING};

#[derive(Deserialize)]
struct Request {
    id: u64,
    method: String,
    params: Value,
}

pub fn start(app: AppHandle) {
    let identifier = &app.config().identifier;
    if !identifier.starts_with("com.wuruoye.tokenbar.native.test.")
        || std::env::var("TOKENBAR_VERIFICATION_ID").as_deref() != Ok(identifier.as_str())
    {
        return;
    }
    std::thread::spawn(move || {
        eprintln!("TokenBar native verification ready");
        for line in io::stdin().lock().lines().map_while(Result::ok) {
            let Ok(request) = serde_json::from_str::<Request>(&line) else {
                continue;
            };
            let id = request.id;
            let reply = match dispatch(&app, request) {
                Ok(value) => json!({"id":id, "result":value}),
                Err(error) => json!({"id":id, "error":error}),
            };
            let mut out = io::stdout().lock();
            if writeln!(out, "TOKENBAR_TEST {reply}")
                .and_then(|_| out.flush())
                .is_err()
            {
                break;
            }
        }
    });
}

fn dispatch(app: &AppHandle, request: Request) -> Result<Value, String> {
    if !matches!(
        request.method.as_str(),
        "TokenBar.getWebViewBackgroundAlpha"
            | "Runtime.evaluate"
            | "Page.captureScreenshot"
            | "Emulation.setEmulatedMedia"
            | "Emulation.setDeviceMetricsOverride"
            | "Emulation.clearDeviceMetricsOverride"
    ) {
        return Err("Unsupported test method".into());
    }
    let window = app
        .get_webview_window("main")
        .ok_or("Main panel is rebuilding")?;
    let url = window.url().map_err(|e| e.to_string())?;
    if url.host_str() != Some("tauri.localhost") || !matches!(url.scheme(), "http" | "https") {
        return Err(format!(
            "Waiting for the local panel, scheme={}, host={:?}",
            url.scheme(),
            url.host_str()
        ));
    }
    let (sender, receiver) = mpsc::channel();
    window
        .with_webview(move |webview| {
            if request.method == "TokenBar.getWebViewBackgroundAlpha" {
                let mut color = COREWEBVIEW2_COLOR::default();
                let result = unsafe {
                    webview
                        .controller()
                        .cast::<ICoreWebView2Controller2>()
                        .and_then(|controller| controller.DefaultBackgroundColor(&mut color))
                };
                let _ = sender.send(
                    result
                        .map(|_| color.A.to_string())
                        .map_err(|e| e.to_string()),
                );
                return;
            }
            let method = HSTRING::from(request.method);
            let params = HSTRING::from(request.params.to_string());
            let done = sender.clone();
            let handler = CallDevToolsProtocolMethodCompletedHandler::create(Box::new(
                move |status, data| {
                    let result = status.map(|_| data).map_err(|e| e.to_string());
                    let _ = done.send(result);
                    Ok(())
                },
            ));
            // The COM controller is used only on WebView2's owning UI thread.
            let result = unsafe {
                webview
                    .controller()
                    .CoreWebView2()
                    .and_then(|view| view.CallDevToolsProtocolMethod(&method, &params, &handler))
            };
            if let Err(error) = result {
                let _ = sender.send(Err(error.to_string()));
            }
        })
        .map_err(|e| e.to_string())?;
    let encoded = receiver
        .recv_timeout(Duration::from_secs(12))
        .map_err(|_| "WebView2 callback timed out")??;
    serde_json::from_str(&encoded).map_err(|_| "Invalid WebView2 reply".into())
}
