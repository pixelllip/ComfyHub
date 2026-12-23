//! 长期记忆写入前的核对（2026-12-23）。
//!
//! 用户定稿：长期记忆只留两档 —— **实测**（证据在库里查得到）与**偏好**
//! （用户明确说过的话）。这里做两件机械核对，查不过就拒写：
//!
//! * `measured`：`evidence` 里要点名库里的产物 id（`#N`）、`promptId`、`runKey`
//!   或产物文件名，且这些指针都要真的存在、属于最近的运行，彼此不打架；
//! * `preference`：`evidence` 要是当前会话里**用户消息的原话摘录**。
//!
//! 这里只回答"指针 / 引文在不在库里"，不判断结论对不对 —— 那是模型写清楚
//! 证据、用户「待复核」确认时看的事。

use rusqlite::OptionalExtension;

use crate::web::routes::AppState;

use super::memory::MemoryFailure;

/// 证据指针算"最近"的天数。超过这个天数的运行 / 产物不再拿来写长期记忆。
pub const EVIDENCE_RECENT_DAYS: i64 = 30;

/// 从 `evidence` 里认出的可核对指针。
#[derive(Debug, Default, PartialEq, Eq)]
pub struct EvidenceRefs {
    pub media_ids: Vec<i64>,
    pub prompt_ids: Vec<i64>,
    pub run_keys: Vec<String>,
    pub file_names: Vec<String>,
}

impl EvidenceRefs {
    pub fn is_empty(&self) -> bool {
        self.media_ids.is_empty()
            && self.prompt_ids.is_empty()
            && self.run_keys.is_empty()
            && self.file_names.is_empty()
    }
}

fn push_unique<T: PartialEq>(items: &mut Vec<T>, value: T) {
    if !items.contains(&value) {
        items.push(value);
    }
}

fn looks_like_run_key(token: &str) -> bool {
    let bytes = token.as_bytes();
    bytes.len() == 36
        && bytes
            .iter()
            .enumerate()
            .all(|(i, b)| matches!(i, 8 | 13 | 18 | 23) && *b == b'-' || b.is_ascii_hexdigit())
}

fn looks_like_file_name(token: &str) -> Option<String> {
    const EXTS: [&str; 15] = [
        ".png",
        ".jpg",
        ".jpeg",
        ".webp",
        ".gif",
        ".bmp",
        ".mp4",
        ".webm",
        ".mov",
        ".mkv",
        ".wav",
        ".mp3",
        ".flac",
        ".ogg",
        ".safetensors",
    ];
    let lower = token.to_ascii_lowercase();
    if !EXTS.iter().any(|ext| lower.ends_with(ext)) {
        return None;
    }
    let name = token
        .rsplit(['/', '\\'])
        .next()
        .unwrap_or(token)
        .trim_matches(|c: char| c == '"' || c == '\'' || c == '`');
    (!name.is_empty()).then(|| name.to_string())
}

/// 把 evidence 拆成指针。**不做任何联网 / 查库**（纯函数，便于单测）。
///
/// 认的写法：`#3434`、`promptId 3458` / `promptId=3458`、`runKey <uuid>` /
/// `run_key=<uuid>` / 裸 uuid、`xxx.png` 这类产物文件名。`seed`、日期、自由文字
/// 会被忽略（它们不能单独作为可查的证据）。
pub fn evidence_refs(evidence: &str) -> EvidenceRefs {
    let mut refs = EvidenceRefs::default();
    let mut tokens: Vec<String> = evidence
        .split(|c: char| {
            c.is_whitespace()
                || matches!(
                    c,
                    ',' | '，'
                        | ';'
                        | '；'
                        | '、'
                        | '('
                        | ')'
                        | '（'
                        | '）'
                        | '['
                        | ']'
                        | '【'
                        | '】'
                        | '"'
                        | '\''
                        | '`'
                        | '“'
                        | '”'
                        | '‘'
                        | '’'
                )
        })
        .map(|token| token.trim().to_string())
        .filter(|token| !token.is_empty())
        .collect();

    // `promptId 3458` / `runKey <uuid>`：关键字与值之间是空格，先把值并到关键字上。
    let mut merged: Vec<String> = Vec::new();
    let mut index = 0usize;
    while index < tokens.len() {
        let token = &tokens[index];
        let lower = token.to_ascii_lowercase();
        let bare_keyword = [
            "promptid",
            "prompt_id",
            "prompt-id",
            "runkey",
            "run_key",
            "run-key",
        ]
        .iter()
        .any(|name| lower == *name);
        if bare_keyword && index + 1 < tokens.len() {
            merged.push(format!("{token}{}", tokens[index + 1]));
            index += 2;
        } else {
            merged.push(token.clone());
            index += 1;
        }
    }
    tokens = merged;

    for token in &tokens {
        // `#3434`：产物 id（在库里查不到 media 时还会再试 prompts.id）。
        let bytes = token.as_bytes();
        let mut at = 0usize;
        while at < bytes.len() {
            if bytes[at] == b'#' {
                let mut end = at + 1;
                while end < bytes.len() && bytes[end].is_ascii_digit() {
                    end += 1;
                }
                if end > at + 1 {
                    if let Ok(id) = token[at + 1..end].parse::<i64>() {
                        push_unique(&mut refs.media_ids, id);
                    }
                    at = end;
                    continue;
                }
            }
            at += 1;
        }

        let lower = token.to_ascii_lowercase();
        for keyword in ["promptid", "prompt_id", "prompt-id"] {
            if lower.starts_with(keyword) {
                let value = token[keyword.len()..].trim_start_matches(['=', ':', '#', ' ']);
                if let Ok(id) = value.parse::<i64>() {
                    push_unique(&mut refs.prompt_ids, id);
                }
            }
        }
        for keyword in ["runkey", "run_key", "run-key"] {
            if lower.starts_with(keyword) {
                let value = token[keyword.len()..].trim_start_matches(['=', ':', ' ']);
                if !value.is_empty() {
                    push_unique(&mut refs.run_keys, value.to_string());
                }
            }
        }
        if !lower.starts_with("runkey")
            && !lower.starts_with("run_key")
            && !lower.starts_with("run-key")
            && looks_like_run_key(token)
        {
            push_unique(&mut refs.run_keys, token.clone());
        }
        if let Some(name) = looks_like_file_name(token) {
            push_unique(&mut refs.file_names, name);
        }
    }
    refs
}

fn recent_clause() -> String {
    format!("(created_at IS NOT NULL AND julianday(created_at) >= julianday('now','-{EVIDENCE_RECENT_DAYS} days'))")
}

struct Anchor {
    label: String,
    prompt_id: Option<i64>,
    recent: bool,
}

/// 核对一条 `measured` 的证据。返回 `Ok` 表示至少有一个指针真的在库里、
/// 属于最近的运行，而且所有给出来的指针都查得到、彼此不矛盾。
pub fn verify_measured_evidence(state: &AppState, evidence: &str) -> Result<(), MemoryFailure> {
    let refs = evidence_refs(evidence);
    if refs.is_empty() {
        return Err(MemoryFailure::new(
            "MEMORY_EVIDENCE_UNVERIFIABLE",
            format!(
                "evidence 里没有可核对的指针。写明库里查得到的产物 id（#N）、promptId、runKey \
                 或产物文件名（例如 \"#2042, promptId 3458\"）；seed 与日期不算证据。\
                 这条先不写进长期记忆。"
            ),
        ));
    }

    let mut anchors: Vec<Anchor> = Vec::new();
    let mut unresolved: Vec<String> = Vec::new();
    let modifier = format!("-{EVIDENCE_RECENT_DAYS} days");

    for id in &refs.media_ids {
        let found = state
            .with(|conn| {
                conn.query_row(
                    &format!(
                        "SELECT prompt_id, {} AS recent FROM media_assets WHERE id = ?1",
                        recent_clause()
                    ),
                    [id],
                    |row| Ok((row.get::<_, Option<i64>>(0)?, row.get::<_, Option<i64>>(1)?)),
                )
                .optional()
            })
            .map_err(check_failed)?;
        match found {
            Some((prompt_id, recent)) => anchors.push(Anchor {
                label: format!("#{id}"),
                prompt_id,
                recent: recent.unwrap_or(0) != 0,
            }),
            None => {
                // `#N` 也可能指着 prompts.id（老证据写法）。
                let prompt = state
                    .with(|conn| {
                        conn.query_row(
                            "SELECT julianday(created_at) >= julianday('now', ?1) FROM prompts WHERE id = ?2",
                            rusqlite::params![modifier, id],
                            |row| row.get::<_, Option<i64>>(0),
                        )
                        .optional()
                    })
                    .map_err(check_failed)?;
                match prompt {
                    Some(recent) => anchors.push(Anchor {
                        label: format!("#{id}"),
                        prompt_id: Some(*id),
                        recent: recent.unwrap_or(0) != 0,
                    }),
                    None => unresolved.push(format!("#{id}")),
                }
            }
        }
    }

    for id in &refs.prompt_ids {
        let found = state
            .with(|conn| {
                conn.query_row(
                    "SELECT julianday(created_at) >= julianday('now', ?1) FROM prompts WHERE id = ?2",
                    rusqlite::params![modifier, id],
                    |row| row.get::<_, Option<i64>>(0),
                )
                .optional()
            })
            .map_err(check_failed)?;
        match found {
            Some(recent) => anchors.push(Anchor {
                label: format!("promptId {id}"),
                prompt_id: Some(*id),
                recent: recent.unwrap_or(0) != 0,
            }),
            None => unresolved.push(format!("promptId {id}")),
        }
    }

    for key in &refs.run_keys {
        let found = state
            .with(|conn| {
                conn.query_row(
                    "SELECT prompt_id, julianday(created_at) >= julianday('now', ?1) FROM capture_runs WHERE run_key = ?2",
                    rusqlite::params![modifier, key],
                    |row| Ok((row.get::<_, Option<i64>>(0)?, row.get::<_, Option<i64>>(1)?)),
                )
                .optional()
            })
            .map_err(check_failed)?;
        let found = match found {
            Some(row) => Some(row),
            None => state
                .with(|conn| {
                    conn.query_row(
                        "SELECT captured_prompt_id, julianday(created_at) >= julianday('now', ?1) FROM ai_artifact_links WHERE run_key = ?2",
                        rusqlite::params![modifier, key],
                        |row| Ok((row.get::<_, Option<i64>>(0)?, row.get::<_, Option<i64>>(1)?)),
                    )
                    .optional()
                })
                .map_err(check_failed)?,
        };
        match found {
            Some((prompt_id, recent)) => anchors.push(Anchor {
                label: format!("runKey {key}"),
                prompt_id,
                recent: recent.unwrap_or(0) != 0,
            }),
            None => unresolved.push(format!("runKey {key}")),
        }
    }

    for name in &refs.file_names {
        let found = state
            .with(|conn| {
                conn.query_row(
                    &format!(
                        "SELECT prompt_id, {} AS recent FROM media_assets \
                         WHERE original_name = ?1 COLLATE NOCASE OR stored_name = ?1 COLLATE NOCASE \
                            OR title = ?1 COLLATE NOCASE LIMIT 1",
                        recent_clause()
                    ),
                    [name],
                    |row| Ok((row.get::<_, Option<i64>>(0)?, row.get::<_, Option<i64>>(1)?)),
                )
                .optional()
            })
            .map_err(check_failed)?;
        match found {
            Some((prompt_id, recent)) => anchors.push(Anchor {
                label: name.clone(),
                prompt_id,
                recent: recent.unwrap_or(0) != 0,
            }),
            None => unresolved.push(name.clone()),
        }
    }

    if !unresolved.is_empty() {
        return Err(MemoryFailure::new(
            "MEMORY_EVIDENCE_NOT_FOUND",
            format!(
                "evidence 里这些指针在库里查不到（或已经超过最近 {EVIDENCE_RECENT_DAYS} 天）：{}。\
                 只能写库里查得到、属于最近运行的产物 / promptId / runKey / 产物文件名。\
                 查不到证据的结论不进长期记忆。",
                unresolved.join("、")
            ),
        ));
    }
    if anchors.is_empty() {
        return Err(MemoryFailure::new(
            "MEMORY_EVIDENCE_UNVERIFIABLE",
            "evidence 里没有可核对的指针。这条先不写进长期记忆。",
        ));
    }
    if !anchors.iter().any(|anchor| anchor.recent) {
        return Err(MemoryFailure::new(
            "MEMORY_EVIDENCE_STALE",
            format!(
                "evidence 指向的记录（{}）都早于最近 {EVIDENCE_RECENT_DAYS} 天，不能当作这次的实测依据。\
                 换一条最近的产物 / 运行来举证；没有就不写进长期记忆。"
                , anchors
                    .iter()
                    .map(|anchor| anchor.label.as_str())
                    .collect::<Vec<_>>()
                    .join("、")
            ),
        ));
    }
    let mut prompt_ids: Vec<i64> = anchors
        .iter()
        .filter_map(|anchor| anchor.prompt_id)
        .collect();
    prompt_ids.sort_unstable();
    prompt_ids.dedup();
    if prompt_ids.len() > 1 {
        return Err(MemoryFailure::new(
            "MEMORY_EVIDENCE_MISMATCH",
            format!(
                "evidence 里的指针指向不同的提示词（{}），对不上同一次运行。\
                 只留能对上同一次运行的产物 id / promptId / runKey。",
                prompt_ids
                    .iter()
                    .map(|id| format!("promptId {id}"))
                    .collect::<Vec<_>>()
                    .join("、")
            ),
        ));
    }
    Ok(())
}

fn check_failed(error: crate::web::routes::ApiError) -> MemoryFailure {
    MemoryFailure::new(
        "MEMORY_EVIDENCE_CHECK_FAILED",
        format!("核对证据时查库失败：{}", error.human()),
    )
}

fn strip_quotes(text: &str) -> &str {
    text.trim()
        .trim_matches(|c: char| {
            matches!(
                c,
                '"' | '\'' | '`' | '“' | '”' | '‘' | '’' | '「' | '」' | '『' | '』'
            )
        })
        .trim()
}

fn compact(text: &str) -> String {
    text.chars().filter(|c| !c.is_whitespace()).collect()
}

/// 核对一条 `preference` 的证据：`evidence` 要是当前会话里**用户消息的原话摘录**。
pub fn verify_preference_quote(
    state: &AppState,
    conversation_id: &str,
    evidence: &str,
) -> Result<(), MemoryFailure> {
    let quote = strip_quotes(evidence);
    if quote.chars().count() < 2 {
        return Err(MemoryFailure::new(
            "MEMORY_PREFERENCE_UNVERIFIED",
            "偏好必须附用户原话摘录（evidence，至少 2 个字），证据不能省。\
             用户没明确说过的不要写成偏好。",
        ));
    }
    let needle = compact(quote);
    let messages = state
        .with(|conn| {
            let mut stmt = conn.prepare(
                "SELECT text FROM ai_messages WHERE conversation_id = ?1 AND role = 'user' \
                 AND text IS NOT NULL ORDER BY seq DESC LIMIT 200",
            )?;
            let rows = stmt.query_map([conversation_id], |row| row.get::<_, String>(0))?;
            let mut out = Vec::new();
            for row in rows {
                out.push(row?);
            }
            Ok(out)
        })
        .map_err(check_failed)?;
    if messages.iter().any(|text| compact(text).contains(&needle)) {
        return Ok(());
    }
    Err(MemoryFailure::new(
        "MEMORY_PREFERENCE_UNVERIFIED",
        format!(
            "这段对话的用户消息里没有找到原话「{quote}」。偏好必须是用户明确说过的；\
             evidence 填用户消息里的逐字摘录。找不到原话就不要写成偏好。"
        ),
    ))
}

#[cfg(test)]
mod tests;
