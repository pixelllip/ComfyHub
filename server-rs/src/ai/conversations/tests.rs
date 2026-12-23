//! `conversations` 的单元测试（主体代码在 [`conversations`](super) —— 与主体分离）。
//!
//! `use super::*;` 照旧：子模块能看见父模块的私有项，所以用例一行都不用改。

use super::*;

/// 库里的 NULL 在 DTO 上的**回落值**（Kotlin `toConversation` / `toMessage` 的那几个 `?:`）。
///
/// ⚠ 用"算出来的行"测，而不是夹具：真 schema 上 `title` / `system_prompt_version` /
/// `status` 都是 NOT NULL，夹具里**构造不出** NULL —— 只靠集成测试的话，
/// 这几条回落路径等于没有防线（老 MySQL 搬过来的脏行才走得到）。
#[test]
fn 可空列在_dto_上都有回落值() {
    let conn = crate::infra::db::open_memory().unwrap();
    let mut stmt = conn
        .prepare(
            "SELECT 'c1' AS id, NULL AS title, NULL AS provider_id, NULL AS model_id,
                    NULL AS system_prompt_version, NULL AS archived, NULL AS message_count,
                    NULL AS created_at, NULL AS updated_at",
        )
        .unwrap();
    let mut rows = stmt.query([]).unwrap();
    let conv = conversation_from_row(rows.next().unwrap().unwrap()).unwrap();
    assert_eq!(conv.title, "新对话", "标题空着就回落成「新对话」，不是空串");
    assert_eq!(conv.system_prompt_version, "v1");
    assert!(!conv.archived);
    assert_eq!(
        conv.message_count, 0,
        "取不到 message_count 就当 0（那两条 SQL 之外的行）"
    );
    assert!(conv.created_at.is_none() && conv.updated_at.is_none());

    let mut stmt = conn
        .prepare(
            "SELECT 'm1' AS id, 'c1' AS conversation_id, NULL AS seq, NULL AS role,
                    NULL AS status, NULL AS text, NULL AS provider_id, NULL AS model_id,
                    NULL AS provider_response_id, NULL AS usage_json,
                    NULL AS created_at, NULL AS updated_at",
        )
        .unwrap();
    let mut rows = stmt.query([]).unwrap();
    let msg = message_from_row(rows.next().unwrap().unwrap()).unwrap();
    assert_eq!(msg.status, "complete");
    assert_eq!(msg.text, "");
    assert_eq!(msg.seq, 0);
    assert!(msg.parts.is_empty());
}

/// 脏 `json_payload` / `usage_json` → **当没有**（键不出现），不抛。
#[test]
fn 坏的_json_列按没有处理() {
    assert_eq!(parse_json_any(Some("not json")), None);
    assert_eq!(parse_json_any(Some("  ")), None);
    assert_eq!(parse_json_any(None), None);
    // usage 只认对象：数组 / 标量一概当没有（Kotlin 那边 `runCatching` 能拿到数组，
    // 但那个列本来只会写对象；这里收紧成"不是对象就没有"，免得界面上出现一个读不懂的字段）
    assert_eq!(parse_json_object(Some("[1,2]")), None);
    assert_eq!(parse_json_object(Some("12")), None);
    assert!(parse_json_object(Some(r#"{"a":1}"#)).is_some());
}

// ---------------------------------------------------------------------------
//  打开会话时只取最后几条的完整正文（2026-11-29 用户报"打开历史会话卡数百毫秒"）
// ---------------------------------------------------------------------------

fn body_test_state() -> AppState {
    let conn = crate::infra::db::open_memory().unwrap();
    let schema = std::fs::read_to_string(
        std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("..")
            .join("db")
            .join("schema.sqlite.sql"),
    )
    .unwrap();
    conn.execute_batch(&schema).unwrap();
    AppState::new(conn, ":memory:", crate::infra::testpaths::scratch("media"))
}

/// 长思考正文（超过 `BODY_PART_KEEP_CHARS`，才会被判成"值得精简"）。
fn long_text(tag: &str) -> String {
    format!("{tag}{}", "思".repeat(BODY_PART_KEEP_CHARS + 50))
}

/// 一场"用户问 / 助手答（带长思考 + 工具卡）"的会话，条数够多才能有"较早的"消息。
fn seed_long_conversation(state: &AppState, rounds: usize) {
    for i in 0..rounds {
        let ask = format!("提问 {i}");
        // 终稿正文也故意写长：它属于用户真正要读的内容，不能被精简成"开头 + 省略号"。
        let reply = format!("终稿正文 {i}{}", "文".repeat(BODY_PART_KEEP_CHARS + 50));
        let append = |id: String, role: &str, text: String, parts: Vec<AiMessagePartDto>| {
            append_message(
                state,
                "c1",
                &MessageAppend {
                    role: role.to_string(),
                    text,
                    status: "complete".to_string(),
                    provider_id: None,
                    model_id: None,
                    id: Some(id),
                    parts,
                },
            )
            .unwrap();
        };
        append(
            format!("u{i}"),
            "user",
            ask.clone(),
            vec![AiMessagePartDto {
                r#type: "text".to_string(),
                text: Some(ask),
                attachment_id: Some(format!("att{i}")),
                tool_call_id: None,
                json_payload: None,
            }],
        );
        append(
            format!("a{i}"),
            "assistant",
            reply.clone(),
            vec![
                AiMessagePartDto {
                    r#type: "reasoning".to_string(),
                    text: Some(long_text("思考：")),
                    attachment_id: None,
                    tool_call_id: None,
                    json_payload: None,
                },
                AiMessagePartDto {
                    r#type: "tool_call".to_string(),
                    text: Some(format!("call{i}")),
                    attachment_id: None,
                    tool_call_id: Some(format!("call{i}")),
                    json_payload: Some(serde_json::json!({
                        "name": "comfy_submit",
                        // 参数常常是一整份提示词，几 KB
                        "arguments": "x".repeat(BODY_PART_KEEP_CHARS * 4),
                    })),
                },
                // 工具结果：产物入口卡靠 `mediaIds` / `capturedPromptId`（丢了就是"旧回复里的图没了入口"）
                AiMessagePartDto {
                    r#type: "tool_result".to_string(),
                    text: Some(long_text("工具输出：")),
                    attachment_id: None,
                    tool_call_id: Some(format!("call{i}")),
                    json_payload: Some(serde_json::json!({
                        "name": "comfy_submit",
                        "ok": true,
                        "mediaIds": [100 + i],
                        "capturedPromptId": 200 + i,
                        "nsfwMediaIds": [],
                    })),
                },
                AiMessagePartDto {
                    r#type: "text".to_string(),
                    text: Some(reply),
                    attachment_id: None,
                    tool_call_id: None,
                    json_payload: None,
                },
            ],
        );
    }
}

/// 较早的助手消息只留"位置占位"，最后几条与所有用户消息一个字节都不动。
#[test]
fn 打开会话只给最后几条的完整正文_其余只留位置() {
    let state = body_test_state();
    state
        .with(|conn| {
            conn.execute("INSERT INTO ai_conversations (id, title) VALUES ('c1', 't')", [])?;
            Ok(())
        })
        .unwrap();
    let rounds = BODY_TAIL_MESSAGES + 3; // 保证至少有 3 条"较早的"助手消息
    seed_long_conversation(&state, rounds);

    let messages = list_messages_for_ui(&state, "c1").unwrap();
    assert_eq!(messages.len(), rounds * 2, "条数不变（界面靠它排列表）");

    // 前置条件必须先钉住：这一项一旦不成立，下面全是"差了几条"的误报。
    assert_eq!(BODY_TAIL_MESSAGES, 6, "尾部给全的消息条数");
    assert_eq!(rounds, 9, "本轮条数（6 条尾巴 + 3 条较早的）");
    // 尾部消息条数 × 2（每条一轮 = 一条提问 + 一条回复）
    let tail_from: usize = 12;
    assert_eq!(rounds - BODY_TAIL_MESSAGES, 3, "较早的轮数");

    let older = &messages[0..tail_from];
    for (i, m) in older.iter().enumerate() {
        if m.role == "user" {
            assert_eq!(
                m.parts.len(),
                1,
                "用户消息不精简：一进来就要画附件与卡片引用"
            );
            assert!(m.parts[0].text.is_some());
            assert!(m.parts_total.is_none(), "用户消息不算被精简");
            continue;
        }
        assert_eq!(
            m.parts.len(),
            4,
            "占位保留**块数**（{i}）：位置与流顺序不变"
        );
        assert_eq!(m.parts_total, Some(4), "真实块数要如实给出来");
        assert_eq!(m.parts[0].r#type, "reasoning");
        assert_eq!(m.parts[1].r#type, "tool_call");
        assert_eq!(m.parts[2].r#type, "tool_result");
        assert_eq!(m.parts[3].r#type, "text");
        assert!(m.parts[0].text.is_none(), "长思考正文不随打开会话下发");
        assert!(m.parts[2].text.is_none(), "工具输出原文不随打开会话下发");
        // 工具卡：只留名字，参数等展开时再取
        let call = m.parts[1].json_payload.as_ref().unwrap();
        assert_eq!(call["name"], "comfy_submit");
        assert_eq!(call["truncated"], true);
        assert!(call.get("arguments").is_none(), "几 KB 的工具参数不下发");
        // 工具结果：**产物入口卡靠的那几个键必须留着**
        let result = m.parts[2].json_payload.as_ref().unwrap();
        assert_eq!(result["name"], "comfy_submit");
        assert_eq!(result["ok"], true);
        assert_eq!(
            result["mediaIds"][0].as_i64(),
            Some(100 + (i / 2) as i64),
            "产物 id 按轮次（i 是消息下标，一轮两条）"
        );
        assert_eq!(result["capturedPromptId"].as_i64(), Some(200 + (i / 2) as i64));
        assert_eq!(result["truncated"], true);
        // 正文块**原样全给**：不能截成"开头 + 省略号"（会显示成回复被压缩了）
        let text_part = m.parts[3].text.as_deref().unwrap_or_default();
        assert!(
            text_part.chars().count() > BODY_PART_KEEP_CHARS,
            "较早回复的正文块也要完整下发"
        );
        assert!(!text_part.ends_with('…'), "正文块末尾不能是截断省略号");
        // 终稿正文照旧**全给**：不展开也读得懂这段对话
        assert_eq!(
            text_part,
            m.text.as_str(),
            "正文块与 message.text 必须是同一份完整正文"
        );
        assert!(
            m.text.chars().count() > BODY_PART_KEEP_CHARS,
            "终稿正文（预览用）照旧给全"
        );
    }
    for (_, m) in messages[tail_from..].iter().enumerate() {
        if m.role != "assistant" {
            continue;
        }
        assert!(
            m.parts_total.is_none(),
            "最后几条给全，不标精简（seq={} role={}）head={:?}",
            m.seq,
            m.role,
            m.text
        );
        if m.role == "assistant" {
            assert!(
                m.parts[0].text.as_deref().unwrap().chars().count() > BODY_PART_KEEP_CHARS,
                "最后几条的思考正文一个字都不能少"
            );
        }
    }
}

/// 「展开全文」那条路由：把**完整**的那一份给回来，且与消息里的形状逐字一致。
#[test]
fn 展开全文取回的是完整有序块() {
    let state = body_test_state();
    state
        .with(|conn| {
            conn.execute("INSERT INTO ai_conversations (id, title) VALUES ('c1', 't')", [])?;
            Ok(())
        })
        .unwrap();
    seed_long_conversation(&state, BODY_TAIL_MESSAGES + 1);

    let truncated = list_messages_for_ui(&state, "c1").unwrap();
    let oldest_assistant = truncated.iter().find(|m| m.role == "assistant").unwrap();
    assert!(oldest_assistant.parts_total.is_some(), "前提：它确实被精简了");

    let full = list_body_parts(&state, &oldest_assistant.id).unwrap();
    assert_eq!(full.len(), 4, "完整的那一份块数一致（占位也保留块数）");
    assert!(
        full[0].text.as_deref().is_some_and(|t| t.chars().count() > BODY_PART_KEEP_CHARS),
        "思考正文要原样取回"
    );
    assert!(
        full[2].text.as_deref().is_some_and(|t| t.chars().count() > BODY_PART_KEEP_CHARS),
        "工具输出原文也要原样取回"
    );
    assert!(full[1].json_payload.as_ref().is_some_and(|v| v.get("arguments").is_some()));
    assert!(
        full[3]
            .text
            .as_deref()
            .is_some_and(|t| t.chars().count() > BODY_PART_KEEP_CHARS),
        "完整路径同样要原样取回长终稿正文"
    );
}

/// **执行器入口 `list_messages_for_run`**：与界面入口分开，一条都不精简。
///
/// 2026-12-08 的回归：执行器曾经调用界面入口，超过 6 条消息后旧工具结果被清空、
/// 工具参数只剩名字 —— 模型开始重复调用同一个工具，而且没有任何报错
/// （见 `docs/agent-three-layer-model.md` §2.3）。
#[test]
fn 执行器读历史拿到的是完整正文而不是界面占位() {
    let state = body_test_state();
    state
        .with(|conn| {
            conn.execute("INSERT INTO ai_conversations (id, title) VALUES ('c1', 't')", [])?;
            Ok(())
        })
        .unwrap();
    seed_long_conversation(&state, BODY_TAIL_MESSAGES + 3);

    let full = list_messages_for_run(&state, "c1").unwrap();
    let ui = list_messages_for_ui(&state, "c1").unwrap();
    assert_eq!(full.len(), ui.len(), "两个入口的条数一致，只有块的精简不同");

    let oldest_full = full.iter().find(|m| m.role == "assistant").unwrap();
    let oldest_ui = ui.iter().find(|m| m.role == "assistant").unwrap();
    assert_eq!(oldest_full.id, oldest_ui.id, "比的是同一条消息");
    assert!(
        oldest_ui.parts_total.is_some(),
        "前提：界面入口确实把这条精简了"
    );
    assert!(
        oldest_full.parts_total.is_none(),
        "执行器入口不许标精简（标了就是又走了界面那条路）"
    );

    let result = oldest_full
        .parts
        .iter()
        .find(|p| p.r#type == "tool_result")
        .expect("夹具里这条消息带工具结果");
    assert!(
        result
            .text
            .as_deref()
            .is_some_and(|t| t.chars().count() > BODY_PART_KEEP_CHARS),
        "旧工具结果的原文必须完整给执行器（界面那份是空的）"
    );
    let call = oldest_full
        .parts
        .iter()
        .find(|p| p.r#type == "tool_call")
        .expect("夹具里这条消息带工具调用");
    assert!(
        call.json_payload
            .as_ref()
            .is_some_and(|v| v.get("arguments").is_some()),
        "工具参数也必须完整（界面那份只剩名字）"
    );
}

/// 不存在的消息要说"它没了"，而不是回一个空数组（界面会以为"这条是空的"）。
#[test]
fn 展开全文对不存在的消息如实报错() {
    let state = body_test_state();
    let err = list_body_parts(&state, "没有这条").unwrap_err();
    assert!(format!("{err:?}").contains("消息不存在"));
}

/// **写侧读回**必须是不精简的那份：追加 / 执行器都要完整正文。
#[test]
fn 追加消息读回的是完整正文() {
    let state = body_test_state();
    state
        .with(|conn| {
            conn.execute("INSERT INTO ai_conversations (id, title) VALUES ('c1', 't')", [])?;
            Ok(())
        })
        .unwrap();
    seed_long_conversation(&state, BODY_TAIL_MESSAGES + 1);
    let appended = append_message(
        &state,
        "c1",
        &MessageAppend {
            role: "assistant".to_string(),
            text: "新的一条".to_string(),
            status: "complete".to_string(),
            provider_id: None,
            model_id: None,
            id: None,
            parts: vec![AiMessagePartDto {
                r#type: "reasoning".to_string(),
                text: Some(long_text("新思考：")),
                attachment_id: None,
                tool_call_id: None,
                json_payload: None,
            }],
        },
    )
    .unwrap();
    assert!(appended.parts_total.is_none());
    assert!(appended.parts[0].text.as_deref().unwrap().chars().count() > BODY_PART_KEEP_CHARS);
}

/// 2026-12-23：旧版本把 `（会话状态里的计划：…）` 拼进助手正文，纯 JSON 因此整体非法。
/// 新消息不再拼；**老消息**读出来时也只清掉末尾那段宿主脚注，模型自己写过的同样句式要留着。
#[test]
fn 旧版宿主计划脚注在读取时被清掉而模型自己的正文不动() {
    let state = body_test_state();
    state
        .with(|conn| {
            conn.execute("INSERT INTO ai_conversations (id, title) VALUES ('c1', 't')", [])?;
            Ok(())
        })
        .unwrap();
    let model_text = "{\"任务\":\"MOSS 杂志封面\"}\n\n（会话状态里的计划：第四批全部完成 3/3。）";
    let stored = format!(
        "{model_text}\n\n（会话状态里的计划：计划全部完成（5/5）。这份计划已经 2 跑没再更新过，\
         任务文本还停在「写一张封面」。）"
    );
    let appended = append_message(
        &state,
        "c1",
        &MessageAppend {
            role: "assistant".to_string(),
            text: stored.clone(),
            status: "complete".to_string(),
            provider_id: None,
            model_id: None,
            id: None,
            parts: vec![AiMessagePartDto {
                r#type: "text".to_string(),
                text: Some(stored),
                attachment_id: None,
                tool_call_id: None,
                json_payload: None,
            }],
        },
    )
    .unwrap();
    assert_eq!(appended.text, model_text, "写侧读回也不该再带宿主脚注");
    assert_eq!(appended.parts[0].text.as_deref(), Some(model_text));

    let ui = list_messages_for_ui(&state, "c1").unwrap();
    let shown = ui.iter().find(|m| m.id == appended.id).unwrap();
    assert_eq!(shown.text, model_text);
    assert_eq!(shown.parts[0].text.as_deref(), Some(model_text));

    let run = list_messages_for_run(&state, "c1").unwrap();
    let replayed = run.iter().find(|m| m.id == appended.id).unwrap();
    assert_eq!(replayed.text, model_text, "回放给模型的历史也要干净");
    assert_eq!(replayed.parts[0].text.as_deref(), Some(model_text));

    let full = list_body_parts(&state, &appended.id).unwrap();
    assert_eq!(
        full[0].text.as_deref(),
        Some(model_text),
        "展开全文也不许把脚注带回来"
    );
}
