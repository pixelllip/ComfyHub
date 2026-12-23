# 三层 Agent 模型：现状基线、缺口与改造计划

> 2026-12-08 建立。本文分两半：**§1~§5 是改造前的事实存档**（可逐条核对到 `文件:行`）；
> **§6 起是改造原则、分阶段计划与进度日志**。
>
> 基线：`git 73da8ed`。建立本文时工作树还有 79 项未提交改动（界面分页、图标、导入链路、
> 卡片示例等，与本次改造无关），已随本文一起存成一个基线提交，便于整体回退。
>
> 方法：读 `server-rs/` 与 `lib/` 的代码（文档只作背景）、并发三路只读调研、对本机真库
> `.db/comfyhub.db` 做只读统计。本文所有数字都是 2026-12-08 本机实测。

---

## 0. 一句话

三层里只有 **session 的骨架是完整的**：消息与有序块能落库、能回放、能断线续传。
**state 基本没有独立的一层**（只有单 Run 的进程内变量），**长期记忆是一个文件加两个工具**
（写靠模型主动、取靠固定注入）。另外，session 的上下文装配里有一处**静默截断回归**，
它和 state 缺失叠加，正在制造"AI 记不住上一轮干了什么"。

---

## 1. 基线与量化（2026-12-08 实测）

### 1.1 真库

| 指标 | 实测值 |
| --- | ---: |
| 会话 `ai_conversations` | 59 |
| 消息 `ai_messages` | 573 条，正文合计 1.09 MB |
| 有序块 `ai_message_parts` | 2,780 |
| Run `ai_runs` | 306 |
| 工具调用 `ai_tool_calls` | 750 |
| Run 事件 `ai_run_events` | **612,272 行**，`payload_json` 合计 **45.3 MB** |
| 数据库文件 `.db/comfyhub.db` | **244.6 MB** |
| 带 usage 的消息 | 247 条，累计输入 token **35,190,465** |
| 消息数 > 6 的会话 | **28 / 59**（这些会话都会踩到 §2.3 的截断） |

### 1.2 关键常量（改造前）

| 常量 | 值 | 位置 |
| --- | --- | --- |
| 系统提示版本 | `v89` | `server-rs/src/ai/nsfw_prompt.rs:295` |
| UI 精简窗口 | 末尾 **6** 条消息 | `server-rs/src/ai/conversations.rs:190` |
| UI 单块保留 | **400** 字符 | `server-rs/src/ai/conversations.rs:193` |
| 记忆注入 | 最新 **8,000** 字符 | `server-rs/src/ai/memory.rs:94` |
| 记忆条数 / 单条 / 整篇 | 100 条 / 500 字 / 50,099 字符 | `server-rs/src/ai/memory.rs:78-84` |
| 每轮新增记忆 | **4** 条 | `server-rs/src/ai/memory.rs:84` |
| 工具轮数 / 次数上限 | 25 / 48（硬顶 200） | `server-rs/src/tools/policy.rs`、`tools.rs:160` |
| 事件保留窗口 | 内存 2,000 / 库里 4,000 | `server-rs/src/ai/events.rs:35`、`runs.rs:99` |
| 工具清单 | 桌面 51、手机 9 | `server-rs/src/tools/tools.rs`、`mobile_tools.rs` |

### 1.3 长期记忆的本机现状

`storage/ai/memory.md`：**7 条、1,760 字符**，全部是 `2026-09-19` 的 danbooru 笔记，
没有一条带 `[实测]` / `[推测]` / `[偏好]` 标记（等级是 2026-11-28 才加的，旧条目没有回填）。
两个半月没有新增。

---

## 2. Session：骨架完整，装配有静默截断

### 2.1 数据模型

- `ai_conversations`：标题、provider/model、`system_prompt_version`、归档位（`db/schema.sqlite.sql:259-269`）。
- `ai_messages`：`seq`、`role`（user / assistant / tool / system_note）、`status`
  （pending / streaming / complete / failed / cancelled）、正文、usage（`:273-289`）。
- `ai_message_parts`：`(message_id, ordinal)` 主键，类型有
  text / reasoning / attachment / tool_call / tool_result / step / mention（`:291-301`）。
- Run 侧：`ai_runs`、`ai_run_events`、`ai_tool_calls`、`ai_questions`（`:330-422`）。

### 2.2 一次请求怎么装配

1. 系统提示在 Run 开始时**渲染一次**、整个 Run 复用（`executor.rs:413-429`）；
2. 取该会话**全部消息**（SQL 无 `LIMIT`，`conversations.rs:388-390`），逐条转上游轮次：
   - 助手轮正文只取 `text` 块，工具调用与工具结果各自成轮，思考随轮回传（`executor.rs:2395-2600`）；
   - 工具结果必须紧跟在发起它的助手轮之后（否则 OpenAI 直接 400，`executor.rs:2474-2476`）；
3. 当前助手占位若已有正文（重试续写），补一条 assistant 轮（`executor.rs:503-520`）；
4. 本 Run 的工具往返累积在 `trailing`，每轮整段重发（`executor.rs:605-626`）。

**没有任何窗口化 / 摘要 / 压缩 / token 预算**：`context_window` 只用于展示与下发，
执行器只把 `max_output_tokens` 发给上游。同一会话再发一条消息，整段历史按全价重读
（`system_prompt.rs:24-33` 记录了实测 10 万 ~ 250 万 token 的现场）。

### 2.3 ★ 静默截断回归（P0）

执行器调用的是**给界面用的** `list_messages`（`executor.rs:369`），而它在返回前执行
`truncate_older_bodies`：只给**最后 6 条**消息完整的块；更早的助手消息

- `tool_result` 正文置空（`conversations.rs:311-318`）；
- `tool_call` 参数只剩 `{name, truncated:true}`（`:284-287`）；
- `text` 块原样全给（2026-12-15 改；此前只留前 400 字，用户会看到回复被截成省略号）。

于是从第 7 条消息往前，模型看到的工具历史是"参数 `{}`、结果空串"。
`conversations.rs:370` 的注释明确写着"执行器拼历史要完整正文"，
提交 `aa6551d` 的说明也写着"执行器读回历史走不精简的 `list_messages_full`"，
但**那次提交没有改 `executor.rs`** —— 语义被换掉、调用点没跟着换，属于静默回归。
真库 28/59 个会话（> 6 条消息）受影响。

### 2.4 手机端更窄

手机自己发的 Run 只把 `role=user` 或"assistant 且 text 非空"的**纯文本**放进历史，
工具结果、parts、历史附件都不进上下文（`android/harness/.../HarnessRunner.kt:589-595`）。
桌面与手机规则相同、装配实现不同。

### 2.5 事件表没有清理

`EVENT_KEEP=4000` 与 `prune_events` 已实现（`runs.rs:99`、`:552`）但**没有任何调用点**；
612,272 行 / 45.3 MB 的事件只增不减，内存里只有 2,000 条环形缓冲。

---

## 3. State：没有独立层，只有 Run 内临时变量

所有会话内状态都挂在 `ToolSession` 上，作用域是**单 Run、纯内存**
（`tools.rs:246-286`）：

| 状态 | 字段 | Run 结束 |
| --- | --- | --- |
| 已加载 skill | `loaded_skills` / `explicit_skills` | 丢弃 |
| 本轮已记几条记忆 | `memory_writes` | 丢弃 |
| 工具 / 联网 / ComfyUI / 提问额度 | `calls`、`calls_in_window`、`web_queries_in_window`、`comfy_queries_in_window`、`ask_cards_in_window` | 全部重置 |
| 自动提交与答题重置次数 | `auto_submits` / `budget_resets` | 丢弃 |
| 本轮是否带图 | `has_image_attachment` | 丢弃 |

**留下的**：消息与有序块、`ai_runs` 的 provider/model/prompt_version/skill_snapshot、
`ai_questions` 的挂起提问、`memory.md`。
**没有**：任务、计划、待办、草稿、工作记忆。

具体后果：

- 模型看不到自己上一轮的"环节"结构（`step` 块是展示块，拼历史时不取）；
- "这一轮试过哪些方案、失败了几次"没有汇总，只能靠（被 §2.3 截断的）历史；
- 已问过的问题跨 Run 不判重（同 Run 内才挡）；
- 用户当前在改的角色卡 / 工作流只存在那条消息的 mention 里，切会话或重开就散；
- `ai_conversations.system_prompt_version` 只读不写（`conversations.rs:463`），
  `provider_id` / `model_id` 两列不参与选模型（Run 只认请求体，`run_lifecycle.rs:492-494`）；
- 右侧栏有模型能力、ComfyUI、Skills、长期记忆，**没有任务 / 状态面板**。

---

## 4. 长期记忆：有防线，但"记"和"取"都靠主动

### 4.1 形态与写入

- 真源 `storage/ai/memory.md`，一行一条，可手改；不在 SQLite。
- 条目形如 `- [YYYY-MM-DD] [实测|推测|偏好] 正文 [证据: …]`（`memory.rs:434-439`）。
- **2026-12-23 起只收两档**：`[实测]`（证据在库里查得到）与 `[偏好]`（用户原话在
  `ai_messages` 的 user 消息里对得上）；`hypothesis` 退役，推测 / 单次观察写到会话状态的
  `facts` / `openQuestions`。写入前 `ai::memory_audit` 真查库核对（证据指针要存在、
  最近 30 天、彼此一致），两种都必填 `evidence`。
- 来源与确认记录在侧车 `storage/ai/memory-meta.json`（按行匹配）：`author` / 会话 /
  Run / `createdAt` / `confirmedAt` / `lastVerifiedAt`，**只用于规则与排查，
  不进提示词、不显示为界面话术**。AI 写的未确认条目进 `review[]`（界面「待复核」）；
  `POST /api/ai/memory/confirm` 确认后受保护 —— AI 的 `supersedes` 不能替换
  （`MEMORY_PROTECTED`）。升级前无记录的老条目按 `[日期]` 前缀 / `[推测]` 认作老 AI 条目。
- 写入只有两条路：AI 的 `remember`（每轮最多 4 条）与用户界面的手工增改
  （整篇替换 / 追加 / 按下标删 / 清空，`web/routes.rs:2005-2051`）。
- **没有"会话结束自动总结并沉淀"的机制**：自动摘要只用于会话标题。
- 判重剥掉日期 / 等级 / 证据后忽略大小写全等（`memory.rs:314-350`）；
  `supersedes` 是 1 起、先删旧再追加（`:453-470`）；用户自己写或用户确认过的条目
  不能被 AI 替换。

### 4.2 读取

- 每个 Run 现读一次，注入最新 8,000 字符；超出时只省略**最旧**的并如实写省略条数
  （`memory.rs:180-237`、`system_prompt.rs:225-267`）。
- 本机只有 1,760 字符，所以实际是**整篇注入** —— 现在并不是"要 AI 主动取才能拿到"。
- 超出 8,000 字符时由 `recall_memory` 按关键词取回：空格分词 + **全词子串全命中**，
  或 `offset` 从最新往回翻，无相关度排序（`tools.rs:1538-1654`）。
- **手机端没有 `recall_memory`**（9 个工具里只有 `remember`），超过 8,000 字符的旧记忆在手机上不可达；
  run-kit 的缓存签名不含记忆，手机拿到的系统提示可能滞后（`docs/run-kit-contract.md:89`）。

### 4.3 已知事故（有据可查）

- 2026-11-14「记了却不回读」：追加在末尾却从头截断，条数还按注入正文数（`docs/pitfalls.md:202`）。
- 2026-11-28「AI 把臆想当实测写进来」：真库 79 条 `remember` 里 35 条被用户删改（44%）
  （`docs/pitfalls.md:204`、`memory.rs:29-37`）。等级 + 证据 + supersedes 是这两次事故的补丁。

### 4.4 与结构化长期知识割裂

Skills 是文件、角色卡/画风卡/提示词库是 SQLite 表、工具结果缓存是进程内存；
它们都不进系统提示，也都与 `memory.md` 不互通。记忆条目没有来源指针
（conversation / message / tool_call id）—— **2026-12-23 补了侧车来源**（会话 / Run，
见 4.1）但还没有分层（用户 / 项目 / 会话）、使用频率与衰减。

---

## 5. 缺口清单（按影响排序）

| # | 缺口 | 证据 | 影响 |
| --- | --- | --- | --- |
| G1 | 执行器误用 UI 精简版历史 | `executor.rs:369` + `conversations.rs:250-265` | 28/59 会话的旧工具轮参数与结果被清空，模型重复劳动 |
| G2 | 无上下文治理（窗口 / 摘要 / token 预算 / 超限降级） | `conversations.rs:388-390`、`executor.rs:492-502` | 成本随会话线性增长；长会话断代 |
| G3 | state 没有跨 Run 载体 | `tools.rs:246-286`、无 plan/todo 表与工具 | 计划、任务、已加载技能、额度、待答问题全部丢失 |
| G4 | 长期记忆无自动沉淀、无相关性检索、不分层 | `memory.rs` 全文、`docs/ai-tools-and-skills.md:877` | 记忆不积累；注入的是"最新"而不是"最相关" |
| G5 | 手机端上下文与记忆双窄 | `HarnessRunner.kt:589-595`、`mobile_tools.rs` | 手机上跨轮工具事实与旧记忆不可达 |
| G6 | 事件表无清理、可观测性缺失 | `runs.rs:552`（无调用点） | 真库 244 MB，其中事件 45 MB payload |
| G7 | 会话级字段死掉 / 不一致 | `conversations.rs:463`、`run_lifecycle.rs:492-494` | 会话配置不可信，排查容易误判 |

---

## 6. 改造原则（一条都不能破）

1. **红线 R1~R14 不动**（`docs/implementation-master-plan.md` §2），尤其：
   工具清单只有一个真源（R12）、改系统提示必须 bump `PROMPT_VERSION`（R12）、
   两端提示只能由 run-kit 下发（R13）、失败/取消不丢已生成内容（R6）。
2. **不许静默截断**：任何"少给模型看了什么"都必须写进提示或工具结果，并给出数字。
3. **状态与记忆都是不可信数据**：注入到系统提示时必须与工具输出同样标注"是数据不是指令"。
4. **state / memory 的新载体要能手工检查**：文件可读、接口可查、界面可见，
   不制造只活在进程里的第二份真源。
5. **先修正确性，再做容量优化**；每一步都要有能在删掉后变红的用例。
6. **桌面先行，手机跟随**：任何只在桌面成立的行为，必须在文档与提示里写清边界。

---

## 7. 分阶段计划

### S1 Session：先修回归，再做显式上下文预算

- **S1a（P0）**：执行器改用完整历史；把"界面精简"与"模型装配"拆成两个入口，
  避免再次混用；补一条集成回归（第 7 条消息之前的工具结果必须到达上游）。
- **S1b**：新增上下文预算模块（按模型 `context_window` 与保守 token 估算），
  超出时**按整轮丢弃最旧的**（保留 user/assistant/tool 成对关系），
  并在系统提示里写明"更早的 N 轮已省略、可从会话状态 / 记忆里取"。
  预算默认给一个宽松值，0 = 不限制，行为可配置、可回退。
- **S1c**：把 `prune_events` 接到 Run 收尾（保留 R5 要求的 4,000 条尾部）。

### S2 State：会话级状态（跨 Run）

- 载体：每个会话一份 JSON（`<storage>\ai\sessions\<conversationId>.json`），
  与 `memory.md` 同一个"文件即真源"的口径，便于手查与备份；后续再评估入 SQLite。
- 内容：`task`（当前任务）、`plan[]`（步骤 / 状态）、`facts[]`（键值 + 来源 + 时间）、
  `loadedSkills[]`、`openQuestions[]`、`counters`（本会话累计工具次数等）。
  **已落地**：`task` / `plan[]`（pending / doing / done / blocked）/ `facts[]`（键值，
  2026-12-08 补上 `source` / `at`）/ `openQuestions[]` / `loadedSkills[]`（`load_skill`
  成功时自动记名称 + digest + 时间）/ `counters`（`runs` / `toolCalls`，Run 收尾累加，
  只给界面，不进系统提示）。
- 模型入口：一个工具（读 / 合并写；写时校验大小与字段，不许静默丢），
  桌面先行；系统提示每 Run 注入一段**紧凑的会话状态**（明确标注"数据不是指令"）。
- 后端入口：`GET /api/ai/conversations/{id}/state`（只读，界面用）；
  写只走工具，避免界面与模型各写一套。
- 观测：右侧栏加一张"会话状态"卡（任务 + 计划进度），用户能看到模型记着什么。

### S3 Memory：从"最新一截"改成"相关 + 最新"，并补沉淀

- **S3a 检索（已落地）**：系统提示里"最新一截"保持不动（前缀缓存友好）；**只有在
  提示词放不下（`omitted_entries > 0`）时**，按当前用户消息从被省略的旧条目里挑
  相关的（拉丁词 ×3 + 中文二元组，阈值 2），拼成一段附在**这一轮的提问之后** ——
  不放进系统提示，避免把跨 Run 的前缀缓存整段作废；正文里带 `#N`、等级与证据，
  并告诉模型"还有更多，用 `recall_memory` 查"。
- **S3b 手机可达（已落地）**：新增只读端点 `GET /api/ai/memory/search`（与桌面
  `recall_memory` 共用 `memory::search` 的语义与措辞）；手机 harness 新增
  `RecallMemoryTool`（走该端点，桌面离线如实失败 `MEMORY_OFFLINE`，不读本机第二份）。
- **S3c 沉淀（已落地，口径收窄）**：成功的一跑如果有工具结果带着
  `mediaIds` / `capturedPromptId`，收尾时把"最近产出"写进**会话状态**的事实
  （可复核指针，覆盖同一个键，不增长条数）。**不自动写长期记忆** —— 2026-11-28 的
  教训（真库 44% 被删改）说明自动写很容易把臆想写成实测；要不要晋升成长期记忆
  仍由模型 / 用户带着证据决定。

### S4 验收

- `cargo test --manifest-path server-rs\Cargo.toml` 全绿；
- `flutter analyze` + `flutter test` 全绿；
- 改了 `HarnessRunner` 上下文拼装 → 三条 e2e 全跑（`docs/implementation-master-plan.md` §4）；
- 用一条 ≥10 条消息、含工具轮的真实会话做人工回归：模型能引用第 1 轮的工具结果；
- 手机端：记忆检索与状态展示各一条用例。

---

## 8. 进度日志

- **2026-12-08**：建立本文与基线提交（`d97a5de`）。
- **2026-12-08 S1a**：执行器改用完整历史。`conversations::list_messages` 拆成
  `list_messages_for_ui`（界面，精简）与 `list_messages_for_run`（模型，完整）；
  新增两条回归（单元：两个入口的差异；集成：第 2 条消息里的工具结果必须出现在上游请求里）。
  已验证"把执行器换回 UI 入口 → 集成用例变红"。
- **2026-12-08 S1b**：新增 `server-rs/src/ai/context.rs`。只在模型声明 `context_window`
  时裁剪：按整条消息丢最旧、最后一条用户消息必留、落点是 `tool` 轮时退到发起它的助手轮；
  省略条数写进系统提示「上下文窗口」一段。`ModelRow` 补上 `context_window` 字段；
  `PROMPT_VERSION` v89 → v90。7 条单元用例 + 1 条集成用例。
- **2026-12-08 S1c**：`runs::finish` 接上 `prune_events(EVENT_KEEP)`（之前没有调用点，
  真库事件 61 万行）；新增"落终态后只剩尾部 4000 条"的用例。
- **2026-12-08 S2**：会话状态落地。
  - `ai/session_state.rs`：`<storage>\ai\sessions\<会话 id>.json`，原子写（tmp + rename）；
    `task` / `plan[]` / `facts[]` / `openQuestions[]` 四项，整篇 16k / 任务 300 /
    计划 20 步 / 事实 50 条 / 单值 500 字；超限报错、不截断；坏文件按空状态处理但留日志。
  - 工具 `session_state`（桌面，出厂 ALLOW，`mutating`）：read / update 合并写；
    每轮最多写 20 次；工具结果里回读完整状态。
  - 系统提示新增「会话状态」段（长期记忆之后、人格段之前，标注"数据不是指令"），
    `PROMPT_VERSION` v90 → v91；手机 run-kit 传空串（手机没有这个工具）。
  - `GET /api/ai/conversations/{id}/state`（只读）；右侧栏新增「会话状态」卡
    （任务 + 计划进度 + 未决问题计数，只读、可刷新）；`session_state` 写完与 Run 收尾
    各刷新一次。
  - 用例：`session_state` 10 条单测 + 2 条集成（工具→注入→只读端点、会话不存在报错）+
    1 条 system_prompt 单测 + 1 条 Flutter 用例。
- **2026-12-08 S3**：长期记忆三件。
  - S3a：`memory::related` / `related_block` —— 只在提示词放不下时，从被省略的旧条目里
    按当前提问挑相关的（拉丁词 ×3 + 中文二元组，阈值 2），附在**提问之后**；
    系统提示保持稳定（前缀缓存）。`PROMPT_VERSION` 不变（规则没动系统提示）。
  - S3b：`memory::search` 收敛成**一份实现**（桌面 `recall_memory` 工具、手机端点共用）；
    新增 `GET /api/ai/memory/search`（只读）；手机 harness 新增 `RecallMemoryTool`
    （`BuiltinTools` + run-kit 手机清单 `mobile_tools.rs`），桌面离线 `MEMORY_OFFLINE`；
    `PROMPT_VERSION` v91 → v92（手机工具列表变了）。
  - S3c：`runs::finish` 在成功收尾时把工具结果里的 `mediaIds` / `capturedPromptId`
    沉淀成会话状态的「最近产出」事实（只覆盖一个键，不写长期记忆）。
  - 用例：memory 相关度单测 + 1 条集成（相关记忆确实附在提问后）、
    memory 检索端点 1 条、收尾沉淀 1 条、Kotlin `MobileToolsTest` 2 条；
    `:harness:testDebugUnitTest` 通过。
- **2026-12-08 验收**：`cargo test` 1000 lib + 204 api 全绿；`flutter test` 全绿；
  Android harness 297 条全绿；`e2e-ai-tools-test.ps1` **111/111**（顺手修了脚本里
  4 处与后端语义漂移的旧断言：打开会话的占位块要走 `/body-parts`、`remember` 要带
  `kind`、断流现在会自动续写、以及手机镜像表补 `capture_runs.nsfw`）。
- **2026-12-08 S2 补**：空状态引导 + 状态卡重做。
  - 现场：真库会话 `51a063b0…`（「2.5D画风带景深」）两次 Run、21 次工具调用，
    `session_state` **0 次**；状态文件里只有收尾自动沉淀的一条 `最近产出`。
    根因是 `system_prompt.rs` 的 `if !session_state.is_empty()` —— 新会话状态为空，
    连"任务或计划变了就更新它"都一起不注入，模型只从工具描述知道有这件工具。
  - 改成按**工具清单是否下发 `session_state`** 决定这一段出不出现（桌面有、手机没有），
    空状态给了开工引导（先写任务与计划、每完成一步改状态、跨轮事实进 facts）。
    `PROMPT_VERSION` v92 → v93；`run_kit` 签名基线跟着更新。
  - 右侧栏「会话状态」重做：任务 / 计划 / 事实 / 未决问题**各自成段**（此前事实一条都
    不画，只剩「计划 0/0」，只有事实时像"什么都没记"）；计划行首按状态给图标，
    `doing` 是 12px 转圈（整张卡唯一会动的元素）；事实超过 6 条明说省略条数。
    写入口仍然只有工具（没有 PUT）。
  - 用例：`system_prompt/tests.rs` 1 条改写（有数据注入 / 空状态引导 / 无工具不出现 +
    位置）、`ai_home_test.dart` 2 条（四段各自成段；只有事实时三段各自说"还没有记录"）。
- **2026-12-08 验收（S2 补）**：`cargo test --lib` 1000 条全绿；`flutter test` 1002 条全绿；
  `flutter analyze` 只剩 4 条既有的 `getDirectoryPath` 弃用提示。
- **2026-12-08 S2 补 ②（三样字段）**：
  - `facts` 每条加 `source` / `at`：模型写的标「模型」，Run 收尾沉淀的标
    「自动沉淀 Run xxxxxxxx」并带时间；旧文件缺这两项按空串读（有回归用例）。
  - `loadedSkills`：`load_skill` 成功时自动写入（名称 + 正文 digest + 时间），同名覆盖；
    满 24 条挤掉最旧一条，并在工具结果里说明挤掉了谁。作用：下一个 Run 知道
    "这份正文已经读过、是哪一版"，不用重复加载，也不会拿旧口径写。
  - `counters`：`runs` / `toolCalls` 在 Run 收尾累加（成功 / 失败都算一轮）。
    **刻意不进系统提示**：它每跑都变，而系统提示后面紧跟整段历史，放进去会把跨 Run 的
    前缀缓存整段作废（真库单轮常见 10 万~250 万 token）；只在界面显示。真要下发给模型，
    只能按 S3a 的做法附在**这一轮提问之后**。
  - 界面：事实行带「来源 · 日期」；新增「已加载 Skill」段与「本会话累计」一行。
  - 用例：`session_state` 3 条（来源/时间 + 旧文件兼容、Skill 同名覆盖与挤出说明、
    计数不进提示词）、`load_skill` 用例补 `loadedSkills` 断言、收尾沉淀用例补
    `source` / `at` 与 `counters`、`ai_home_test` 卡片用例补字段显示。
- **2026-12-08 验收（S2 补 ②）**：`cargo test --lib` 1003 条、api 204 条全绿；
  `flutter test` 1002 条全绿；`flutter analyze` 仍只剩 4 条既有弃用提示。
- **2026-12-11 审计修订（S2 补 ③，R1–R6）**：状态是否被维护，不能靠"模型主动想起来"。
  - **R1（P0）**：开工引导改看 `needs_kickoff()`（task / plan 是否为空），不再看正文空不空。
    现场：`load_skill` 第一跑就写 `loadedSkills`，`is_empty()` 从第二跑起为假，104 跑里
    61 跑再也看不到引导。`PROMPT_VERSION` v93 → v94。
  - **R2**：系统提示整 Run 只渲染一次，改状态在本轮没有回报。现在成功工具结果的末尾附
    一行计划进度（`session_state` / `ask_follow_up` 除外，它们自带摘要），不碰系统提示前缀。
  - **R3**：`ask_follow_up` 的收尾结果确定性带计划摘要与"还有 N 步没标完成"，
    与用户点不点卡片无关（12-07 至今 85 张卡只有 7 张被作答，挂在卡片上等于不触发）。
  - **R4**：写状态失败时回读磁盘上的当前状态 + 一条合法示例；半途失败不拿内存里的半份当事实。
  - **R5**：计数落盘走 `save_keeping_time`，不顶新 `updatedAt`；界面显示内容时间，
    `doing` 超过 2 小时改为"可能过时"的时钟图标。
  - **R6**：注入顺序改成任务 → 计划 → 未决问题 → 事实 → Skill；截断从尾部删，
    必须回答的那段不再最先丢。
  - 自动更新的边界不变：系统只写它能证明的账（轮数、工具次数、内容时间、已加载 Skill 的
    digest / 时间、收尾沉淀的产物指针）；`task` / `plan` 状态 / `facts` 的语义永远由模型写。
  - 用例：`session_state` 3 条（计数不刷新时间、计划进度一行、超限保未决问题）、
    `system_prompt` 1 条（只有自动字段时引导仍在）、`tools` 2 条（收尾摘要、失败回读 + 示例）。
- **2026-12-11 审计修复（S2 补 ④，P1 ×3 + R2/R5 补齐）**：上一版 R1–R6 只让"提醒"落到了
  Run 边界与工具结果上，但**读改写的并发、读不了时按空状态写回、过时判定不自走**三处
  仍会丢账或报假状态。这一轮逐条修：
  - **P1-1 并发读改写**：状态文件原来"读整篇 → 改一处 → 整篇写"，工具写、Run 收尾的
    沉淀与计数、`load_skill` 的自动记录各来一遍，后写的把先写的整份覆盖；而且所有写入
    共用同一个 `.json.tmp`。现在：按会话一把锁（`lock_for`，按状态文件路径分），落盘
    走唯一的 `mutate` / `mutate_locked`；临时文件每次唯一（`<id>.json.<uuid>.tmp`）。
    Run 收尾的"沉淀 + 计数"合并成**一次**读改写（`runs::record_finish_in_session_state`）。
    锁用 `std::sync::Mutex` 而不是 `tokio` 的：收尾是在运行时线程里同步调用的，
    `blocking_lock()` 在那会 panic（实测）；异步工具侧先 `try_lock`，拿不到就让出线程。
  - **P1-2 读不了 ≠ 空**：`read()` 拆成 `load() -> Loaded{Missing, Ok, Unreadable}`。
    文件在但读不了（权限 / I/O / 坏 JSON）时**不写**（`STATE_READ_FAILED`），工具会把
    原因和"这次没有覆盖它"交给模型；`GET /state` 如实回 `readError`，客户端抛
    `AiSessionStateUnreadable`，右侧栏画"不可用 + 原因"，不再画成"还没开始记录"。
  - **R5 补齐**：`load_skill` 改用 `save_keeping_time` 的语义（`mutate(touch_time=false)`），
    只加载 Skill 不再顶新内容时间；状态卡改成有状态组件，带一个**只在还有余量时**
    装上的每分钟重算定时器 —— 页面静置跨过两小时，`doing` 自己变成"可能过时"，
    「更新于」也自己往前走。
  - **R2 补齐**：最后一张工具卡之后直接收口、以及**一跑根本没调工具**这两条路原来
    模型一行计划都看不到。现在收尾时若本轮没给模型看过当前计划，就在正文末尾补一句
    `（会话状态里的计划：…）`（同时给用户看）；挂了 `doing` 还会明说"做完就改 done"。
    已经有提问卡（`ask_user_follow_up`）时不补，问题必须仍在回复最后。
    落库块里带着这句"回执"，历史回填时（`replayed_tool_content`）把它换成
    "上一轮工具执行时的…"，不让它贴着一个旧结果冒充刚发生。
  - **验收**：`cargo test --lib` 1009 条；`api_test` 207 条（新增 3 条执行器端到端：
    工具结果里真的带了进度、没调工具的一跑在结尾报计划、已经报过同一份就不重复 +
    并发读改写不丢账 + 读不了拒绝覆盖）；`flutter test test/ai_home_test.dart` 53 条
    （新增"静置跨过两小时自己变过时"与"读不了时报错"）。
- **2026-12-13 主动性改造（S2 补 ⑤ + 提问口径 v95）**：用户报两个现象 ——
  "AI 更新会话状态不积极"、"实时提问卡只有在生成角色卡流程才主动调用"。
  - **会话状态（R7）**：状态是否被维护，之前只靠"模型想起来"。
    ① 系统提示「会话状态」段的引导整 Run **只渲染一次**，模型一开始调工具就只盯工具结果；
    ② 唯一的本轮内催促（R2 的计划进度回执）在**没有计划**时是空串，新会话正好落在它
    管不到的那一段，一次提醒都收不到；③ 工具描述只写"什么时候写"，没写"不写的后果"。
    现在：引导改成必须执行的动作（开工第一件事建任务与 3~7 步计划、做完一步立刻改
    done、卡住改 blocked、不要攒到最后一次写）；「开工顺序」新增"两步以上的任务先建计划"
    （只在真的下发 `session_state` 的一端出现，手机没有）；`session_state` 工具描述列清
    五个必须写的时机；执行器新增 `kickoff_nudge` —— 会话还没有任务与计划时，成功工具
    结果后面附一行催促（先写任务与计划 / 方向没定就先开提问卡），一跑最多 3 次，
    写过状态之后以**磁盘**为准重算，不拿 Run 开头的快照当事实。
  - **实时提问卡（R8）**：第 9.1 条原来写的是**阈值制**"不问是常态，三项自评都过才许问"，
    而第 25 条（角色卡逐部位确认）硬性要求开卡 —— 模型只在那条被明确命令的流程里问。
    现在 9.1 改成"**该问就问**"：动手前有**两种以上都说得通**的做法就先开一张卡一次问全
    （≤5 题），**只有**"只有一种合理做法"或"用户已经点名"才不问；保留"先查再问、
    不重复问、答案没来按没答处理"三条纪律。`ask_user_question` 的工具描述同步改。
  - `PROMPT_VERSION` v94 → v95（系统提示与工具描述都变了，`run_kit` 签名跟着动）。
  - 用例：`executor/tests.rs` 1 条（催促的四个分支 + 一跑上限）、`api_test` 1 条
    （新会话第一次工具结果后面真的带催促，且不进用户正文）、`system_prompt/tests.rs`
    开工引导与「开工顺序」断言、`run_kit` 与 `/api/ai/run-kit` 版本断言。
- **2026-12-13 同日的两处补漏（v97）**：v95 只解决了"开工不建计划"，"建完不管"和"不按顺序开工"
  都还在。
  - **计划跨 Run 没动（P1 后半段）**：现场那份计划写完停在 4/5，之后三个 Run 一次没改，
    最后几轮回复还在念"4/5 完成 / 5.[待办]"，而任务早已从"审读"漂到"改画风卡"。提示词里
    "做完一步立刻改状态"写了也没人执行 —— 所以判据改成磁盘事实：Run 开头数一遍
    "状态文件写完之后启动过几个 Run"（`ai_runs.started_at` 与状态 `updated_at` 比到秒，
    **不含本跑**），过 `STALE_PLAN_RUNS = 1` 且计划里还有没做完的步骤，就在成功工具结果后面
    附一行 `stale_plan_nudge`（点名当前任务文本与剩余步数，一跑最多 2 次；这一跑写过状态就不算陈旧）。
    收尾补计划那一句也写明"这份计划已经 N 跑没再更新过、任务文本还停在「…」"—— 界面上的
    「4/5 完成」不再看着像最新进度。
  - **画风卡开工顺序（P3）**：现场五六个回合都从空白拼提示词，直到用户骂了才第一次
    `search_style_cards → view_card_examples → search_prompts(2387)` 拿示例底稿做同构填空。
    这条顺序以前只落在长期记忆里（而且还因为超长没写进去），系统提示与 skill 都没有。
    现在第 18 条写死四步并给出反例，`skills/builtin/prompt-engine/SKILL.md` 开头新增
    `OPENING SEQUENCE (开工顺序)`（skill `version: 2`）；两边都要有 —— skill 要 `load_skill`
    之后才读得到。
  - `PROMPT_VERSION` v96 → v97（系统提示与 run-kit 签名跟着动）。
  - 用例：`executor/tests.rs` 3 条（陈旧回执的分支与上限、收尾那句把陈旧说出来、按库里的
    `started_at` 数陈旧度且扣掉本跑）、`nsfw_prompt/tests.rs` 1 条（四步顺序与反例都在）、
    `run_kit` 版本断言。lib 1070 passed / 0 failed。
- **2026-12-23 收尾计划脚注移除**：现场交付的 MOSS 封面 JSON 本身合法，但执行器收尾又把
  `（会话状态里的计划：…）` 拼进助手正文（`sink.push_text` → `ai_messages.text` / text 块），
  整条回复因此不是合法 JSON；历史回放还把这段宿主文字当成模型上一轮的输出，模型每轮都
  以为是自己没删干净。现在收尾不再补这段脚注；计划进度只走工具结果回执与右侧状态卡。
  用例：`api_test/ai_executor.rs` 的「没调工具的一跑不再补计划」与「裸 JSON 原样落库」。
- **2026-12-23 长期记忆审核规则**：只收实测 / 偏好两档，推测退役（写 `session_state`）；
  `ai::memory_audit` 在写入前真查库（实测证据指针 / 偏好用户原话）；
  `memory-meta.json` 记来源与确认状态（不进提示词）；`GET /api/ai/memory` 多 `review[]`，
  界面加「待复核」与「确认 / 删掉」；`POST /api/ai/memory/confirm`；AI 不能
  `supersedes` 用户确认过的条目（`MEMORY_PROTECTED`）；手机 `remember` 同一条路。
  `PROMPT_VERSION` v109 → v110；用例：`memory/tests.rs`、`memory_audit/tests.rs`、
  `tools/tests.rs` 的 `remember_只收实测与偏好_证据要真查库`、`api_test/ai_run_kit.rs` 的
  `memory_review_confirm_and_ai_entry_guard`、Flutter `(a3d)`、Kotlin `remember` 用例。
