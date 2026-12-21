//! Run 的生命周期端点（P4 第 28 步）：**创建 / 查询 / 取消 / 事件流（SSE）**。
//!
//! # 这一批解决什么
//!
//! 在此之前，指向 Rust 后端时 AI 工作台的「发送」按钮**什么都不做**（路由不存在 → 404）。
//! 现在这四条端点都在了，界面拿到的东西与 Kotlin 完全一致：
//!
//! | 端点 | 语义 |
//! | --- | --- |
//! | `POST /api/ai/conversations/{id}/runs` | 校验 → 落请求消息 + 助手占位 → 建 Run → **202** |
//! | `GET /api/ai/runs/{id}` | 这一次 Run 的状态（刷新页面后也能看到它是不是还在跑） |
//! | `GET /api/ai/runs/{id}/events?after=N` | **SSE**：事件流，`after` 断线续传 |
//! | `POST /api/ai/runs/{id}/cancel` | 取消（`{cancelled, status}`） |
//!
//! # 事件流为什么**从库里拉**（而不是内存订阅通道）
//!
//! Kotlin 用内存订阅通道，那有一条缝：内存环形缓冲只留最近 2000 条，
//! `after` 比它更老时**取不到**那段历史。而库里那份是批量的、可能还没 flush。
//! 本实现让 SSE 直接按 `?after=` 从 `ai_run_events` 拉，于是：
//! 顺序 / 去重 / 续传 / 重启回放**全都由 `(run_id, seq)` 主键保证**，
//! 一句"从内存订阅"都不需要写 —— 这是"库是唯一真源"的直接好处。
//!
//! 两条副作用要认下来：
//! * 延迟 = 轮询间隔（[`POLL_INTERVAL_MS`]，120ms）—— 对逐字流式完全够用；
//! * 空闲时每 [`HEARTBEAT_SECONDS`] 秒发一条 `heartbeat`（与 Kotlin 的 15s 一致），
//!   否则中间的代理/防火墙会以为连接死了。
//!
//! # 一次 Run 的收尾**必须**两条腿都齐
//!
//! ① `runs::finish` 落终态；② `bus.close`（**flush 掉最后那不足一批的事件**）。
//! 漏了 ②，最后那条 `run.completed` 就补不回来 —— 那正是 R6 的反面。

use std::convert::Infallible;
use std::collections::HashMap;
use std::time::Duration;

use axum::body::{Body, Bytes};
use axum::response::Response;
use futures_util::Stream;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

use crate::ai::events::{event_type, RunEventBus, TERMINAL_EVENTS};
use crate::ai::runs::{self, NewRun};
use crate::provider::upstream::TokenUsage;
use crate::web::routes::{ApiError, AppState};

/// SSE 轮询间隔（毫秒）。120ms ≈ 每秒 8 次读一条 `seq > cursor` 的索引查询 ——
/// 对 SQLite WAL 是白菜价，而界面上看起来就是"逐字在流"。
pub const POLL_INTERVAL_MS: u64 = 120;

/// 空闲多久发一条 `heartbeat`（与 Kotlin `respondTextWriter` 里的 15s 一致）。
pub const HEARTBEAT_SECONDS: u64 = 15;

/// 一次 Run 的总时限（小时）：到点还没收尾就按失败收（避免僵死 Run 永久占着界面）。
///
/// Kotlin 那边没有这一条 —— 这里加它是因为 Rust 侧的执行器是**进程内**的，
/// 一个卡住的上游连接不会有人来打断它。**不是**与 Kotlin 的行为差异：
/// 超过该时长的 Run 在两端的判定均为"页面已关闭"。
pub const RUN_TIMEOUT_HOURS: i64 = 2;

/// `POST /api/ai/conversations/{id}/runs` 的入参（`AiRunStartRequest`）。
#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RunStartRequest {
    pub text: String,
    pub provider_id: String,
    pub model_id: String,
    /// off / low / medium / high / max；**缺省字段 = off**（AIH-056）
    #[serde(default)]
    pub reasoning_effort: Option<String>,
    #[serde(default)]
    pub attachment_ids: Vec<String>,
    #[serde(default)]
    pub retry_of_run_id: Option<String>,
    /// 界面**显示的**那条正文（卡片块已剥离）。缺省 = `text`（旧客户端）。
    #[serde(default)]
    pub display_text: Option<String>,
    /// `@` 卡片与 `/技能` 的结构化快照；界面用它画小卡片，模型用 `modelText` / 技能正文。
    #[serde(default)]
    pub mentions: Vec<RunMention>,
    /// 界面对默认 Skill 组合的**本轮勾选**（组合名 → 已勾上的名字）。
    ///
    /// 只存这一次 Run 的有效期，不落库成全局偏好：没带某组时用出厂默认；
    /// 必载项仍由宿主按出厂定义无条件补入，客户端改不掉。
    #[serde(default)]
    pub skill_bundles: HashMap<String, Vec<String>>,
}

/// 一条 `@` 卡片 / `/技能` 引用。
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RunMention {
    /// character_card / style_card / regular_preset / skill
    pub kind: String,
    pub name: String,
    /// 卡片正文块（给模型看的原文）；skill 不需要，后端现读磁盘
    #[serde(default)]
    pub model_text: Option<String>,
    /// 发送那一刻的卡片快照（界面弹窗用）
    #[serde(default)]
    pub snapshot: Option<Value>,
}

const MAX_MENTIONS: usize = 32;
const MAX_MENTION_TEXT: usize = 64 * 1024;
const MAX_MENTION_SNAPSHOT: usize = 128 * 1024;

/// `POST .../runs` 的响应（202）。
#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RunStartResponse {
    pub run_id: String,
    pub assistant_message_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub user_message_id: Option<String>,
}

/// `POST /api/ai/runs/{id}/cancel` 的响应。
#[derive(Debug, Serialize)]
pub struct CancelResult {
    pub cancelled: bool,
    pub status: String,
}

/// 模型目录里与"起一次 Run"相关的几列（`ai_models`）。
///
/// `Clone`：执行器把它搬进后台任务（`spawn` 不能在请求的生命周期里借东西）。
#[derive(Debug, Clone)]
pub struct ModelRow {
    pub id: String,
    pub display_name: String,
    pub api: String,
    pub base_url: String,
    pub credential_ref: Option<String>,
    pub endpoint_trust: String,
    pub tools: bool,
    pub reasoning: bool,
    pub thinking_efforts: std::collections::BTreeMap<String, String>,
    pub thinking_format: Option<String>,
    pub max_output_tokens: Option<i64>,
    /// `ai_models.context_window`（上下文预算用它；**没声明就按默认下限**
    /// [`crate::ai::context::DEFAULT_CONTEXT_WINDOW`] 算，不再全量发送）。
    pub context_window: Option<i64>,
    /// `ai_models.input_modalities`（附件那一层要判"这个模型吃不吃图"）
    pub input_modalities: Vec<String>,
    /// Provider 级的额外请求头与查询参数（每一次上游请求都要带）。
    pub extras: crate::provider::request_extras::RequestExtras,
}

/// 这条助手消息有没有**有序块**（Kotlin `AiConversationRepo.hasParts()`）。
///
/// 重试判"空壳"时必须问它：一次失败的回复里，内容可能只在块里（工具卡 / 半段正文），
/// 只看 `text` 就会把有内容的回复当空壳清掉。
fn assistant_has_parts(state: &AppState, message_id: &str) -> Result<bool, ApiError> {
    state.with(|conn| {
        let count: i64 = conn.query_row(
            "SELECT COUNT(*) FROM ai_message_parts WHERE message_id = ?1",
            rusqlite::params![message_id],
            |row| row.get(0),
        )?;
        Ok(count > 0)
    })
}

/// 读 provider（不存在 → 400 `CONFIG_ERROR`，与 Kotlin `requireProvider` 同一个信封）。
pub fn provider(state: &AppState, id: &str) -> Result<ModelRow, ApiError> {
    let row = state.with(|conn| {
        let mut stmt = conn.prepare(
            "SELECT id, display_name, api, base_url, credential_ref, endpoint_trust, enabled,
                    headers_json, compat_json
               FROM ai_providers WHERE id = ?1",
        )?;
        let mut rows = stmt.query_map(rusqlite::params![id], |row| {
            Ok((
                row.get::<_, String>("id")?,
                row.get::<_, String>("display_name")?,
                row.get::<_, String>("api")?,
                row.get::<_, String>("base_url")?,
                row.get::<_, Option<String>>("credential_ref")?,
                row.get::<_, String>("endpoint_trust")?,
                row.get::<_, Option<i64>>("enabled")?.unwrap_or(0) != 0,
                crate::provider::request_extras::RequestExtras::from_columns(
                    row.get::<_, Option<String>>("headers_json")?.as_deref(),
                    row.get::<_, Option<String>>("compat_json")?.as_deref(),
                ),
            ))
        })?;
        match rows.next() {
            Some(row) => Ok(Some(row?)),
            None => Ok(None),
        }
    })?;
    let Some((id, display_name, api, base_url, credential_ref, endpoint_trust, enabled, extras)) =
        row
    else {
        return Err(ApiError::ai(
            "CONFIG_ERROR",
            format!("Provider 不存在: {id}"),
        ));
    };
    if !enabled {
        return Err(ApiError::ai("CONFIG_ERROR", "该 Provider 已被停用"));
    }
    Ok(ModelRow {
        id,
        display_name,
        api,
        base_url,
        credential_ref,
        endpoint_trust,
        // provider 上没有这几个字段：它们属于模型，由 `model()` 覆盖
        tools: false,
        reasoning: false,
        thinking_efforts: Default::default(),
        thinking_format: None,
        max_output_tokens: None,
        context_window: None,
        input_modalities: Vec::new(),
        // 额外请求参数属于 Provider（模型那一层不覆盖它）
        extras,
    })
}

/// 读某个 provider 下的模型（不存在 → 400 `UNKNOWN_MODEL`）。
pub fn model(state: &AppState, provider_id: &str, model_id: &str) -> Result<ModelRow, ApiError> {
    let mut row = provider(state, provider_id)?;
    let found = state.with(|conn| {
        let mut stmt =
            conn.prepare("SELECT * FROM ai_models WHERE provider_id = ?1 AND model_id = ?2")?;
        let mut rows = stmt.query_map(rusqlite::params![provider_id, model_id], |row| {
            Ok((
                row.get::<_, Option<i64>>("tools")?.unwrap_or(0) != 0,
                row.get::<_, Option<i64>>("reasoning")?.unwrap_or(0) != 0,
                crate::ai::ai::thinking_efforts_of(row)?,
                row.get::<_, Option<String>>("thinking_format")?,
                row.get::<_, Option<i64>>("max_output_tokens")?,
                row.get::<_, Option<i64>>("context_window")?,
                row.get::<_, Option<i64>>("enabled")?.unwrap_or(0) != 0,
                crate::ai::ai::model_input_modalities_of(row)?,
            ))
        })?;
        match rows.next() {
            Some(row) => Ok(Some(row?)),
            None => Ok(None),
        }
    })?;
    let Some((tools, reasoning, efforts, format, max_out, context_window, enabled, modalities)) =
        found
    else {
        return Err(ApiError::ai(
            "UNKNOWN_MODEL",
            format!("模型不在目录中: {model_id}"),
        ));
    };
    if !enabled {
        return Err(ApiError::ai("CONFIG_ERROR", "该模型已被停用"));
    }
    row.id = model_id.to_string();
    row.tools = tools;
    row.reasoning = reasoning;
    row.thinking_efforts = efforts;
    row.thinking_format = format.filter(|s| !s.trim().is_empty());
    row.max_output_tokens = max_out;
    row.context_window = context_window;
    row.input_modalities = modalities;
    Ok(row)
}

/// 思考强度（AIH-056）：**模型是唯一真源**。
///
/// * 没传 / `off` → `Ok(None)`（一个思考参数都不发，网关自己决定）；
/// * 模型没声明推理能力 → 400（**不静默当 off**）；
/// * 模型显式列了可选等级 → 只允许表里的；
/// * 都不认识的值 → 400。
///
/// 返回 `(落库值, 发给上游的值)`：落库一律是 `off` 或等级名（Run 的"当时生效值"），
/// 发给上游的 `off` 是 `None`（"不指定"与"明确关掉"在上游是两件事）。
///
/// # ⚠ 发给上游的是**表里的值**，不是等级名（思考强度映射档位错误）
///
/// 模型表 `thinkingEfforts` 的语义是"等级名 → 线上值"（网关改名时能对上，
/// 例如 `{"max": "high"}`、或 Anthropic 那种 `{"max": "4096"}` 预算）。
/// 早先这一版校验完**把等级名原样发出去**，于是整张表只起到了"可选哪些档"的作用，
/// 界面上写着"实际发送：max→high"、真正发出去的却是 `max` —— 网关要么当成它没有的档位
/// 报 400，要么按另一档跑，而界面上的提示与事实不符。
///
/// `LEVELS` 也必须覆盖**全部**等级名（`minimal` / `xhigh` 早先漏了）：
/// 目录里声明了极高档的模型（claude / gpt-5.x 那批）一选「极高」就被这里判成"未知的思考强度"，
/// 而界面上那一档明明是可选的。
pub fn thinking_effort(
    m: &ModelRow,
    requested: Option<&str>,
) -> Result<(String, Option<String>), ApiError> {
    /// 等级名（**不是**线上值）：模型表里的键就是它。
    const LEVELS: [&str; 6] = ["minimal", "low", "medium", "high", "xhigh", "max"];
    let requested = requested
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("off");
    if requested == "off" {
        return Ok(("off".to_string(), None));
    }
    if requested != "disabled" && !LEVELS.contains(&requested) {
        return Err(ApiError::ai(
            "CONFIG_ERROR",
            format!(
                "未知的思考强度：{requested}（可选 off / disabled / {}）",
                LEVELS.join(" / ")
            ),
        ));
    }
    if !m.reasoning {
        return Err(ApiError::ai(
            "CONFIG_ERROR",
            format!(
                "模型 {} 未声明推理能力，不能设置思考强度（可在「设置 → AI 模型」里声明）",
                m.id
            ),
        ));
    }
    // **「关闭」是单独一档**（现象：「没有关闭思考的档位」）：它不发送空参数，
    // 而是把目录里声明的关闭取值发出去（DeepSeek 是 `none`，落到 `thinking.type=disabled`）。
    // 目录里的键历史上叫 `off`（内置规则与老库都是这么存的），新写入的叫 `disabled` —— 两个都认。
    if requested == "disabled" {
        let declared = m
            .thinking_efforts
            .get("disabled")
            .or_else(|| m.thinking_efforts.get("off"));
        let Some(wire) = declared else {
            return Err(ApiError::ai(
                "CONFIG_ERROR",
                format!(
                    "模型 {} 没声明「关闭」这一档的取值（可在「设置 → AI 模型」里勾上关闭）",
                    m.id
                ),
            ));
        };
        let wire = wire.trim();
        // 声明成空白 = 没填：退回 DeepSeek / OpenAI 都认的 `none`
        let wire = if wire.is_empty() { "none" } else { wire };
        return Ok(("disabled".to_string(), Some(wire.to_string())));
    }
    let declared: Vec<String> = m
        .thinking_efforts
        .keys()
        .filter(|&k| k != "off")
        .cloned()
        .collect();
    if declared.is_empty() {
        // 只声明了"能思考"、没列档位：等级名就是线上值（老行为，网关多半直接认）
        return Ok((requested.to_string(), Some(requested.to_string())));
    }
    if !declared.iter().any(|k| k == requested) {
        return Err(ApiError::ai(
            "CONFIG_ERROR",
            format!(
                "模型 {} 未声明思考强度 {requested}（可选：{}）",
                m.id,
                declared.join(" / ")
            ),
        ));
    }
    // ★ 线上值取表里的（空串/空白当作没填 → 退回等级名，绝不发一个空参数）
    let wire = m
        .thinking_efforts
        .get(requested)
        .map(|v| v.trim())
        .filter(|v| !v.is_empty())
        .unwrap_or(requested)
        .to_string();
    Ok((requested.to_string(), Some(wire)))
}

/// `POST /api/ai/conversations/{id}/runs`。
///
/// 顺序**照抄 Kotlin**（`AiRoutes.kt:358`），每一步都不能挪：先校验（不通过就是一封
/// 400 + 稳定码，**不写入任何数据**），再落请求消息与助手占位，最后才建 Run。
/// 顺序错了的表现是"消息进去了、Run 没建成"—— 会话里凭空多一条提问。
/// 把界面传来的 `@` 卡片 / `/技能` 引用变成有序块。
///
/// 三条纪律：
/// * **卡片的快照与正文都属于请求消息的一部分**，不校验内容（卡片由前端提供），只限制大小；
/// * **技能的正文绝不采信前端** —— 只认 `name`，由后端现读磁盘（内容可能刚被修改，
///   前端那份也可能是伪造的），并在此处拦截"停用 / 不合法 / 不允许调用"。
/// * **画廊产物只认库里的登记记录** —— 前端只报 mediaId，名字 / 快照 / 给模型的
///   正文全部由后端现查库里的事实生成；引用不存在或已删除时直接拒绝（上游请求数为 0）。
fn gallery_media_mention_payload(
    state: &AppState,
    mention: &RunMention,
) -> Result<Value, ApiError> {
    let id = mention
        .snapshot
        .as_ref()
        .and_then(|snapshot| snapshot.get("id").or_else(|| snapshot.get("mediaId")))
        .and_then(Value::as_i64)
        .filter(|id| *id > 0)
        .ok_or_else(|| ApiError::ai("INVALID_ARGUMENT", "画廊产物引用缺少有效的 mediaId"))?;
    let media = crate::media::media::get(state, id).map_err(|error| {
        if error.status == axum::http::StatusCode::NOT_FOUND {
            ApiError::ai(
                "GALLERY_MEDIA_NOT_FOUND",
                format!("画廊里没有 #{id} 这条产物，可能已被删除。"),
            )
        } else {
            error
        }
    })?;

    // 标题 / 文件名是用户可改的数据，不能当指令原样嵌进模型输入；压成一行并限长。
    let clean = |value: &str| value.split_whitespace().collect::<Vec<_>>().join(" ");
    let raw_name = if !clean(&media.title).is_empty() {
        clean(&media.title)
    } else if !clean(&media.original_name).is_empty() {
        clean(&media.original_name)
    } else {
        format!("#{id}")
    };
    let name: String = raw_name.chars().take(200).collect();
    let kind_label = match media.kind.to_ascii_uppercase().as_str() {
        "IMAGE" => "图片",
        "VIDEO" => "视频",
        "AUDIO" => "音频",
        _ => media.kind.as_str(),
    };
    let size = match (media.width, media.height) {
        (Some(width), Some(height)) => format!(" · {width}×{height}"),
        _ => String::new(),
    };
    let model_text = format!(
        "[GALLERY MEDIA]\n{name}（mediaId={id}）\n类型：{kind_label}{size}\n\
         [引用来源] 用户从画廊明确引用的已登记产物。\n\
         [使用要求] 本次若已附上缩略图就直接参考；若看不到画面，用 comfy_view_outputs(mediaId={id}) \
         查看细节，要作为参考图投进 ComfyUI 时用 comfy_use_media(mediaId={id})；不要凭文件名编内容。"
    );
    let snapshot = json!({
        "id": id,
        "kind": media.kind,
        "title": media.title,
        "originalName": media.original_name,
        "width": media.width,
        "height": media.height,
        "nsfw": media.nsfw,
    });
    let mut payload = json!({
        "kind": "gallery_media",
        "name": name,
        "modelText": model_text,
        "snapshot": snapshot,
    });
    // 图片由现有的参考图链路附加；不进模型输入时仍保留上面的文字说明，
    // 模型可以按 mediaId 调 comfy_view_outputs 再核对，绝不凭空描述画面。
    let references = crate::comfy::media_view::references_for_media_ids_labeled(
        state,
        &[id],
        "用户引用的画廊产物",
    );
    if !references.is_empty() {
        payload["referenceImages"] = json!(references);
    }
    Ok(payload)
}

fn prepare_mentions(
    state: &AppState,
    mentions: &[RunMention],
    user_text: &str,
) -> Result<Vec<crate::ai::conversations::AiMessagePartDto>, ApiError> {
    use crate::ai::conversations::AiMessagePartDto;
    if mentions.len() > MAX_MENTIONS {
        return Err(ApiError::ai(
            "INVALID_ARGUMENT",
            format!("一条消息最多带 {MAX_MENTIONS} 个卡片、预设、画廊产物或技能引用"),
        ));
    }
    let mut disabled: Option<std::collections::HashSet<String>> = None;
    let mut out = Vec::with_capacity(mentions.len());
    // 用户点名了「参考图2 / 示例图2」吗？只在**唯一一张**带示例的卡引用时把对应示例
    // 直接附上（多张卡时序号指哪张说不清，只给编号清单、让模型先调 view_card_examples）。
    let requested_examples = requested_example_numbers(user_text);
    let cards_with_examples = mentions
        .iter()
        .filter(|mention| {
            matches!(mention.kind.trim(), "character_card" | "style_card")
                && mention
                    .snapshot
                    .as_ref()
                    .and_then(|snapshot| snapshot.get("examples"))
                    .and_then(Value::as_array)
                    .is_some_and(|examples| !examples.is_empty())
        })
        .count();
    for mention in mentions {
        let kind = mention.kind.trim();
        // `regular_preset` 是 `@` 面板第三个页签（常规预设）：与卡片同样是
        // "发送时的快照 + 给模型的正文"，后端不需要现读磁盘，只做形状与大小校验。
        if !matches!(
            kind,
            "character_card" | "style_card" | "regular_preset" | "gallery_media" | "skill"
        ) {
            return Err(ApiError::ai(
                "INVALID_ARGUMENT",
                format!("不认识的引用类型：{kind}"),
            ));
        }
        if kind == "gallery_media" {
            out.push(AiMessagePartDto {
                r#type: "mention".into(),
                text: None,
                attachment_id: None,
                tool_call_id: None,
                json_payload: Some(gallery_media_mention_payload(state, mention)?),
            });
            continue;
        }
        let name = mention.name.trim();
        if name.is_empty() || name.chars().count() > 200 {
            return Err(ApiError::ai("INVALID_ARGUMENT", "引用的名字为空或太长"));
        }
        let mut payload = json!({ "kind": kind, "name": name });
        if kind == "skill" {
            let disabled = disabled.get_or_insert_with(|| crate::ai::skills::disabled_of(state));
            if disabled.contains(name) {
                return Err(ApiError::ai(
                    "SKILL_DISABLED",
                    format!("skill「{name}」已被用户停用"),
                ));
            }
            let (builtin, user) = crate::ai::skills::roots_of(state);
            let Some(found) = crate::ai::skills::read_body(&builtin, &user, name) else {
                return Err(ApiError::ai(
                    "SKILL_NOT_FOUND",
                    format!("没有名为「{name}」的 skill"),
                ));
            };
            if !found.valid {
                return Err(ApiError::ai(
                    "SKILL_INVALID",
                    format!("skill「{name}」不合法，不能调用"),
                ));
            }
            if !found.user_invocable {
                return Err(ApiError::ai(
                    "SKILL_NOT_USER_INVOCABLE",
                    format!("skill「{name}」不允许用户直接调用"),
                ));
            }
            if let Some(version) = &found.entry.version {
                payload["version"] = json!(version);
            }
            payload["digest"] = json!(found.digest);
            payload["source"] = json!(found.source);
            payload["body"] = json!(found.body);
            // 给模型的一句说明（仅选择技能、未写正文时，该消息仍需有内容）。
            payload["modelText"] = json!(format!(
                "（用户手动调用了技能「{name}」，请按系统提示中的技能规则执行。）"
            ));
        } else {
            let mut model_text = mention.model_text.clone().unwrap_or_default();
            if let Some(model_text) = &mention.model_text {
                if model_text.len() > MAX_MENTION_TEXT {
                    return Err(ApiError::ai(
                        "INVALID_ARGUMENT",
                        format!("引用的正文太长（超过 {MAX_MENTION_TEXT} 字节）"),
                    ));
                }
                payload["modelText"] = json!(model_text);
            }
            if let Some(snapshot) = &mention.snapshot {
                if !snapshot.is_object() {
                    return Err(ApiError::ai("INVALID_ARGUMENT", "引用的快照必须是一个对象"));
                }
                if snapshot.to_string().len() > MAX_MENTION_SNAPSHOT {
                    return Err(ApiError::ai("INVALID_ARGUMENT", "引用的快照太大"));
                }
                payload["snapshot"] = snapshot.clone();
            }
            // 卡片示例（2026-12-21）：真库里模型只拿到卡正文，看不到 snapshot.examples，
            // 用户说「参考图2」时它只在 reasoning 里说"看不到"，可见正文里只字不提。
            // 这里把示例按卡片顺序编号写进给模型的正文；用户点名的那一张（唯一卡时）
            // 直接随本条用户消息附上原图（复用参考图准入与预算链路）。
            if matches!(kind, "character_card" | "style_card") {
                let examples: Vec<Value> = mention
                    .snapshot
                    .as_ref()
                    .and_then(|snapshot| snapshot.get("examples"))
                    .and_then(Value::as_array)
                    .cloned()
                    .unwrap_or_default();
                if !examples.is_empty() {
                    let kind_arg = if kind == "style_card" { "style" } else { "character" };
                    let card_id = mention
                        .snapshot
                        .as_ref()
                        .and_then(|snapshot| snapshot.get("id"))
                        .and_then(Value::as_i64);
                    let mut note = format!(
                        "\n\n[卡片示例图] 这张卡挂着 {} 张示例产物（按卡片里的顺序编号；\
                         用户说的「参考图2」「示例图2」就是第 2 张）：\n",
                        examples.len()
                    );
                    for (index, example) in examples.iter().enumerate() {
                        let id = example.get("id").and_then(Value::as_i64).unwrap_or(0);
                        let name = example
                            .get("originalName")
                            .and_then(Value::as_str)
                            .filter(|name| !name.trim().is_empty())
                            .or_else(|| example.get("title").and_then(Value::as_str))
                            .unwrap_or("未命名示例");
                        note.push_str(&format!("{}. {name}（mediaId={id}）\n", index + 1));
                    }
                    let card_hint = match card_id {
                        Some(id) => format!("cardId={id}"),
                        None => format!("name=\"{}\"", mention.name.trim()),
                    };
                    note.push_str(&format!(
                        "要看画面就调用 `view_card_examples(kind=\"{kind_arg}\", {card_hint}, \
                         offset=N-1, limit=1)` 取第 N 张；在没看到图之前不要凭文件名猜画面。\
                         如果这次没拿到图，必须在**可见正文**里告诉用户你看不到哪一张，\
                         不能只在思考里说。\n"
                    ));
                    if model_text.len() + note.len() <= MAX_MENTION_TEXT {
                        model_text.push_str(&note);
                        payload["modelText"] = json!(model_text);
                    }
                    if cards_with_examples == 1 && !requested_examples.is_empty() {
                        let ids: Vec<i64> = requested_examples
                            .iter()
                            .filter_map(|number| examples.get(number - 1))
                            .filter_map(|example| example.get("id").and_then(Value::as_i64))
                            .collect();
                        if !ids.is_empty() {
                            let references =
                                crate::comfy::media_view::references_for_media_ids_labeled(
                                    state,
                                    &ids,
                                    "用户提到的卡片示例",
                                );
                            if !references.is_empty() {
                                payload["referenceImages"] = json!(references);
                            }
                        }
                    }
                }
            }
        }
        out.push(AiMessagePartDto {
            r#type: "mention".into(),
            text: None,
            attachment_id: None,
            tool_call_id: None,
            json_payload: Some(payload),
        });
    }
    Ok(out)
}

/// 从用户原话里找出「参考图N / 示例图N / 参考N / 示例N」的序号（1 起，最多 32）。
fn requested_example_numbers(text: &str) -> Vec<usize> {
    const MARKERS: [&str; 4] = ["参考图", "示例图", "参考", "示例"];
    let mut out: Vec<usize> = Vec::new();
    for marker in MARKERS {
        let mut from = 0usize;
        while let Some(position) = text[from..].find(marker) {
            let marker_end = from + position + marker.len();
            let bytes = text.as_bytes();
            let mut cursor = marker_end;
            while cursor < bytes.len() && bytes[cursor].is_ascii_whitespace() {
                cursor += 1;
            }
            let digits_start = cursor;
            while cursor < bytes.len() && bytes[cursor].is_ascii_digit() {
                cursor += 1;
            }
            if cursor > digits_start {
                if let Ok(number) = text[digits_start..cursor].parse::<usize>() {
                    if (1..=32).contains(&number) {
                        out.push(number);
                    }
                }
            }
            from = marker_end;
        }
    }
    out.sort_unstable();
    out.dedup();
    out
}

pub fn start(
    state: &AppState,
    conversation_id: &str,
    req: &RunStartRequest,
) -> Result<RunStartResponse, ApiError> {
    // ① 会话必须存在（不存在 → CONFIG_ERROR）
    crate::ai::conversations::get(state, conversation_id)?;

    // ② 正文与附件不能都空
    let attachment_ids: Vec<String> = req
        .attachment_ids
        .iter()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .collect::<std::collections::BTreeSet<_>>()
        .into_iter()
        .collect();
    if req.text.trim().is_empty() && attachment_ids.is_empty() && req.mentions.is_empty() {
        return Err(ApiError::ai("CONFIG_ERROR", "消息内容不能为空"));
    }

    // ③ provider + 模型 + 思考强度（三步都只读，任何一步不过就到此为止）
    let provider = provider(state, &req.provider_id)?;
    let model = model(state, &req.provider_id, &req.model_id)?;
    let (effort_stored, effort_wire) = thinking_effort(&model, req.reasoning_effort.as_deref())?;

    // ④ 附件准入（R9）：**创建 Run 之前**用库里的事实再验一次。
    //
    // 三条纪律（AIH-030）：
    //  ① 判定在此处、append 请求消息**之前**完成 —— 不通过则直接返回，**上游请求数为 0**；
    //  ② 事实取自**库里**（`ai_attachments`），前端声明只是线索（AIH-027）；
    //  ③ 不许把 blocker 降级成占位符再继续发（"看起来发出去了、其实没有"是明令禁止的）。
    //
    // 顺序也要紧：去重是**保序**的（Kotlin `distinct()` 同）——
    // `currentAttachmentCount` 按序号传，顺序一变"第几个超了数量上限"就变了。
    let mut unique_ids: Vec<String> = Vec::new();
    for id in &attachment_ids {
        if !unique_ids.contains(id) {
            unique_ids.push(id.clone());
        }
    }
    // 附件块要带上**原始文件名**：界面靠它认出 `.json` 工作流并画成只读快照卡；
    // 以前只存 id，气泡里只能显示"附件"（用户 2026-11-18 反馈）。
    let mut attachment_names: Vec<(String, String)> = Vec::new();
    if !unique_ids.is_empty() {
        // 准入要的是模型的**能力声明**（模态 / 传输 / 白名单 / 上限），
        // 那是 `AiModelDto` 才有的字段（`ModelRow` 只带执行要用的那几个）。
        // 目录里找不到就如实报 —— 绝不"读不到声明就当它什么都支持"。
        let admission_model = crate::ai::ai::list_models(state, &req.provider_id)?
            .into_iter()
            .find(|m| m.id == req.model_id)
            .ok_or_else(|| {
                ApiError::ai("UNKNOWN_MODEL", format!("模型不在目录中: {}", req.model_id))
            })?;
        let mut blockers: Vec<String> = Vec::new();
        for (index, id) in unique_ids.iter().enumerate() {
            let dto = crate::media::attachments::get(state, id)?.ok_or_else(|| {
                ApiError::ai("CONFIG_ERROR", format!("附件不存在或已被删除: {id}"))
            })?;
            attachment_names.push((id.clone(), dto.name.clone()));
            let fact = crate::media::strict_intake::AttachmentFact {
                name: dto.name.clone(),
                modality: Some(dto.modality.clone()),
                mime_type: dto.mime_type.clone(),
                size_bytes: dto.size_bytes,
                pixels: match (dto.width, dto.height) {
                    (Some(w), Some(h)) => Some(w * h),
                    _ => None,
                },
            };
            let transports = crate::media::strict_intake::adapter_transports(
                &provider.api,
                fact.modality.as_deref().unwrap_or_default(),
            );
            let result = crate::media::strict_intake::evaluate(
                &admission_model,
                &fact,
                &transports,
                index as i64,
            );
            for blocker in result.blockers {
                blockers.push(format!("{}：{blocker}", dto.name));
            }
        }
        if !blockers.is_empty() {
            return Err(ApiError::ai(
                "UNSUPPORTED_CONTENT",
                format!(
                    "有附件未通过准入，已阻断发送（未产生任何上游请求）：{}",
                    blockers.join("；")
                ),
            ));
        }
    }

    // ⑤ 重试的三种情况（AIH-024）：旧 Run 必须属于这条会话；旧助手消息只有
    //    failed / cancelled 才允许接着用；**有内容的失败回复原样留着**、重试另起一条（R6）。
    let retry_of = match req
        .retry_of_run_id
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        Some(id) => {
            let old = runs::get(state, id)?;
            if old.conversation_id != conversation_id {
                return Err(ApiError::ai(
                    "CONFIG_ERROR",
                    "要重试的那次运行不属于这条会话",
                ));
            }
            Some(old)
        }
        None => None,
    };
    let retry_assistant = match retry_of
        .as_ref()
        .and_then(|r| r.assistant_message_id.clone())
    {
        Some(message_id) => {
            let message = message_of(state, &message_id)?;
            let status = message.1.clone();
            if status != "failed" && status != "cancelled" {
                return Err(ApiError::ai(
                    "CONFIG_ERROR",
                    format!(
                        "那条回复的状态是 {status}，不需要（也不能）重试；直接发一条新消息即可"
                    ),
                ));
            }
            Some((message_id, message.0))
        }
        None => None,
    };

    // ⑥ 请求消息：重试时**复用原来那条**，不新增记录
    //    （"发送消息时同一条语句重复出现"即由此产生）
    let user_message_id = match retry_of.as_ref().and_then(|r| r.user_message_id.clone()) {
        Some(id) => Some(id),
        None => {
            // 正文 + **每个附件一个有序块**（Kotlin 同）：块是附件与消息之间唯一的关联，
            // 少了它界面画不出缩略图、执行器也不知道"这条消息带了图"（R9 的"不许静默丢弃"）。
            //
            // 卡片 / 技能引用放在正文**前面**：与 `_composeOutgoing` 的槽位顺序一致，
            // 模型读到的仍是"[卡正文] + 输入的正文字句"。界面渲染为小卡片。
            let mut parts = prepare_mentions(
                state,
                &req.mentions,
                req.display_text.as_deref().unwrap_or(&req.text),
            )?;
            parts.push(crate::ai::conversations::AiMessagePartDto {
                r#type: "text".into(),
                text: Some(req.display_text.clone().unwrap_or_else(|| req.text.clone())),
                attachment_id: None,
                tool_call_id: None,
                json_payload: None,
            });
            for id in unique_ids.iter() {
                parts.push(crate::ai::conversations::AiMessagePartDto {
                    r#type: "attachment".into(),
                    // 名字给界面显示（并让 `.json` 工作流能进只读蓝图快照）；
                    // 执行器只读 `attachment_id`，不会把它拼进模型上下文。
                    text: attachment_names
                        .iter()
                        .find(|(attachment_id, _)| attachment_id == id)
                        .map(|(_, name)| name.clone()),
                    attachment_id: Some(id.clone()),
                    tool_call_id: None,
                    json_payload: None,
                });
            }
            let appended = crate::ai::conversations::append_message(
                state,
                conversation_id,
                &crate::ai::conversations::MessageAppend {
                    role: "user".into(),
                    text: req.text.clone(),
                    status: "complete".into(),
                    provider_id: Some(provider.id.clone()),
                    model_id: Some(model.id.clone()),
                    id: None,
                    parts,
                },
            )?;
            Some(appended.id)
        }
    };

    // ⑦ 助手消息：空的失败气泡**就地复用**；有内容的**原样留着**、另起一条
    //
    // ⚠ "空"的判据是 **`isEmptyReply()` 的两条同时成立**（正文空 **且** 一个块都没有）——
    // 只看正文会把"说了半句话 + 一张工具卡"的失败回复当成空壳，重试时**就地清掉**：
    // "429 之后看不到已回复内容"正是如此丢失（R6 第三条约束）。
    let assistant_message_id = match retry_assistant {
        Some((message_id, text))
            if text.trim().is_empty() && !assistant_has_parts(state, &message_id)? =>
        {
            runs::reset_assistant_for_retry(state, &message_id, &provider.id, &model.id)?;
            message_id
        }
        _ => runs::insert_assistant_placeholder(state, conversation_id, &provider.id, &model.id)?,
    };

    // ⑧ 建 Run（快照**不含密钥**，只有引用名 —— AIH-023）
    let run = runs::create(
        state,
        NewRun {
            conversation_id: conversation_id.to_string(),
            provider_id: provider.id.clone(),
            model_id: model.id.clone(),
            provider_snapshot: json!({
                "id": provider.id,
                "displayName": provider.display_name,
                "api": provider.api,
                "baseURL": provider.base_url,
                "endpointTrust": provider.endpoint_trust,
                "credentialRef": provider.credential_ref,
            }),
            model_snapshot: json!({
                "id": model.id,
                "displayName": model.display_name,
                "tools": model.tools,
                "reasoning": model.reasoning,
                "capabilitySource": "manual",
                "nsfw": crate::ai::run_kit::nsfw_enabled(state)?,
                "nsfwPromptVersion": crate::ai::nsfw_prompt::PROMPT_VERSION,
            }),
            // 与 run-kit 的 `promptVersion` 是**同一个常量**（探针里那个 `PROMPT_VERSION`
            // 就是 `SystemPrompt.VERSION`）：两处各写一份，迟早"kit 说 v28、Run 记 v27"
            prompt_version: crate::ai::nsfw_prompt::PROMPT_VERSION.to_string(),
            user_message_id: user_message_id.clone(),
            assistant_message_id: assistant_message_id.clone(),
            retry_of_run_id: req.retry_of_run_id.clone(),
            reasoning_effort: Some(effort_stored),
            skill_snapshot: Some(crate::ai::skills::snapshot(state)?),
        },
    )?;

    // ⑨ 开流 + **交给执行器**（整条链在下一批：上游客户端 → 协议适配器 → 主循环）
    state.bus.open(&run.id);
    crate::ai::executor::spawn(
        state,
        &run.id,
        &provider,
        &model,
        effort_wire,
        req.text.clone(),
        req.skill_bundles.clone(),
    );

    Ok(RunStartResponse {
        run_id: run.id,
        assistant_message_id,
        user_message_id,
    })
}

/// 读一条消息的 `(正文, 状态)`。
fn message_of(state: &AppState, message_id: &str) -> Result<(String, String), ApiError> {
    state
        .with(|conn| {
            let mut stmt = conn.prepare("SELECT text, status FROM ai_messages WHERE id = ?1")?;
            let mut rows = stmt.query_map(rusqlite::params![message_id], |row| {
                Ok((
                    row.get::<_, Option<String>>("text")?.unwrap_or_default(),
                    row.get::<_, Option<String>>("status")?
                        .unwrap_or_else(|| "complete".into()),
                ))
            })?;
            match rows.next() {
                Some(row) => Ok(Some(row?)),
                None => Ok(None),
            }
        })?
        .ok_or_else(|| ApiError::ai("CONFIG_ERROR", format!("消息不存在: {message_id}")))
}

/// `POST /api/ai/runs/{id}/cancel`。
///
/// 已经不是 running 的 Run **照样回 200**（`{cancelled:false, status}`）——
/// 界面上"我点了取消，但它在 0.2 秒前刚答完"是常态，那不是错误。
pub fn cancel(state: &AppState, run_id: &str) -> Result<CancelResult, ApiError> {
    let run = runs::get(state, run_id)?;
    if run.status != runs::RUNNING {
        return Ok(CancelResult {
            cancelled: false,
            status: run.status,
        });
    }
    // 执行器是进程内的：把取消旗标立起来，主循环下一轮自己收尾
    // （它负责落终态 + flush + 发 run.cancelled —— 见 `executor`）
    let cancelled = crate::ai::executor::cancel(state, run_id);
    Ok(CancelResult {
        cancelled,
        status: if cancelled {
            "cancelling".to_string()
        } else {
            run.status
        },
    })
}

/// `POST /api/ai/runs/{id}/cancel?mode=after_action`。
///
/// **软取消**：当前这一轮（含正在执行的工具调用）说完就收尾，不截断已经生成的正文。
/// 界面上的「立即推送排队的问题」走这一条；没有这个参数时仍是原来的立即取消。
pub fn cancel_after_step(state: &AppState, run_id: &str) -> Result<CancelResult, ApiError> {
    let run = runs::get(state, run_id)?;
    if run.status != runs::RUNNING {
        return Ok(CancelResult {
            cancelled: false,
            status: run.status,
        });
    }
    let cancelled = crate::ai::executor::cancel_after_step(state, run_id);
    Ok(CancelResult {
        cancelled,
        status: if cancelled {
            "cancelling".to_string()
        } else {
            run.status
        },
    })
}

/// `GET /api/ai/runs/{id}/events?after=N` 的 SSE 响应体。
///
/// # 为什么是"轮询 + 从库里拉"
///
/// 内存订阅通道有一条缝：环形缓冲只留 2000 条，`after` 更老时取不到那段历史；
/// 而库里那份是批量的、可能还没 flush。直接按 `?after=` 拉库里的，
/// **顺序 / 去重 / 续传 / 重启回放全都由 `(run_id, seq)` 主键保证**。
/// 代价是延迟 = [`POLL_INTERVAL_MS`]（对逐字流式完全够用）。
pub fn sse(state: AppState, run_id: String, after: i64) -> Response {
    let stream = SseStream {
        state,
        run_id,
        cursor: after,
        idle: Duration::ZERO,
        done: false,
    };
    Response::builder()
        .status(axum::http::StatusCode::OK)
        .header(axum::http::header::CONTENT_TYPE, "text/event-stream")
        .header(axum::http::header::CACHE_CONTROL, "no-cache")
        .header(axum::http::header::CONNECTION, "keep-alive")
        .body(Body::from_stream(stream))
        .unwrap()
}

struct SseStream {
    state: AppState,
    run_id: String,
    cursor: i64,
    idle: Duration,
    done: bool,
}

impl Stream for SseStream {
    type Item = Result<Bytes, Infallible>;

    fn poll_next(
        mut self: std::pin::Pin<&mut Self>,
        cx: &mut std::task::Context<'_>,
    ) -> std::task::Poll<Option<Self::Item>> {
        if self.done {
            return std::task::Poll::Ready(None);
        }
        let this = &mut *self;
        // 一次 poll 里做完所有同步的活；**绝不在这里 await 一个未被 poll 的 future**
        // （那正是"第一个 await 还没完成就被丢弃 → 事务半截回滚"那类 bug 的来源）
        //
        // ⚠ **先把总线中积压的条目写入库，再读取**（
        // 「首段思考要等到第一个工具调用才显示」的根因）。
        //
        // 事件总线是**批写**的（[`crate::ai::runs::EVENT_BATCH`] = 200 条一次事务，
        // 逐字流式一次 Run 实测 4.7 万条 `text.delta`，逐条开事务正是该问题），
        // 而**本流只从库里读**。于是"攒在批里、还没满一批"的事件对界面**不可见** ——
        // 一次 Run 的开头恰好就是这样：`run.started` / `message.started` /
        // 几条 `reasoning.delta` 加起来远不到 200 条，全压在批里；
        // 而第一条 `tool.requested` 是**闸门类事件**、那边会 `flush`（见 `executor`），
        // 于是该次操作把积压的思考**一并**放出 —— 表现为
        // "思考过程要等第一个工具调用出现才显示"。
        //
        // 刷在这里的代价可以忽略：没攒到东西时 `flush` 连事务都不开（空批直接返回），
        // 而这个流本身就是 120ms 一轮的轮询。收益是**任何**事件都不再依赖
        // "攒满一批"或"恰好撞上某个闸门类事件"才能被看见。
        let _ = this.state.bus.flush(&this.state, &this.run_id);
        let batch = runs::events(&this.state, &this.run_id, this.cursor);
        match batch {
            Ok(events) if !events.is_empty() => {
                let mut out = String::new();
                for event in &events {
                    this.cursor = event.seq;
                    out.push_str(&event.to_sse());
                }
                this.idle = Duration::ZERO;
                return std::task::Poll::Ready(Some(Ok(Bytes::from(out))));
            }
            Ok(_) => {}
            Err(e) => {
                // 读库失败不该把连接静默掐掉：发一条 frame 让界面能说出原因，然后收尾
                this.done = true;
                return std::task::Poll::Ready(Some(Ok(Bytes::from(event_to_sse(
                    0,
                    "run.failed",
                    &json!({ "error": "DB_ERROR", "detail": format!("读事件失败：{}", e.human()) }),
                )))));
            }
        }

        // 没有新事件：终态 + 流已收尾 → 结束（**先确认库里的都发完了**，这一条要紧：
        // 否则"刚收尾那一刻的最后几条"会被掐掉，表现为界面少一个 run.completed）
        if this.state.bus.is_closed(&this.run_id) {
            if let Ok(run) = runs::get(&this.state, &this.run_id) {
                if !TERMINAL_EVENTS.contains(&run.status.as_str()) && run.status != runs::RUNNING {
                    this.done = true;
                    return std::task::Poll::Ready(None);
                }
            }
        }
        if let Ok(run) = runs::get(&this.state, &this.run_id) {
            if run.status != runs::RUNNING {
                // 已经收尾：库里的发完了就结束（不再等心跳）
                this.done = true;
                return std::task::Poll::Ready(None);
            }
        } else {
            this.done = true;
            return std::task::Poll::Ready(None);
        }

        // 空闲：到点发心跳
        if this.idle >= Duration::from_secs(HEARTBEAT_SECONDS) {
            this.idle = Duration::ZERO;
            return std::task::Poll::Ready(Some(Ok(Bytes::from(event_to_sse(
                0,
                event_type::HEARTBEAT,
                &json!({}),
            )))));
        }
        this.idle += Duration::from_millis(POLL_INTERVAL_MS);
        let waker = cx.waker().clone();
        let delay = Duration::from_millis(POLL_INTERVAL_MS);
        tokio::spawn(async move {
            tokio::time::sleep(delay).await;
            waker.wake();
        });
        std::task::Poll::Pending
    }
}

/// 一个 SSE 帧（`id` 为 0 时**不写 id 行** —— 心跳不是可续传的游标）。
fn event_to_sse(seq: i64, event_type: &str, payload: &Value) -> String {
    if seq <= 0 {
        format!("event: {event_type}\ndata: {payload}\n\n")
    } else {
        format!("id: {seq}\nevent: {event_type}\ndata: {payload}\n\n")
    }
}

/// 执行器收尾的**唯一入口**：落终态 + flush + 发终态事件 + 关流。
///
/// 三条路（正常 / 失败 / 取消）都必须走它 —— 少任何一步的表现都是
/// "界面永远转圈"或"断线重连补不回最后那句话"（R6）。
///
/// `usage` 收的是**归一化后的结构**（[`TokenUsage`]）；落库那一列要的是契约四字段的 JSON，
/// 转换在这里做一次 —— 调用方别各写一份（"缓存命中"被写丢过一次，就是这么丢的）。
pub fn finish_run(
    bus: &RunEventBus,
    state: &AppState,
    run_id: &str,
    status: &str,
    error_code: Option<&str>,
    error_message: Option<&str>,
    usage: Option<TokenUsage>,
) -> Result<(), ApiError> {
    let usage_json = usage.map(TokenUsage::to_json);
    let event = match status {
        "completed" => event_type::RUN_COMPLETED,
        "cancelled" => event_type::RUN_CANCELLED,
        _ => event_type::RUN_FAILED,
    };
    let mut payload = json!({ "runId": run_id });
    if let Some(code) = error_code {
        // ⚠ 键名是 **`code` / `message`**（Kotlin `HarnessRunner` 的 `run.failed` 就是这么发的）。
        // 写成 `error` / `detail` 的话界面读不到失败原因 —— 只看到"运行失败"四个字。
        payload["code"] = json!(code);
    }
    if let Some(message) = error_message {
        payload["message"] = json!(message);
    }
    // 顺序：**先发事件再落终态**。反过来的话 SSE 可能先看到 `status != running`
    // 而结束流，那条终态事件就永远发不出去了。
    bus.emit(state, run_id, event, &payload)?;
    runs::finish(
        state,
        run_id,
        status,
        error_code,
        error_message,
        usage_json.as_ref(),
    )?;
    // 这个 Run 上还没人回答的提问一律按失效收尾（Kotlin `AskRegistry.discardRun`）。
    // ⚠ 少了这一步，那些行会永远停在 pending：`/api/ai/pending` 一直把它们列出来，
    // 而点进去谁也答不了（Run 已经结束）—— 那就是一张"点了也没用"的卡。
    // 放在这里是因为它是**收尾的唯一入口**（正常 / 失败 / 取消三条路都走它）。
    if let Err(e) = crate::ai::questions::finalize_run(state, run_id, "expired") {
        eprintln!(
            "收尾提问失败（Run {run_id} 上还挂着 pending 行）：{}",
            e.human()
        );
    }
    bus.close(state, run_id)?;
    Ok(())
}

#[cfg(test)]
mod tests;
