use serde::{Deserialize, Serialize};
use std::{
    fs,
    path::{Path, PathBuf},
    sync::Mutex,
};

#[derive(Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Preferences {
    skin: String,
    follows_system: bool,
    light_skin: String,
    dark_skin: String,
    texture_enabled: bool,
    compact: bool,
}

impl Preferences {
    fn initial(legacy: bool) -> Self {
        Self {
            skin: if legacy { "glass" } else { "graphite" }.into(),
            follows_system: false,
            light_skin: "paper".into(),
            dark_skin: "graphite".into(),
            texture_enabled: true,
            compact: false,
        }
    }
}

pub struct Store {
    path: PathBuf,
    preferences: Mutex<Preferences>,
}

impl Store {
    pub fn open(dir: &Path, previously_launched: bool) -> Self {
        let path = dir.join("appearance.json");
        let legacy = previously_launched
            || [
                "settings.json",
                "settings.pre-parity.json",
                "quota-cache.json",
            ]
            .iter()
            .any(|name| dir.join(name).is_file());
        let saved = fs::read(&path)
            .ok()
            .and_then(|bytes| serde_json::from_slice(&bytes).ok());
        let preferences = saved.unwrap_or_else(|| {
            let initial = Preferences::initial(legacy);
            if !path.exists() {
                let _ = Self::write(&path, &initial);
            }
            initial
        });
        Self {
            path,
            preferences: Mutex::new(preferences),
        }
    }

    fn write(path: &Path, preferences: &Preferences) -> Result<(), String> {
        let bytes = serde_json::to_vec_pretty(preferences).map_err(|error| error.to_string())?;
        let temp = path.with_extension("tmp");
        fs::write(&temp, bytes)
            .and_then(|_| fs::rename(temp, path))
            .map_err(|error| format!("无法保存外观设置：{error}"))
    }
}

#[tauri::command]
pub fn get_appearance(state: tauri::State<'_, Store>) -> Preferences {
    state
        .preferences
        .lock()
        .unwrap_or_else(|error| error.into_inner())
        .clone()
}

#[tauri::command]
pub fn save_appearance(
    state: tauri::State<'_, Store>,
    preferences: Preferences,
) -> Result<(), String> {
    let mut current = state
        .preferences
        .lock()
        .unwrap_or_else(|error| error.into_inner());
    Store::write(&state.path, &preferences)?;
    *current = preferences;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn first_launch_and_upgrade_keep_their_appearance_across_restarts() {
        let fresh = tempfile::tempdir().unwrap();
        let path = fresh.path();
        assert_eq!(
            Store::open(path, false)
                .preferences
                .into_inner()
                .unwrap()
                .skin,
            "graphite"
        );
        fs::write(path.join("settings.json"), "{}").unwrap();
        assert_eq!(
            Store::open(path, true)
                .preferences
                .into_inner()
                .unwrap()
                .skin,
            "graphite"
        );

        let previous = tempfile::tempdir().unwrap();
        let path = previous.path();
        fs::write(path.join("settings.json"), "{}").unwrap();
        let preferences = Store::open(path, false).preferences.into_inner().unwrap();
        assert_eq!(preferences.skin, "glass");
        Store::write(
            &path.join("appearance.json"),
            &Preferences {
                skin: "cyber".into(),
                ..preferences
            },
        )
        .unwrap();
        assert_eq!(
            Store::open(path, false)
                .preferences
                .into_inner()
                .unwrap()
                .skin,
            "cyber"
        );
    }
}
