//! 提问卡选项**指向库里已录入的记录**（2026-12-20）。
//!
//! 模型在 `ask_user_question` / `ask_follow_up` 的选项里写
//! `{"card":{"kind":"style_card","id":5}}` 时，由这里按 id **现查本机库**并做成一张
//! 只读快照。只认库里真实存在的记录：
//!   * 不采信模型传来的名字 / 正文（那会变成"凭印象编一张卡"）；
//!   * 查不到 / kind 不认识一律报 `INVALID_ARGUMENT`，让模型照工具结果改参数；
//!   * 快照在**提问那一刻**落进 `ai_questions.option_cards_json` —— 之后卡被改 / 删，
//!     提问卡与历史里仍是当时那一版。
//!
//! 形状（所有 kind 共用一份，前端按 `sections` 直接画详情弹窗）：
//! ```jsonc
//! {
//!   "kind": "style_card", "id": 5, "title": "灰蓝·哑光细线 2.5D",
//!   "preview": "完整摘要正文（不截断）",
//!   "examples": [{ "id": 12, "kind": "IMAGE", "width": 1024, "height": 1536,
//!                  "thumbUrl": "/api/media/12/thumb", "fileUrl": "/api/media/12/file",
//!                  "nsfw": false }],
//!   "thumbUrl": "/api/media/12/thumb", "thumbKind": "IMAGE", "nsfw": false,
//!   "sections": [{ "label": "正面提示词", "value": "…" }]
//! }
//! ```
//! 可空键整个不出现（与库里其他接口同一约定）；`sections` 总是数组（可为空）。
//! 顶层 `thumbUrl` / `thumbKind` / `nsfw` / `width` / `height` 是首张示例的兼容镜像，
//! 新界面统一读 `examples`（多张示例、每张自己的宽高与 NSFW 标记）。
//!
//! **不截断正文**（2026-12-20 用户：“需要展示全文，像这样粗暴地用省略号截断是极其
//! 不负责任的”）：卡片正面 / 负面提示词、预设正文与参数、工作流说明 / 槽位 / 旋钮 /
//! 缺口 / 警告、备注都原样给出；库里记录的字段上限已由各自写入通道把关，快照这里
//! 不再做二次裁剪，也不输出省略号。

use serde_json::{json, Map, Value};

use crate::library::cards::{self, CardKind};
use crate::tools::tools::ToolFailure;
use crate::web::routes::AppState;

fn invalid(message: impl Into<String>) -> ToolFailure {
    ToolFailure::new("INVALID_ARGUMENT", message)
}

fn db_failure(error: crate::web::routes::ApiError) -> ToolFailure {
    ToolFailure::new("TOOL_ERROR", format!("读取本机库失败：{}", error.human()))
}

fn canonical_kind(raw: &str) -> Option<&'static str> {
    match raw.trim() {
        "character_card" | "character" => Some("character_card"),
        "style_card" | "style" => Some("style_card"),
        "regular_preset" | "preset" | "prompt" => Some("regular_preset"),
        "workflow" | "workflow_recipe" | "recipe" => Some("workflow"),
        "gallery_media" | "media" | "gallery" => Some("gallery_media"),
        _ => None,
    }
}

const KINDS_HINT: &str = "character_card、style_card、regular_preset、workflow、gallery_media";

fn push_section(sections: &mut Vec<Value>, label: &str, value: impl Into<String>) {
    let value = value.into();
    if value.trim().is_empty() {
        return;
    }
    sections.push(json!({ "label": label, "value": value }));
}

/// 把一条可展示的媒体做成快照里的示例项。
///
/// 图片走 `/thumb`、视频走 `/poster`（`/thumb` 对视频回 204）；音频没有封面也保留
/// 这一项，界面按种类画占位图标。宽高取库里的真实尺寸，界面按它算容器比例，
/// **不再压成 1:1 方块**。
fn example_entry(
    id: i64,
    kind: &str,
    title: &str,
    width: Option<i64>,
    height: Option<i64>,
    nsfw: bool,
) -> Value {
    let upper = kind.trim().to_ascii_uppercase();
    let thumb_url = match upper.as_str() {
        "IMAGE" => Some(format!("/api/media/{id}/thumb")),
        "VIDEO" => Some(format!("/api/media/{id}/poster")),
        _ => None,
    };
    let mut out = Map::new();
    out.insert("id".into(), json!(id));
    out.insert(
        "kind".into(),
        json!(if upper.is_empty() { "IMAGE" } else { &upper }),
    );
    let title = title.trim();
    if !title.is_empty() {
        out.insert("title".into(), json!(title));
    }
    if let Some(w) = width {
        out.insert("width".into(), json!(w));
    }
    if let Some(h) = height {
        out.insert("height".into(), json!(h));
    }
    out.insert("nsfw".into(), json!(nsfw));
    if let Some(url) = thumb_url {
        out.insert("thumbUrl".into(), json!(url));
    }
    out.insert("fileUrl".into(), json!(format!("/api/media/{id}/file")));
    Value::Object(out)
}

fn snapshot(
    kind: &'static str,
    id: i64,
    title: String,
    preview: String,
    examples: Vec<Value>,
    sections: Vec<Value>,
) -> Value {
    let mut out = Map::new();
    out.insert("kind".into(), json!(kind));
    out.insert("id".into(), json!(id));
    out.insert("title".into(), json!(title));
    out.insert("preview".into(), json!(preview));
    if let Some(first) = examples.first() {
        if let Some(url) = first.get("thumbUrl").and_then(Value::as_str) {
            out.insert("thumbUrl".into(), json!(url));
        }
        if let Some(kind) = first.get("kind").and_then(Value::as_str) {
            out.insert("thumbKind".into(), json!(kind));
        }
        if first.get("nsfw").and_then(Value::as_bool) == Some(true) {
            out.insert("nsfw".into(), json!(true));
        }
        if let Some(width) = first.get("width") {
            out.insert("width".into(), width.clone());
        }
        if let Some(height) = first.get("height") {
            out.insert("height".into(), height.clone());
        }
    }
    out.insert("examples".into(), Value::Array(examples));
    out.insert("sections".into(), Value::Array(sections));
    Value::Object(out)
}

/// 解析一个选项的 `card` 引用并返回只读快照。
///
/// `label` 用于错误信息（例如「第 2 个选项」），让模型能直接定位并改参数。
pub fn resolve(state: &AppState, raw: &Value, label: &str) -> Result<Value, ToolFailure> {
    let Some(obj) = raw.as_object() else {
        return Err(invalid(format!(
            "{label} 的 card 要写成 {{\"kind\":\"style_card\",\"id\":5}} 这样的对象"
        )));
    };
    let raw_kind = obj
        .get("kind")
        .and_then(Value::as_str)
        .map(str::trim)
        .unwrap_or_default();
    let Some(kind) = canonical_kind(raw_kind) else {
        return Err(invalid(format!(
            "{label} 的 card.kind 不认识：「{raw_kind}」；可选：{KINDS_HINT}"
        )));
    };
    let Some(id) = obj.get("id").and_then(Value::as_i64).filter(|id| *id > 0) else {
        return Err(invalid(format!(
            "{label} 的 card.id 要是正整数（库里记录的真实 id；先用搜索工具查到它）"
        )));
    };
    match kind {
        "character_card" => card_snapshot(state, CardKind::Character, kind, id, label),
        "style_card" => card_snapshot(state, CardKind::Style, kind, id, label),
        "regular_preset" => preset_snapshot(state, id, label),
        "workflow" => workflow_snapshot(state, id, label),
        "gallery_media" => media_snapshot(state, id, label),
        _ => Err(invalid(format!("{label} 的 card.kind 不支持：{kind}"))),
    }
}

fn card_snapshot(
    state: &AppState,
    card_kind: CardKind,
    wire_kind: &'static str,
    id: i64,
    label: &str,
) -> Result<Value, ToolFailure> {
    let loaded = state
        .with(|conn| {
            let Some(card) = cards::get(conn, card_kind, id)? else {
                return Ok(None);
            };
            let examples = cards::list_examples(conn, card_kind, id)?;
            Ok(Some((card, examples)))
        })
        .map_err(db_failure)?;
    let Some((card, examples)) = loaded else {
        return Err(invalid(format!(
            "{label} 指向的{} id={id} 在库里不存在；先用 {} 查真实 id",
            card_kind.label(),
            card_kind.search_tool()
        )));
    };
    let name = card.name.trim();
    let title = if name.is_empty() {
        format!("{} #{id}", card_kind.label())
    } else {
        name.to_string()
    };
    let prompt = card.prompt.as_deref().unwrap_or_default().trim();
    let negative = card.negative.as_deref().unwrap_or_default().trim();
    let teaser = if !prompt.is_empty() {
        prompt
    } else if !negative.is_empty() {
        negative
    } else {
        "（这张卡没有正面提示词）"
    };
    let mut sections = Vec::new();
    push_section(
        &mut sections,
        "正面提示词",
        if prompt.is_empty() {
            "（空）".to_string()
        } else {
            prompt.to_string()
        },
    );
    if !negative.is_empty() {
        push_section(&mut sections, "负面提示词", negative.to_string());
    }
    if !examples.is_empty() {
        push_section(&mut sections, "示例产物", format!("{} 张", examples.len()));
    }
    if let Some(updated) = card.updated_at.as_deref().filter(|v| !v.is_empty()) {
        push_section(&mut sections, "更新时间", updated.to_string());
    }
    let example_items: Vec<Value> = examples
        .iter()
        .map(|example| {
            example_entry(
                example.id,
                &example.kind,
                example.display_name(),
                example.width,
                example.height,
                example.nsfw,
            )
        })
        .collect();
    Ok(snapshot(
        wire_kind,
        id,
        title,
        teaser.to_string(),
        example_items,
        sections,
    ))
}

fn preset_snapshot(state: &AppState, id: i64, label: &str) -> Result<Value, ToolFailure> {
    let prompt = crate::web::routes::get_prompt_dto(state, id).map_err(|error| {
        invalid(format!(
            "{label} 指向的常规预设 id={id} 在库里不存在或读不出来（{}）；先用 search_prompts 查真实 id",
            error.human()
        ))
    })?;
    let title = if prompt.title.trim().is_empty() {
        format!("常规预设 #{id}")
    } else {
        prompt.title.trim().to_string()
    };
    let positive = prompt.positive_prompt.trim();
    let preview = if positive.is_empty() {
        "（没有正面提示词）".to_string()
    } else {
        positive.to_string()
    };
    let mut sections = Vec::new();
    push_section(
        &mut sections,
        "正面提示词",
        if positive.is_empty() {
            "（空）".to_string()
        } else {
            positive.to_string()
        },
    );
    if let Some(negative) = prompt
        .negative_prompt
        .as_deref()
        .map(str::trim)
        .filter(|v| !v.is_empty())
    {
        push_section(&mut sections, "负面提示词", negative.to_string());
    }
    let mut params = Vec::new();
    params.push(format!("类型 {}", prompt.kind));
    if let Some(checkpoint) = prompt
        .checkpoint
        .as_deref()
        .filter(|v| !v.trim().is_empty())
    {
        params.push(format!("底模 {checkpoint}"));
    }
    if let Some(sampler) = prompt.sampler.as_deref().filter(|v| !v.trim().is_empty()) {
        params.push(format!("采样器 {sampler}"));
    }
    if let Some(scheduler) = prompt.scheduler.as_deref().filter(|v| !v.trim().is_empty()) {
        params.push(format!("调度器 {scheduler}"));
    }
    if let Some(steps) = prompt.steps {
        params.push(format!("steps {steps}"));
    }
    if let Some(cfg) = prompt.cfg_scale {
        params.push(format!("cfg {cfg}"));
    }
    if let (Some(w), Some(h)) = (prompt.width, prompt.height) {
        params.push(format!("尺寸 {w}×{h}"));
    }
    if let Some(seed) = prompt.seed {
        params.push(format!("seed {seed}"));
    }
    if let Some(batch) = prompt.batch_size {
        params.push(format!("批量 {batch}"));
    }
    if !prompt.loras.is_empty() {
        let loras = prompt
            .loras
            .iter()
            .map(|l| format!("{}@{}", l.name, l.weight))
            .collect::<Vec<_>>()
            .join("、");
        params.push(format!("LoRA {loras}"));
    }
    push_section(&mut sections, "参数", params.join(" · "));
    push_section(
        &mut sections,
        "绑定工作流",
        if prompt.has_workflow {
            format!("已绑定（promptId={id}，可按这条预设的工作流提交）")
        } else {
            "未绑定工作流".to_string()
        },
    );
    push_section(
        &mut sections,
        "AI 编辑权限",
        if prompt.locked {
            "锁定（只读）"
        } else {
            "已解锁（可以修改）"
        },
    );
    if let Some(notes) = prompt
        .notes
        .as_deref()
        .map(str::trim)
        .filter(|v| !v.is_empty())
    {
        push_section(&mut sections, "备注", notes.to_string());
    }
    // 预设的关联产物（与预设详情页同一条口径 `media_of_preset`）：按下标顺序作为
    // 示例图。最多取 24 张（与卡片示例上限同一档）；其余仍在预设详情页里看。
    let example_items = preset_examples(state, id).map_err(db_failure)?;
    Ok(snapshot(
        "regular_preset",
        id,
        title,
        preview,
        example_items,
        sections,
    ))
}

fn preset_examples(state: &AppState, id: i64) -> Result<Vec<Value>, crate::web::routes::ApiError> {
    let media = crate::media::media::list_by_ids(state, &preset_example_ids(state, id)?)?;
    Ok(media
        .iter()
        .map(|item| {
            example_entry(
                item.id,
                &item.kind,
                if item.title.trim().is_empty() {
                    &item.original_name
                } else {
                    &item.title
                },
                item.width,
                item.height,
                item.nsfw,
            )
        })
        .collect())
}

fn preset_example_ids(state: &AppState, id: i64) -> Result<Vec<i64>, crate::web::routes::ApiError> {
    const MAX_PRESET_EXAMPLES: usize = 24;
    state.with(|conn| {
        let mut ids = match crate::media::collection::media_of_preset(conn, id) {
            Ok(ids) => ids,
            Err(crate::library::repo::WriteError::NotFound) => Vec::new(),
            Err(error) => {
                return Err(rusqlite::Error::ToSqlConversionFailure(Box::new(
                    std::io::Error::other(error.to_string()),
                )))
            }
        };
        ids.truncate(MAX_PRESET_EXAMPLES);
        Ok(ids)
    })
}

fn task_label(task: &str) -> &'static str {
    match task {
        "t2i" => "文生图",
        "i2i" => "图生图",
        "edit" => "图像编辑",
        "inpaint" => "局部重绘",
        "upscale" => "放大",
        "video" => "视频",
        "audio" => "音频",
        _ => "未分类",
    }
}

fn workflow_snapshot(state: &AppState, id: i64, label: &str) -> Result<Value, ToolFailure> {
    let row = state
        .with(|conn| crate::workflow::workflow_recipe::get(conn, id))
        .map_err(db_failure)?;
    let Some(recipe) = row else {
        return Err(invalid(format!(
            "{label} 指向的工作流配方 id={id} 在库里不存在；先用 comfy_list_recipes 查真实 id"
        )));
    };
    let title = if recipe.name.trim().is_empty() {
        format!("工作流 #{id}")
    } else {
        recipe.name.trim().to_string()
    };
    let knobs = recipe.knobs.as_array().cloned().unwrap_or_default();
    let slots = recipe.slots.as_array().cloned().unwrap_or_default();
    let mut preview_parts = vec![
        task_label(&recipe.task).to_string(),
        format!("{} 个节点", recipe.node_count),
        format!("{} 个旋钮", knobs.len()),
    ];
    if !recipe.complete {
        preview_parts.push("骨架有缺口".to_string());
    }
    let mut sections = Vec::new();
    if let Some(notes) = recipe
        .notes
        .as_deref()
        .map(str::trim)
        .filter(|v| !v.is_empty())
    {
        push_section(&mut sections, "说明", notes.to_string());
    }
    push_section(
        &mut sections,
        "任务",
        format!("{}（{}）", task_label(&recipe.task), recipe.task),
    );
    push_section(
        &mut sections,
        "结构",
        format!(
            "节点 {} · 节点类 {} · 图片输入 {} · 遮罩 {} · 骨架{}",
            recipe.node_count,
            recipe.class_count,
            recipe.image_inputs,
            if recipe.has_mask { "有" } else { "无" },
            if recipe.complete {
                "完整"
            } else {
                "有缺口，别当完整骨架用"
            },
        ),
    );
    push_section(&mut sections, "骨架指纹", recipe.skeleton_hash.clone());
    if !slots.is_empty() {
        let lines: Vec<String> = slots
            .iter()
            .map(|slot| {
                let role = slot.get("role").and_then(Value::as_str).unwrap_or("?");
                let file = slot.get("fileName").and_then(Value::as_str).unwrap_or("?");
                let key = slot
                    .get("overrideKey")
                    .and_then(Value::as_str)
                    .unwrap_or("?");
                format!("{role}：{file}（{key}）")
            })
            .collect();
        push_section(&mut sections, "模型槽位", lines.join("\n"));
    }
    if !knobs.is_empty() {
        let lines: Vec<String> = knobs
            .iter()
            .map(|knob| {
                let node = knob.get("nodeId").and_then(Value::as_str).unwrap_or("?");
                let input = knob.get("inputName").and_then(Value::as_str).unwrap_or("?");
                let class = knob.get("classType").and_then(Value::as_str).unwrap_or("?");
                let value = knob.get("value").and_then(Value::as_str).unwrap_or("");
                format!("{node}.{input}（{class}）= {value}")
            })
            .collect();
        push_section(&mut sections, "可调旋钮", lines.join("\n"));
    }
    if !recipe.gaps.is_empty() {
        let lines: Vec<String> = recipe
            .gaps
            .iter()
            .map(|g| g.clone())
            .collect();
        push_section(&mut sections, "缺口", lines.join("\n"));
    }
    if !recipe.warnings.is_empty() {
        let lines: Vec<String> = recipe
            .warnings
            .iter()
            .map(|w| w.clone())
            .collect();
        push_section(&mut sections, "警告", lines.join("\n"));
    }
    let mut source = Vec::new();
    if let Some(source_ref) = recipe.source_ref.as_deref().filter(|v| !v.is_empty()) {
        source.push(source_ref.to_string());
    }
    if let Some(path) = recipe.source_path.as_deref().filter(|v| !v.is_empty()) {
        source.push(path.to_string());
    }
    if !source.is_empty() {
        push_section(&mut sections, "来源", source.join("\n"));
    }
    Ok(snapshot(
        "workflow",
        id,
        title,
        preview_parts.join(" · "),
        Vec::new(),
        sections,
    ))
}

fn media_snapshot(state: &AppState, id: i64, label: &str) -> Result<Value, ToolFailure> {
    let media = crate::media::media::get(state, id).map_err(|error| {
        invalid(format!(
            "{label} 指向的画廊产物 id={id} 在库里不存在或读不出来（{}）；先用 comfy_view_outputs 查真实 id",
            error.human()
        ))
    })?;
    let kind_upper = media.kind.to_ascii_uppercase();
    let kind_label = match kind_upper.as_str() {
        "IMAGE" => "图片",
        "VIDEO" => "视频",
        "AUDIO" => "音频",
        _ => "产物",
    };
    let title = {
        let title = media.title.trim();
        let original = media.original_name.trim();
        if !title.is_empty() {
            title.to_string()
        } else if !original.is_empty() {
            original.to_string()
        } else {
            format!("#{id}")
        }
    };
    let mut preview_parts = vec![kind_label.to_string()];
    if let (Some(w), Some(h)) = (media.width, media.height) {
        preview_parts.push(format!("{w}×{h}"));
    }
    if !media.original_name.trim().is_empty() && media.original_name.trim() != title {
        preview_parts.push(media.original_name.trim().to_string());
    }
    let mut sections = Vec::new();
    push_section(&mut sections, "类型", kind_label);
    if !media.original_name.trim().is_empty() {
        push_section(&mut sections, "原文件名", media.original_name.trim());
    }
    if let (Some(w), Some(h)) = (media.width, media.height) {
        push_section(&mut sections, "尺寸", format!("{w}×{h}"));
    }
    if let Some(duration) = media.duration_ms {
        push_section(&mut sections, "时长", format!("{} 毫秒", duration));
    }
    push_section(&mut sections, "编号", format!("#{id}"));
    if let Some(created) = media.created_at.as_deref().filter(|v| !v.is_empty()) {
        push_section(&mut sections, "创建时间", created);
    }
    if let Some(notes) = media
        .notes
        .as_deref()
        .map(str::trim)
        .filter(|v| !v.is_empty())
    {
        push_section(&mut sections, "备注", notes.to_string());
    }
    let example_items = vec![example_entry(
        id,
        &kind_upper,
        &title,
        media.width,
        media.height,
        media.nsfw,
    )];
    Ok(snapshot(
        "gallery_media",
        id,
        title,
        preview_parts.join(" · "),
        example_items,
        sections,
    ))
}
