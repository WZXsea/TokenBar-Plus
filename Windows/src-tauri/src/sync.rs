use serde::{Deserialize, Serialize};
use std::{borrow::Borrow, collections::BTreeMap, path::Path};
use tokenbar_helper::ActivitySnapshot;
use zeroize::{Zeroize, Zeroizing};

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Remote {
    pub device_id: String,
    pub device_name: String,
    pub snapshot: ActivitySnapshot,
}

#[cfg(windows)]
pub(super) fn crypt(input: &[u8], protect: bool) -> Result<Vec<u8>, String> {
    use windows_sys::Win32::{
        Foundation::LocalFree,
        Security::Cryptography::{
            CryptProtectData, CryptUnprotectData, CRYPTPROTECT_UI_FORBIDDEN, CRYPT_INTEGER_BLOB,
        },
    };
    if input.is_empty() || input.len() > 65 * 1024 * 1024 {
        return Err("同步凭据大小无效。".into());
    }
    let source = CRYPT_INTEGER_BLOB {
        cbData: input.len() as u32,
        pbData: input.as_ptr() as *mut _,
    };
    let mut output = CRYPT_INTEGER_BLOB {
        cbData: 0,
        pbData: std::ptr::null_mut(),
    };
    // DPAPI binds the encrypted token to the current Windows user.
    unsafe {
        let ok = if protect {
            CryptProtectData(
                &source,
                std::ptr::null(),
                std::ptr::null(),
                std::ptr::null(),
                std::ptr::null(),
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut output,
            )
        } else {
            CryptUnprotectData(
                &source,
                std::ptr::null_mut(),
                std::ptr::null(),
                std::ptr::null(),
                std::ptr::null(),
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut output,
            )
        };
        if ok == 0 {
            return Err("Windows 无法保护或解密同步凭据。".into());
        }
        let bytes = std::slice::from_raw_parts_mut(output.pbData, output.cbData as usize);
        let copy = bytes.to_vec();
        bytes.zeroize();
        LocalFree(output.pbData.cast());
        Ok(copy)
    }
}
#[cfg(not(windows))]
pub(super) fn crypt(_: &[u8], _: bool) -> Result<Vec<u8>, String> {
    Err("同步凭据存储需要 Windows DPAPI。".into())
}

pub fn save_token(dir: &Path, token: String) -> Result<(), String> {
    let token = Zeroizing::new(token);
    if !(32..=512).contains(&token.len())
        || !token.is_ascii()
        || token.chars().any(char::is_whitespace)
    {
        return Err("同步访问令牌须为 32–512 个不含空白的 ASCII 字符。".into());
    }
    let protected = crypt(token.as_bytes(), true)?;
    let temp = dir.join("sync-token.tmp");
    std::fs::write(&temp, protected).map_err(|_| "无法保存同步凭据。")?;
    std::fs::rename(temp, dir.join("sync-token.protected")).map_err(|_| "无法保存同步凭据。".into())
}
pub fn has_token(dir: &Path) -> bool {
    dir.join("sync-token.protected").is_file()
}

// Choose a device's newest observation before checking the statistics day or time zone.
// Filtering first could silently use a stale observation from before a settings change.
pub fn latest_by_device<T: Borrow<Remote>>(
    rows: impl IntoIterator<Item = T>,
) -> BTreeMap<String, T> {
    let mut latest = BTreeMap::<String, T>::new();
    for row in rows {
        let id = row.borrow().device_id.to_ascii_lowercase();
        if latest.get(&id).is_none_or(|old| {
            row.borrow().snapshot.generated_at_ms > old.borrow().snapshot.generated_at_ms
        }) {
            latest.insert(id, row);
        }
    }
    latest
}

fn latest_day(snapshot: &ActivitySnapshot) -> Option<&str> {
    snapshot.days.iter().map(|day| day.date.as_str()).max()
}

fn displayed(dashboard: &crate::Dashboard, platform: &str) -> Option<(i64, f64)> {
    let local = dashboard.snapshot.as_deref()?;
    let day = latest_day(local);
    let mut snapshots = vec![local];
    if day.is_some() && dashboard.settings.sync_enabled && dashboard.settings.sync_all_devices {
        snapshots.extend(
            latest_by_device(dashboard.remote_snapshots.iter())
                .into_values()
                .map(|row| &row.snapshot)
                .filter(|snapshot| {
                    snapshot.schema_version > 0
                        && snapshot.timezone == local.timezone
                        && latest_day(snapshot) == day
                }),
        );
    }
    snapshots
        .into_iter()
        .filter_map(|snapshot| {
            snapshot
                .sources
                .iter()
                .find(|s| s.platform == platform)
                .map(|s| &s.today)
        })
        .map(|totals| {
            let t = &totals.tokens;
            let count = [t.input, t.output, t.cache_read, t.cache_write, t.reasoning]
                .into_iter()
                .fold(0_i64, |sum, n| sum.saturating_add(n.max(0)));
            (count, totals.cost_usd.max(0.0))
        })
        .reduce(|a, b| (a.0.saturating_add(b.0), (a.1 + b.1).min(f64::MAX)))
}

pub fn displayed_today(dashboard: &crate::Dashboard, platform: &str) -> Option<i64> {
    displayed(dashboard, platform).map(|v| v.0)
}

pub fn displayed_cost(dashboard: &crate::Dashboard, platform: &str) -> Option<f64> {
    displayed(dashboard, platform).map(|v| v.1)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn device_identity_and_recency_match_the_panel() {
        let make = |id: &str, at: i64| Remote {
            device_id: id.into(),
            device_name: "Device".into(),
            snapshot: tokenbar_helper::build_snapshot(
                vec![],
                chrono::NaiveDate::from_ymd_opt(2026, 12, 13).unwrap(),
                at,
                "UTC".into(),
                7,
            )
            .unwrap(),
        };
        let rows = [
            make("test", 12),
            make("TEST", 15),
            make("Test", 13),
            make("b", 7),
        ];
        let newest = latest_by_device(&rows);
        assert_eq!(newest.len(), 2);
        assert_eq!(newest["test"].snapshot.generated_at_ms, 15);
        assert_eq!(latest_by_device(rows)["test"].snapshot.generated_at_ms, 15);
    }

    #[cfg(windows)]
    #[test]
    fn dpapi_round_trip_and_disk_never_contain_plaintext() {
        let dir = tempfile::tempdir().unwrap();
        let token = "test-only-credential-12345678901234567890";
        save_token(dir.path(), token.into()).unwrap();
        let bytes = std::fs::read(dir.path().join("sync-token.protected")).unwrap();
        assert!(!bytes
            .windows(token.len())
            .any(|window| window == token.as_bytes()));
        assert_eq!(crypt(&bytes, false).unwrap(), token.as_bytes());
    }
    #[test]
    fn invalid_token_is_not_saved() {
        let dir = tempfile::tempdir().unwrap();
        assert!(save_token(dir.path(), "short".into()).is_err());
        assert!(!has_token(dir.path()));
    }
}
