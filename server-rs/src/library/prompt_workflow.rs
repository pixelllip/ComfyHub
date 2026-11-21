//! 常规预设绑定工作流（2026-11-19）。
//!
//! # 为什么要有这一层
//!
//! 以前预设只有"提示词 + 生成参数"：从产物「存为预设」走的是
//! `source.copyWith(id: 0)`，`workflow_json` / `source_ref` 两列都被丢掉，
//! 于是 `@` 面板里的「直接用它的工作流」永远置灰 —— 那个选项依赖预设自己
//! 存着工作流原文（`workflow_json`）与可提交的 API 图（`source_ref` → `capture_runs.raw`）。
//!
//! 这里把"一条工作流怎么绑定到预设上"收成两个入口：
//!
//! | 入口 | 用在哪 |
//! | --- | --- |
//! | [`from_text`] | 新建 / 编辑预设时导入一份 `.json`（界面格式或 API 格式） |
//! | [`from_prompt`] | 从产物「存为预设」时，把原提示词的工作流一起带过来 |
//!
//! 两条路都产出同一个 [`Binding`]：**工作流原文 + `source_ref` + 必要时新写一条
//! `capture_runs`**。写入在调用方的同一个写事务里完成（[`Binding::ensure_run`]），
//! 不会出现"预设存了、工作流没进去"的半截状态。
//!
//! # 界面格式要 ComfyUI 在线
//!
//! `widgets_values` 只有位置、没有参数名，转成能提交的 API 图必须问 ComfyUI
//! `/object_info`（与 `workflow_load` 同一条结论）。连不上就**明确报错**，不猜着转：
//! 猜出来的图提交上去只会得到一句无有效线索的 400。

use rusqlite::params;
use serde_json::{json, Map, Value};
use sha2::{Digest, Sha256};

use crate::web::routes::{ApiError, AppState};
use crate::workflow::workflow_convert::{is_node_graph, is_ui_workflow, to_api_graph};

/// 一份工作流原文的上限（与 `workflow_load::MAX_WORKFLOW_FILE_BYTES` 对齐）。
pub const MAX_WORKFLOW_TEXT_BYTES: usize = 32 * 1024 * 1024;

/// 绑定结果。
#[derive(Debug, Clone, PartialEq)]
pub struct Binding {
    /// 存进 `prompts.workflow_json` 的原文（界面格式存界面格式，API 格式存 API 格式）。
    pub workflow_json: String,
    /// 存进 `prompts.source_ref`；`prompt_api_graph` 按它去 `capture_runs.raw` 取图。
    pub source_ref: String,
    pub run_key: String,
    /// `Some` = 这条运行还不存在，要在同一个写事务里补一行；
    /// `None` = 直接复用了源预设已有的 `source_ref`。
    pub raw: Option<String>,
}

impl Binding {
    /// 在**调用方的写事务**里补 `capture_runs` 行（已有同 `run_key` 时什么都不做）。
    ///
    /// 这一步必须与 `prompts` 的写入同事务：分开写的话，中间崩一次就会留下
    /// "预设说有工作流、按它去提交却读不到图"的假状态。
    pub fn ensure_run(&self, tx: &rusqlite::Connection) -> rusqlite::Result<()> {
        let Some(raw) = &self.raw else { return Ok(()) };
        tx.execute(
            "INSERT OR IGNORE INTO capture_runs
               (run_key, source, submitted_by, status, media_count, raw)
             VALUES (?1, 'ComfyUI-File', 'ComfyHub', 'success', 0, ?2)",
            params![self.run_key, raw],
        )?;
        Ok(())
    }
}

/// 从一份工作流 JSON 原文解析出可绑定的东西。
///
/// 认两种格式（判据与 `workflow_load` 共用 `workflow_convert` 那一份）：
/// * API 格式节点图 —— 原样用作可提交图；
/// * 界面格式（带 `nodes`）—— 问 `/object_info` 转换后用作可提交图。
pub async fn from_text(state: &AppState, text: &str) -> Result<Binding, ApiError> {
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return Err(ApiError::bad_request("工作流 JSON 是空的"));
    }
    if trimmed.len() > MAX_WORKFLOW_TEXT_BYTES {
        return Err(ApiError::bad_request(format!(
            "工作流 JSON 太大（{} MB，上限 {} MB）",
            trimmed.len() / 1024 / 1024,
            MAX_WORKFLOW_TEXT_BYTES / 1024 / 1024
        )));
    }
    let root = serde_json::from_str::<Value>(trimmed)
        .ok()
        .and_then(|value| value.as_object().cloned())
        .ok_or_else(|| {
            ApiError::bad_request(
                "这份文件不是 ComfyUI 工作流 JSON（解析失败）。\
                 需要 ComfyUI 保存的工作流文件（含 nodes / links），或「导出（API）」得到的节点图。",
            )
        })?;

    let api_format = is_node_graph(&root);
    let ui_format = !api_format && is_ui_workflow(&root);
    if !api_format && !ui_format {
        return Err(ApiError::bad_request(
            "这份 JSON 既不是 API 格式节点图，也不是界面格式工作流（没有 nodes / links）",
        ));
    }

    let api_graph: Map<String, Value> = if api_format {
        root
    } else {
        let object_info = crate::workflow::workflow_recipe::object_info_of(state)
            .await
            .ok_or_else(|| {
                ApiError::bad_request(
                    "这是界面格式工作流，转换需要问 ComfyUI 要节点定义（/object_info），但现在连不上 ComfyUI。\
                     先启动 ComfyUI 再导入；或者在 ComfyUI 里用「工作流菜单 → 导出（API）」存成 API 格式再导入。",
                )
            })?;
        let converted = to_api_graph(&root, object_info.as_ref(), true).map_err(|message| {
            ApiError::bad_request(format!("转换工作流失败：{message}"))
        })?;
        if !converted.unsupported_nodes.is_empty() {
            return Err(ApiError::bad_request(format!(
                "这条工作流用了 ComfyUI 前端才有的节点，服务端没法等价转换：{}。\
                 请改用「导出（API）」得到的节点图。",
                converted
                    .unsupported_nodes
                    .join("、")
                    .chars()
                    .take(400)
                    .collect::<String>()
            )));
        }
        if converted.graph.is_empty() {
            return Err(ApiError::bad_request("转换之后一个可提交的节点都没有"));
        }
        converted.graph
    };

    let sha = sha256_hex(trimmed.as_bytes());
    let run_key = format!("preset:{sha}");
    let raw = json!({ "prompt": Value::Object(api_graph) }).to_string();
    Ok(Binding {
        workflow_json: trimmed.to_string(),
        source_ref: run_key.clone(),
        run_key,
        raw: Some(raw),
    })
}

/// 从一条**已有预设 / 捕获提示词**复制工作流绑定。
///
/// 返回 `None` 只表示"源本来就没有工作流"（不是错误）：从产物存预设时，
/// 那条老产物可能确实没被捕获到工作流，预设照常建，只是没有工作流。
pub async fn from_prompt(state: &AppState, prompt_id: i64) -> Result<Option<Binding>, ApiError> {
    let row = state.with(|conn| {
        use rusqlite::OptionalExtension;
        conn.query_row(
            "SELECT workflow_json, source_ref FROM prompts WHERE id = ?1",
            params![prompt_id],
            |row| {
                Ok((
                    row.get::<_, Option<String>>(0)?,
                    row.get::<_, Option<String>>(1)?,
                ))
            },
        )
        .optional()
    })?;
    let Some((workflow_json, source_ref)) = row else {
        return Err(ApiError::not_found(format!("提示词 {prompt_id} 不存在")));
    };
    let workflow_json = workflow_json
        .map(|text| text.trim().to_string())
        .filter(|text| !text.is_empty());

    // ① 源已经有可提交的 API 图：直接复用那条运行，不重新转换。
    if let Some(source_ref) = source_ref
        .map(|text| text.trim().to_string())
        .filter(|text| !text.is_empty())
    {
        let raw = state.with(|conn| {
            use rusqlite::OptionalExtension;
            conn.query_row(
                "SELECT raw FROM capture_runs WHERE run_key = ?1",
                params![source_ref],
                |row| row.get::<_, Option<String>>(0),
            )
            .optional()
            .map(|found| found.flatten())
        })?;
        if let Some(raw) = raw.filter(|text| !text.trim().is_empty()) {
            // 源没有存原文时，用 API 图当"工作流原文"：至少「查看工作流」能看到真实节点，
            // 也好过让一条明明能提交的预设显示成"没有工作流"。
            let workflow_json = workflow_json.unwrap_or_else(|| api_graph_text(&raw));
            return Ok(Some(Binding {
                workflow_json,
                source_ref: source_ref.clone(),
                run_key: source_ref,
                raw: None,
            }));
        }
    }

    // ② 只有原文：按导入同一条路解析（API 直接建图；界面格式要 ComfyUI 在线）。
    let Some(workflow_json) = workflow_json else {
        return Ok(None);
    };
    let binding = from_text(state, &workflow_json).await?;
    Ok(Some(Binding {
        workflow_json,
        source_ref: binding.source_ref,
        run_key: binding.run_key,
        raw: binding.raw,
    }))
}

/// 从 `capture_runs.raw` 里取出 API 图文本（取不到就退回 raw 原文）。
fn api_graph_text(raw: &str) -> String {
    let parsed = serde_json::from_str::<Value>(raw)
        .ok()
        .map(|entry| crate::comfy::capture::history::parse(&entry));
    match parsed.and_then(|parsed| parsed.graph) {
        Some(graph) => serde_json::to_string(&graph).unwrap_or_else(|_| raw.trim().to_string()),
        None => raw.trim().to_string(),
    }
}

fn sha256_hex(bytes: &[u8]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(bytes);
    hasher
        .finalize()
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect()
}
