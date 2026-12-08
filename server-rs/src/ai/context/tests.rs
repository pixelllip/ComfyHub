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

/// 没声明 context_window 就不裁剪（与改造前一致）。
#[test]
fn 没有上下文窗口就不裁剪() {
    assert_eq!(budget_tokens(None, "系统提示", None), None);
    assert_eq!(budget_tokens(Some(0), "系统提示", None), None);
    assert_eq!(budget_tokens(Some(-1), "系统提示", None), None);
}

/// 预算 = 窗口 − 系统提示 − 输出预留，再打 95 折。
#[test]
fn 预算扣掉系统提示与输出预留() {
    let system = "系统提示".repeat(100); // 400 个非 ASCII 字符
    let budget = budget_tokens(Some(10_000), &system, Some(2_000)).unwrap();
    let expected = (10_000 - 400 - 2_000) * SAFETY_PERCENT / 100;
    assert_eq!(budget, expected);

    // 没声明输出上限时用默认预留，而不是 0。
    let with_default = budget_tokens(Some(10_000), "", None).unwrap();
    assert_eq!(
        with_default,
        (10_000 - DEFAULT_OUTPUT_RESERVE) * SAFETY_PERCENT / 100
    );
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
