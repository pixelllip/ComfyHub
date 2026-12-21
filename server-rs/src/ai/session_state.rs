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

use std::collections::BTreeMap;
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
/// 这个会话里加载过的 Skill 最多记几条（满了挤掉最旧的一条，并如实说明）。
pub const MAX_LOADED_SKILLS: usize = 24;
/// 自检闸门最多几条（Skill 声明的 + 模型自己补的，一起算）。
pub const MAX_GATES: usize = 12;
/// 一条闸门的名字上限。
pub const MAX_GATE_LABEL_CHARS: usize = 60;
/// 勾"已通过"时那句话的上限，以及**下限**（低于下限等于没写证据，直接拒）。
pub const MAX_GATE_EVIDENCE_CHARS: usize = 300;
pub const MIN_GATE_EVIDENCE_CHARS: usize = 8;

/// 计划里的一步。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PlanStep {
    pub step: String,
    /// `pending` / `doing` / `done` / `blocked`
    pub status: String,
}

/// 一条已确认的事实（键值对，值里写结论而不是过程）。
///
/// `source` / `at` 是**来源与时间**：同一条事实可能是模型写的，也可能是 Run 收尾
/// 自动沉淀的；不标来源时，界面上与提示词里分不出"模型确认过的结论"和"系统
/// 顺手记下的指针"（2026-11-28 长期记忆那次"把臆想当实测"就是缺了这一层）。
/// 旧文件没有这两个键 —— 缺省即空串，不报错。
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Fact {
    pub key: String,
    pub value: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub source: String,
    /// ISO8601（UTC）；`YYYY-MM-DD` 那一段用于提示词与界面上的日期。
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub at: String,
}

/// 这个会话里加载过的一份 Skill：名称 + 正文指纹 + 最近一次加载时间。
///
/// 为什么要它：`load_skill` 每一轮都要按"这一轮加载过没有"去重，Run 结束这个记录
/// 就没了；下一个 Run 的模型不知道自己（或上一个 Run）已经读过哪份正文，只能重复
/// `load_skill` 或凭印象写。`digest` 与 Run 的 `skill_snapshot`、快照卡同一个口径
/// （文件原文 sha256 前 16 位）—— 它能回答"这个会话用的是哪一版 skill"。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LoadedSkill {
    pub name: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub digest: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub at: String,
}

/// 一条**必须过完才能提交**的自检闸门。
///
/// 为什么它不是 `plan` 的一步：计划的 `done` 是模型自己说"这步做完了"，
/// 而闸门要回答"**怎么**过的"——没有一句证据就不许标 passed，而且它在
/// `comfy_submit` 入口被真的检查（见 `tools.rs` 的 `submit_gate`）。
/// 名字由 Skill 的 frontmatter `audit-gates` 登记（`load_skill` 顺手写），
/// 模型只负责逐条勾选并留证据。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Gate {
    /// 闸门名（唯一键；与 Skill 里声明的那一串逐字对应）。
    pub label: String,
    /// `pending` / `passed`
    pub status: String,
    /// 过闸时写的证据（`passed` 必填，否则不认）。
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub evidence: String,
    /// 谁登记的：`skill:prompt-engine` / `model`（界面上分得清来源）。
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub source: String,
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
    /// 这个会话里加载过的 Skill（`load_skill` 成功时顺手记，保留 digest）。
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub loaded_skills: Vec<LoadedSkill>,
    /// 本会话累计计数（`runs` / `toolCalls`）。只做**信息**用：给模型一个
    /// "这场对话已经试过多少轮"的判断；它不参与任何额度判定（额度是单 Run 的）。
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub counters: BTreeMap<String, u64>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub open_questions: Vec<String>,
    /// 必须过完才能提交的自检闸门（`load_skill` 按 Skill 声明登记）。
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub gates: Vec<Gate>,
}

impl SessionState {
    /// 有没有值得注入 / 展示的内容。
    ///
    /// `counters` **不算内容**：它刻意不进提示词（每跑都变，会废掉前缀缓存），
    /// 只给界面看。把它算进来会出现"状态非空、正文却是空串"的自相矛盾。
    pub fn is_empty(&self) -> bool {
        self.task.trim().is_empty()
            && self.plan.is_empty()
            && self.facts.is_empty()
            && self.loaded_skills.is_empty()
            && self.open_questions.is_empty()
            && self.gates.is_empty()
    }

    /// 还没有任务与计划：该给"开工引导"。
    ///
    /// 判据刻意**只看语义字段**（task / plan），不看 `loadedSkills` / `counters` 这类
    /// 自动字段。2026-12-08 的现场：`load_skill` 在第一跑就写了 `loadedSkills`，
    /// 于是从第二跑起 `is_empty()` 为假，模型再也看不到"开工前先写任务与计划"。
    pub fn needs_kickoff(&self) -> bool {
        self.task.trim().is_empty() && self.plan.is_empty()
    }

    /// 计划完成了几步（界面显示 `3/5` 用）。
    pub fn done_steps(&self) -> usize {
        self.plan.iter().filter(|s| s.status == "done").count()
    }

    /// 还没过的闸门（按登记顺序）。
    pub fn pending_gates(&self) -> impl Iterator<Item = &Gate> {
        self.gates.iter().filter(|g| g.status != "passed")
    }

    /// 已过几条（界面与提示词共用）。
    pub fn passed_gates(&self) -> usize {
        self.gates.iter().filter(|g| g.status == "passed").count()
    }
}

/// 写失败：**稳定码 + 人话**（与 [`crate::ai::memory::MemoryFailure`] 同形）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StateFailure {
    pub code: &'static str,
    pub message: String,
}

impl StateFailure {
    pub fn new(code: &'static str, message: impl Into<String>) -> Self {
        Self {
            code,
            message: message.into(),
        }
    }
}

/// 登记一批自检闸门（`load_skill` 按 Skill 的 `audit-gates` 调用）。
///
/// 幂等：同名的不重复加，也**不重置已有的 passed** —— 重新加载同一份 Skill
/// 不该把已经勾过的闸门打回待办。返回 `Some(说明)` 表示有条数上限挡下了几条，
/// 这句要原样交给模型（"记着的东西悄悄少了"是排查不出来的那类问题）。
pub fn register_gates(
    state: &mut SessionState,
    labels: &[String],
    source: &str,
) -> Option<String> {
    let mut added: Vec<String> = Vec::new();
    let mut dropped: Vec<String> = Vec::new();
    for label in labels {
        let label = label.trim();
        if label.is_empty() {
            continue;
        }
        if state.gates.iter().any(|g| g.label == label) {
            continue;
        }
        if state.gates.len() >= MAX_GATES {
            dropped.push(label.to_string());
            continue;
        }
        state.gates.push(Gate {
            label: label.to_string(),
            status: "pending".to_string(),
            evidence: String::new(),
            source: source.to_string(),
        });
        added.push(label.to_string());
    }
    let mut parts: Vec<String> = Vec::new();
    if !added.is_empty() {
        parts.push(format!(
            "已登记自检闸门：{}（没过完 comfy_submit 会被拒，计划也不能全部标 done；\
             过一条就调 session_state(gates=[…]) 标 passed，并写一句 evidence）",
            added.join("、")
        ));
    }
    if !dropped.is_empty() {
        parts.push(format!(
            "自检闸门已达上限 {MAX_GATES} 条，这几条没登记：{}",
            dropped.join("、")
        ));
    }
    if parts.is_empty() {
        None
    } else {
        Some(parts.join("\n"))
    }
}

/// 本会话还没过的闸门名（`comfy_submit` 入口用）。
///
/// 读不到状态就当没有闸门：这个检查是**保护**不是权限，磁盘读失败不该把用户
/// 挡在提交之外（`Loaded::Unreadable` 已经会在别处如实报警）。
pub fn pending_gate_labels(dir: &Path, conversation_id: &str) -> Vec<String> {
    match load(dir, conversation_id) {
        Loaded::Ok(state) | Loaded::Missing(state) => {
            state.pending_gates().map(|g| g.label.clone()).collect()
        }
        Loaded::Unreadable(_) => Vec::new(),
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

/// 一次读取的结果。**"文件不存在"与"文件读不了"必须分开**：
///
/// 前者是真的空状态（新会话），可以照常写；后者说明磁盘上**有一份读不出来的状态**，
/// 拿空状态去写就是把它整份清掉（2026-12-11 审计 P1：一次瞬时 I/O 错误或半个坏文件，
/// 就能让 task / plan / facts 全部消失，而界面上只看到"还没开始记录"）。
#[derive(Debug, Clone)]
pub enum Loaded {
    /// 文件不存在：新会话，状态就是空的。
    Missing(SessionState),
    /// 读到了。
    Ok(SessionState),
    /// 文件在、但读不了（权限 / I/O / JSON 坏）：**不许当成空状态保存**。
    Unreadable(String),
}

impl Loaded {
    /// 这次能不能**安全地写**：只有"不存在"与"读到了"可以。
    pub fn writable(&self) -> bool {
        !matches!(self, Loaded::Unreadable(_))
    }

    /// 读到的快照（读不了时给空的一份，**只供展示**，不许拿去保存）。
    pub fn snapshot(&self) -> &SessionState {
        match self {
            Loaded::Missing(state) | Loaded::Ok(state) => state,
            Loaded::Unreadable(_) => empty_state(),
        }
    }

    /// 交给日志 / 界面的警告（读到了、或不存在 → `None`）。
    pub fn warning(&self) -> Option<&str> {
        match self {
            Loaded::Unreadable(message) => Some(message),
            _ => None,
        }
    }
}

fn empty_state() -> &'static SessionState {
    static EMPTY: std::sync::OnceLock<SessionState> = std::sync::OnceLock::new();
    EMPTY.get_or_init(SessionState::default)
}

/// 按会话**串行**的读改写锁（2026-12-11 审计 P1）。
///
/// 以前每次 `session_state` 工具写、每个 Run 收尾的计数与沉淀都是"读整篇 → 改一处 →
/// 整篇写"，彼此不协调。不同会话的 Run 可以并发、移动排队提交也会跟桌面执行重叠 ——
/// 两边各读到旧快照再各写一遍，后写的就把先写的**整份覆盖**（模型刚写的 task / plan
/// 被计数保存吞掉，磁盘上一点痕迹都没有）。
///
/// 为什么是 `std::sync::Mutex` 而不是 `tokio::sync::Mutex`：Run 收尾（`runs::finish`）
/// 是**在运行时线程里同步调用**的，那边 `blocking_lock()` 会 panic。异步工具层用
/// [`mutate`]：先 `try_lock`，拿不到就让出线程；最后一步才短暂阻塞取锁。
/// 两侧争的是同一把锁，所以"读 → 改 → 写"之间不会被对方插进来。
///
/// 锁按**状态文件路径**分（同一个 storage 下同名会话才是同一份文件）。桌面只有这一个
/// 后端进程改这些文件，所以进程内的每会话互斥就够了；跨进程并发写不在本模块的契约里。
pub fn lock_for(
    dir: &Path,
    conversation_id: &str,
) -> Result<std::sync::Arc<std::sync::Mutex<()>>, StateFailure> {
    use std::sync::{Arc, Mutex, OnceLock};
    static LOCKS: OnceLock<Mutex<std::collections::HashMap<PathBuf, Arc<Mutex<()>>>>> =
        OnceLock::new();
    let path = path_for(dir, conversation_id)?;
    let map = LOCKS.get_or_init(|| Mutex::new(std::collections::HashMap::new()));
    let mut guard = map.lock().unwrap_or_else(|e| e.into_inner());
    Ok(guard.entry(path).or_default().clone())
}

/// 读一个会话的状态（带分类，见 [`Loaded`]）。
pub fn load(dir: &Path, conversation_id: &str) -> Loaded {
    let path = match path_for(dir, conversation_id) {
        Ok(path) => path,
        Err(failure) => return Loaded::Unreadable(failure.message),
    };
    let text = match std::fs::read_to_string(&path) {
        Ok(text) => text,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
            return Loaded::Missing(SessionState::default())
        }
        Err(error) => {
            return Loaded::Unreadable(format!(
                "会话状态文件读不了（{error}）：{}",
                path.display()
            ))
        }
    };
    match serde_json::from_str::<SessionState>(&text) {
        Ok(state) => Loaded::Ok(state),
        // 坏文件同理：它已经不能代表当前状态，**不按空状态写回**。
        Err(error) => Loaded::Unreadable(format!(
            "会话状态文件不是合法 JSON（{error}）：{}",
            path.display()
        )),
    }
}

/// 读一个会话的状态（兼容旧签名：一律返回快照 + 警告）。
///
/// ⚠ **要写回时别用它**：它把"读不了"也回成空状态，正是 P1 那条丢账的来源。
/// 需要读改写的地方一律走 [`load`] / [`mutate`]。
pub fn read(dir: &Path, conversation_id: &str) -> (SessionState, Option<String>) {
    let loaded = load(dir, conversation_id);
    let warning = loaded.warning().map(str::to_string);
    (loaded.snapshot().clone(), warning)
}

/// 读改写一次（**在会话锁里**）：`f` 拿到磁盘上的当前状态并就地修改，成功后整篇落盘。
///
/// 四条纪律：
/// 1. 从**磁盘**读，不从内存快照读（本 Run 里别处可能刚写过）；
/// 2. 读不了就**不写**，返回 `READ_FAILED` 并说明"这次没有覆盖它"；
/// 3. `touch_time=false` 时保留原 `updated_at`（计数这类不是内容）；
/// 4. `f` 返回错误 → 整篇不落盘（半途失败不留半份，与 R4 同一条）。
pub async fn mutate<T>(
    dir: &Path,
    conversation_id: &str,
    touch_time: bool,
    f: impl FnOnce(&mut SessionState) -> Result<T, StateFailure>,
) -> Result<(T, SessionState), StateFailure> {
    let lock = lock_for(dir, conversation_id)?;
    loop {
        if let Ok(_guard) = lock.try_lock() {
            return mutate_locked(dir, conversation_id, touch_time, f);
        }
        tokio::task::yield_now().await;
        tokio::time::sleep(std::time::Duration::from_millis(1)).await;
    }
}

/// [`mutate`] 的本体（**调用方已经持有会话锁**）。
///
/// 收尾的自动记账要"内容 + 计数一次锁读完再写"（见 `runs::finish`），
/// 所以这几步拆出来给同时需要两段的调用方复用 —— 公共路径仍然只有 `mutate` 一个入口。
pub fn mutate_locked<T>(
    dir: &Path,
    conversation_id: &str,
    touch_time: bool,
    f: impl FnOnce(&mut SessionState) -> Result<T, StateFailure>,
) -> Result<(T, SessionState), StateFailure> {
    let mut state = match load(dir, conversation_id) {
        Loaded::Missing(state) | Loaded::Ok(state) => state,
        Loaded::Unreadable(message) => {
            return Err(StateFailure::new(
                "STATE_READ_FAILED",
                format!(
                    "{message}\n\n这份状态这次**没有被覆盖**（读不了就不写，免得把原有内容清空）。\
                     先让用户检查这个文件（或先在界面里刷新确认），再重试；不要用空状态整篇覆盖它。"
                ),
            ))
        }
    };
    let value = f(&mut state)?;
    save_inner(dir, conversation_id, &state, touch_time)?;
    // 落盘后那份状态的**落盘形态**（`updated_at` 已按 `touch_time` 定好）：
    // 调用方回给模型 / 展示的就是磁盘上的这一份，别再单独读一次。
    let mut saved = state;
    saved.version = 1;
    if touch_time || saved.updated_at.is_empty() {
        saved.updated_at = now_iso();
    }
    Ok((value, saved))
}

/// Run 收尾的自动记账：**一次**读改写写完产物指针与计数。
///
/// 为什么不是"异步锁 + block_on"：Run 的收尾（`runs::finish` → `finish_run`）是在
/// Tokio 运行时线程里、同步调用的，`blocking_lock()` 在那里会直接 panic（实测）。
/// 而收尾这一侧本来就在运行时线程上 —— 改成纯同步的每会话互斥：
/// - 工具层（异步）用 [`mutate`]：先 `try_lock`，拿不到就让出线程；最后一步才短暂阻塞取锁；
/// - 收尾 / 测试（同步）用 [`record_finish`]：直接同步取锁。
///
/// 两侧争的是**同一把**每会话锁，所以"读 → 改 → 写"之间不会被对方插进来。
pub fn record_finish<T>(
    dir: &Path,
    conversation_id: &str,
    touch_time: bool,
    f: impl FnOnce(&mut SessionState) -> Result<T, StateFailure>,
) -> Result<(T, SessionState), StateFailure> {
    let lock = lock_for(dir, conversation_id)?;
    let _guard = lock
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    mutate_locked(dir, conversation_id, touch_time, f)
}

/// 落盘：先写同目录临时文件再 rename（Windows 上 rename 会替换已存在的文件）。
pub fn save(dir: &Path, conversation_id: &str, state: &SessionState) -> Result<(), StateFailure> {
    save_inner(dir, conversation_id, state, true)
}

/// 落盘但**保留原来的 `updated_at`**：给"只改计数"这类自动记账用。
///
/// 每次 `save` 都顶新时间会让界面上的"更新于"撒谎（两小时前的计划显示成刚刚），
/// 于是"这份状态是不是过时了"这个判断彻底失效。计数不是内容，不该改内容时间。
pub fn save_keeping_time(
    dir: &Path,
    conversation_id: &str,
    state: &SessionState,
) -> Result<(), StateFailure> {
    save_inner(dir, conversation_id, state, false)
}

fn save_inner(
    dir: &Path,
    conversation_id: &str,
    state: &SessionState,
    touch_time: bool,
) -> Result<(), StateFailure> {
    let path = path_for(dir, conversation_id)?;
    let mut state = state.clone();
    state.version = 1;
    if touch_time || state.updated_at.is_empty() {
        state.updated_at = now_iso();
    }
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
    let tmp = temp_path_for(&path);
    std::fs::write(&tmp, format!("{text}\n"))
        .map_err(|e| StateFailure::new("STATE_WRITE_FAILED", format!("写临时文件失败：{e}")))?;
    std::fs::rename(&tmp, &path).map_err(|e| {
        // rename 失败别把临时文件留在目录里（下一次写入会被它误导成"有个残留"）。
        let _ = std::fs::remove_file(&tmp);
        StateFailure::new("STATE_WRITE_FAILED", format!("替换状态文件失败：{e}"))
    })?;
    Ok(())
}

/// 临时文件路径：**每次唯一**（`<id>.json.<uuid>.tmp`）。
///
/// 以前所有写入共用同一个 `<id>.json.tmp`：两个写入者（工具与本 Run 收尾、或两个并发会话）
/// 会互相踩 —— 一方 rename 的可能是另一方正准备写的那份，或者一方 rename 时那份已被搬走
/// 直接失败（2026-12-11 审计 P1）。唯一的临时文件让"原子替换"真正原子。
fn temp_path_for(path: &Path) -> PathBuf {
    let name = path
        .file_name()
        .map(|n| n.to_string_lossy().to_string())
        .unwrap_or_else(|| "state.json".to_string());
    path.with_file_name(format!(
        "{name}.{}.tmp",
        crate::ai::conversations::uuid_v4().unwrap_or_else(|_| "fallback".to_string())
    ))
}

/// 工具参数里的一次更新（字段缺省 = 不动）。
///
/// 合并语义：
/// * `task`（字符串）→ 整段替换；空串 = 清空；
/// * `plan`（数组）→ **整段替换**（计划是有序的，逐条合并会留下顺序问题）；
/// * `facts`（对象）→ 按键 upsert；`removeFacts` 里的键删掉；
/// * `openQuestions`（数组）→ 整段替换。
///
/// 这次写入的事实标成"模型"写的、时间取现在；自动沉淀走 [`apply_update_from`]
/// 并传入它自己的来源与时间（谁写的、哪一跑，界面上要分得清）。
pub fn apply_update(
    state: &mut SessionState,
    arguments: &serde_json::Value,
) -> Result<(), StateFailure> {
    let at = now_iso();
    apply_update_from(state, arguments, "模型", &at)
}

/// 现在（ISO-8601 UTC；与库里的时间列同一个口径）。
pub(crate) fn now_iso() -> String {
    crate::infra::iso_time::from_system_time(std::time::SystemTime::now())
}

/// 带来源的一次更新（`source` 写进 facts，`at` 是这条事实的时间）。
pub fn apply_update_from(
    state: &mut SessionState,
    arguments: &serde_json::Value,
    source: &str,
    at: &str,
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
        // 任务换了 = 上一单作废：上一单没勾完的闸门不许把新任务一起卡死。
        // 同一次写入里若还带了 `gates`，它们会在下面按新任务重新登记。
        if !state.task.trim().is_empty() && state.task != task {
            state.gates.clear();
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
                existing.source = source.to_string();
                existing.at = at.to_string();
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
                    source: source.to_string(),
                    at: at.to_string(),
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

    // 自检闸门：按 label upsert；`passed` 必须带证据，否则整次更新拒掉。
    if let Some(gates) = object.get("gates") {
        let Some(gates) = gates.as_array() else {
            return Err(StateFailure::new("INVALID_ARGUMENT", "gates 必须是数组"));
        };
        for item in gates {
            let label = item
                .get("label")
                .and_then(|v| v.as_str())
                .map(str::trim)
                .unwrap_or_default();
            if label.is_empty() {
                return Err(StateFailure::new(
                    "INVALID_ARGUMENT",
                    "gates 里每一条都要有非空的 label（闸门名要逐字对得上）",
                ));
            }
            if label.encode_utf16().count() > MAX_GATE_LABEL_CHARS {
                return Err(StateFailure::new(
                    "INVALID_ARGUMENT",
                    format!("闸门名太长（上限 {MAX_GATE_LABEL_CHARS} 字）：{label}"),
                ));
            }
            let status = item
                .get("status")
                .and_then(|v| v.as_str())
                .unwrap_or("pending")
                .trim()
                .to_ascii_lowercase();
            if !matches!(status.as_str(), "pending" | "passed") {
                return Err(StateFailure::new(
                    "INVALID_ARGUMENT",
                    format!("闸门状态只能是 pending / passed：{status}"),
                ));
            }
            let evidence = item
                .get("evidence")
                .and_then(|v| v.as_str())
                .map(str::trim)
                .unwrap_or_default();
            if evidence.encode_utf16().count() > MAX_GATE_EVIDENCE_CHARS {
                return Err(StateFailure::new(
                    "INVALID_ARGUMENT",
                    format!("证据太长（上限 {MAX_GATE_EVIDENCE_CHARS} 字）"),
                ));
            }
            if status == "passed"
                && evidence.encode_utf16().count() < MIN_GATE_EVIDENCE_CHARS
            {
                return Err(StateFailure::new(
                    "GATE_EVIDENCE_REQUIRED",
                    format!(
                        "闸门「{label}」标 passed 时必须写 evidence（至少 {MIN_GATE_EVIDENCE_CHARS} 字）：\
                         你是怎么过的？没写证据的勾选不算过。"
                    ),
                ));
            }
            if let Some(existing) = state.gates.iter_mut().find(|g| g.label == label) {
                existing.status = status;
                if !evidence.is_empty() {
                    existing.evidence = evidence.to_string();
                }
            } else {
                if state.gates.len() >= MAX_GATES {
                    return Err(StateFailure::new(
                        "STATE_GATES_FULL",
                        format!("自检闸门已有 {MAX_GATES} 条（上限），先 clearGates 清掉上一单的"),
                    ));
                }
                state.gates.push(Gate {
                    label: label.to_string(),
                    status,
                    evidence: evidence.to_string(),
                    source: source.to_string(),
                });
            }
        }
    }

    if object
        .get("clearGates")
        .and_then(|v| v.as_bool())
        .unwrap_or(false)
    {
        state.gates.clear();
    }

    // 2026-12-21：计划全部标 done 时若还有闸门没过 → 拒（整次更新不落盘）。
    // 真库现场：3 个闸门 0/3 从未 passed，但计划里的「自检并交付」每一步都被标成了
    // done —— 闸门只在 comfy_submit 入口拦，只写文本时完全不起作用。这里把判据
    // 挪到「计划收口」这个确定性动作上：要么过闸并写证据，要么别把它标完成。
    if !state.plan.is_empty()
        && state.plan.iter().all(|step| step.status == "done")
        && state.pending_gates().next().is_some()
    {
        let pending: Vec<&str> = state
            .pending_gates()
            .map(|gate| gate.label.as_str())
            .collect();
        return Err(StateFailure::new(
            "SELF_CHECK_PENDING",
            format!(
                "计划不能全部标成 done：还有 {} 条自检闸门没过（{}）。\
                 先逐条过闸并写 evidence（session_state(gates=[…])），或者把没过的步骤\
                 留着或标成 blocked；别把「自检并交付」在没过闸门时标成完成。",
                pending.len(),
                pending.join("、"),
            ),
        ));
    }

    Ok(())
}

/// 记一份加载过的 Skill（同名覆盖 digest 与时间）。
///
/// 返回 `Some(说明)` 表示为了腾位置挤掉了最旧的一条 —— 这句要原样交给模型，
/// 不许静默丢（"记着的东西悄悄少了"是排查不出来的那一类问题）。
pub fn remember_loaded_skill(
    state: &mut SessionState,
    name: &str,
    digest: &str,
    at: &str,
) -> Option<String> {
    let name = name.trim();
    if name.is_empty() {
        return None;
    }
    if let Some(existing) = state
        .loaded_skills
        .iter_mut()
        .find(|skill| skill.name == name)
    {
        existing.digest = digest.to_string();
        existing.at = at.to_string();
        return None;
    }
    let mut evicted = None;
    if state.loaded_skills.len() >= MAX_LOADED_SKILLS {
        let oldest = state
            .loaded_skills
            .iter()
            .enumerate()
            .min_by(|(_, a), (_, b)| a.at.cmp(&b.at))
            .map(|(index, _)| index)
            .unwrap_or(0);
        let removed = state.loaded_skills.remove(oldest);
        evicted = Some(format!(
            "（已加载 Skill 记录已满 {MAX_LOADED_SKILLS} 条，「{}」这条最早的记录被挤出去了）",
            removed.name
        ));
    }
    state.loaded_skills.push(LoadedSkill {
        name: name.to_string(),
        digest: digest.to_string(),
        at: at.to_string(),
    });
    evicted
}

/// 累计计数 +1（或 +delta）。**只做信息**：别把它接进额度判定（额度是单 Run 的）。
pub fn bump_counter(state: &mut SessionState, key: &str, delta: u64) {
    if delta == 0 {
        return;
    }
    let entry = state.counters.entry(key.to_string()).or_insert(0);
    *entry = entry.saturating_add(delta);
}

/// 一行计划进度（工具结果里附带，让"改状态"在**本轮**就看得见回报）。
///
/// 没有计划 → 空串。这是确定性报账，不改任何语义字段。
pub fn progress_line(state: &SessionState) -> String {
    if state.plan.is_empty() {
        return String::new();
    }
    let done = state.done_steps();
    let total = state.plan.len();
    if done == total {
        return format!("计划全部完成（{total}/{total}）");
    }
    let next = state
        .plan
        .iter()
        .enumerate()
        .find(|(_, step)| step.status == "doing")
        .or_else(|| {
            state
                .plan
                .iter()
                .enumerate()
                .find(|(_, step)| step.status == "pending")
        });
    match next {
        Some((index, step)) => format!(
            "计划进度 {done}/{total}；当前第 {} 步「{}」（{}）",
            index + 1,
            step.step,
            status_marker(&step.status)
        ),
        None => format!("计划进度 {done}/{total}（剩余步骤都被标成 blocked）"),
    }
}

/// 给系统提示用的那一段（空状态 → 空串，整段不出现）。
///
/// 顺序固定：任务 → 计划 → **未决问题** → 事实 → 已加载 Skill。
/// 超过 [`PROMPT_CHARS`] 时**从尾部省略**并写明省略了什么。未决问题排在事实与 Skill
/// 之前是 2026-12-11 的修正：它们是**必须回答**的那一段，原先排最后，一超限就最先被丢。
pub fn prompt(state: &SessionState) -> String {
    if state.is_empty() {
        return String::new();
    }
    trim_to_prompt(render_body(state).trim_end())
}

/// 状态正文（提示词与工具读数共用一份，免得两处口径漂移）。
fn render_body(state: &SessionState) -> String {
    let mut out = String::new();
    if !state.task.trim().is_empty() {
        out.push_str("当前任务：");
        out.push_str(state.task.trim());
        out.push('\n');
    }
    // 闸门排在计划之前：注入超限是从**尾部**删的，排后面等于第一个被丢，
    // 而它们恰恰是"不做完就不许提交"的那一段（与 `open_questions` 前移同一个理由）。
    if !state.gates.is_empty() {
        let pending: Vec<&Gate> = state.pending_gates().collect();
        if pending.is_empty() {
            out.push_str(&format!(
                "自检闸门：{}/{} 已全部通过，可以提交。\n",
                state.gates.len(),
                state.gates.len()
            ));
        } else {
            out.push_str(&format!(
                "自检闸门（{}/{} 已过；没过完不许调 comfy_submit，也不能把计划全部标 done）：\n",
                state.passed_gates(),
                state.gates.len()
            ));
            for gate in pending {
                out.push_str(&format!("- [待过] {}\n", gate.label));
            }
            out.push_str(
                "过一条就调 session_state(gates=[{label, status:\"passed\", evidence}])\
                 —— evidence 至少 8 字，写你是怎么过的。\n",
            );
        }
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
    // 未决问题排在事实与 Skill 之前：它们是**必须回答**的那一段，而截断从尾部删。
    if !state.open_questions.is_empty() {
        out.push_str("未决问题：\n");
        for question in &state.open_questions {
            out.push_str(&format!("- {question}\n"));
        }
    }
    if !state.facts.is_empty() {
        out.push_str("已确认的事实：\n");
        for fact in &state.facts {
            out.push_str(&format!(
                "- {}：{}{}\n",
                fact.key,
                fact.value,
                fact_meta(fact)
            ));
        }
    }
    if !state.loaded_skills.is_empty() {
        out.push_str(
            "已加载的 Skill（这个会话里用过；括号内是正文指纹，用来判断装的是哪一版）：\n",
        );
        for skill in &state.loaded_skills {
            let digest: String = skill.digest.chars().take(8).collect();
            if digest.is_empty() {
                out.push_str(&format!("- {}\n", skill.name));
            } else {
                out.push_str(&format!("- {}（{digest}）\n", skill.name));
            }
        }
        out.push_str(
            "这些 Skill 的正文已经在会话历史里（会话级保留，不会被收回成摘要）；\
             同一指纹的不必再调 `load_skill`，直接按历史里的正文执行。\
             只有正文被上下文窗口裁掉、或指纹变了才重新加载。\n",
        );
    }
    // ⚠ **累计计数刻意不进系统提示**（`counters`）：`runs` / `toolCalls` 每收一跑就会变，
    // 而系统提示后面紧跟整段历史 —— 它一变，跨 Run 的前缀缓存整段作废（真库单轮常见
    // 10 万~250 万 token 全价重读）。计数只给界面看；将来真要下发给模型，只能附在
    // **这一轮提问之后**（同 S3a 的相关记忆），不能放进系统提示。
    out
}

/// 一条事实的来源与日期（`（模型 · 2026-12-08）`）。旧文件没有这两项 → 空串。
fn fact_meta(fact: &Fact) -> String {
    let mut parts: Vec<String> = Vec::new();
    if !fact.source.trim().is_empty() {
        parts.push(fact.source.trim().to_string());
    }
    let day: String = fact.at.chars().take(10).collect();
    if day.len() == 10 {
        parts.push(day);
    }
    if parts.is_empty() {
        String::new()
    } else {
        format!("（{}）", parts.join(" · "))
    }
}

/// 计划状态的中文标注（提示词、工具读数、收尾摘要共用一份，免得三处漂移）。
pub fn status_marker(status: &str) -> &'static str {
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
    render_body(state).trim_end().to_string()
}

/// 两份状态在**模型可写的语义内容**上是否相同（忽略 `updatedAt` / 事实来源时间等自动字段）。
///
/// 用途：`session_state(update)` 写了一份与磁盘现状完全相同的内容时，不能假装成功 ——
/// 那会让模型以为"已经推进了"，接着再写一遍。无变化的 update 直接拒绝，不落盘。
pub fn same_content(before: &SessionState, after: &SessionState) -> bool {
    before.task == after.task
        && before.plan == after.plan
        && before.open_questions == after.open_questions
        && before.gates == after.gates
        && before.facts.len() == after.facts.len()
        && before
            .facts
            .iter()
            .zip(after.facts.iter())
            .all(|(left, right)| left.key == right.key && left.value == right.value)
}

/// `session_state(update)` 的回执：只说**这次变了什么**，不再回显整份状态。
///
/// 2026-12-20 真库：同一次 Run 连续 17 次写状态，每次工具结果都把整份状态抄一遍，
/// 越抄越长，最后 25 条 `session_state` 占该会话有效工具结果的 44%。完整状态留给
/// 显式 `action:"read"`；update 的回执只要够模型确认"写进去了、变了哪几处"。
pub fn render_update_delta(before: &SessionState, after: &SessionState) -> String {
    let mut lines: Vec<String> = Vec::new();
    if before.task != after.task {
        let task: String = after.task.trim().chars().take(120).collect();
        if task.is_empty() {
            lines.push("任务：已清空".to_string());
        } else {
            lines.push(format!("任务：{task}"));
        }
    }
    if before.plan != after.plan {
        let progress = progress_line(after);
        if progress.is_empty() {
            lines.push("计划：已清空".to_string());
        } else {
            lines.push(format!("计划已更新：{progress}"));
        }
    }
    let mut added: Vec<String> = Vec::new();
    let mut updated: Vec<String> = Vec::new();
    let mut removed: Vec<String> = Vec::new();
    for fact in &after.facts {
        match before.facts.iter().find(|old| old.key == fact.key) {
            None => added.push(format!("{}（{} 字）", fact.key, fact.value.chars().count())),
            Some(old) if old.value != fact.value => {
                updated.push(format!("{}（{} 字）", fact.key, fact.value.chars().count()))
            }
            _ => {}
        }
    }
    for old in &before.facts {
        if !after.facts.iter().any(|fact| fact.key == old.key) {
            removed.push(old.key.clone());
        }
    }
    if !added.is_empty() || !updated.is_empty() || !removed.is_empty() {
        let mut parts: Vec<String> = Vec::new();
        if !added.is_empty() {
            parts.push(format!("新增 {}", added.join("、")));
        }
        if !updated.is_empty() {
            parts.push(format!("更新 {}", updated.join("、")));
        }
        if !removed.is_empty() {
            parts.push(format!("删除 {}", removed.join("、")));
        }
        lines.push(format!(
            "facts：{}（当前共 {} 条）",
            parts.join("；"),
            after.facts.len()
        ));
    }
    if before.open_questions != after.open_questions {
        lines.push(format!("未决问题：已更新为 {} 条", after.open_questions.len()));
    }
    if before.gates != after.gates {
        lines.push(format!(
            "自检闸门：{}/{} 已过",
            after.passed_gates(),
            after.gates.len()
        ));
    }
    if lines.is_empty() {
        lines.push("状态已写入。".to_string());
    }
    lines.join("\n")
}

#[cfg(test)]
mod tests;
