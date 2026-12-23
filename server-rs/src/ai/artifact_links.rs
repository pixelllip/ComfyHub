//! 主动提交超时后的「迟到产物」归属（2026-12-22）。
//!
//! `comfy_submit` 等满 `waitSeconds` 只说明这一次运行还在 ComfyUI 里，不是失败。
//! 这时助手消息里的工具结果只有 `status: "timeout"` 和空的 `mediaIds`。等后台捕获
//! 真正把文件收进画廊以后，界面必须仍能认出「这是那条回复提交的产物」并把它挂在
//! 气泡最下方 —— 这里就是把这条关系落库、再在捕获完成时补回结构化结果的地方。
//!
//! 关系表 `ai_artifact_links` 只由桌面执行器 / 捕获链路读写，不进同步范围。
//! 回填只补缺：已带产物 id 的工具结果一个字都不改写；没等到产物的旧超时
//! 工具结果会被加上 `pendingArtifacts`，前端的产物轮询由此接上。

use std::collections::HashSet;

use rusqlite::OptionalExtension;
use serde_json::{json, Value};

use crate::web::routes::{ApiError, AppState};

/// 一次迟到产物在结构化结果里要补上的几个键（与 `comfy_submit` 的实时结果同形）。
#[derive(Debug, Clone, Default)]
pub struct Artifacts {
    pub media_ids: Vec<i64>,
    pub nsfw_media_ids: Vec<i64>,
    pub captured_prompt_id: Option<i64>,
    pub media_files: Vec<Value>,
}

impl Artifacts {
    /// 把产物信息并进 `comfy_submit` 的结构化结果（`ai_tool_calls.result_json` /
    /// `tool_result.json_payload`）。界面只认这几个键，不解析模型正文。
    pub fn merge_into(&self, payload: &mut Value) {
        let Some(map) = payload.as_object_mut() else {
            return;
        };
        map.insert("status".into(), json!("success"));
        map.insert("mediaIds".into(), json!(self.media_ids));
        map.insert("mediaCount".into(), json!(self.media_ids.len()));
        map.insert("mediaFiles".into(), json!(self.media_files));
        map.insert("nsfwMediaIds".into(), json!(self.nsfw_media_ids));
        map.insert("nsfw".into(), json!(!self.nsfw_media_ids.is_empty()));
        if let Some(id) = self.captured_prompt_id {
            map.insert("capturedPromptId".into(), json!(id));
        }
        map.insert(
            "message".into(),
            json!("完成，产物已入库（超时后由后台捕获补上）"),
        );
        // 旧提示写着「可以稍后用 comfy_get_run 查」；现在产物已经回来了，删掉它。
        map.remove("hint");
        map.remove("pendingArtifacts");
    }
}

/// 超时结果在结构化 payload 里的标记：后台捕获完成后会自动补 `mediaIds`。
/// 前端据此启动一次「等产物」轮询，而不是让 AI 自己轮询。
pub const PENDING_KEY: &str = "pendingArtifacts";

fn now_iso() -> String {
    crate::infra::iso_time::from_system_time(std::time::SystemTime::now())
}

fn dedup_positive(ids: impl IntoIterator<Item = i64>) -> Vec<i64> {
    let mut out = Vec::new();
    for id in ids {
        if id > 0 && !out.contains(&id) {
            out.push(id);
        }
    }
    out
}

fn merge_text_payload(old: Option<&str>, artifacts: &Artifacts) -> String {
    let mut value: Value = old
        .and_then(|raw| serde_json::from_str::<Value>(raw).ok())
        .filter(Value::is_object)
        .unwrap_or_else(|| json!({}));
    artifacts.merge_into(&mut value);
    value.to_string()
}

fn pending_text_payload(old: Option<&str>, run_key: &str, status: &str) -> String {
    let mut value: Value = old
        .and_then(|raw| serde_json::from_str::<Value>(raw).ok())
        .filter(Value::is_object)
        .unwrap_or_else(|| json!({}));
    if let Some(map) = value.as_object_mut() {
        map.insert(PENDING_KEY.into(), json!(true));
        map.insert("runKey".into(), json!(run_key));
        if !status.is_empty() {
            map.insert("status".into(), json!(status));
        }
    }
    value.to_string()
}

/// 取出这些 media id 的 NSFW 标记（以库里的事实为准，不信调用方的声明）。
fn artifacts_for_ids(
    state: &AppState,
    media_ids: &[i64],
    prompt_id: Option<i64>,
) -> Result<Artifacts, ApiError> {
    let media_ids = dedup_positive(media_ids.iter().copied());
    if media_ids.is_empty() {
        return Ok(Artifacts {
            media_ids,
            nsfw_media_ids: Vec::new(),
            captured_prompt_id: prompt_id,
            media_files: Vec::new(),
        });
    }
    let nsfw_ids = state.with(|conn| {
        let marks = vec!["?"; media_ids.len()].join(",");
        let sql =
            format!("SELECT id FROM media_assets WHERE id IN ({marks}) AND nsfw != 0 ORDER BY id");
        let mut stmt = conn.prepare(&sql)?;
        let rows = stmt.query_map(rusqlite::params_from_iter(media_ids.iter()), |row| {
            row.get::<_, i64>(0)
        })?;
        rows.collect::<rusqlite::Result<Vec<_>>>()
    })?;
    let media_files = crate::comfy::media_view::file_names_of(state, &media_ids);
    Ok(Artifacts {
        media_ids,
        nsfw_media_ids: nsfw_ids,
        captured_prompt_id: prompt_id,
        media_files,
    })
}

/// 按 `run_key` 找已经入库的产物（`source_ref` 或它捕获出来那条提示词的 `prompt_id`）。
fn artifacts_by_run_key(state: &AppState, run_key: &str) -> Result<Option<Artifacts>, ApiError> {
    let (prompt_id, ids) = state.with(|conn| {
        let prompt_id: Option<i64> = conn
            .query_row(
                "SELECT prompt_id FROM capture_runs WHERE run_key = ?1",
                rusqlite::params![run_key],
                |row| row.get::<_, Option<i64>>(0),
            )
            .optional()?
            .flatten();
        let mut stmt = conn.prepare(
            "SELECT id FROM media_assets \
              WHERE source_ref = ?1 OR (?2 IS NOT NULL AND prompt_id = ?2) \
              ORDER BY id",
        )?;
        let ids = stmt
            .query_map(rusqlite::params![run_key, prompt_id], |row| {
                row.get::<_, i64>(0)
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok((prompt_id, ids))
    })?;
    if ids.is_empty() {
        return Ok(None);
    }
    Ok(Some(artifacts_for_ids(state, &ids, prompt_id)?))
}

/// 在同一个事务里改「这一条消息 / 这一次工具调用」的所有载荷副本。
fn for_each_payload_row(
    tx: &rusqlite::Transaction<'_>,
    message_id: &str,
    tool_call_id: &str,
    mut rewrite: impl FnMut(Option<&str>) -> String,
) -> rusqlite::Result<usize> {
    let mut changed = 0usize;
    let calls: Vec<(String, Option<String>)> = {
        let mut stmt = tx.prepare(
            "SELECT tc.id, tc.result_json \
               FROM ai_tool_calls tc \
               JOIN ai_runs r ON r.id = tc.run_id \
              WHERE r.assistant_message_id = ?1 AND tc.provider_call_id = ?2",
        )?;
        let rows = stmt
            .query_map(rusqlite::params![message_id, tool_call_id], |row| {
                Ok((row.get::<_, String>(0)?, row.get::<_, Option<String>>(1)?))
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        rows
    };
    for (id, old) in calls {
        let next = rewrite(old.as_deref());
        tx.execute(
            "UPDATE ai_tool_calls SET result_json = ?1 WHERE id = ?2",
            rusqlite::params![next, id],
        )?;
        changed += 1;
    }

    let parts: Vec<(i64, Option<String>)> = {
        let mut stmt = tx.prepare(
            "SELECT ordinal, json_payload FROM ai_message_parts \
              WHERE message_id = ?1 AND type = 'tool_result' AND tool_call_id = ?2",
        )?;
        let rows = stmt
            .query_map(rusqlite::params![message_id, tool_call_id], |row| {
                Ok((row.get::<_, i64>(0)?, row.get::<_, Option<String>>(1)?))
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        rows
    };
    for (ordinal, old) in parts {
        let next = rewrite(old.as_deref());
        tx.execute(
            "UPDATE ai_message_parts SET json_payload = ?1 \
              WHERE message_id = ?2 AND ordinal = ?3",
            rusqlite::params![next, message_id, ordinal],
        )?;
        changed += 1;
    }
    Ok(changed)
}

/// 把一次运行的产物挂回所有等它的消息 / 工具调用。
///
/// 幂等：同一 `run_key` 重放只会把同样的键再写一遍。返回命中的关系数（没有关系时为 0）。
fn attach_run(state: &AppState, run_key: &str, artifacts: &Artifacts) -> Result<usize, ApiError> {
    if artifacts.media_ids.is_empty() {
        return Ok(0);
    }
    let media_json = serde_json::to_string(&artifacts.media_ids).unwrap_or_else(|_| "[]".into());
    let nsfw_json =
        serde_json::to_string(&artifacts.nsfw_media_ids).unwrap_or_else(|_| "[]".into());
    let now = now_iso();
    let touched = state.write(|tx| {
        let links: Vec<(String, String)> = {
            let mut stmt = tx.prepare(
                "SELECT message_id, tool_call_id FROM ai_artifact_links WHERE run_key = ?1",
            )?;
            let rows = stmt
                .query_map(rusqlite::params![run_key], |row| {
                    Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            rows
        };
        if links.is_empty() {
            return Ok(0usize);
        }
        for (message_id, tool_call_id) in &links {
            for_each_payload_row(tx, message_id, tool_call_id, |old| {
                merge_text_payload(old, artifacts)
            })?;
        }
        tx.execute(
            "UPDATE ai_artifact_links \
                SET media_ids_json = ?1, nsfw_ids_json = ?2, captured_prompt_id = ?3, \
                    attached_at = COALESCE(attached_at, ?4), updated_at = ?4 \
              WHERE run_key = ?5",
            rusqlite::params![
                media_json,
                nsfw_json,
                artifacts.captured_prompt_id,
                now,
                run_key
            ],
        )?;
        Ok(links.len())
    })?;
    if touched > 0 {
        update_submission_memory(state, run_key, artifacts);
    }
    Ok(touched)
}

/// 更新右侧栏 / `comfy_get_status` 看的那份内存提交记录：超时的那条现在真的完成了。
fn update_submission_memory(state: &AppState, run_key: &str, artifacts: &Artifacts) {
    let Some(mut value) = state.submissions.find(run_key) else {
        return;
    };
    let Some(map) = value.as_object_mut() else {
        return;
    };
    map.insert("status".into(), json!("success"));
    map.insert("mediaIds".into(), json!(artifacts.media_ids));
    if let Some(id) = artifacts.captured_prompt_id {
        map.insert("capturedPromptId".into(), json!(id));
    }
    map.insert("finishedAt".into(), json!(now_iso()));
    map.insert(
        "message".into(),
        json!("完成，产物已入库（超时后由后台捕获补上）"),
    );
    map.remove("error");
    state.submissions.record(value);
}

/// 记录一次「这次提交还没产物、等后台捕获补上」的关系。
///
/// 返回 `Some(artifacts)` = 登记时这一跑其实已经入库（超时与捕获撞在同一个瞬间），
/// 调用方要把这几个键立刻并进这次的工具结果；`None` = 还在等。
pub fn note_pending(
    state: &AppState,
    run_key: &str,
    conversation_id: &str,
    run_id: Option<&str>,
    message_id: &str,
    tool_call_id: &str,
) -> Result<Option<Artifacts>, ApiError> {
    let run_key = run_key.trim();
    if run_key.is_empty() || message_id.trim().is_empty() || tool_call_id.trim().is_empty() {
        return Ok(None);
    }
    let now = now_iso();
    state.write(|tx| {
        tx.execute(
            "INSERT OR IGNORE INTO ai_artifact_links \
             (run_key, conversation_id, run_id, message_id, tool_call_id, created_at, updated_at) \
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?6)",
            rusqlite::params![
                run_key,
                conversation_id,
                run_id,
                message_id,
                tool_call_id,
                now
            ],
        )?;
        Ok(())
    })?;
    let Some(artifacts) = artifacts_by_run_key(state, run_key)? else {
        return Ok(None);
    };
    if artifacts.media_ids.is_empty() {
        return Ok(None);
    }
    attach_run(state, run_key, &artifacts)?;
    Ok(Some(artifacts))
}

/// 后台捕获成功之后调：把产物 id 等补回每条等这一跑的消息。
///
/// `media_ids` 用捕获返回的那一份（其中可能有同字节重复回填的已有产物 id），
/// `prompt_id` 是这次捕获新建 / 复用的提示词 id。
pub fn on_run_ingested(
    state: &AppState,
    run_key: &str,
    prompt_id: Option<i64>,
    media_ids: &[i64],
) -> Result<usize, ApiError> {
    if media_ids.is_empty() {
        return Ok(0);
    }
    let artifacts = artifacts_for_ids(state, media_ids, prompt_id)?;
    attach_run(state, run_key, &artifacts)
}

/// 记录完工具调用后复核一次：若捕获恰好在这一瞬间完成，把已经挂上的产物
/// 再补回刚插入的 `ai_tool_calls` / 消息块（不然它只落在关系表里）。
pub fn reapply_attached(state: &AppState, run_key: &str) -> Result<usize, ApiError> {
    let row: Option<(Option<String>, Option<String>, Option<i64>)> = state.with(|conn| {
        Ok(conn
            .query_row(
                "SELECT media_ids_json, nsfw_ids_json, captured_prompt_id \
                   FROM ai_artifact_links \
                  WHERE run_key = ?1 AND attached_at IS NOT NULL AND media_ids_json IS NOT NULL",
                rusqlite::params![run_key],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            )
            .optional()?)
    })?;
    let Some((Some(media_json), nsfw_json, prompt_id)) = row else {
        return Ok(0);
    };
    let Some(media_ids) = serde_json::from_str::<Vec<i64>>(&media_json).ok() else {
        eprintln!("[ai] 产物归属的 media_ids_json 坏了（runKey={run_key}）");
        return Ok(0);
    };
    let nsfw_media_ids = nsfw_json
        .as_deref()
        .and_then(|raw| serde_json::from_str::<Vec<i64>>(raw).ok())
        .unwrap_or_default();
    let media_files = crate::comfy::media_view::file_names_of(state, &media_ids);
    attach_run(
        state,
        run_key,
        &Artifacts {
            media_ids,
            nsfw_media_ids,
            captured_prompt_id: prompt_id,
            media_files,
        },
    )
}

/// 执行器每次 `sink_now` 重建 `ai_message_parts` 之前调用：把已经挂上的产物信息
/// 再叠回内存块（捕获可能发生在「工具结果已落库、sink 还没重建」之间）。
pub fn apply_to_parts(
    state: &AppState,
    message_id: &str,
    parts: &mut [(String, String, Option<String>, Option<String>)],
) -> Result<(), ApiError> {
    let links: Vec<(String, Option<String>, Option<String>, Option<i64>)> = state.with(|conn| {
        let mut stmt = conn.prepare(
            "SELECT tool_call_id, media_ids_json, nsfw_ids_json, captured_prompt_id \
               FROM ai_artifact_links \
              WHERE message_id = ?1 AND attached_at IS NOT NULL AND media_ids_json IS NOT NULL",
        )?;
        let rows = stmt
            .query_map(rusqlite::params![message_id], |row| {
                Ok((
                    row.get::<_, String>(0)?,
                    row.get::<_, Option<String>>(1)?,
                    row.get::<_, Option<String>>(2)?,
                    row.get::<_, Option<i64>>(3)?,
                ))
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(rows)
    })?;
    for (tool_call_id, media_json, nsfw_json, prompt_id) in links {
        let Some(media_ids) = media_json
            .as_deref()
            .and_then(|raw| serde_json::from_str::<Vec<i64>>(raw).ok())
        else {
            eprintln!("[ai] 产物归属的 media_ids_json 坏了（toolCallId={tool_call_id}）");
            continue;
        };
        let nsfw_media_ids = nsfw_json
            .as_deref()
            .and_then(|raw| serde_json::from_str::<Vec<i64>>(raw).ok())
            .unwrap_or_default();
        let media_files = crate::comfy::media_view::file_names_of(state, &media_ids);
        let artifacts = Artifacts {
            media_ids,
            nsfw_media_ids,
            captured_prompt_id: prompt_id,
            media_files,
        };
        for (kind, _text, part_call_id, payload) in parts.iter_mut() {
            if kind != "tool_result" || part_call_id.as_deref() != Some(tool_call_id.as_str()) {
                continue;
            }
            let mut value: Value = payload
                .as_deref()
                .and_then(|raw| serde_json::from_str::<Value>(raw).ok())
                .filter(Value::is_object)
                .unwrap_or_else(|| json!({}));
            artifacts.merge_into(&mut value);
            *payload = Some(value.to_string());
        }
    }
    Ok(())
}

/// 给一条还没等到产物的旧工具结果补上 `pendingArtifacts` 标记（前端据此开始等）。
fn mark_pending_marker(
    state: &AppState,
    message_id: &str,
    tool_call_id: &str,
    run_key: &str,
    status: &str,
) -> Result<(), ApiError> {
    state.write(|tx| {
        for_each_payload_row(tx, message_id, tool_call_id, |old| {
            pending_text_payload(old, run_key, status)
        })?;
        Ok(())
    })
}

/// 启动时的只补缺回填（2026-12-22）。
///
/// 老代码在超时回执之后没留下 `(run_key → 消息)` 的关系；那一跑后来真的出了图，
/// 真结果也还在 `ai_tool_calls.result_json` 里。这里按 `runKey` 找回关系：
/// 已经能取到产物的直接补进消息块；还在跑的挂上 `pendingArtifacts` 等后台捕获。
#[derive(Debug, Default)]
pub struct BackfillReport {
    pub linked: usize,
    pub attached: usize,
}

pub fn backfill(state: &AppState) -> Result<BackfillReport, ApiError> {
    let mut report = BackfillReport::default();
    let candidates: Vec<(String, String, String, String, Option<String>)> = state.with(|conn| {
        let mut stmt = conn.prepare(
            "SELECT tc.provider_call_id, tc.run_id, r.conversation_id, r.assistant_message_id, \
                    tc.result_json \
               FROM ai_tool_calls tc \
               JOIN ai_runs r ON r.id = tc.run_id \
              WHERE tc.name = 'comfy_submit' AND tc.status = 'ok' \
                AND r.assistant_message_id IS NOT NULL \
                AND tc.result_json LIKE '%\"runKey\"%'",
        )?;
        let rows = stmt
            .query_map([], |row| {
                Ok((
                    row.get::<_, String>(0)?,
                    row.get::<_, String>(1)?,
                    row.get::<_, String>(2)?,
                    row.get::<_, String>(3)?,
                    row.get::<_, Option<String>>(4)?,
                ))
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(rows)
    })?;
    let existing: HashSet<String> = state.with(|conn| {
        let mut stmt = conn.prepare("SELECT run_key FROM ai_artifact_links")?;
        let rows = stmt
            .query_map([], |row| row.get::<_, String>(0))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(rows.into_iter().collect())
    })?;

    for (call_id, run_id, conversation_id, message_id, result_json) in candidates {
        let Some(value) = result_json
            .as_deref()
            .and_then(|raw| serde_json::from_str::<Value>(raw).ok())
        else {
            continue;
        };
        let Some(map) = value.as_object() else {
            continue;
        };
        let media_empty = map
            .get("mediaIds")
            .and_then(Value::as_array)
            .map(Vec::is_empty)
            .unwrap_or(true);
        if !media_empty {
            continue;
        }
        let status = map.get("status").and_then(Value::as_str).unwrap_or("");
        if status == "error" {
            continue;
        }
        let Some(run_key) = map
            .get("runKey")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|key| !key.is_empty())
        else {
            continue;
        };
        if existing.contains(run_key) {
            continue;
        }
        match note_pending(
            state,
            run_key,
            &conversation_id,
            Some(&run_id),
            &message_id,
            &call_id,
        ) {
            Ok(Some(_)) => {
                report.linked += 1;
                report.attached += 1;
            }
            Ok(None) => {
                report.linked += 1;
                if let Err(error) =
                    mark_pending_marker(state, &message_id, &call_id, run_key, status)
                {
                    eprintln!(
                        "[ai] 给超时提交补 pending 标记失败（runKey={run_key}）：{}",
                        error.human()
                    );
                }
            }
            Err(error) => {
                eprintln!(
                    "[ai] 找回超时提交的产物归属失败（runKey={run_key}）：{}",
                    error.human()
                );
            }
        }
    }

    // 关系早就在、但捕获完成时补写失败 / 进程恰好退出——启动再试一次。
    let pending: Vec<String> = state.with(|conn| {
        let mut stmt =
            conn.prepare("SELECT run_key FROM ai_artifact_links WHERE attached_at IS NULL")?;
        let rows = stmt
            .query_map([], |row| row.get::<_, String>(0))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(rows)
    })?;
    for run_key in pending {
        match artifacts_by_run_key(state, &run_key) {
            Ok(Some(artifacts)) => {
                if attach_run(state, &run_key, &artifacts)? > 0 {
                    report.attached += 1;
                }
            }
            Ok(None) => {}
            Err(error) => eprintln!(
                "[ai] 重试超时提交的产物归属失败（runKey={run_key}）：{}",
                error.human()
            ),
        }
    }
    Ok(report)
}

#[cfg(test)]
mod tests;
