//! `entry_backfill` 的单元测试：老会话里"产物卡缺工作流 / 缺打码标记"的那一批要补回来。

use super::*;

fn conn() -> Connection {
    let conn = crate::infra::db::open_memory().unwrap();
    let schema_path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("..")
        .join("db")
        .join("schema.sqlite.sql");
    let schema = std::fs::read_to_string(&schema_path)
        .unwrap_or_else(|e| panic!("读不到 {}：{e}", schema_path.display()));
    conn.execute_batch(&schema).expect("建 schema");
    crate::infra::db::assert_ready(&conn).unwrap();
    conn
}

/// 造一条最小会话：会话 → 消息 → 块 + 一次工具调用（外键都要立得住）。
fn seed(
    conn: &Connection,
    call_id: &str,
    payload: &str,
    result_json: Option<&str>,
) {
    conn.execute(
        "INSERT OR IGNORE INTO ai_conversations (id) VALUES ('c1')",
        [],
    )
    .unwrap();
    conn.execute(
        "INSERT OR IGNORE INTO ai_messages (id, conversation_id, role) VALUES ('m1', 'c1', 'assistant')",
        [],
    )
    .unwrap();
    conn.execute(
        "INSERT OR IGNORE INTO ai_runs (id, conversation_id, status) VALUES ('r1', 'c1', 'completed')",
        [],
    )
    .unwrap();
    conn.execute(
        "INSERT INTO ai_tool_calls (id, run_id, provider_call_id, name, status, result_json) \
         VALUES (?1, 'r1', ?2, 'comfy_submit', 'ok', ?3)",
        params![format!("tc-{call_id}"), call_id, result_json],
    )
    .unwrap();
    conn.execute(
        "INSERT INTO ai_message_parts (message_id, ordinal, type, tool_call_id, json_payload) \
         VALUES ('m1', (SELECT IFNULL(MAX(ordinal), 0) + 1 FROM ai_message_parts), \
                 'tool_result', ?1, ?2)",
        params![call_id, payload],
    )
    .unwrap();
}

fn payload_of(conn: &Connection, call_id: &str) -> Value {
    let text: String = conn
        .query_row(
            "SELECT json_payload FROM ai_message_parts WHERE tool_call_id = ?1",
            params![call_id],
            |row| row.get(0),
        )
        .unwrap();
    serde_json::from_str(&text).unwrap()
}

#[test]
fn 老块的产物卡补回工作流入口与打码标记() {
    let conn = conn();
    seed(
        &conn,
        "call-1",
        // 老形状：只有 mediaIds（真库 212 条都是这样）
        r#"{"name":"comfy_submit","ok":true,"code":null,"elapsedMs":900,"approval":"not_required","mediaIds":[31]}"#,
        Some(
            r#"{"promptId":7,"capturedPromptId":42,"status":"success","mediaIds":[31],"nsfwMediaIds":[31]}"#,
        ),
    );

    assert_eq!(backfill_produced_entries(&conn).unwrap(), 1);
    let payload = payload_of(&conn, "call-1");
    assert_eq!(payload["capturedPromptId"], serde_json::json!(42));
    assert_eq!(payload["nsfwMediaIds"], serde_json::json!([31]));
    // 原来的键一个都不能动
    assert_eq!(payload["mediaIds"], serde_json::json!([31]));
    assert_eq!(payload["ok"], serde_json::json!(true));
    assert_eq!(payload["elapsedMs"], serde_json::json!(900));
}

#[test]
fn 回填是幂等的_已有值不许被覆盖() {
    let conn = conn();
    // 第一条：已经是新形状（不该被动）
    seed(
        &conn,
        "call-new",
        r#"{"name":"comfy_submit","ok":true,"mediaIds":[31],"capturedPromptId":99,"nsfwMediaIds":[]}"#,
        Some(r#"{"mediaIds":[31],"capturedPromptId":42,"nsfwMediaIds":[31]}"#),
    );
    // 第二条：老形状，但结果里也没有这两个键（不该编一个出来）
    seed(
        &conn,
        "call-no-key",
        r#"{"name":"comfy_submit","ok":false,"mediaIds":[]}"#,
        Some(r#"{"status":"error","mediaIds":[]}"#),
    );

    assert_eq!(backfill_produced_entries(&conn).unwrap(), 0);
    let already = payload_of(&conn, "call-new");
    assert_eq!(
        already["capturedPromptId"],
        serde_json::json!(99),
        "已有值不许被结果里的旧值顶掉"
    );
    let bare = payload_of(&conn, "call-no-key");
    assert!(bare.get("capturedPromptId").is_none(), "没有就是没有");

    // 标记落下之后不再重扫
    mark_entry_backfill_done(&conn).unwrap();
    assert!(!entry_backfill_needed(&conn).unwrap());
}

#[test]
fn 回填标记跟着版本走() {
    let conn = conn();
    assert!(entry_backfill_needed(&conn).unwrap(), "没有标记时必须跑");
    mark_entry_backfill_done(&conn).unwrap();
    assert!(!entry_backfill_needed(&conn).unwrap(), "同一版本不再重复扫");

    conn.execute(
        "UPDATE app_settings SET v = ?1 WHERE k = ?2",
        params!["0", ENTRY_BACKFILL_KEY],
    )
    .unwrap();
    assert!(entry_backfill_needed(&conn).unwrap(), "旧版本标记必须再跑");
}
