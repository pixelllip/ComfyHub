//! 捕获入库（P4 第 43 步第二半）—— **"产物真的进画廊"** 就落在这一层。
//!
//! # 与 Kotlin 的对应物
//!
//! | 这里 | Kotlin |
//! | --- | --- |
//! | [`begin_run`] / [`can_reclaim`] / [`finish_run`] | `CaptureRepo.beginRun` / `canReclaim` / `finishRun` |
//! | [`import_file`] | `CaptureRepo.importFile` |
//! | [`create_captured_prompt`] | `PromptRepo.createCaptured` |
//! | [`poll_once`] / [`ingest_claimed`] | `ComfyCapture.pollOnce` / `ingestClaimed` |
//! | [`build_ingest_request`] | `ComfyCapture.buildIngestRequest` |
//!
//! # 四条纪律（每一条都是实测踩出来的）
//!
//! 1. **`empty` / `error` 是可以重试的状态**（[`can_reclaim`]）：ComfyUI 的 `/history`
//!    先出现记录、产物文件晚到是常态。把 `empty` 当终态就会出现"AI 说生成了、画廊里却没有"。
//!    `success` 才是唯一不再重复收的终态（幂等靠它 + 文件 sha256）。
//! 2. **`running` 且没过 10 分钟要让开**：别的轮询正在收这一次。但**卡了超过 10 分钟的
//!    `running` 要能重新抢占** —— 否则后端被中途杀掉之后，那一次运行再也补不上。
//! 3. **一次运行只建一条提示词**：`prompts.source_ref = run_key`，加上 `capture_runs.run_key`
//!    的唯一约束 —— "AI 刚提交完就入库"与"轮询几秒后又看到它"不会变成两条数据。
//! 4. **产物按内容 sha256 判重**：同一张图重复导入只留一条（与上传那条路同一个口径）。
//!
//! # 一处**刻意不改**的行为
//!
//! `empty` / `error` 收尾时 `prompt_id` 写的是 **NULL**（Kotlin 同）：那一次运行没有产物，
//! 也就不该在库里留下一条空提示词。

use std::collections::HashMap;
use std::path::{Path, PathBuf};

use rusqlite::params;
use serde_json::{json, Map, Value};

use crate::comfy::capture::CaptureConfig;
use crate::web::routes::{ApiError, AppState};

/// SQLite 里"现在"的写法（Kotlin `Db.now` 的 SQLite 分支）。
const NOW_SQL: &str = "strftime('%Y-%m-%dT%H:%M:%fZ','now')";

/// 僵尸 `running` 的判定门限（Kotlin `canReclaim` 里那个 600 秒）。
pub const STALE_RUNNING_SECONDS: i64 = 600;

// ---------------------------------------------------------------------------
//  运行记录（claim / finish）
// ---------------------------------------------------------------------------

/// 一次运行的抢占结果（Kotlin `CaptureRepo.RunClaim`）。
#[derive(Debug, Clone, PartialEq)]
pub struct RunClaim {
    pub claimed: bool,
    pub existing_prompt_id: Option<i64>,
    pub existing_status: Option<String>,
    /// 这一跑在库里是否**已经被记为**成人内容（`capture_runs.nsfw`）。
    ///
    /// 轮询可能比 `comfy_submit` 先看到 `/history`：`comfy_submit` 稍后才带着
    /// `nsfw=true` 回来认领同一跑。这个字段让"先到的轮询"也能把标记带进入库，
    /// 而不是把 `request.nsfw` 一直留在 `false`（那正是"AI 说了 nsfw=true 也不糊"的一半根因）。
    pub nsfw: bool,
}

/// 已经存在一条记录时，这次调用能不能抢占它（Kotlin `canReclaim`，**纯函数**）。
///
/// | 情况 | 结论 |
/// | --- | --- |
/// | `running` 且 ≤600 秒 | **不让**（别人正在收） |
/// | `empty` / `error` | **能重抢**（产物晚到是常态） |
/// | `force`（目录导入） | **能重抢**（那边已用 sha256 确认文件不在库里） |
/// | 卡住的 `running` | 能重抢（后端被杀过） |
/// | `success` | 不让（幂等靠它） |
pub fn can_reclaim(status: &str, age_seconds: i64, force: bool) -> bool {
    match status {
        "running" if age_seconds <= STALE_RUNNING_SECONDS => false,
        "empty" | "error" => true,
        _ if force => true,
        "running" => true,
        _ => false,
    }
}

/// 抢占一次运行（Kotlin `beginRun`）。
///
/// `INSERT OR IGNORE` + 唯一键：抢不到说明这次生成已经处理过（或正在处理）。
///
/// `nsfw` 会落进 `capture_runs.nsfw`：轮询可能先看到这一跑并抢走，
/// 那时它读到的就是这里写下的标记（见 [`RunClaim::nsfw`]）。
pub fn begin_run(
    state: &AppState,
    run_key: &str,
    source: &str,
    submitted_by: &str,
    raw: Option<&Value>,
    force: bool,
    nsfw: bool,
) -> Result<RunClaim, ApiError> {
    let raw_text = raw.map(|value| value.to_string());
    let run_key = run_key.trim().to_string();
    let submitted_by = submitted_by.trim().to_string();
    state.write(|tx| {
        let inserted = tx.execute(
            "INSERT OR IGNORE INTO capture_runs (run_key, source, submitted_by, status, raw, nsfw) \
             VALUES (?1,?2,?3,'running',?4,?5)",
            params![run_key, source, &submitted_by, raw_text, nsfw as i64],
        )?;
        if inserted > 0 {
            return Ok(RunClaim {
                claimed: true,
                existing_prompt_id: None,
                existing_status: None,
                nsfw,
            });
        }
        // 僵尸 Run 的年龄：时间列是 ISO-8601 UTC 文本，`julianday` 认
        let existing: Option<(Option<i64>, Option<String>, Option<i64>, bool)> = tx
            .query_row(
                "SELECT prompt_id, status, \
                   CAST((julianday('now') - julianday(created_at)) * 86400 AS INTEGER) AS age, \
                   nsfw \
                   FROM capture_runs WHERE run_key = ?1",
                params![run_key],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get::<_, i64>(3)? != 0)),
            )
            .ok();
        let Some((prompt_id, status, age, marked)) = existing else {
            // 行刚被别人删了（并发）——按"可以抢"处理，下面的 UPDATE 会再插一次
            return Ok(RunClaim {
                claimed: true,
                existing_prompt_id: None,
                existing_status: None,
                nsfw,
            });
        };
        let nsfw = marked || nsfw;
        let status = status.unwrap_or_default();
        let age = age.unwrap_or(0);
        if !can_reclaim(&status, age, force) {
            // 抢不到也**可以升级** `submitted_by` / `nsfw`：应用提交的那一跑可能先被轮询
            // 收走（那一行是 success，不能让 `begin_run` 重抢），但"谁提交的"和
            // "是不是成人内容"仍然可以记上。
            if submitted_by == "ComfyHub" || nsfw {
                tx.execute(
                    "UPDATE capture_runs SET submitted_by = CASE WHEN ?2 = 'ComfyHub' THEN 'ComfyHub' \
                       ELSE submitted_by END, nsfw = CASE WHEN ?3 THEN 1 ELSE nsfw END \
                     WHERE run_key = ?1",
                    params![run_key, submitted_by, nsfw],
                )?;
            }
            return Ok(RunClaim {
                claimed: false,
                existing_prompt_id: prompt_id,
                existing_status: Some(status),
                nsfw,
            });
        }
        // ⚠ `submitted_by` 只许**升级**成 'ComfyHub'，不许被轮询改回 'ComfyUI'：
        // 应用提交的那一跑可能先被轮询抢到（4 秒一轮），之后再被 `comfy_submit` 认领 ——
        // 那时若按调用方传的值覆盖，这条运行就会从"应用内提交"掉进"ComfyUI 里跑的"。
        // `nsfw` 同理，只许 0 → 1。
        tx.execute(
            &format!(
                "UPDATE capture_runs SET status = 'running', error = NULL, \
                   submitted_by = CASE WHEN ?2 = 'ComfyHub' THEN 'ComfyHub' ELSE submitted_by END, \
                   nsfw = CASE WHEN ?3 THEN 1 ELSE nsfw END, \
                   created_at = {NOW_SQL} \
                 WHERE run_key = ?1"
            ),
            params![run_key, submitted_by, nsfw],
        )?;
        Ok(RunClaim {
            claimed: true,
            existing_prompt_id: None,
            existing_status: None,
            nsfw,
        })
    })
}

/// 收尾一次运行（Kotlin `finishRun`）。
///
/// `title` 截到 255、`error` 截到 2000 字符（与 Kotlin 的 `take(...)` 同）。
pub fn finish_run(
    state: &AppState,
    run_key: &str,
    prompt_id: Option<i64>,
    status: &str,
    media_count: i64,
    title: Option<&str>,
    error: Option<&str>,
) -> Result<(), ApiError> {
    let title: Option<String> = title.map(|t| take_chars(t, 255));
    let error: Option<String> = error.map(|e| take_chars(e, 2000));
    state.write(|tx| {
        tx.execute(
            "UPDATE capture_runs SET prompt_id = ?1, status = ?2, media_count = ?3, title = ?4, error = ?5 \
             WHERE run_key = ?6",
            params![prompt_id, status, media_count, title, error, run_key.trim()],
        )?;
        Ok(())
    })
}

/// 把**已经入库**的这一跑产物补标为 NSFW（只做 0 → 1）。
///
/// 用在"已经捕获过了"这一档：轮询（4 秒一轮）先收下了这一跑，`comfy_submit(nsfw=true)`
/// 回来时产物已经在库里、`media_assets.nsfw` 还是 0。这里只补标记，不重复入库。
///
/// 返回这次真正补到的产物 id（已经标过的不算）。
pub fn mark_run_media_nsfw(state: &AppState, run_key: &str) -> Result<Vec<i64>, ApiError> {
    let run_key = run_key.trim().to_string();
    state.write(|tx| promote_run_media_nsfw(tx, &run_key))
}

fn promote_run_media_nsfw(
    tx: &rusqlite::Connection,
    run_key: &str,
) -> Result<Vec<i64>, crate::library::repo::WriteError> {
    let ids: Vec<i64> = {
        let mut stmt =
            tx.prepare("SELECT id FROM media_assets WHERE source_ref = ?1 AND nsfw = 0")?;
        let rows = stmt.query_map([run_key], |row| row.get(0))?;
        rows.collect::<rusqlite::Result<Vec<_>>>()?
    };
    if ids.is_empty() {
        return Ok(ids);
    }
    for media_id in &ids {
        tx.execute("UPDATE media_assets SET nsfw = 1 WHERE id = ?1", [media_id])?;
    }
    Ok(ids)
}

// ---------------------------------------------------------------------------
//  产物入库
// ---------------------------------------------------------------------------

/// 单次文件入库的结果（Kotlin `CaptureRepo.Imported`）。
#[derive(Debug, Clone, PartialEq)]
pub enum Imported {
    Created { media_id: i64, kind: String },
    Duplicate { existing_id: i64 },
    Failed { reason: String },
}

/// 把一个**已经在磁盘上**的文件收进 storage（Kotlin `importFile`）。
///
/// `move = true` 表示源文件是临时文件（下载下来的那份），入库后不再需要；
/// `false` 表示源文件位于外部（ComfyUI 的 output 目录），**只复制**。
#[allow(clippy::too_many_arguments)]
pub fn import_file(
    state: &AppState,
    source: &Path,
    original_name: &str,
    kind_hint: Option<&str>,
    prompt_id: Option<i64>,
    title: Option<&str>,
    source_label: &str,
    source_ref: Option<&str>,
    workflow_json: Option<&str>,
    notes: Option<&str>,
    tags: &[String],
    auto_tags: &[crate::library::auto_tag::AutoTag],
    move_file: bool,
    nsfw: bool,
) -> Imported {
    if !source.is_file() {
        return Imported::Failed {
            reason: format!("文件不存在: {}", source.display()),
        };
    }
    let kind = kind_hint
        .map(|k| k.trim().to_uppercase())
        .filter(|k| crate::media::media_upload::KINDS.contains(&k.as_str()))
        .unwrap_or_else(|| crate::media::media_upload::kind_of(original_name, None));
    let sha = match crate::media::media_upload::sha256_of(source) {
        Ok(sha) => sha,
        Err(e) => {
            return Imported::Failed {
                reason: format!("读取文件失败: {e}"),
            }
        }
    };

    // 内容去重：同一份文件重复导入时直接复用已有记录
    let existing: Result<Option<i64>, ApiError> = state.with(|conn| {
        use rusqlite::OptionalExtension;
        conn.query_row(
            "SELECT id FROM media_assets WHERE sha256 = ?1 LIMIT 1",
            params![sha],
            |row| row.get::<_, i64>(0),
        )
        .optional()
    });
    match existing {
        Ok(Some(existing_id)) => {
            if move_file {
                let _ = std::fs::remove_file(source);
            }
            return Imported::Duplicate { existing_id };
        }
        Ok(None) => {}
        Err(e) => {
            return Imported::Failed {
                reason: e.human().to_string(),
            }
        }
    }

    let stored_name = crate::media::media_upload::new_stored_name(original_name);
    let media_dir = state.media_dir().to_path_buf();
    let dest = media_dir.join(&stored_name);
    if let Err(e) = std::fs::create_dir_all(&media_dir) {
        return Imported::Failed {
            reason: format!("建不了存储目录: {e}"),
        };
    }
    // move 跨盘可能失败 → 退回复制 + 删源（与 Kotlin 同）
    let copied = if move_file {
        match std::fs::rename(source, &dest) {
            Ok(()) => Ok(()),
            Err(_) => std::fs::copy(source, &dest).map(|_| {
                let _ = std::fs::remove_file(source);
            }),
        }
    } else {
        std::fs::copy(source, &dest).map(|_| ())
    };
    if let Err(e) = copied {
        return Imported::Failed {
            reason: format!("写入存储目录失败: {e}"),
        };
    }

    let size = std::fs::metadata(&dest)
        .map(|m| m.len() as i64)
        .unwrap_or(0);
    let mime = crate::media::media_upload::detect_mime(original_name, None);
    let dims = if kind == "IMAGE" {
        crate::media::thumbs::probe_image_size(&dest)
    } else {
        None
    };
    let new_title = title
        .map(|t| take_chars(t, 255))
        .unwrap_or_else(|| original_name.to_string());

    let inserted = state.write(|tx| -> Result<i64, crate::library::repo::WriteError> {
        tx.execute(
            "INSERT INTO media_assets
               (prompt_id, kind, title, original_name, stored_name, mime_type, size_bytes,
                width, height, duration_ms, sha256, source, notes, source_ref, workflow_json, nsfw, favorite)
             VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,NULL,?10,?11,?12,?13,?14,?15,0)",
            params![
                prompt_id,
                kind,
                new_title,
                original_name,
                stored_name,
                mime,
                size,
                dims.map(|d| d.0),
                dims.map(|d| d.1),
                sha,
                source_label,
                notes,
                source_ref,
                workflow_json,
                if nsfw { 1 } else { 0 },
            ],
        )?;
        let id = tx.last_insert_rowid();
        if !tags.is_empty() {
            crate::library::repo::add_media_tags(tx, id, tags)?;
        }
        if !auto_tags.is_empty() {
            crate::library::repo::append_media_auto_tags(tx, id, auto_tags)?;
        }
        // 产物**集合**（2026-10-11）：判定只看提示词（kind + 正/负），
        // seed / steps / cfg 一概不影响 —— 详见 `media/collection.rs` 的文件头。
        // 放在同一个事务里：分组失败就让整条入库回滚，别留"产物在、分组没算"的中间态。
        // 孤儿产物（没关联提示词）**刻意不进组**，那一步返回 `Orphan`，不是错误。
        crate::media::collection::assign(tx, id)?;
        crate::library::repo::refresh_use_counts(tx)?;
        Ok(id)
    });

    match inserted {
        Ok(media_id) => {
            if kind == "IMAGE" {
                let thumb = crate::media::thumbs::thumb_path(&media_dir, media_id);
                let _ = crate::media::thumbs::write_thumbnail(&dest, &thumb);
            }
            Imported::Created { media_id, kind }
        }
        Err(e) => {
            // 入库失败：把刚落的那份清掉（别留一地孤儿文件）
            let _ = std::fs::remove_file(&dest);
            Imported::Failed {
                reason: e.human().to_string(),
            }
        }
    }
}

// ---------------------------------------------------------------------------
//  提示词入库
// ---------------------------------------------------------------------------

/// 建一条"捕获来的"提示词（Kotlin `PromptRepo.createCaptured`），返回新 id。
///
/// ⚠ 两个**空集合的写法**必须与 Kotlin 一致：`loras` 空写 **`[]`**、`extra_params` 空写
/// **`{}`**（Kotlin 走的是序列化器，永远给合法 JSON；写真 NULL 会让"库里这一列是什么形状"
/// 两端分叉 —— 真库实测 ComfyUI 来源的行全是 `[]` / `{}`）。
// 一条捕获记录要往同一行里写十几个字段，拆成结构体只会让调用点多一层包装。
#[allow(clippy::too_many_arguments)]
pub fn create_captured_prompt(
    tx: &rusqlite::Connection,
    parsed: &crate::workflow::graph_parse::Parsed,
    title: &str,
    source: &str,
    source_ref: Option<&str>,
    workflow_json: Option<&str>,
    tags: &[String],
    auto_tags: &[crate::library::auto_tag::AutoTag],
    notes: Option<&str>,
) -> Result<i64, crate::library::repo::WriteError> {
    let title = {
        let trimmed = title.trim();
        if trimmed.is_empty() {
            crate::library::repo::auto_title(&parsed.positive)
        } else {
            take_chars(trimmed, 255)
        }
    };
    let kind = {
        let upper = parsed.kind.to_uppercase();
        if crate::library::repo::KINDS.contains(&upper.as_str()) {
            upper
        } else {
            "IMAGE".to_string()
        }
    };
    let loras = json!(parsed
        .loras
        .iter()
        .map(|l| json!({ "name": l.name, "weight": l.weight }))
        .collect::<Vec<_>>())
    .to_string();
    // ⚠ `extra` 的**键顺序**是 `GraphParse` 的文档顺序（真库里那几行就是文档顺序），
    // 所以这里手工按顺序拼一个对象 —— 换成 `BTreeMap`/`json!(map)` 会把顺序改成键排序。
    let extra = {
        let mut map = Map::new();
        for (key, value) in &parsed.extra {
            map.insert(key.clone(), Value::String(value.clone()));
        }
        Value::Object(map).to_string()
    };

    tx.execute(
        "INSERT INTO prompts
           (title, kind, positive_prompt, negative_prompt, checkpoint, loras, sampler, scheduler,
            steps, cfg_scale, seed, width, height, batch_size, extra_params, notes, favorite,
            source, source_ref, workflow_json)
         VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,?15,?16,0,?17,?18,?19)",
        params![
            title,
            kind,
            parsed.positive,
            parsed.negative.as_deref().filter(|t| !t.trim().is_empty()),
            parsed
                .checkpoint
                .as_deref()
                .filter(|t| !t.trim().is_empty()),
            loras,
            parsed.sampler.as_deref().filter(|t| !t.trim().is_empty()),
            parsed.scheduler.as_deref().filter(|t| !t.trim().is_empty()),
            parsed.steps,
            parsed.cfg,
            parsed.seed,
            parsed.width,
            parsed.height,
            parsed.batch,
            extra,
            notes.filter(|t| !t.trim().is_empty()),
            take_chars(source, 32),
            source_ref.map(|r| take_chars(r, 128)),
            workflow_json,
        ],
    )?;
    let id = tx.last_insert_rowid();
    if !tags.is_empty() {
        crate::library::repo::add_prompt_tags(tx, id, tags)?;
    }
    if !auto_tags.is_empty() {
        crate::library::repo::append_prompt_auto_tags(tx, id, auto_tags)?;
    }
    crate::library::repo::refresh_use_counts(tx)?;
    Ok(id)
}

// ---------------------------------------------------------------------------
//  老提示词的 LoRA 回填（2026-10-23）
// ---------------------------------------------------------------------------

/// `app_settings` 里"LoRA 回填跑到哪一版"的键。
///
/// 值是 [`LORA_BACKFILL_VERSION`]；只有低于当前版本才跑，跑完写回。
/// 以后**再改 LoRA 识别规则**就 +1：首次那趟只补"没被编辑过"的行，之后的版本升级
/// 会对所有捕获行再补一遍（仍然只追加，不改已有条目）。
pub const LORA_BACKFILL_KEY: &str = "capture.loras.backfill";

/// 当前回填规则版本（`graph_parse` 认 LoRA 的规则版本）。
pub const LORA_BACKFILL_VERSION: i64 = 1;

/// 已跑过的回填版本（没有标记 = `None`）。
fn loras_backfill_marker(conn: &rusqlite::Connection) -> rusqlite::Result<Option<i64>> {
    use rusqlite::OptionalExtension;
    let raw: Option<String> = conn
        .query_row(
            "SELECT v FROM app_settings WHERE k = ?1",
            [LORA_BACKFILL_KEY],
            |row| row.get(0),
        )
        .optional()?;
    Ok(raw
        .as_deref()
        .and_then(|text| text.trim().parse::<i64>().ok()))
}

/// 回填还要不要跑（没有标记 / 标记低于当前版本 → `true`）。
pub fn loras_backfill_needed(conn: &rusqlite::Connection) -> rusqlite::Result<bool> {
    Ok(loras_backfill_marker(conn)?.unwrap_or(0) < LORA_BACKFILL_VERSION)
}

/// 记下"这一版回填已经跑过"。
pub fn mark_loras_backfill_done(conn: &rusqlite::Connection) -> rusqlite::Result<()> {
    conn.execute(
        "INSERT INTO app_settings (k, v) VALUES (?1, ?2)
         ON CONFLICT(k) DO UPDATE SET v = excluded.v, \
            updated_at = strftime('%Y-%m-%dT%H:%M:%fZ','now')",
        params![LORA_BACKFILL_KEY, LORA_BACKFILL_VERSION.to_string()],
    )?;
    Ok(())
}

/// 启动时执行的那一趟：**首次**只补"未被编辑过"的行（保护升级前手动修改过的 LoRA）；
/// 后续版本升级时对所有捕获行再补一次（只追加，已修改的名称 / 权重仍不改动）。
///
/// 返回改了几条提示词。
pub fn run_loras_backfill(conn: &rusqlite::Connection) -> rusqlite::Result<usize> {
    let first_run = loras_backfill_marker(conn)?.is_none();
    let updated = backfill_loras(conn, first_run)?;
    mark_loras_backfill_done(conn)?;
    Ok(updated)
}

/// 把捕获图里能认出的 LoRA **补进** `prompts.loras`。返回改了几条提示词。
///
/// # 为什么需要它（2026-10-22 修 `graph_parse` 之后）
///
/// 那之前 `Lora Loader Stack (rgthree)` 这类第三方节点的 LoRA 整批没被识别，已经入库的
/// `prompts.loras` 不会自动变化 —— 重开 App 仍显示"少几条"。这里按**捕获时的
/// 原始节点图**（`capture_runs.raw`）重解析一遍，把缺的补上。
///
/// # 四条约束（避免破坏既有数据）
///
///  1. `only_untouched` = `true` 时**只碰 `updated_at == created_at` 的行**（= 入库后没被
///     已编辑过）；`false` 时（版本升级那趟）对所有捕获行都检查，但下一条保证不破坏；
///  2. **只追加、不覆盖**：解析出来但原列表里没有的名字才 push；已有名字的权重、顺序
///     原样保留（老记录里 `Krea2ControlLoRALoader` 本来就是对的那一条）；
///  3. **解析结果为空就跳过**：绝不用一次解析失败去清空已有数据；
///  4. 走 `UPDATE prompts SET loras = …`，`trg_prompts_touch` 会把 `updated_at` 顶上去，
///     所以同一行不会被反复改写，同步账本也会记一笔。
pub fn backfill_loras(
    conn: &rusqlite::Connection,
    only_untouched: bool,
) -> rusqlite::Result<usize> {
    // 先把要处理的行**全读出来**再更新：同一个连接上边读游标边写同一张表，
    // 不同 SQLite 版本的行为不一致（有版本会 `database table is locked`）。
    let rows: Vec<(i64, Option<String>, String)> = {
        let sql = if only_untouched {
            "SELECT p.id, p.loras, c.raw
               FROM prompts p
               JOIN capture_runs c ON c.prompt_id = p.id
              WHERE c.raw IS NOT NULL
                AND p.updated_at = p.created_at
              ORDER BY p.id"
        } else {
            "SELECT p.id, p.loras, c.raw
               FROM prompts p
               JOIN capture_runs c ON c.prompt_id = p.id
              WHERE c.raw IS NOT NULL
              ORDER BY p.id"
        };
        let mut stmt = conn.prepare(sql)?;
        let rows = stmt
            .query_map([], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        rows
    };

    let mut updated = 0usize;
    for (prompt_id, stored_raw, raw) in rows {
        let Some(parsed) = captured_loras(&raw) else {
            continue;
        };
        if parsed.is_empty() {
            continue;
        }
        // 库中已有的（含手动修改的）按原样保留，只追加缺失项。
        let mut merged: Vec<(String, f64)> = crate::web::models::parse_loras(stored_raw.as_deref())
            .into_iter()
            .map(|lora| (lora.name, lora.weight))
            .collect();
        let mut added = 0usize;
        for lora in parsed {
            if !merged.iter().any(|(name, _)| *name == lora.name) {
                merged.push((lora.name, lora.weight));
                added += 1;
            }
        }
        if added == 0 {
            continue;
        }
        let encoded = json!(merged
            .iter()
            .map(|(name, weight)| json!({ "name": name, "weight": weight }))
            .collect::<Vec<_>>())
        .to_string();
        conn.execute(
            "UPDATE prompts SET loras = ?1 WHERE id = ?2",
            params![encoded, prompt_id],
        )?;
        updated += 1;
    }
    Ok(updated)
}

/// 从 `capture_runs.raw` 里抠出 API 节点图并解析 LoRA。
///
/// raw 有三种历史形状（见 [`crate::comfy::capture::history`]）：`{prompt: 图}`、
/// `{prompt: {prompt: 图, extra_data}}`、`{prompt: [id, uuid, 图]}` —— 统一交给
/// `history::parse`，再用 `api_graph_of` 挡掉"看着像对象、其实是界面格式"的脏数据。
fn captured_loras(raw: &str) -> Option<Vec<crate::workflow::graph_parse::LoraRef>> {
    let doc: Value = serde_json::from_str(raw).ok()?;
    let graph = crate::comfy::capture::history::parse(&doc).graph?;
    let graph = crate::workflow::workflow_fit::api_graph_of(Some(&graph))?;
    Some(crate::workflow::graph_parse::parse(Some(&graph)).loras)
}

// ---------------------------------------------------------------------------
//  老提示词的"运行时正向提示词"回填（2026-10-25）
// ---------------------------------------------------------------------------

/// `app_settings` 里"运行时提示词回填跑到哪一版"的键。
pub const PROMPT_BACKFILL_KEY: &str = "capture.prompts.backfill";

/// 当前回填规则版本。以后**再改提取规则**就 +1（启动时会重扫一遍空正向的行）。
///
/// 2（2026-10-30）：`CLIPTextEncode.text` 改成连线的图（正文在上游
/// `PrimitiveStringMultiline.value`）以前解析成空 —— 这类行也要重扫一遍。
pub const PROMPT_BACKFILL_VERSION: i64 = 2;

fn prompt_backfill_marker(conn: &rusqlite::Connection) -> rusqlite::Result<Option<i64>> {
    use rusqlite::OptionalExtension;
    let raw: Option<String> = conn
        .query_row(
            "SELECT v FROM app_settings WHERE k = ?1",
            [PROMPT_BACKFILL_KEY],
            |row| row.get(0),
        )
        .optional()?;
    Ok(raw
        .as_deref()
        .and_then(|text| text.trim().parse::<i64>().ok()))
}

/// 回填还要不要跑（没有标记 / 标记低于当前版本 → `true`）。
pub fn prompt_backfill_needed(conn: &rusqlite::Connection) -> rusqlite::Result<bool> {
    Ok(prompt_backfill_marker(conn)?.unwrap_or(0) < PROMPT_BACKFILL_VERSION)
}

/// 记下"这一版回填已经跑过"。
pub fn mark_prompt_backfill_done(conn: &rusqlite::Connection) -> rusqlite::Result<()> {
    conn.execute(
        "INSERT INTO app_settings (k, v) VALUES (?1, ?2)
         ON CONFLICT(k) DO UPDATE SET v = excluded.v, \
            updated_at = strftime('%Y-%m-%dT%H:%M:%fZ','now')",
        params![PROMPT_BACKFILL_KEY, PROMPT_BACKFILL_VERSION.to_string()],
    )?;
    Ok(())
}

/// 启动时跑的那一趟，返回补了几条提示词。
pub fn run_prompt_backfill(conn: &rusqlite::Connection) -> rusqlite::Result<usize> {
    let updated = backfill_runtime_prompts(conn)?;
    mark_prompt_backfill_done(conn)?;
    Ok(updated)
}

/// 把**当时没解析出来**的正向提示词补进 `prompts.positive_prompt`（只补空的那一批）。
///
/// # 为什么需要它
///
/// 1. Krea2 r2i 的 `TextGenerate`（本地看图 / 扩写模型）在跑的时候才写出最终提示词，
///    节点图里只有 system prompt 和空槽。2026-10-25 之前入库的那些行因此
///    `positive_prompt = ''`（现场：`test_00901_.png`）。那次运行的 `/history` 条目
///    （`capture_runs.raw`）里其实**有**最终文本（`outputs["55"].text`），这里补一遍。
/// 2. 编码器 `text` 是连线的图（正文在上游 `PrimitiveStringMultiline.value`）以前也被
///    解析成空（现场：`test_01357_.png`，2026-10-30 修）。入库规则改了之后，用同一份
///    graph 重新解析一次就能补上 —— 与"新捕获入库"走**同一个** [`graph_parse::parse`]。
///
/// # 四条纪律
///
/// 1. **只处理正向为空的行**（`TRIM(positive_prompt) = ''`）—— 手写或已解析的内容不改动；
/// 2. **只认能证明"喂给了正向条件"的文本**：先看 [`graph_parse::final_positive`] 的运行时输出，
///    再退回 [`graph_parse::parse`] 的解析结果；找不到就跳过，绝不拿旁边的备注 / 负向顶替；
/// 3. **解析失败不清空、不报错**：脏 raw 直接跳过（老库里有截断的）；
/// 4. `UPDATE` 会顶 `updated_at`，所以同一行不会被反复改写，同步账本也会记一笔。
pub fn backfill_runtime_prompts(conn: &rusqlite::Connection) -> rusqlite::Result<usize> {
    // 同一批先全读出来再更新（理由同 `backfill_loras`：边读游标边写同一张表不可靠）
    let rows: Vec<(i64, String)> = {
        let mut stmt = conn.prepare(
            "SELECT p.id, c.raw
               FROM prompts p
               JOIN capture_runs c ON c.prompt_id = p.id
              WHERE TRIM(COALESCE(p.positive_prompt, '')) = ''
                AND c.raw IS NOT NULL
              ORDER BY p.id, c.id",
        )?;
        let rows = stmt
            .query_map([], |row| Ok((row.get(0)?, row.get(1)?)))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        rows
    };

    let mut updated = 0usize;
    let mut done: Vec<i64> = Vec::new();
    for (prompt_id, raw) in rows {
        if done.contains(&prompt_id) {
            continue;
        }
        let Ok(doc) = serde_json::from_str::<Value>(&raw) else {
            continue;
        };
        let history = crate::comfy::capture::history::parse(&doc);
        let Some(graph) = history.graph.as_ref().and_then(Value::as_object) else {
            continue;
        };
        let outputs = doc.get("outputs").and_then(Value::as_object);
        let text =
            crate::workflow::graph_parse::final_positive(Some(graph), outputs).or_else(|| {
                let positive = crate::workflow::graph_parse::parse(Some(graph)).positive;
                (!positive.trim().is_empty()).then_some(positive)
            });
        let Some(text) = text else {
            continue;
        };
        let text = text.trim();
        if text.is_empty() {
            continue;
        }
        conn.execute(
            "UPDATE prompts SET positive_prompt = ?1 WHERE id = ?2",
            params![text, prompt_id],
        )?;
        done.push(prompt_id);
        updated += 1;
    }
    Ok(updated)
}

// ---------------------------------------------------------------------------
//  老产物的 NSFW 标记回填（2026-12-06）
// ---------------------------------------------------------------------------

/// `app_settings` 里"NSFW 标记回填跑到哪一版"的键（与 `capture.loras.backfill` 同一个模式）。
pub const NSFW_BACKFILL_KEY: &str = "capture.nsfw.backfill";

/// 当前回填规则版本。以后改 [`crate::library::nsfw`] 的判据就 +1，会把存量再扫一遍。
pub const NSFW_BACKFILL_VERSION: i64 = 1;

fn nsfw_backfill_marker(conn: &rusqlite::Connection) -> rusqlite::Result<Option<i64>> {
    use rusqlite::OptionalExtension;
    let raw: Option<String> = conn
        .query_row(
            "SELECT v FROM app_settings WHERE k = ?1",
            [NSFW_BACKFILL_KEY],
            |row| row.get(0),
        )
        .optional()?;
    Ok(raw.and_then(|text| text.trim().parse::<i64>().ok()))
}

/// 需要跑吗（没有标记或标记低于当前版本）。
pub fn nsfw_backfill_needed(conn: &rusqlite::Connection) -> rusqlite::Result<bool> {
    Ok(nsfw_backfill_marker(conn)?.unwrap_or(0) < NSFW_BACKFILL_VERSION)
}

/// 记下这一版跑过了。
pub fn mark_nsfw_backfill_done(conn: &rusqlite::Connection) -> rusqlite::Result<()> {
    conn.execute(
        "INSERT INTO app_settings (k, v) VALUES (?1, ?2)
         ON CONFLICT(k) DO UPDATE SET v = excluded.v, \
            updated_at = strftime('%Y-%m-%dT%H:%M:%fZ','now')",
        params![NSFW_BACKFILL_KEY, NSFW_BACKFILL_VERSION.to_string()],
    )?;
    Ok(())
}

/// 启动时跑的那一趟，返回补标了几张产物。
pub fn run_nsfw_backfill(
    conn: &rusqlite::Connection,
) -> Result<usize, crate::library::repo::WriteError> {
    let updated = backfill_nsfw_media(conn)?;
    mark_nsfw_backfill_done(conn)?;
    Ok(updated)
}

/// 把"提示词本身写着成人内容、但产物没被标记"的老数据补上 NSFW。
///
/// 现场（2026-12-06 真库）：提示词里明确写着 `nsfw` / `explicit anatomy` / `uncensored`
/// 的 6 张图，`media_assets.nsfw` 全是 0 —— 因为标记只认 AI 声明与手动标记。
///
/// 纪律与 LoRA 回填一致：**只做 0 → 1**，不改已经标记过的、不碰没有提示词的孤儿产物、
/// 整个扫描在一个写事务里（调用方 `state.write` 提供）。同一版本只跑一次。
pub fn backfill_nsfw_media(
    conn: &rusqlite::Connection,
) -> Result<usize, crate::library::repo::WriteError> {
    let rows: Vec<(i64, String)> = {
        let mut stmt = conn.prepare(
            "SELECT m.id, p.positive_prompt
               FROM media_assets m
               JOIN prompts p ON p.id = m.prompt_id
              WHERE m.nsfw = 0
                AND TRIM(COALESCE(p.positive_prompt, '')) <> ''
              ORDER BY m.id",
        )?;
        let found = stmt
            .query_map([], |row| Ok((row.get(0)?, row.get(1)?)))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        found
    };

    let mut updated = 0usize;
    for (media_id, positive) in rows {
        if !crate::library::nsfw::looks_nsfw(&positive) {
            continue;
        }
        conn.execute(
            "UPDATE media_assets SET nsfw = 1 WHERE id = ?1",
            params![media_id],
        )?;
        updated += 1;
    }
    Ok(updated)
}

// ---------------------------------------------------------------------------
//  一次运行 → 入库
// ---------------------------------------------------------------------------

/// 一个待入库的产物条目（Kotlin `IngestOutput`）。
#[derive(Debug, Clone, PartialEq)]
pub struct IngestOutput {
    pub filename: String,
    pub subfolder: Option<String>,
    pub type_field: Option<String>,
    pub kind: Option<String>,
    pub node_id: Option<String>,
    pub node_type: Option<String>,
}

/// 一次运行的捕获请求（Kotlin `IngestRequest` 的**子集**：轮询这条路用得到的那些）。
#[derive(Debug, Clone)]
pub struct IngestRequest {
    pub run_key: String,
    pub source: String,
    pub status: String,
    pub error: Option<String>,
    pub comfy_url: Option<String>,
    pub output_dir: Option<String>,
    pub prompt: Option<Value>,
    pub workflow: Option<Value>,
    pub outputs: Vec<IngestOutput>,
    /// 调用方声明的成人内容标记（`comfy_submit(nsfw=true)` / 导入接口的 `extra.nsfw`）。
    ///
    /// 入库时**还会叠加提示词推断**（[`crate::library::nsfw::looks_nsfw`]）：轮询这条路
    /// 拿不到任何声明，用户自己在 ComfyUI 里跑的 NSFW 图只能靠正文认出来。
    pub nsfw: bool,
    pub title: Option<String>,
    pub notes: Option<String>,
    pub tags: Vec<String>,
    pub raw: Option<Value>,
}

/// 入库结果（Kotlin `IngestResult`；形状与键序都照它）。
#[derive(Debug, Clone, Default)]
pub struct IngestResult {
    pub run_key: String,
    pub prompt_id: Option<i64>,
    pub created: bool,
    pub media_ids: Vec<i64>,
    pub imported: i64,
    pub duplicates: i64,
    pub failed: i64,
    pub already_captured: bool,
    pub message: Option<String>,
}

impl IngestResult {
    /// Kotlin 是 `@Serializable` + `encodeDefaults=true` + 省略 null：
    /// 除 `promptId` / `message` 外**所有键都在**（哪怕值是默认值）。
    pub fn to_json(&self) -> Value {
        let mut out = Map::new();
        out.insert("runKey".into(), json!(self.run_key));
        if let Some(id) = self.prompt_id {
            out.insert("promptId".into(), json!(id));
        }
        out.insert("created".into(), json!(self.created));
        out.insert("mediaIds".into(), json!(self.media_ids));
        out.insert("imported".into(), json!(self.imported));
        out.insert("duplicates".into(), json!(self.duplicates));
        out.insert("failed".into(), json!(self.failed));
        out.insert("alreadyCaptured".into(), json!(self.already_captured));
        if let Some(message) = &self.message {
            out.insert("message".into(), json!(message));
        }
        Value::Object(out)
    }
}

/// 从一条 `/history` 条目拼出捕获请求（Kotlin `buildIngestRequest`）。
pub fn build_ingest_request(
    run_key: &str,
    entry: &Value,
    config: &CaptureConfig,
    is_error: bool,
) -> IngestRequest {
    let history = crate::comfy::capture::history::parse(entry);
    let graph_object = history.graph.as_ref().and_then(Value::as_object);
    let outputs = collect_outputs(entry, graph_object);
    IngestRequest {
        run_key: run_key.to_string(),
        source: "ComfyUI".to_string(),
        status: if is_error {
            "error".to_string()
        } else {
            "success".to_string()
        },
        error: None,
        comfy_url: Some(config.comfy_url.clone()),
        output_dir: config.output_dir.clone(),
        prompt: history.graph.clone(),
        workflow: history.workflow.clone(),
        outputs,
        nsfw: false,
        title: None,
        notes: None,
        tags: Vec::new(),
        raw: Some(entry.clone()),
    }
}

/// `entry["outputs"]` → 产物条目（Kotlin `buildIngestRequest` 里那个循环）。
fn collect_outputs(entry: &Value, graph: Option<&Map<String, Value>>) -> Vec<IngestOutput> {
    let Some(outputs) = entry.get("outputs").and_then(Value::as_object) else {
        return Vec::new();
    };
    let mut out: Vec<IngestOutput> = Vec::new();
    for (node_id, node_output) in outputs {
        let Some(node) = node_output.as_object() else {
            continue;
        };
        let node_type = graph
            .and_then(|g| g.get(node_id))
            .and_then(|n| n.get("class_type"))
            .and_then(Value::as_str)
            .map(str::to_string);
        for key in ["images", "gifs", "audio", "video", "videos", "files"] {
            let Some(items) = node.get(key).and_then(Value::as_array) else {
                continue;
            };
            for item in items {
                let Some(item) = item.as_object() else {
                    continue;
                };
                let Some(filename) = item.get("filename").and_then(Value::as_str) else {
                    continue;
                };
                out.push(IngestOutput {
                    filename: filename.to_string(),
                    subfolder: item
                        .get("subfolder")
                        .and_then(Value::as_str)
                        .map(str::to_string),
                    type_field: item
                        .get("type")
                        .and_then(Value::as_str)
                        .map(str::to_string)
                        .or_else(|| Some("output".to_string())),
                    kind: None,
                    node_id: Some(node_id.clone()),
                    node_type: node_type.clone(),
                });
            }
        }
    }
    out
}

/// 已经抢到运行锁之后的实际入库（Kotlin `ingestClaimed`）。
///
/// `async` 的唯一理由是**下载兜底**（本地 output 目录里没有那份文件时才走 HTTP）。
pub async fn ingest_claimed(
    state: &AppState,
    req: &IngestRequest,
    config: &CaptureConfig,
) -> IngestResult {
    let run_key = req.run_key.clone();
    let source = if req.source.trim().is_empty() {
        "ComfyUI"
    } else {
        req.source.as_str()
    };
    match ingest_inner(state, req, config, source).await {
        Ok(result) => result,
        Err(message) => {
            let _ = finish_run(state, &run_key, None, "error", 0, None, Some(&message));
            IngestResult {
                run_key: run_key.clone(),
                message: Some(format!("捕获失败: {message}")),
                ..Default::default()
            }
        }
    }
}

async fn ingest_inner(
    state: &AppState,
    req: &IngestRequest,
    config: &CaptureConfig,
    source: &str,
) -> Result<IngestResult, String> {
    let run_key = req.run_key.clone();
    let graph = req.prompt.as_ref().and_then(Value::as_object);
    let mut parsed = crate::workflow::graph_parse::parse(graph);
    // **运行时才生成的提示词**（Krea2 r2i 的 `TextGenerate → ComfySwitchNode → PreviewAny → CLIPTextEncode`）：
    // 节点图里只有 system prompt 与空槽，最终那一整段话只出现在 `/history` 的 `outputs` 里。
    // 不在此处补齐时，画廊详情中的提示词会一直为空（`test_00901_.png` 即如此）。
    let runtime_outputs = req
        .raw
        .as_ref()
        .and_then(|entry| entry.get("outputs"))
        .and_then(Value::as_object);
    if let Some(text) = crate::workflow::graph_parse::final_positive(graph, runtime_outputs) {
        let trimmed = text.trim();
        if !trimmed.is_empty() {
            parsed.positive = trimmed.to_string();
        }
    }

    // 标签：只保留调用方显式给定的标签；配置里的静态自动标签已停用。
    let mut tags: Vec<String> = Vec::new();
    for tag in &req.tags {
        if !tag.trim().is_empty() {
            push_unique(&mut tags, tag.trim());
        }
    }
    // 自动标签：只从**这次真正解析出来的**底模 / 实际启用的 LoRA / 类型推断。
    // 与「给存量补标签」共用同一个纯函数，两条路的标签集合不会分叉。
    //
    // NSFW 标记有两个来源，**缺一不可**：
    //  ① 调用方声明（`comfy_submit(nsfw=true)` / 导入接口的 `extra.nsfw`）；
    //  ② 提示词本身就是成人内容（`library::nsfw`）—— 用户自己在 ComfyUI 里跑的那批
    //     没有任何声明，只有这条能认出来。标记仍然保留，但不再生成 NSFW 标签。
    let inferred_nsfw = crate::library::nsfw::looks_nsfw(&parsed.positive);
    let nsfw = req.nsfw || inferred_nsfw;
    let auto_tags = crate::library::auto_tag::infer(&parsed);

    // 只收真正的输出：文件名非空 + type 空或 output（大小写不敏感），并按三元组去重
    let mut files: Vec<&IngestOutput> = Vec::new();
    let mut seen: Vec<(String, String, String)> = Vec::new();
    for item in &req.outputs {
        if item.filename.trim().is_empty() {
            continue;
        }
        let type_field = item.type_field.clone().unwrap_or_default();
        if !type_field.trim().is_empty() && !type_field.eq_ignore_ascii_case("output") {
            continue;
        }
        let key = (
            item.filename.clone(),
            item.subfolder.clone().unwrap_or_default(),
            if type_field.trim().is_empty() {
                "output".to_string()
            } else {
                type_field
            },
        );
        if seen.contains(&key) {
            continue;
        }
        seen.push(key);
        files.push(item);
    }

    if files.is_empty() {
        let status = if req.status == "error" {
            "error"
        } else {
            "empty"
        };
        finish_run(state, &run_key, None, status, 0, None, req.error.as_deref())
            .map_err(|e| e.human().to_string())?;
        return Ok(IngestResult {
            run_key,
            message: Some(if status == "error" {
                "这次运行执行失败，只记录了日志".to_string()
            } else {
                "这次运行没有产出文件".to_string()
            }),
            ..Default::default()
        });
    }

    let title = make_title(req, &parsed, &files);
    // 优先存界面格式工作流（能拖回 ComfyUI）；没有就把 API 节点图原样存下来
    let workflow_json = req
        .workflow
        .as_ref()
        .or(req.prompt.as_ref())
        .map(|v| v.to_string());

    let prompt_id = state
        .write(|tx| {
            create_captured_prompt(
                tx,
                &parsed,
                &title,
                source,
                Some(&run_key),
                workflow_json.as_deref(),
                &tags,
                &auto_tags,
                req.notes.as_deref(),
            )
        })
        .map_err(|e| e.human().to_string())?;

    let comfy_url = req
        .comfy_url
        .clone()
        .unwrap_or_else(|| config.comfy_url.clone())
        .trim_end_matches('/')
        .to_string();
    let output_dir = req.output_dir.clone().or_else(|| config.output_dir.clone());

    let mut imported = 0i64;
    let mut duplicates = 0i64;
    let mut failed = 0i64;
    let mut media_ids: Vec<i64> = Vec::new();
    for item in &files {
        let local = resolve_local_output(output_dir.as_deref(), item);
        let mut source_path = local.clone();
        let mut is_temp = false;
        if source_path.is_none() && config.download_fallback && !comfy_url.is_empty() {
            source_path = download_output(&comfy_url, item, state).await;
            is_temp = source_path.is_some();
        }
        let Some(path) = source_path else {
            failed += 1;
            continue;
        };
        let kind_hint = kind_for(item);
        match import_file(
            state,
            &path,
            &item.filename,
            Some(&kind_hint),
            Some(prompt_id),
            None,
            source,
            Some(&run_key),
            workflow_json.as_deref(),
            req.notes.as_deref(),
            &tags,
            &auto_tags,
            is_temp,
            nsfw,
        ) {
            Imported::Created { media_id, .. } => {
                imported += 1;
                media_ids.push(media_id);
            }
            Imported::Duplicate { existing_id } => {
                duplicates += 1;
                // **产物入口照样要给**：文件内容早就在库里（同一次运行被轮询先收下，
                // 或者同 seed 重跑出一模一样的文件），那条已有产物就是这次的结果。
                // 以前只计数、不收 id：表现是"跑完了、对话里没有入口"，而图明明在画廊里
                // （真库 2026-11-20 有 2 次"与已有文件相同"落在这一档）。
                if !media_ids.contains(&existing_id) {
                    media_ids.push(existing_id);
                }
            }
            Imported::Failed { .. } => failed += 1,
        }
    }

    finish_run(
        state,
        &run_key,
        Some(prompt_id),
        "success",
        imported,
        Some(&title),
        None,
    )
    .map_err(|e| e.human().to_string())?;

    // 这次运行可能是某条回复里 `comfy_submit` 超时后才跑完的：把产物 id 等补回
    // 发起那一轮的工具结果 / 消息块，气泡最下方的产物入口才认得它。
    // 挂不上不能把已经入库的产物判成失败；如实记日志，启动回填会再试。
    if let Err(error) =
        crate::ai::artifact_links::on_run_ingested(state, &run_key, Some(prompt_id), &media_ids)
    {
        eprintln!(
            "[capture] 产物已入库，但补回对话里的产物入口失败（runKey={run_key}）：{}",
            error.human()
        );
    }

    Ok(IngestResult {
        run_key,
        prompt_id: Some(prompt_id),
        created: true,
        media_ids,
        imported,
        duplicates,
        failed,
        already_captured: false,
        message: None,
    })
}

/// 标题（Kotlin `makeTitle`）：显式标题 → 保存节点的 filename_prefix → 文件名（去掉扩展名）。
fn make_title(
    req: &IngestRequest,
    parsed: &crate::workflow::graph_parse::Parsed,
    files: &[&IngestOutput],
) -> String {
    let prefix = req
        .title
        .clone()
        .filter(|t| !t.trim().is_empty())
        .or_else(|| parsed.title_hint.clone())
        .or_else(|| {
            files.first().map(|f| {
                let stem = f
                    .filename
                    .rsplit_once('.')
                    .map(|(head, _)| head)
                    .unwrap_or(&f.filename);
                stem.trim_end_matches(['_', ' ', '-']).to_string()
            })
        });
    let base = prefix
        .filter(|t| !t.trim().is_empty())
        .unwrap_or_else(|| "ComfyUI 生成".to_string());
    let full = match parsed.seed {
        Some(seed) => format!("{base} · seed {seed}"),
        None => base,
    };
    take_chars(&full, 250)
}

/// 本地输出文件（Kotlin `resolveLocalOutput`）：`<outputDir>/<subfolder>/<filename>`。
fn resolve_local_output(output_dir: Option<&str>, item: &IngestOutput) -> Option<PathBuf> {
    let dir = output_dir?.trim();
    if dir.is_empty() {
        return None;
    }
    let mut path = PathBuf::from(dir);
    if let Some(subfolder) = item.subfolder.as_deref().filter(|s| !s.trim().is_empty()) {
        path.push(subfolder);
    }
    path.push(&item.filename);
    // 词法归一化（`..` 不进文件系统）：路径来自 ComfyUI 的返回值，不能直接信
    let normalized = crate::tools::policy::normalize_lexical(&path);
    normalized.is_file().then_some(normalized)
}

/// HTTP 下载兜底（Kotlin `downloadOutput`）：`GET /view?filename=&subfolder=&type=`。
async fn download_output(
    comfy_url: &str,
    item: &IngestOutput,
    state: &AppState,
) -> Option<PathBuf> {
    let mut query = format!("filename={}", url_encode(&item.filename));
    if let Some(subfolder) = item.subfolder.as_deref().filter(|s| !s.trim().is_empty()) {
        query.push_str(&format!("&subfolder={}", url_encode(subfolder)));
    }
    let type_field = item
        .type_field
        .clone()
        .unwrap_or_else(|| "output".to_string());
    query.push_str(&format!("&type={}", url_encode(&type_field)));
    let url = format!("{comfy_url}/view?{query}");

    let tmp_dir = state
        .media_dir()
        .parent()
        .unwrap_or(state.media_dir())
        .join("tmp");
    std::fs::create_dir_all(&tmp_dir).ok()?;
    let ext = {
        let ext = crate::media::media_upload::extension_of(&item.filename);
        if ext.is_empty() {
            "bin".to_string()
        } else {
            ext
        }
    };
    let tmp = tmp_dir.join(format!("capture-{}.{ext}", random_suffix()));

    let bytes = crate::comfy::comfy_client::get_bytes(&url, 300)
        .await
        .ok()?;
    std::fs::write(&tmp, &bytes).ok()?;
    Some(tmp)
}

/// 产物类型（Kotlin `kindFor`）：提交方声明 → 节点类型线索 → 扩展名。
fn kind_for(item: &IngestOutput) -> String {
    if let Some(kind) = item
        .kind
        .as_deref()
        .map(str::to_uppercase)
        .filter(|k| crate::media::media_upload::KINDS.contains(&k.as_str()))
    {
        return kind;
    }
    let node = item.node_type.as_deref().unwrap_or("").to_lowercase();
    let ext = crate::media::media_upload::extension_of(&item.filename);
    if node.contains("audio") && node.contains("save") {
        return "AUDIO".into();
    }
    if node.contains("previewaudio") {
        return "AUDIO".into();
    }
    if node.contains("videocombine") || node.contains("savevideo") || node.contains("savewebm") {
        return "VIDEO".into();
    }
    if node.contains("animated") {
        return "VIDEO".into();
    }
    if AUDIO_EXT.contains(&ext.as_str()) {
        return "AUDIO".into();
    }
    if VIDEO_EXT.contains(&ext.as_str()) {
        return "VIDEO".into();
    }
    if IMAGE_EXT.contains(&ext.as_str()) {
        return "IMAGE".into();
    }
    crate::media::media_upload::kind_of(&item.filename, None)
}

const IMAGE_EXT: [&str; 8] = ["png", "jpg", "jpeg", "webp", "gif", "bmp", "tif", "tiff"];
const VIDEO_EXT: [&str; 6] = ["mp4", "webm", "mov", "mkv", "avi", "m4v"];
const AUDIO_EXT: [&str; 7] = ["mp3", "wav", "flac", "ogg", "m4a", "aac", "opus"];

// ---------------------------------------------------------------------------
//  轮询
// ---------------------------------------------------------------------------

/// 跑一轮轮询：把 `/history` 里还没捕获的完成项收进来（Kotlin `pollOnce`）。
///
/// 返回 `CapturePollResult` 的 JSON：`{ok, checked, newRuns, newMedia, message?}`。
pub async fn poll_once(state: &AppState, config: &CaptureConfig) -> Value {
    let mut result = Map::new();
    result.insert("ok".into(), json!(false));
    result.insert("checked".into(), json!(0));
    result.insert("newRuns".into(), json!(0));
    result.insert("newMedia".into(), json!(0));

    let base = config.comfy_url.trim().trim_end_matches('/').to_string();
    let history = match crate::comfy::comfy_client::get_json(&format!(
        "{base}/history?max_items=100"
    ))
    .await
    {
        Ok(value) => value,
        Err(message) => {
            result.insert(
                "message".into(),
                json!(format!("连不上 ComfyUI（{base}）：{message}")),
            );
            return Value::Object(result);
        }
    };
    let Some(latest_entries) = history.as_object() else {
        result.insert("message".into(), json!("ComfyUI /history 返回格式异常"));
        return Value::Object(result);
    };

    // 离线期间如果 ComfyUI 一直开着，这段时间跑完的任务都留在它的 `/history` 里。
    // 这里平时只取最近 100 条；一旦**这个窗口里最老的一条在库里从没见过**，就说明
    // 窗口外很可能还有没见过的运行（例如离线跑了一大批，或首次使用）。
    // 这时改拉完整 `/history`，否则更早的那批永远轮不到。
    let latest_existing = existing_runs(state, latest_entries.keys().map(String::as_str));
    let needs_full_history = latest_entries
        .keys()
        .next()
        .is_some_and(|oldest| !latest_existing.contains_key(oldest));
    let full_history = if needs_full_history {
        // 完整历史可能比一页大很多（尤其离线积压时），给更长的超时。
        match crate::comfy::comfy_client::get_json_with_timeout(&format!("{base}/history"), 60)
            .await
        {
            Ok(Value::Object(map)) => Some(map),
            Ok(_) => {
                result.insert("message".into(), json!("ComfyUI /history 返回格式异常"));
                return Value::Object(result);
            }
            Err(message) => {
                result.insert(
                    "message".into(),
                    json!(format!("读取 ComfyUI 完整历史失败（{base}）：{message}")),
                );
                return Value::Object(result);
            }
        }
    } else {
        None
    };
    let entries = full_history.as_ref().unwrap_or(latest_entries);
    let existing = if full_history.is_some() {
        existing_runs(state, entries.keys().map(String::as_str))
    } else {
        latest_existing
    };

    let mut checked = 0i64;
    let mut new_runs = 0i64;
    let mut new_media = 0i64;

    // history 按提交顺序返回（旧 → 新），**必须顺着这个顺序收**。
    //
    // ⚠ 修复：此前使用 `entries.iter().rev()`（优先取最新），因此"在 ComfyUI
    // 界面里自己跑的一批"会被**倒着**入库 —— 画廊按 `created_at DESC` 排，最后看到的是
    // 整批反过来（真库 11-09 那批 `test_01452_`…`test_01469_` 的 id 就是 1469→1452）。
    // 反着收只是想"最新的先看见"，代价却是**顺序错乱**；`max_per_poll` 本来就把单轮
    // 处理量卡住了，顺着收最多让更新的那几条等下一轮（默认 4 秒），不该拿顺序换。
    //
    // ⚠ 但**不能无条件顺着收重试项**：`empty` / `error` 是可以反复重抢的（见
    // [`can_reclaim`]），一批永远出不了图的老记录会霸占 `max_per_poll`，把后面新跑出来的
    // 运行**永久饿死**。所以分两段：先按时间顺序收"库里还没见过的运行"，剩下的额度才用来
    // 重试 `empty` / `error` / 卡死的 `running`（`existing_runs` 按 key 查库，与窗口大小无关）。
    let ready = |entry: &Value| -> bool {
        let status_object = entry.get("status").and_then(Value::as_object);
        let completed = status_object
            .and_then(|s| s.get("completed"))
            .and_then(Value::as_bool)
            .unwrap_or(false);
        let is_error = status_object
            .and_then(|s| s.get("status_str"))
            .and_then(Value::as_str)
            == Some("error");
        let has_outputs = entry
            .get("outputs")
            .and_then(Value::as_object)
            .map(|o| !o.is_empty())
            .unwrap_or(false);
        completed || is_error || has_outputs
    };
    let mut queue: Vec<(&String, &Value)> = Vec::new();
    for (run_key, entry) in entries.iter() {
        if ready(entry) && !existing.contains_key(run_key) {
            queue.push((run_key, entry));
        }
    }
    for (run_key, entry) in entries.iter() {
        if !ready(entry) {
            continue;
        }
        match existing.get(run_key).map(String::as_str) {
            Some("empty") | Some("error") | Some("running") => queue.push((run_key, entry)),
            _ => {}
        }
    }

    for (run_key, entry) in queue {
        if checked >= config.max_per_poll.max(1) {
            break;
        }
        let status_str = entry
            .get("status")
            .and_then(Value::as_object)
            .and_then(|s| s.get("status_str"))
            .and_then(Value::as_str)
            .map(str::to_string);
        // 应用自己提交的那一跑（`comfy_submit` 记在内存里的提交清单）要如实标成
        // `ComfyHub`：轮询可能比提交方先看到 `/history`，先插进去的那一行决定了
        // 「查找最近工作流」把它归到哪一组。
        let submitted_by = if state.submissions.find(run_key).is_some() {
            "ComfyHub"
        } else {
            "ComfyUI"
        };
        let claim = match begin_run(
            state,
            run_key,
            "ComfyUI",
            submitted_by,
            Some(entry),
            false,
            false,
        ) {
            Ok(claim) => claim,
            Err(_) => continue,
        };
        if !claim.claimed {
            continue;
        }
        checked += 1;
        let mut request = build_ingest_request(
            run_key,
            entry,
            config,
            status_str.as_deref() == Some("error"),
        );
        // `comfy_submit(nsfw=true)` 可能已经先把这一跑记成成人内容（见 `RunClaim::nsfw`）：
        // 轮询先到的时候必须把标记带进入库，否则产物会被收成 `nsfw=0`。
        request.nsfw = claim.nsfw;
        let outcome = ingest_claimed(state, &request, config).await;
        if outcome.imported > 0 {
            new_runs += 1;
            new_media += outcome.imported;
        }
    }

    result.insert("ok".into(), json!(true));
    result.insert("checked".into(), json!(checked));
    result.insert("newRuns".into(), json!(new_runs));
    result.insert("newMedia".into(), json!(new_media));
    Value::Object(result)
}

/// 这 ≤100 个 history key 在库里已经是什么状态（**只读**）。
///
/// 用 `IN (...)` 分块查，走 `capture_runs.run_key` 的唯一索引；查不到（或库暂时读不了）
/// 一律当"没见过" —— 宁可让 [`begin_run`] 再判一次，也不要把新运行误当重试。
fn existing_runs<'a>(
    state: &AppState,
    keys: impl Iterator<Item = &'a str>,
) -> HashMap<String, String> {
    let keys: Vec<&str> = keys.collect();
    let mut out = HashMap::new();
    for chunk in keys.chunks(50) {
        let marks = vec!["?"; chunk.len()].join(",");
        let sql = format!("SELECT run_key, status FROM capture_runs WHERE run_key IN ({marks})");
        let rows: Result<Vec<(String, String)>, ApiError> = state.with(|conn| {
            let mut stmt = conn.prepare(&sql)?;
            let rows = stmt
                .query_map(rusqlite::params_from_iter(chunk.iter()), |row| {
                    Ok((
                        row.get::<_, String>(0)?,
                        row.get::<_, Option<String>>(1)?.unwrap_or_default(),
                    ))
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        });
        if let Ok(rows) = rows {
            out.extend(rows);
        }
    }
    out
}

// ---------------------------------------------------------------------------
//  小工具
// ---------------------------------------------------------------------------

/// 按**字符**截断（Kotlin 的 `String.take(n)` 是 UTF-16 码元；这里按 Unicode 标量，
/// 差异只在 emoji 上，而这种文本里没有 —— 但**别换成按字节**，那会把汉字切两半）。
fn take_chars(text: &str, limit: usize) -> String {
    text.chars().take(limit).collect()
}

fn push_unique(list: &mut Vec<String>, value: &str) {
    if !list.iter().any(|existing| existing == value) {
        list.push(value.to_string());
    }
}

/// 极简的百分号编码（Kotlin 用 `URLEncoder` + `+` → `%20`）。
fn url_encode(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    for byte in value.as_bytes() {
        match byte {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(*byte as char)
            }
            _ => out.push_str(&format!("%{byte:02X}")),
        }
    }
    out
}

fn random_suffix() -> String {
    use std::time::{SystemTime, UNIX_EPOCH};
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    format!("{:x}{:x}", std::process::id(), nanos)
}

#[cfg(test)]
mod tests;
