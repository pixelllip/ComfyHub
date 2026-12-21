//! 会话内持久化的 Skills 目录投影（步骤级、追加式）。
//!
//! 为什么不再把目录拼进系统提示：系统提示是整段历史的前缀，目录只要随新增 / 删除 skill
//! 变一次，后面几十万 token 的会话历史就要按全价重读。现在目录是一条独立的 user 消息：
//! 首次出现时记在当前提问之后；之后变了就**追加**一条替换目录，旧目录留在历史里不动。
//!
//! 它只存**模型看到的目录文本**（名称、截断后的描述、适用场景），不代理 skill 正文：
//! 正文永远在 `load_skill` 按名现读磁盘，目录变了不发正文，正文改了也不发新目录。
//! 这张表不进同步：它是某条会话在本机的上下文投影，由桌面执行器写完、下次重建请求时回放。

use rusqlite::{params, OptionalExtension};
use sha2::{Digest, Sha256};

use crate::ai::skills::SkillEntry;
use crate::web::routes::AppState;

/// 一条已经发布过的目录消息。`id` 递增；同一会话按它排序，跨 Run 回放原位置。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CatalogEvent {
    pub id: i64,
    /// 发布时正在回答的那条用户消息；重建请求时挂到它后面，旧前缀一个字节都不改。
    pub anchor_message_id: Option<String>,
    pub digest: String,
    pub content: String,
}

fn digest_of(content: &str) -> String {
    let mut hasher = Sha256::new();
    hasher.update(content.as_bytes());
    hasher
        .finalize()
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect()
}

/// 给模型看的目录消息。首次与替换共用同一形状与抬头；空目录是一条明确的"已清空"，不是消失。
pub fn render_message(skills: &[SkillEntry]) -> String {
    if skills.is_empty() {
        return [
            "<system-reminder>",
            "当前没有可用的 Skills（不要使用任何旧目录里的名字；之前给过的目录全部失效）。",
            "需要时让用户在 Skills 里重新启用或安装；不要假装调用 `load_skill`。",
            "</system-reminder>",
        ]
        .join("\n");
    }
    let entries = crate::ai::system_prompt::skill_catalog_lines(skills)
        .replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;");
    [
        "<system-reminder>",
        "以下是最新的可用 Skills 目录（只给索引，不含正文；如果之前给过旧目录，以本条为准）：",
        &entries,
        "",
        "命中就先 `load_skill` 取正文，正文到手再动笔；没拿到正文之前不写提示词、不给方案、不提交出图。同一会话里已加载过同一份正文（指纹相同）就直接沿用历史里的全文，不必重读。目录行只是索引，不能代替正文规则。",
        "</system-reminder>",
    ]
    .join("\n")
}

/// 最近一次发布（没有则 `None`）。
pub fn latest(state: &AppState, conversation_id: &str) -> Result<Option<CatalogEvent>, String> {
    state
        .with(|conn| {
            conn.query_row(
                "SELECT id, anchor_message_id, digest, content
                   FROM ai_skill_catalogs
                  WHERE conversation_id = ?1
                  ORDER BY id DESC
                  LIMIT 1",
                params![conversation_id],
                |row| {
                    Ok(CatalogEvent {
                        id: row.get(0)?,
                        anchor_message_id: row.get(1)?,
                        digest: row.get(2)?,
                        content: row.get(3)?,
                    })
                },
            )
            .optional()
        })
        .map_err(|error| error.human().to_string())
}

/// 一条会话的全部目录发布记录（按发布顺序）。
pub fn events(state: &AppState, conversation_id: &str) -> Result<Vec<CatalogEvent>, String> {
    state
        .with(|conn| {
            let mut stmt = conn.prepare(
                "SELECT id, anchor_message_id, digest, content
                   FROM ai_skill_catalogs
                  WHERE conversation_id = ?1
                  ORDER BY id ASC",
            )?;
            let rows = stmt.query_map(params![conversation_id], |row| {
                Ok(CatalogEvent {
                    id: row.get(0)?,
                    anchor_message_id: row.get(1)?,
                    digest: row.get(2)?,
                    content: row.get(3)?,
                })
            })?;
            rows.collect::<rusqlite::Result<Vec<_>>>()
        })
        .map_err(|error| error.human().to_string())
}

/// 把当前目录和最近一次发布比 digest：一样就不动；首次为空也不发；
/// 变了就追加一条，锚在当前这次提问上。
pub fn publish_if_changed(
    state: &AppState,
    conversation_id: &str,
    anchor_message_id: Option<&str>,
    skills: &[SkillEntry],
) -> Result<Option<CatalogEvent>, String> {
    let previous = latest(state, conversation_id)?;
    let content = render_message(skills);
    let digest = digest_of(&content);
    if previous
        .as_ref()
        .is_some_and(|event| event.digest == digest)
    {
        return Ok(None);
    }
    let conversation = conversation_id.to_string();
    let anchor = anchor_message_id.map(str::to_string);
    let content_for_insert = content.clone();
    let digest_for_insert = digest.clone();
    state
        .write(move |tx| {
            tx.execute(
                "INSERT INTO ai_skill_catalogs
                   (conversation_id, anchor_message_id, digest, content)
                 VALUES (?1, ?2, ?3, ?4)",
                params![
                    conversation,
                    anchor,
                    digest_for_insert,
                    content_for_insert
                ],
            )?;
            Ok(())
        })
        .map_err(|error| error.human().to_string())?;
    latest(state, conversation_id)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::infra::db;

    fn state() -> AppState {
        let conn = db::open_memory().unwrap();
        conn.execute_batch(db::SCHEMA_SQL).unwrap();
        conn.execute(
            "INSERT INTO ai_conversations (id) VALUES ('c1')",
            [],
        )
        .unwrap();
        AppState::new(conn, ":memory:", "target/tmp/skill-catalog-test")
    }

    fn skill(name: &str, description: &str) -> SkillEntry {
        SkillEntry {
            name: name.to_string(),
            description: description.to_string(),
            when_to_use: None,
            source_url: None,
            version: None,
        }
    }

    #[test]
    fn 同一目录只发布一次_内容变化才追加新行() {
        let state = state();
        let first = vec![skill("alpha", "第一版描述")];
        let event = publish_if_changed(&state, "c1", Some("u1"), &first)
            .unwrap()
            .expect("第一次要发布");
        assert_eq!(event.anchor_message_id.as_deref(), Some("u1"));
        assert!(event.content.contains("alpha"));
        assert!(event.content.contains("第一版描述"));

        // 同样的名字 / 描述 / 适用场景 → digest 一样，不再发。
        assert!(publish_if_changed(&state, "c1", Some("u2"), &first)
            .unwrap()
            .is_none());
        assert_eq!(events(&state, "c1").unwrap().len(), 1);

        // 描述变了 → 追加；旧行原封不动（历史前缀可以照旧回放）。
        let second = vec![skill("alpha", "第二版描述")];
        let event = publish_if_changed(&state, "c1", Some("u2"), &second)
            .unwrap()
            .expect("内容变化要追加");
        assert!(event.id > 1);
        assert!(event.content.contains("第二版描述"));
        let all = events(&state, "c1").unwrap();
        assert_eq!(all.len(), 2);
        assert!(all[0].content.contains("第一版描述"));
        assert_eq!(all[1].anchor_message_id.as_deref(), Some("u2"));
    }

    #[test]
    fn 空目录会明确发布_清空时追加失效消息_之后再空不重复发() {
        let state = state();
        // 初始就是空目录也要明确说：不能让模型凭"没看到目录"去猜有没有 skill。
        let empty = publish_if_changed(&state, "c1", Some("u1"), &[])
            .unwrap()
            .expect("首次空目录要给一条明确的无可用 Skill 说明");
        assert!(empty.content.contains("当前没有可用的 Skills"));
        assert_eq!(events(&state, "c1").unwrap().len(), 1);
        assert!(publish_if_changed(&state, "c1", Some("u2"), &[])
            .unwrap()
            .is_none());

        publish_if_changed(&state, "c1", Some("u1"), &[skill("alpha", "有内容")])
            .unwrap()
            .unwrap();
        let retired = publish_if_changed(&state, "c1", Some("u2"), &[])
            .unwrap()
            .expect("从有到无要追加失效说明");
        assert!(retired.content.contains("当前没有可用的 Skills"));
        assert_eq!(events(&state, "c1").unwrap().len(), 3);
        assert!(publish_if_changed(&state, "c1", Some("u3"), &[])
            .unwrap()
            .is_none());
    }

    #[test]
    fn 不同会话各自维护目录版本() {
        let state = state();
        state
            .with(|conn| {
                conn.execute("INSERT INTO ai_conversations (id) VALUES ('c2')", [])
            })
            .unwrap();
        let one = vec![skill("alpha", "会话一")];
        let two = vec![skill("beta", "会话二")];
        publish_if_changed(&state, "c1", Some("u1"), &one).unwrap();
        publish_if_changed(&state, "c2", Some("u2"), &two).unwrap();
        assert_eq!(events(&state, "c1").unwrap().len(), 1);
        assert_eq!(events(&state, "c2").unwrap().len(), 1);
        assert!(events(&state, "c1").unwrap()[0].content.contains("alpha"));
        assert!(events(&state, "c2").unwrap()[0].content.contains("beta"));
    }
}
