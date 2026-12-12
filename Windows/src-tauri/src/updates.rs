use reqwest::{redirect::Policy, Client, Url};
use serde::{Deserialize, Serialize};
use std::{cmp::Ordering, time::Duration};

const REPOSITORY: &str = "https://github.com/WZXsea/TokenBar-Plus";
const FEED: &str = "https://api.github.com/repos/WZXsea/TokenBar-Plus/releases";
const INSTALLED_VERSION: &str = env!("CARGO_PKG_VERSION");
const MAX_RESPONSE_BYTES: usize = 4 * 1024 * 1024;
const MAX_PAGES: u8 = 10;

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Update {
    pub tag: String,
    pub notes: String,
    pub asset_name: String,
}

#[derive(Deserialize)]
struct Release {
    tag_name: String,
    html_url: String,
    draft: bool,
    body: Option<String>,
    assets: Vec<Asset>,
}

#[derive(Deserialize)]
struct Asset {
    name: String,
    state: String,
    size: u64,
    browser_download_url: String,
}

pub async fn check() -> Result<Option<Update>, String> {
    let client = Client::builder()
        .https_only(true)
        .redirect(Policy::none())
        .connect_timeout(Duration::from_secs(5))
        .timeout(Duration::from_secs(10))
        .user_agent(concat!("TokenBar-Windows/", env!("CARGO_PKG_VERSION")))
        .build()
        .map_err(|_| "无法初始化软件更新查询。")?;
    tokio::time::timeout(Duration::from_secs(20), list_updates(&client))
        .await
        .map_err(|_| "软件更新检查超时，请稍后重试。")?
}

async fn list_updates(client: &Client) -> Result<Option<Update>, String> {
    let mut entries = Vec::new();
    for page in 1..=MAX_PAGES {
        let response = client
            .get(format!("{FEED}?per_page=30&page={page}"))
            .header(reqwest::header::ACCEPT, "application/vnd.github+json")
            .send()
            .await
            .map_err(|_| "暂时无法连接 GitHub，请稍后重试。")?;
        if response.status() != reqwest::StatusCode::OK {
            return Err(format!(
                "GitHub 发布源请求失败（HTTP {}）。",
                response.status().as_u16()
            ));
        }
        let more = response
            .headers()
            .get_all(reqwest::header::LINK)
            .iter()
            .filter_map(|link| link.to_str().ok())
            .any(|link| link.contains("rel=\"next\""));
        // Keep all requests on the configured repository, regardless of Link targets.
        let bytes = response_bytes(response).await?;
        let releases: Vec<Release> =
            serde_json::from_slice(&bytes).map_err(|_| "GitHub 发布源返回了无效数据。")?;
        entries.extend(releases);
        if !more {
            return select_update(&entries, INSTALLED_VERSION);
        }
    }
    Err("GitHub 发布列表超过了单次检查范围。".into())
}

async fn response_bytes(mut response: reqwest::Response) -> Result<Vec<u8>, String> {
    if response
        .content_length()
        .is_some_and(|len| len > MAX_RESPONSE_BYTES as u64)
    {
        return Err("GitHub 发布数据超过单次读取上限。".into());
    }
    let mut bytes = Vec::new();
    while let Some(chunk) = response
        .chunk()
        .await
        .map_err(|_| "无法读取 GitHub 发布数据。")?
    {
        if bytes.len() + chunk.len() > MAX_RESPONSE_BYTES {
            return Err("GitHub 发布数据超过单次读取上限。".into());
        }
        bytes.extend_from_slice(&chunk);
    }
    Ok(bytes)
}

pub fn release_url(tag: &str) -> Result<String, String> {
    Version::parse(tag).ok_or("发行版本标签无效。")?;
    let mut url = Url::parse(REPOSITORY).map_err(|_| "发行说明地址无效。")?;
    url.path_segments_mut()
        .map_err(|_| "发行说明地址无效。")?
        .extend(["releases", "tag", tag]);
    Ok(url.into())
}

pub fn asset_url(update: &Update) -> Result<String, String> {
    let tag = &update.tag;
    let version = Version::parse(tag).ok_or("发行版本标签无效。")?;
    installer_rank(&update.asset_name, tag, &version).ok_or("未找到匹配的 Windows 安装包。")?;
    let mut url = Url::parse(REPOSITORY).map_err(|_| "下载地址无效。")?;
    url.path_segments_mut()
        .map_err(|_| "下载地址无效。")?
        .extend(["releases", "download", tag, &update.asset_name]);
    Ok(url.into())
}

fn select_update(entries: &[Release], installed: &str) -> Result<Option<Update>, String> {
    let installed = Version::parse(installed).ok_or("无法识别当前安装版本。")?;
    let mut newest: Option<(Version<'_>, Update)> = None;
    for release in entries.iter().filter(|release| !release.draft) {
        let Some(version) = Version::parse(&release.tag_name) else {
            continue;
        };
        if version <= installed
            || newest
                .as_ref()
                .is_some_and(|(current, _)| &version <= current)
            || !repository_url(&release.html_url, &["tag", &release.tag_name])
        {
            continue;
        }
        let asset = release
            .assets
            .iter()
            .filter(|asset| asset.state == "uploaded" && asset.size > 0)
            .filter_map(|asset| {
                installer_rank(&asset.name, &release.tag_name, &version).map(|rank| (rank, asset))
            })
            .filter(|(_, asset)| {
                repository_url(
                    &asset.browser_download_url,
                    &["download", &release.tag_name, &asset.name],
                )
            })
            .min_by_key(|(rank, asset)| (*rank, asset.name.as_str()));
        if let Some((_, asset)) = asset {
            newest = Some((
                version,
                Update {
                    tag: release.tag_name.clone(),
                    notes: release
                        .body
                        .as_deref()
                        .unwrap_or_default()
                        .chars()
                        .take(32_768)
                        .collect(),
                    asset_name: asset.name.clone(),
                },
            ));
        }
    }
    Ok(newest.map(|(_, update)| update))
}

fn installer_rank(name: &str, tag: &str, version: &Version<'_>) -> Option<u8> {
    let name = name.to_ascii_lowercase();
    let tag = tag.to_ascii_lowercase();
    let version_tag = tag.strip_prefix('v').unwrap_or(&tag);
    let [major, minor, patch] = version.core;
    let core = format!("{major}.{minor}.{patch}");
    for product in ["tokenbar", "tokenbar-plus"] {
        for version in [version_tag, core.as_str()] {
            if name == format!("{product}_{version}_x64-setup.exe") {
                return Some(0);
            }
        }
        for version in [tag.as_str(), version_tag] {
            for architecture in ["x64", "x86_64"] {
                for suffix in ["setup.exe", "nsis.exe"] {
                    if name == format!("{product}-{version}-windows-{architecture}-{suffix}") {
                        return Some(1);
                    }
                }
            }
        }
    }
    None
}

fn repository_url(value: &str, release_path: &[&str]) -> bool {
    let Ok(url) = Url::parse(value) else {
        return false;
    };
    if url.scheme() != "https"
        || url.host_str() != Some("github.com")
        || !url.username().is_empty()
        || url.password().is_some()
        || url.port().is_some()
        || url.query().is_some()
        || url.fragment().is_some()
    {
        return false;
    }
    let Some(mut segments) = url.path_segments() else {
        return false;
    };
    if !segments
        .next()
        .is_some_and(|owner| owner.eq_ignore_ascii_case("WZXsea"))
        || !segments
            .next()
            .is_some_and(|repo| repo.eq_ignore_ascii_case("TokenBar-Plus"))
        || segments.next() != Some("releases")
    {
        return false;
    }
    for &expected in release_path {
        if !segments.next().is_some_and(|segment| {
            segment == expected || segment.replace("%2B", "+").replace("%2b", "+") == expected
        }) {
            return false;
        }
    }
    segments.next().is_none()
}

#[derive(PartialEq, Eq)]
struct Version<'a> {
    core: [u64; 3],
    prerelease: Vec<&'a str>,
}

impl<'a> Version<'a> {
    fn parse(tag: &'a str) -> Option<Self> {
        if tag.len() > 128 {
            return None;
        }
        let tag = tag.strip_prefix('v').unwrap_or(tag);
        let (version, build) = tag.split_once('+').unwrap_or((tag, ""));
        if tag.contains('+') && !build.split('.').all(valid_identifier) {
            return None;
        }
        let (core, prerelease) = match version.split_once('-') {
            Some((core, prerelease)) => {
                let identifiers: Vec<_> = prerelease.split('.').collect();
                if !identifiers
                    .iter()
                    .all(|id| valid_identifier(id) && (!numeric(id) || valid_numeric(id)))
                {
                    return None;
                }
                (core, identifiers)
            }
            None => (version, Vec::new()),
        };
        let mut parts = core.split('.');
        let mut core = [0; 3];
        for place in &mut core {
            let part = parts.next().filter(|part| valid_numeric(part))?;
            *place = part.parse().ok()?;
        }
        parts.next().is_none().then_some(Self { core, prerelease })
    }
}

impl Ord for Version<'_> {
    fn cmp(&self, other: &Self) -> Ordering {
        self.core.cmp(&other.core).then_with(|| {
            match (self.prerelease.is_empty(), other.prerelease.is_empty()) {
                (true, false) => return Ordering::Greater,
                (false, true) => return Ordering::Less,
                _ => {}
            }
            for (left, right) in self.prerelease.iter().zip(&other.prerelease) {
                let ordering = match (numeric(left), numeric(right)) {
                    (true, true) => left.len().cmp(&right.len()).then_with(|| left.cmp(right)),
                    (true, false) => Ordering::Less,
                    (false, true) => Ordering::Greater,
                    (false, false) => left.cmp(right),
                };
                if ordering != Ordering::Equal {
                    return ordering;
                }
            }
            self.prerelease.len().cmp(&other.prerelease.len())
        })
    }
}

impl PartialOrd for Version<'_> {
    fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
        Some(self.cmp(other))
    }
}

fn valid_identifier(value: &str) -> bool {
    !value.is_empty()
        && value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-')
}

fn numeric(value: &str) -> bool {
    value.bytes().all(|byte| byte.is_ascii_digit())
}

fn valid_numeric(value: &str) -> bool {
    !value.is_empty() && numeric(value) && (value.len() == 1 || !value.starts_with('0'))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn release(tag: &str, names: &[&str]) -> Release {
        Release {
            tag_name: tag.into(),
            html_url: release_url(tag).unwrap(),
            draft: false,
            body: Some("说明".into()),
            assets: names
                .iter()
                .map(|name| Asset {
                    name: (*name).into(),
                    state: "uploaded".into(),
                    size: 123,
                    browser_download_url: format!("{REPOSITORY}/releases/download/{tag}/{name}"),
                })
                .collect(),
        }
    }

    #[test]
    fn selects_latest_compatible_upload_across_mac_only_and_draft_releases() {
        let mut draft = release("v9.0.0", &["TokenBar_9.0.0_x64-setup.exe"]);
        draft.draft = true;
        let releases = [
            release(
                "v0.4.0",
                &[
                    "TokenBar_0.4.0_arm64-setup.exe",
                    "TokenBar-Plus-v0.4.0-macos-arm64.dmg",
                ],
            ),
            release(
                "v0.3.0-plus.10",
                &["TokenBar-Plus-v0.3.0-plus.10-windows-x64-nsis.exe"],
            ),
            release("v0.3.0-plus.2", &["TokenBar_0.3.0_x64-setup.exe"]),
            release("v0.1.0", &["TokenBar_0.1.0_x64-setup.exe"]),
            draft,
        ];
        let result = select_update(&releases, "0.1.0").unwrap().unwrap();
        assert_eq!(result.tag, "v0.3.0-plus.10");
        assert_eq!(result.notes, "说明");
        assert_eq!(asset_url(&result).unwrap(), format!("{REPOSITORY}/releases/download/v0.3.0-plus.10/TokenBar-Plus-v0.3.0-plus.10-windows-x64-nsis.exe"));
        let mut wrong_arch = result.clone();
        wrong_arch.asset_name = "TokenBar_0.3.0_arm64-setup.exe".into();
        assert!(asset_url(&wrong_arch).is_err());
        assert_eq!(
            result.asset_name,
            "TokenBar-Plus-v0.3.0-plus.10-windows-x64-nsis.exe"
        );
        assert!(select_update(&releases, "0.3.0").unwrap().is_none());
    }

    #[test]
    fn rejects_untrusted_release_links_and_incompatible_names() {
        let mut outside = release("v1.0.1", &["TokenBar_1.0.1_x64-setup.exe"]);
        outside.assets[0].browser_download_url = "https://github.com@evil.example/file.exe".into();
        let mut redirected = release("v1.0.2", &["TokenBar_1.0.2_x64-setup.exe"]);
        redirected.html_url = "https://github.com/another/TokenBar-Plus/releases/tag/v1.0.2".into();
        let mut pending = release("v1.0.3", &["TokenBar_1.0.3_x64-setup.exe"]);
        pending.assets[0].state = "new".into();
        let releases = [
            outside,
            redirected,
            pending,
            release(
                "v1.0.4",
                &[
                    "TokenBar_1.0.0_x64-setup.exe",
                    "TokenBar_1.0.4_x64-setup.exe.sig",
                    "TokenBar_1.0.4_x64.msi",
                ],
            ),
        ];
        assert!(select_update(&releases, "0.1.0").unwrap().is_none());
        assert!(release_url("v1.2.3?next=https://evil.example").is_err());
        assert!(release_url("v1.2.3/../../").is_err());
        assert!(release_url("v1.2.3-rc.01").is_err());
        assert_eq!(
            release_url("v1.2.3+build.1").unwrap(),
            format!("{REPOSITORY}/releases/tag/v1.2.3+build.1")
        );
    }
}
