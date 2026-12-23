use serde_json::{json, Value};

use super::*;

fn test_state() -> AppState {
    let conn = crate::infra::db::open_memory().expect("内存库");
    let schema_path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("..")
        .join("db")
        .join("schema.sqlite.sql");
    let schema = std::fs::read_to_string(&schema_path)
        .unwrap_or_else(|e| panic!("读不到 {}：{e}", schema_path.display()));
    conn.execute_batch(&schema).expect("建 schema");
    crate::infra::db::assert_ready(&conn).expect("schema 版本");
    AppState::new(
        conn,
        ":memory:",
        crate::infra::testpaths::scratch("artifact-links"),
    )
}

const RUN_KEY: &str = "run-late-1";
const CALL_ID: &str = "call-late-1";
const MESSAGE_ID: &str = "message-late-1";
const CONVERSATION_ID: &str = "conv-late-1";
const RUN_ID: &str = "ai-run-late-1";

fn timeout_result() -> Value {
    json!({
        "name": "comfy_submit",
        "ok": true,
        "status": "timeout",
        "runKey": RUN_KEY,
        "mediaIds": [],
        "nsfwMediaIds": [],
        "pendingArtifacts": true,
        "hint": "还没跑完（runKey=run-late-1）",
    })
}

fn seed_timeout_tool_call(state: &AppState) {
    let result = timeout_result();
    let part = json!({
        "name": "comfy_submit",
        "ok": true,
        "status": "timeout",
        "runKey": RUN_KEY,
        "mediaIds": [],
        "nsfwMediaIds": [],
        "pendingArtifacts": true,
        "hint": "还没跑完",
    });
    state
        .write(|tx| {
            tx.execute(
                "INSERT INTO ai_conversations (id, title) VALUES (?1, 't')",
                rusqlite::params![CONVERSATION_ID],
            )?;
            tx.execute(
                "INSERT INTO ai_messages (id, conversation_id, seq, role, status) \
                 VALUES (?1, ?2, 1, 'assistant', 'complete')",
                rusqlite::params![MESSAGE_ID, CONVERSATION_ID],
            )?;
            tx.execute(
                "INSERT INTO ai_runs (id, conversation_id, status, assistant_message_id) \
                 VALUES (?1, ?2, 'completed', ?3)",
                rusqlite::params![RUN_ID, CONVERSATION_ID, MESSAGE_ID],
            )?;
            tx.execute(
                "INSERT INTO ai_tool_calls \
                   (id, run_id, provider_call_id, name, status, result_json) \
                 VALUES ('tc-late-1', ?1, ?2, 'comfy_submit', 'ok', ?3)",
                rusqlite::params![RUN_ID, CALL_ID, result.to_string()],
            )?;
            tx.execute(
                "INSERT INTO ai_message_parts \
                   (message_id, ordinal, type, tool_call_id, json_payload) \
                 VALUES (?1, 0, 'tool_result', ?2, ?3)",
                rusqlite::params![MESSAGE_ID, CALL_ID, part.to_string()],
            )?;
            Ok(())
        })
        .expect("seed tool call");
}

fn seed_captured_media(state: &AppState) -> i64 {
    state
        .write(|tx| {
            tx.execute(
                "INSERT OR IGNORE INTO prompts (id, positive_prompt) VALUES (100, 'p')",
                [],
            )?;
            tx.execute(
                "INSERT INTO capture_runs (run_key, prompt_id, status, media_count) \
                 VALUES (?1, 100, 'success', 1)",
                rusqlite::params![RUN_KEY],
            )?;
            tx.execute(
                "INSERT INTO media_assets \
                   (prompt_id, kind, title, original_name, stored_name, source_ref, nsfw) \
                 VALUES (100, 'IMAGE', 'x', 'x.png', 'x.png', ?1, 1)",
                rusqlite::params![RUN_KEY],
            )?;
            Ok(tx.last_insert_rowid())
        })
        .expect("seed captured media")
}

fn payload_of_part(state: &AppState) -> Value {
    let raw: String = state
        .with(|conn| {
            conn.query_row(
                "SELECT json_payload FROM ai_message_parts \
                  WHERE message_id = ?1 AND type = 'tool_result' AND tool_call_id = ?2",
                rusqlite::params![MESSAGE_ID, CALL_ID],
                |row| row.get(0),
            )
        })
        .expect("读 part");
    serde_json::from_str(&raw).expect("解析 part payload")
}

fn payload_of_call(state: &AppState) -> Value {
    let raw: String = state
        .with(|conn| {
            conn.query_row(
                "SELECT result_json FROM ai_tool_calls WHERE provider_call_id = ?1",
                rusqlite::params![CALL_ID],
                |row| row.get(0),
            )
        })
        .expect("读 tool call");
    serde_json::from_str(&raw).expect("解析 result_json")
}

#[test]
fn 超时提交在后台捕获后补回消息与工具调用并更新提交记录() {
    let state = test_state();
    seed_timeout_tool_call(&state);
    state.submissions.record(json!({
        "promptId": RUN_KEY,
        "submittedBy": "ai",
        "status": "timeout",
        "mediaIds": [],
        "elapsedMs": 420014,
    }));

    let waiting = note_pending(
        &state,
        RUN_KEY,
        CONVERSATION_ID,
        Some(RUN_ID),
        MESSAGE_ID,
        CALL_ID,
    )
    .expect("登记 pending");
    assert!(waiting.is_none(), "还没入库时没有可当场补的产物");
    assert_eq!(payload_of_part(&state)["mediaIds"], json!([]));

    let media_id = seed_captured_media(&state);
    let touched = on_run_ingested(&state, RUN_KEY, Some(100), &[media_id]).expect("捕获后补回");
    assert_eq!(touched, 1, "两条载荷副本都要补");

    for payload in [payload_of_part(&state), payload_of_call(&state)] {
        assert_eq!(payload["status"], json!("success"));
        assert_eq!(payload["mediaIds"], json!([media_id]));
        assert_eq!(payload["nsfwMediaIds"], json!([media_id]));
        assert_eq!(payload["capturedPromptId"], json!(100));
        assert!(
            payload.get("pendingArtifacts").is_none(),
            "产物已经挂上，等待标记必须去掉：{payload}"
        );
        assert!(
            payload.get("hint").is_none(),
            "旧提示还写着稍后用 comfy_get_run 查，产物回来后必须清掉：{payload}"
        );
    }

    let submission = state.submissions.find(RUN_KEY).expect("提交记录还在");
    assert_eq!(submission["status"], json!("success"));
    assert_eq!(submission["mediaIds"], json!([media_id]));
    assert_eq!(submission["capturedPromptId"], json!(100));

    let linked: Option<String> = state
        .with(|conn| {
            conn.query_row(
                "SELECT attached_at FROM ai_artifact_links WHERE run_key = ?1",
                rusqlite::params![RUN_KEY],
                |row| row.get(0),
            )
            .optional()
        })
        .expect("读关系");
    assert!(linked.is_some(), "关系上必须留下已挂上的时间");
}

#[test]
fn 登记时产物已经入库就当场并回并返回产物() {
    let state = test_state();
    seed_timeout_tool_call(&state);
    let media_id = seed_captured_media(&state);

    let got = note_pending(
        &state,
        RUN_KEY,
        CONVERSATION_ID,
        Some(RUN_ID),
        MESSAGE_ID,
        CALL_ID,
    )
    .expect("登记 pending")
    .expect("产物已经在库里，应当当场返回");
    assert_eq!(got.media_ids, vec![media_id]);
    assert_eq!(got.nsfw_media_ids, vec![media_id]);
    assert_eq!(got.captured_prompt_id, Some(100));
    assert_eq!(payload_of_part(&state)["mediaIds"], json!([media_id]));
}

#[test]
fn sink重建消息块时不会把刚补上的产物覆盖回超时形状() {
    let state = test_state();
    seed_timeout_tool_call(&state);
    let media_id = seed_captured_media(&state);
    assert!(note_pending(
        &state,
        RUN_KEY,
        CONVERSATION_ID,
        Some(RUN_ID),
        MESSAGE_ID,
        CALL_ID,
    )
    .expect("登记")
    .is_some());

    let mut parts = vec![(
        "tool_result".to_string(),
        "等待超时".to_string(),
        Some(CALL_ID.to_string()),
        Some(
            json!({
                "name": "comfy_submit",
                "ok": true,
                "status": "timeout",
                "runKey": RUN_KEY,
                "mediaIds": [],
                "pendingArtifacts": true,
            })
            .to_string(),
        ),
    )];
    apply_to_parts(&state, MESSAGE_ID, &mut parts).expect("叠回产物");
    let payload: Value = serde_json::from_str(parts[0].3.as_deref().unwrap()).unwrap();
    assert_eq!(payload["mediaIds"], json!([media_id]));
    assert_eq!(payload["status"], json!("success"));
    assert!(payload.get("pendingArtifacts").is_none());
}

#[test]
fn 启动回填能把老超时记录真的挂上产物且只跑一次() {
    let state = test_state();
    seed_timeout_tool_call(&state);
    let media_id = seed_captured_media(&state);

    let first = backfill(&state).expect("回填");
    assert_eq!(first.linked, 1);
    assert_eq!(first.attached, 1);
    assert_eq!(payload_of_part(&state)["mediaIds"], json!([media_id]));
    assert_eq!(payload_of_call(&state)["mediaIds"], json!([media_id]));

    let second = backfill(&state).expect("再回填一次");
    assert_eq!(second.linked, 0);
    assert_eq!(second.attached, 0);
}

#[test]
fn 回填把还没产物的老超时标成等待中且不重复插入关系() {
    let state = test_state();
    seed_timeout_tool_call(&state);

    let first = backfill(&state).expect("回填");
    assert_eq!(first.linked, 1);
    assert_eq!(first.attached, 0);
    assert_eq!(payload_of_part(&state)["pendingArtifacts"], json!(true));
    assert_eq!(payload_of_part(&state)["runKey"], json!(RUN_KEY));
    assert_eq!(payload_of_call(&state)["pendingArtifacts"], json!(true));

    let second = backfill(&state).expect("再回填一次");
    assert_eq!(second.linked, 0);
    assert_eq!(second.attached, 0);
}

#[test]
fn 记录工具调用后复核已挂上的关系能补回刚插入的旧快照() {
    let state = test_state();
    seed_timeout_tool_call(&state);
    let media_id = seed_captured_media(&state);
    note_pending(
        &state,
        RUN_KEY,
        CONVERSATION_ID,
        Some(RUN_ID),
        MESSAGE_ID,
        CALL_ID,
    )
    .expect("登记");
    on_run_ingested(&state, RUN_KEY, Some(100), &[media_id]).expect("先挂上");

    // 模拟极窄竞态：捕获在「登记刚返回空、工具调用还没插入」时完成，
    // 随后插入的还是旧超时快照。
    let stale = timeout_result().to_string();
    state
        .write(|tx| {
            tx.execute(
                "UPDATE ai_tool_calls SET result_json = ?1 WHERE provider_call_id = ?2",
                rusqlite::params![stale, CALL_ID],
            )?;
            tx.execute(
                "UPDATE ai_message_parts SET json_payload = ?1 \
                  WHERE message_id = ?2 AND tool_call_id = ?3",
                rusqlite::params![stale, MESSAGE_ID, CALL_ID],
            )?;
            Ok(())
        })
        .unwrap();
    assert_eq!(payload_of_part(&state)["mediaIds"], json!([]));

    assert_eq!(reapply_attached(&state, RUN_KEY).expect("复核"), 1);
    assert_eq!(payload_of_part(&state)["mediaIds"], json!([media_id]));
    assert_eq!(payload_of_call(&state)["mediaIds"], json!([media_id]));
}
