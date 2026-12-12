use std::{
    env, fs,
    io::{self, BufRead, Write},
    path::PathBuf,
    process, thread,
    time::Duration,
};

fn main() -> io::Result<()> {
    let reply = include_str!("snapshot.json").replace(
        "\"generatedAtMs\":-1",
        &format!("\"generatedAtMs\":{}", process::id()),
    );
    let mut stdout = io::stdout().lock();
    let args = env::args().skip(1).collect::<Vec<_>>();
    if args == ["one-shot"] {
        return writeln!(stdout, "{reply}");
    }
    assert_eq!(args, ["serve"]);
    for line in io::stdin().lock().lines() {
        match line?.as_str() {
            r#"["ok"]"# | r#"["目录\"甲\"\\文件"]"# => writeln!(stdout, "{reply}")?,
            r#"["close"]"# => return Ok(()),
            r#"["helper-error"]"# => writeln!(stdout, r#"{{"helperError":"fixture error"}}"#)?,
            r#"["bad-version"]"# => stdout.write_all(include_bytes!("bad-version.json"))?,
            r#"["invalid-json"]"# => writeln!(stdout, "invalid JSON")?,
            r#"["oversize"]"# => stdout.write_all(&[b'x'; 16 * 1024])?,
            r#"["stderr"]"# => {
                io::stderr().lock().write_all(&vec![b'x'; 256 * 1024])?;
                writeln!(stdout, "{reply}")?;
            }
            r#"["hang"]"# => {
                stdout.write_all(b"{")?;
                stdout.flush()?;
                let marker = PathBuf::from(env::var_os("TOKENBAR_TEST_STATE").unwrap());
                fs::write(marker.join("started"), b"")?;
                while !marker.join("release").exists() {
                    thread::sleep(Duration::from_millis(10));
                }
                fs::write(marker.join("finished"), b"")?;
            }
            _ => panic!("unexpected fixture request"),
        }
        stdout.flush()?;
    }
    Ok(())
}
