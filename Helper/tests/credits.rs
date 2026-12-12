use std::io::Write;
use std::process::{Command, Output, Stdio};

fn run(input: &[u8], zone: &str) -> Output {
    let mut child = Command::new(env!("CARGO_BIN_EXE_tokenbar-helper"))
        .arg("credit-summary")
        .env("TZ", zone)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    child.stdin.take().unwrap().write_all(input).unwrap();
    child.wait_with_output().unwrap()
}

#[test]
fn rejects_invalid_and_oversized_input_without_echo() {
    let mut input = b"private-example".to_vec();
    for size in [input.len(), 4 * 1024 * 1024 + 1] {
        input.resize(size, b' ');
        let output = run(&input, "UTC");
        assert!(!output.status.success());
        assert!(output.stdout.is_empty());
        let error = String::from_utf8(output.stderr).unwrap();
        assert!(!error.contains("private-example"));
        assert_eq!(error.contains("too large"), size > 4 * 1024 * 1024);
    }
}

#[cfg(unix)]
#[test]
fn local_fallback_and_zone_switch() {
    use serde_json::{json, Value};
    let mut request = json!({
        "accountScope": "A", "statisticsTimeZone": "local", "nowMs": 1793595600000_i64,
        "sample": {"balance": 10, "sampledAtMs": 1793595600000_i64},
        "observation": {
            "accountScope": "A", "coveredFromMs": 1793505600000_i64, "asOfMs": 1793595600000_i64,
            "events": [
                {"atMs": 1793511000000_i64, "charged": 2},
                {"atMs": 1793514600000_i64, "charged": 3}
            ]
        }
    });
    let query = |req: &Value, zone| -> Value {
        let out = run(&serde_json::to_vec(req).unwrap(), zone);
        assert!(out.status.success());
        serde_json::from_slice(&out.stdout).unwrap()
    };
    let ny = query(&request, "America/New_York");
    assert_eq!(ny["days"][5]["startMs"], 1793505600000_i64);
    assert_eq!(ny["days"][6]["startMs"], 1793595600000_i64);
    assert_eq!(ny["days"][5]["amount"], 5.0);
    assert_eq!(ny["days"][5]["coverage"], "complete");
    request["previous"] = ny["state"].clone();
    request["sample"] = Value::Null;
    request["observation"] = Value::Null;
    let utc = query(&request, "UTC");
    assert_eq!(utc["isCurrentDay"], false);
    assert_eq!(utc["days"][6]["amount"], 0.0);
}
