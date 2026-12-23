//! `executor` 的单元测试（主体代码在 [`executor`](super) —— 与主体分离）。
//!
//! `use super::*;` 照旧：子模块能看见父模块的私有项，所以用例一行都不用改。

use super::*;

fn message(role: &str, parts: Vec<AiMessagePartDto>) -> AiMessageDto {
    AiMessageDto {
        id: "m".into(),
        conversation_id: "c".into(),
        seq: 1,
        role: role.into(),
        status: "complete".into(),
        text: String::new(),
        provider_id: None,
        model_id: None,
        provider_response_id: None,
        usage: None,
        stats: None,
        failure: None,
        parts,
        parts_total: None,
        created_at: None,
        updated_at: None,
    }
}

fn text_part(text: &str) -> AiMessagePartDto {
    AiMessagePartDto {
        r#type: "text".into(),
        text: Some(text.into()),
        attachment_id: None,
        tool_call_id: None,
        json_payload: None,
    }
}

/// 测试用的历史回放：**不重放参考图**（重放那一条单独有用例，见
/// [`retry_replays_the_reference_image_the_model_had_seen`]）。
fn turns_of(message: &AiMessageDto, plan: &AttachmentPlan) -> Vec<ChatTurn> {
    let mut budget = crate::ai::reference_attach::Budget::default();
    let mut already = HashSet::new();
    let mut replay = ReferenceReplay {
        enabled: false,
        inline_mentions: false,
        can_inline: false,
        budget: &mut budget,
        already: &mut already,
    };
    turns_of_with(message, plan, &mut replay)
}

/// 历史 → 上游轮次：思考段**不进正文**，但**要单独挂在那一轮上**（`ChatTurn::reasoning`）。
///
/// 起源是一次真实的 400（DeepSeek Responses）：思考模式下带 `tools` 的后续请求必须把
/// 历史思维链回传（`The reasoning_text in the thinking mode must be passed back to the API.`）。
/// 两条都要守住：**不许混进正文**（模型会把自己的碎片当成说过的话），
/// 也**不许丢**（丢了就是那条 400）。
#[test]
fn history_keeps_reasoning_apart_from_the_text() {
    let mut m = message(
        "assistant",
        vec![
            AiMessagePartDto {
                r#type: "reasoning".into(),
                text: Some("我一直在想".into()),
                attachment_id: None,
                tool_call_id: None,
                json_payload: None,
            },
            text_part("答案"),
        ],
    );
    m.text = "答案".into();
    let turns = turns_of(&m, &AttachmentPlan::empty());
    assert_eq!(turns.len(), 1);
    assert_eq!(turns[0].content, "答案");
    assert!(!turns[0].content.contains("我一直在想"), "思考不许混进正文");
    assert_eq!(
        turns[0].reasoning.as_deref(),
        Some("我一直在想"),
        "思考要挂在同一轮上回传"
    );
    // 没有思考块的那一轮：`None`（而不是空串 —— 适配器据此判断"发不发"）
    let plain = turns_of(
        &message("assistant", vec![text_part("只有正文")]),
        &AttachmentPlan::empty(),
    );
    assert_eq!(plain[0].reasoning, None);
}

/// 每轮思考**只归属一轮**：整条回复的思考（`reasoning`，落成块给界面看）与
/// **本轮**的思考（`seal_reasoning()`，回传给上游）是两份 —— 少了后者，
/// 同一个工具往返里模型想了什么就没人发给上游（那条 400 的半个成因）；
/// 而忘了取走，同一段思考会被挂到后面每一轮的助手轮上（重复回传）。
#[test]
fn sink_seals_reasoning_per_round() {
    let mut sink = Sink::default();
    sink.push_reasoning("第一轮想");
    sink.seal_reasoning_part();
    assert_eq!(
        sink.seal_reasoning(),
        "",
        "封成完整块之后本轮必须是空的（不留到下一轮）"
    );
    assert_eq!(
        sink.seal_reasoning(),
        "",
        "取走之后本轮必须是空的（不许重复归属）"
    );
    sink.push_reasoning("第二轮想");
    sink.seal_reasoning_part();
    assert_eq!(sink.reasoning, "第一轮想第二轮想", "整条回复的思考照样完整");
    let parts = parts_of(&sink);
    assert_eq!(
        parts
            .iter()
            .filter(|(kind, _, _, _)| kind == "reasoning")
            .count(),
        2,
        "每轮的思考各成一个块，按轮回放时才能挂回正确的那一轮"
    );
    assert!(parts
        .iter()
        .any(|(kind, text, _, _)| { kind == "reasoning" && text.contains("第二轮想") }));
}

/// 流到一半打断的思考只给界面看：收尾落块带 `incomplete`，回放时跳过，也不产生空气泡轮。
#[test]
fn incomplete_reasoning_is_kept_for_ui_but_not_replayed() {
    let mut sink = Sink::default();
    sink.push_reasoning("还没想完的半截");
    let parts = parts_of(&sink);
    let reasoning = parts
        .iter()
        .find(|(kind, _, _, _)| kind == "reasoning")
        .expect("半截思考仍要落块给界面");
    assert!(reasoning
        .3
        .as_deref()
        .is_some_and(|p| p.contains("incomplete")));

    let m = message(
        "assistant",
        vec![AiMessagePartDto {
            r#type: "reasoning".into(),
            text: Some("还没想完的半截".into()),
            attachment_id: None,
            tool_call_id: None,
            json_payload: Some(json!({ "incomplete": true })),
        }],
    );
    assert!(
        turns_of(&m, &AttachmentPlan::empty()).is_empty(),
        "只有未完成思考的助手消息不能回放成一条空 assistant 轮"
    );
}

/// 思考一转入正文/工具分片就先封块检查点；后面轮末再封不能把同一段思考写两遍。
#[test]
fn reasoning_prefix_is_checkpointed_once_when_output_starts() {
    let mut sink = Sink::default();
    sink.push_reasoning("第一段");
    assert!(sink.seal_reasoning_prefix());
    assert!(!sink.seal_reasoning_prefix(), "同一截思考只封一次");
    sink.push_reasoning("第二段");
    assert!(sink.seal_reasoning_prefix());
    let parts = parts_of(&sink);
    let reasoning: Vec<_> = parts
        .iter()
        .filter(|(kind, _, _, _)| kind == "reasoning")
        .collect();
    assert_eq!(reasoning.len(), 2, "两段思考各成一个块");
    assert_eq!(reasoning[0].1, "第一段");
    assert_eq!(reasoning[1].1, "第二段");
    assert_eq!(
        sink.reasoning_round, "第一段第二段",
        "轮末回传给上游的整轮思考仍然完整"
    );
    assert_eq!(sink.seal_reasoning_part(), "第一段第二段");
    assert_eq!(
        parts_of(&sink)
            .iter()
            .filter(|(kind, _, _, _)| kind == "reasoning")
            .count(),
        2,
        "轮末封尾不能再写一遍"
    );

    // 封过前半截之后又流出一截思考、随后被打断：只把新流出的那截标成 incomplete。
    let mut interrupted = Sink::default();
    interrupted.push_reasoning("已经想完的");
    interrupted.seal_reasoning_prefix();
    interrupted.push_reasoning("还没想完的");
    let parts = parts_of(&interrupted);
    let reasoning: Vec<_> = parts
        .iter()
        .filter(|(kind, _, _, _)| kind == "reasoning")
        .collect();
    assert_eq!(reasoning.len(), 2);
    assert_eq!(reasoning[0].1, "已经想完的");
    assert!(reasoning[0].3.is_none(), "前缀是完整思考");
    assert_eq!(reasoning[1].1, "还没想完的");
    assert!(reasoning[1]
        .3
        .as_deref()
        .is_some_and(|p| p.contains("incomplete")));
}

/// 取消 / 失败时，当前轮已经提前封成块的思考也要标 incomplete（下次回放跳过）。
#[test]
fn cancelled_round_marks_checkpointed_reasoning_incomplete() {
    let mut sink = Sink::default();
    sink.push_reasoning("这一轮想到一半、已经被提前封块的思考");
    assert!(sink.seal_reasoning_prefix());
    sink.mark_current_reasoning_incomplete();
    let parts = parts_of(&sink);
    let reasoning = parts
        .iter()
        .find(|(kind, _, _, _)| kind == "reasoning")
        .expect("思考仍要给界面看");
    assert!(
        reasoning
            .3
            .as_deref()
            .is_some_and(|payload| payload.contains("incomplete")),
        "取消 / 失败后当前轮的思考必须是 incomplete：{:?}",
        reasoning.3
    );
}

/// 一条助手消息里的多轮工具往返必须按原顺序还原，而不是正文一堆、调用一堆、结果一堆。
#[test]
fn history_replays_tool_rounds_in_order_and_skips_incomplete_tail() {
    let mut m = message(
        "assistant",
        vec![
            AiMessagePartDto {
                r#type: "reasoning".into(),
                text: Some("第一轮想".into()),
                attachment_id: None,
                tool_call_id: None,
                json_payload: None,
            },
            text_part("第一轮正文"),
            AiMessagePartDto {
                r#type: "tool_call".into(),
                text: None,
                attachment_id: None,
                tool_call_id: Some("call_1".into()),
                json_payload: Some(json!({ "name": "list_skills", "arguments": "{}" })),
            },
            AiMessagePartDto {
                r#type: "tool_result".into(),
                text: Some("工具结果".into()),
                attachment_id: None,
                tool_call_id: Some("call_1".into()),
                json_payload: None,
            },
            AiMessagePartDto {
                r#type: "reasoning".into(),
                text: Some("第二轮想".into()),
                attachment_id: None,
                tool_call_id: None,
                json_payload: None,
            },
            text_part("第二轮正文"),
            AiMessagePartDto {
                r#type: "reasoning".into(),
                text: Some("第三轮还没想完".into()),
                attachment_id: None,
                tool_call_id: None,
                json_payload: Some(json!({ "incomplete": true })),
            },
        ],
    );
    m.text = "第一轮正文第二轮正文".into();
    let turns = turns_of(&m, &AttachmentPlan::empty());
    assert_eq!(
        turns.iter().map(|t| t.role.as_str()).collect::<Vec<_>>(),
        vec!["assistant", "tool", "assistant"],
        "顺序必须是 助手→工具→下一轮助手"
    );
    assert_eq!(turns[0].reasoning.as_deref(), Some("第一轮想"));
    assert_eq!(turns[0].tool_calls.len(), 1);
    assert_eq!(turns[1].tool_call_id.as_deref(), Some("call_1"));
    assert_eq!(turns[2].reasoning.as_deref(), Some("第二轮想"));
    assert_eq!(turns[2].content, "第二轮正文");
    assert!(
        turns
            .iter()
            .all(|t| t.reasoning.as_deref() != Some("第三轮还没想完")),
        "未完成的思考不许进下一次请求"
    );
}

/// 工具结果必须**带着 `tool_call_id`** 单独成轮：否则上游看到的工具结果没有对应的调用
/// （OpenAI 会直接 400，而错误信息完全指不到这里）。
#[test]
fn tool_results_become_their_own_turn_with_the_call_id() {
    let m = message(
        "tool",
        vec![AiMessagePartDto {
            r#type: "tool_result".into(),
            text: Some("结果正文".into()),
            attachment_id: None,
            tool_call_id: Some("call_1".into()),
            json_payload: None,
        }],
    );
    let turns = turns_of(&m, &AttachmentPlan::empty());
    assert_eq!(turns.len(), 1);
    assert_eq!(turns[0].role, "tool");
    assert_eq!(turns[0].tool_call_id.as_deref(), Some("call_1"));
    assert_eq!(turns[0].content, "结果正文");
}

/// 助手的工具调用要从 `json_payload` 里还原（名字 + 参数 JSON 文本）。
#[test]
fn assistant_tool_calls_round_trip_through_parts() {
    let m = message(
        "assistant",
        vec![AiMessagePartDto {
            r#type: "tool_call".into(),
            text: None,
            attachment_id: None,
            tool_call_id: Some("call_9".into()),
            json_payload: Some(json!({ "name": "web_search", "arguments": { "q": "x" } })),
        }],
    );
    let turns = turns_of(&m, &AttachmentPlan::empty());
    assert_eq!(turns.len(), 1, "正文空但有工具调用 → 助手轮仍要进上下文");
    assert_eq!(turns[0].tool_calls.len(), 1);
    assert_eq!(turns[0].tool_calls[0].id, "call_9");
    assert_eq!(turns[0].tool_calls[0].name, "web_search");
    assert_eq!(turns[0].tool_calls[0].arguments, "{\"q\":\"x\"}");
}

/// 没有块的旧消息（或纯文本消息）**按正文兜底** —— 历史里少一轮会让模型答非所问。
#[test]
fn messages_without_parts_fall_back_to_text() {
    let mut m = message("user", Vec::new());
    m.text = "你好".into();
    let turns = turns_of(&m, &AttachmentPlan::empty());
    assert_eq!(turns.len(), 1);
    assert_eq!(turns[0].content, "你好");
    // 完全空的（既没有块也没有正文）→ 不产生空轮
    let mut empty = message("user", Vec::new());
    empty.text = "   ".into();
    assert!(turns_of(&empty, &AttachmentPlan::empty()).is_empty());
}

/// 请求消息中的卡片 mention：`modelText` 必须按序拼回正文，模型才不会丢失卡片。
#[test]
fn mention_parts_contribute_their_model_text() {
    let m = message(
        "user",
        vec![
            crate::ai::conversations::AiMessagePartDto {
                r#type: "mention".into(),
                text: None,
                attachment_id: None,
                tool_call_id: None,
                json_payload: Some(json!({
                    "kind": "character_card",
                    "name": "凛",
                    "modelText": "[CHARACTER CARD]\n凛\n银发",
                    "snapshot": { "prompt": "银发" },
                })),
            },
            crate::ai::conversations::AiMessagePartDto {
                r#type: "text".into(),
                text: Some("保留构图".into()),
                attachment_id: None,
                tool_call_id: None,
                json_payload: None,
            },
        ],
    );
    let turns = turns_of(&m, &AttachmentPlan::empty());
    assert_eq!(turns.len(), 1);
    assert_eq!(turns[0].content, "[CHARACTER CARD]\n凛\n银发保留构图");
}

/// `/技能` 的正文快照只从请求消息的 skill mention 中获取。
#[test]
fn explicit_skill_body_comes_from_the_user_message() {
    let mut m = message(
        "user",
        vec![crate::ai::conversations::AiMessagePartDto {
            r#type: "mention".into(),
            text: None,
            attachment_id: None,
            tool_call_id: None,
            json_payload: Some(json!({
                "kind": "skill",
                "name": "demo-skill",
                "version": "3",
                "body": "按这个做",
            })),
        }],
    );
    m.id = "u1".into();
    let found = explicit_skills_of(&[m], Some("u1"));
    assert_eq!(found.len(), 1);
    assert_eq!(found[0].0, "demo-skill");
    assert_eq!(found[0].1.as_deref(), Some("3"));
    assert_eq!(found[0].2, "按这个做");
    // 无请求消息 id / 不匹配：不加载
    assert!(explicit_skills_of(&[], Some("u1")).is_empty());
}

/// 取消旗标：**立起来 ≠ 立刻停**（主循环在安全点自己收尾，R6 要求它先把话说完）。
/// 工具结果 → 上游一轮：**截断上限按工具挑**（2026-12-05）。
///
/// 执行器是"结果回给模型"的唯一闸口。这里钉的是"整份"这条路不被 32k 拦住，
/// 并且**结尾那段说明确实进了模型看到的那一轮**（不是只存在 `CallOutcome` 里）。
/// 反向的那一半（普通工具照旧截断）在 `tools/tests.rs` 的
/// 「load_skill_的正文整份回给模型_别的工具照旧截断」里。
#[test]
fn sink_keeps_a_whole_skill_body_but_trims_ordinary_results() {
    // 末句是判据：截断只会从**结尾**切，尾巴还在就说明整份都进去了
    const TAIL: &str = "末尾的收尾纪律";
    let long = format!(
        "<skill_content name=\"long\">\n{}{TAIL}\n</skill_content>",
        "规则一段。\n".repeat(8000)
    );
    let make = |content: String, keep_whole: bool| {
        let mut outcome = CallOutcome::failure("X", "", "not_required", 0);
        outcome.ok = true;
        outcome.code = None;
        outcome.content = content;
        outcome.keep_whole = keep_whole;
        outcome
    };
    let result_text = |call_id: &str| {
        let mut sink = Sink::default();
        sink.push_tool_result(
            call_id,
            "load_skill",
            &make(crate::tools::tools::truncate_for_tool(&long, true).0, true),
        );
        let text = sink
            .parts
            .iter()
            .find(|(kind, _, id, _)| kind == "tool_result" && id.as_deref() == Some(call_id))
            .map(|(_, text, _, _)| text.clone())
            .expect("工具结果要落成一个块");
        text
    };

    // ① 整份：模型看到的那块块里，结尾还在
    let kept = result_text("call-1");
    assert!(
        kept.ends_with(&format!("{TAIL}\n</skill_content>")),
        "整份的正文被切掉了尾巴：{}",
        &kept[..kept.len().min(120)]
    );

    // ② 普通口径：同一段正文走 32k 截断，模型看到的块块里是带说明的那份
    let mut sink = Sink::default();
    let (short, cut) = crate::tools::tools::truncate_for_tool(&long, false);
    assert!(cut, "普通工具必须照旧被截断");
    sink.push_tool_result("call-2", "web_fetch", &make(short, false));
    let trimmed = sink
        .parts
        .iter()
        .find(|(kind, _, id, _)| kind == "tool_result" && id.as_deref() == Some("call-2"))
        .map(|(_, text, _, _)| text.clone())
        .expect("工具结果要落成一个块");
    assert!(trimmed.contains("结果过长已截断"));
    assert!(!trimmed.contains(TAIL), "截断后的正文不该还带着结尾");
    assert!(trimmed.chars().count() < long.chars().count());
}

/// 快照卡里的**正文全文**（2026-12-06）。
///
/// 现场：点开 skill 卡的详情，永远只看到开头的 400 字（用户："为什么老给我截断？"）。
/// 根因是详情弹窗读的是工具卡摘要（`tool.completed` 的 `preview`，上限
/// `MAX_PREVIEW_CHARS`），而流式那一刻消息块还没落库，界面手上只有事件。
///
/// 这条用例钉两件事：
/// ① `skillSnapshot.body` 带着**整份**正文（详情弹窗点开读的就是它）；
/// ② 落进 `ai_message_parts` 的 payload **去掉** `body` —— 同一行的 `text`
///    就是这份正文，留着等于同一行里存两遍（历史回放从 `text` 取全文）。
#[test]
fn snapshot_body_reaches_the_ui_but_not_the_part_payload() {
    const TAIL: &str = "末尾的收尾纪律";
    let body = format!("{}{TAIL}", "规则一段。\n".repeat(2000));
    let mut outcome = CallOutcome::failure("X", "", "not_required", 0);
    outcome.ok = true;
    outcome.code = None;
    outcome.content = format!("<skill_content name=\"long\">\n{body}\n</skill_content>");
    outcome.result = json!({
        "name": "load_skill",
        "skillSnapshot": { "name": "long", "body": body, "excerpt": "规则一段。…" },
    });
    let mut sink = Sink::default();
    sink.push_tool_result("call-1", "load_skill", &outcome);
    let part = sink
        .parts
        .iter()
        .find(|(kind, _, id, _)| kind == "tool_result" && id.as_deref() == Some("call-1"))
        .expect("工具结果要落成一个块");
    // ① 事件 / 结构化结果里是完整正文
    let snapshot = outcome.result["skillSnapshot"].clone();
    assert_eq!(snapshot["body"].as_str(), Some(body.as_str()));
    // ② 落库的那份 payload 不带 `body`（正文在同块的 `text` 里），但快照的其余键还在
    let payload = part.3.as_ref().expect("工具结果块要有 payload");
    let stored = &payload["skillSnapshot"];
    assert!(
        stored.get("body").is_none(),
        "落库的 payload 不该再存一份正文：{stored}"
    );
    assert_eq!(stored["name"], json!("long"));
    assert_eq!(stored["excerpt"], json!("规则一段。…"));
    assert!(
        part.1.contains(TAIL) && part.1.contains(&body),
        "块正文必须是整份（从 text 读全文）"
    );
}

#[test]
fn cancel_flag_lifecycle() {
    let executor = Executor::new();
    assert!(
        !executor.request_cancel("r1"),
        "不在跑的 Run 没什么可取消的"
    );
    executor.mark_running("r1");
    assert!(executor.request_cancel("r1"));
    assert!(executor.is_cancelled("r1"));
    executor.mark_done("r1");
    assert!(
        !executor.is_cancelled("r1"),
        "收尾之后旗标必须清掉（否则下一次 Run 一开就取消）"
    );
    assert!(!executor.request_cancel("r1"));
}

/// 软取消：与硬取消**两条旗标**，它只让主循环在安全点收尾，不参与逐字中断。
#[test]
fn soft_cancel_is_a_separate_flag_from_hard_cancel() {
    let executor = Executor::new();
    assert!(
        !executor.request_cancel_after_step("r1"),
        "不在跑的 Run 没什么可取消的"
    );
    executor.mark_running("r1");
    assert!(executor.request_cancel_after_step("r1"));
    assert!(executor.is_cancelled_after_step("r1"));
    assert!(
        !executor.is_cancelled("r1"),
        "软取消不许让 stream_chat 的逐字中断判断为真（否则正文会被截断）"
    );
    // 硬取消已经立过时，软旗标不再重复加
    executor.mark_running("r2");
    assert!(executor.request_cancel("r2"));
    assert!(!executor.request_cancel_after_step("r2"));
    // 收尾之后两条旗标都要清掉，否则下一次 Run 一开就取消
    executor.mark_done("r1");
    executor.mark_done("r2");
    assert!(!executor.is_cancelled_after_step("r1"));
    assert!(!executor.is_cancelled("r2"));
}

/// `reason` 只给界面看：**必须摘掉**，不能漏进工具参数。
#[test]
fn take_reason_strips_the_ui_only_field() {
    let mut raw = r#"{"query":"krea","reason":"先确认本机有没有这个工作流"}"#.to_string();
    let reason = take_reason(&mut raw);
    assert_eq!(reason.as_deref(), Some("先确认本机有没有这个工作流"));
    let parsed: Value = serde_json::from_str(&raw).unwrap();
    assert!(parsed.get("reason").is_none(), "reason 不许传给工具");
    assert_eq!(parsed["query"], "krea", "其余参数一个字都不许动");

    // 没写就是没有；参数不是对象时原样返回
    let mut none = r#"{"query":"x"}"#.to_string();
    assert!(take_reason(&mut none).is_none());
    assert_eq!(none, r#"{"query":"x"}"#);
    let mut array = "[1,2]".to_string();
    assert!(take_reason(&mut array).is_none());
    assert_eq!(array, "[1,2]");
}

/// 2026-12-22 真库：`comfy_submit` 等 420 秒超时后，模型连查 9 次（get_run /
/// get_status / view_outputs）直到查询额度耗尽。超时后本 Run 的这些调用必须当场拒，
/// 让模型直接收尾；`comfy_submit` 与其它工具不受影响。
#[test]
fn 超时提交之后本run的comfy轮询调用被拦() {
    let mut session = crate::tools::tools::ToolSession::default();
    assert!(!is_post_timeout_poll(&session, "comfy_get_status"));
    session.awaiting_artifact_submit = true;
    for name in [
        "comfy_get_status",
        "comfy_get_run",
        "comfy_view_outputs",
        "comfy_recent_successes",
    ] {
        assert!(is_post_timeout_poll(&session, name), "{name} 应被拦");
    }
    assert!(!is_post_timeout_poll(&session, "comfy_submit"));
    assert!(!is_post_timeout_poll(&session, "search_prompts"));
    assert!(!is_post_timeout_poll(&session, "write_file"));
}

/// 首轮模型未生成标题时的兜底（现象：两轮都显示「新对话」，列表中无法区分）。
#[test]
fn 首条用户消息兜底成标题且去掉卡片标记() {
    // 工作台把 `@` 选的卡拼在正文前面：去掉槽位标记后，第一行是卡名 —— 比「新对话」有信息量
    assert_eq!(
        title_from_user_message("[STYLE SPEC]\n二次元三次元混搭画风\nPhysically based anime…")
            .as_deref(),
        Some("二次元三次元混搭画风")
    );
    assert_eq!(
        title_from_user_message("[CHARACTER CARD]\n成熟deepseek鲸鱼娘\n正文").as_deref(),
        Some("成熟deepseek鲸鱼娘")
    );
    // 普通消息：第一行前 20 个字（按**字符**截，别把中文切坏）
    assert_eq!(
        title_from_user_message("一二三四五六七八九十一二三四五六七八九十甲乙丙").as_deref(),
        Some("一二三四五六七八九十一二三四五六七八九十")
    );
    // 只有标记 / 空消息：不编标题
    assert_eq!(
        title_from_user_message("[STYLE SPEC]\n\n[CHARACTER CARD]\n  "),
        None
    );
    assert_eq!(title_from_user_message(""), None);
}

#[test]
fn 只有我们自己产出的四条工具结果能把图附进下一轮() {
    assert!(may_attach_reference_images("comfy_load_workflow"));
    assert!(may_attach_reference_images("comfy_view_outputs"));
    // 2026-11-11：本次刚生成的图也要附上，否则模型只能看到 mediaId、看不到画面。
    assert!(may_attach_reference_images("comfy_submit"));
    // 2026-11-13：角色卡 / 画风卡的示例图（`view_card_examples`）也是我们自己的结果。
    assert!(may_attach_reference_images("view_card_examples"));
    // 外来工具（MCP / 其它）的结果不许决定读本机哪个文件。
    assert!(!may_attach_reference_images("mcp__whatever"));
    assert!(!may_attach_reference_images("read_file"));
}

/// **重试时要重放"模型看过的那张参考图"**（2026-11-18 用户报）。
///
/// 现场：AI 调工具拿到图（图挂在一条**内存里的临时 user 轮**上）、回复随即被中断；
/// 点「重试」→ 新 Run 从库里重建历史，图没了，模型回一句"我没收到图"。
/// 图本身不落库（一张缩图也有几十上百 KB），落的是工具结果里的路径清单
/// （`jsonPayload.referenceImages`）——重放时按它重新读、重新缩。
#[test]
fn retry_replays_the_reference_image_the_model_had_seen() {
    let root = crate::infra::testpaths::scratch("executor-replay-ref");
    std::fs::create_dir_all(&root).unwrap();
    let file = root.join("seen.png");
    image::RgbImage::from_pixel(64, 48, image::Rgb([10, 20, 30]))
        .save(&file)
        .unwrap();
    let path = file.to_string_lossy().to_string();

    let mut m = message(
        "assistant",
        vec![
            AiMessagePartDto {
                r#type: "tool_call".into(),
                text: None,
                attachment_id: None,
                tool_call_id: Some("call_1".into()),
                json_payload: Some(json!({ "name": "comfy_load_workflow", "arguments": "{}" })),
            },
            AiMessagePartDto {
                r#type: "tool_result".into(),
                text: Some("工具结果".into()),
                attachment_id: None,
                tool_call_id: Some("call_1".into()),
                json_payload: Some(json!({
                    "name": "comfy_load_workflow",
                    "ok": true,
                    "referenceImages": [
                        { "nodeId": "5", "file": "seen.png", "path": path, "exists": true }
                    ],
                })),
            },
        ],
    );
    m.status = "failed".into();

    let mut budget = crate::ai::reference_attach::Budget::default();
    let mut already = HashSet::new();
    let mut replay = ReferenceReplay {
        enabled: true,
        inline_mentions: false,
        can_inline: true,
        budget: &mut budget,
        already: &mut already,
    };
    let turns = turns_of_with(&m, &AttachmentPlan::empty(), &mut replay);
    assert_eq!(
        turns.len(),
        3,
        "助手轮 + 工具轮 + 附图的那条 user 轮：{turns:?}"
    );
    let last = turns.last().unwrap();
    assert_eq!(last.role, "user", "附图轮必须排在工具结果之后");
    assert_eq!(last.images.len(), 1, "图要真的随这一轮重新发出去");
    assert!(last.content.contains("原图 64×48"), "{}", last.content);
    assert_eq!(budget.attached(), 1);

    // 不重放（历史中间那些旧回复 / 正常的新消息）：一条附图轮都不该冒出来
    let mut budget = crate::ai::reference_attach::Budget::default();
    let mut already = HashSet::new();
    let mut off = ReferenceReplay {
        enabled: false,
        inline_mentions: false,
        can_inline: true,
        budget: &mut budget,
        already: &mut already,
    };
    assert_eq!(
        turns_of_with(&m, &AttachmentPlan::empty(), &mut off).len(),
        2,
        "不重放时只有助手轮与工具轮"
    );
    crate::infra::testpaths::cleanup(&root);
}

/// 用户从 `@` 菜单引用的画廊产物：参考图要直接挂在本条用户消息上（不等工具轮），
/// 并与工具参考图共用同一份预算 / 图片准入。`replay.inline_mentions=true` 时才附图，
/// 旧消息不会每跑重复占预算；`replay.enabled` 是另一条（工具结果重放）职责。
#[test]
fn gallery_mention_inlines_its_reference_image_on_the_user_turn() {
    let root = crate::infra::testpaths::scratch("executor-gallery-mention");
    std::fs::create_dir_all(&root).unwrap();
    let file = root.join("gallery-fox.png");
    image::RgbImage::from_pixel(64, 48, image::Rgb([30, 40, 50]))
        .save(&file)
        .unwrap();
    let path = file.to_string_lossy().to_string();

    let m = message(
        "user",
        vec![
            AiMessagePartDto {
                r#type: "mention".into(),
                text: None,
                attachment_id: None,
                tool_call_id: None,
                json_payload: Some(json!({
                    "kind": "gallery_media",
                    "name": "红狐参考",
                    "modelText": "[GALLERY MEDIA]\n红狐参考（mediaId=41）",
                    "snapshot": { "id": 41, "originalName": "gallery-fox.png" },
                    "referenceImages": [{
                        "nodeId": "41",
                        "label": "用户引用的画廊产物 #41",
                        "file": "gallery-fox.png",
                        "path": path,
                        "exists": true,
                        "width": 64,
                        "height": 48,
                    }],
                })),
            },
            text_part("参考它的颜色"),
        ],
    );
    let mut budget = crate::ai::reference_attach::Budget::default();
    let mut already = HashSet::new();
    let mut replay = ReferenceReplay {
        enabled: false,
        inline_mentions: true,
        can_inline: true,
        budget: &mut budget,
        already: &mut already,
    };
    let turns = turns_of_with(&m, &AttachmentPlan::empty(), &mut replay);
    assert_eq!(
        turns.len(),
        1,
        "mention 与请求正文同属一条用户消息：{turns:?}"
    );
    assert_eq!(turns[0].role, "user");
    assert_eq!(turns[0].images.len(), 1, "参考图要直接随用户消息内联");
    assert!(turns[0].content.contains("红狐参考（mediaId=41）"));
    assert!(
        turns[0].content.contains("原图 64×48"),
        "要告诉模型附上的是缩图与原尺寸：{}",
        turns[0].content
    );
    assert_eq!(budget.attached(), 1, "使用与工具参考图共用的每 Run 预算");

    // 不支持图片的模型 / 协议：文字引用还在，但不会把不合法图片塞进请求。
    let mut no_image_budget = crate::ai::reference_attach::Budget::default();
    let mut no_image_already = HashSet::new();
    let mut no_image = ReferenceReplay {
        enabled: false,
        inline_mentions: true,
        can_inline: false,
        budget: &mut no_image_budget,
        already: &mut no_image_already,
    };
    let turns = turns_of_with(&m, &AttachmentPlan::empty(), &mut no_image);
    assert_eq!(turns.len(), 1);
    assert!(turns[0].images.is_empty());
    assert!(turns[0].content.contains("红狐参考（mediaId=41）"));

    // 旧消息（不是最新一条用户消息）：保留文字与 mediaId，但不重复附图占预算。
    let mut old_budget = crate::ai::reference_attach::Budget::default();
    let mut old_already = HashSet::new();
    let mut old = ReferenceReplay {
        enabled: false,
        inline_mentions: false,
        can_inline: true,
        budget: &mut old_budget,
        already: &mut old_already,
    };
    let turns = turns_of_with(&m, &AttachmentPlan::empty(), &mut old);
    assert_eq!(turns.len(), 1);
    assert!(turns[0].images.is_empty());
    assert!(turns[0].content.contains("红狐参考（mediaId=41）"));
    crate::infra::testpaths::cleanup(&root);
}

/// 2026-12-13：这个会话还没有任务与计划时，成功工具结果后面要**催一次开工** ——
/// 旧的计划进度回执在没有计划时是空串，新会话一次提醒都收不到（用户报"更新不积极"）。
#[test]
fn 没有任务与计划时工具结果后面会催开工() {
    let nudge = kickoff_nudge(true, 0, "list_dir").expect("第一次工具调用就该催");
    assert!(nudge.contains("还没有任务与计划"), "{nudge}");
    assert!(nudge.contains("`session_state`"), "要点名工具：{nudge}");
    assert!(nudge.contains("3~7 步计划"), "要给具体做法：{nudge}");
    assert!(
        nudge.contains("`ask_user_question`"),
        "方向没定时也要把实时提问卡带上：{nudge}"
    );
    // 全文只有一行（回执挂在工具结果尾部，别撑成一段）。
    assert_eq!(nudge.trim().lines().count(), 1);

    // 已经有任务与计划（needs_kickoff = false）：一个字都不加，别打扰。
    assert_eq!(kickoff_nudge(false, 0, "list_dir"), None);
    // 状态工具自己不要催（它的结果就是整份状态）。
    assert_eq!(kickoff_nudge(true, 0, "session_state"), None);
    // 收尾提问一返回这一轮就结束，催了也传不回模型。
    assert_eq!(kickoff_nudge(true, 0, "ask_follow_up"), None);
    // 一跑最多催 3 次：再多只是把每一条工具结果刷满。
    assert!(kickoff_nudge(true, MAX_KICKOFF_NUDGES - 1, "list_dir").is_some());
    assert_eq!(kickoff_nudge(true, MAX_KICKOFF_NUDGES, "list_dir"), None);

    // 实时提问卡本身（`ask_user_question`）要催：用户刚答完取舍，正是该把结论写进状态的时候。
    assert!(kickoff_nudge(true, 0, "ask_user_question").is_some());
}

/// 2026-12-13 真库：那一跑工具调用数为 0，回复却写"记了四条"，`memory.md` 一条没变。
/// 判据：正文声称"已记住"而这一跑没有成功写入时，后端要把更正接在正文后面；
/// 正常的叙述（"我会记住"）与真的调用过 `remember` 都不能被误伤。
#[test]
fn 声称已记住但没写进去时要更正() {
    let note = memory_claim_note("已经记进长期记忆了，四条都在。").expect("必须更正");
    assert!(note.contains("没有成功写入长期记忆"), "{note}");
    assert!(note.contains("记忆文件一个字都没变"), "{note}");
    assert!(
        note.trim().starts_with("（更正"),
        "要一眼看出是更正：{note}"
    );

    // 只认完成态说法：叙述 / 未来时不许误伤
    assert_eq!(memory_claim_note("我会记住这个偏好，下次直接用。"), None);
    assert_eq!(memory_claim_note("记住了，先这样。"), None);
    assert_eq!(memory_claim_note("现在开始出图。"), None);
}

fn 陈旧计划快照() -> crate::ai::session_state::SessionState {
    use crate::ai::session_state::{PlanStep, SessionState};
    let mut snapshot = SessionState {
        task: "审读并修订 2.5D 纸面画风全身提示词".into(),
        ..Default::default()
    };
    snapshot.plan = vec![
        PlanStep {
            step: "读原提示词".into(),
            status: "done".into(),
        },
        PlanStep {
            step: "改画风段".into(),
            status: "doing".into(),
        },
        PlanStep {
            step: "接场景".into(),
            status: "pending".into(),
        },
    ];
    snapshot
}

/// 2026-12-13 真库 P1 的后半段：计划停在 4/5、之后三跑一次没改过，回复还在念
/// "4/5 完成 / 5.[待办]"，而任务早已从"审读"漂到"改画风卡"。
/// 判据：状态文件写完之后**启动过几个 Run**（不含本跑）—— 过阈值就在工具结果后面催。
#[test]
fn 计划跨跑没动时工具结果后面会催更新() {
    let snapshot = 陈旧计划快照();
    let nudge = stale_plan_nudge(&snapshot, STALE_PLAN_RUNS, 0).expect("上一跑之后没动过就该催");
    assert!(nudge.contains("1 跑没再更新过"), "{nudge}");
    assert!(
        nudge.contains("还剩 2 步没标完成"),
        "要点清还剩几步：{nudge}"
    );
    assert!(
        nudge.contains("审读并修订 2.5D 纸面画风全身提示词"),
        "要把当前任务念出来，模型才知道旧任务是什么：{nudge}"
    );
    assert!(nudge.contains("`session_state`"), "要点名工具：{nudge}");
    assert_eq!(
        nudge.trim().lines().count(),
        1,
        "回执挂在工具结果尾部，只占一行：{nudge}"
    );

    // 刚写过计划的那一跑（跨 0 跑）不催。
    assert_eq!(stale_plan_nudge(&snapshot, 0, 0), None);

    // 计划全做完：不催 —— 陈旧与否是状态卡与用户的事，不该在收口之后念它。
    let mut done = 陈旧计划快照();
    for step in &mut done.plan {
        step.status = "done".into();
    }
    assert_eq!(stale_plan_nudge(&done, 5, 0), None);

    // 一跑最多催两条：再多只是把每条工具结果刷满。
    assert!(stale_plan_nudge(&snapshot, 3, MAX_STALE_PLAN_NUDGES - 1).is_some());
    assert_eq!(stale_plan_nudge(&snapshot, 3, MAX_STALE_PLAN_NUDGES), None);
}

/// 陈旧度按 `ai_runs.started_at` 与状态文件 `updated_at` 数：**不含本跑**。
#[test]
fn 状态写完之后启动过几个_run_按库里时间数() {
    use crate::web::routes::AppState;

    let dir = crate::infra::testpaths::scratch("stale-plan-runs");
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
    let state = AppState::new(conn, ":memory:", dir.join("media"));
    state
        .write(|tx| {
            tx.execute("INSERT INTO ai_conversations (id) VALUES ('c1')", [])?;
            for (id, started) in [
                ("r1", "2026-12-13T07:00:00.000Z"),
                ("r2", "2026-12-13T09:20:00.000Z"),
                ("r3", "2026-12-13T09:40:00Z"),
            ] {
                tx.execute(
                    "INSERT INTO ai_runs (id, conversation_id, status, started_at) \
                     VALUES (?1, 'c1', 'completed', ?2)",
                    rusqlite::params![id, started],
                )?;
            }
            Ok(())
        })
        .unwrap();

    // 状态写于 09:15（r1 之后、r2 之前）：r2、r3 都算"之后启动的"，本跑要扣掉。
    assert_eq!(
        runs_since_state_update(&state, "c1", "r3", "2026-12-13T09:15:49Z"),
        1
    );
    assert_eq!(
        runs_since_state_update(&state, "c1", "r1", "2026-12-13T09:15:49Z"),
        2,
        "本跑是 r1：之后启动的 r2 / r3 都算（本跑自己被扣掉）"
    );
    // 状态比所有 Run 都新：一次都没动过也不催（刚写完）。
    assert_eq!(
        runs_since_state_update(&state, "c1", "r3", "2026-12-13T10:00:00Z"),
        0
    );
    // 没有内容时间（从没写过状态）：没有基准，不判陈旧。
    assert_eq!(runs_since_state_update(&state, "c1", "r3", ""), 0);

    crate::infra::testpaths::cleanup(&dir);
}

/// ② 回填与上一跑**同形**：发出去的那一份（含回执）原样回来，不再被改写。
///
/// 这是跨跑前缀命中的分水岭。改造前落库的是去掉回执的原文，回填时又按今天的措辞
/// 翻新一遍（`[上一轮工具执行时的…]`）—— 于是历史从**第一张带回执的工具卡**起就与
/// 上一跑真正发出去的那份分叉，往后整段按全价重读。
#[test]
fn 工具结果回填优先用发出去的那一份() {
    let sent = "工具原文\n\n（计划进度 1/3：定方向；做完就用 `session_state` 把状态改掉）";
    let part = AiMessagePartDto {
        r#type: "tool_result".into(),
        text: Some("工具原文".into()),
        attachment_id: None,
        tool_call_id: Some("call-1".into()),
        json_payload: Some(json!({ "replayText": sent })),
    };
    assert_eq!(
        replayed_tool_content_of(&part),
        sent,
        "落库时存的那一份必须逐字节回来"
    );

    // 老数据（没有 replayText、而 text 里确实带着回执）：还走原来的翻新逻辑，形状不变。
    // 这类行是改造前某些路径留下的；`replayText` 一上线，新行不再走这条路。
    let legacy = AiMessagePartDto {
        text: Some(sent.into()),
        json_payload: Some(json!({ "name": "list_skills", "ok": true })),
        ..part
    };
    assert_eq!(
        replayed_tool_content_of(&legacy),
        "[上一轮工具执行时的计划进度 1/3：定方向]\n工具原文",
    );

    // 没有回执的普通结果：两个键都没有时原样返回。
    let plain = AiMessagePartDto {
        text: Some("原样".into()),
        json_payload: None,
        ..legacy
    };
    assert_eq!(replayed_tool_content_of(&plain), "原样");
}

/// `set_replay_text` 只改**那一条**工具结果的 payload，而且不动界面读的 `text`。
#[test]
fn 记下发出去的那一份只写_payload() {
    let mut sink = Sink::default();
    let outcome = CallOutcome {
        content: "工具原文".into(),
        preview: String::new(),
        ok: true,
        code: None,
        approval: "not_required".into(),
        result: Value::Null,
        elapsed_ms: 1,
        cached: false,
        ends_turn: false,
        keep_whole: false,
    };
    sink.push_tool_result("call-1", "list_skills", &outcome);
    sink.set_replay_text("call-1", "工具原文\n\n（计划进度 1/3）");

    let part = sink
        .parts
        .iter()
        .find(|(kind, _, _, _)| kind == "tool_result")
        .expect("工具结果块必须在");
    assert_eq!(part.1, "工具原文", "界面读的 text 仍然是去掉回执的那一份");
    assert_eq!(
        part.3.as_ref().unwrap()["replayText"],
        "工具原文\n\n（计划进度 1/3）"
    );
}

/// 造一条工具轮（`tool_call_id` 对应上文的 `call-1`）。
fn tool_turn(call_id: &str, content: &str) -> ChatTurn {
    ChatTurn {
        role: "tool".into(),
        content: content.into(),
        tool_call_id: Some(call_id.into()),
        ..Default::default()
    }
}

/// 造一个带工具调用的 assistant 轮（`(call_id, name)`）。
fn assistant_with_calls(calls: &[(&str, &str)]) -> ChatTurn {
    ChatTurn {
        role: "assistant".into(),
        tool_calls: calls
            .iter()
            .map(|(id, name)| crate::provider::protocol::ToolCallRef {
                id: (*id).into(),
                name: (*name).into(),
                arguments: "{}".into(),
            })
            .collect(),
        ..Default::default()
    }
}

/// 大工具结果"读过即降级"：**只收不是最新一轮的**，而且是 `content` 的纯函数。
///
/// 现场（2026-12-14 真库）：那个一跑 87 万输入 token 的会话里，`search_style_cards`
/// （21,043 字符）这类结果占了后续每轮上下文的一半以上，而它们只是"读一次"。
/// 判据三条：最近一轮必须完整；旧的收成开头 + 取回方式；同一份输入永远同一份输出。
/// `load_skill` 是会话级 sticky，不在这条规则里（见下一条用例）。
#[test]
fn 旧的大工具结果降级而最新一轮保持完整() {
    let big = "技".repeat(crate::ai::tool_collapse::CHARS + 5);
    let small = "小结果".to_string();

    // 种子（上一次跑的历史）：一轮大的 + 一个小的
    let seed = vec![
        ChatTurn {
            role: "system".into(),
            content: "规则".into(),
            ..Default::default()
        },
        ChatTurn {
            role: "user".into(),
            content: "开始".into(),
            ..Default::default()
        },
        assistant_with_calls(&[("call-old", "search_style_cards")]),
        tool_turn("call-old", &big),
        assistant_with_calls(&[("call-small", "list_skills")]),
        tool_turn("call-small", &small),
    ];
    // 本跑最新一轮：又一次大结果
    let trailing = vec![
        assistant_with_calls(&[("call-new", "search_style_cards")]),
        tool_turn("call-new", &big),
    ];

    let turns = round_turns(&seed, &trailing);
    let old = turns
        .iter()
        .find(|t| t.tool_call_id.as_deref() == Some("call-old"))
        .unwrap();
    assert!(
        old.content.starts_with("[工具结果已收回"),
        "旧的大结果必须收起来：{}",
        &old.content[..30]
    );
    assert!(
        old.content.contains("`search_style_cards`"),
        "要能点名是哪个工具，模型才知道怎么取回"
    );
    assert!(
        old.content.chars().count() < crate::ai::tool_collapse::CHARS,
        "收完必须比阈值小，否则等于没省"
    );

    let new = turns
        .iter()
        .find(|t| t.tool_call_id.as_deref() == Some("call-new"))
        .unwrap();
    assert_eq!(
        new.content, big,
        "**最新一轮**的结果必须完整：模型正要拿它干活"
    );

    let tiny = turns
        .iter()
        .find(|t| t.tool_call_id.as_deref() == Some("call-small"))
        .unwrap();
    assert_eq!(tiny.content, small, "小结果一个字节都不动");

    // 纯函数 + 幂等：同一份输入再跑一次（以及在下一跑里回填重建一次）必须逐字节相同。
    let again = round_turns(&seed, &trailing);
    assert_eq!(
        again.iter().map(|t| t.content.as_str()).collect::<Vec<_>>(),
        turns.iter().map(|t| t.content.as_str()).collect::<Vec<_>>(),
    );
    let mut twice = turns.clone();
    collapse_stale_tool_results(&mut twice);
    assert_eq!(
        twice.iter().map(|t| t.content.clone()).collect::<Vec<_>>(),
        turns.iter().map(|t| t.content.clone()).collect::<Vec<_>>(),
        "已经收过的不再变（幂等）：否则同一段历史会越跑越短"
    );
}

/// 豁免名单：提问的作答与这一跑的状态**不许**被收 —— 收了模型就没法接着做。
#[test]
fn 提问作答与会话状态不进降级名单() {
    let long = "答".repeat(crate::ai::tool_collapse::CHARS + 10);
    let seed = vec![
        ChatTurn {
            role: "system".into(),
            content: "规则".into(),
            ..Default::default()
        },
        assistant_with_calls(&[
            ("call-ask", "ask_user_question"),
            ("call-state", "session_state"),
            ("call-skill", "load_skill"),
        ]),
        tool_turn("call-ask", &long),
        tool_turn("call-state", &long),
        tool_turn("call-skill", &long),
        assistant_with_calls(&[("call-new", "list_skills")]),
        tool_turn("call-new", "{}"),
    ];
    let turns = round_turns(&seed, &[]);
    for id in ["call-ask", "call-state", "call-skill"] {
        let turn = turns
            .iter()
            .find(|t| t.tool_call_id.as_deref() == Some(id))
            .unwrap();
        assert_eq!(turn.content, long, "{id} 不许被收：模型要靠它继续做");
    }
}

/// 一个 assistant 轮都没有（纯问答）时什么都不动 —— 降级只针对"工具往返"。
#[test]
fn 没有工具轮时降级是空操作() {
    let seed = vec![
        ChatTurn {
            role: "system".into(),
            content: "规则".into(),
            ..Default::default()
        },
        ChatTurn {
            role: "user".into(),
            content: "问一句".into(),
            ..Default::default()
        },
    ];
    assert_eq!(round_turns(&seed, &[]).len(), 2);
}

/// **稳定前缀的缓存断点标在历史的最后一条上**（2026-12-14 审计）。
///
/// 实时数据段每跑都变，而唯一的滚动断点在它身上；不另标历史末尾的话，下一跑
/// 历史那一段永远命中不了上一跑的缓存（只能命中工具定义）。
#[test]
fn 历史末尾被打上缓存断点_实时数据段不算历史() {
    let mut turns = vec![
        ChatTurn {
            role: "system".into(),
            content: "规则".into(),
            ..Default::default()
        },
        ChatTurn {
            role: "user".into(),
            content: "上一轮的问题".into(),
            ..Default::default()
        },
        ChatTurn {
            role: "assistant".into(),
            content: "上一轮的回答".into(),
            ..Default::default()
        },
        ChatTurn {
            role: "user".into(),
            content: "这一轮的提问".into(),
            ..Default::default()
        },
    ];
    // 实时数据段挂在历史之后：`history_end` 指向它
    turns.push(ChatTurn {
        role: "user".into(),
        content: "## 本次请求的实时数据".into(),
        ..Default::default()
    });
    mark_history_anchor(&mut turns, 4);

    assert!(
        turns[3].cache_anchor,
        "断点要标在历史最后一条（这一轮的提问）上"
    );
    assert!(
        !turns[4].cache_anchor,
        "实时数据段不许当锚点：它每一跑都不一样"
    );
    assert!(
        !turns[0].cache_anchor,
        "系统提示不铺成 messages，标了也没用"
    );

    // 带上去的一整轮（本跑追加的工具轮）不改锚点位置
    let now = round_turns(&turns, &[tool_turn("call-1", "结果")]);
    assert!(now[3].cache_anchor, "拼请求之后锚点必须还在原来那一条上");
}

/// 没有历史（系统提示 + 实时段）时不要硬标一个锚点。
#[test]
fn 没有历史时不标缓存断点() {
    let mut turns = vec![
        ChatTurn {
            role: "system".into(),
            content: "规则".into(),
            ..Default::default()
        },
        ChatTurn {
            role: "user".into(),
            content: "实时数据".into(),
            ..Default::default()
        },
    ];
    mark_history_anchor(&mut turns, 1);
    assert!(
        !turns[1].cache_anchor,
        "第一跑只有实时段：标在这里等于标在每跑都变的段上"
    );
}

/// **跨跑验证断点位置**：上一跑写在"历史末尾"的缓存前缀，必须逐字节出现在下一跑的
/// 请求里（Anthropic 靠"回看 20 条"命中它）；写在实时数据段上的那一份则不该被当锚点。
#[test]
fn 跨跑时历史断点落在下一跑请求里的同一段字节上() {
    use crate::provider::protocol::{Adapter, AnthropicMessagesAdapter};

    let adapter = AnthropicMessagesAdapter;
    let tools = vec![crate::provider::protocol::ToolSpec {
        name: "read_file".into(),
        description: "读文件".into(),
        parameters: serde_json::json!({"type": "object"}),
    }];
    let reasoning = crate::provider::protocol::ReasoningRequest::default();
    let system = ChatTurn {
        role: "system".into(),
        content: "规则".into(),
        ..Default::default()
    };
    let volatile = |text: &str| ChatTurn {
        role: "user".into(),
        content: text.to_string(),
        ..Default::default()
    };

    // 第一跑：历史只有"第一问"，实时数据段接在它后面
    let mut run1 = vec![
        system.clone(),
        ChatTurn {
            role: "user".into(),
            content: "第一问".into(),
            ..Default::default()
        },
        volatile("## 实时数据（第一跑）"),
    ];
    mark_history_anchor(&mut run1, 2);
    let body1 = adapter.build_body("claude", &run1, &tools, &reasoning, None);
    let first = body1["messages"].as_array().unwrap();
    assert_eq!(first.len(), 2);
    assert_eq!(
        first[0]["content"][0]["cache_control"],
        serde_json::json!({ "type": "ephemeral" }),
        "第一跑的断点要打在历史末尾（第一问）上"
    );
    // 实时段上那个断点是**同一跑的滚动断点**（不是锚点）：它只服务本跑后续轮次，
    // 下一跑这一块整体不存在，所以不指望它接上 —— 真正接上历史的是上面那个锚点。
    assert!(
        first[1]["content"][0].get("cache_control").is_some(),
        "滚动断点照旧打在最后一条上"
    );

    // 第二跑：历史多了一问一答，实时数据段换了一份
    let mut run2 = vec![
        system,
        ChatTurn {
            role: "user".into(),
            content: "第一问".into(),
            ..Default::default()
        },
        ChatTurn {
            role: "assistant".into(),
            content: "第一答".into(),
            ..Default::default()
        },
        ChatTurn {
            role: "user".into(),
            content: "第二问".into(),
            ..Default::default()
        },
        volatile("## 实时数据（第二跑）"),
    ];
    mark_history_anchor(&mut run2, 4);
    let body2 = adapter.build_body("claude", &run2, &tools, &reasoning, None);
    let second = body2["messages"].as_array().unwrap();

    // 上一跑锚点那一块（去掉 cache_control 这个元数据）在下一跑里逐字节相同 ——
    // 这正是 Anthropic 回看命中的判据。
    let mut cached = first[0].clone();
    strip_cache_control(&mut cached);
    let mut replayed = second[0].clone();
    strip_cache_control(&mut replayed);
    assert_eq!(
        cached, replayed,
        "上一跑写在历史末尾的那一段在下一跑里变了 —— 历史缓存接不上"
    );
    // 下一跑自己的锚点在新历史末尾（第二问），不是实时段
    assert_eq!(
        second[2]["content"][0]["cache_control"],
        serde_json::json!({ "type": "ephemeral" })
    );
    assert!(
        second[3]["content"][0].get("cache_control").is_some(),
        "滚动断点照旧在最末一条"
    );
}

/// 递归抹掉 `cache_control`（只用于前缀比较）。
fn strip_cache_control(value: &mut serde_json::Value) {
    match value {
        serde_json::Value::Object(map) => {
            map.remove("cache_control");
            for item in map.values_mut() {
                strip_cache_control(item);
            }
        }
        serde_json::Value::Array(items) => {
            for item in items.iter_mut() {
                strip_cache_control(item);
            }
        }
        _ => {}
    }
}

/// 必载 Skill 闸门看**会话级** loadedSkills + 指纹（2026-12-21）。
///
/// 原先只看本 Run 的 `session.has_loaded_skill`：Run 一结束就清空，同一会话
/// 下一个 Run 又被要求重读同一份正文。真库里 12-14 之后 174 次加载有 105 次是重复。
#[test]
fn 必载闸门认会话级已加载且同指纹的_skill() {
    use crate::ai::session_state::{LoadedSkill, SessionState};

    let required = vec![
        ("prompt-engine".to_string(), Some("digest-a".to_string())),
        ("three-view-prompt".to_string(), Some("digest-b".to_string())),
    ];
    let loaded = |state: &SessionState, run_loaded: &[&str]| {
        missing_required_skills(&required, |name| run_loaded.contains(&name), state)
    };

    // 上一跑读过、指纹一致 → 不再要求重读。
    let state = SessionState {
        loaded_skills: vec![
            LoadedSkill {
                name: "prompt-engine".into(),
                digest: "digest-a".into(),
                at: "2026-12-21T00:00:00Z".into(),
            },
            LoadedSkill {
                name: "three-view-prompt".into(),
                digest: "digest-b".into(),
                at: "2026-12-21T00:00:00Z".into(),
            },
        ],
        ..Default::default()
    };
    assert!(loaded(&state, &[]).is_empty());

    // 本 Run 刚加载过也算（即使磁盘状态还没读到）。
    assert!(loaded(&SessionState::default(), &["prompt-engine"]).len() == 1);

    // 指纹变了（装的是另一版）→ 必须重读。
    let mut stale = state.clone();
    stale.loaded_skills[0].digest = "old-digest".into();
    assert_eq!(loaded(&stale, &[]), vec!["prompt-engine".to_string()]);

    // 旧状态没有指纹 → 不能证明读的是这一版，按缺处理。
    let mut no_digest = state.clone();
    no_digest.loaded_skills[0].digest.clear();
    assert_eq!(loaded(&no_digest, &[]), vec!["prompt-engine".to_string()]);
}

/// 自检闸门没过完就要收尾时，宿主补的那句要给出真实进度与怎么过闸（2026-12-21）。
#[test]
fn 闸门没过完收尾时提示模型先过闸() {
    let nudge = gate_pending_nudge(
        &["构图与空间".to_string(), "画风脊椎".to_string()],
        1,
        3,
    );
    assert!(nudge.contains("1/3"), "{nudge}");
    assert!(nudge.contains("构图与空间") && nudge.contains("画风脊椎"), "{nudge}");
    assert!(nudge.contains("session_state"), "{nudge}");
    assert!(nudge.contains("可见正文"), "{nudge}");
}
