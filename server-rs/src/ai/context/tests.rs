//! `context` 的单元测试（主体代码在 [`context`](super) —— 与主体分离）。

use super::*;
use crate::ai::conversations::AiMessagePartDto;

fn message(seq: i64, role: &str, text: &str) -> AiMessageDto {
    AiMessageDto {
        id: format!("m{seq}"),
        conversation_id: "c".into(),
        seq,
        role: role.into(),
        status: "complete".into(),
        text: text.into(),
        provider_id: None,
        model_id: None,
        provider_response_id: None,
        usage: None,
        stats: None,
        failure: None,
        parts: vec![AiMessagePartDto {
            r#type: "text".into(),
            text: Some(text.into()),
            attachment_id: None,
            tool_call_id: None,
            json_payload: None,
        }],
        parts_total: None,
        created_at: None,
        updated_at: None,
    }
}

fn tool_message(seq: i64, text: &str) -> AiMessageDto {
    message(seq, "tool", text)
}

/// 一条带"工具调用 + 大结果"的助手消息（形状与 `Sink::push_tool_result` 落库的一致）。
fn assistant_with_tool_result(seq: i64, name: &str, result: &str) -> AiMessageDto {
    let mut m = message(seq, "assistant", "");
    m.parts = vec![
        AiMessagePartDto {
            r#type: "tool_call".into(),
            text: Some(String::new()),
            attachment_id: None,
            tool_call_id: Some("call-1".into()),
            json_payload: Some(serde_json::json!({ "name": name, "arguments": "{}" })),
        },
        AiMessagePartDto {
            r#type: "tool_result".into(),
            text: Some(result.into()),
            attachment_id: None,
            tool_call_id: Some("call-1".into()),
            // ② 之后这里的 `replayText` 是同一份正文的副本，**不许**参与估算。
            json_payload: Some(serde_json::json!({
                "name": name,
                "ok": true,
                "replayText": result,
            })),
        },
    ];
    m
}

/// 估算按**收起之后**的长度算：大工具结果不该把长会话估成十几倍大（多裁 = AI 忘事）。
#[test]
fn 大工具结果按收起后的长度估算() {
    let big = "规".repeat(crate::ai::tool_collapse::CHARS * 3);
    let message = assistant_with_tool_result(1, "read_file", &big);
    let estimated = estimate_message(&message);
    assert!(
        estimated < crate::ai::tool_collapse::CHARS * 2,
        "估算必须按收起后的那一份（约 1200 + 说明），不能按原文 {} 字符：{estimated}",
        big.chars().count()
    );
    assert!(
        estimated > crate::ai::tool_collapse::HEAD,
        "也不能小到把开头那一段忘了算：{estimated}"
    );

    // 2026-12-21：`load_skill` 正文是会话级 sticky（不再被收起），估算也要按全文。
    let skill = assistant_with_tool_result(3, "load_skill", &big);
    assert!(
        estimate_message(&skill) > big.chars().count(),
        "已加载的 Skill 正文不再收起，估算就必须按全文"
    );

    // 豁免的工具（用户的话）仍然按全文算 —— 它真的会整段发出去。
    let answer = assistant_with_tool_result(2, "ask_user_question", &big);
    assert!(
        estimate_message(&answer) > big.chars().count(),
        "提问的作答不会被收起，估算就得按全文"
    );
}

/// 非 ASCII 按 1 字符 / token，ASCII 按 4 字符 / token（保守上界）。
#[test]
fn 估算对中文与英文都是保守上界() {
    assert_eq!(estimate_tokens(""), 0);
    assert_eq!(estimate_tokens("abcd"), 1);
    assert_eq!(estimate_tokens("abcde"), 2, "向上取整");
    assert_eq!(estimate_tokens("中"), 1);
    assert_eq!(estimate_tokens("中文四个字"), 5);
    assert_eq!(
        estimate_tokens("hello 世界"),
        4,
        "6 个 ASCII 字符按 2 个 token + 2 个汉字"
    );
}

/// 没声明 context_window（或声明成 0 / 负数）时**按默认下限算**，不再"全量发送"。
///
/// 2026-12-14 之前这里返回 `None`（= 不裁剪），前提是"模型会声明自己的窗口"——
/// 而真库里 40 个自定义网关模型**一个都没声明**，于是裁剪从来没发生过：
/// 4 条消息的会话一跑发了 11 次请求、合计 87 万输入 token，单次约 8 万。
///
/// 判据：三种"没声明"的写法必须得到**同一个**预算，而且该预算小于"全量"。
#[test]
fn 没有上下文窗口就按默认下限算() {
    let system = "系统提示";
    let fallback = budget_tokens(None, system, &[], None).expect("默认下限下必须给出预算");
    assert_eq!(budget_tokens(Some(0), system, &[], None), Some(fallback));
    assert_eq!(budget_tokens(Some(-1), system, &[], None), Some(fallback));
    assert_eq!(
        fallback,
        budget_tokens(Some(DEFAULT_CONTEXT_WINDOW), system, &[], None).unwrap(),
        "默认下限算出来的就是『窗口 = 128000』那一份"
    );
    assert!(
        fallback < DEFAULT_CONTEXT_WINDOW as usize,
        "预算必须小于窗口本身（还要扣系统提示与输出预留）"
    );
}

/// 预算 = 窗口 − 系统提示 − 输出预留，再打 95 折。
#[test]
fn 预算扣掉系统提示与输出预留() {
    let system = "系统提示".repeat(100); // 400 个非 ASCII 字符
    let budget = budget_tokens(Some(10_000), &system, &[], Some(2_000)).unwrap();
    let expected = (10_000 - 400 - 2_000) * SAFETY_PERCENT / 100;
    assert_eq!(budget, expected);

    // 没声明输出上限时用默认预留，而不是 0。
    let with_default = budget_tokens(Some(10_000), "", &[], None).unwrap();
    assert_eq!(
        with_default,
        (10_000 - DEFAULT_OUTPUT_RESERVE) * SAFETY_PERCENT / 100
    );
}

/// `tools[]` 的 JSON Schema 也占窗口：不能只扣系统提示文本。
#[test]
fn 预算也扣工具定义的_schema() {
    let tool = crate::provider::protocol::ToolSpec {
        name: "load_tool_group".into(),
        description: "按需展开一组工具".into(),
        parameters: serde_json::json!({
            "type": "object",
            "properties": {
                "group": { "type": "string", "enum": ["image", "web", "files", "mcp"] }
            }
        }),
    };
    let tools = vec![tool];
    let with_tools = budget_tokens(Some(10_000), "系统提示", &tools, Some(1_000)).unwrap();
    let without = budget_tokens(Some(10_000), "系统提示", &[], Some(1_000)).unwrap();
    let cost = estimate_tools_tokens(&tools);
    assert!(cost > 0);
    assert!(with_tools < without, "带工具 schema 的预算必须更小");
    let expected = (10_000 - estimate_tokens("系统提示") - cost - 1_000) * SAFETY_PERCENT / 100;
    assert_eq!(with_tools, expected);
}

/// 预算够用时一条都不丢。
#[test]
fn 预算够用就整段保留() {
    let history = vec![
        message(1, "user", "第一问"),
        message(2, "assistant", "第一答"),
        message(3, "user", "第二问"),
    ];
    let plan = plan(&history, 10_000);
    assert_eq!(plan.keep_from, 0);
    assert_eq!(plan.omitted_messages, 0);
    assert!(!plan.is_trimmed());
    assert!(plan.estimated_tokens > 0);
    assert_eq!(omission_note(3, &plan), "");
}

/// 超预算时丢**最旧的整条**，并如实报省略条数。
#[test]
fn 超预算丢最旧的整条并如实报数() {
    let history = vec![
        message(1, "user", &"很旧的问题".repeat(50)),
        message(2, "assistant", &"很旧回答".repeat(50)),
        message(3, "user", "新问题"),
        message(4, "assistant", "新回答"),
    ];
    let plan = plan(&history, 20);
    assert_eq!(plan.keep_from, 2, "保留最后两条");
    assert_eq!(plan.omitted_messages, 2);
    let note = omission_note(4, &plan);
    assert!(note.contains("最近 2 条消息"), "{note}");
    assert!(note.contains("一共有 4 条"), "{note}");
    assert!(note.contains("更早的 2 条"), "{note}");
    assert!(
        note.contains("没出现不代表没发生"),
        "必须明确告诉模型：没看到 ≠ 不存在（{note}）"
    );
    assert!(
        note.contains("read_history"),
        "要告诉模型怎么把早期原文取回来：{note}"
    );
}

/// 当前这一轮的提问必留 —— 哪怕预算连它自己都装不下。
#[test]
fn 最后一条用户消息永远留下() {
    let history = vec![
        message(1, "user", "旧问题"),
        message(2, "assistant", "旧回答"),
        message(3, "user", "这一轮的提问"),
        message(4, "assistant", "占位"),
    ];
    let plan = plan(&history, 0);
    assert_eq!(plan.keep_from, 2, "从最后一条用户消息起，旧的都丢");
    assert_eq!(plan.omitted_messages, 2);
}

/// 落点是 `tool` 轮时，连同发起它的助手轮一起留下（否则上游 400）。
///
/// 这里刻意用"没有用户消息"的极端形状（脏数据 / 夹具才可能）：有用户消息时
/// "最后一条用户消息必留"会把它后面的工具轮整段留下，落点根本不会掉进工具块中间。
#[test]
fn 不从工具轮中间切开() {
    let mut call = message(2, "assistant", "");
    call.parts = vec![AiMessagePartDto {
        r#type: "tool_call".into(),
        text: None,
        attachment_id: None,
        tool_call_id: Some("call_1".into()),
        json_payload: Some(serde_json::json!({"name": "read_file", "arguments": "{}"})),
    }];
    let history = vec![
        call,
        tool_message(3, &"工具结果".repeat(30)),
        tool_message(4, &"第二个结果".repeat(30)),
    ];
    // 预算只够最后一条 tool：必须往前退到 assistant 那一轮（连同它的 tool_call）。
    let plan = plan(&history, 0);
    assert_eq!(plan.keep_from, 0, "退到发起工具的那条助手轮");
    assert_eq!(history[plan.keep_from].role, "assistant");
    assert_eq!(plan.omitted_messages, 0, "没有可丢的（本来就只有这一组）");
}
