use crate::{process, settings::Settings};
use std::{
    ffi::OsString,
    path::{Path, PathBuf},
    process::Stdio,
    time::Duration,
};
use tokenbar_helper::ActivitySnapshot;
use tokio::{
    io::{self, AsyncBufReadExt, AsyncWriteExt, BufReader},
    process::{Child, ChildStdin, ChildStdout, Command},
    task::JoinHandle,
};

pub(crate) const SNAPSHOT_TIMEOUT: Duration = Duration::from_secs(120);

#[derive(Default)]
pub struct SnapshotWorker {
    session: Option<Session>,
}

impl SnapshotWorker {
    pub async fn snapshot(
        &mut self,
        path: &Path,
        settings: &Settings,
        args: &[String],
    ) -> Result<ActivitySnapshot, String> {
        let mut command = process::command(path, settings);
        command.arg("serve").env(
            "RAYON_NUM_THREADS",
            std::env::var_os("RAYON_NUM_THREADS").unwrap_or_else(|| "2".into()),
        );
        self.request(command, args, SNAPSHOT_TIMEOUT, process::MAX_OUTPUT_BYTES)
            .await
    }

    pub async fn stop(&mut self) {
        if let Some(session) = self.session.take() {
            session.stop().await;
        }
    }

    async fn request(
        &mut self,
        command: Command,
        args: &[String],
        timeout: Duration,
        maximum_bytes: usize,
    ) -> Result<ActivitySnapshot, String> {
        let identity = LaunchIdentity::from_command(&command);
        let reuse = self.session.as_mut().is_some_and(|session| {
            session.identity == identity && matches!(session.child.try_wait(), Ok(None))
        });
        if !reuse {
            self.stop().await;
        }
        // Keep ownership in this future until the complete response has been validated.
        // Dropping the future kills the active child and discards any partial response.
        let mut session = match self.session.take() {
            Some(session) => session,
            None => Session::spawn(command, identity)?,
        };
        let result = tokio::time::timeout(timeout, session.snapshot(args, maximum_bytes))
            .await
            .unwrap_or_else(|_| Err("本地数据读取超时，请稍后重试。".into()));
        if result.is_ok() {
            self.session = Some(session);
        } else {
            session.stop().await;
        }
        result
    }
}

pub async fn capture_snapshot(
    path: &Path,
    settings: &Settings,
    args: &[String],
) -> Result<ActivitySnapshot, String> {
    let mut command = process::command(path, settings);
    command.args(args);
    let bytes = process::capture(command, SNAPSHOT_TIMEOUT.as_secs()).await?;
    decode_snapshot(&bytes)
}

#[derive(PartialEq, Eq)]
struct LaunchIdentity {
    executable: PathBuf,
    environment: Vec<(OsString, Option<OsString>)>,
}

impl LaunchIdentity {
    fn from_command(command: &Command) -> Self {
        let command = command.as_std();
        Self {
            executable: command.get_program().into(),
            environment: command
                .get_envs()
                .map(|(name, value)| (name.into(), value.map(OsString::from)))
                .collect(),
        }
    }
}

struct Session {
    identity: LaunchIdentity,
    child: Child,
    stdin: ChildStdin,
    stdout: BufReader<ChildStdout>,
    stderr_drain: JoinHandle<()>,
}

impl Session {
    fn spawn(mut command: Command, identity: LaunchIdentity) -> Result<Self, String> {
        let mut child = command
            .kill_on_drop(true)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|_| "无法启动本地辅助程序。")?;
        let stdin = child.stdin.take().ok_or("无法写入辅助程序输入。")?;
        let stdout = child.stdout.take().ok_or("无法读取辅助程序输出。")?;
        let mut stderr = child.stderr.take().ok_or("无法读取辅助程序错误输出。")?;
        let stderr_drain = tokio::spawn(async move {
            let _ = io::copy(&mut stderr, &mut io::sink()).await;
        });
        Ok(Self {
            identity,
            child,
            stdin,
            stdout: BufReader::new(stdout),
            stderr_drain,
        })
    }

    async fn snapshot(
        &mut self,
        args: &[String],
        maximum_bytes: usize,
    ) -> Result<ActivitySnapshot, String> {
        let mut request = serde_json::to_vec(args).map_err(|_| "无法编码快照请求。")?;
        request.push(b'\n');
        self.stdin
            .write_all(&request)
            .await
            .map_err(|_| "无法写入辅助程序输入。")?;
        self.stdin
            .flush()
            .await
            .map_err(|_| "无法写入辅助程序输入。")?;

        let mut response = Vec::new();
        loop {
            let buffer = self
                .stdout
                .fill_buf()
                .await
                .map_err(|_| "读取辅助程序失败。")?;
            if buffer.is_empty() {
                return Err("辅助程序在返回完整快照前退出。".into());
            }
            let newline = buffer.iter().position(|&byte| byte == b'\n');
            let length = newline.unwrap_or(buffer.len());
            if response.len() + length > maximum_bytes {
                return Err("辅助程序输出超过 32 MiB。".into());
            }
            response.extend_from_slice(&buffer[..length]);
            if newline.is_some() {
                if length + 1 != buffer.len() {
                    return Err("辅助程序返回了额外的响应数据。".into());
                }
                self.stdout.consume(length + 1);
                return decode_snapshot(&response);
            }
            self.stdout.consume(length);
        }
    }

    async fn stop(mut self) {
        let _ = self.child.kill().await;
    }
}

impl Drop for Session {
    fn drop(&mut self) {
        self.stderr_drain.abort();
    }
}

fn decode_snapshot(bytes: &[u8]) -> Result<ActivitySnapshot, String> {
    // Helper emits this envelope for rejected CLI arguments or snapshot failures.
    if bytes.starts_with(b"{\"helperError\":") {
        return Err("辅助程序无法生成本地快照。".into());
    }
    let snapshot: ActivitySnapshot =
        serde_json::from_slice(bytes).map_err(|_| "统计数据格式无效。")?;
    if snapshot.schema_version != tokenbar_helper::SCHEMA_VERSION {
        return Err("Helper 版本不匹配。".into());
    }
    Ok(snapshot)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{env, fs};
    use tempfile::TempDir;

    const TEST_TIMEOUT: Duration = Duration::from_secs(5);

    struct Fixture {
        directory: TempDir,
        executable: PathBuf,
    }

    impl Fixture {
        fn new() -> Self {
            let directory = tempfile::tempdir().unwrap();
            let source = directory.path().join("worker.rs");
            fs::write(
                &source,
                include_str!("../tests/fixtures/snapshot_worker.rs"),
            )
            .unwrap();
            let mut snapshot = tokenbar_helper::build_snapshot(
                vec![],
                chrono::NaiveDate::from_ymd_opt(2026, 12, 12).unwrap(),
                -1,
                "UTC".into(),
                1,
            )
            .unwrap();
            fs::write(
                directory.path().join("snapshot.json"),
                serde_json::to_vec(&snapshot).unwrap(),
            )
            .unwrap();
            snapshot.schema_version = 0;
            fs::write(
                directory.path().join("bad-version.json"),
                format!("{}\n", serde_json::to_string(&snapshot).unwrap()),
            )
            .unwrap();
            let executable = directory
                .path()
                .join(format!("fixture{}", env::consts::EXE_SUFFIX));
            let output = std::process::Command::new(env::var_os("RUSTC").unwrap_or("rustc".into()))
                .args(["--edition", "2021"])
                .arg(source)
                .arg("-o")
                .arg(&executable)
                .output()
                .unwrap();
            assert!(
                output.status.success(),
                "{}",
                String::from_utf8_lossy(&output.stderr)
            );
            Self {
                directory,
                executable,
            }
        }

        async fn request(
            &self,
            worker: &mut SnapshotWorker,
            arg: &str,
            environment: &str,
            timeout: Duration,
        ) -> Result<i64, String> {
            let mut command = process::command(&self.executable, &Settings::default());
            command
                .arg("serve")
                .env("TOKENBAR_TEST_STATE", self.directory.path())
                .env("TOKENBAR_TEST_ENVIRONMENT", environment);
            worker
                .request(command, &[arg.into()], timeout, 4096)
                .await
                .map(|snapshot| snapshot.generated_at_ms)
        }
    }

    #[tokio::test]
    async fn reuses_process_with_matching_environment_and_drains_stderr() {
        let fixture = Fixture::new();
        let mut worker = SnapshotWorker::default();
        let settings = Settings::default();
        let first = worker
            .snapshot(&fixture.executable, &settings, &["ok".into()])
            .await
            .unwrap()
            .generated_at_ms;
        for arg in ["目录\"甲\"\\文件", "stderr"] {
            assert_eq!(
                worker
                    .snapshot(&fixture.executable, &settings, &[arg.into()])
                    .await
                    .unwrap()
                    .generated_at_ms,
                first
            );
        }
        let changed = fixture
            .request(&mut worker, "ok", "changed", TEST_TIMEOUT)
            .await
            .unwrap();
        assert_ne!(changed, first);
        worker.stop().await;
        assert_ne!(
            fixture
                .request(&mut worker, "ok", "changed", TEST_TIMEOUT)
                .await
                .unwrap(),
            changed
        );
        worker.stop().await;
        assert!(
            capture_snapshot(
                &fixture.executable,
                &Settings::default(),
                &["one-shot".into()]
            )
            .await
            .unwrap()
            .generated_at_ms
                > 0
        );
    }

    #[tokio::test]
    async fn replaces_process_after_failure() {
        let fixture = Fixture::new();
        let mut worker = SnapshotWorker::default();
        let mut pid = fixture
            .request(&mut worker, "ok", "same", TEST_TIMEOUT)
            .await
            .unwrap();
        for (arg, expected) in [
            ("close", "返回完整快照前退出"),
            ("helper-error", "无法生成本地快照"),
            ("bad-version", "版本不匹配"),
            ("invalid-json", "数据格式无效"),
            ("oversize", "输出超过"),
        ] {
            let error = fixture
                .request(&mut worker, arg, "same", TEST_TIMEOUT)
                .await
                .unwrap_err();
            assert!(error.contains(expected), "{arg}: {error}");
            let replacement = fixture
                .request(&mut worker, "ok", "same", TEST_TIMEOUT)
                .await
                .unwrap();
            assert_ne!(replacement, pid);
            pid = replacement;
        }
        worker.stop().await;
    }

    #[tokio::test]
    async fn replaces_process_after_timeout_and_cancellation() {
        let fixture = Fixture::new();
        let mut worker = SnapshotWorker::default();
        let mut pid = fixture
            .request(&mut worker, "ok", "same", TEST_TIMEOUT)
            .await
            .unwrap();
        let error = fixture
            .request(&mut worker, "hang", "same", Duration::from_millis(150))
            .await
            .unwrap_err();
        assert!(error.contains("超时"), "{error}");
        let replacement = fixture
            .request(&mut worker, "ok", "same", TEST_TIMEOUT)
            .await
            .unwrap();
        assert_ne!(replacement, pid);
        pid = replacement;

        let started = fixture.directory.path().join("started");
        if started.exists() {
            fs::remove_file(&started).unwrap();
        }
        tokio::time::timeout(TEST_TIMEOUT, async {
            tokio::select! {
                response = fixture.request(&mut worker, "hang", "same", TEST_TIMEOUT) => {
                    panic!("fixture finished before cancellation: {response:?}");
                }
                _ = async {
                    while !started.exists() {
                        tokio::time::sleep(Duration::from_millis(10)).await;
                    }
                } => {}
            }
        })
        .await
        .unwrap();
        fs::write(fixture.directory.path().join("release"), b"").unwrap();
        let replacement = fixture
            .request(&mut worker, "ok", "same", TEST_TIMEOUT)
            .await
            .unwrap();
        assert_ne!(replacement, pid);
        assert!(!fixture.directory.path().join("finished").exists());
        worker.stop().await;
    }
}
