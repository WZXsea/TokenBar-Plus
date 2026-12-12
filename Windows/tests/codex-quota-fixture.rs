//! A deterministic, offline responder for the native integration test only.
use std::{
    io::{self, BufRead},
    time::{SystemTime, UNIX_EPOCH},
};

fn main() {
    for line in io::stdin().lock().lines().map_while(Result::ok) {
        if line.contains("\"initialize\"") {
            println!("{}", r#"{"id":1,"result":{}}"#);
        } else if line.contains("\"account/rateLimits/read\"") {
            let now = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_secs();
            let reply = r#"{"id":2,"result":{"rateLimits":{"planType":"pro","primary":{"usedPercent":22,"windowDurationMins":300,"resetsAt":SHORT},"secondary":{"usedPercent":48,"windowDurationMins":10080,"resetsAt":WEEK}}}}"#;
            println!(
                "{}",
                reply
                    .replace("SHORT", &(now + 7200).to_string())
                    .replace("WEEK", &(now + 172800).to_string())
            );
            return;
        }
    }
}
