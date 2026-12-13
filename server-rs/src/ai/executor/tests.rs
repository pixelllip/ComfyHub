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
    assert_eq!(sink.seal_reasoning(), "第一轮想");
    assert_eq!(
        sink.seal_reasoning(),
        "",
        "取走之后本轮必须是空的（不许重复归属）"
    );
    sink.push_reasoning("第二轮想");
    assert_eq!(sink.seal_reasoning(), "第二轮想");
    assert_eq!(sink.reasoning, "第一轮想第二轮想", "整条回复的思考照样完整");
    assert!(
        parts_of(&sink)
            .iter()
            .any(|(kind, text, _, _)| kind == "reasoning" && text.contains("第二轮想")),
        "落库的 reasoning 块要在（界面靠它显示思考）"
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
            &make(
                crate::tools::tools::truncate_for_tool(&long, true).0,
                true,
            ),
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

/// 收尾补计划的那句要**把陈旧说出来**：否则界面上的"4/5 完成"看着像最新进度。
#[test]
fn 收尾补计划时说明这份计划已经几跑没更新() {
    let snapshot = 陈旧计划快照();
    let note = plan_tail_note(&snapshot, false, "", 2).expect("有没做完的步骤就要补一句");
    assert!(note.contains("会话状态里的计划："), "{note}");
    assert!(note.contains("已经 2 跑没再更新过"), "{note}");
    assert!(
        note.contains("任务文本还停在「审读并修订 2.5D 纸面画风全身提示词」"),
        "旧任务要原样念出来：{note}"
    );
    assert!(note.trim().ends_with('）'), "仍然是一句括注：{note}");

    // 没跨跑：说法与以前一致，不额外念陈旧。
    let fresh = plan_tail_note(&snapshot, false, "", 0).expect("有没做完的步骤就要补一句");
    assert!(!fresh.contains("没再更新过"), "{fresh}");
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
