use super::*;
use crate::usage::TokenBreakdown;
use ServiceTier::{Fast, Standard, Unknown};

fn identity(
    physical_id: &str,
    upstream_id: &str,
    parent_id: Option<&str>,
    started_at_ms: Option<i64>,
) -> CodexSessionIdentity {
    CodexSessionIdentity {
        physical_id: physical_id.into(),
        upstream_id: upstream_id.into(),
        subagent_parent_id: parent_id.map(str::to_string),
        user_fork_parent_id: None,
        started_at_ms,
    }
}

fn message(physical_id: &str, timestamp_ms: i64, tier: ServiceTier) -> UnifiedMessage {
    let mut message = UnifiedMessage::new_with_agent(
        "codex",
        "test-model",
        "openai",
        physical_id,
        timestamp_ms,
        TokenBreakdown::default(),
        0.0,
        None,
    );
    message.service_tier = tier;
    message
}

fn assignment(message: &UnifiedMessage) -> (&str, ServiceTier, bool) {
    (
        &message.session_id,
        message.service_tier,
        message.is_subagent,
    )
}

#[test]
fn inherits_only_from_the_applicable_snapshot_or_message_history() {
    let identities = vec![
        identity("root", "root-thread", None, None),
        identity("fallback", "fallback-thread", Some("root-thread"), None),
        identity(
            "grandchild",
            "grandchild-thread",
            Some("fallback-thread"),
            Some(31),
        ),
        identity(
            "before-snapshot",
            "before-snapshot-thread",
            Some("root-thread"),
            Some(5),
        ),
        identity(
            "unknown-snapshot",
            "unknown-snapshot-thread",
            Some("root-thread"),
            Some(35),
        ),
        identity("explicit", "explicit-thread", Some("root-thread"), Some(20)),
        identity("message-parent", "message-parent-thread", None, None),
        identity(
            "tied-messages",
            "tied-messages-thread",
            Some("message-parent-thread"),
            Some(20),
        ),
        identity(
            "before-message",
            "before-message-thread",
            Some("message-parent-thread"),
            Some(5),
        ),
        identity("snapshot-parent", "snapshot-parent-thread", None, None),
        identity(
            "uniform-snapshot",
            "uniform-snapshot-thread",
            Some("snapshot-parent-thread"),
            Some(5),
        ),
    ];
    let mut messages = vec![
        message("grandchild", 33, Unknown),
        message("root", 1, Fast),
        message("fallback", 29, Unknown),
        message("fallback", 21, Unknown),
        message("before-snapshot", 5, Unknown),
        message("unknown-snapshot", 35, Unknown),
        message("explicit", 20, Unknown),
        message("explicit", 21, Standard),
        message("message-parent", 30, Fast),
        message("message-parent", 10, Fast),
        message("message-parent", 20, Fast),
        message("message-parent", 20, Standard),
        message("tied-messages", 20, Unknown),
        message("before-message", 5, Unknown),
        message("uniform-snapshot", 6, Unknown),
    ];
    messages[2].duration_ms = Some(9);
    messages[3].duration_ms = Some(-10);
    let snapshots = HashMap::from([
        (
            String::from("root"),
            vec![
                (40, Standard),
                (20, Standard),
                (10, Standard),
                (20, Fast),
                (21, Standard),
                (30, Unknown),
            ],
        ),
        (
            String::from("snapshot-parent"),
            vec![(20, Fast), (10, Fast)],
        ),
    ])
    .into_iter()
    .map(|(id, snapshots)| {
        let snapshots = snapshots
            .into_iter()
            .map(|(timestamp_ms, tier)| parser::ServiceTierSnapshot { timestamp_ms, tier })
            .collect();
        (id, snapshots)
    })
    .collect();

    assign_subagent_messages_to_root_sessions(&mut messages, identities, &snapshots);

    assert_eq!(
        messages.iter().map(assignment).collect::<Vec<_>>(),
        [
            ("root", Fast, true),
            ("root", Fast, false),
            ("root", Fast, true),
            ("root", Fast, true),
            ("root", Unknown, true),
            ("root", Unknown, true),
            ("root", Unknown, true),
            ("root", Standard, true),
            ("message-parent", Fast, false),
            ("message-parent", Fast, false),
            ("message-parent", Fast, false),
            ("message-parent", Standard, false),
            ("message-parent", Standard, true),
            ("message-parent", Unknown, true),
            ("snapshot-parent", Fast, true),
        ],
    );
}

#[test]
fn preserves_missing_roots_and_cycles_and_reads_newly_inherited_parent_tiers() {
    let identities = vec![
        identity(
            "cycle-a",
            "cycle-a-thread",
            Some("cycle-b-thread"),
            Some(10),
        ),
        identity(
            "cycle-b",
            "cycle-b-thread",
            Some("cycle-a-thread"),
            Some(20),
        ),
        identity(
            "cycle-tail",
            "cycle-tail-thread",
            Some("cycle-b-thread"),
            Some(30),
        ),
        identity(
            "missing-child",
            "missing-child-thread",
            Some("missing-thread"),
            Some(1),
        ),
        identity(
            "missing-tail",
            "missing-tail-thread",
            Some("missing-child-thread"),
            Some(2),
        ),
    ];
    let mut messages = vec![
        message("cycle-a", 11, Unknown),
        message("cycle-b", 21, Unknown),
        message("cycle-tail", 31, Unknown),
        message("missing-child", 3, Standard),
        message("missing-tail", 4, Unknown),
    ];
    let snapshots = HashMap::from([(
        String::from("cycle-a"),
        vec![parser::ServiceTierSnapshot {
            timestamp_ms: 1,
            tier: Fast,
        }],
    )]);

    assign_subagent_messages_to_root_sessions(&mut messages, identities, &snapshots);

    assert_eq!(
        messages.iter().map(assignment).collect::<Vec<_>>(),
        [
            ("cycle-a", Unknown, true),
            ("cycle-b", Fast, true),
            ("cycle-tail", Fast, true),
            ("missing-thread", Standard, true),
            ("missing-thread", Standard, true),
        ],
    );
}

#[test]
fn preserves_alias_selection_and_duplicate_physical_id_order() {
    let identities = vec![
        identity("root-a", "root-thread", None, None),
        identity("root-b", "root-thread", None, None),
        identity("shared", "child-thread", Some("root-thread"), Some(10)),
        identity("shared", "cycle-thread", Some("cycle-thread"), Some(20)),
        identity("mixed", "mixed-child-thread", Some("root-thread"), Some(11)),
        identity("mixed", "mixed-root-thread", None, Some(12)),
    ];
    let mut messages = vec![
        message("root-b", 1, Fast),
        message("root-a", 1, Standard),
        message("shared", 11, Unknown),
        message("mixed", 12, Unknown),
        message("unidentified", 20, Unknown),
    ];
    messages[2].physical_session_id = Some(String::from("shared"));
    messages[4].is_subagent = true;

    assign_subagent_messages_to_root_sessions(&mut messages, identities, &HashMap::new());

    assert_eq!(
        messages.iter().map(assignment).collect::<Vec<_>>(),
        [
            ("root-b", Fast, false),
            ("root-b", Standard, false),
            ("root-b", Fast, true),
            ("mixed", Fast, false),
            ("unidentified", Unknown, true),
        ],
    );
    assert_eq!(messages[2].physical_session_id.as_deref(), Some("shared"));
}
