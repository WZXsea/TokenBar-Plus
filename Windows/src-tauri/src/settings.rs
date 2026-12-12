use serde::{Deserialize, Serialize};
use std::fs;
use std::path::{Path, PathBuf};
use tokenbar_helper::custom_pricing::{CustomPricing, PriceOverride};
use tokenbar_helper::StatisticsTimeZone;

pub const PLATFORMS: [&str; 6] = [
    "codex",
    "claude",
    "grok",
    "antigravity",
    "zcode",
    "workbuddy",
];
const METRICS: [&str; 7] = [
    "todayTokens",
    "weeklyRemaining",
    "sessionRemaining",
    "speed",
    "todayCost",
    "credits",
    "hidden",
];
const SECTIONS: [&str; 8] = [
    "speed", "credits", "quota", "today", "weekly", "history", "recent", "memory",
];

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default, deny_unknown_fields)]
pub struct Settings {
    pub refresh_seconds: u64,
    pub recent_limit: usize,
    pub theme: String,
    pub accent_color: String,
    pub sections: Vec<String>,
    pub quota_pointer: String,
    pub quota_pointer_position: String,
    pub quota_line_style: String,
    pub check_for_updates: bool,
    pub show_claude: bool,
    pub show_grok: bool,
    pub show_antigravity: bool,
    pub show_zcode: bool,
    pub show_workbuddy: bool,
    pub statistics_time_zone: StatisticsTimeZone,
    pub custom_pricing: Vec<PriceOverride>,
    pub autostart: bool,
    pub codex_home: String,
    pub claude_home: String,
    pub grok_home: String,
    pub antigravity_home: String,
    pub zcode_home: String,
    pub workbuddy_home: String,
    pub codex_binary: String,
    pub memory_enabled: bool,
    pub sync_enabled: bool,
    pub sync_endpoint: String,
    pub sync_device_name: String,
    pub sync_all_devices: bool,
    pub taskbar_enabled: bool,
    pub taskbar_platform: String,
    pub taskbar_position: String,
    pub taskbar_top: String,
    pub taskbar_bottom: String,
    pub taskbar_sparkline: bool,
    pub taskbar_rotate_models: bool,
    pub uses_weekday_weekly_pacing: bool,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            refresh_seconds: 5,
            recent_limit: 3,
            theme: "system".into(),
            accent_color: "#478B76".into(),
            sections: SECTIONS.iter().map(|s| s.to_string()).collect(),
            quota_pointer: "swallow".into(),
            quota_pointer_position: "orbit".into(),
            quota_line_style: "thin".into(),
            check_for_updates: true,
            show_claude: true,
            show_grok: true,
            show_antigravity: true,
            show_zcode: false,
            show_workbuddy: false,
            statistics_time_zone: StatisticsTimeZone::Utc,
            custom_pricing: Vec::new(),
            autostart: false,
            codex_home: String::new(),
            claude_home: String::new(),
            grok_home: String::new(),
            antigravity_home: String::new(),
            zcode_home: String::new(),
            workbuddy_home: String::new(),
            codex_binary: String::new(),
            memory_enabled: false,
            sync_enabled: false,
            sync_endpoint: String::new(),
            sync_device_name: std::env::var("COMPUTERNAME").unwrap_or_else(|_| "Windows".into()),
            sync_all_devices: true,
            taskbar_enabled: true,
            taskbar_platform: "all".into(),
            taskbar_position: "right".into(),
            taskbar_top: "todayTokens".into(),
            taskbar_bottom: "weeklyRemaining".into(),
            taskbar_sparkline: true,
            taskbar_rotate_models: true,
            uses_weekday_weekly_pacing: false,
        }
    }
}

impl Settings {
    pub fn shows(&self, platform: &str) -> bool {
        match platform {
            "codex" => true,
            "claude" => self.show_claude,
            "grok" => self.show_grok,
            "antigravity" => self.show_antigravity,
            "zcode" => self.show_zcode,
            "workbuddy" => self.show_workbuddy,
            _ => false,
        }
    }

    pub fn same_roots(&self, other: &Self) -> bool {
        self.codex_home == other.codex_home
            && self.claude_home == other.claude_home
            && self.grok_home == other.grok_home
            && self.antigravity_home == other.antigravity_home
            && self.zcode_home == other.zcode_home
            && self.workbuddy_home == other.workbuddy_home
    }

    pub fn validate(&self) -> Result<(), String> {
        self.price_file()?;
        if (self.taskbar_platform != "all" && !PLATFORMS.contains(&self.taskbar_platform.as_str()))
            || !["left", "right"].contains(&self.taskbar_position.as_str())
            || !METRICS.contains(&self.taskbar_top.as_str())
            || !METRICS.contains(&self.taskbar_bottom.as_str())
            || (self.taskbar_enabled
                && self.taskbar_top == "hidden"
                && self.taskbar_bottom == "hidden")
        {
            return Err("任务栏显示设置无效。".into());
        }
        if self.taskbar_enabled
            && self.taskbar_platform != "all"
            && !self.shows(&self.taskbar_platform)
        {
            return Err("请先开启对应平台的显示，再将它放入任务栏。".into());
        }
        if !matches!(self.refresh_seconds, 1 | 2 | 5 | 10 | 30 | 60..=3600)
            || !matches!(self.recent_limit, 3 | 5..=100)
        {
            return Err("请选择有效的刷新间隔和最近会话数量。".into());
        }
        if !["system", "dark", "light"].contains(&self.theme.as_str()) {
            return Err("无效的主题。".into());
        }
        if self.accent_color.len() != 7
            || !self.accent_color.starts_with('#')
            || !self.accent_color[1..]
                .bytes()
                .all(|v| v.is_ascii_hexdigit())
            || !["swallow", "nib"].contains(&self.quota_pointer.as_str())
            || !["orbit", "center"].contains(&self.quota_pointer_position.as_str())
            || !["thin", "thick"].contains(&self.quota_line_style.as_str())
            || self.sections.len() > SECTIONS.len()
            || self.sections.iter().enumerate().any(|(i, name)| {
                !SECTIONS.contains(&name.as_str()) || self.sections[..i].contains(name)
            })
        {
            return Err("主题色、额度指针或区块设置无效。".into());
        }
        for path in [
            &self.codex_home,
            &self.claude_home,
            &self.grok_home,
            &self.antigravity_home,
            &self.zcode_home,
            &self.workbuddy_home,
        ] {
            if !path.is_empty() && (!Path::new(path).is_absolute() || !Path::new(path).is_dir()) {
                return Err("数据目录须为存在的绝对路径。".into());
            }
        }
        if !self.codex_binary.is_empty() {
            let path = Path::new(&self.codex_binary);
            if !path.is_absolute()
                || !path.is_file()
                || !path
                    .extension()
                    .is_some_and(|s| s.eq_ignore_ascii_case("exe"))
            {
                return Err("Codex 路径须指向现有的 .exe 文件。".into());
            }
        }
        if self.sync_enabled {
            tokenbar_sync::sync_client::Endpoint::parse(&self.sync_endpoint)
                .map_err(|_| "同步地址须为 HTTPS 服务地址；本机回环地址可使用 HTTP。")?;
            tokenbar_sync::config::tokenbar_sync_device_name(&self.sync_device_name)
                .map_err(|_| "设备名称无效。")?;
        }
        Ok(())
    }

    pub fn price_file(&self) -> Result<Option<Vec<u8>>, String> {
        if self.custom_pricing.is_empty() {
            return Ok(None);
        }
        let data = serde_json::to_vec(&serde_json::json!({
            "schemaVersion": 1, "overrides": &self.custom_pricing
        }))
        .map_err(|_| "自定义价格无法编码。")?;
        CustomPricing::from_json(&data)?;
        Ok(Some(data))
    }

    pub fn root(&self, platform: &str) -> PathBuf {
        let (custom, key, name) = match platform {
            "claude" => (&self.claude_home, "CLAUDE_CONFIG_DIR", ".claude"),
            "grok" => (&self.grok_home, "GROK_HOME", ".grok"),
            "antigravity" => (
                &self.antigravity_home,
                "ANTIGRAVITY_HOME",
                ".gemini/antigravity",
            ),
            "zcode" => (&self.zcode_home, "ZCODE_DATA_BASE_DIR", ""),
            "workbuddy" => (&self.workbuddy_home, "WORKBUDDY_CONFIG_DIR", ".workbuddy"),
            _ => (&self.codex_home, "CODEX_HOME", ".codex"),
        };
        if !custom.is_empty() {
            return PathBuf::from(custom);
        }
        std::env::var_os(key)
            .filter(|v| !v.is_empty())
            .map(PathBuf::from)
            .unwrap_or_else(|| user_home().join(name))
    }
}

pub fn user_home() -> PathBuf {
    std::env::var_os("USERPROFILE")
        .or_else(|| std::env::var_os("HOME"))
        .map(PathBuf::from)
        .unwrap_or_default()
}

pub fn load(dir: &Path) -> Result<Settings, String> {
    let path = dir.join("settings.json");
    if !path.exists() {
        let mut settings = Settings::default();
        settings.show_zcode = settings.root("zcode").join(".zcode").is_dir();
        settings.show_workbuddy = settings.root("workbuddy").is_dir();
        return Ok(settings);
    }
    let bytes = std::fs::read(path).map_err(|_| "无法读取设置文件。")?;
    let settings: Settings = serde_json::from_slice(&bytes).map_err(|_| "设置文件格式无效。")?;
    // Paths can become unavailable between launches. Validate those when saving.
    Ok(settings)
}

/// Import sync configuration created inside the Codex packaged-app cache when
/// the unpackaged Windows client is launched from Explorer. Windows can give a
/// packaged parent and an unpackaged child different LocalAppData views even
/// though both paths print the same. The unpackaged client's own settings and
/// sync files take precedence once it has been configured.
pub fn migrate_from_packaged_peer(dir: &Path) {
    let Some(local) = std::env::var_os("LOCALAPPDATA").map(PathBuf::from) else {
        return;
    };
    migrate_from_packages(dir, &local.join("Packages"));
}

fn migrate_from_packages(dir: &Path, packages: &Path) {
    if [
        "settings.json",
        "settings.pre-parity.json",
        "sync-token.protected",
        "device.json",
        "sync-state.protected",
    ]
    .into_iter()
    .any(|name| !matches!(fs::symlink_metadata(dir.join(name)), Err(error) if error.kind() == std::io::ErrorKind::NotFound))
    {
        return;
    }
    let Ok(target) = load(dir) else {
        return;
    };
    let Ok(entries) = fs::read_dir(packages) else {
        return;
    };
    for entry in entries.flatten() {
        let name = entry.file_name();
        let name = name.to_string_lossy();
        if !name.starts_with("OpenAI.Codex_") {
            continue;
        }
        let source_dir = entry
            .path()
            .join("LocalCache")
            .join("Local")
            .join("com.wuruoye.tokenbar.windows");
        let Ok(source) = load(&source_dir) else {
            continue;
        };
        if !source.sync_enabled || !crate::sync::has_token(&source_dir) {
            continue;
        }
        let mut merged = target.clone();
        merged.sync_enabled = true;
        merged.sync_endpoint = source.sync_endpoint;
        merged.sync_device_name = source.sync_device_name;
        merged.sync_all_devices = source.sync_all_devices;
        let mut copied = Vec::new();
        let migration = (|| {
            for file in [
                "sync-token.protected",
                "device.json",
                "sync-state.protected",
            ] {
                let destination = dir.join(file);
                copy_file(&source_dir.join(file), &destination)
                    .map_err(|error| (file, error.to_string()))?;
                copied.push(destination);
            }
            save(dir, &merged).map_err(|error| ("settings", error))
        })();
        if let Err((step, error)) = migration {
            for destination in copied {
                let _ = fs::remove_file(destination);
            }
            crate::diagnostics::record(
                "sync-migration-failed",
                serde_json::json!({"step":step,"error":error}),
            );
            continue;
        }
        crate::diagnostics::record("sync-migration-complete", serde_json::json!({}));
        break;
    }
}

fn copy_file(source: &Path, target: &Path) -> std::io::Result<()> {
    let bytes = fs::read(source)?;
    if bytes.len() > 64 * 1024 * 1024 {
        return Err(std::io::Error::new(
            std::io::ErrorKind::InvalidData,
            "sync migration file exceeds 64 MiB",
        ));
    }
    let temp = target.with_extension(format!("migrate-{}.tmp", std::process::id()));
    fs::write(&temp, bytes)?;
    fs::rename(temp, target)
}

// The settings file owns the rules. Rebuild the helper's read-only input on launch
// so an interrupted settings save can never become the next session's price list.
pub fn export_prices(dir: &Path, settings: &Settings) -> Result<(), String> {
    let path = dir.join("custom-pricing.json");
    if let Some(data) = settings.price_file()? {
        let temp = dir.join("custom-pricing.tmp");
        fs::write(&temp, data)
            .and_then(|_| fs::rename(temp, path))
            .map_err(|_| "无法保存本机自定义价格。")?;
    } else if path.is_file() {
        fs::remove_file(path).map_err(|_| "无法移除旧价格文件。")?;
    }
    Ok(())
}

pub fn save(dir: &Path, settings: &Settings) -> Result<(), String> {
    let data = serde_json::to_vec_pretty(settings).map_err(|e| e.to_string())?;
    std::fs::create_dir_all(dir).map_err(|_| "无法创建设置目录。")?;
    // Older clients reject additional keys. Keep the original bytes for a rollback.
    let previous = dir.join("settings.pre-parity.json");
    if !previous.exists() {
        if let Ok(old) = fs::read(dir.join("settings.json")) {
            if serde_json::from_slice::<serde_json::Value>(&old)
                .is_ok_and(|json| json.is_object() && json.get("taskbarTop").is_none())
            {
                let backup = dir.join("settings.pre-parity.tmp");
                fs::write(&backup, old)
                    .and_then(|_| fs::rename(backup, previous))
                    .map_err(|_| "无法备份旧版设置，已保留原文件。")?;
            }
        }
    }
    let temp = dir.join("settings.tmp");
    std::fs::write(&temp, data).map_err(|_| "无法写入设置。")?;
    export_prices(dir, settings)?;
    if fs::rename(temp, dir.join("settings.json")).is_err() {
        if let Ok(old) = load(dir) {
            let _ = export_prices(dir, &old);
        }
        return Err("无法保存设置。".into());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn packaged_sync_migration_only_seeds_an_unconfigured_target() {
        let temp = tempfile::tempdir().unwrap();
        let packages = temp.path().join("Packages");
        let source =
            packages.join("OpenAI.Codex_fixture/LocalCache/Local/com.wuruoye.tokenbar.windows");
        let source_settings = Settings {
            sync_enabled: true,
            sync_device_name: "Packaged fixture".into(),
            ..Default::default()
        };
        save(&source, &source_settings).unwrap();
        for name in [
            "sync-token.protected",
            "device.json",
            "sync-state.protected",
        ] {
            fs::write(source.join(name), b"packaged fixture").unwrap();
        }

        let target = temp.path().join("unpackaged");
        fs::create_dir(&target).unwrap();
        migrate_from_packages(&target, &packages);
        assert!(load(&target).unwrap().sync_enabled);
        assert_eq!(
            fs::read(target.join("device.json")).unwrap(),
            b"packaged fixture"
        );

        let disabled = Settings {
            sync_enabled: false,
            sync_device_name: "Local fixture".into(),
            ..Default::default()
        };
        save(&target, &disabled).unwrap();
        for name in [
            "sync-token.protected",
            "device.json",
            "sync-state.protected",
        ] {
            fs::remove_file(target.join(name)).unwrap();
        }
        migrate_from_packages(&target, &packages);
        assert!(!load(&target).unwrap().sync_enabled);
        assert_eq!(load(&target).unwrap().sync_device_name, "Local fixture");
        assert!(!target.join("sync-token.protected").exists());
        assert!(!target.join("device.json").exists());

        let existing_identity = temp.path().join("identity-only");
        fs::create_dir(&existing_identity).unwrap();
        fs::write(existing_identity.join("device.json"), b"existing identity").unwrap();
        migrate_from_packages(&existing_identity, &packages);
        assert!(!existing_identity.join("settings.json").exists());
        assert_eq!(
            fs::read(existing_identity.join("device.json")).unwrap(),
            b"existing identity"
        );

        let failed = temp.path().join("failed-copy");
        fs::create_dir(&failed).unwrap();
        fs::remove_file(source.join("sync-state.protected")).unwrap();
        migrate_from_packages(&failed, &packages);
        assert!(!failed.join("sync-token.protected").exists());
        assert!(!failed.join("device.json").exists());
    }
    #[test]
    fn pricing_file_is_checked_and_removed_when_the_last_rule_is_deleted() {
        let dir = tempfile::tempdir().unwrap();
        let mut settings: Settings = serde_json::from_value(serde_json::json!({
            "customPricing": [{
                "id": "456be26a-8772-41b2-8c48-dd1fb410a535",
                "platform": "codex", "modelID": "fixture", "serviceTier": "fast",
                "inputPerMillion": 1, "cachedInputPerMillion": 2,
                "cacheWritePerMillion": 3, "outputPerMillion": 4, "enabled": true
            }]
        }))
        .unwrap();
        save(dir.path(), &settings).unwrap();
        let path = dir.path().join("custom-pricing.json");
        assert!(CustomPricing::from_file(&path).is_ok());
        settings
            .custom_pricing
            .push(settings.custom_pricing[0].clone());
        assert!(settings.validate().is_err());
        assert!(save(dir.path(), &settings).is_err());
        assert_eq!(load(dir.path()).unwrap().custom_pricing.len(), 1);
        settings.custom_pricing.clear();
        save(dir.path(), &settings).unwrap();
        assert!(!path.exists());
    }
    #[test]
    fn old_preferences_keep_their_values_and_an_exact_rollback_copy() {
        let dir = tempfile::tempdir().unwrap();
        let old =
            br#"{"refreshSeconds":600,"recentLimit":19,"showGrok":false,"taskbarPosition":"left"}"#;
        fs::write(dir.path().join("settings.json"), old).unwrap();
        let mut settings = load(dir.path()).unwrap();
        assert_eq!(settings.refresh_seconds, 600);
        assert_eq!(settings.recent_limit, 19);
        assert_eq!(settings.statistics_time_zone, StatisticsTimeZone::Utc);
        assert!(!settings.shows("grok"));
        assert_eq!(settings.taskbar_position, "left");
        settings.show_workbuddy = true;
        settings.taskbar_platform = "workbuddy".into();
        settings.taskbar_bottom = "speed".into();
        settings.statistics_time_zone = StatisticsTimeZone::Local;
        settings.validate().unwrap();
        save(dir.path(), &settings).unwrap();
        settings.refresh_seconds = 2;
        save(dir.path(), &settings).unwrap();
        assert_eq!(
            fs::read(dir.path().join("settings.pre-parity.json")).unwrap(),
            old
        );
        let json = serde_json::to_value(load(dir.path()).unwrap()).unwrap();
        assert_eq!(json["taskbarBottom"], "speed");
        assert_eq!(json["showWorkbuddy"], true);
        assert_eq!(json["statisticsTimeZone"], "local");
        assert_eq!(json["refreshSeconds"], 2);
    }
    #[test]
    fn taskbar_requires_a_visible_metric_and_platform() {
        let mut settings = Settings {
            taskbar_top: "hidden".into(),
            taskbar_bottom: "hidden".into(),
            ..Settings::default()
        };
        assert!(settings.validate().is_err());
        settings.taskbar_top = "todayCost".into();
        settings.taskbar_platform = "zcode".into();
        assert!(settings.validate().is_err());
        settings.show_zcode = true;
        settings.validate().unwrap();
        settings.taskbar_top = "invalid".into();
        assert!(settings.validate().is_err());
    }
    #[test]
    fn settings_reject_unbounded_refresh_and_unknown_theme() {
        let mut settings = Settings::default();
        assert!(settings.validate().is_ok());
        settings.refresh_seconds = 0;
        assert!(settings.validate().is_err());
        settings.refresh_seconds = 60;
        settings.theme = "unknown".into();
        assert!(settings.validate().is_err());
    }
    #[test]
    fn settings_replace_existing_file_without_losing_values() {
        let dir = tempfile::tempdir().unwrap();
        let mut settings = Settings::default();
        save(dir.path(), &settings).unwrap();
        settings.show_grok = false;
        save(dir.path(), &settings).unwrap();
        assert!(!load(dir.path()).unwrap().show_grok);
    }
    #[test]
    fn existing_preferences_enable_taskbar_without_resetting_other_settings() {
        let settings: Settings =
            serde_json::from_str(r#"{"refreshSeconds":600,"showClaude":false}"#).unwrap();
        assert!(settings.taskbar_enabled);
        assert_eq!(settings.taskbar_platform, "all");
        assert_eq!(settings.refresh_seconds, 600);
        assert!(!settings.show_claude);
        assert!(!settings.uses_weekday_weekly_pacing);
    }
}
