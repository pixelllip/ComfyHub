//! 🔒 **run-kit 工件**（`GET /api/ai/run-kit{,/status}`，P4 第 22 步）。
//!
//! 契约：[`docs/run-kit-contract.md`]。这一份 JSON 是**手机 harness 的全部"规则类"输入**
//! （红线 R13：两端都不许硬编码系统提示 / 工具描述 / 安全文案）——
//! 所以它也是 P4 里 **R12 / R13 的第一次正面重建**。
//!
//! # 这一批为什么"不能只搬个形状"
//!
//! | 字段 | 真源（本仓 Rust 侧的落点） |
//! | --- | --- |
//! | `systemPrompt` | [`crate::ai::system_prompt::render`]（整段渲染好的正文） |
//! | `systemPromptTail` | 同一份渲染里的**实时数据段**（它是 `systemPrompt` 的后缀，2026-12-14） |
//! | `promptVersion` | `nsfw_prompt::PROMPT_VERSION`（改提示词**必须** bump，R12） |
//! | `nsfwEnabled` | `app_settings` 的 `ai.nsfw`（决定注不注入 `NsfwPrompt` 那一段） |
//! | `tools[]` | [`crate::tools::mobile_tools::MOBILE_TOOLS`]（= Kotlin `ToolRegistry.toolsFor(MOBILE)`）+ 策略 deny 剔除 |
//! | `untrustedBanner` | `mobile_tools::UNTRUSTED_BANNER_TEMPLATE` + `..._QUERY_LINE`（R7） |
//! | `models[]` | `ai_providers` / `ai_models`（**不含密钥**） |
//! | `inlineBudget` | 单图 8MB / 合计 20MB（与 Kotlin `AttachmentPolicy` / `InlineBudget` 同值） |
//!
//! # `kitVersion`：签名必须与 Kotlin **逐字节**一致
//!
//! `kitVersion` 靠"内容签名变了才 bump"来演化（契约 §3）。签名是
//! `SHA-256(canonical)`，而 canonical 里含 `tools[]` 的**序列化文本**（键序 + 紧凑分隔符）
//! —— 这里如果换个 JSON 库/换个键序，两端就会**互相把版本号顶上去**
//! （各自看到"签名变了"→ bump → 对方又看到变了 → 再 bump）。
//!
//! 所以 `tools_json` 是**手工拼**的（不用 serde 的 map：`serde_json::Map` 默认按键排序，
//! 会把 Kotlin 的插入序打乱）：`{"name":…,"description":…,"inputSchema":<原文>,"scope":…}`。
//! 公式已用真库核对：当年 `tools/check_signature.py` 按同一套规则重算出的 hash
//! 与库里 `ai.runkit.hash` **逐字符相同**（脚本已随 Kotlin 退役删除）。
//!
//! ⚠ 已知边界（与 Kotlin 一致）：`systemPrompt` 是"取 kit 那一刻"渲染的正文，
//! 附件说明按"无"渲染；provider/model 缺省取桌面第一个启用的。
//!
//! ⚠ `systemPromptTail` 是**兼容性关键**：老客户端不认识这个键，会把整段正文放进系统轮
//! （行为与改造前一致）；新客户端按它把实时数据段挪到历史之后（两端同一个位置）。
//! 所以这个键只许**追加**、不许改 `systemPrompt` 的既有含义。

use serde::Serialize;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};

use crate::ai::nsfw_prompt;
use crate::tools::mobile_tools::{
    MobileToolSpec, MOBILE_TOOLS, UNTRUSTED_BANNER_QUERY_LINE, UNTRUSTED_BANNER_TEMPLATE,
};
use crate::tools::policy::{ToolAccess, ToolPolicy};
use crate::web::routes::{ApiError, AppState};
use crate::{ai::memory, ai::skills, ai::system_prompt};

/// schema 版本真源：与 `/api/sync/manifest` 的 `PRAGMA user_version` 同一个数（契约 §2）。
pub const SCHEMA_VERSION: i64 = 1;

const KEY_VERSION: &str = "ai.runkit.version";
const KEY_HASH: &str = "ai.runkit.hash";
const KEY_REVOKED: &str = "ai.runkit.revoked";
/// `app_settings` 里 NSFW 两档开关那一行的键。
///
/// `pub` 是为了让界面端点（`ai_settings.rs` 的 `GET/PUT /api/ai/nsfw`）读写**同一行** ——
/// 各写一份键名就会出现"界面里开了、run-kit 说没开"这种两端不一致。
pub const KEY_NSFW: &str = "ai.nsfw";

/// 单图内联上限（Kotlin `AttachmentPolicy.MAX_INLINE_BYTES`，8MB）。
pub const MAX_INLINE_BYTES: i64 = 8 * 1024 * 1024;
/// 一次请求内联合计上限（Kotlin `InlineBudget.MAX_TOTAL_BYTES`，20MB）。
pub const MAX_TOTAL_BYTES: i64 = 20 * 1024 * 1024;

/// 参与版本号的内容签名（契约 §3 的触发器）。
#[derive(Debug, Clone, PartialEq)]
pub struct Signature {
    pub prompt_version: String,
    pub nsfw_enabled: bool,
    pub nsfw_prompt_version: String,
    pub tools_json: String,
    pub untrusted_banner: String,
    pub inline_budget_json: String,
    pub title_instruction: String,
    pub continue_instruction: String,
}

impl Signature {
    /// **逐字节照抄** Kotlin `RunKit.Signature.canonical()`（`\n` 连接，键名与顺序都不能动）。
    pub fn canonical(&self) -> String {
        [
            format!("promptVersion={}", self.prompt_version),
            format!("nsfw={}", self.nsfw_enabled),
            format!("nsfwPromptVersion={}", self.nsfw_prompt_version),
            format!("tools={}", self.tools_json),
            format!("banner={}", self.untrusted_banner),
            format!("budget={}", self.inline_budget_json),
            format!("titleInstruction={}", self.title_instruction),
            format!("continueInstruction={}", self.continue_instruction),
        ]
        .join("\n")
    }
}

/// 签名的 SHA-256（十六进制小写）。只用于"变没变"的比较。
pub fn hash_of(signature: &Signature) -> String {
    let digest = Sha256::digest(signature.canonical().as_bytes());
    digest.iter().map(|b| format!("{b:02x}")).collect()
}

/// 版本号推导（纯函数，单测盯着）：没变且有过版本就原样沿用；变了就同日 +1、跨日从 .1 起。
pub fn next_version(previous: Option<&str>, changed: bool, today: &str) -> String {
    if !changed {
        if let Some(prev) = previous {
            return prev.to_string();
        }
    }
    let previous = previous.unwrap_or("");
    let prev_date = previous.rsplit_once('.').map(|(d, _)| d).unwrap_or("");
    let prev_seq = previous
        .rsplit_once('.')
        .and_then(|(_, s)| s.parse::<i64>().ok());
    match (prev_date == today, prev_seq) {
        (true, Some(seq)) => format!("{today}.{}", seq + 1),
        _ => format!("{today}.1"),
    }
}

/// 组装签名 + 随附的 JSON 形状（build 与版本推导共用，保证两处看到的是同一份）。
struct KitParts {
    /// 已按端过滤 + 剔除 `deny` + 按 name 排序的手机工具。
    tools: Vec<&'static MobileToolSpec>,
    tools_array: Vec<Value>,
    signature: Signature,
}

fn kit_parts(policy: &ToolPolicy, nsfw_enabled: bool) -> KitParts {
    let tools: Vec<&'static MobileToolSpec> = MOBILE_TOOLS
        .iter()
        .filter(|tool| policy.access_for(tool.name, tool.access) != ToolAccess::Deny)
        .collect();

    let tools_array: Vec<Value> = tools
        .iter()
        .map(|tool| {
            json!({
                "name": tool.name,
                "description": tool.description,
                // `inputSchema` 用**原文**（解析成 Value 再序列化会按 serde 的键序重排）
                "inputSchema": serde_json::from_str::<Value>(tool.input_schema).unwrap_or(Value::Null),
                "scope": tool.scope,
                "access": tool.access,
            })
        })
        .collect();

    // ⚠ 签名里那一份必须"键序 + 紧凑分隔符"与 Kotlin 的 `JsonArray.toString()` 一致：
    // 手工拼（见文件头），别换成 `serde_json::to_string(&tools_array)`。
    let tools_json = format!(
        "[{}]",
        tools
            .iter()
            .map(|tool| format!(
                "{{\"name\":{},\"description\":{},\"inputSchema\":{},\"scope\":{},\"access\":{}}}",
                json_string(tool.name),
                json_string(tool.description),
                tool.input_schema,
                json_string(tool.scope),
                json_string(tool.access),
            ))
            .collect::<Vec<_>>()
            .join(",")
    );

    let budget_json =
        format!("{{\"perImageBytes\":{MAX_INLINE_BYTES},\"totalBytes\":{MAX_TOTAL_BYTES}}}");
    let banner = format!("{UNTRUSTED_BANNER_TEMPLATE}{UNTRUSTED_BANNER_QUERY_LINE}");

    let signature = Signature {
        prompt_version: nsfw_prompt::PROMPT_VERSION.to_string(),
        nsfw_enabled,
        nsfw_prompt_version: nsfw_prompt::VERSION.to_string(),
        tools_json,
        untrusted_banner: banner,
        inline_budget_json: budget_json,
        title_instruction: nsfw_prompt::TITLE_INSTRUCTION.to_string(),
        continue_instruction: nsfw_prompt::CONTINUE_INSTRUCTION.to_string(),
    };
    KitParts {
        tools,
        tools_array,
        signature,
    }
}

/// JSON 字符串字面量（与 kotlinx 一样：只转义必须转义的，非 ASCII 原样输出）。
fn json_string(text: &str) -> String {
    serde_json::to_string(text).unwrap_or_else(|_| "\"\"".to_string())
}

/// `app_settings` 的 `ai.nsfw`（读坏 / 没有 → **关闭**，与 Kotlin `NsfwConfig.load` 同口径）。
///
/// `pub`：起一次 Run 时要把**当时**的开关写进 `model_snapshot`（"这一轮有没有注入那段"
/// 必须事后可查），那处的调用方在 `run_lifecycle.rs`。
pub fn nsfw_enabled(state: &AppState) -> Result<bool, ApiError> {
    let raw: Option<String> = state.with(|conn| {
        Ok(conn
            .query_row(
                "SELECT v FROM app_settings WHERE k = ?1",
                [KEY_NSFW],
                |row| row.get::<_, Option<String>>(0),
            )
            .ok()
            .flatten())
    })?;
    let enabled = raw
        .as_deref()
        .map(str::trim)
        .filter(|text| !text.is_empty())
        .and_then(|text| serde_json::from_str::<Value>(text).ok())
        .and_then(|value| value.get("enabled").and_then(Value::as_bool))
        .unwrap_or(false);
    Ok(enabled)
}

fn setting(state: &AppState, key: &str) -> Result<Option<String>, ApiError> {
    state.with(|conn| {
        Ok(conn
            .query_row("SELECT v FROM app_settings WHERE k = ?1", [key], |row| {
                row.get::<_, Option<String>>(0)
            })
            .ok()
            .flatten())
    })
}

/// 当前版本（`/status` 与 bump 判定都读它）。
fn current_version(state: &AppState) -> Result<Option<String>, ApiError> {
    Ok(setting(state, KEY_VERSION)?
        .map(|v| v.trim().to_string())
        .filter(|v| !v.is_empty()))
}

/// 本地日期（Kotlin `LocalDate.now()`）；用 SQLite 的 `localtime` 拿，不引时间库。
///
/// 两个用途**共用同一个真源**，所以是 `pub`：
/// ① 版本号推导（`next_version` 的 `today`）；② 系统提示里那行 `当前日期`
/// （[`crate::ai::system_prompt::render`]）。后者的粒度**刻意只到天**，
/// 理由见 `system_prompt` 文件头"为什么环境头里没有精确时间"。
pub fn local_date(state: &AppState) -> Result<String, ApiError> {
    state.with(|conn| {
        conn.query_row("SELECT date('now','localtime')", [], |row| {
            row.get::<_, String>(0)
        })
    })
}

/// 对齐版本号：签名一致就沿用；不一致就 bump 并持久化。返回 `(kitVersion, changed)`。
fn ensure_version(state: &AppState, signature: &Signature) -> Result<(String, bool), ApiError> {
    let previous = current_version(state)?;
    let stored_hash = setting(state, KEY_HASH)?;
    let new_hash = hash_of(signature);
    let changed = stored_hash.as_deref() != Some(new_hash.as_str());
    let today = local_date(state)?;
    let version = next_version(previous.as_deref(), changed, &today);
    if changed || previous.is_none() {
        let version_for_write = version.clone();
        state.write(|tx| {
            for (key, value) in [(KEY_VERSION, version_for_write.clone()), (KEY_HASH, new_hash.clone())] {
                tx.execute(
                    "INSERT INTO app_settings (k, v) VALUES (?1, ?2)
                     ON CONFLICT(k) DO UPDATE SET v = excluded.v, updated_at = strftime('%Y-%m-%dT%H:%M:%fZ','now')",
                    rusqlite::params![key, value],
                )?;
            }
            Ok(())
        })?;
    }
    Ok((version, changed))
}

/// `GET /api/ai/run-kit/status` —— `{current, revoked}`。
///
/// 同时取出版本号（幂等）：`current` **始终有值**（尚未下发过 kit 的机器也要能回答
/// "现在这套规则是哪一版"）。
pub fn status(state: &AppState) -> Result<Value, ApiError> {
    let policy = ToolPolicy::load(state)?;
    let nsfw = nsfw_enabled(state)?;
    let parts = kit_parts(&policy, nsfw);
    let (current, _) = ensure_version(state, &parts.signature)?;

    let revoked: Vec<String> = setting(state, KEY_REVOKED)?
        .as_deref()
        .map(str::trim)
        .filter(|text| !text.is_empty())
        .and_then(|text| serde_json::from_str::<Vec<String>>(text).ok())
        .unwrap_or_default();

    Ok(json!({ "current": current, "revoked": revoked }))
}

/// `GET /api/ai/run-kit` 的响应体（字段与顺序都照 Kotlin `RunKit.build` 的 `buildJsonObject`）。
///
/// ⚠ 用 DTO 而不是 `json!` 宏：`serde_json::Map` 默认按键排序，会让顶层键序与 Kotlin 不同
/// （客户端按 key 取值，所以不影响功能，但"两端响应逐字一致"是这一批的验收判据 ——
/// canon 比较时那一堆无意义的键序差异会掩盖真正的差异）。
#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RunKitDto {
    pub kit_version: String,
    pub schema_version: i64,
    pub system_prompt: String,
    /// 实时数据段（①，2026-12-14）：它是 [`RunKitDto::system_prompt`] 的**后缀**。
    ///
    /// 手机按它把正文拆成两段：`systemPrompt` 去掉这个后缀进系统轮，
    /// 后缀本身挂在**历史之后**。老客户端没有这个键 → 空串，仍然整段用
    /// （行为与改造前一致，一条记忆都不丢）。
    ///
    /// ⚠ 用"后缀原文"而不是偏移：偏移要么按字节（Kotlin 的 `substring` 不能用）、
    /// 要么按 UTF-16 码元（Rust 这边算错就切在汉字中间）。字符串自带切法，两边都不会错。
    pub system_prompt_tail: String,
    pub prompt_version: String,
    pub nsfw_enabled: bool,
    pub tools: Vec<Value>,
    pub untrusted_banner: String,
    pub title_instruction: String,
    pub continue_instruction: String,
    pub models: Vec<Value>,
    pub inline_budget: InlineBudgetDto,
}

/// `inlineBudget`（Kotlin 里就是 `{perImageBytes, totalBytes}` 两个字面量）。
#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct InlineBudgetDto {
    pub per_image_bytes: i64,
    pub total_bytes: i64,
}

/// `GET /api/ai/run-kit`。
pub fn build(
    state: &AppState,
    provider_override: Option<&str>,
    model_override: Option<&str>,
) -> Result<RunKitDto, ApiError> {
    let policy = ToolPolicy::load(state)?;
    let nsfw = nsfw_enabled(state)?;
    let parts = kit_parts(&policy, nsfw);
    let (kit_version, _) = ensure_version(state, &parts.signature)?;

    let (provider, model_id) = resolve_provider_model(state, provider_override, model_override)?;

    let storage = state
        .media_dir()
        .parent()
        .unwrap_or(state.media_dir())
        .to_path_buf();
    let skill_catalog = skills::catalog_with(
        &state.project_root().join("skills").join("builtin"),
        &storage.join("ai").join("skills"),
        &skills::disabled_of(state),
    );
    let memory = memory::prompt(&storage.join("ai"));

    // 这一份 kit 渲染给哪个模型看：**能力取自模型目录**（`ai_models.input_modalities`），
    // 与"这一轮有没有图"无关 —— 两者混在一起就会让模型把"没带图"读成"看不了图"。
    let model_sees_images = models_of(state, &provider.id)?
        .into_iter()
        .find(|(_, m)| m.get("id").and_then(|v| v.as_str()) == Some(model_id.as_str()))
        .and_then(|(_, m)| m.get("inputModalities").and_then(|v| v.as_array()).cloned())
        .map(|arr| arr.iter().any(|v| v.as_str() == Some("image")))
        .unwrap_or(false);

    let rendered = system_prompt::render(
        &provider.display_name,
        &provider.api,
        &model_id,
        // ⚠ 只到"天"：同一天内取多少次 kit 都得到逐字节相同的提示词（前缀缓存），
        // 见 `system_prompt` 文件头。
        // 顺带一个**已知边界**（与 Kotlin 一致，不是这次引入的）：手机拿的是缓存下来的 kit，
        // 所以手机上那句日期是**取 kit 那一刻**的；桌面是每个 Run 现渲染。
        // 粗到"天"让这个边界的代价从"时分秒全错"缩成"最多差几天"，也让手机不必为了时间重取。
        &local_date(state)?,
        // ⚠ 这里传的是**手机工具**那一份（`parts.tools`）：run-kit 的 systemPrompt 必须与
        // Kotlin 的 `toolsFor(MOBILE)` 逐字一致 —— 桌面专属工具（`read_file` 等）
        // 手机调不到，不许出现在手机的系统提示里（R11 / 总纲 §3.5）。
        &parts
            .tools
            .iter()
            .map(|t| crate::tools::tools::ToolView::from(*t))
            .collect::<Vec<_>>(),
        &skill_catalog,
        &policy,
        &memory,
        // 会话状态是**桌面会话**的跨轮状态：手机没有 `session_state` 工具，传空串
        // （不能让它以为自己能改一份改不动的状态；也避免 kit 缓存跟着状态抖动）。
        "",
        false,
        // kit 是"取那一刻"的工件：本次请求带没带图由发起 Run 的那一端在请求轮里如实说明
        false,
        model_sees_images,
        nsfw,
    );
    // ① 手机与桌面**同一份拆分**：`systemPrompt` 仍是完整的正文（老客户端照旧整段塞进
    // 系统轮，行为不变、记忆一句不少），`systemPromptTail` 是它的**后缀**，
    // 新客户端据此把它挪到历史之后（见 `android/.../HarnessRunner.kt`）。
    let system_prompt_tail = rendered.volatile.clone();
    let system_prompt = rendered.full();

    let models = models_json(state, provider_override)?;

    Ok(RunKitDto {
        kit_version,
        schema_version: SCHEMA_VERSION,
        system_prompt,
        system_prompt_tail,
        prompt_version: nsfw_prompt::PROMPT_VERSION.to_string(),
        nsfw_enabled: nsfw,
        tools: parts.tools_array,
        untrusted_banner: parts.signature.untrusted_banner,
        title_instruction: nsfw_prompt::TITLE_INSTRUCTION.to_string(),
        continue_instruction: nsfw_prompt::CONTINUE_INSTRUCTION.to_string(),
        models,
        inline_budget: InlineBudgetDto {
            per_image_bytes: MAX_INLINE_BYTES,
            total_bytes: MAX_TOTAL_BYTES,
        },
    })
}

/// 环境头用的 provider 摘要（只要显示名与协议 —— 与 Kotlin `AiProviderDto` 无关）。
struct ProviderBrief {
    id: String,
    display_name: String,
    api: String,
}

/// Provider / 模型解析：显式覆盖 → 校验存在性（**不静默回落**）；缺省 → 第一个启用的 Provider。
///
/// 覆盖值在库里不存在 / 没启用时回 `400 CONFIG_ERROR`（信封是 `{error, detail}`）——
/// 静默回落会让手机拿着一份"提示词里写的模型和它要用的不一样"的 kit 还不自知。
fn resolve_provider_model(
    state: &AppState,
    provider_override: Option<&str>,
    model_override: Option<&str>,
) -> Result<(ProviderBrief, String), ApiError> {
    let providers = enabled_providers(state)?;

    let provider: Option<ProviderBrief> =
        match provider_override.map(str::trim).filter(|s| !s.is_empty()) {
            Some(id) => Some(providers.into_iter().find(|p| p.id == id).ok_or_else(|| {
                ApiError::ai(
                    "CONFIG_ERROR",
                    format!("run-kit：Provider 不存在或未启用: {id}"),
                )
            })?),
            None => providers.into_iter().next(),
        };

    let model_id = match model_override.map(str::trim).filter(|s| !s.is_empty()) {
        Some(model) => {
            let p = provider.as_ref().ok_or_else(|| {
                ApiError::ai(
                    "CONFIG_ERROR",
                    "run-kit：指定了 modelId 但没有任何可用 Provider",
                )
            })?;
            let exists = models_of(state, &p.id)?.iter().any(|m| m.0 == model);
            if !exists {
                return Err(ApiError::ai(
                    "CONFIG_ERROR",
                    format!("run-kit：模型不存在或未启用: {}/{model}", p.id),
                ));
            }
            model.to_string()
        }
        None => match provider.as_ref() {
            Some(p) => models_of(state, &p.id)?
                .into_iter()
                .next()
                .map(|m| m.0)
                .unwrap_or_default(),
            None => String::new(),
        },
    };

    // 一台还没配过 Provider 的机器也要能吐出形状完整的 kit（内容如实写"未配置"）
    let provider = provider.unwrap_or(ProviderBrief {
        id: "unconfigured".into(),
        display_name: "未配置 Provider".into(),
        api: "none".into(),
    });
    Ok((provider, model_id))
}

/// 启用的 provider（顺序照抄 Kotlin `AiRepo.listProviders`：`ORDER BY display_name, id`）。
fn enabled_providers(state: &AppState) -> Result<Vec<ProviderBrief>, ApiError> {
    state.with(|conn| {
        let mut stmt = conn.prepare(
            "SELECT id, display_name, api FROM ai_providers WHERE enabled = 1 ORDER BY display_name, id",
        )?;
        let rows = stmt
            .query_map([], |row| {
                Ok(ProviderBrief { id: row.get(0)?, display_name: row.get(1)?, api: row.get(2)? })
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(rows)
    })
}

/// 某个 provider 下启用的模型（顺序照抄 Kotlin `AiRepo.listModels`：`ORDER BY display_name, model_id`）。
///
/// 返回 `(model_id, DTO)`；DTO 是 run-kit 专用的形状（**不含密钥**，连 `credentialRef` 都不带）。
fn models_of(state: &AppState, provider_id: &str) -> Result<Vec<(String, Value)>, ApiError> {
    let rows = state.with(|conn| {
        let mut stmt = conn.prepare(
            "SELECT * FROM ai_models WHERE provider_id = ?1 AND enabled = 1 ORDER BY display_name, model_id",
        )?;
        let rows = stmt
            .query_map(rusqlite::params![provider_id], |row| {
                let dto = crate::ai::ai::model_from_row(row)?;
                Ok(dto)
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(rows)
    })?;
    Ok(rows
        .into_iter()
        .map(|m| (m.id.clone(), run_kit_model(&m)))
        .collect())
}

/// `models[]`：**绝不含密钥**（连 `credentialRef` 的名字都不带 —— 手机拿了没用还多漏一样）。
fn models_json(state: &AppState, provider_override: Option<&str>) -> Result<Vec<Value>, ApiError> {
    let providers: Vec<ProviderBrief> =
        match provider_override.map(str::trim).filter(|s| !s.is_empty()) {
            Some(id) => enabled_providers(state)?
                .into_iter()
                .filter(|p| p.id == id)
                .collect(),
            None => enabled_providers(state)?,
        };
    let mut out: Vec<Value> = Vec::new();
    for provider in providers {
        for (_, dto) in models_of(state, &provider.id)? {
            let mut object = dto;
            if let Value::Object(ref mut map) = object {
                map.insert(
                    "providerName".into(),
                    Value::String(provider.display_name.clone()),
                );
                map.insert("providerApi".into(), Value::String(provider.api.clone()));
                // 键序按 Kotlin 的插入序重排（canon 比较不在意，但读起来一致）
                map.insert("providerId".into(), Value::String(provider.id.clone()));
            }
            out.push(object);
        }
    }
    Ok(out)
}

/// 一个模型的 run-kit 形状（与 Kotlin `RunKit.modelsJson` 逐字段对照）。
///
/// 12 个键**永远在**（Kotlin 侧 `encodeDefaults = true`），5 个可空键**一个都不能自己冒出来**
/// （`explicitNulls = false`）—— 真库实测：`contextWindow` 2 条没有、`thinkingFormat` 11 条没有。
/// 防线：`ai_test.rs` 的 `run_kit_model_keys_follow_the_rows`。
fn run_kit_model(m: &crate::ai::ai::AiModelDto) -> Value {
    #[derive(Serialize)]
    #[serde(rename_all = "camelCase")]
    struct RunKitModel<'a> {
        provider_id: &'a str,
        provider_name: String,
        provider_api: String,
        model_id: &'a str,
        display_name: &'a str,
        input_modalities: &'a Vec<String>,
        attachment_transports: &'a std::collections::BTreeMap<String, Vec<String>>,
        tools: bool,
        parallel_tools: bool,
        reasoning: bool,
        thinking_efforts: &'a std::collections::BTreeMap<String, String>,
        #[serde(skip_serializing_if = "Option::is_none")]
        thinking_format: Option<&'a str>,
        #[serde(skip_serializing_if = "Option::is_none")]
        context_window: Option<i64>,
        #[serde(skip_serializing_if = "Option::is_none")]
        max_output_tokens: Option<i64>,
        #[serde(skip_serializing_if = "Option::is_none")]
        max_attachment_bytes: Option<i64>,
        #[serde(skip_serializing_if = "Option::is_none")]
        max_attachment_count: Option<i64>,
        capability_source: &'a str,
    }
    // ⚠ providerName / providerApi 要由调用方回填（这里先留空，见 `models_json`）：
    // 用一个可变的 Map 保证"回填"这件事不会漏。
    let dto = RunKitModel {
        provider_id: &m.provider_id,
        provider_name: String::new(),
        provider_api: String::new(),
        model_id: &m.id,
        display_name: &m.display_name,
        input_modalities: &m.input_modalities,
        attachment_transports: &m.attachment_transports,
        tools: m.tools,
        parallel_tools: m.parallel_tools,
        reasoning: m.reasoning,
        thinking_efforts: &m.thinking_efforts,
        thinking_format: m.thinking_format.as_deref(),
        context_window: m.context_window,
        max_output_tokens: m.max_output_tokens,
        max_attachment_bytes: m.max_attachment_bytes,
        max_attachment_count: m.max_attachment_count,
        capability_source: &m.capability_source,
    };
    serde_json::to_value(&dto).unwrap_or(Value::Null)
}

#[cfg(test)]
mod tests;
