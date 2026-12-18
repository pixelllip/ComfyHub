//! 自动标签：只从**工作流元数据**推断标签（模型 / LoRA / 类型）。
//!
//! 不再读取提示词正文，也不再生成风格 / 角色 / 场景 / 画质 / 构图 / 氛围 / 内容 | NSFW 标签：
//! 2026-12-18 核对真库，提示词规则与 NSFW 标签的误伤和噪声远大于收益，标签只保留与工作流
//! 直接相关的元数据：
//!
//! | 来源 | 例子 | 分类 |
//! | --- | --- | --- |
//! | 底模文件名 | `anima-base-v1.0.safetensors` → `Anima` | 模型 |
//! | 实际使用的 LoRA 文件名 | `add_detail.safetensors` → `add detail` | LoRA |
//! | 产物类型 | 视频 → `视频` | 类型 |
//!
//! # 四条纪律
//!
//! 1. **纯函数、可单测**：推断只看传入的字段，不读库、不看环境变量。入库与「给存量补标签」
//!    走的是同一个 [`infer`] —— 两条路的标签集合必须一致。
//! 2. **只加不减**：自动标签永远只做追加（`INSERT OR IGNORE`），绝不删除已有标签。
//! 3. **只用实际用到的模型 / LoRA**：权重 ≤ 0 的 LoRA 视为没启用，不产出标签，也不占四条上限。
//! 4. **分类是给人筛的**：分类字符串直接进 `tags.category`，只允许 [`WORKFLOW_TAG_CATEGORIES`]。

use std::collections::HashSet;

use rusqlite::{params, Connection, OptionalExtension};

use crate::library::repo;
use crate::web::routes::{ApiError, AppState};
use crate::workflow::graph_parse::{LoraRef, Parsed};

/// 只保留这些分类的标签；其余标签在旧库清理时删除，之后也不会自动生成。
pub const WORKFLOW_TAG_CATEGORIES: [&str; 3] = ["模型", "LoRA", "类型"];

/// 旧库清理的 `app_settings` 键与当前版本。
///
/// 1（2026-12-18）：删除所有非工作流标签与关联，再按当前规则从模型 / LoRA / 类型重建。
pub const WORKFLOW_TAGS_VERSION_KEY: &str = "tags.workflow_only";
pub const WORKFLOW_TAGS_VERSION: i64 = 1;

/// 一条推断出来的标签。
///
/// `category` 是 `'static`：这些分类是代码里的固定词表，不接受外部输入。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AutoTag {
    pub name: String,
    pub category: &'static str,
}

impl AutoTag {
    fn new(name: impl Into<String>, category: &'static str) -> Self {
        Self {
            name: name.into(),
            category,
        }
    }
}

/// 一条运行最多从 LoRA 文件名里留几条（工作流里挂五六个 LoRA 很常见，全留太吵）。
const MAX_LORA_TAGS: usize = 4;

/// 模型家族词表：`(文件名里的小写片段, 展示名)`。
///
/// 只放**能确定**的家族；认不出来时走 [`cleaned_model_name`]（清理过的文件名），
/// 而不是硬塞一个 `SDXL`（把 Krea 标成 SDXL 比不标更糟）。
const MODEL_FAMILIES: &[(&str, &str)] = &[
    ("anima", "Anima"),
    ("flux", "FLUX"),
    ("sdxl", "SDXL"),
    ("sd_xl", "SDXL"),
    ("sd15", "SD 1.5"),
    ("sd_1.5", "SD 1.5"),
    ("sd-v1-5", "SD 1.5"),
    ("stable-diffusion-v1", "SD 1.5"),
    ("illustrious", "Illustrious"),
    ("noobai", "NoobAI"),
    ("pony", "Pony"),
    ("hunyuan", "混元"),
    ("qwen", "Qwen"),
    ("chroma", "Chroma"),
    ("hidream", "HiDream"),
    ("kolors", "Kolors"),
    ("playground", "Playground"),
    ("ltxv", "LTX"),
    ("ltx-video", "LTX"),
    ("cogvideo", "CogVideo"),
    ("mochi", "Mochi"),
    ("krea", "Krea"),
    ("wan2", "Wan"),
    ("wan_", "Wan"),
    ("wan-", "Wan"),
    ("aesthetic", "Aesthetic"),
];

/// 从解析结果推断工作流标签（入库那条路用它）。
pub fn infer(parsed: &Parsed) -> Vec<AutoTag> {
    infer_parts(parsed.checkpoint.as_deref(), &parsed.loras, &parsed.kind)
}

/// 从字段推断工作流标签（「给存量补标签」与单测用它）。
///
/// 只看底模、LoRA（实际使用，即权重 > 0）与产物类型；不看提示词正文。
pub fn infer_parts(checkpoint: Option<&str>, loras: &[LoraRef], kind: &str) -> Vec<AutoTag> {
    let mut out: Vec<AutoTag> = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();

    let mut push = |name: &str, category: &'static str| -> bool {
        let name = name.trim();
        if name.is_empty() || name.chars().count() > 96 {
            return false;
        }
        if seen.insert(name.to_lowercase()) {
            out.push(AutoTag::new(name, category));
            return true;
        }
        false
    };

    // 类型：图片是绝大多数，不额外打标；视频 / 音频 / 混合才值得筛。
    match kind.trim().to_uppercase().as_str() {
        "VIDEO" => {
            push("视频", "类型");
        }
        "AUDIO" => {
            push("音频", "类型");
        }
        "MIXED" => {
            push("混合", "类型");
        }
        _ => {}
    }

    if let Some(checkpoint) = checkpoint {
        if let Some(name) = model_display(checkpoint) {
            push(&name, "模型");
        }
    }

    // 只给真正启用的 LoRA 打标：权重 ≤ 0 的槽位没生效，不能占标签也不能占四条上限。
    for lora in loras
        .iter()
        .filter(|lora| lora.weight > 0.0)
        .take(MAX_LORA_TAGS)
    {
        if let Some(name) = cleaned_model_name(&lora.name) {
            push(&name, "LoRA");
        }
    }

    out
}

/// 底模的展示名：先认家族，认不出来就用清理过的文件名。
pub fn model_display(raw: &str) -> Option<String> {
    let file = raw.rsplit(['/', '\\']).next().unwrap_or(raw).trim();
    let stem = strip_model_ext(file);
    let lower = stem.to_lowercase();
    for (needle, family) in MODEL_FAMILIES {
        if keyword_matches(&lower, needle) {
            return Some((*family).to_string());
        }
    }
    cleaned_model_name(stem)
}

/// 清理模型 / LoRA 文件名：去扩展名、路径、下划线 / 连字符，压缩空白。
///
/// 返回 `None` = 清理完太短（`a.safetensors`）或像一串哈希，不值得做成标签。
fn cleaned_model_name(raw: &str) -> Option<String> {
    let file = raw.rsplit(['/', '\\']).next().unwrap_or(raw).trim();
    let stem = strip_model_ext(file);
    let cleaned = stem
        .replace(['_', '-'], " ")
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ");
    if cleaned.chars().count() < 2 || cleaned.chars().count() > 64 {
        return None;
    }
    // 纯十六进制且足够长 = 多半是哈希 / 编号，不是模型名
    let hex = cleaned.chars().all(|c| c.is_ascii_hexdigit());
    if hex && cleaned.len() >= 16 {
        return None;
    }
    Some(cleaned)
}

fn strip_model_ext(name: &str) -> &str {
    let lower = name.to_lowercase();
    for ext in [
        ".safetensors",
        ".ckpt",
        ".pth",
        ".pt",
        ".gguf",
        ".bin",
        ".onnx",
    ] {
        if lower.ends_with(ext) {
            return &name[..name.len() - ext.len()];
        }
    }
    name
}

/// 关键词是否命中：中文按子串，英文按词边界。
///
/// 英文边界只把**字母**算作"同一个词"：`1girl` 能命中 `girl`（前面是数字），
/// 而 `location` 不会命中 `cat`（前面是字母）、`girls` 不会命中 `girl`（后面是字母）。
///
/// 现在只给模型家族识别与 [`crate::library::nsfw`] 的成人词判定用；提示词标签规则已移除。
pub(crate) fn keyword_matches(text: &str, keyword: &str) -> bool {
    if keyword.is_empty() {
        return false;
    }
    if !keyword.is_ascii() {
        return text.contains(keyword);
    }
    let mut from = 0usize;
    while let Some(offset) = text[from..].find(keyword) {
        let start = from + offset;
        let end = start + keyword.len();
        let before_ok = text[..start]
            .chars()
            .next_back()
            .map(|c| !c.is_ascii_alphabetic())
            .unwrap_or(true);
        let after_ok = text[end..]
            .chars()
            .next()
            .map(|c| !c.is_ascii_alphabetic())
            .unwrap_or(true);
        if before_ok && after_ok {
            return true;
        }
        // 从下一个字符继续找（不能停在同一个位置，否则死循环）
        let next = start
            + text[start..]
                .chars()
                .next()
                .map(char::len_utf8)
                .unwrap_or(1);
        if next >= text.len() {
            break;
        }
        from = next;
    }
    false
}

/// 一次「给存量补标签」的结果。
#[derive(Debug, Clone, Default, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AutoTagReport {
    /// 有新增标签的提示词条数（不是扫过的条数）。
    pub prompts: usize,
    /// 有新增标签的产物条数。
    pub media: usize,
    /// 新增的标签关联条数（提示词 + 产物）。
    pub tags: usize,
}

/// 给库里已有的提示词与产物补一遍工作流标签（标签页的「补标签」按钮走这里）。
///
/// 只追加工作流元数据标签（模型 / LoRA / 类型）；同一个标签已经在某条内容上就跳过。
/// 整个扫描在一个写事务里，中途出错不会留下"一半有标签、一半没有"的库。
/// 提示词正文仍会看一遍，只用来给产物补 NSFW **标记**（0 → 1），不再生成 NSFW 标签。
pub fn apply_existing(state: &AppState) -> Result<AutoTagReport, ApiError> {
    state.write(|tx| apply_existing_tx(tx))
}

fn apply_existing_tx(tx: &Connection) -> Result<AutoTagReport, repo::WriteError> {
    let mut report = AutoTagReport::default();

    let prompts: Vec<(i64, String, Option<String>, Option<String>, String)> = {
        let mut stmt = tx.prepare(
            "SELECT id, positive_prompt, checkpoint, loras, kind FROM prompts ORDER BY id",
        )?;
        let rows = stmt.query_map([], |row| {
            Ok((
                row.get(0)?,
                row.get::<_, Option<String>>(1)?.unwrap_or_default(),
                row.get(2)?,
                row.get(3)?,
                row.get::<_, Option<String>>(4)?
                    .unwrap_or_else(|| "IMAGE".into()),
            ))
        })?;
        rows.collect::<rusqlite::Result<Vec<_>>>()?
    };

    for (prompt_id, positive, checkpoint, loras_text, kind) in prompts {
        let loras: Vec<LoraRef> = crate::web::models::parse_loras(loras_text.as_deref())
            .into_iter()
            .map(|l| LoraRef {
                name: l.name,
                weight: l.weight,
            })
            .collect();
        let inferred = infer_parts(checkpoint.as_deref(), &loras, &kind);
        let added = repo::append_prompt_auto_tags(tx, prompt_id, &inferred)?;
        if added > 0 {
            report.prompts += 1;
            report.tags += added;
        }

        let media_rows: Vec<(i64, String, bool)> = {
            let mut stmt = tx.prepare(
                "SELECT id, kind, nsfw FROM media_assets WHERE prompt_id = ?1 ORDER BY id",
            )?;
            let rows = stmt.query_map([prompt_id], |row| {
                Ok((
                    row.get(0)?,
                    row.get::<_, Option<String>>(1)?
                        .unwrap_or_else(|| "IMAGE".into()),
                    row.get::<_, i64>(2).unwrap_or(0) != 0,
                ))
            })?;
            rows.collect::<rusqlite::Result<Vec<_>>>()?
        };
        let nsfw = crate::library::nsfw::looks_nsfw(&positive);
        for (media_id, media_kind, marked) in media_rows {
            // 只做 0 → 1，绝不把已经标记过的改回去（用户手动取消过就尊重他）。
            if nsfw && !marked {
                tx.execute("UPDATE media_assets SET nsfw = 1 WHERE id = ?1", [media_id])?;
            }
            let media_tags = infer_parts(checkpoint.as_deref(), &loras, &media_kind);
            let added = repo::append_media_auto_tags(tx, media_id, &media_tags)?;
            if added > 0 {
                report.media += 1;
                report.tags += added;
            }
        }
    }

    repo::refresh_use_counts(tx)?;
    Ok(report)
}

fn workflow_tags_marker(conn: &Connection) -> rusqlite::Result<Option<i64>> {
    let raw: Option<String> = conn
        .query_row(
            "SELECT v FROM app_settings WHERE k = ?1",
            [WORKFLOW_TAGS_VERSION_KEY],
            |row| row.get(0),
        )
        .optional()?;
    Ok(raw
        .as_deref()
        .and_then(|text| text.trim().parse::<i64>().ok()))
}

/// 旧库清理还要不要跑（没有标记 / 标记低于当前版本 → `true`）。
pub fn workflow_tags_cleanup_needed(conn: &Connection) -> rusqlite::Result<bool> {
    Ok(workflow_tags_marker(conn)?.unwrap_or(0) < WORKFLOW_TAGS_VERSION)
}

fn mark_workflow_tags_done(conn: &Connection) -> rusqlite::Result<()> {
    conn.execute(
        "INSERT INTO app_settings (k, v) VALUES (?1, ?2)
         ON CONFLICT(k) DO UPDATE SET v = excluded.v,
            updated_at = strftime('%Y-%m-%dT%H:%M:%fZ','now')",
        params![WORKFLOW_TAGS_VERSION_KEY, WORKFLOW_TAGS_VERSION.to_string()],
    )?;
    Ok(())
}

/// 把整库标签重建为**只含工作流元数据**：删掉全部旧标签与关联，再从当前提示词字段重算。
///
/// 为什么全删重建而不是只删非工作流分类：旧的模型 / LoRA 标签里包含已停用（权重 0）的 LoRA、
/// 旧版本留下的大小写不一致与未使用标签；全删重建还能把旧版本手工/旧规则造的标签一起清掉。
/// 触发器会把删除与新增记进 `_sync_log`，手机端与合并逻辑按既有路径同步。
fn rebuild_workflow_tags(conn: &Connection) -> Result<AutoTagReport, repo::WriteError> {
    conn.execute("DELETE FROM prompt_tags", [])?;
    conn.execute("DELETE FROM media_tags", [])?;
    conn.execute("DELETE FROM tags", [])?;
    apply_existing_tx(conn)
}

/// 启动时跑一次旧库清理（版本记在 `app_settings`；同一版本不再重复）。
pub fn run_workflow_tag_cleanup(state: &AppState) -> Result<AutoTagReport, ApiError> {
    state.write(|tx| {
        if !workflow_tags_cleanup_needed(tx)? {
            return Ok(AutoTagReport::default());
        }
        let report = rebuild_workflow_tags(tx)?;
        mark_workflow_tags_done(tx)?;
        Ok(report)
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn names(tags: &[AutoTag]) -> Vec<&str> {
        tags.iter().map(|t| t.name.as_str()).collect()
    }

    fn lora(name: &str, weight: f64) -> LoraRef {
        LoraRef {
            name: name.into(),
            weight,
        }
    }

    fn memory_db() -> Connection {
        let conn = crate::infra::db::open_memory().unwrap();
        conn.execute_batch(crate::infra::db::SCHEMA_SQL)
            .expect("建 schema");
        conn
    }

    #[test]
    fn workflow_metadata_becomes_categorized_tags() {
        let loras = vec![
            lora("add_detail_v2.safetensors", 0.8),
            lora("style_lora.safetensors", 1.0),
        ];
        let tags = infer_parts(Some("krea2.safetensors"), &loras, "VIDEO");
        let names = names(&tags);
        assert!(names.contains(&"Krea"), "{names:?}");
        assert!(names.contains(&"add detail v2"), "{names:?}");
        assert!(names.contains(&"style lora"), "{names:?}");
        assert!(names.contains(&"视频"), "{names:?}");
        assert!(
            tags.iter().any(|t| t.name == "Krea" && t.category == "模型"),
            "{tags:?}"
        );
        assert!(
            tags.iter()
                .any(|t| t.name == "add detail v2" && t.category == "LoRA"),
            "{tags:?}"
        );
        assert!(
            tags.iter()
                .any(|t| t.name == "视频" && t.category == "类型"),
            "{tags:?}"
        );
        assert!(
            tags.iter()
                .all(|t| WORKFLOW_TAG_CATEGORIES.contains(&t.category)),
            "只允许工作流分类：{tags:?}"
        );
    }

    #[test]
    fn disabled_loras_are_skipped_and_do_not_use_quota() {
        let loras = vec![
            lora("off_1.safetensors", 0.0),
            lora("off_2.safetensors", -0.5),
            lora("off_3.safetensors", 0.0),
            lora("off_4.safetensors", 0.0),
            lora("enabled_5.safetensors", 0.7),
        ];
        let tags = infer_parts(None, &loras, "IMAGE");
        assert_eq!(names(&tags), vec!["enabled 5"], "停用 LoRA 不产出标签且不占上限");
    }

    #[test]
    fn model_family_is_recognized_from_checkpoint_filename() {
        assert_eq!(
            model_display("anima-base-v1.0.safetensors").as_deref(),
            Some("Anima")
        );
        assert_eq!(
            model_display("flux1-dev-fp8.safetensors").as_deref(),
            Some("FLUX")
        );
        assert_eq!(
            model_display("D:/models/sd_xl_base_1.0.safetensors").as_deref(),
            Some("SDXL")
        );
        assert_eq!(
            model_display("juggernautXL_v9.safetensors").as_deref(),
            Some("juggernautXL v9"),
            "认不出家族时用清理过的文件名，不能硬猜"
        );
        assert_eq!(model_display("a.safetensors"), None, "太短的文件名不成标签");
    }

    #[test]
    fn duplicate_tags_are_collapsed_case_insensitively() {
        // 底模叫 Anima、LoRA 也叫 anima：只留先到的模型标签
        let loras = vec![lora("anima.safetensors", 1.0)];
        let tags = infer_parts(Some("anima.safetensors"), &loras, "IMAGE");
        assert_eq!(names(&tags), vec!["Anima"]);
    }

    #[test]
    fn english_keywords_respect_word_boundaries() {
        assert!(keyword_matches("1girl, solo", "girl"), "数字前缀要能命中");
        assert!(
            !keyword_matches("location", "cat"),
            "location 里的 cat 不算"
        );
        assert!(
            !keyword_matches("girlfriend", "girl"),
            "girlfriend 里的 girl 不算"
        );
        assert!(keyword_matches("cat_ears", "cat"), "下划线是词边界");
        assert!(keyword_matches("best quality, 8k", "best quality"));
        assert!(keyword_matches("cyberpunk city", "cyberpunk"));
        assert!(!keyword_matches("cyberpunkish", "cyberpunk"));
    }

    #[test]
    fn cleanup_version_marker_tracks_versions() {
        let conn = memory_db();
        assert!(workflow_tags_cleanup_needed(&conn).unwrap());
        mark_workflow_tags_done(&conn).unwrap();
        assert!(!workflow_tags_cleanup_needed(&conn).unwrap());
        conn.execute(
            "UPDATE app_settings SET v = '0' WHERE k = ?1",
            [WORKFLOW_TAGS_VERSION_KEY],
        )
        .unwrap();
        assert!(workflow_tags_cleanup_needed(&conn).unwrap());
    }

    #[test]
    fn rebuild_removes_non_workflow_tags_and_disabled_loras() {
        let conn = memory_db();
        conn.execute(
            "INSERT INTO tags (name, normalized, category) VALUES ('巫女', '巫女', '角色')",
            [],
        )
        .unwrap();
        let old_tag = conn.last_insert_rowid();
        conn.execute(
            "INSERT INTO prompts
               (id, title, kind, positive_prompt, checkpoint, loras, source)
             VALUES (1, 'p', 'VIDEO', '1girl, nsfw, 水墨', 'krea2.safetensors',
                     '[{\"name\":\"off.safetensors\",\"weight\":0.0},{\"name\":\"style_lora.safetensors\",\"weight\":0.8}]',
                     'ComfyUI')",
            [],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO media_assets
               (id, prompt_id, kind, title, original_name, stored_name, nsfw)
             VALUES (1, 1, 'VIDEO', 'm', 'm.mp4', 'm.mp4', 0)",
            [],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO prompt_tags (prompt_id, tag_id) VALUES (1, ?1)",
            [old_tag],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO media_tags (media_id, tag_id) VALUES (1, ?1)",
            [old_tag],
        )
        .unwrap();

        let report = rebuild_workflow_tags(&conn).unwrap();
        assert_eq!(report.prompts, 1);
        assert_eq!(report.media, 1);
        assert_eq!(report.tags, 6, "提示词与产物各 3 条工作流标签");

        let mut stmt = conn
            .prepare("SELECT name, category FROM tags ORDER BY category, name")
            .unwrap();
        let tags: Vec<(String, String)> = stmt
            .query_map([], |row| Ok((row.get(0)?, row.get(1)?)))
            .unwrap()
            .collect::<rusqlite::Result<Vec<_>>>()
            .unwrap();
        assert_eq!(
            tags,
            vec![
                ("style lora".to_string(), "LoRA".to_string()),
                ("Krea".to_string(), "模型".to_string()),
                ("视频".to_string(), "类型".to_string()),
            ]
        );
        let nsfw_mark: i64 = conn
            .query_row("SELECT nsfw FROM media_assets WHERE id = 1", [], |r| {
                r.get(0)
            })
            .unwrap();
        assert_eq!(nsfw_mark, 1, "NSFW 标记仍由提示词正文补上，只是不生成标签");
    }
}
