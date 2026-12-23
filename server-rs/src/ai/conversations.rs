//! 会话与消息的**读端点**（P4 第 21 步 = `/api/ai/*` 的第三批）。
//!
//! 为什么先搬这三条：界面打开 AI 工作台要做的第一件事就是"把历史会话列出来、
//! 点进去把消息与有序块画出来"。这一批搬完之后，**指向 Rust 后端也能看到全部历史** ——
//! 而不是整页 `接口不存在`。写侧（建会话 / 改标题 / 删会话 / 追加消息）留在下一批，
//! Run 与 SSE 更后面（R5/R6 还没重建）。
//!
//! # 形状逐条对照 `AiConversationRepo`（真库副本上比过，不是照 DTO 猜）
//!
//! * `AiConversationDto`：`id` / `title` / `providerId?` / `modelId?` /
//!   `systemPromptVersion` / `archived` / `messageCount` / `createdAt?` / `updatedAt?`
//!   —— 后两个可空（`isoTime` 解析不出来就 null → 键不出现），
//!   而 `systemPromptVersion`（默认 `"v1"`）与 `archived` / `messageCount`
//!   **一定在**（Kotlin `encodeDefaults = true`）。
//! * `title` 在库里是 NULL 时回 `"新对话"`（`toConversation` 的 `?:`），不是空串。
//! * `AiMessageDto`：`parts` **一定是数组**（没有块就是 `[]`），
//!   `text` NULL → `""`，`status` NULL → `"complete"`；`usage` 是**原样 JSON 对象**。
//! * `parts[]`：`type` 一定在，其余四个（`text` / `attachmentId` / `toolCallId` /
//!   `jsonPayload`）为空就**整个键不出现**。
//!
//! # 三条容易静默做错的地方
//!
//! 1. **有序块的顺序**：Kotlin 先按 `p.message_id, p.ordinal` 取出来、再按 `message_id`
//!    分组，所以**每一条消息内部的块是 ordinal 升序**。少了这一步，工具卡与正文的顺序
//!    就会乱（而正文还在，看起来只是"顺序有点怪"）。
//! 2. **消息顺序**是 `ORDER BY seq, created_at`（**不是** `created_at` 单列）——
//!    同一毫秒发的两条消息只靠 `seq` 才排得稳。
//! 3. **会话列表**是 `ORDER BY c.updated_at DESC LIMIT ?`，且 `WHERE (? = 1 OR c.archived = 0)`
//!    用的是**位置参数**与 `includeArchived=1/true` 两个写法都认；`limit` 夹在 1..500。

use serde::Serialize;
use serde_json::Value;

use rusqlite::OptionalExtension;

use crate::infra::iso_time::iso_time;
use crate::web::routes::{ApiError, AppState};

/// 会话列表里的一行（与 Kotlin `AiConversationDto` 逐字同形）。
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AiConversationDto {
    pub id: String,
    /// 库里 NULL → `"新对话"`（不是空串）
    pub title: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub provider_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub model_id: Option<String>,
    /// Kotlin 有默认值 `"v1"` 且 `encodeDefaults = true` → **一定在**
    pub system_prompt_version: String,
    pub archived: bool,
    pub message_count: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub created_at: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub updated_at: Option<String>,
}

/// 一条消息的一个有序块。
///
/// `Deserialize` 是为了 `POST .../messages` 的 `parts[]`（写侧与读侧**同一份结构**：
/// 分开写两份就会出现"写进去的键名与读出来的不一样"，而那种错在界面上只是少一块内容）。
#[derive(Debug, Clone, Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AiMessagePartDto {
    /// text / reasoning / attachment / tool_call / tool_result
    pub r#type: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub attachment_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tool_call_id: Option<String>,
    /// 工具调用 / 工具结果的结构化负载，**原样 JSON**（不是字符串）
    #[serde(skip_serializing_if = "Option::is_none")]
    pub json_payload: Option<Value>,
}

/// 一轮失败的原因，挂在**那条失败的助手消息**上。
///
/// 为什么放在消息里而不是另开一条接口：界面要把"为什么失败"和「重试」画在**同一个气泡里**
/// （用户 2026-11-18 的要求 —— 失败原因不能作为一条关不掉的横幅挂在输入框上方）。
/// 真源仍是 `ai_runs.error_code` / `error_message`，这里只是按 `assistant_message_id`
/// 挂回消息的只读视图，**不新增存储**。
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AiMessageFailureDto {
    /// 稳定错误码（与 `run.failed` 事件的 `code` 同一个值）
    #[serde(skip_serializing_if = "Option::is_none")]
    pub code: Option<String>,
    /// 人话原因（与 `run.failed` 事件的 `message` 同一个值）
    #[serde(skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
}

/// 一条消息（带它的有序块）。
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AiMessageDto {
    pub id: String,
    pub conversation_id: String,
    pub seq: i64,
    /// user / assistant / tool / system_note
    pub role: String,
    /// pending / streaming / complete / failed / cancelled
    pub status: String,
    pub text: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub provider_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub model_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub provider_response_id: Option<String>,
    /// token 用量（`usage_json` 列），原样 JSON 对象
    #[serde(skip_serializing_if = "Option::is_none")]
    pub usage: Option<Value>,
    /// 最近一个 Run 的累计节点统计（来自 `stats.updated` 事件）。
    ///
    /// 不新增数据库列：事件表本来就原样保存了每个节点的统计，
    /// 这里只在读消息时回填最新一份，供会话重新打开后恢复底栏数值。
    #[serde(skip_serializing_if = "Option::is_none")]
    pub stats: Option<Value>,
    /// 失败原因：**只有 `status = 'failed'` 且有对应 Run 时才出现**
    /// （由 [`list_messages`] 从 `ai_runs` 挂回来，`message_from_row` 里恒为 `None`）。
    #[serde(skip_serializing_if = "Option::is_none")]
    pub failure: Option<AiMessageFailureDto>,
    /// **一定是数组**：没有块就是 `[]`（前端按它渲染工具卡与思考段）
    pub parts: Vec<AiMessagePartDto>,
    /// `parts` 被精简时**真实**的块数（没精简就不出现这个键）。
    ///
    /// 打开会话时只给最后几条消息的完整正文，更早的旧回复只给"位置占位"
    /// （见 [`truncate_older_bodies`]）；界面靠这个数判断"这条的正文还没取全"，
    /// 用户点「展开全文」时走 [`list_body_parts`] 取回。
    #[serde(skip_serializing_if = "Option::is_none")]
    pub parts_total: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub created_at: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub updated_at: Option<String>,
}

/// `GET /api/ai/conversations?includeArchived=1|true`。
pub fn list(
    state: &AppState,
    include_archived: bool,
    limit: Option<i64>,
) -> Result<Vec<AiConversationDto>, ApiError> {
    let limit = limit.unwrap_or(200).clamp(1, 500);
    state.with(|conn| {
        let mut stmt = conn.prepare(
            "SELECT c.*, (SELECT COUNT(*) FROM ai_messages m WHERE m.conversation_id = c.id) AS message_count
               FROM ai_conversations c
              WHERE (?1 = 1 OR c.archived = 0)
              ORDER BY c.updated_at DESC
              LIMIT ?2",
        )?;
        let rows = stmt
            .query_map(rusqlite::params![if include_archived { 1 } else { 0 }, limit], conversation_from_row)?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(rows)
    })
}

/// `GET /api/ai/conversations/{id}`。
///
/// 不存在 → **400 `CONFIG_ERROR` + `detail:"会话不存在: xx"`**（`AiException`，
/// 与 Kotlin 的 `requireProvider` / `respondNotFound` 那套不一样：AI 领域一律走 `error` 稳定码）。
pub fn get(state: &AppState, id: &str) -> Result<AiConversationDto, ApiError> {
    let found = state.with(|conn| {
        let mut stmt = conn.prepare(
            "SELECT c.*, (SELECT COUNT(*) FROM ai_messages m WHERE m.conversation_id = c.id) AS message_count
               FROM ai_conversations c WHERE c.id = ?1",
        )?;
        let mut rows = stmt.query_map(rusqlite::params![id], conversation_from_row)?;
        match rows.next() {
            Some(row) => Ok(Some(row?)),
            None => Ok(None),
        }
    })?;
    found.ok_or_else(|| conversation_missing(id))
}

fn conversation_missing(id: &str) -> ApiError {
    ApiError::ai("CONFIG_ERROR", format!("会话不存在: {id}"))
}

/// 打开会话时**给全正文**的最后几条消息（数的是消息条数，不是块数）。
///
/// 20 多条消息的一段真实会话里，思考好几万字、工具结果两三万字：整段读出来
/// 近 1MB，其中绝大多数是用户翻到那一条之前根本不会展开的思考过程与工具输出
/// （2026-11-29 用户报"打开历史会话要卡数百毫秒"）。所以：
///   * 最后 [`BODY_TAIL_MESSAGES`] 条：`parts` 全给（正在看的就是它们）；
///   * 更早的助手消息：`text`（终稿正文）照给，`parts` 只留**位置**（类型与次序），
///     内容等用户点「展开全文」时再走 `GET /api/ai/messages/{id}/body-parts`。
///
/// 用户消息一条都不精简：它们的 `parts` 里是附件与卡片引用，界面一进来就要画。
pub const BODY_TAIL_MESSAGES: usize = 6;

/// 单块**负载 / 工具参数**超过这个字符数才算重（正文块不截，见 [`placeholder_part`]）。
pub const BODY_PART_KEEP_CHARS: usize = 400;

/// `GET /api/ai/messages/{id}/body-parts`：一条消息的**完整**有序块。
///
/// 与 [`list_messages`] 共用同一个 `part_from_row` —— 形状因此逐字一致，
/// 前端拿到的就是"未精简时本该给它的那一份"。
pub fn list_body_parts(
    state: &AppState,
    message_id: &str,
) -> Result<Vec<AiMessagePartDto>, ApiError> {
    let role: Option<String> = state.with(|conn| {
        Ok(conn
            .query_row(
                "SELECT role FROM ai_messages WHERE id = ?1",
                rusqlite::params![message_id],
                |row| row.get(0),
            )
            .optional()?)
    })?;
    let Some(role) = role else {
        return Err(ApiError::ai(
            "CONFIG_ERROR",
            format!("消息不存在: {message_id}"),
        ));
    };
    state.with(|conn| {
        let mut stmt = conn.prepare(
            "SELECT p.* FROM ai_message_parts p
              WHERE p.message_id = ?1
              ORDER BY p.ordinal",
        )?;
        let mut rows = stmt
            .query_map(rusqlite::params![message_id], part_from_row)?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        if role == "assistant" {
            for part in rows.iter_mut().filter(|part| part.r#type == "text") {
                if let Some(text) = part.text.as_mut() {
                    strip_legacy_plan_tail(text);
                }
            }
        }
        Ok(rows)
    })
}

/// 把**较早的**助手消息的块精简成"位置占位"，让打开会话的响应小下来。
///
/// 判据只有一条：`messages` 尾部 [`BODY_TAIL_MESSAGES`] 条给全，其余助手消息
/// 的 `parts` 换成一串占位，并带上真实的 `partsTotal`。占位保留**类型与次序**，
/// 所以界面按流顺序排版的结果与完整版一模一样 —— 思考段、工具卡的位置都不会错。
///
/// 每个块只保留**界面真用得上的那一小块**：
///   * `text` **原样全留**：正文是用户真正要读的内容，截成开头 + 省略号会让人以为
///     回复被压缩了（2026-12-15 用户报："原本那轮回复有很长一段，过一段时间就变成
///     省略号截断"）。`message.text` 也照旧全给；
///   * `step` / `mention` / `attachment` 原样留下（都很短）；
///   * `tool_call`：`jsonPayload` 换成 `{name, truncated: true}` —— 工具卡上要的是
///     名字，参数（常常是一整份提示词 + 工作流覆盖项，几 KB）等展开时再取；
///   * `tool_result`：`jsonPayload` 换成 `{name, ok, mediaIds, nsfwMediaIds,
///     capturedPromptId, truncated: true}` —— 产物入口卡靠的是**这几个键**，丢了就等于
///     "旧回复里的图没了入口"；其余原文同样等展开时再取；
///   * `reasoning` / `tool_result` 的正文（几万字）一律置空。
///
/// ⚠ **用户消息与尾部那几条一个字节都不动**，而且 **`message.text` 永远给全**：
/// 正文块也永远给全 —— 所以"不展开也读得懂这段对话"这件事不依赖任何一次额外请求，
/// 也不会在滚动时看到被截成省略号的回复。
pub fn truncate_older_bodies(messages: &mut [AiMessageDto]) {
    let keep_from = messages.len().saturating_sub(BODY_TAIL_MESSAGES);
    for message in messages.iter_mut().take(keep_from) {
        if message.role == "user" || message.parts.is_empty() {
            continue;
        }
        let total = message.parts.len();
        // 没有任何"重块"就不精简：占位反而比真内容更绕，而且这个会话本来就不重。
        let heavy = message.parts.iter().any(is_heavy_part);
        if !heavy {
            continue;
        }
        message.parts = message.parts.iter().map(placeholder_part).collect();
        message.parts_total = Some(total as i64);
    }
}

/// 这一块值不值得精简：负载本身就很大，或者类型注定很重（思考 / 工具输出）。
///
/// 正文块不算在内：它在 [`placeholder_part`] 里**原样保留**，不参与精简。
fn is_heavy_part(part: &AiMessagePartDto) -> bool {
    let payload_heavy = part
        .json_payload
        .as_ref()
        .is_some_and(|v| v.to_string().chars().count() > BODY_PART_KEEP_CHARS);
    payload_heavy || part.r#type == "reasoning" || part.r#type == "tool_result"
}

/// 一个块的"位置占位"（保留排版与卡片需要的东西，丢掉大段正文）。
fn placeholder_part(part: &AiMessagePartDto) -> AiMessagePartDto {
    let payload = match part.r#type.as_str() {
        // 工具卡：界面要名字；参数等展开时再取
        "tool_call" => Some(serde_json::json!({
            "name": tool_call_name(part),
            "truncated": true,
        })),
        // 工具结果：产物入口卡要 mediaIds / capturedPromptId / nsfwMediaIds
        "tool_result" => {
            let source = part.json_payload.as_ref().and_then(|v| v.as_object());
            let mut map = serde_json::Map::new();
            if let Some(src) = source {
                map.insert("name".into(), src.get("name").cloned().unwrap_or(Value::Null));
                if let Some(ok) = src.get("ok") {
                    map.insert("ok".into(), ok.clone());
                }
                for key in [
                    "mediaIds",
                    "nsfwMediaIds",
                    "runKey",
                    "status",
                    "pendingArtifacts",
                ] {
                    if let Some(v) = src.get(key) {
                        map.insert(key.into(), v.clone());
                    }
                }
                if let Some(id) = src.get("capturedPromptId") {
                    map.insert("capturedPromptId".into(), id.clone());
                }
            }
            map.insert("truncated".into(), Value::Bool(true));
            Some(Value::Object(map))
        }
        _ => part.json_payload.clone(),
    };
    let text = match part.r#type.as_str() {
        // 思考 / 工具输出原文：几万字，展开时再取
        "reasoning" | "tool_result" => None,
        // 正文：原样全留 —— 用户要读的就是它，不能截成"开头 + 省略号"
        "text" => part.text.clone(),
        // 环节 / 卡片引用：原样留下（都很短）
        _ => part.text.clone(),
    };
    AiMessagePartDto {
        r#type: part.r#type.clone(),
        text,
        attachment_id: part.attachment_id.clone(),
        tool_call_id: part.tool_call_id.clone(),
        json_payload: payload,
    }
}

/// `tool_call` / `tool_result` 块上的工具名（没有就空串）。
///
/// `tool_result` 在手机 harness 的"多工具轮次"里是**数组**（`[{id,name}, …]`），
/// 这里同样认：取第一个带 `name` 的。
fn tool_call_name(part: &AiMessagePartDto) -> String {
    match part.json_payload.as_ref() {
        Some(Value::Object(map)) => map
            .get("name")
            .and_then(|v| v.as_str())
            .unwrap_or_default()
            .to_string(),
        Some(Value::Array(items)) => items
            .iter()
            .find_map(|v| v.get("name").and_then(|n| n.as_str()))
            .unwrap_or_default()
            .to_string(),
        _ => String::new(),
    }
}

/// `GET /api/ai/conversations/{id}/messages` —— **只给界面用**。
///
/// 较早的助手消息会被 [`truncate_older_bodies`] 换成"位置占位"（省一次几 MB 的响应与
/// 界面卡顿）。⚠ **模型装配不许走这一条**：占位会清空工具结果、砍掉工具参数与正文，
/// 模型会因此"忘了自己上一轮查到了什么"，而且**不报任何错**（2026-12-08 修，
/// 见 `docs/agent-three-layer-model.md` §2.3）。拼历史用 [`list_messages_for_run`]。
///
/// ⚠ 先确认会话存在（Kotlin 的 `AiConversationRepo.get(id) ?: throw`）：
/// 对着一个不存在的会话回 `[]` 会让界面显示"这条会话是空的"，而不是"它没了"。
pub fn list_messages_for_ui(
    state: &AppState,
    conversation_id: &str,
) -> Result<Vec<AiMessageDto>, ApiError> {
    let mut messages = list_messages_full(state, conversation_id)?;
    truncate_older_bodies(&mut messages);
    Ok(messages)
}

/// 执行器拼历史用的入口：**完整正文，一个字节都不精简**。
///
/// 与 [`list_messages_for_ui`] 是两个入口，刻意不共用一个 `bool` 参数 ——
/// 名字必须让调用点自己说清"这次是给谁看的"。
pub fn list_messages_for_run(
    state: &AppState,
    conversation_id: &str,
) -> Result<Vec<AiMessageDto>, ApiError> {
    list_messages_full(state, conversation_id)
}

/// [`list_messages_for_ui`] 的**不精简**实现（执行器拼历史、写侧读回都要完整正文）。
pub(crate) fn list_messages_full(
    state: &AppState,
    conversation_id: &str,
) -> Result<Vec<AiMessageDto>, ApiError> {
    // 存在性检查与取消息用**同一条连接**（AppState 只有一条）：分两次 `with` 也可以，
    // 但这里刻意合成一次 —— 少一次加锁，语义也更清楚（这一段是一次读快照）。
    state
        .with(|conn| {
            let exists: i64 = conn.query_row(
                "SELECT COUNT(*) FROM ai_conversations WHERE id = ?1",
                rusqlite::params![conversation_id],
                |row| row.get(0),
            )?;
            if exists == 0 {
                return Ok(None);
            }

            let mut stmt = conn.prepare(
                "SELECT * FROM ai_messages WHERE conversation_id = ?1 ORDER BY seq, created_at",
            )?;
            let mut messages = stmt
                .query_map(rusqlite::params![conversation_id], message_from_row)?
                .collect::<rusqlite::Result<Vec<_>>>()?;

            // 有序块：按 (message_id, ordinal) 取出来，再按 message_id 归拢 ——
            // Kotlin 就是这么做的，所以**每条消息内部的块是 ordinal 升序**
            let mut stmt = conn.prepare(
                "SELECT p.* FROM ai_message_parts p
               JOIN ai_messages m ON m.id = p.message_id
              WHERE m.conversation_id = ?1
              ORDER BY p.message_id, p.ordinal",
            )?;
            let mut rows = stmt.query(rusqlite::params![conversation_id])?;
            let mut parts: std::collections::HashMap<String, Vec<AiMessagePartDto>> =
                std::collections::HashMap::new();
            while let Some(row) = rows.next()? {
                let message_id: String = row.get("message_id")?;
                parts
                    .entry(message_id)
                    .or_default()
                    .push(part_from_row(row)?);
            }
            for message in messages.iter_mut() {
                message.parts = parts.remove(&message.id).unwrap_or_default();
                // 旧版本收尾时拼进助手正文的计划脚注：老消息已经落库，读出来时清掉
                // （2026-12-23）。否则它既会继续显示给用户，也会被当成模型上一轮的话回放。
                if message.role == "assistant" {
                    strip_legacy_plan_tail(&mut message.text);
                    for part in message
                        .parts
                        .iter_mut()
                        .filter(|part| part.r#type == "text")
                    {
                        if let Some(text) = part.text.as_mut() {
                            strip_legacy_plan_tail(text);
                        }
                    }
                }
            }

            // 失败原因：**挂回那条失败的助手消息**（否则界面只能写一句"生成失败"，
            // 真正的原因得去输入框上方那条关不掉的横幅里找）。
            // 同一个 assistant_message_id 可能对应多次尝试（重试复用空壳），
            // 按时间升序覆盖 → 最后一次尝试的原因留下。
            let mut stmt = conn.prepare(
                "SELECT r.assistant_message_id, r.error_code, r.error_message
                   FROM ai_runs r
                   JOIN ai_messages m ON m.id = r.assistant_message_id
                  WHERE m.conversation_id = ?1 AND r.status = 'failed'
                  ORDER BY r.created_at, r.id",
            )?;
            let mut rows = stmt.query(rusqlite::params![conversation_id])?;
            while let Some(row) = rows.next()? {
                let message_id: Option<String> = row.get("assistant_message_id")?;
                let Some(message_id) = message_id.filter(|id| !id.is_empty()) else {
                    continue;
                };
                let failure = AiMessageFailureDto {
                    code: row.get("error_code")?,
                    message: row.get("error_message")?,
                };
                // 只挂在"确实处于 failed"的那条上：取消 / 后来重试成功的气泡不背这条原因
                if let Some(message) = messages
                    .iter_mut()
                    .find(|m| m.id == message_id && m.status == "failed")
                {
                    message.failure = Some(failure);
                }
            }

            // 每个助手消息挂回最近一次 Run 最新的 `stats.updated`。同一消息被重试复用时，
            // 后创建的 Run 覆盖前一次，保证读到的就是当前这条消息的统计。
            let mut stmt = conn.prepare(
                "SELECT r.assistant_message_id,
                        (SELECT payload_json FROM ai_run_events e
                          WHERE e.run_id = r.id AND e.event_type = 'stats.updated'
                          ORDER BY e.seq DESC LIMIT 1) AS stats_json
                   FROM ai_runs r
                   JOIN ai_messages m ON m.id = r.assistant_message_id
                  WHERE m.conversation_id = ?1 AND r.assistant_message_id IS NOT NULL
                  ORDER BY r.created_at, r.id",
            )?;
            let mut rows = stmt.query(rusqlite::params![conversation_id])?;
            while let Some(row) = rows.next()? {
                let message_id: Option<String> = row.get("assistant_message_id")?;
                let Some(message_id) = message_id.filter(|id| !id.is_empty()) else {
                    continue;
                };
                let stats_json: Option<String> = row.get("stats_json")?;
                let Some(stats) = parse_json_object(stats_json.as_deref()) else {
                    continue;
                };
                if let Some(message) = messages.iter_mut().find(|m| m.id == message_id) {
                    message.stats = Some(stats);
                }
            }
            Ok(Some(messages))
        })?
        .ok_or_else(|| conversation_missing(conversation_id))
}

/// 一行 `ai_conversations`（可带 `message_count` 子查询列）→ DTO。
pub fn conversation_from_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<AiConversationDto> {
    // `message_count` 只在列表 / 详情那两条 SQL 里出现；用 `get` 失败就当 0
    // （Kotlin 那边是 `runCatching { getInt("message_count") }.getOrDefault(0)`）
    let message_count: i64 = row.get("message_count").unwrap_or(0);
    Ok(AiConversationDto {
        id: row.get("id")?,
        title: row
            .get::<_, Option<String>>("title")?
            .unwrap_or_else(|| "新对话".to_string()),
        provider_id: row.get("provider_id")?,
        model_id: row.get("model_id")?,
        system_prompt_version: row
            .get::<_, Option<String>>("system_prompt_version")?
            .unwrap_or_else(|| "v1".to_string()),
        archived: row.get::<_, Option<i64>>("archived")?.unwrap_or(0) != 0,
        message_count,
        created_at: iso_time(row.get::<_, Option<String>>("created_at")?.as_deref()),
        updated_at: iso_time(row.get::<_, Option<String>>("updated_at")?.as_deref()),
    })
}

/// 一行 `ai_messages` → DTO（`parts` 由调用方补上）。
pub fn message_from_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<AiMessageDto> {
    Ok(AiMessageDto {
        id: row.get("id")?,
        conversation_id: row.get("conversation_id")?,
        seq: row.get::<_, Option<i64>>("seq")?.unwrap_or(0),
        role: row.get::<_, Option<String>>("role")?.unwrap_or_default(),
        status: row
            .get::<_, Option<String>>("status")?
            .unwrap_or_else(|| "complete".to_string()),
        text: row.get::<_, Option<String>>("text")?.unwrap_or_default(),
        provider_id: row.get("provider_id")?,
        model_id: row.get("model_id")?,
        provider_response_id: row.get("provider_response_id")?,
        usage: parse_json_object(row.get::<_, Option<String>>("usage_json")?.as_deref()),
        stats: None,
        // 失败原因不在消息表里（在 `ai_runs`）：由 `list_messages` 统一挂回来
        failure: None,
        parts: Vec::new(),
        // 只有 `truncate_older_bodies` 会把它填上（其余路径给的一律是完整正文）
        parts_total: None,
        created_at: iso_time(row.get::<_, Option<String>>("created_at")?.as_deref()),
        updated_at: iso_time(row.get::<_, Option<String>>("updated_at")?.as_deref()),
    })
}

/// 一行 `ai_message_parts` → DTO。
pub fn part_from_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<AiMessagePartDto> {
    Ok(AiMessagePartDto {
        r#type: row.get::<_, Option<String>>("type")?.unwrap_or_default(),
        text: row.get("text")?,
        attachment_id: row.get("attachment_id")?,
        tool_call_id: row.get("tool_call_id")?,
        json_payload: parse_json_any(row.get::<_, Option<String>>("json_payload")?.as_deref()),
    })
}

/// 旧版本收尾时会把 `（会话状态里的计划：…）` 拼进助手正文（2026-12-23 移除）。
///
/// 老消息已经落库，读出来时只去掉**最后一段**宿主脚注：不能按第一次出现的位置删 ——
/// 真库里有模型自己在正文里引用过类似句子的消息。只处理助手正文的 text 块，
/// 用户输入与工具结果一个字都不动。
fn strip_legacy_plan_tail(text: &mut String) {
    const MARKER: &str = "\n\n（会话状态里的计划：计划";
    let Some(start) = text.rfind(MARKER) else {
        return;
    };
    let tail = &text[start..];
    if tail.trim_end().ends_with('）') {
        text.truncate(start);
    }
}

// ---------------------------------------------------------------------------
//  写侧（P4 第 24 步）
// ---------------------------------------------------------------------------

/// 允许的角色 / 状态 —— **与 Kotlin `AiConversationRepo.ROLES / STATUSES` 同一个集合**。
///
/// 少一个值 = 一次合法的追加被判 400（比如手机上 `system_note` 用不了）；
/// 多一个值 = 库里出现界面渲染不出来的行。两边的集合必须逐字一致。
pub const ROLES: [&str; 4] = ["user", "assistant", "tool", "system_note"];
pub const STATUSES: [&str; 5] = ["pending", "streaming", "complete", "failed", "cancelled"];

/// `POST /api/ai/conversations` 的入参（`AiConversationCreate`）。
#[derive(Debug, Default, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ConversationCreate {
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default)]
    pub provider_id: Option<String>,
    #[serde(default)]
    pub model_id: Option<String>,
}

/// `PATCH /api/ai/conversations/{id}` 的入参（`AiConversationPatch`）。
///
/// ⚠ **`null` 与"没给这个键"同义 = 不改**（Kotlin 是 `req.x ?: current.x`）。
/// 清空 providerId 当前不可行 —— 不属于该端点的能力，不要在此"一并支持"。
#[derive(Debug, Default, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ConversationPatch {
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default)]
    pub provider_id: Option<String>,
    #[serde(default)]
    pub model_id: Option<String>,
    #[serde(default)]
    pub archived: Option<bool>,
}

/// `POST /api/ai/conversations/{id}/messages` 的入参（`AiMessageAppend`）。
#[derive(Debug, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MessageAppend {
    pub role: String,
    #[serde(default)]
    pub text: String,
    #[serde(default = "default_status")]
    pub status: String,
    #[serde(default)]
    pub provider_id: Option<String>,
    #[serde(default)]
    pub model_id: Option<String>,
    /// 调用方指定的消息 id（界面按它认自己插的那条气泡）；不给就自己生成一个。
    #[serde(default)]
    pub id: Option<String>,
    #[serde(default)]
    pub parts: Vec<AiMessagePartDto>,
}

fn default_status() -> String {
    "complete".to_string()
}

/// 标准 UUID v4（小写带横线，与 Kotlin `UUID.randomUUID()` 同形）。
///
/// 用 `auth` 里那份系统 CSPRNG（随机数只留一处实现）：主键撞车在这里是**静默**
/// 的数据覆盖（`INSERT` 会撞主键、`ON CONFLICT` 会就地改写别人的消息），
/// 所以宁可复用一条已经被单测盯住的取随机数路径。
/// ⚠ **不要在这个文件之外再写第二份**：`runs.rs` 也用它（Run 的主键与消息主键同一档风险）。
pub fn uuid_v4() -> Result<String, ApiError> {
    let mut bytes = crate::mobile::auth::random_bytes(16)?;
    bytes[6] = (bytes[6] & 0x0f) | 0x40; // version 4
    bytes[8] = (bytes[8] & 0x3f) | 0x80; // variant 10xx
    let hex: String = bytes.iter().map(|b| format!("{b:02x}")).collect();
    Ok(format!(
        "{}-{}-{}-{}-{}",
        &hex[0..8],
        &hex[8..12],
        &hex[12..16],
        &hex[16..20],
        &hex[20..32]
    ))
}

/// `POST /api/ai/conversations` → **201** + 新会话。
///
/// 标题：trim 后为空就用 `"新对话"`（Kotlin 的 `?:`），并截到 255 字符
/// （那一列在 MySQL 时代是 `VARCHAR(255)`，SQLite 不拦，界面也不拦）。
pub fn create(state: &AppState, req: &ConversationCreate) -> Result<AiConversationDto, ApiError> {
    let id = uuid_v4()?;
    let title = req
        .title
        .as_deref()
        .map(str::trim)
        .filter(|t| !t.is_empty())
        .unwrap_or("新对话")
        .chars()
        .take(255)
        .collect::<String>();

    state.write(|tx| {
        tx.execute(
            "INSERT INTO ai_conversations (id, title, provider_id, model_id) VALUES (?1, ?2, ?3, ?4)",
            rusqlite::params![id, title, req.provider_id, req.model_id],
        )?;
        Ok(())
    })?;
    get(state, &id)
}

/// `PATCH /api/ai/conversations/{id}`。
pub fn patch(
    state: &AppState,
    id: &str,
    req: &ConversationPatch,
) -> Result<AiConversationDto, ApiError> {
    let current = get(state, id)?;
    // 空标题 = 不改（不是"改成空"）：Kotlin 是 `?.takeIf { it.isNotEmpty() } ?: current.title`
    let title = req
        .title
        .as_deref()
        .map(str::trim)
        .filter(|t| !t.is_empty())
        .map(|t| t.chars().take(255).collect::<String>())
        .unwrap_or(current.title);
    let provider_id = req.provider_id.clone().or(current.provider_id);
    let model_id = req.model_id.clone().or(current.model_id);
    let archived = req.archived.unwrap_or(current.archived);

    state.write(|tx| {
        tx.execute(
            "UPDATE ai_conversations
                SET title = ?1, provider_id = ?2, model_id = ?3, archived = ?4
              WHERE id = ?5",
            rusqlite::params![
                title,
                provider_id,
                model_id,
                if archived { 1 } else { 0 },
                id
            ],
        )?;
        Ok(())
    })?;
    get(state, id)
}

/// `DELETE /api/ai/conversations/{id}` —— 消息与有序块由**外键级联**清理（AIH-018）。
///
/// ⚠ 级联真的生效靠的是 R1（每条连接都 `PRAGMA foreign_keys=ON`）：
/// 漏了那条 PRAGMA，这里会**静默留下孤儿消息**，而且删除本身"成功"。
pub fn delete(state: &AppState, id: &str) -> Result<bool, ApiError> {
    let removed = state.write(|tx| {
        let n = tx.execute(
            "DELETE FROM ai_conversations WHERE id = ?1",
            rusqlite::params![id],
        )?;
        Ok(n > 0)
    })?;
    if !removed {
        return Err(conversation_missing(id));
    }
    Ok(true)
}

/// `POST /api/ai/conversations/{id}/messages` → **201** + 落库后的那条消息（带块）。
///
/// # 三条纪律
///
/// ① **校验在事务之前**：角色 / 状态非法与"会话不存在"都是 `AiException` 那一档
///    （`error` = 稳定码 + `detail` = 人话），而 `AppState::write` 的错误通道只认
///    `WriteError`（普通错误 = 人话）。Kotlin 也是这个顺序（`get()` → `Db.tx {}`）。
/// ② **`seq` 由服务端分配**（`COALESCE(MAX(seq),0)+1`）：调用方自己算的话，
///    两台设备同时追加就会拿到同一个序号，而消息顺序是"恢复顺序稳定"的唯一依据。
/// ③ **消息与其有序块同一个事务**：分开写就会出现"有消息没片段"的半截状态，
///    界面上表现为一条空回复（正是 R6 要防的那种"已经说出去的话丢了"）。
pub fn append_message(
    state: &AppState,
    conversation_id: &str,
    req: &MessageAppend,
) -> Result<AiMessageDto, ApiError> {
    if !ROLES.contains(&req.role.as_str()) {
        return Err(ApiError::ai(
            "CONFIG_ERROR",
            format!("非法角色: {}", req.role),
        ));
    }
    if !STATUSES.contains(&req.status.as_str()) {
        return Err(ApiError::ai(
            "CONFIG_ERROR",
            format!("非法状态: {}", req.status),
        ));
    }
    // 存在性检查（不存在 → `CONFIG_ERROR`，与 Kotlin 同）
    get(state, conversation_id)?;

    let id = match req.id.as_deref().map(str::trim).filter(|v| !v.is_empty()) {
        Some(given) => given.to_string(),
        None => uuid_v4()?,
    };
    let id_for_tx = id.clone();
    let conversation = conversation_id.to_string();
    let role = req.role.clone();
    let status = req.status.clone();
    let text = req.text.clone();
    let provider_id = req.provider_id.clone();
    let model_id = req.model_id.clone();
    // 一块有序内容：`(type, text, attachment_id, tool_call_id, json_payload)`
    type PartRow = (
        String,
        Option<String>,
        Option<String>,
        Option<String>,
        Option<String>,
    );
    let parts: Vec<PartRow> = req
        .parts
        .iter()
        .map(|p| {
            (
                p.r#type.clone(),
                p.text.clone(),
                p.attachment_id.clone(),
                p.tool_call_id.clone(),
                p.json_payload.as_ref().map(|v| v.to_string()),
            )
        })
        .collect();

    state.write(move |tx| {
        let seq: i64 = tx.query_row(
            "SELECT COALESCE(MAX(seq), 0) + 1 FROM ai_messages WHERE conversation_id = ?1",
            rusqlite::params![conversation],
            |row| row.get(0),
        )?;
        tx.execute(
            "INSERT INTO ai_messages
               (id, conversation_id, seq, role, status, text, provider_id, model_id)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
            rusqlite::params![id_for_tx, conversation, seq, role, status, text, provider_id, model_id],
        )?;
        for (ordinal, part) in parts.iter().enumerate() {
            tx.execute(
                "INSERT INTO ai_message_parts
                   (message_id, ordinal, type, text, attachment_id, tool_call_id, json_payload)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
                rusqlite::params![id_for_tx, ordinal as i64, part.0, part.1, part.2, part.3, part.4],
            )?;
        }
        // 会话列表按 updated_at 排序：发一条消息必须把它顶上去，否则这次对话会沉底
        tx.execute(
            "UPDATE ai_conversations SET updated_at = strftime('%Y-%m-%dT%H:%M:%fZ','now') WHERE id = ?1",
            rusqlite::params![conversation],
        )?;
        Ok(())
    })?;

    // 读回**落库后的那一行**（而不是把入参拼回去）：seq / 时间戳 / 块顺序都以库为准。
    // ⚠ 必须走**不精简**的那份：`list_messages` 会给较早的消息只留下占位块，
    // 而这里新追加的那条正是调用方要拿回去显示 / 继续用的完整消息。
    list_messages_full(state, conversation_id)?
        .into_iter()
        .find(|m| m.id == id)
        .ok_or_else(|| ApiError::internal(format!("消息写入后读不到: {id}")))
}

/// 坏 JSON **不能让整个接口 500**（Kotlin 那边是 `runCatching { … }.getOrNull()`）：
/// 一条脏的 `json_payload` 只会让那张工具卡少一块内容，不该连累整段历史。
fn parse_json_any(raw: Option<&str>) -> Option<Value> {
    let text = raw?.trim();
    if text.is_empty() {
        return None;
    }
    serde_json::from_str(text).ok()
}

/// `usage_json` 那一列：形状上是个对象，但坏数据同样按"没有"处理。
fn parse_json_object(raw: Option<&str>) -> Option<Value> {
    match parse_json_any(raw) {
        Some(Value::Object(map)) => Some(Value::Object(map)),
        _ => None,
    }
}

#[cfg(test)]
mod tests;
