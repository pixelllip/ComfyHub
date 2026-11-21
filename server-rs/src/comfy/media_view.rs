//! `comfy_view_outputs`：让模型**直接查看**在 ComfyUI 中生成的产物。
//!
//! 需求："能否让 AI 查看直接在 ComfyUI 中运行的产物（这样就不用
//! 在对话中重复发送图片了）？" —— 自动捕获早就把这些图收进画廊了，但模型手里只有
//! `mediaId` / 文件名，没有像素，于是只能照着提示词把画面"编"出来。
//!
//! 做法只有一步：读 `media_assets` 里最近的图片 → 返回 `referenceImages`（**与
//! `comfy_load_workflow` 同一个字段**）。执行器 [`crate::ai::reference_attach`] 会把它们
//! 缩到 ≤1024 长边、挂到工具结果之后的一条 `user` 轮上 —— 能力判据（模型声明图片模态 +
//! 协议支持 `inline_base64`）、每 Run 预算、按路径去重**全部复用那一份**，这里不另写一套。
//!
//! # 三条边界
//!
//! 1. **只读**：不写库、不复制文件、不碰 ComfyUI（所以出厂 `ALLOW`，也不吃 ComfyUI 查询额度）。
//! 2. **只附图片**：视频 / 音频没有 `inline_base64` 那条传输（附件协议同理），照实列出来
//!    但写明"这条看不了" —— 不许假装看到了。
//! 3. **自动捕获有延迟**：刚在 ComfyUI 里跑完的那一两张可能还没轮询入库。空结果要如实说
//!    "等几秒再试 / 确认自动捕获开着"，**绝不许**凭文件名编画面。
//!
//! # 局部裁切（`mediaId` + `region`，2026-11-21）
//!
//! 附给模型的缩图长边只有 1024，原图里只占一小块的元素（瞳色 / 发饰 / 花纹 / 手）在缩图里
//! 可能只剩几十像素，核对"这张卡的元素画出来没有"时只能猜。所以单看一条产物时可以带
//! `region`（归一化 `"x,y,w,h"`，0~1，左上角原点）：裁切在
//! [`crate::ai::reference_attach`] 的附图链路上做 —— **从原文件按原始分辨率裁**，那一块
//! 自己再缩到 ≤1024，等于让模型"放大看"。
//!
//! 裁图**不落盘**（只在内存里裁、附完就没了），所以这条工具仍然是只读的；框写错时报错，
//! **绝不退回整张图**（那会让模型以为自己看的是局部）。

use serde_json::{json, Value};

use crate::tools::tools::{ToolFailure, ToolOutcome};
use crate::web::routes::AppState;

/// 一次最多列几张。
///
/// 需求："应放开 AI 工作台查看产物的权限，不能只看前 x 张。" 此前上限 8、
/// 默认 3，而且**没有翻页** —— 比 8 张更早的产物只能靠 `mediaId` 盲猜。现在列表可以
/// 沿 `offset` 翻，上限放到 50；**看图预算没变**（[`crate::ai::reference_attach`]
/// 每次工具结果最多附 4 张），放开的是"能不能找到"而不是"一次塞多少像素"。
const MAX_LIMIT: i64 = 50;
/// 默认列几张（此前为 3，一次只能看到三张，无法浏览）。
const DEFAULT_LIMIT: i64 = 8;
/// 正文里提示词片段的截断长度（完整正文在库里，模型要写东西时用 `search_prompts`）。
const PROMPT_CLIP: usize = 240;

struct MediaRow {
    id: i64,
    kind: String,
    original_name: String,
    stored_name: String,
    width: Option<i64>,
    height: Option<i64>,
    created_at: Option<String>,
    source: Option<String>,
    /// 这一张属于哪条提示词（= 哪次捕获运行）
    prompt_id: Option<i64>,
    /// 那次运行的 `capture_runs.run_key`（可由 `comfy_get_run` 查真实参数）
    run_key: Option<String>,
    prompt_title: Option<String>,
    positive_prompt: Option<String>,
}

/// `comfy_view_outputs` 的实现。
///
/// 取哪一批：`mediaId`（单条）> `promptId`（一次运行的产物）> `collectionId`（一个集合）
/// > 全部；`limit` / `offset` 负责翻页（结果里回 `total` / `hasMore`）。
pub fn tool_view_outputs(state: &AppState, arguments: &Value) -> Result<ToolOutcome, ToolFailure> {
    let limit = arguments
        .get("limit")
        .and_then(Value::as_i64)
        .unwrap_or(DEFAULT_LIMIT)
        .clamp(1, MAX_LIMIT);
    let offset = arguments
        .get("offset")
        .and_then(Value::as_i64)
        .unwrap_or(0)
        .max(0);
    let media_id = arguments.get("mediaId").and_then(Value::as_i64);
    // 单条查询没有"页"的概念，offset 一律按 0 回（免得结果里回一个没生效的数字）
    let offset = if media_id.is_some() { 0 } else { offset };
    // id 只认正数：0 / 负数当"没传"（模型偶尔会填 0 表示"不指定"）
    let prompt_id = arguments
        .get("promptId")
        .and_then(Value::as_i64)
        .filter(|id| *id > 0);
    let collection_id = arguments
        .get("collectionId")
        .and_then(Value::as_i64)
        .filter(|id| *id > 0);

    // 局部裁切：只有"单看一条"才有意义（一页里裁哪张说不清），所以必须和 mediaId 一起给。
    // 归一化框在这里先校验一次：**框写错要当场报错**，不能等附图时静默不附。
    let region = match arguments
        .get("region")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|raw| !raw.is_empty())
    {
        Some(raw) => {
            if media_id.is_none() {
                return Err(ToolFailure::new(
                    "INVALID_ARGUMENT",
                    "region 必须和 mediaId 一起给：先不带 region 看一眼这一页，\
                     记下要细看的那张 mediaId，再只传 mediaId + region 裁那一块。",
                ));
            }
            let Some((x, y, w, h)) = crate::media::attachments::parse_region(raw) else {
                return Err(ToolFailure::new(
                    "INVALID_ARGUMENT",
                    format!(
                        "region 必须是 \"x,y,w,h\" 四个 0~1 的数（左上角原点，归一化）：收到「{raw}」\
                         —— 例如 0.4,0.1,0.2,0.15 表示从宽 40% / 高 10% 处裁 20%×15% 的一块。"
                    ),
                ));
            };
            Some((x, y, w, h))
        }
        None => None,
    };
    let region_text = region.map(|(x, y, w, h)| format!("{x:.3},{y:.3},{w:.3},{h:.3}"));

    let (rows, total) = load(state, media_id, prompt_id, collection_id, limit, offset)
        .map_err(|error| ToolFailure::new("INTERNAL", format!("读取画廊产物失败：{error:?}")))?;

    if rows.is_empty() {
        let text = if let Some(id) = media_id {
            format!(
                "画廊里没有 id={id} 的产物（可能已被删除，或 mediaId 写错了）。\
                 用不带 mediaId 的调用看最近产物；刚跑完的图通常要等几秒才被自动捕获入库。"
            )
        } else if offset > 0 {
            format!(
                "画廊里共 {total} 张图片产物，offset={offset} 这一页已经超出范围了。\
                 传小一点的 offset 再调一次（第一页不传 offset）。"
            )
        } else if let Some(id) = prompt_id {
            format!(
                "提示词 #{id} 名下还没有图片产物（可能这次运行没出图，或产物已经删掉了）。\
                 用不带 promptId 的调用看画廊里最近的产物。"
            )
        } else if let Some(id) = collection_id {
            format!(
                "集合 #{id} 里还没有图片产物（集合可能只含视频 / 音频，或者已经被删空）。\
                 用不带 collectionId 的调用看画廊里最近的产物。"
            )
        } else {
            "画廊里还没有图片产物。\n\
             可能的原因：① 刚在 ComfyUI 里跑完，自动捕获还没轮询到（通常几秒）；\
             ② 设置页里的「ComfyUI 自动捕获」没开；\
             ③ 产物还在 ComfyUI 的 output 目录、没入库。\n\
             这时**不要**猜画面内容 —— 可以请用户稍等再试，或直接从画廊拖一张图进对话。"
                .to_string()
        };
        return Ok(ToolOutcome::new(
            text,
            json!({
                "count": 0,
                "total": total,
                "offset": offset,
                "limit": limit,
                "hasMore": false,
                "region": region_text,
                "items": [],
                "referenceImages": [],
            }),
        ));
    }

    let mut text = String::new();
    if media_id.is_some() {
        text.push_str("画廊里的这一条产物（只读）：\n");
    } else {
        let end = offset + rows.len() as i64;
        let scope = match (prompt_id, collection_id) {
            (Some(id), _) => format!("（提示词 #{id}）"),
            (_, Some(id)) => format!("（集合 #{id}）"),
            _ => String::new(),
        };
        text.push_str(&format!(
            "画廊里第 {}-{} 张图片产物{scope}（共 {total} 张，新的在前）：\n",
            offset + 1,
            end
        ));
    }
    let mut items: Vec<Value> = Vec::new();
    let mut references: Vec<Value> = Vec::new();

    for row in &rows {
        let path = crate::media::media::resolve_media(state.media_dir(), &row.stored_name);
        let is_image = row.kind.eq_ignore_ascii_case("IMAGE");
        let size = match (row.width, row.height) {
            (Some(width), Some(height)) => format!("{width}×{height}"),
            _ => "尺寸未知".to_string(),
        };
        // **文件名在前**：用户只认画廊里那个名字，`#id` 只是 `comfy_view_outputs(mediaId=…)`
        // 的调用参数。2026-11-20 之前这里以 `#id` 开头、文件名另起一行，模型就照着
        // 对用户说"产物 #12"，用户完全对不上（"AI读到的是入库标签，用户只认识文件名"）。
        let name = if row.original_name.trim().is_empty() {
            format!("#{}", row.id)
        } else {
            format!("{}（#{}）", row.original_name, row.id)
        };
        text.push_str(&format!(
            "\n── {name}{} · {} · {}{}{}\n",
            row.prompt_title
                .as_deref()
                .filter(|t| !t.trim().is_empty())
                .map(|t| format!("「{}」", clip(t, 60)))
                .unwrap_or_default(),
            row.kind,
            size,
            row.source
                .as_deref()
                .filter(|s| !s.trim().is_empty())
                .map(|s| format!(" · 来源 {s}"))
                .unwrap_or_default(),
            row.created_at
                .as_deref()
                .filter(|c| !c.trim().is_empty())
                .map(|c| format!(" · {c}"))
                .unwrap_or_default(),
        ));
        // 2026-11-14：把"这张图是哪一跑"交回去。用户问"最新那张怎么跑的 / 人呢"时，
        // 模型以前只能凭自己上次提交的那份推（现场就是这么答错的）。有了 runKey，
        // 它就能 `comfy_get_run(runKey=…)` 读那一跑真实用的参数。
        if let Some(run_key) = row.run_key.as_deref().filter(|k| !k.trim().is_empty()) {
            text.push_str(&format!(
                "   runKey：{run_key}（要看这一跑的实际参数与提示词全文，用 comfy_get_run(runKey={run_key})）\n"
            ));
        }
        if let Some(prompt_id) = row.prompt_id {
            text.push_str(&format!("   提示词：#{prompt_id}\n"));
        }
        if let Some(prompt) = row
            .positive_prompt
            .as_deref()
            .map(str::trim)
            .filter(|p| !p.is_empty())
        {
            text.push_str(&format!("   正面提示词：{}\n", clip(prompt, PROMPT_CLIP)));
        }

        if is_image {
            match path.as_deref() {
                Some(path) => {
                    let path_text = path.to_string_lossy().to_string();
                    // 与 `comfy_load_workflow` 的 `referenceImages` 同一个形状；
                    // `label` 让执行器写"产物 #N"而不是"节点 N"。
                    // 带 `region` 时执行器**从原文件按原始分辨率裁那一块**再缩到 ≤1024 ——
                    // 缩过的整图里几十像素的细节，裁出来就能看清。
                    let mut reference = json!({
                        "nodeId": row.id.to_string(),
                        "label": format!("产物 #{}", row.id),
                        "file": row.original_name,
                        "path": path_text,
                        "exists": true,
                        "width": row.width,
                        "height": row.height,
                    });
                    if let Some(region) = &region_text {
                        reference["region"] = json!(region);
                        reference["label"] = json!(format!("产物 #{} 局部", row.id));
                    }
                    references.push(reference);
                    text.push_str("   路径：");
                    text.push_str(&path_text);
                    text.push('\n');
                    if let Some(region) = &region_text {
                        text.push_str(&format!(
                            "   这次附上的是这张图的**局部** x,y,w,h={region}（从原图裁，\
                             不是整张）：核对小元素更清楚；要看整体就不带 region 再调一次。\n"
                        ));
                    }
                }
                None => {
                    if region.is_some() {
                        return Err(ToolFailure::new(
                            "NOT_FOUND",
                            format!(
                                "{} 的文件已不在 storage 里，没法裁切；请用户重新导入这张图，\
                                 或者换一条还能看到的产物。",
                                row.original_name
                            ),
                        ));
                    }
                    text.push_str("   （文件已不在 storage 里，没法附给模型）\n");
                }
            }
        } else {
            if region.is_some() {
                return Err(ToolFailure::new(
                    "INVALID_ARGUMENT",
                    format!(
                        "「{}」是 {}，不是图片，没法裁切；材料库里的视频 / 音频只能看元数据。",
                        row.original_name, row.kind
                    ),
                ));
            }
            text.push_str("   （视频 / 音频看不了画面，这里只有元数据）\n");
        }

        items.push(json!({
            "id": row.id,
            "kind": row.kind,
            "originalName": row.original_name,
            "width": row.width,
            "height": row.height,
            "source": row.source,
            "createdAt": row.created_at,
            "promptId": row.prompt_id,
            "runKey": row.run_key,
            "promptTitle": row.prompt_title,
            "path": path.as_ref().map(|p| p.to_string_lossy().to_string()),
        }));
    }

    // 附图预算在 `reference_attach`：每次工具结果最多 4 张、一次 Run 最多 6 张。
    // 列表可以列 50 张，但**别在正文里说"这些都附上了"** —— 以前按 `references.len()`
    // 写，列 8 张时正文就骗过一次（实际只附 4 张）。这里如实说"最多几张"。
    let attachable = references
        .len()
        .min(crate::ai::reference_attach::MAX_PER_RESULT);
    text.push('\n');
    if attachable > 0 {
        if region_text.is_some() {
            text.push_str(&format!(
                "（能研究图片的模型会收到上面那一块**局部**的图；一次回复最多附 {} 张整图 + {} 块局部。\
                 还看不清就换一个更小的 region 再裁一次，**不要**凭文件名或缩图猜画面内容。）",
                crate::ai::reference_attach::MAX_PER_RUN,
                crate::ai::reference_attach::MAX_CROPS_PER_RUN,
            ));
        } else {
            text.push_str(&format!(
                "（能研究图片的模型会自动收到其中最多 {attachable} 张的缩图 —— 原图尺寸见上；要逐张细看就传 mediaId 单独调一次，元素太小看不清就再带 region 把那一块裁出来看，一次回复最多附 {} 张。\
                 看不到图时按路径请用户确认，**不要**凭文件名编画面内容。）",
                crate::ai::reference_attach::MAX_PER_RUN
            ));
        }
    } else {
        text.push_str(
            "（这些产物里没有可以直接附上的图片；要我看画面，请把图拖进对话，\
             或者等自动捕获把图片入库后再调用一次。）",
        );
    }

    let end = offset + rows.len() as i64;
    let has_more = media_id.is_none() && end < total;
    if has_more {
        text.push_str(&format!(
            "\n（还有 {} 张更早的；接着看就传 offset={end} 再调一次。）",
            total - end
        ));
    }

    let payload = json!({
        "count": rows.len(),
        "total": total,
        "offset": offset,
        "limit": limit,
        "hasMore": has_more,
        "region": region_text,
        "items": items,
        "referenceImages": references,
    });
    Ok(ToolOutcome::new(text, payload))
}

/// 把一批 media id 变成 `referenceImages` 条目（只收图片、只收还在磁盘上的）。
///
/// `comfy_submit` 用它把**本次刚生成的产物**交给执行器自动附到下一轮 ——
/// 与 `comfy_view_outputs` 共用同一个形状与同一条附图预算/去重链路。
/// 视频 / 音频没有 `inline_base64` 那条传输，直接跳过（模型只能看元数据）。
pub fn references_for_media_ids(state: &AppState, ids: &[i64]) -> Vec<Value> {
    references_for_media_ids_labeled(state, ids, "本次产物")
}

/// 同 [`references_for_media_ids`]，但附图标签由调用方给（例如"角色卡示例"）。
///
/// 标签只是给模型看的说明，不参与预算 / 去重；预算仍是每次工具结果最多
/// [`crate::ai::reference_attach::MAX_PER_RESULT`] 张。
pub fn references_for_media_ids_labeled(
    state: &AppState,
    ids: &[i64],
    label_prefix: &str,
) -> Vec<Value> {
    if ids.is_empty() {
        return Vec::new();
    }
    let Ok(rows) = crate::media::media::list_by_ids(state, ids) else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for row in rows {
        // 与 `comfy_view_outputs` 同一份"每结果最多几张"预算：多出来的不写进
        // `referenceImages`，模型要看再按 `promptId` 调 `comfy_view_outputs`。
        if out.len() >= crate::ai::reference_attach::MAX_PER_RESULT {
            break;
        }
        if !row.kind.eq_ignore_ascii_case("IMAGE") {
            continue;
        }
        let Some(path) = crate::media::media::resolve_media(state.media_dir(), &row.stored_name)
        else {
            continue;
        };
        out.push(json!({
            "nodeId": row.id.to_string(),
            "label": format!("{label_prefix} #{}", row.id),
            "file": row.original_name,
            "path": path.to_string_lossy().to_string(),
            "exists": true,
            "width": row.width,
            "height": row.height,
        }));
    }
    out
}

/// 把一批 media id 变成 `{id, fileName}`（只读、顺序跟着传进来的 id）。
///
/// 给**工具回执**用：模型手里只有 `mediaIds` 时，对着用户说"产物 #12"没有意义 ——
/// 界面上显示的是文件名。读不到名字的条目**保留 id**、`fileName` 为空串，
/// 不因为一次取名失败就把产物从回执里抹掉。
pub fn file_names_of(state: &AppState, ids: &[i64]) -> Vec<Value> {
    if ids.is_empty() {
        return Vec::new();
    }
    let rows = crate::media::media::list_by_ids(state, ids).unwrap_or_default();
    ids.iter()
        .map(|id| {
            let name = rows
                .iter()
                .find(|media| media.id == *id)
                .map(|media| media.original_name.clone())
                .unwrap_or_default();
            json!({"id": id, "fileName": name})
        })
        .collect()
}

/// 读一页产物 + 这一批的总数（`total` 让模型知道"后面还有没有"）。
///
/// `mediaId` 优先于 `promptId` / `collectionId`；翻页（`limit` / `offset`）只对列表生效。
fn load(
    state: &AppState,
    media_id: Option<i64>,
    prompt_id: Option<i64>,
    collection_id: Option<i64>,
    limit: i64,
    offset: i64,
) -> Result<(Vec<MediaRow>, i64), crate::web::routes::ApiError> {
    state.with(|conn| {
        let mut clauses = vec!["m.kind = 'IMAGE'".to_string()];
        let mut bind: Vec<Box<dyn rusqlite::ToSql>> = Vec::new();
        if let Some(id) = media_id {
            clauses.push("m.id = ?".to_string());
            bind.push(Box::new(id));
        } else {
            if let Some(id) = prompt_id {
                clauses.push("m.prompt_id = ?".to_string());
                bind.push(Box::new(id));
            }
            if let Some(id) = collection_id {
                clauses.push("m.collection_id = ?".to_string());
                bind.push(Box::new(id));
            }
        }
        let where_sql = format!("WHERE {}", clauses.join(" AND "));

        let total: i64 = {
            let sql = format!(
                "SELECT COUNT(*) FROM media_assets m LEFT JOIN prompts p ON p.id = m.prompt_id {where_sql}"
            );
            let refs: Vec<&dyn rusqlite::ToSql> =
                bind.iter().map(|value| value.as_ref()).collect();
            conn.query_row(&sql, refs.as_slice(), |row| row.get(0))?
        };

        let sql = if media_id.is_some() {
            format!("{SELECT} {where_sql}")
        } else {
            format!("{SELECT} {where_sql} ORDER BY m.created_at DESC, m.id DESC LIMIT ? OFFSET ?")
        };
        if media_id.is_none() {
            bind.push(Box::new(limit));
            bind.push(Box::new(offset));
        }
        let mut stmt = conn.prepare(&sql)?;
        let refs: Vec<&dyn rusqlite::ToSql> = bind.iter().map(|value| value.as_ref()).collect();
        let rows = stmt
            .query_map(refs.as_slice(), row_of)?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok((rows, total))
    })
}

const SELECT: &str = "SELECT m.id, m.kind, m.original_name, m.stored_name, m.width, m.height,
        m.created_at, m.source, m.prompt_id,
        (SELECT c.run_key FROM capture_runs c WHERE c.prompt_id = m.prompt_id
          ORDER BY c.id DESC LIMIT 1) AS run_key,
        p.title AS prompt_title, p.positive_prompt AS positive_prompt
   FROM media_assets m LEFT JOIN prompts p ON p.id = m.prompt_id";

fn row_of(row: &rusqlite::Row<'_>) -> rusqlite::Result<MediaRow> {
    Ok(MediaRow {
        id: row.get("id")?,
        kind: row
            .get::<_, Option<String>>("kind")?
            .unwrap_or_else(|| "IMAGE".to_string()),
        original_name: row.get("original_name")?,
        stored_name: row.get("stored_name")?,
        width: row.get("width")?,
        height: row.get("height")?,
        created_at: crate::infra::iso_time::iso_time(
            row.get::<_, Option<String>>("created_at")?.as_deref(),
        ),
        source: row.get("source")?,
        prompt_id: row.get("prompt_id")?,
        run_key: row.get("run_key")?,
        prompt_title: row.get("prompt_title")?,
        positive_prompt: row.get("positive_prompt")?,
    })
}

/// 按字符（不是字节）截断，末尾补省略号。
fn clip(text: &str, max_chars: usize) -> String {
    let mut out: String = text.chars().take(max_chars).collect();
    if text.chars().count() > max_chars {
        out.push('…');
    }
    out
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::tool_view_outputs;
    use crate::web::routes::AppState;

    /// 2026-11-14：产物条目要带 `runKey` / `promptId` —— 用户问"最新那张怎么跑的"时，
    /// 模型得能从图追到那一跑，再 `comfy_get_run` 读真实参数。
    /// 以前只给标题与提示词开头，它只能拿自己上次提交的那份推（现场就是这么答错的）。
    #[test]
    fn 产物条目带_run_key_与_prompt_id() {
        let dir = crate::infra::testpaths::scratch("media-view-run-key");
        std::fs::create_dir_all(dir.join("media")).unwrap();
        let conn = crate::infra::db::open_memory().unwrap();
        let schema = std::fs::read_to_string(
            std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("..")
                .join("db")
                .join("schema.sqlite.sql"),
        )
        .unwrap();
        conn.execute_batch(&schema).unwrap();
        conn.execute(
            "INSERT INTO prompts (id, title, positive_prompt, source) VALUES (7, 'test · seed 1', 'a lakeshore', 'ComfyUI')",
            [],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO capture_runs (run_key, status, title, created_at, prompt_id) \
             VALUES ('run-abc', 'success', 'test · seed 1', '2026-11-14T03:41:53.000Z', 7)",
            [],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO media_assets (prompt_id, kind, original_name, stored_name, source, created_at) \
             VALUES (7, 'IMAGE', 'test_01635_.png', 'missing-on-purpose.png', 'ComfyUI', '2026-11-14T03:41:53.780Z')",
            [],
        )
        .unwrap();
        let state = AppState::new(conn, ":memory:", dir.join("media"));

        let out = tool_view_outputs(&state, &json!({"limit": 1})).unwrap();
        let item = &out.payload["items"][0];
        assert_eq!(item["runKey"], "run-abc");
        assert_eq!(item["promptId"], 7);
        assert!(
            out.content.contains("comfy_get_run(runKey=run-abc)"),
            "正文要告诉模型怎么查这一跑的参数：{}",
            out.content
        );

        std::fs::remove_dir_all(dir).ok();
    }

    /// 2026-11-21：单看一条产物时可以只附**局部**（`mediaId` + `region`）——
    /// 裁切本身在 `reference_attach` 里从原图按原始分辨率做，这里只负责把框交过去，
    /// 并且把"框写错"挡在工具层（不能静默附整张，那会让模型以为看的是局部）。
    #[test]
    fn 单条产物可以只附局部_框写错要报错() {
        let dir = crate::infra::testpaths::scratch("media-view-crop");
        let media_dir = dir.join("media");
        std::fs::create_dir_all(&media_dir).unwrap();
        let conn = crate::infra::db::open_memory().unwrap();
        let schema = std::fs::read_to_string(
            std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("..")
                .join("db")
                .join("schema.sqlite.sql"),
        )
        .unwrap();
        conn.execute_batch(&schema).unwrap();
        conn.execute(
            "INSERT INTO media_assets (id, kind, original_name, stored_name, width, height) \
             VALUES (5, 'IMAGE', 'shot.png', 'shot.png', 1600, 900)",
            [],
        )
        .unwrap();
        image::RgbImage::from_pixel(1600, 900, image::Rgb([10, 20, 30]))
            .save(media_dir.join("shot.png"))
            .unwrap();
        let state = AppState::new(conn, ":memory:", media_dir);

        // ① 带 region：只附这一块，形状与整图那一条一致（多一个 region）
        let out = tool_view_outputs(
            &state,
            &json!({"mediaId": 5, "region": "0.25,0.5,0.25,0.25"}),
        )
        .unwrap();
        assert_eq!(out.payload["region"], "0.250,0.500,0.250,0.250");
        let references = out.payload["referenceImages"].as_array().unwrap();
        assert_eq!(references.len(), 1);
        assert_eq!(references[0]["nodeId"], "5");
        assert_eq!(references[0]["region"], "0.250,0.500,0.250,0.250");
        assert!(
            references[0]["label"].as_str().unwrap().contains("局部"),
            "标签要说清这是局部：{}",
            references[0]["label"]
        );
        assert!(
            out.content.contains("局部") && out.content.contains("不是整张"),
            "正文要说清附的是局部：{}",
            out.content
        );

        // ② region 不带 mediaId：一页里裁哪张说不清 → 报错（不静默裁第一张）
        let err = tool_view_outputs(&state, &json!({"region": "0.1,0.1,0.2,0.2"})).unwrap_err();
        assert_eq!(err.code, "INVALID_ARGUMENT");
        assert!(err.message.contains("mediaId"), "{}", err.message);

        // ③ 框不是 4 个 0~1 的数：报错，并说清怎么写
        let err =
            tool_view_outputs(&state, &json!({"mediaId": 5, "region": "左半边"})).unwrap_err();
        assert_eq!(err.code, "INVALID_ARGUMENT");
        assert!(err.message.contains("x,y,w,h"), "{}", err.message);

        std::fs::remove_dir_all(dir).ok();
    }
}
