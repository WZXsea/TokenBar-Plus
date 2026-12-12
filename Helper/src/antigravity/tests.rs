use std::cell::Cell;
use std::time::{Duration, Instant, SystemTime};

use rusqlite::params;

use super::*;

thread_local! {
    pub(super) static STEP_SCANS: Cell<usize> = const { Cell::new(0) };
}

const TIMESTAMP: i64 = 1_800_000_000;
const MODEL: &str = "gemini-3.6-flash";

struct Conversation {
    home: tempfile::TempDir,
    root: PathBuf,
    path: PathBuf,
}

impl Conversation {
    fn new() -> Self {
        let home = tempfile::tempdir().unwrap();
        let root = home.path().join(".gemini").join("antigravity");
        let conversations = root.join("conversations");
        fs::create_dir_all(&conversations).unwrap();
        let path = conversations.join("session.db");
        Self { home, root, path }
    }

    fn open(&self) -> Connection {
        Connection::open(&self.path).unwrap()
    }

    fn cache(&self) -> ParseCache {
        ParseCache::for_home(self.root.clone())
    }

    fn options(&self) -> LocalParseOptions {
        LocalParseOptions {
            home_dir: Some(self.home.path().to_str().unwrap().to_string()),
            ..Default::default()
        }
    }
}

fn varint(mut value: u64, output: &mut Vec<u8>) {
    while value >= 0x80 {
        output.push((value as u8 & 0x7f) | 0x80);
        value >>= 7;
    }
    output.push(value as u8);
}

fn number(field: u32, value: u64, output: &mut Vec<u8>) {
    varint(u64::from(field) << 3, output);
    varint(value, output);
}

fn bytes(field: u32, value: &[u8]) -> Vec<u8> {
    let mut output = Vec::new();
    varint((u64::from(field) << 3) | 2, &mut output);
    varint(value.len() as u64, &mut output);
    output.extend_from_slice(value);
    output
}

fn schema(connection: &Connection) {
    connection.execute_batch(
        "CREATE TABLE steps(idx INTEGER PRIMARY KEY, step_type INTEGER, metadata BLOB, step_payload BLOB);
         CREATE TABLE trajectory_metadata_blob(data BLOB);
         CREATE TABLE gen_metadata(data BLOB);",
    ).unwrap();
    let workspace = bytes(7, b"file:///synthetic/workspace");
    connection
        .execute(
            "INSERT INTO trajectory_metadata_blob VALUES (?1)",
            [workspace],
        )
        .unwrap();
    let mut model = bytes(19, MODEL.as_bytes());
    number(3, 7, &mut model);
    connection
        .execute("INSERT INTO gen_metadata VALUES (?1)", [bytes(1, &model)])
        .unwrap();
}

fn timestamp(field: u32, second: i64) -> Vec<u8> {
    let mut value = Vec::new();
    number(1, second as u64, &mut value);
    bytes(field, &value)
}

fn write_turn(connection: &Connection, turn: i64, input: u64, output: &str) {
    let start = TIMESTAMP + turn * 10;
    let prompt = bytes(PAYLOAD_USER_MESSAGE, &bytes(2, b"synthetic prompt"));
    connection
        .execute(
            "INSERT INTO steps VALUES (?1, ?2, ?3, ?4)",
            params![
                turn * 2,
                STEP_TYPE_USER_MESSAGE,
                timestamp(META_STARTED_AT, start),
                prompt
            ],
        )
        .unwrap();

    let mut usage = Vec::new();
    number(USAGE_INPUT, input, &mut usage);
    number(USAGE_OUTPUT_TOTAL, 11, &mut usage);
    number(USAGE_CACHE_READ, 3, &mut usage);
    number(USAGE_REASONING, 4, &mut usage);
    let mut metadata = timestamp(META_STARTED_AT, start + 1);
    metadata.extend(timestamp(META_FIRST_TOKEN_AT, start + 2));
    metadata.extend(timestamp(META_FINISHED_AT, start + 3));
    metadata.extend(bytes(META_USAGE, &usage));
    number(META_MODEL_KEY, 7, &mut metadata);
    let response = bytes(PAYLOAD_MODEL_RESPONSE, &bytes(8, output.as_bytes()));
    connection
        .execute(
            "INSERT INTO steps VALUES (?1, ?2, ?3, ?4)",
            params![turn * 2 + 1, STEP_TYPE_MODEL_RESPONSE, metadata, response],
        )
        .unwrap();
}

fn settle(path: &Path) {
    fs::File::options()
        .write(true)
        .open(path)
        .unwrap()
        .set_modified(SystemTime::now() - Duration::from_secs(10))
        .unwrap();
}

fn read_messages(conversation: &Conversation) -> Vec<UnifiedMessage> {
    cached_conversation_file(&conversation.cache(), &conversation.path)
        .unwrap()
        .into_iter()
        .map(UnifiedMessage::from)
        .collect()
}

#[test]
fn cold_conversation_cache_preserves_accounting_and_pricing_and_keeps_details_live() {
    let conversation = Conversation::new();
    let connection = conversation.open();
    schema(&connection);
    let output = format!("{}tail", "x".repeat(512 * 1024));
    for turn in 0..32 {
        write_turn(&connection, turn, 20, &output);
    }
    drop(connection);
    settle(&conversation.path);

    let cold_start = Instant::now();
    let cold = read_messages(&conversation);
    let cold_elapsed = cold_start.elapsed();
    let warm_start = Instant::now();
    let warm = read_messages(&conversation);
    let warm_elapsed = warm_start.elapsed();
    STEP_SCANS.with(|count| assert_eq!(count.get(), 1));
    eprintln!("32 turns and 16 MiB of output: cold {cold_elapsed:?}, warm {warm_elapsed:?}");
    assert_eq!(
        serde_json::to_value(&cold).unwrap(),
        serde_json::to_value(&warm).unwrap()
    );
    assert_eq!(warm.len(), 32);
    assert_eq!(
        warm.iter()
            .map(|message| message.tokens.total())
            .sum::<i64>(),
        32 * 34
    );
    let message = &warm[0];
    assert_eq!(message.model_id, MODEL);
    assert_eq!(message.workspace_label.as_deref(), Some("workspace"));
    assert_eq!(message.duration_ms, Some(3_000));
    assert_eq!(message.model_duration_ms, Some(2_000));
    assert_eq!(message.time_to_first_token_ms, Some(1_000));
    assert_eq!(message.content_preview.as_deref(), Some("synthetic prompt"));
    assert_eq!(
        message.output_preview.as_deref(),
        Some(format!("{}...", "x".repeat(160)).as_str())
    );

    let price = |year| {
        let date = NaiveDate::from_ymd_opt(year, 1, 1).unwrap();
        parse_local_antigravity_messages(
            conversation.options(),
            &AnthropicPricing::bundled_for_date(date),
            &GooglePricing::bundled_for_date(date),
        )
        .unwrap()
    };
    let first = price(2026);
    let repriced = price(2027);
    assert!(first[0].cost > 0.0);
    assert_eq!(repriced[0].cost, first[0].cost * 2.0);
    assert_eq!(first[0].date, repriced[0].date);
    assert_eq!(first[0].tokens, repriced[0].tokens);
    assert_eq!(first[0].session_path.as_deref(), conversation.path.to_str());

    let detail = extract_request_detail(
        &conversation.path,
        TIMESTAMP * 1_000,
        (TIMESTAMP + 3) * 1_000,
    )
    .unwrap();
    assert_eq!(detail.prompt.as_deref(), Some("synthetic prompt"));
    assert_eq!(detail.output.as_deref(), Some(output.as_str()));
    STEP_SCANS.with(|count| assert_eq!(count.get(), 2));
    assert!(!conversation.home.path().join("Library").exists());
}

#[test]
fn previewless_user_prompt_keeps_turn_start_and_large_prompt_stays_in_detail() {
    let conversation = Conversation::new();
    let connection = conversation.open();
    schema(&connection);
    write_turn(&connection, 0, 20, "first");
    write_turn(&connection, 2, 40, "second");
    connection
        .execute("UPDATE steps SET idx=2 WHERE idx=1", [])
        .unwrap();
    connection
        .execute(
            "UPDATE steps SET step_payload=?1 WHERE idx=0",
            [bytes(PAYLOAD_USER_MESSAGE, &bytes(2, b"\x01"))],
        )
        .unwrap();
    connection
        .execute(
            "INSERT INTO steps VALUES (1, ?1, ?2, ?3)",
            params![
                STEP_TYPE_CONVERSATION_START,
                timestamp(META_STARTED_AT, TIMESTAMP + 2),
                bytes(PAYLOAD_CONVERSATION_START, &bytes(19, b"duplicate title")),
            ],
        )
        .unwrap();
    let prompt = format!("{}   tail", "想".repeat(50_000));
    connection
        .execute(
            "UPDATE steps SET step_payload=?1 WHERE idx=4",
            [bytes(PAYLOAD_USER_MESSAGE, &bytes(2, prompt.as_bytes()))],
        )
        .unwrap();
    drop(connection);
    settle(&conversation.path);

    let messages = read_messages(&conversation);
    assert_eq!(messages.len(), 2);
    assert!(messages[0].is_turn_start);
    assert_eq!(messages[0].duration_ms, Some(3_000));
    assert!(messages[0].content_preview.is_none());
    assert!(messages[1].is_turn_start);
    assert_eq!(messages[1].duration_ms, Some(3_000));
    assert_eq!(
        messages[1].content_preview.as_deref(),
        Some(format!("{}...", "想".repeat(160)).as_str())
    );

    let detail = extract_request_detail(
        &conversation.path,
        (TIMESTAMP + 20) * 1_000,
        (TIMESTAMP + 23) * 1_000,
    )
    .unwrap();
    assert_eq!(detail.prompt.as_deref(), Some(prompt.as_str()));
    assert_eq!(detail.output.as_deref(), Some("second"));
}

#[test]
fn database_rewrites_and_replacements_invalidate_cached_accounting() {
    let conversation = Conversation::new();
    let connection = conversation.open();
    schema(&connection);
    write_turn(&connection, 0, 20, "old");
    drop(connection);
    settle(&conversation.path);
    assert_eq!(read_messages(&conversation)[0].tokens.input, 20);

    let connection = conversation.open();
    connection.execute("DELETE FROM steps", []).unwrap();
    write_turn(&connection, 0, 21, "new");
    drop(connection);
    settle(&conversation.path);
    assert_eq!(read_messages(&conversation)[0].tokens.input, 21);

    let replacement = conversation.path.with_extension("replacement");
    let connection = Connection::open(&replacement).unwrap();
    schema(&connection);
    write_turn(&connection, 0, 42, "replacement");
    drop(connection);
    settle(&replacement);
    fs::rename(replacement, &conversation.path).unwrap();
    assert_eq!(read_messages(&conversation)[0].tokens.input, 42);
    STEP_SCANS.with(|count| assert_eq!(count.get(), 3));
}

#[test]
fn wal_updates_include_committed_turns_and_exclude_uncommitted_payloads() {
    let conversation = Conversation::new();
    let writer = conversation.open();
    schema(&writer);
    writer.execute_batch("PRAGMA journal_mode=WAL;").unwrap();
    drop(writer);
    settle(&conversation.path);
    let mut writer = conversation.open();
    writer
        .execute_batch("PRAGMA wal_autocheckpoint=0; PRAGMA cache_size=5;")
        .unwrap();
    write_turn(&writer, 0, 20, "first");
    let wal = append_extension(&conversation.path, "-wal");
    #[cfg(unix)]
    settle(&wal);
    assert_eq!(read_messages(&conversation).len(), 1);
    assert_eq!(read_messages(&conversation).len(), 1);
    #[cfg(unix)]
    STEP_SCANS.with(|count| assert_eq!(count.get(), 1));

    let original_wal_len = wal.metadata().unwrap().len();
    let transaction = writer.transaction().unwrap();
    let large = "x".repeat(512 * 1024);
    write_turn(&transaction, 1, 40, &large);
    assert!(wal.metadata().unwrap().len() > original_wal_len);
    assert_eq!(read_messages(&conversation).len(), 1);
    transaction.commit().unwrap();
    let updated = read_messages(&conversation);
    assert_eq!(updated.len(), 2);
    assert_eq!(updated[1].tokens.input, 40);
    drop(writer);
    settle(&conversation.path);
    assert_eq!(read_messages(&conversation).len(), 2);
}

#[test]
fn missing_and_partial_sql_reads_are_retried_without_admitting_partial_accounting() {
    let conversation = Conversation::new();
    drop(conversation.open());
    let cache = conversation.cache();
    assert!(cached_conversation_file(&cache, &conversation.path).is_err());
    assert!(cached_conversation_file(&cache, &conversation.path).is_err());
    STEP_SCANS.with(|count| assert_eq!(count.get(), 2));

    let connection = conversation.open();
    schema(&connection);
    write_turn(&connection, 0, 20, "valid");
    connection
        .execute("INSERT INTO steps VALUES (-1, 15, 42, NULL)", [])
        .unwrap();
    drop(connection);
    settle(&conversation.path);
    assert_eq!(read_messages(&conversation).len(), 1);
    assert_eq!(read_messages(&conversation).len(), 1);
    STEP_SCANS.with(|count| assert_eq!(count.get(), 4));

    let connection = conversation.open();
    connection
        .execute("DELETE FROM steps WHERE idx=-1", [])
        .unwrap();
    write_turn(&connection, 1, 40, "recovered");
    drop(connection);
    settle(&conversation.path);
    assert_eq!(read_messages(&conversation).len(), 2);
    assert_eq!(read_messages(&conversation).len(), 2);
    STEP_SCANS.with(|count| assert_eq!(count.get(), 5));
}
