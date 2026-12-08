//! 会话状态（S2，2026-12-08）：跨 Run 保留的"这一场对话做到哪了"。
//!
//! 为什么要它：`ToolSession` 是**单 Run、纯内存**的（工具额度、已加载 skill、本轮计数
//! 都在里面），Run 一结束就全丢；消息历史里又只有正文，没有"当前任务 / 计划 / 已确认的
//! 事实"。于是同一个会话里，模型对"我们刚才定了什么、下一步做什么"只能靠（会被窗口裁掉
//! 的）历史去猜。
//!
//! 载体是磁盘：`<storage>\ai\sessions\<conversationId>.json`。与长期记忆同一个口径 ——
//! **文件即真源、可手查、可备份**，不引入只活在进程里的第二份。约束：
//!
//! 1. 写入**超限一律报错，不许静默截断**（截断等于丢掉模型刚记下的计划）；
//! 2. 落盘是"临时文件 + rename"，进程死在中间也不会留下半个 JSON；
//! 3. 注入到系统提示时**标注它属于数据、不是指令**（与长期记忆同一条注入防线）；
//! 4. 会话 id 只用 `[A-Za-z0-9_-]`，拼路径前先校验 —— 它来自 HTTP，不能直接当文件名。

use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

/// 状态文件所在目录（`<storage>\ai\sessions`）。
pub fn dir(ai_dir: &Path) -> PathBuf {
    ai_dir.join("sessions")
}

/// 整篇上限（字符，UTF-16 口径与项目其它上限一致）。
pub const MAX_CHARS: usize = 16_000;
/// 注入系统提示的上限。
pub const PROMPT_CHARS: usize = 3_000;
/// 当前任务一句话。
pub const MAX_TASK_CHARS: usize = 300;
/// 计划最多几步。
pub const MAX_PLAN_STEPS: usize = 20;
/// 一步的描述上限。
pub const MAX_STEP_CHARS: usize = 200;
/// 事实最多几条。
pub const MAX_FACTS: usize = 50;
/// 事实键 / 值上限。
pub const MAX_FACT_KEY_CHARS: usize = 40;
pub const MAX_FACT_VALUE_CHARS: usize = 500;
/// 未决问题最多几条 / 单条上限。
pub const MAX_OPEN_QUESTIONS: usize = 10;
pub const MAX_QUESTION_CHARS: usize = 300;

/// 计划里的一步。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PlanStep {
    pub step: String,
    /// `pending` / `doing` / `done` / `blocked`
    pub status: String,
}

/// 一条已确认的事实（键值对，值里写结论而不是过程）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Fact {
    pub key: String,
    pub value: String,
}

/// 一个会话的状态。
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SessionState {
    /// 结构版本（将来加字段时用来兼容老文件）。
    #[serde(default)]
    pub version: u32,
    /// 最后写入时间（ISO8601，界面显示用）。
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub updated_at: String,
    /// 当前任务（一句话）。
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub task: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub plan: Vec<PlanStep>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub facts: Vec<Fact>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub open_questions: Vec<String>,
}

impl SessionState {
    /// 有没有值得注入 / 展示的内容。
    pub fn is_empty(&self) -> bool {
        self.task.trim().is_empty()
            && self.plan.is_empty()
            && self.facts.is_empty()
            && self.open_questions.is_empty()
    }

    /// 计划完成了几步（界面显示 `3/5` 用）。
    pub fn done_steps(&self) -> usize {
        self.plan.iter().filter(|s| s.status == "done").count()
    }
}

/// 写失败：**稳定码 + 人话**（与 [`crate::ai::memory::MemoryFailure`] 同形）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StateFailure {
    pub code: &'static str,
    pub message: String,
}

impl StateFailure {
    fn new(code: &'static str, message: impl Into<String>) -> Self {
        Self {
            code,
            message: message.into(),
        }
    }
}

/// 会话 id 能不能当文件名（UUID 只含字母数字与 `-`；`_` 留给测试）。
fn safe_conversation_id(conversation_id: &str) -> bool {
    !conversation_id.is_empty()
        && conversation_id.len() <= 80
        && conversation_id
            .chars()
            .all(|ch| ch.is_ascii_alphanumeric() || ch == '-' || ch == '_')
}

/// 某个会话的状态文件路径（id 非法 → 报错，不拼路径）。
pub fn path_for(dir: &Path, conversation_id: &str) -> Result<PathBuf, StateFailure> {
    if !safe_conversation_id(conversation_id) {
        return Err(StateFailure::new(
            "INVALID_CONVERSATION_ID",
            "会话 id 只能包含字母、数字、`-` 与 `_`（这是内部错误，不该由模型触发）",
        ));
    }
    Ok(dir.join(format!("{conversation_id}.json")))
}

/// 读一个会话的状态。
///
/// 文件不存在 = 空状态（不是错误）。文件坏了**不返回错误**（那会让整个 Run 起不来），
/// 但会把原因作为第二个返回值交给调用方 —— 日志里必须留痕，不许假装"它就是空的"。
pub fn read(dir: &Path, conversation_id: &str) -> (SessionState, Option<String>) {
    let path = match path_for(dir, conversation_id) {
        Ok(path) => path,
        Err(failure) => return (SessionState::default(), Some(failure.message)),
    };
    let text = match std::fs::read_to_string(&path) {
        Ok(text) => text,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
            return (SessionState::default(), None)
        }
        Err(error) => {
            return (
                SessionState::default(),
                Some(format!("会话状态文件读不了（{error}）：{}", path.display())),
            )
        }
    };
    match serde_json::from_str::<SessionState>(&text) {
        Ok(state) => (state, None),
        Err(error) => (
            SessionState::default(),
            Some(format!(
                "会话状态文件不是合法 JSON（{error}），本次按空状态处理：{}",
                path.display()
            )),
        ),
    }
}

/// 落盘：先写同目录临时文件再 rename（Windows 上 rename 会替换已存在的文件）。
pub fn save(dir: &Path, conversation_id: &str, state: &SessionState) -> Result<(), StateFailure> {
    let path = path_for(dir, conversation_id)?;
    let mut state = state.clone();
    state.version = 1;
    state.updated_at = crate::infra::iso_time::from_system_time(std::time::SystemTime::now());
    let text = serde_json::to_string_pretty(&state)
        .map_err(|e| StateFailure::new("STATE_WRITE_FAILED", format!("状态序列化失败：{e}")))?;
    let len = text.encode_utf16().count();
    if len > MAX_CHARS {
        return Err(StateFailure::new(
            "STATE_TOO_LARGE",
            format!(
                "会话状态太长（{len} > {MAX_CHARS} 字符）。删掉已经完成的计划步骤或过时的事实，再写一次"
            ),
        ));
    }
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)
            .map_err(|e| StateFailure::new("STATE_WRITE_FAILED", format!("建目录失败：{e}")))?;
    }
    let tmp = path.with_extension("json.tmp");
    std::fs::write(&tmp, format!("{text}\n"))
        .map_err(|e| StateFailure::new("STATE_WRITE_FAILED", format!("写临时文件失败：{e}")))?;
    std::fs::rename(&tmp, &path)
        .map_err(|e| StateFailure::new("STATE_WRITE_FAILED", format!("替换状态文件失败：{e}")))?;
    Ok(())
}

/// 工具参数里的一次更新（字段缺省 = 不动）。
///
/// 合并语义：
/// * `task`（字符串）→ 整段替换；空串 = 清空；
/// * `plan`（数组）→ **整段替换**（计划是有序的，逐条合并会留下顺序问题）；
/// * `facts`（对象）→ 按键 upsert；`removeFacts` 里的键删掉；
/// * `openQuestions`（数组）→ 整段替换。
pub fn apply_update(
    state: &mut SessionState,
    arguments: &serde_json::Value,
) -> Result<(), StateFailure> {
    let Some(object) = arguments.as_object() else {
        return Err(StateFailure::new(
            "INVALID_ARGUMENT",
            "参数必须是 JSON 对象",
        ));
    };
    if let Some(task) = object.get("task") {
        let Some(task) = task.as_str() else {
            return Err(StateFailure::new("INVALID_ARGUMENT", "task 必须是字符串"));
        };
        let task = task.trim();
        if task.encode_utf16().count() > MAX_TASK_CHARS {
            return Err(StateFailure::new(
                "INVALID_ARGUMENT",
                format!("当前任务太长（上限 {MAX_TASK_CHARS} 字），说一句话概括即可"),
            ));
        }
        state.task = task.to_string();
    }

    if let Some(plan) = object.get("plan") {
        let Some(plan) = plan.as_array() else {
            return Err(StateFailure::new("INVALID_ARGUMENT", "plan 必须是数组"));
        };
        if plan.len() > MAX_PLAN_STEPS {
            return Err(StateFailure::new(
                "INVALID_ARGUMENT",
                format!("计划最多 {MAX_PLAN_STEPS} 步，先删掉已经完成或放弃的步骤"),
            ));
        }
        let mut steps = Vec::with_capacity(plan.len());
        for item in plan {
            let step = item
                .get("step")
                .and_then(|v| v.as_str())
                .map(str::trim)
                .unwrap_or_default();
            if step.is_empty() {
                return Err(StateFailure::new(
                    "INVALID_ARGUMENT",
                    "plan 里每一步都要有非空的 step",
                ));
            }
            if step.encode_utf16().count() > MAX_STEP_CHARS {
                return Err(StateFailure::new(
                    "INVALID_ARGUMENT",
                    format!("计划步骤太长（上限 {MAX_STEP_CHARS} 字）：{step}"),
                ));
            }
            let status = item
                .get("status")
                .and_then(|v| v.as_str())
                .unwrap_or("pending")
                .trim()
                .to_ascii_lowercase();
            if !matches!(status.as_str(), "pending" | "doing" | "done" | "blocked") {
                return Err(StateFailure::new(
                    "INVALID_ARGUMENT",
                    format!("计划状态只能是 pending / doing / done / blocked：{status}"),
                ));
            }
            steps.push(PlanStep {
                step: step.to_string(),
                status,
            });
        }
        state.plan = steps;
    }

    if let Some(facts) = object.get("facts") {
        let Some(facts) = facts.as_object() else {
            return Err(StateFailure::new(
                "INVALID_ARGUMENT",
                "facts 必须是对象（键 → 值）",
            ));
        };
        for (key, value) in facts {
            let key = key.trim();
            let Some(value) = value.as_str() else {
                return Err(StateFailure::new(
                    "INVALID_ARGUMENT",
                    format!("facts.{key} 的值必须是字符串"),
                ));
            };
            if key.is_empty() || key.encode_utf16().count() > MAX_FACT_KEY_CHARS {
                return Err(StateFailure::new(
                    "INVALID_ARGUMENT",
                    format!("事实的键为空或太长（上限 {MAX_FACT_KEY_CHARS} 字）：{key}"),
                ));
            }
            let value = value.trim();
            if value.encode_utf16().count() > MAX_FACT_VALUE_CHARS {
                return Err(StateFailure::new(
                    "INVALID_ARGUMENT",
                    format!("事实 {key} 太长（上限 {MAX_FACT_VALUE_CHARS} 字）"),
                ));
            }
            if let Some(existing) = state.facts.iter_mut().find(|fact| fact.key == key) {
                existing.value = value.to_string();
            } else {
                if state.facts.len() >= MAX_FACTS {
                    return Err(StateFailure::new(
                        "STATE_FACTS_FULL",
                        format!("会话事实已有 {MAX_FACTS} 条（上限）。先 removeFacts 删掉过时的"),
                    ));
                }
                state.facts.push(Fact {
                    key: key.to_string(),
                    value: value.to_string(),
                });
            }
        }
    }

    if let Some(remove) = object.get("removeFacts") {
        let Some(remove) = remove.as_array() else {
            return Err(StateFailure::new(
                "INVALID_ARGUMENT",
                "removeFacts 必须是数组",
            ));
        };
        let mut keys: Vec<&str> = Vec::with_capacity(remove.len());
        for value in remove {
            let Some(key) = value.as_str() else {
                return Err(StateFailure::new(
                    "INVALID_ARGUMENT",
                    "removeFacts 的每一项必须是事实的 key（字符串）",
                ));
            };
            keys.push(key);
        }
        state
            .facts
            .retain(|fact| !keys.contains(&fact.key.as_str()));
    }

    if let Some(questions) = object.get("openQuestions") {
        let Some(questions) = questions.as_array() else {
            return Err(StateFailure::new(
                "INVALID_ARGUMENT",
                "openQuestions 必须是数组",
            ));
        };
        if questions.len() > MAX_OPEN_QUESTIONS {
            return Err(StateFailure::new(
                "INVALID_ARGUMENT",
                format!("未决问题最多 {MAX_OPEN_QUESTIONS} 条"),
            ));
        }
        let mut out = Vec::with_capacity(questions.len());
        for question in questions {
            let Some(text) = question.as_str() else {
                return Err(StateFailure::new(
                    "INVALID_ARGUMENT",
                    "openQuestions 的每一项必须是字符串",
                ));
            };
            let text = text.trim();
            if text.encode_utf16().count() > MAX_QUESTION_CHARS {
                return Err(StateFailure::new(
                    "INVALID_ARGUMENT",
                    format!("未决问题太长（上限 {MAX_QUESTION_CHARS} 字）"),
                ));
            }
            if !text.is_empty() {
                out.push(text.to_string());
            }
        }
        state.open_questions = out;
    }

    Ok(())
}

/// 给系统提示用的那一段（空状态 → 空串，整段不出现）。
///
/// 顺序固定：任务 → 计划 → 事实 → 未决问题。超过 [`PROMPT_CHARS`] 时**从尾部省略**
/// 并写明省略了什么 —— 计划的前几步比后面的事实更常用，所以先保任务与计划。
pub fn prompt(state: &SessionState) -> String {
    if state.is_empty() {
        return String::new();
    }
    let mut out = String::new();
    if !state.task.trim().is_empty() {
        out.push_str("当前任务：");
        out.push_str(state.task.trim());
        out.push('\n');
    }
    if !state.plan.is_empty() {
        out.push_str(&format!(
            "计划（{}/{} 完成）：\n",
            state.done_steps(),
            state.plan.len()
        ));
        for (index, step) in state.plan.iter().enumerate() {
            out.push_str(&format!(
                "{}. [{}] {}\n",
                index + 1,
                status_marker(&step.status),
                step.step
            ));
        }
    }
    if !state.facts.is_empty() {
        out.push_str("已确认的事实：\n");
        for fact in &state.facts {
            out.push_str(&format!("- {}：{}\n", fact.key, fact.value));
        }
    }
    if !state.open_questions.is_empty() {
        out.push_str("未决问题：\n");
        for question in &state.open_questions {
            out.push_str(&format!("- {question}\n"));
        }
    }
    trim_to_prompt(out.trim_end())
}

fn status_marker(status: &str) -> &'static str {
    match status {
        "done" => "已完成",
        "doing" => "进行中",
        "blocked" => "被卡住",
        _ => "待办",
    }
}

/// 按 UTF-16 码元截断，并在末尾说明"后面还有内容没放进来"。
fn trim_to_prompt(text: &str) -> String {
    if text.encode_utf16().count() <= PROMPT_CHARS {
        return format!("{text}\n");
    }
    let note = "\n…（会话状态太长，后面还有内容没放进来；完整内容用 session_state 读）";
    let reserved = note.encode_utf16().count();
    let mut used = 0usize;
    let mut end = text.len();
    for (index, ch) in text.char_indices() {
        let width = ch.len_utf16();
        if used + width > PROMPT_CHARS.saturating_sub(reserved) {
            end = index;
            break;
        }
        used += width;
    }
    format!("{}{note}\n", &text[..end])
}

/// 工具读数 / 写回后给模型看的那份正文（比注入版更完整，含"读"这个入口）。
pub fn render_for_tool(state: &SessionState) -> String {
    if state.is_empty() {
        return "这个会话还没有状态（任务 / 计划 / 事实都是空的）。开工前可以先用 session_state 写一条当前任务。"
            .to_string();
    }
    let mut out = String::new();
    if !state.task.trim().is_empty() {
        out.push_str(&format!("当前任务：{}\n", state.task.trim()));
    }
    if !state.plan.is_empty() {
        out.push_str(&format!(
            "计划（{}/{} 完成）：\n",
            state.done_steps(),
            state.plan.len()
        ));
        for (index, step) in state.plan.iter().enumerate() {
            out.push_str(&format!(
                "{}. [{}] {}\n",
                index + 1,
                status_marker(&step.status),
                step.step
            ));
        }
    }
    if !state.facts.is_empty() {
        out.push_str("已确认的事实：\n");
        for fact in &state.facts {
            out.push_str(&format!("- {}：{}\n", fact.key, fact.value));
        }
    }
    if !state.open_questions.is_empty() {
        out.push_str("未决问题：\n");
        for question in &state.open_questions {
            out.push_str(&format!("- {question}\n"));
        }
    }
    out.trim_end().to_string()
}

#[cfg(test)]
mod tests;
