#[cfg(not(windows))]
pub struct SourceWatch;

#[cfg(not(windows))]
impl SourceWatch {
    pub fn start(_: &crate::settings::Settings, _: std::sync::Arc<tokio::sync::Notify>) -> Self {
        Self
    }
}

#[cfg(windows)]
pub use native::SourceWatch;

#[cfg(windows)]
mod native {
    use crate::settings::{user_home, Settings};
    use std::{
        cell::UnsafeCell,
        ffi::OsString,
        fs,
        io::{self, Read},
        os::windows::{
            ffi::{OsStrExt, OsStringExt},
            io::{AsRawHandle, FromRawHandle, OwnedHandle},
        },
        path::{Component, Path, PathBuf, Prefix},
        ptr,
        sync::Arc,
        thread,
        time::{Duration, Instant},
    };
    use tokio::sync::Notify;
    use windows_sys::Win32::{
        Foundation::{
            ERROR_IO_INCOMPLETE, ERROR_IO_PENDING, ERROR_NOTIFY_ENUM_DIR, INVALID_HANDLE_VALUE,
            WAIT_OBJECT_0, WAIT_TIMEOUT,
        },
        Storage::FileSystem::{
            CreateFileW, GetDriveTypeW, ReadDirectoryChangesW, FILE_FLAG_BACKUP_SEMANTICS,
            FILE_FLAG_OVERLAPPED, FILE_LIST_DIRECTORY, FILE_NOTIFY_CHANGE_FILE_NAME,
            FILE_NOTIFY_CHANGE_LAST_WRITE, FILE_NOTIFY_CHANGE_SIZE, FILE_SHARE_DELETE,
            FILE_SHARE_READ, FILE_SHARE_WRITE, OPEN_EXISTING,
        },
        System::{
            Threading::{
                CreateEventW, ResetEvent, SetEvent, WaitForMultipleObjects, WaitForSingleObject,
                INFINITE,
            },
            WindowsProgramming::{DRIVE_FIXED, DRIVE_RAMDISK, DRIVE_REMOVABLE},
            IO::{CancelIoEx, GetOverlappedResult, OVERLAPPED},
        },
    };

    const DEBOUNCE: Duration = Duration::from_millis(200);
    const RETRY: Duration = Duration::from_secs(30);
    const BUFFER_WORDS: usize = 8192;

    pub struct SourceWatch {
        stop: Option<Arc<OwnedHandle>>,
        #[cfg(test)]
        worker: Option<thread::JoinHandle<()>>,
    }

    impl SourceWatch {
        pub fn start(settings: &Settings, changed: Arc<Notify>) -> Self {
            let settings = settings.clone();
            Self::spawn(move || activity_targets(&settings), changed, RETRY)
        }

        fn spawn(
            targets: impl Fn() -> Vec<Target> + Send + 'static,
            changed: Arc<Notify>,
            retry: Duration,
        ) -> Self {
            let stop = event().ok().map(Arc::new);
            let worker = stop.as_ref().and_then(|stop| {
                let stop = Arc::clone(stop);
                thread::Builder::new()
                    .name("tokenbar-source-watch".into())
                    .spawn(move || watch_sources(&targets, &stop, &changed, retry))
                    .ok()
            });
            let stop = stop.filter(|_| worker.is_some());
            Self {
                stop,
                #[cfg(test)]
                worker,
            }
        }
    }

    impl Drop for SourceWatch {
        fn drop(&mut self) {
            if let Some(stop) = &self.stop {
                // The worker holds its own reference and drains canceled I/O before exiting.
                unsafe { SetEvent(stop.as_raw_handle()) };
            }
        }
    }

    #[derive(Clone, Copy, PartialEq, Eq)]
    enum Pattern {
        Jsonl,
        Claude,
        Grok,
        Antigravity,
        WorkBuddy,
        ZcodeLog,
        ZcodeDb,
        ZcodeSettings,
    }

    #[derive(PartialEq, Eq)]
    struct Target {
        directory: PathBuf,
        pattern: Pattern,
    }

    impl Target {
        fn recursive(&self) -> bool {
            matches!(
                self.pattern,
                Pattern::Jsonl | Pattern::Claude | Pattern::Grok | Pattern::WorkBuddy
            )
        }

        fn matches(&self, relative: &Path) -> bool {
            let Some(name) = relative.file_name().and_then(|name| name.to_str()) else {
                return false;
            };
            let jsonl = name.ends_with(".jsonl");
            let matches_wal = || {
                // A read-only SQLite connection can touch auxiliary files. A WAL containing
                // frames represents content changes, while an empty WAL or SHM does not.
                fs::metadata(self.directory.join(relative))
                    .is_ok_and(|metadata| metadata.len() > 32)
            };
            match self.pattern {
                Pattern::Jsonl | Pattern::ZcodeLog => jsonl,
                Pattern::Claude => jsonl && name != "journal.jsonl",
                Pattern::Grok => matches!(name, "updates.jsonl" | "summary.json"),
                Pattern::Antigravity => {
                    name.ends_with(".db") || (name.ends_with(".db-wal") && matches_wal())
                }
                Pattern::WorkBuddy => {
                    jsonl
                        && !relative
                            .components()
                            .any(|component| component.as_os_str() == "tool-results")
                }
                Pattern::ZcodeDb => {
                    name == "db.sqlite" || (name == "db.sqlite-wal" && matches_wal())
                }
                Pattern::ZcodeSettings => name == "setting.json",
            }
        }
    }

    fn activity_targets(settings: &Settings) -> Vec<Target> {
        let mut targets = Vec::new();
        let mut add = |directory, pattern| {
            let target = Target { directory, pattern };
            if is_local(&target.directory) && !targets.contains(&target) {
                targets.push(target);
            }
        };
        for (platform, subdirectory, pattern) in [
            ("codex", "sessions", Pattern::Jsonl),
            ("codex", "archived_sessions", Pattern::Jsonl),
            ("claude", "projects", Pattern::Claude),
            ("grok", "sessions", Pattern::Grok),
            ("antigravity", "conversations", Pattern::Antigravity),
            ("workbuddy", "projects", Pattern::WorkBuddy),
        ] {
            if settings.shows(platform) {
                add(settings.root(platform).join(subdirectory), pattern);
            }
        }
        if settings.shows("zcode") {
            let home = user_home();
            let mut bases = vec![home.clone(), settings.root("zcode")];
            let has_override = !settings.zcode_home.is_empty()
                || std::env::var_os("ZCODE_DATA_BASE_DIR").is_some_and(|value| !value.is_empty());
            let config_directory = home.join(".zcode/v2");
            if !has_override && is_local(&config_directory) {
                if let Some(base) = legacy_zcode_base(&config_directory) {
                    bases.push(base);
                }
                add(config_directory, Pattern::ZcodeSettings);
            }
            for base in bases {
                let cli = base.join(".zcode/cli");
                add(cli.join("db"), Pattern::ZcodeDb);
                add(cli.join("rollout"), Pattern::ZcodeLog);
                add(cli.join("debug"), Pattern::ZcodeLog);
            }
        }
        targets
    }

    fn legacy_zcode_base(directory: &Path) -> Option<PathBuf> {
        let path = fs::canonicalize(directory.join("setting.json")).ok()?;
        if !is_local(&path) {
            return None;
        }
        let mut bytes = Vec::new();
        fs::File::open(path)
            .ok()?
            .take(64 * 1024)
            .read_to_end(&mut bytes)
            .ok()?;
        let config = serde_json::from_slice::<serde_json::Value>(&bytes).ok()?;
        config.get("dataBaseDir")?.as_str().map(PathBuf::from)
    }

    fn is_local(path: &Path) -> bool {
        let mut components = path.components();
        let Some(Component::Prefix(prefix)) = components.next() else {
            return false;
        };
        let (Prefix::Disk(letter) | Prefix::VerbatimDisk(letter)) = prefix.kind() else {
            return false;
        };
        if components.next() != Some(Component::RootDir) || components.next().is_none() {
            return false;
        }
        let root = [u16::from(letter), b':' as u16, b'\\' as u16, 0];
        matches!(
            unsafe { GetDriveTypeW(root.as_ptr()) },
            DRIVE_FIXED | DRIVE_REMOVABLE | DRIVE_RAMDISK
        )
    }

    struct Subscription {
        target: Target,
        watch: Option<DirectoryWatch>,
    }

    fn subscribe(subscriptions: &mut Vec<Subscription>, targets: Vec<Target>) -> bool {
        subscriptions.retain(|subscription| targets.contains(&subscription.target));
        for target in targets {
            if !subscriptions
                .iter()
                .any(|subscription| subscription.target == target)
            {
                subscriptions.push(Subscription {
                    target,
                    watch: None,
                });
            }
        }
        attach_pending(subscriptions)
    }

    fn attach_pending(subscriptions: &mut [Subscription]) -> bool {
        let mut attached = false;
        for subscription in subscriptions
            .iter_mut()
            .filter(|subscription| subscription.watch.is_none())
        {
            subscription.watch = DirectoryWatch::start(&subscription.target).ok();
            attached |= subscription.watch.is_some();
        }
        attached
    }

    fn watch_sources(
        targets: &dyn Fn() -> Vec<Target>,
        stop: &OwnedHandle,
        changed: &Notify,
        retry: Duration,
    ) {
        let mut subscriptions = Vec::new();
        subscribe(&mut subscriptions, targets());
        let mut retry_at = Instant::now() + retry;
        let mut notify_at = None;
        let mut read_settings = false;
        let mut handles = Vec::new();
        let mut indexes = Vec::new();
        loop {
            if unsafe { WaitForSingleObject(stop.as_raw_handle(), 0) } == WAIT_OBJECT_0 {
                break;
            }
            let now = Instant::now();
            if now >= retry_at && subscriptions.iter().any(|entry| entry.watch.is_none()) {
                let needs_zcode_settings = subscriptions.iter().any(|entry| {
                    entry.watch.is_none() && entry.target.pattern == Pattern::ZcodeSettings
                });
                let attached = if needs_zcode_settings {
                    subscribe(&mut subscriptions, targets())
                } else {
                    attach_pending(&mut subscriptions)
                };
                if attached {
                    notify_at.get_or_insert(now + DEBOUNCE);
                }
                retry_at = now + retry;
            }
            if notify_at.is_some_and(|deadline| now >= deadline) {
                if read_settings {
                    subscribe(&mut subscriptions, targets());
                    read_settings = false;
                }
                if unsafe { WaitForSingleObject(stop.as_raw_handle(), 0) } == WAIT_OBJECT_0 {
                    break;
                }
                notify_at = None;
                changed.notify_one();
            }

            handles.clear();
            indexes.clear();
            handles.push(stop.as_raw_handle());
            for (index, subscription) in subscriptions.iter().enumerate() {
                if let Some(watch) = &subscription.watch {
                    handles.push(watch.event.as_raw_handle());
                    indexes.push(index);
                }
            }
            let needs_retry = handles.len() != subscriptions.len() + 1;
            let timeout = notify_at
                .into_iter()
                .chain(needs_retry.then_some(retry_at))
                .min()
                .map_or(INFINITE, |deadline| {
                    // Round up so a sub-millisecond remainder does not spin the thread.
                    deadline
                        .saturating_duration_since(Instant::now())
                        .as_millis() as u32
                        + 1
                });
            let wait = unsafe {
                WaitForMultipleObjects(handles.len() as u32, handles.as_ptr(), 0, timeout)
            };
            if wait == WAIT_TIMEOUT {
                continue;
            }
            let Some(index) = wait
                .checked_sub(WAIT_OBJECT_0 + 1)
                .and_then(|index| indexes.get(index as usize))
            else {
                break;
            };
            let subscription = &mut subscriptions[*index];
            let watch = subscription.watch.as_mut().unwrap();
            let events = watch.events(&subscription.target);
            if !matches!(events, Ok(false)) {
                read_settings |= subscription.target.pattern == Pattern::ZcodeSettings;
                notify_at.get_or_insert(Instant::now() + DEBOUNCE);
            }
            if events.is_err() || watch.arm().is_err() {
                subscription.watch = None;
                retry_at = retry_at.min(Instant::now() + retry);
            }
        }
    }

    fn event() -> io::Result<OwnedHandle> {
        let handle = unsafe { CreateEventW(ptr::null(), 1, 0, ptr::null()) };
        if handle.is_null() {
            Err(io::Error::last_os_error())
        } else {
            Ok(unsafe { OwnedHandle::from_raw_handle(handle) })
        }
    }

    struct PendingIo {
        overlapped: UnsafeCell<OVERLAPPED>,
        // ReadDirectoryChangesW requires DWORD alignment.
        buffer: UnsafeCell<[u32; BUFFER_WORDS]>,
    }

    struct DirectoryWatch {
        directory: OwnedHandle,
        event: OwnedHandle,
        io: Box<PendingIo>,
        recursive: bool,
        pending: bool,
    }

    impl DirectoryWatch {
        fn start(target: &Target) -> io::Result<Self> {
            let path = fs::canonicalize(&target.directory)?;
            if !is_local(&path) {
                return Err(io::Error::from(io::ErrorKind::Unsupported));
            }
            let path: Vec<_> = path.as_os_str().encode_wide().chain([0]).collect();
            let directory = unsafe {
                CreateFileW(
                    path.as_ptr(),
                    FILE_LIST_DIRECTORY,
                    FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                    ptr::null(),
                    OPEN_EXISTING,
                    FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OVERLAPPED,
                    ptr::null_mut(),
                )
            };
            if directory == INVALID_HANDLE_VALUE {
                return Err(io::Error::last_os_error());
            }
            let directory = unsafe { OwnedHandle::from_raw_handle(directory) };
            let mut watch = Self {
                directory,
                event: event()?,
                io: Box::new(PendingIo {
                    overlapped: UnsafeCell::new(OVERLAPPED::default()),
                    buffer: UnsafeCell::new([0; BUFFER_WORDS]),
                }),
                recursive: target.recursive(),
                pending: false,
            };
            watch.arm()?;
            Ok(watch)
        }

        fn arm(&mut self) -> io::Result<()> {
            if self.pending {
                return Err(io::Error::from(io::ErrorKind::WouldBlock));
            }
            let raw_event = self.event.as_raw_handle();
            let accepted = unsafe {
                ResetEvent(raw_event);
                *self.io.overlapped.get() = OVERLAPPED {
                    hEvent: raw_event,
                    ..OVERLAPPED::default()
                };
                ReadDirectoryChangesW(
                    self.directory.as_raw_handle(),
                    self.io.buffer.get().cast(),
                    (BUFFER_WORDS * 4) as u32,
                    self.recursive.into(),
                    FILE_NOTIFY_CHANGE_FILE_NAME
                        | FILE_NOTIFY_CHANGE_LAST_WRITE
                        | FILE_NOTIFY_CHANGE_SIZE,
                    ptr::null_mut(),
                    self.io.overlapped.get(),
                    None,
                )
            };
            if accepted == 0 {
                let error = io::Error::last_os_error();
                if error.raw_os_error() != Some(ERROR_IO_PENDING as i32) {
                    return Err(error);
                }
            }
            self.pending = true;
            Ok(())
        }

        fn events(&mut self, target: &Target) -> io::Result<bool> {
            let mut bytes = 0;
            let ready = unsafe {
                GetOverlappedResult(
                    self.directory.as_raw_handle(),
                    self.io.overlapped.get(),
                    &mut bytes,
                    0,
                )
            };
            if ready == 0 {
                let error = io::Error::last_os_error();
                self.pending = error.raw_os_error() == Some(ERROR_IO_INCOMPLETE as i32);
                return if error.raw_os_error() == Some(ERROR_NOTIFY_ENUM_DIR as i32) {
                    Ok(true)
                } else {
                    Err(error)
                };
            }
            self.pending = false;
            if bytes == 0 || bytes as usize > BUFFER_WORDS * 4 {
                return Ok(true);
            }
            // The completed request no longer writes to the buffer, which remains boxed.
            let bytes = unsafe {
                std::slice::from_raw_parts(self.io.buffer.get().cast::<u8>(), bytes as usize)
            };
            Ok(matches_record(bytes, target))
        }
    }

    impl Drop for DirectoryWatch {
        fn drop(&mut self) {
            if self.pending {
                let directory = self.directory.as_raw_handle();
                let overlapped = self.io.overlapped.get();
                // CancelIoEx requests cancellation. Wait on the worker thread before freeing
                // the OVERLAPPED and its buffer, even if completion raced with cancellation.
                let mut transferred = 0;
                unsafe {
                    CancelIoEx(directory, overlapped);
                    GetOverlappedResult(directory, overlapped, &mut transferred, 1);
                }
            }
        }
    }

    fn matches_record(mut bytes: &[u8], target: &Target) -> bool {
        while bytes.len() >= 12 {
            // FILE_NOTIFY_INFORMATION stores byte lengths followed by the UTF-16 name.
            let next = u32::from_le_bytes(bytes[..4].try_into().unwrap()) as usize;
            let length = u32::from_le_bytes(bytes[8..12].try_into().unwrap()) as usize;
            if length % 2 != 0 || length > bytes.len() - 12 {
                break;
            }
            let name: Vec<_> = bytes[12..12 + length]
                .chunks_exact(2)
                .map(|word| u16::from_le_bytes([word[0], word[1]]))
                .collect();
            let relative = OsString::from_wide(&name);
            if target.matches(Path::new(&relative)) {
                return true;
            }
            if next == 0 || next < 12 + length || next > bytes.len() {
                break;
            }
            bytes = &bytes[next..];
        }
        false
    }

    #[cfg(test)]
    mod tests {
        use super::*;
        use std::sync::atomic::{AtomicUsize, Ordering};

        const DEADLINE: Duration = Duration::from_secs(5);

        async fn stop(mut watch: SourceWatch) {
            let thread = watch.worker.take().unwrap();
            drop(watch);
            tokio::time::timeout(DEADLINE, async {
                while !thread.is_finished() {
                    tokio::time::sleep(Duration::from_millis(10)).await;
                }
            })
            .await
            .unwrap();
            thread.join().unwrap();
        }

        #[tokio::test]
        async fn reports_file_creation_and_appends_then_stops() {
            use std::io::Write;

            let temp = tempfile::tempdir().unwrap();
            let directory = temp.path().join("projects");
            fs::create_dir(&directory).unwrap();
            let changed = Arc::new(Notify::new());
            let target_dir = directory.clone();
            let watcher = SourceWatch::spawn(
                move || {
                    vec![Target {
                        directory: target_dir.clone(),
                        pattern: Pattern::Claude,
                    }]
                },
                Arc::clone(&changed),
                Duration::from_millis(50),
            );

            let probe = directory.join("probe.jsonl");
            tokio::time::timeout(DEADLINE, async {
                for attempt in 0u32.. {
                    fs::write(&probe, attempt.to_le_bytes()).unwrap();
                    if tokio::time::timeout(DEBOUNCE * 2, changed.notified())
                        .await
                        .is_ok()
                    {
                        break;
                    }
                }
            })
            .await
            .unwrap();

            let transcript = directory.join("中文 会话.jsonl");
            fs::write(&transcript, b"new session").unwrap();
            tokio::time::timeout(DEADLINE, changed.notified())
                .await
                .unwrap();

            fs::write(directory.join("journal.jsonl"), b"ignored").unwrap();
            fs::write(directory.join("tokenbar-cache.json"), b"ignored").unwrap();
            assert!(tokio::time::timeout(DEBOUNCE * 2, changed.notified())
                .await
                .is_err());

            for line in [b"one\n".as_slice(), b"two\n", b"three\n"] {
                fs::OpenOptions::new()
                    .append(true)
                    .open(&transcript)
                    .unwrap()
                    .write_all(line)
                    .unwrap();
            }
            tokio::time::timeout(DEADLINE, changed.notified())
                .await
                .unwrap();
            assert!(tokio::time::timeout(DEBOUNCE * 2, changed.notified())
                .await
                .is_err());

            stop(watcher).await;
            fs::write(&transcript, b"no watcher").unwrap();
            assert!(tokio::time::timeout(DEBOUNCE * 2, changed.notified())
                .await
                .is_err());
        }

        #[tokio::test]
        async fn subscribes_after_the_activity_directory_appears() {
            let temp = tempfile::tempdir().unwrap();
            let directory = temp.path().join("new-platform").join("sessions");
            let changed = Arc::new(Notify::new());
            let attempts = Arc::new(AtomicUsize::new(0));
            let watcher = SourceWatch::spawn(
                {
                    let directory = directory.clone();
                    let attempts = Arc::clone(&attempts);
                    move || {
                        attempts.fetch_add(1, Ordering::Relaxed);
                        vec![Target {
                            directory: directory.clone(),
                            pattern: Pattern::ZcodeSettings,
                        }]
                    }
                },
                Arc::clone(&changed),
                Duration::from_millis(50),
            );
            tokio::time::timeout(DEADLINE, async {
                while attempts.load(Ordering::Relaxed) < 2 {
                    tokio::time::sleep(Duration::from_millis(10)).await;
                }
            })
            .await
            .unwrap();
            fs::create_dir_all(&directory).unwrap();
            fs::write(directory.join("setting.json"), b"{}").unwrap();
            tokio::time::timeout(DEADLINE, changed.notified())
                .await
                .unwrap();
            stop(watcher).await;
        }
    }
}
