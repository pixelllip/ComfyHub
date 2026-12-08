//! 会话上下文窗口（S1b，2026-12-08）。
//!
//! 为什么要有它：在这之前执行器把该会话的**全部消息**发给上游（取历史的 SQL 没有
//! `LIMIT`），`context_window` 只用于展示与下发，没有任何"超了怎么办"的分支 ——
//! 长会话的成本随长度线性增长，而且断代时不会说一句话。
//!
//! 这里把"发多少历史"变成一个**显式预算**：
//!
//! 1. 预算只从模型声明的 `context_window` 来。**没声明就不裁剪** —— 与改造前逐字节一致，
//!    不给未知能力的模型发明限制；
//! 2. 超预算时**按整条消息**丢弃最旧的（不切块、不动工具轮配对），并且保留区间
//!    **不许以 `tool` 轮开头**：上游要求每个 `tool_call` 都有对应的结果，
//!    从中间切开就是一个 400，而错误信息指不到这里；
//! 3. **最后一条用户消息永远留下**（那是这一轮的提问），哪怕它自己就超预算；
//! 4. 省略了多少条由调用方写进系统提示（[`crate::ai::executor`]）—— 不许静默。
//!
//! 估算刻意保守：非 ASCII 按 1 字符 / token，ASCII 按 4 字符 / token，再乘安全系数。
//! 宁可早一点省，也不要估少了被上游拒绝。

use crate::ai::conversations::AiMessageDto;

/// 给输出与工具往返留的默认余量（模型没声明 `max_output_tokens` 时用）。
pub const DEFAULT_OUTPUT_RESERVE: usize = 4_096;
/// 预算只用到可用空间的这个百分比 —— 估算误差的缓冲。
pub const SAFETY_PERCENT: usize = 95;

/// 一段文本的**保守** token 估算。
///
/// 不引 tokenizer：这里只需要一个"宁可高估"的上界。中日韩字符与 emoji 按 1 字符 1 token，
/// ASCII 按 4 字符 1 token（英文单词平均 4~5 字符）。
pub fn estimate_tokens(text: &str) -> usize {
    let mut ascii = 0usize;
    let mut wide = 0usize;
    for ch in text.chars() {
        if ch.is_ascii() {
            ascii += 1;
        } else {
            wide += 1;
        }
    }
    wide + ascii.div_ceil(4)
}

/// 一条消息在请求里大约占多少 token。
///
/// 与 `executor::turns_of_with` 同口径：助手轮只算 `parts` 里的正文与工具负载
/// （`message.text` 是同一段话的终稿副本，算两遍会把预算估成两倍）；用户轮在没有块时
/// 才回落到 `message.text`。每条另加一点角色 / 分隔开销。
pub fn estimate_message(message: &AiMessageDto) -> usize {
    let mut total = 8;
    if message.parts.is_empty() {
        total += estimate_tokens(&message.text);
        return total;
    }
    for part in &message.parts {
        if let Some(text) = part.text.as_deref() {
            total += estimate_tokens(text);
        }
        if let Some(payload) = part.json_payload.as_ref() {
            total += estimate_tokens(&payload.to_string());
        }
    }
    total
}

/// 这次请求能给历史留多少 token。
///
/// `context_window` 缺失或不大于 0 → `None`（不裁剪）。
/// 系统提示与输出预留之后剩下的部分再用 [`SAFETY_PERCENT`] 打折；
/// 如果连一个很小的窗口都装不下，仍然返回 `Some(0)`，由 [`plan`] 保证至少留下
/// 最后一条用户消息（而不是直接丢掉整轮提问）。
pub fn budget_tokens(
    context_window: Option<i64>,
    system_prompt: &str,
    max_output_tokens: Option<i64>,
) -> Option<usize> {
    let window = context_window.filter(|w| *w > 0)? as usize;
    let output = max_output_tokens
        .filter(|n| *n > 0)
        .map(|n| n as usize)
        .unwrap_or(DEFAULT_OUTPUT_RESERVE);
    let available = window
        .saturating_sub(estimate_tokens(system_prompt))
        .saturating_sub(output);
    Some(available.saturating_mul(SAFETY_PERCENT) / 100)
}

/// 一次上下文裁剪的结果。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ContextPlan {
    /// 从第几条消息开始发（前缀 `[..keep_from]` 被省略）。
    pub keep_from: usize,
    /// 省略了几条消息（= 会话总条数 - 实际发送条数）。
    pub omitted_messages: usize,
    /// 实际发送部分的估算 token（含被强制保留的那一条）。
    pub estimated_tokens: usize,
}

impl ContextPlan {
    /// 有没有发生省略。
    pub fn is_trimmed(&self) -> bool {
        self.omitted_messages > 0
    }
}

/// 按预算挑出要发的历史后缀。
///
/// 规则见模块头：整条丢弃、不以 `tool` 开头、最后一条用户消息必留。
pub fn plan(history: &[AiMessageDto], budget: usize) -> ContextPlan {
    if history.is_empty() {
        return ContextPlan {
            keep_from: 0,
            omitted_messages: 0,
            estimated_tokens: 0,
        };
    }

    // 从最新往回累加；最后一条无条件收下（它是当前这一轮的提问 / 占位）。
    let mut keep_from = history.len();
    let mut used = 0usize;
    for index in (0..history.len()).rev() {
        let cost = estimate_message(&history[index]);
        let is_last = index + 1 == history.len();
        if !is_last && used + cost > budget {
            break;
        }
        used += cost;
        keep_from = index;
    }

    // 当前这一轮的提问必须在：把保留区往前推到**最后一条用户消息**（若有）。
    if let Some(last_user) = history.iter().rposition(|m| m.role == "user") {
        keep_from = keep_from.min(last_user);
    }

    // 上游要求 tool 轮紧跟在发起它的助手轮之后；从中间切开就是一个 400。
    //
    // 落点是 `tool` 时**往前退到发起它的助手轮**（连同它的 tool_call 一起留下），
    // 而不是往后跳过工具结果 —— 后者会留下一个没有结果的 `tool_call`，同样 400。
    if keep_from < history.len() && history[keep_from].role == "tool" {
        while keep_from > 0 && history[keep_from].role == "tool" {
            keep_from -= 1;
        }
        // 极端情况：整段历史里只有 tool 轮（脏数据 / 夹具），没有可用的前提 →
        // 只好跳过它们，宁可少发也不发一个必然 400 的请求。
        if history[keep_from].role == "tool" {
            while keep_from < history.len() && history[keep_from].role == "tool" {
                keep_from += 1;
            }
        }
    }

    let estimated_tokens = history[keep_from..]
        .iter()
        .map(estimate_message)
        .sum::<usize>();
    ContextPlan {
        keep_from,
        omitted_messages: keep_from,
        estimated_tokens,
    }
}

/// 系统提示里那段"少给了你什么"的说明（由执行器拼在渲染好的提示词之后）。
///
/// 措辞必须给出**真实数字**，并明确"没出现不等于没发生"—— 否则模型会拿这段空白
/// 当"我们没聊过"，用户看到的就是"它怎么不记得了"。
pub fn omission_note(total_messages: usize, plan: &ContextPlan) -> String {
    if !plan.is_trimmed() {
        return String::new();
    }
    format!(
        "\n\n## 上下文窗口\n\
         这次请求只带上了最近 {} 条消息（这个会话一共有 {total_messages} 条）；\
         更早的 {} 条因为上下文窗口上限没有发送。\
         没出现不代表没发生：需要时先查会话状态（如果这一端有）或请用户重述关键约束，\
         不要假装自己记得那段内容。\n",
        total_messages - plan.omitted_messages,
        plan.omitted_messages,
    )
}

#[cfg(test)]
mod tests;
