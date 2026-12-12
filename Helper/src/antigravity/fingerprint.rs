use std::fs::{self, Metadata};
use std::io::ErrorKind;
use std::path::Path;

use crate::parse_cache::Fingerprint;

use super::append_extension;

pub(super) fn read(path: &Path) -> Option<Fingerprint> {
    // SQLite may resolve database symlinks before looking for sidecars.
    let database = fs::symlink_metadata(path).ok()?;
    if !database.is_file() || sidecar(path, "-journal")?.is_some() {
        return None;
    }
    let wal = sidecar(path, "-wal")?;
    read_database(path, &database, wal)
}

fn sidecar(path: &Path, suffix: &str) -> Option<Option<Metadata>> {
    match fs::symlink_metadata(append_extension(path, suffix)) {
        Ok(metadata) if metadata.is_file() => Some(Some(metadata)),
        Err(error) if error.kind() == ErrorKind::NotFound => Some(None),
        _ => None,
    }
}

#[cfg(unix)]
fn read_database(path: &Path, database: &Metadata, wal: Option<Metadata>) -> Option<Fingerprint> {
    use std::os::unix::fs::MetadataExt;
    use std::time::Duration;

    let settled = |file: &Metadata| {
        file.modified()
            .ok()?
            .elapsed()
            .ok()
            .filter(|age| *age >= Duration::from_secs(2))?;
        Fingerprint::from_metadata(file)
    };
    let database = settled(database)?;
    let wal = match wal {
        Some(wal) => {
            // SQLite readers update SHM read marks. Check only its identity and
            // access metadata alongside the database and WAL write metadata.
            let shm = sidecar(path, "-shm")??;
            Some((
                settled(&wal)?,
                shm.dev(),
                shm.ino(),
                shm.mode(),
                shm.uid(),
                shm.gid(),
            ))
        }
        None => None,
    };
    Some(Fingerprint::sqlite((database, wal)))
}

#[cfg(windows)]
fn read_database(path: &Path, _: &Metadata, wal: Option<Metadata>) -> Option<Fingerprint> {
    use std::fs::File;
    use std::io::Read;
    use std::os::windows::io::{AsRawHandle, RawHandle};

    #[derive(Debug, Default)]
    #[repr(C)]
    struct FileIdInfo {
        volume_serial_number: u64,
        file_id: [u8; 16],
    }

    #[link(name = "kernel32")]
    extern "system" {
        fn GetFileInformationByHandleEx(
            file: RawHandle,
            information_class: i32,
            information: *mut FileIdInfo,
            buffer_size: u32,
        ) -> i32;
    }

    // Windows can defer WAL timestamp updates while the writer keeps it open.
    if wal.is_some() {
        return None;
    }
    let mut file = File::open(path).ok()?;
    let mut identity = FileIdInfo::default();
    const FILE_ID_INFO_CLASS: i32 = 18;
    // The open handle and the FILE_ID_INFO buffer remain valid for this call.
    if unsafe {
        GetFileInformationByHandleEx(
            file.as_raw_handle(),
            FILE_ID_INFO_CLASS,
            &mut identity,
            std::mem::size_of::<FileIdInfo>() as u32,
        )
    } == 0
    {
        return None;
    }
    // SQLite's database header includes its rollback-mode change counter.
    let mut header = [0; 100];
    file.read_exact(&mut header).ok()?;
    if !header.starts_with(b"SQLite format 3\0") {
        return None;
    }
    let database = Fingerprint::from_metadata(&file.metadata().ok()?)?;
    Some(Fingerprint::sqlite((identity, database, header)))
}

#[cfg(not(any(unix, windows)))]
fn read_database(_: &Path, _: &Metadata, _: Option<Metadata>) -> Option<Fingerprint> {
    None
}
