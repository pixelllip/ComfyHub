//! 「生成的产物」入口的**历史回填**（2026-11-20）。
//!
//! # 为什么需要它
//!
//! 2026-11-20 之前 `executor::Sink::push_tool_result` 只把 `mediaIds` 抄进
//! `ai_message_parts.json_payload`：`capturedPromptId`（产物卡上的「查看工作流」）
//! 与 `nsfwMediaIds`（那张卡只糊这几张）**只活在实时事件里**。于是已经定稿的历史
//! 会话重开之后：工作流入口消失、打码标记也丢了。
//!
//! 真结果并没有丢 —— `ai_tool_calls.result_json` 里一直是完整的。这里按
//! `provider_call_id` 把缺的那几个键合回 parts。
//!
//! # 四条纪律
//!
//! 1. **只补缺的键**：parts 里已经有的值一个字都不动（用户可能已经落过新形状的数据）；
//! 2. **只碰 `tool_result` 块**（`tool_call` 块里是模型的参数，不是结果）；
//! 3. **只认能对上的调用**：`parts.tool_call_id` 与 `ai_tool_calls.provider_call_id` 相等；
//!    找不到、解析不出 JSON 的一律跳过，**不编**一个值出来；
//! 4. **只跑一次**：`app_settings` 里记版本号（与 `capture.*.backfill` 同一个模式），
//!    同一版本不会重复扫；以后再改形状就 +1。

use rusqlite::{params, Connection};
use serde_json::Value;

/// `app_settings` 里"产物入口回填跑到哪一版"的键。
pub const ENTRY_BACKFILL_KEY: &str = "ai.produced.entry.backfill";

/// 当前回填版本。**再改回填规则就 +1**（启动时会重扫一遍）。
pub const ENTRY_BACKFILL_VERSION: i64 = 1;

/// 一次最多补多少行。老库很大时别把启动卡死：剩下的下次启动继续（标记最后才落）。
const MAX_ROWS: usize = 5_000;

fn marker(conn: &Connection) -> rusqlite::Result<Option<i64>> {
    use rusqlite::OptionalExtension;
    let raw: Option<String> = conn
        .query_row(
            "SELECT v FROM app_settings WHERE k = ?1",
            [ENTRY_BACKFILL_KEY],
            |row| row.get(0),
        )
        .optional()?;
    Ok(raw
        .as_deref()
        .and_then(|text| text.trim().parse::<i64>().ok()))
}

/// 回填还要不要跑（没有标记 / 标记低于当前版本 → `true`）。
pub fn entry_backfill_needed(conn: &Connection) -> rusqlite::Result<bool> {
    Ok(marker(conn)?.unwrap_or(0) < ENTRY_BACKFILL_VERSION)
}

/// 记下"这一版回填已经跑过"。
pub fn mark_entry_backfill_done(conn: &Connection) -> rusqlite::Result<()> {
    conn.execute(
        "INSERT INTO app_settings (k, v) VALUES (?1, ?2)
         ON CONFLICT(k) DO UPDATE SET v = excluded.v, \
            updated_at = strftime('%Y-%m-%dT%H:%M:%fZ','now')",
        params![ENTRY_BACKFILL_KEY, ENTRY_BACKFILL_VERSION.to_string()],
    )?;
    Ok(())
}

/// 启动时跑的那一趟，返回补了几条消息块。
pub fn run_entry_backfill(conn: &Connection) -> rusqlite::Result<usize> {
    let updated = backfill_produced_entries(conn)?;
    mark_entry_backfill_done(conn)?;
    Ok(updated)
}

/// 把 `capturedPromptId` / `nsfwMediaIds` 合回**还缺它们的**产物结果块。
///
/// 返回补了几条（0 = 老数据本来就没有这些键，或者已经补过）。
pub fn backfill_produced_entries(conn: &Connection) -> rusqlite::Result<usize> {
    // 先全读出来再更新：边读游标边写同一张表不可靠（与 `capture_ingest` 的回填同一条）。
    let rows: Vec<(String, i64, String, String)> = {
        let mut stmt = conn.prepare(
            "SELECT p.message_id, p.ordinal, p.json_payload, t.result_json \
               FROM ai_message_parts p \
               JOIN ai_tool_calls t ON t.provider_call_id = p.tool_call_id \
              WHERE p.type = 'tool_result' \
                AND p.json_payload LIKE '%\"mediaIds\"%' \
                AND (p.json_payload NOT LIKE '%\"capturedPromptId\"%' \
                     OR p.json_payload NOT LIKE '%\"nsfwMediaIds\"%') \
                AND t.result_json IS NOT NULL \
              LIMIT ?1",
        )?;
        let mapped = stmt.query_map(params![MAX_ROWS as i64], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?))
        })?;
        mapped.collect::<rusqlite::Result<Vec<_>>>()?
    };

    let mut updated = 0;
    for (message_id, ordinal, payload_text, result_text) in rows {
        let Ok(result) = serde_json::from_str::<Value>(&result_text) else {
            continue;
        };
        let Ok(mut payload) = serde_json::from_str::<Value>(&payload_text) else {
            continue;
        };
        let Some(map) = payload.as_object_mut() else {
            continue;
        };
        let mut changed = false;
        for key in ["capturedPromptId", "nsfwMediaIds"] {
            if map.contains_key(key) {
                continue;
            }
            if let Some(value) = result.get(key) {
                map.insert(key.to_string(), value.clone());
                changed = true;
            }
        }
        if !changed {
            continue;
        }
        conn.execute(
            "UPDATE ai_message_parts SET json_payload = ?1 \
              WHERE message_id = ?2 AND ordinal = ?3",
            params![payload.to_string(), message_id, ordinal],
        )?;
        updated += 1;
    }
    Ok(updated)
}

#[cfg(test)]
mod tests;
