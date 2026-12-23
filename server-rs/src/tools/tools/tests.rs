//! `tools` 的单元测试（主体代码在 [`tools`](super) —— 与主体分离）。
//!
//! `use super::*;` 照旧：子模块能看见父模块的私有项，所以用例一行都不用改。

use super::*;

/// T1：`comfy_recent_successes` 必须是**已实现、只读、出厂 ALLOW** 的桌面工具
/// （只读工具出厂即放行，不需要为每次"查询上次成功"确认）。
#[test]
fn comfy_recent_successes_是只读的_allow_工具() {
    assert!(IMPLEMENTED.contains(&"comfy_recent_successes"));
    assert_eq!(default_access("comfy_recent_successes"), "ALLOW");
    assert!(!is_mutating("comfy_recent_successes"));
    assert!(
        crate::tools::desktop_tools::DESKTOP_TOOLS
            .iter()
            .any(|tool| tool.name == "comfy_recent_successes"),
        "目录里必须有它，否则 implemented() 收不到"
    );
}

/// 读侧 `recall_memory`（2026-11-14）：只读、出厂 ALLOW —— 查自己记过什么不该先点批准。
#[test]
fn recall_memory_是只读的_allow_工具() {
    assert!(IMPLEMENTED.contains(&"recall_memory"));
    assert_eq!(default_access("recall_memory"), "ALLOW");
    assert!(!is_mutating("recall_memory"));
    assert!(
        crate::tools::desktop_tools::DESKTOP_TOOLS
            .iter()
            .any(|tool| tool.name == "recall_memory"),
        "目录里必须有它，否则 implemented() 收不到"
    );
}

/// `recall_memory`：系统提示只放最新一截，它是"取回剩下那一半"的唯一入口。
///
/// 判据四条：① 关键词检索（多词取交集）；② 从最新往回翻页 + 翻到头要说清楚；
/// ③ 无命中说人话、不许空着；④ 顺序号与界面「长期记忆」列表的行序一致。
#[test]
fn recall_memory_按关键词与翻页取回被省略的条目() {
    use crate::web::routes::AppState;

    let dir = crate::infra::testpaths::scratch("recall-memory");
    let memory_dir = dir.join("ai");
    std::fs::create_dir_all(&memory_dir).unwrap();
    std::fs::create_dir_all(dir.join("media")).unwrap();
    // 30 条：偶数条是"画风校准"，第 27 条起多一个"光影"
    let lines: Vec<String> = (1..=30)
        .map(|i| {
            let tag = if i % 2 == 0 {
                "画风校准"
            } else {
                "工作流笔记"
            };
            let extra = if i >= 27 { " 光影" } else { "" };
            format!("- [2026-11-14] 第{i:02}条 {tag}{extra}")
        })
        .collect();
    std::fs::write(memory_dir.join("memory.md"), lines.join("\n") + "\n").unwrap();

    let state = AppState::new(
        crate::infra::db::open_memory().unwrap(),
        ":memory:",
        dir.join("media"),
    );

    // 关键词：只回命中的（新的在前），匹配数与顺序号都是真的
    let out = recall_memory(&state, &json!({ "query": "画风" })).unwrap();
    assert_eq!(out.payload["totalEntries"].as_i64(), Some(30));
    assert_eq!(out.payload["matched"].as_i64(), Some(15));
    let first = &out.payload["entries"][0];
    assert_eq!(first["index"].as_i64(), Some(30), "新的在前");
    assert!(first["text"].as_str().unwrap().contains("第30条"));
    assert!(
        !out.content.contains("第29条"),
        "没命中的条目不该混进来：{}",
        out.content
    );
    assert!(out.content.contains("匹配「画风」的有 15 条"));

    // 多词 = 交集（都命中才算）
    let out = recall_memory(&state, &json!({ "query": "画风 光影" })).unwrap();
    assert_eq!(out.payload["matched"].as_i64(), Some(2), "第 28 / 30 条");

    // 无命中：说人话，不许空着
    let out = recall_memory(&state, &json!({ "query": "不存在的词" })).unwrap();
    assert_eq!(out.payload["matched"].as_i64(), Some(0));
    assert!(
        out.content.contains("没有匹配「不存在的词」的记忆"),
        "{}",
        out.content
    );

    // 不带 query：从最新往回翻；offset 接着上一页；到头要说明
    let out = recall_memory(&state, &json!({ "limit": 10 })).unwrap();
    assert_eq!(out.payload["returned"].as_i64(), Some(10));
    assert_eq!(out.payload["hasMore"].as_bool(), Some(true));
    assert_eq!(out.payload["entries"][0]["index"].as_i64(), Some(30));
    assert!(out.content.contains("第 1–10 条"), "{}", out.content);
    let out = recall_memory(&state, &json!({ "limit": 10, "offset": 20 })).unwrap();
    assert_eq!(out.payload["returned"].as_i64(), Some(10));
    assert_eq!(out.payload["hasMore"].as_bool(), Some(false));
    assert!(out.content.contains("这已经是全部了"), "{}", out.content);
    let out = recall_memory(&state, &json!({ "offset": 30 })).unwrap();
    assert_eq!(out.payload["returned"].as_i64(), Some(0));
    assert!(out.content.contains("已经翻到头了"), "{}", out.content);

    // 一次最多 30 条（别让一次调用把整篇 5 万字全灌回上下文）
    let out = recall_memory(&state, &json!({ "limit": 500 })).unwrap();
    assert_eq!(out.payload["returned"].as_i64(), Some(30));

    // 空记忆：如实说，并给下一步
    std::fs::write(memory_dir.join("memory.md"), "").unwrap();
    let out = recall_memory(&state, &json!({})).unwrap();
    assert!(out.content.contains("还是空的"), "{}", out.content);
    assert_eq!(out.payload["totalEntries"].as_i64(), Some(0));

    std::fs::remove_dir_all(dir).ok();
}

/// 2026-12-23：remember 的写入前核对 —— 只收两类，证据 / 用户原话真查库。
#[test]
fn remember_只收实测与偏好_证据要真查库() {
    use crate::web::routes::AppState;

    let dir = crate::infra::testpaths::scratch("remember-audit");
    let _ = std::fs::remove_dir_all(&dir);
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
        .with(|conn| {
            conn.execute(
                "INSERT INTO prompts (id, positive_prompt) VALUES (3458, 'x')",
                [],
            )?;
            conn.execute(
                "INSERT INTO media_assets (id, prompt_id, kind, original_name, stored_name) \
                 VALUES (3434, 3458, 'IMAGE', 'shot.png', 'stored.png')",
                [],
            )?;
            conn.execute("INSERT INTO ai_conversations (id) VALUES ('c1')", [])?;
            conn.execute(
                "INSERT INTO ai_messages (id, conversation_id, seq, role, text) \
                 VALUES ('m1', 'c1', 1, 'user', '以后画幅一律 4:3 带字幕')",
                [],
            )?;
            Ok(())
        })
        .unwrap();

    let memory_file = dir.join("ai").join("memory.md");
    let meta_file = dir.join("ai").join("memory-meta.json");

    let mut session = ToolSession::default();
    // 推测已退役：明确说写到 session_state，不再有"改个 kind 就能写"的路。
    let e = remember(
        &state,
        &json!({"content": "猜的结论", "kind": "hypothesis"}),
        &mut session,
        "c1",
        "r1",
    )
    .unwrap_err();
    assert_eq!(e.code, "MEMORY_HYPOTHESIS_RETIRED");
    assert!(e.message.contains("session_state"), "{}", e.message);

    // 实测证据在库里查不到 → 拒写。
    let e = remember(
        &state,
        &json!({"content": "结论A", "kind": "measured", "evidence": "#999999"}),
        &mut session,
        "c1",
        "r1",
    )
    .unwrap_err();
    assert_eq!(e.code, "MEMORY_EVIDENCE_NOT_FOUND");

    // 偏好原话在用户消息里找不到 → 拒写。
    let e = remember(
        &state,
        &json!({"content": "用户偏好竖幅", "kind": "preference", "evidence": "用户偏好竖幅"}),
        &mut session,
        "c1",
        "r1",
    )
    .unwrap_err();
    assert_eq!(e.code, "MEMORY_PREFERENCE_UNVERIFIED");
    assert!(!memory_file.exists(), "被拒的调用不能写进文件");

    // 实测：证据在库里 → 写入，并带上来源（会话 / Run）。
    let out = remember(
        &state,
        &json!({"content": "结论A", "kind": "measured", "evidence": "shot.png (#3434, promptId 3458)"}),
        &mut session,
        "c1",
        "r1",
    )
    .unwrap();
    assert_eq!(out.payload["written"], 1);
    let text = std::fs::read_to_string(&memory_file).unwrap();
    assert!(text.contains("[实测]"), "{text}");
    let meta: serde_json::Value =
        serde_json::from_str(&std::fs::read_to_string(&meta_file).unwrap()).unwrap();
    assert_eq!(meta["entries"][0]["author"], "ai");
    assert_eq!(meta["entries"][0]["conversationId"], "c1");
    assert_eq!(meta["entries"][0]["runId"], "r1");
    let dto = crate::ai::memory::read_dto(&dir.join("ai"));
    assert_eq!(dto.review.len(), 1);
    assert_eq!(dto.review[0].evidence, "shot.png (#3434, promptId 3458)");

    // 偏好：用户原话对得上 → 写入。
    let out = remember(
        &state,
        &json!({"content": "用户偏好 4:3 画幅", "kind": "preference", "evidence": "画幅一律 4:3"}),
        &mut session,
        "c1",
        "r1",
    )
    .unwrap();
    assert_eq!(out.payload["written"], 1);
    let dto = crate::ai::memory::read_dto(&dir.join("ai"));
    assert_eq!(dto.review.len(), 2);
    assert!(std::fs::read_to_string(&memory_file)
        .unwrap()
        .contains("[偏好]"));

    std::fs::remove_dir_all(&dir).ok();
}

/// `read_history`（2026-12-21）：上下文裁掉早期消息后，按序号 / 关键词取回原文。
///
/// 真库现场：用户说「72 存在服装与姿势冲突，重写」，模型却看不到第 72 条原文，
/// 只能凭 session_state 的标题与记忆重建。这里钉住索引 / 单条 / 区间 / 关键词四条路。
#[test]
fn read_history_按序号与关键词取回早期原文() {
    use crate::web::routes::AppState;

    let dir = crate::infra::testpaths::scratch("read-history");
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
            tx.execute(
                "INSERT INTO ai_messages (id, conversation_id, seq, role, text) \
                 VALUES ('m1', 'c1', 1, 'user', '帮我写 12 份提示词')",
                [],
            )?;
            tx.execute(
                "INSERT INTO ai_messages (id, conversation_id, seq, role, text) \
                 VALUES ('m2', 'c1', 2, 'assistant', '第72条：服装与姿势冲突的原文全文')",
                [],
            )?;
            tx.execute(
                "INSERT INTO ai_messages (id, conversation_id, seq, role, text) \
                 VALUES ('m3', 'c1', 3, 'assistant', '第73条：另一份成品')",
                [],
            )?;
            Ok(())
        })
        .unwrap();

    // 不带参数 → 索引（序号 + 角色 + 开头）
    let index = read_history(&state, "c1", &json!({})).unwrap();
    assert!(index.content.contains("#1 [user]"), "{}", index.content);
    assert!(
        index.content.contains("#2 [assistant]"),
        "{}",
        index.content
    );
    assert_eq!(index.payload["total"], 3);
    assert!(index.content.contains("背景数据"), "{}", index.content);

    // 按序号取回全文
    let single = read_history(&state, "c1", &json!({"seq": 2})).unwrap();
    assert!(
        single.content.contains("服装与姿势冲突的原文全文"),
        "{}",
        single.content
    );
    assert_eq!(single.payload["count"], 1);
    assert_eq!(single.payload["messages"][0]["seq"], 2);

    // 按区间取回
    let range = read_history(
        &state,
        "c1",
        &json!({"fromSeq": 2, "toSeq": 3, "limit": 10}),
    )
    .unwrap();
    assert_eq!(range.payload["count"], 2);
    assert!(range.content.contains("第73条"), "{}", range.content);

    // 按关键词找
    let searched = read_history(&state, "c1", &json!({"query": "服装与姿势"})).unwrap();
    assert_eq!(searched.payload["count"], 1);
    assert!(searched.content.contains("第72条"), "{}", searched.content);

    // 找不到要如实说，并给出下一步
    let none = read_history(&state, "c1", &json!({"query": "不存在的关键词"})).unwrap();
    assert!(none.content.contains("没有找到"), "{}", none.content);
    assert!(none.content.contains("read_history()"), "{}", none.content);
    assert_eq!(none.payload["count"], 0);

    std::fs::remove_dir_all(dir).ok();
}

/// 提问参数校验（2026-12-21）：选择型必须给 2~5 个选项；开放题要显式 `freeTextOnly`；
/// 超长与退化重复（1996 字的循环废话）直接拒，让模型重写而不是原样落库。
#[test]
fn 提问必须给选项_超长与退化重复会被拒() {
    use crate::web::routes::AppState;

    let dir = crate::infra::testpaths::scratch("ask-question-validation");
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

    // 选择型没有给 options → 拒，并告诉模型怎么改
    let missing = question_specs(
        &state,
        &json!({"questions": [{"question": "下一步做哪个？"}]}),
    )
    .unwrap_err();
    assert_eq!(missing.code, "INVALID_ARGUMENT");
    assert!(
        missing.message.contains("2~5 个具体选项") && missing.message.contains("freeTextOnly"),
        "要给出可操作的改法：{}",
        missing.message
    );

    // 只有一个选项也不算选择型
    let one = question_specs(
        &state,
        &json!({"questions": [{"question": "下一步做哪个？", "options": ["继续"]}]}),
    )
    .unwrap_err();
    assert_eq!(one.code, "INVALID_ARGUMENT");
    assert!(one.message.contains("现在 1 个"));

    // 开放题：显式 freeTextOnly 才能不给 options
    let open = question_specs(
        &state,
        &json!({"questions": [{"question": "你想把成品给谁看？", "freeTextOnly": true}]}),
    )
    .unwrap();
    assert!(open[0].options.is_empty());

    // 开放题又给选项 → 语义矛盾，拒
    let mixed = question_specs(
        &state,
        &json!({"questions": [{
            "question": "你想把成品给谁看？",
            "freeTextOnly": true,
            "options": ["自己", "朋友"]
        }]}),
    )
    .unwrap_err();
    assert_eq!(mixed.code, "INVALID_ARGUMENT");

    // 正常的 2~5 个选项照常通过（单问快捷写法与 questions[] 都走同一条校验）
    let ok = question_specs(
        &state,
        &json!({"question": "选哪个尺寸？", "options": ["1024×1024", "1536×1024"]}),
    )
    .unwrap();
    assert_eq!(ok.len(), 1);
    assert_eq!(ok[0].options.len(), 2);

    // 超过 5 个选项 → 拒，不静默截断
    let too_many = question_specs(
        &state,
        &json!({"question": "选哪个？", "options": ["a","b","c","d","e","f"]}),
    )
    .unwrap_err();
    assert_eq!(too_many.code, "INVALID_ARGUMENT");
    assert!(too_many.message.contains("最多 5 个"));

    // 超长正文 → 拒
    let long = "问".repeat(crate::ai::questions::MAX_QUESTION_CHARS + 1);
    let too_long = question_specs(
        &state,
        &json!({"question": long, "options": ["是", "否"]}),
    )
    .unwrap_err();
    assert_eq!(too_long.code, "INVALID_ARGUMENT");
    assert!(too_long.message.contains("太长"));

    // 退化重复（循环废话）→ 拒
    let degenerate = "谢谢。多谢。好的。行了。收到。".repeat(20);
    let repetitive = question_specs(
        &state,
        &json!({"question": degenerate, "options": ["是", "否"]}),
    )
    .unwrap_err();
    assert_eq!(repetitive.code, "INVALID_ARGUMENT");
    assert!(repetitive.message.contains("重复"));

    std::fs::remove_dir_all(dir).ok();
}

/// 看卡片示例图（2026-11-13）必须是**已实现、只读、出厂 ALLOW** 的桌面工具：
/// 它只读本机库、把缩图交给执行器；看一张示例不该让用户先点一次批准。
#[test]
fn view_card_examples_是只读的_allow_工具() {
    assert!(IMPLEMENTED.contains(&"view_card_examples"));
    assert_eq!(default_access("view_card_examples"), "ALLOW");
    assert!(!is_mutating("view_card_examples"));
    assert!(
        crate::tools::desktop_tools::DESKTOP_TOOLS
            .iter()
            .any(|tool| tool.name == "view_card_examples"),
        "目录里必须有它，否则 implemented() 收不到"
    );
}

#[test]
fn specs_only_include_implemented_tools() {
    let policy = crate::tools::policy::ToolPolicy::new(
        crate::infra::testpaths::scratch("policy-root"),
        crate::tools::policy::ToolPolicyConfig::default(),
    );
    let specs = specs(&policy);
    for spec in &specs {
        assert!(
            IMPLEMENTED.contains(&spec.name.as_str()),
            "{} 没实现却下发了 —— 模型会去调一个必然失败的调用",
            spec.name
        );
        assert!(!spec.description.is_empty());
        assert!(
            spec.parameters.is_object(),
            "{} 的 schema 必须是对象",
            spec.name
        );
        // 工具卡需显示"为什么调用"。schema 中没有该可选字段，
        // 模型就算想写也会被 `additionalProperties:false` 拒掉。
        assert_eq!(
            spec.parameters["properties"]["reason"]["type"], "string",
            "{} 的 schema 少了 reason（工具卡只能显示机器名）",
            spec.name
        );
    }
    assert!(specs.iter().any(|s| s.name == "list_skills"));
    // 看卡片示例图（2026-11-13）：要与卡片查询一起下发，模型才知道能看画面。
    assert!(specs.iter().any(|s| s.name == "view_card_examples"));
    assert!(
        specs.iter().any(|s| s.name == "ask_user_question"),
        "提问闸门已搬，应当下发"
    );
    // 参考图搜索（2026-11-04）：按 Danbooru tag 找真实图、下载成本机附件
    assert!(specs.iter().any(|s| s.name == "reference_image_search"));
    // 联网三件 + 定向查询（P4 第 64 步）：**应当**出现在清单里 ——
    // 系统提示第 17 条点名的那四个工具到这一步才真的下发给模型（在此之前那一节指向
    // 的是模型看不见的工具，等于一句空话）。
    for expected in ["web_search", "web_fetch", "civitai_search", "find_model"] {
        assert!(
            specs.iter().any(|s| s.name == expected),
            "{expected} 应当下发：{:?}",
            specs.iter().map(|s| &s.name).collect::<Vec<_>>()
        );
    }
    // 配方三件（P4 第 67 步）已经实现 → 与桌面那两件一样，必须同时出现在提示词与请求里
    // （在此之前那两条 `absent` 断言是对的：没实现的一律不许下发）
    for expected in [
        "comfy_learn_workflow",
        "comfy_list_recipes",
        "comfy_bind_recipe",
    ] {
        assert!(
            specs.iter().any(|s| s.name == expected),
            "{expected} 应当下发"
        );
    }
    // 2026-10-21：带 TextGenerate 的工作流由 AI 自己写终稿，`positivePrompt` 必须下发给模型，
    // 否则 skill 里写的流程模型根本调不到。
    let submit = specs
        .iter()
        .find(|s| s.name == "comfy_submit")
        .expect("comfy_submit 应当下发");
    assert_eq!(
        submit.parameters["properties"]["positivePrompt"]["type"], "string",
        "comfy_submit 少了 positivePrompt"
    );
}

/// 联网额度是一条**独立的线**（Kotlin `ToolContext.webInWindow` +
/// `ToolPolicyConfig.DEFAULT_MAX_WEB_QUERIES_PER_RUN`）：只认联网类工具、
/// 只在**实际执行成功**之后计数、完成作答时归零。
///
/// 为什么单列一条用例：这份预算的唯一执行点在执行器里按**工具类别**判，
/// 而"哪些工具算联网"那份映射在 `ai_settings` —— 两处一漂移，
/// 系统提示里那句"一次回复最多联网 8 次"就变成空话，**且不会有任何用例变红**。
#[test]
fn 联网额度只认联网类工具且只在成功时计数() {
    let mut session = ToolSession::default();
    assert!(session.has_web_queries_left());

    // 非联网工具不占联网额度（否则一次"搜自己的库"就把联网预算吃掉了）
    session.spend_call("search_prompts");
    session.spend_call("comfy_get_status");
    assert_eq!(session.web_queries_in_window, 0);
    assert_eq!(session.calls_in_window, 2, "总调用额度照旧要记");

    session.spend_call("danbooru_lookup");
    assert_eq!(session.web_queries_in_window, 1);
    // `find_model` 也是 WEB 档（P4 第 64 步）—— 它同样吃这一份额度，
    // 所以"这条工具不吃预算"这种漂移会**静默**发生（`ai_settings::category_of`）
    session.spend_call("find_model");
    assert_eq!(session.web_queries_in_window, 2);

    // 吃到上限 → 预检就该拦（执行器回 QUERY_BUDGET_EXCEEDED）
    for _ in 2..crate::tools::policy::MAX_WEB_QUERIES_PER_RUN {
        session.spend_call("danbooru_lookup");
    }
    assert_eq!(
        session.web_queries_in_window,
        crate::tools::policy::MAX_WEB_QUERIES_PER_RUN
    );
    assert!(!session.has_web_queries_left());

    // 完成作答 → 联网额度也归零（与总调用额度同一档重置）
    session.reset_budget();
    assert!(session.has_web_queries_left());
    assert_eq!(session.web_queries_in_window, 0);
}

/// **命中缓存的那一次不占联网 / ComfyUI 额度**（`tools::tool_cache`）：
/// 那两条额度的语义是"别拿外部服务当轮询器"，而命中缓存时**一次外部请求都没发**。
///
/// 为什么单列一条：这条线一漂移，表现就是"明明没打扰人家，却被告知额度用尽"
/// （模型被限制、界面显示一句 `QUERY_BUDGET_EXCEEDED`），且**不会有其他用例失败**。
#[test]
fn 命中缓存的那一次不占联网与_comfy_额度() {
    let mut session = ToolSession::default();
    session.spend_cached_call("web_search");
    session.spend_cached_call("comfy_get_status");
    assert_eq!(session.web_queries_in_window, 0, "没发请求就不该占联网额度");
    assert_eq!(
        session.comfy_queries_in_window, 0,
        "同上：没问 ComfyUI 就不该占它的额度"
    );
    assert_eq!(
        session.calls, 2,
        "总调用额度照记：命中同样多一轮往返、同样烧上下文"
    );
    assert_eq!(session.calls_in_window, 2);

    // 与"真跑成功"那一档对照：同名的真跑是要占的
    session.spend_call("web_search");
    assert_eq!(session.web_queries_in_window, 1);
}

/// **ComfyUI 查询额度**是另一条独立的线（AIH-036「不许把 ComfyUI 当轮询器」，
/// Kotlin `ToolContext.comfyInWindow` + `DEFAULT_MAX_COMFY_QUERIES_PER_RUN = 9`）。
///
/// 为什么必须有这条用例：系统提示里写着"一次回复最多查 ComfyUI N 次"，
/// 而在 2026-09-25 那次审查里它**是空的**（Rust 执行器只拦了总调用数与联网数）——
/// "提示词里写了、代码里没有"这类缺口只有用例钉得住。
#[test]
fn comfy_查询额度只认_comfy_类工具且只在成功时计数() {
    let mut session = ToolSession::default();
    assert!(session.has_comfy_queries_left());

    // 其它类别不占这份额度（否则"读一个文件"就把 ComfyUI 预算吃掉了）
    session.spend_call("read_file");
    session.spend_call("search_prompts");
    session.spend_call("danbooru_lookup");
    session.spend_call("load_skill");
    assert_eq!(session.comfy_queries_in_window, 0);
    assert_eq!(session.calls_in_window, 4, "总调用额度照旧要记");

    // `comfy_*` 三件查询都算（它们常被用于"再次确认"）
    session.spend_call("comfy_get_status");
    session.spend_call("comfy_list_workflows");
    session.spend_call("comfy_get_run");
    assert_eq!(session.comfy_queries_in_window, 3);
    assert_eq!(
        session.web_queries_in_window, 1,
        "danbooru_lookup 走的是**联网**那份额度，两份额度互不串味"
    );

    for _ in 3..crate::tools::policy::MAX_COMFY_QUERIES_PER_RUN {
        session.spend_call("comfy_get_status");
    }
    assert_eq!(
        session.comfy_queries_in_window,
        crate::tools::policy::MAX_COMFY_QUERIES_PER_RUN
    );
    assert!(!session.has_comfy_queries_left(), "到上限后预检必须拦得住");
    assert!(
        session.has_web_queries_left(),
        "拦住 ComfyUI 那档不该连累联网额度"
    );

    // ★ **提交不算查询**（2026-09-27 活实例实测出来的那条）：
    //   额度用光之后 `comfy_submit` 必须**照样能走** —— 否则"AI 自己搭一份工作流"这条
    //   正路会在最后一步被挡住（当时它侦察花掉 9 次，工作流写好了却提交不出去）。
    assert!(!crate::ai::ai_settings::is_comfy_query("comfy_submit"));
    assert_eq!(
        crate::ai::ai_settings::category_of("comfy_submit"),
        "comfy",
        "界面分组照旧归 comfy"
    );
    let before = session.comfy_queries_in_window;
    let calls_before = session.calls_in_window;
    session.spend_call("comfy_submit");
    assert_eq!(session.comfy_queries_in_window, before, "提交不占这份额度");
    assert_eq!(
        session.calls_in_window,
        calls_before + 1,
        "但总调用额度照旧要记"
    );
    // 同理：`comfy_use_media` / `comfy_make_mask` 是**写**（投放像素/遮罩），也不算"查询"？
    // —— 不，它们**算**（与 Kotlin 的 ToolCategory.COMFY 一致，而且它们会真的碰实例）。
    assert!(crate::ai::ai_settings::is_comfy_query("comfy_use_media"));
    assert!(crate::ai::ai_settings::is_comfy_query("comfy_make_mask"));

    // 完成作答 → 与联网同一档归零
    session.reset_budget();
    assert!(session.has_comfy_queries_left());
    assert_eq!(session.comfy_queries_in_window, 0);
}

/// 自动提交工作流次数按 Run 累计；答题重置只清"窗内查询额度"，
/// 不放宽这条硬上限（否则问一个问题就能继续无人值守地跑）。
#[test]
fn 自动提交额度按次累计且答题重置不放宽() {
    let mut session = ToolSession::default();
    assert!(session.has_auto_submits_left(0), "0 = 不限制，永远有额度");
    assert!(session.has_auto_submits_left(2));
    session.spend_auto_submit();
    assert!(session.has_auto_submits_left(2), "用了 1 次还剩 1 次");
    session.spend_auto_submit();
    assert!(
        !session.has_auto_submits_left(2),
        "用满 2 次之后必须退回询问"
    );
    session.reset_budget();
    assert!(
        !session.has_auto_submits_left(2),
        "答题重置不许把自动提交次数也清零"
    );
}

#[test]
fn missing_arguments_are_reported_not_unwrapped() {
    let err = string_arg(&json!({}), "name").unwrap_err();
    assert_eq!(err.code, "INVALID_ARGUMENT");
    assert!(err.message.contains("name"));
    // 类型不对也算缺（模型给 null / 数字都要挡住）
    assert!(string_arg(&json!({"name": 7}), "name").is_err());
    assert!(string_arg(&json!({"name": null}), "name").is_err());
    assert_eq!(string_arg(&json!({"name": "x"}), "name").unwrap(), "x");
}

#[test]
fn mutating_flags_come_from_the_generated_catalog() {
    assert!(is_mutating("remember"));
    assert!(!is_mutating("list_skills"));
    assert_eq!(default_access("civitai_search"), "ASK");
    assert_eq!(default_access("list_skills"), "ALLOW");
    // 不认识的工具：按最保守的来（ASK）
    assert_eq!(default_access("nope"), "ASK");
    assert!(is_implemented("web_search"));
    assert!(is_implemented("civitai_search"));
    assert!(is_implemented("remember"));
    // 会话状态（S2）：写的是应用自己的会话文件，出厂 allow（与长记忆同档）。
    assert!(is_implemented("session_state"));
    assert_eq!(default_access("session_state"), "ALLOW");
    assert!(is_mutating("session_state"));
}

/// 桌面文件工具五件（P4 第 40 步）：出厂档 / 写标记必须与 Kotlin 逐条一致
/// （档位错了的后果是"删 skill 不问一声"或者"写文件被静默禁掉"）。
#[test]
fn file_tool_defaults_match_the_kotlin_registry() {
    for name in ["list_dir", "read_file", "write_file", "register_skill"] {
        assert!(is_implemented(name), "{name} 应当已实现");
        assert_eq!(default_access(name), "ALLOW", "{name} 的出厂档");
    }
    assert_eq!(default_access("delete_skill"), "ASK", "删 skill 要用户点头");
    assert!(is_mutating("write_file"));
    assert!(is_mutating("register_skill"));
    assert!(is_mutating("delete_skill"));
    assert!(!is_mutating("read_file"));
    assert!(!is_mutating("list_dir"));
    // comfy 查询 / 同步四件（P4 第 41~43 步）
    for name in [
        "comfy_get_run",
        "comfy_get_status",
        "comfy_list_workflows",
        "comfy_load_workflow",
    ] {
        assert!(is_implemented(name), "{name} 应当已实现");
        assert_eq!(default_access(name), "ALLOW", "{name} 的出厂档");
        assert!(!is_mutating(name), "{name} 是只读的");
    }
    // `comfy_sync_history` 会写库 → 出厂 ASK（确认后才执行）
    assert!(is_implemented("comfy_sync_history"));
    assert_eq!(default_access("comfy_sync_history"), "ASK");
    assert!(is_mutating("comfy_sync_history"));
    // `comfy_submit`（P4 第 48 步，R10）：**会烧显卡时间** → 出厂 ASK，一个字都不能松
    assert!(is_implemented("comfy_submit"));
    assert_eq!(
        default_access("comfy_submit"),
        "ASK",
        "提交必须默认要用户批准"
    );
    assert!(is_mutating("comfy_submit"));
    // `comfy_env_report`（本机模型清单对账）：**只读**，出厂 ALLOW ——
    // 它不属于 COMFY 那一类（只扫盘 + 问一次 /object_info），不该吃掉查询预算
    assert!(is_implemented("comfy_env_report"));
    assert_eq!(default_access("comfy_env_report"), "ALLOW");
    assert!(!is_mutating("comfy_env_report"));
    // `comfy_diagnose_workflow`（"对于错误接线要能指出"）：
    // **只读**（读文件 / 读库 / 问一次 /object_info），出厂 ALLOW ——
    // 它是"检查一份图接线是否正确"，不需要每次都等待确认
    assert!(is_implemented("comfy_diagnose_workflow"));
    assert_eq!(default_access("comfy_diagnose_workflow"), "ALLOW");
    assert!(!is_mutating("comfy_diagnose_workflow"));
    // `comfy_find_workflow`（两段式找工作流）：**只读**，出厂 ALLOW ——
    // 它是系统提示第 16 条① 点名的那件（在此之前那句话是空的）
    assert!(is_implemented("comfy_find_workflow"));
    assert_eq!(default_access("comfy_find_workflow"), "ALLOW");
    assert!(!is_mutating("comfy_find_workflow"));
    // `comfy_list_templates`（官方模板，2026-11-07）：**只读本机 site-packages**，
    // 不联网、不写盘 → 出厂 ALLOW。新模型首次使用时 workflows 仍为空，
    // 模板是"这个模型官方怎么跑"的唯一可靠答案，不该每查一次都等批准。
    assert!(is_implemented("comfy_list_templates"));
    assert_eq!(default_access("comfy_list_templates"), "ALLOW");
    assert!(!is_mutating("comfy_list_templates"));
    // 体检两件（P4 第 62 步）：**只报不改** → 出厂 ALLOW、mutating=false
    // （Kotlin 那两条写的都是 `mutating = false, defaultAccess = ToolAccess.ALLOW`）
    for name in ["comfy_check_inputs", "comfy_fit_workflow"] {
        assert!(is_implemented(name), "{name} 应当已实现");
        assert_eq!(default_access(name), "ALLOW", "{name} 的出厂档");
        assert!(!is_mutating(name), "{name} 只报不改");
    }
    // 审核 + 摘拼两件（P4 第 63 步）：同样**只报不改**（摘出来的图是**内联**返回的，
    // 实际落盘需由 write_file 或在 ComfyUI 中完成）→ 出厂 ALLOW、mutating=false
    for name in ["comfy_audit_workflow", "comfy_prune_workflow"] {
        assert!(is_implemented(name), "{name} 应当已实现");
        assert_eq!(default_access(name), "ALLOW", "{name} 的出厂档");
        assert!(!is_mutating(name), "{name} 只报不改");
    }
    // 联网三件 + 定向查询（P4 第 64 步）：**出厂全部 ASK**（查询词会离开本机，
    // 确认后才发送），且全部只读（`download_model` 的写盘路由保持 deny）。
    // 档位改成 ALLOW 的后果是"查询词静默出本机"，界面上不会有任何变化。
    for name in ["web_search", "web_fetch", "civitai_search", "find_model"] {
        assert!(is_implemented(name), "{name} 应当已实现");
        assert_eq!(default_access(name), "ASK", "{name} 的出厂档必须是 ASK");
        assert!(!is_mutating(name), "{name} 是只读的（绝不代下）");
    }
    // 配方三件（P4 第 67 步）：学是**会写本机配方库**的（所以 mutating=true），
    // 但出厂档与 Kotlin 一致是 ALLOW（知识积累不该每一步都等批准）；
    // 列与绑只读（绑**只报不改**：它不提交、不写文件）。
    for name in [
        "comfy_learn_workflow",
        "comfy_list_recipes",
        "comfy_bind_recipe",
    ] {
        assert!(is_implemented(name), "{name} 已经搬过来了");
        assert_eq!(default_access(name), "ALLOW", "{name} 的出厂档");
    }
    assert!(
        is_mutating("comfy_learn_workflow"),
        "学会往本机配方库写一行"
    );
    assert!(!is_mutating("comfy_list_recipes"));
    assert!(!is_mutating("comfy_bind_recipe"), "绑只报不改");
}

/// 设置页那份清单（`implemented`）与下发那份（`catalog`）的差别只有 `deny` 一条。
#[test]
fn deny_hides_a_tool_from_the_model_but_not_from_the_settings_page() {
    let mut config = crate::tools::policy::ToolPolicyConfig::default();
    config.overrides.insert("write_file".into(), "deny".into());
    let policy =
        crate::tools::policy::ToolPolicy::new(std::path::PathBuf::from(r"D:\proj"), config);

    let sent: Vec<&str> = catalog(&policy).iter().map(|t| t.name).collect();
    assert!(
        !sent.contains(&"write_file"),
        "被禁用的工具不该下发给模型：{sent:?}"
    );
    let listed: Vec<&str> = implemented().iter().map(|t| t.name).collect();
    assert!(
        listed.contains(&"write_file"),
        "设置页必须能看见被禁用的工具，否则再也开不回来：{listed:?}"
    );
    // 两份都只含已实现的
    assert_eq!(sent.len() + 1, listed.len());
    assert!(listed.contains(&"read_file") && sent.contains(&"read_file"));
}

#[test]
fn 参数被多包一层时在入口解开() {
    let inner = json!({
        "path": "D:\\proj\\comfyui\\krea2_r2i_run3.json",
        "mode": "overwrite",
        "content": "{\"1\":{\"class_type\":\"VAEDecode\"}}",
    });
    // 见过的最深一层：`{"arguments": "\"{\\\"path\\\":…}\""}`
    let twice = serde_json::to_string(&serde_json::to_string(&inner).unwrap()).unwrap();
    let raw = serde_json::to_string(&json!({ "arguments": twice })).unwrap();
    let fixed = normalize_arguments_text(&raw);
    let parsed: Value = serde_json::from_str(&fixed).unwrap();
    assert_eq!(parsed, inner, "解开之后 path / content 都要回来：{fixed}");

    // 正常参数一个字都不许动（比较值，不比较键序）
    let plain = r#"{"path":"a.md","reason":"先读一下"}"#;
    assert_eq!(
        serde_json::from_str::<Value>(&normalize_arguments_text(plain)).unwrap(),
        serde_json::from_str::<Value>(plain).unwrap()
    );
    // 解不出来就原样返回，别吞成 {}
    let broken = r#"{"arguments":"not json"}"#;
    assert_eq!(normalize_arguments_text(broken), broken);
}

/// 2026-11-12 的现场：模型把整包参数和 `reason` 写在**同一个对象**里。
///
/// 旧判据是"对象只有一个键才解"，这种两个键的对象会被整包放过；紧接着
/// `take_reason` 摘掉 `reason` 并重新序列化，工具层就只看到 `{"arguments": …}` ——
/// 于是 `comfy_submit` 明明收到了 `workflowPath`，却报「要么给 promptId…要么给
/// workflowPath」（同一次 Run 里连报 8 次）。
#[test]
fn 参数被多包一层时带着_reason_也要解开() {
    use crate::tools::tools::normalize_arguments_text;

    // ① 库里的真实形状：`{"arguments":"{\"promptId\":1705}","reason":"…"}`
    let raw = r#"{"arguments":"{\"promptId\":1705}","reason":"最小参数再试一次"}"#;
    let parsed: Value = serde_json::from_str(&normalize_arguments_text(raw)).unwrap();
    assert_eq!(parsed["promptId"], 1705, "promptId 必须回来：{parsed}");
    assert_eq!(
        parsed["reason"], "最小参数再试一次",
        "reason 要跟着解出来的对象一起回去（工具卡标题靠它）：{parsed}"
    );

    // ② 再套一层字符串的写法（`"\"{…}\""`）同样要解开
    let inner = json!({ "workflowPath": "D:\\Comfy-Desktop\\ComfyUI\\krea2 t2i workflow.json" });
    let raw = serde_json::to_string(&json!({
        "arguments": serde_json::to_string(&serde_json::to_string(&inner).unwrap()).unwrap(),
        "reason": "先跑一张试通",
    }))
    .unwrap();
    let parsed: Value = serde_json::from_str(&normalize_arguments_text(&raw)).unwrap();
    assert_eq!(parsed["workflowPath"], inner["workflowPath"]);
    assert_eq!(parsed["reason"], "先跑一张试通");

    // ③ 正常参数里出现 `arguments` 这个**键名**时不许解（工具可能真叫这个名字）
    let legit = r#"{"arguments":"x","path":"a.md"}"#;
    let parsed: Value = serde_json::from_str(&normalize_arguments_text(legit)).unwrap();
    assert_eq!(parsed["path"], "a.md");
    assert_eq!(parsed["arguments"], "x");
}

/// 节点契约查询（`nodes` 一族）走**独立档**：不占"别把 ComfyUI 当轮询器"的 9 次额度。
///
/// 现场（2026-10-25 第二轮）：查了两次节点类型，`comfy_submit` 之前就撞上
/// `QUERY_BUDGET_EXCEEDED` —— 而它问的是 `/object_info` 那份 schema，不是运行状态。
#[test]
fn 节点契约查询不占_comfy_查询额度() {
    use crate::ai::ai_settings::{category_of, is_comfy_query};
    assert_eq!(category_of("nodes"), "comfy", "界面分组照旧归 comfy");
    assert!(!is_comfy_query("nodes"), "schema 查询不该吃那 9 次");
    assert!(!is_comfy_query("nodes_upstream"), "同一族都豁免");
    // 2026-12-11：本机自己的两条节点说明书工具同样只问 schema，不许占那 9 次
    assert!(!is_comfy_query("comfy_describe_node"));
    assert!(!is_comfy_query("comfy_search_nodes"));
    // 真会碰实例状态的查询照旧要占
    assert!(is_comfy_query("comfy_get_status"));
    assert!(is_comfy_query("get_logs"), "日志不是 schema，仍算查询");

    let mut session = ToolSession::default();
    session.spend_call("nodes");
    session.spend_call("nodes");
    assert_eq!(session.comfy_queries_in_window, 0);
    assert_eq!(session.calls_in_window, 2, "总调用额度照记");
}

/// 按设定图逐部位确认（2026-11-04）：`ask_user_question` 必须能把设定图裁成
/// **一条真附件**（题目配图），并让选项图与选项文字一一对齐。
///
/// 为什么这条要在 `question_specs` 这一层钉：裁图发生在**开卡之前**，
/// 出错时不应占用一次额度；且选项图错位会导致"齐刘海"被看成"斜刘海"。
#[test]
fn 带图提问把设定图裁成附件_选项图与文字对齐() {
    use crate::media::attachments;
    use crate::web::routes::AppState;

    let dir = crate::infra::testpaths::scratch(&format!("ask-images-{}", std::process::id()));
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

    // 20×10 的真 PNG（裁左半 = 10×10）
    let mut image = image::RgbImage::new(20, 10);
    for pixel in image.pixels_mut() {
        *pixel = image::Rgb([10, 20, 200]);
    }
    let mut buffer = std::io::Cursor::new(Vec::new());
    image::DynamicImage::ImageRgb8(image)
        .write_to(&mut buffer, image::ImageFormat::Png)
        .unwrap();
    let tmp = attachments::temp_file(&state).unwrap();
    std::fs::write(&tmp, buffer.into_inner()).unwrap();
    let sheet = attachments::save(&state, "设定图.png", &tmp, Some("image/png")).unwrap();

    let args = json!({
        "questions": [{
            "question": "刘海是哪一种？",
            "header": "发型",
            "image": { "attachmentId": sheet.id, "region": "0,0,0.5,1" },
            "options": [
                { "text": "平直覆额的齐刘海", "imageUrl": "https://example.com/bangs.png" },
                "偏分的长斜刘海"
            ]
        }]
    });
    let specs = question_specs(&state, &args).expect("参数应当能解析");
    assert_eq!(specs.len(), 1);
    let spec = &specs[0];
    assert_eq!(spec.options, vec!["平直覆额的齐刘海", "偏分的长斜刘海"]);
    assert_eq!(spec.option_images.len(), 2, "示意图必须与选项一一对齐");
    assert_eq!(spec.option_images[0], "https://example.com/bangs.png");
    assert_eq!(spec.option_images[1], "", "没图的选项留空占位");

    let url = spec.image_url.as_deref().expect("题目要带裁图");
    let crop_id = url
        .strip_prefix("/api/ai/attachments/")
        .and_then(|rest| rest.strip_suffix("/file"))
        .expect("裁图地址必须是附件原址");
    let crop = attachments::get(&state, crop_id).unwrap().unwrap();
    assert_eq!(
        (crop.width, crop.height),
        (Some(10), Some(10)),
        "裁的必须是左半块"
    );
    assert_eq!(crop.name, "问题「刘海是哪一种？」.png");

    // 非 http(s) 的选项图直接报参数错（别把 file:// 之类塞给 <img>）
    let bad = json!({
        "questions": [{
            "question": "刘海？",
            "options": [{ "text": "齐刘海", "imageUrl": "file:///C:/x.png" }]
        }]
    });
    let error = question_specs(&state, &bad).unwrap_err();
    assert_eq!(error.code, "INVALID_ARGUMENT");
    assert!(error.message.contains("http(s)"), "{}", error.message);

    std::fs::remove_dir_all(dir).ok();
}

/// T1：`comfy_recent_successes` 只回 `status='success'` 且 `raw` 非空的行；
/// 能按 task / modelQuery 过滤，按时间倒序，limit 截断；`error` / 空 raw 绝不算"成功过"。
#[test]
fn comfy_recent_successes_只回成功且可按任务与模型族过滤() {
    use crate::web::routes::AppState;

    fn t2i(model: &str) -> serde_json::Value {
        json!({
            "1": {"class_type": "CheckpointLoaderSimple", "inputs": {"ckpt_name": model}},
            "2": {"class_type": "CLIPTextEncode", "inputs": {"text": "a cat", "clip": ["1", 1]}},
            "3": {"class_type": "KSampler", "inputs": {"seed": 1, "model": ["1", 0], "positive": ["2", 0], "negative": ["2", 0], "latent_image": ["4", 0]}},
            "4": {"class_type": "EmptyLatentImage", "inputs": {"width": 512, "height": 512, "batch_size": 1}},
            "5": {"class_type": "VAEDecode", "inputs": {"samples": ["3", 0], "vae": ["1", 2]}},
            "6": {"class_type": "SaveImage", "inputs": {"filename_prefix": "t", "images": ["5", 0]}}
        })
    }
    fn i2i() -> serde_json::Value {
        json!({
            "1": {"class_type": "UNETLoader", "inputs": {"unet_name": "krea2TurboOfficialComfy_krea2TurboInt8.safetensors", "weight_dtype": "default"}},
            "2": {"class_type": "CLIPLoader", "inputs": {"clip_name": "qwen_3_06b_base.safetensors", "type": "krea2"}},
            "3": {"class_type": "LoadImage", "inputs": {"image": "input.png"}},
            "4": {"class_type": "VAEEncode", "inputs": {"pixels": ["3", 0], "vae": ["5", 0]}},
            "5": {"class_type": "VAELoader", "inputs": {"vae_name": "ae.safetensors"}},
            "6": {"class_type": "KSampler", "inputs": {"seed": 2, "model": ["1", 0], "positive": ["7", 0], "negative": ["8", 0], "latent_image": ["4", 0]}},
            "7": {"class_type": "CLIPTextEncode", "inputs": {"text": "x", "clip": ["2", 0]}},
            "8": {"class_type": "CLIPTextEncode", "inputs": {"text": "", "clip": ["2", 0]}},
            "9": {"class_type": "VAEDecode", "inputs": {"samples": ["6", 0], "vae": ["5", 0]}},
            "10": {"class_type": "SaveImage", "inputs": {"filename_prefix": "t", "images": ["9", 0]}}
        })
    }
    fn insert(
        conn: &rusqlite::Connection,
        key: &str,
        status: &str,
        raw: Option<&str>,
        at: &str,
        title: &str,
    ) {
        conn.execute(
            "INSERT INTO capture_runs (run_key, status, title, raw, created_at) \
             VALUES (?1, ?2, ?3, ?4, ?5)",
            rusqlite::params![key, status, title, raw, at],
        )
        .unwrap();
    }

    let dir = crate::infra::testpaths::scratch("recent-successes");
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

    insert(
        &conn,
        "anima-new",
        "success",
        Some(&t2i("silvermoonmixAnimaEvolved_v2329B_int8.safetensors").to_string()),
        "2026-11-08T10:00:00.000Z",
        "anima 10点",
    );
    insert(
        &conn,
        "krea-i2i",
        "success",
        Some(&i2i().to_string()),
        "2026-11-08T11:00:00.000Z",
        "krea 11点",
    );
    insert(
        &conn,
        "anima-old",
        "success",
        Some(&t2i("anima-base-v1.0.safetensors").to_string()),
        "2026-11-08T09:00:00.000Z",
        "anima 9点",
    );
    insert(
        &conn,
        "bad-error",
        "error",
        Some(&t2i("anima-base-v1.0.safetensors").to_string()),
        "2026-11-08T12:00:00.000Z",
        "error 不算",
    );
    insert(
        &conn,
        "no-raw",
        "success",
        None,
        "2026-11-08T13:00:00.000Z",
        "空 raw 不算",
    );

    let state = AppState::new(conn, ":memory:", dir.join("media"));

    // 默认：最近的 3 条 success（error / 空 raw 不进），时间倒序
    let out = comfy_recent_successes(&state, &json!({})).unwrap();
    let items = out.payload["items"].as_array().unwrap();
    assert_eq!(items.len(), 3);
    assert_eq!(items[0]["runKey"], "krea-i2i");
    assert_eq!(items[1]["runKey"], "anima-new");
    assert_eq!(items[2]["runKey"], "anima-old");
    assert_eq!(items[0]["task"], "i2i");
    assert_eq!(items[1]["task"], "t2i");
    // 模型文件名来自 raw 图（analyze 的 slots），排序后第一个是 ae
    assert_eq!(items[0]["models"][0], "ae.safetensors");
    // T6：带回**当前实例**地址（记录本身不区分实例，要人自己核）
    let url = out.payload["instanceUrl"].as_str().unwrap();
    assert!(url.starts_with("http"), "instanceUrl 是个地址：{url}");
    assert!(
        out.content.contains(url) && out.content.contains("不区分实例"),
        "正文要说清这些记录不区分实例：{}",
        out.content
    );

    // task 过滤
    let out = comfy_recent_successes(&state, &json!({"task": "t2i"})).unwrap();
    let items = out.payload["items"].as_array().unwrap();
    assert_eq!(items.len(), 2);
    assert_eq!(items[0]["runKey"], "anima-new");
    assert_eq!(items[1]["runKey"], "anima-old");

    // modelQuery：同族匹配（大小写不敏感）
    let out = comfy_recent_successes(&state, &json!({"modelQuery": "KREA2"})).unwrap();
    let items = out.payload["items"].as_array().unwrap();
    assert_eq!(items.len(), 1);
    assert_eq!(items[0]["runKey"], "krea-i2i");

    // limit 截断
    let out = comfy_recent_successes(&state, &json!({"task": "t2i", "limit": 1})).unwrap();
    assert_eq!(out.payload["items"].as_array().unwrap().len(), 1);
    assert_eq!(out.payload["items"][0]["runKey"], "anima-new");

    // 非法 task 如实报错
    let error = comfy_recent_successes(&state, &json!({"task": "nope"})).unwrap_err();
    assert_eq!(error.code, "INVALID_ARGUMENT");

    std::fs::remove_dir_all(dir).ok();
}

/// 2026-11-13：`comfy_recent_successes` 必须分两组 —— 「应用内提交的」与
/// 「在 ComfyUI 里自己跑的」。只按时间取最近 N 条时，应用刚跑完的那条永远把用户
/// 自己跑的那条挤掉（用户原话："只会查找由应用提交的最近一条"）。
///
/// 另钉一条兜底：老库里的应用提交行 `submitted_by` 还是默认值，但本进程提交过的那几跑
/// （`state.submissions`）也要归到应用那组。
#[test]
fn comfy_recent_successes_按提交方分两组() {
    use crate::web::routes::AppState;

    fn graph(model: &str) -> serde_json::Value {
        json!({
            "1": {"class_type": "CheckpointLoaderSimple", "inputs": {"ckpt_name": model}},
            "2": {"class_type": "CLIPTextEncode", "inputs": {"text": "a cat", "clip": ["1", 1]}},
            "3": {"class_type": "KSampler", "inputs": {"seed": 1, "model": ["1", 0], "positive": ["2", 0], "negative": ["2", 0], "latent_image": ["4", 0]}},
            "4": {"class_type": "EmptyLatentImage", "inputs": {"width": 512, "height": 512, "batch_size": 1}},
            "5": {"class_type": "VAEDecode", "inputs": {"samples": ["3", 0], "vae": ["1", 2]}},
            "6": {"class_type": "SaveImage", "inputs": {"filename_prefix": "t", "images": ["5", 0]}}
        })
    }
    fn insert(conn: &rusqlite::Connection, key: &str, model: &str, at: &str, submitted_by: &str) {
        conn.execute(
            "INSERT INTO capture_runs (run_key, status, title, raw, created_at, submitted_by) \
             VALUES (?1, 'success', ?1, ?2, ?3, ?4)",
            rusqlite::params![key, graph(model).to_string(), at, submitted_by],
        )
        .unwrap();
    }

    let dir = crate::infra::testpaths::scratch("recent-successes-groups");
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

    // 应用刚跑完（最新）、用户在 ComfyUI 里跑的（更早）
    insert(
        &conn,
        "app-new",
        "anima-base.safetensors",
        "2026-11-13T10:05:00.000Z",
        "ComfyHub",
    );
    insert(
        &conn,
        "comfy-user",
        "krea2.safetensors",
        "2026-11-13T10:00:00.000Z",
        "ComfyUI",
    );
    // 老行（列默认值）+ 本进程提交过：按内存里的提交清单归到应用组
    insert(
        &conn,
        "memory-app",
        "anima-base.safetensors",
        "2026-11-13T09:30:00.000Z",
        "ComfyUI",
    );

    let state = AppState::new(conn, ":memory:", dir.join("media"));
    state.submissions.record(json!({
        "promptId": "memory-app",
        "submittedAt": "2026-11-13T09:30:00.000Z",
    }));

    let out = comfy_recent_successes(&state, &json!({})).unwrap();
    let app = out.payload["appItems"].as_array().unwrap();
    let comfy = out.payload["comfyItems"].as_array().unwrap();
    let keys = |list: &[serde_json::Value]| -> Vec<String> {
        list.iter()
            .map(|item| item["runKey"].as_str().unwrap().to_string())
            .collect()
    };
    assert_eq!(keys(app), vec!["app-new", "memory-app"], "{}", out.content);
    assert_eq!(keys(comfy), vec!["comfy-user"], "{}", out.content);
    assert_eq!(app[0]["origin"], "app");
    assert_eq!(comfy[0]["origin"], "comfyui");
    // 2026-11-14：每条都带这一跑自己的参数（只有标题 / 模型名时，AI 分不清
    // "应用上次提交的 overrides"与"用户在 ComfyUI 里自己跑的").
    assert_eq!(app[0]["params"]["sampling"]["3.seed"], "1");
    assert_eq!(
        comfy[0]["params"]["models"]["1.ckpt_name"],
        "krea2.safetensors"
    );
    assert!(
        out.content.contains("3.seed=1"),
        "正文里要能看到那一跑的采样参数：{}",
        out.content
    );
    assert!(
        out.content.contains("【应用内提交】") && out.content.contains("【ComfyUI 里运行的】"),
        "正文要分两组写清楚：{}",
        out.content
    );

    std::fs::remove_dir_all(dir).ok();
}

/// 2026-11-13：结尾提问（`ask_follow_up`）是**非阻塞的变种** ——
/// ① 工具结果要求结束这一轮（`ends_turn`）；② 提问落库为 `blocking=0`；
/// ③ Run 收尾 / 后端重启都**不许**把它清成 expired（用户下次回来还能答）；
/// ④ 作答会回写进消息里的卡（重开会话不能又显示"待回答"）。
#[test]
fn ask_follow_up_是收尾提问_不阻塞也不随_run_失效() {
    use crate::web::routes::AppState;

    let dir = crate::infra::testpaths::scratch("ask-follow-up");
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
            tx.execute(
                "INSERT INTO ai_runs (id, conversation_id, status) VALUES ('r1','c1','running')",
                [],
            )?;
            Ok(())
        })
        .unwrap();

    // 计划里还有一步没做完：结尾提问的工具结果必须**确定性**地带一行摘要，
    // 不依赖用户点不点卡片（2026-12-11 审计 R3）。
    let state_dir = crate::ai::session_state::dir(&dir.join("ai"));
    let mut snapshot = crate::ai::session_state::SessionState::default();
    snapshot.plan = vec![
        crate::ai::session_state::PlanStep {
            step: "定风格".into(),
            status: "done".into(),
        },
        crate::ai::session_state::PlanStep {
            step: "写提示词".into(),
            status: "doing".into(),
        },
    ];
    crate::ai::session_state::save(&state_dir, "c1", &snapshot).unwrap();

    let out = ask_follow_up(
        &state,
        "r1",
        "c1",
        &json!({
            "questions": [
                {"question": "跑哪一份？", "header": "工作流", "options": ["应用内提交的那份", "ComfyUI 里跑的那份"]},
                {"question": "要几张？", "options": ["1", "4"], "multiSelect": true},
            ],
            "submitText": "请按这个继续",
        }),
    )
    .unwrap();
    assert!(out.ends_turn, "结尾提问必须结束这一轮");
    assert!(
        out.content.contains("计划进度：1/2 完成"),
        "收尾必须报计划进度：{}",
        out.content
    );
    assert!(
        out.content.contains("还有 1 步没标完成") && out.content.contains("[进行中] 写提示词"),
        "未完成的步骤要逐条点名：{}",
        out.content
    );
    assert_eq!(out.payload["pending"], true);
    assert_eq!(out.payload["submitText"], "请按这个继续");
    assert_eq!(out.payload["askedAll"].as_array().unwrap().len(), 2);

    let row: (i64, String) = state
        .with(|conn| {
            Ok(conn.query_row(
                "SELECT blocking, status FROM ai_questions WHERE run_id = 'r1' \
                  ORDER BY card_index LIMIT 1",
                [],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )?)
        })
        .unwrap();
    assert_eq!(row.0, 0, "结尾提问不是阻塞式");
    assert_eq!(row.1, "pending");

    // Run 收尾与后端重启只清阻塞式那批
    crate::ai::questions::finalize_run(&state, "r1", "expired").unwrap();
    crate::ai::questions::expire_stale(&state).unwrap();
    let status: String = state
        .with(|conn| {
            Ok(conn.query_row(
                "SELECT status FROM ai_questions WHERE run_id = 'r1' ORDER BY card_index LIMIT 1",
                [],
                |row| row.get(0),
            )?)
        })
        .unwrap();
    assert_eq!(status, "pending", "结尾提问要留到用户下次回来作答");
    let pending = state.with(crate::ai::questions::list_pending).unwrap();
    assert!(pending.is_empty(), "结尾提问不进「有人等着」总览");

    // 作答回写进消息里的卡：先造一条与真库同形的 tool_result 块
    let question_id: String = state
        .with(|conn| {
            Ok(conn.query_row(
                "SELECT question_id FROM ai_questions WHERE run_id = 'r1' ORDER BY card_index LIMIT 1",
                [],
                |row| row.get(0),
            )?)
        })
        .unwrap();
    let part_payload = json!({
        "name": "ask_follow_up",
        "ok": true,
        "askedAll": [{
            "questionId": question_id,
            "question": "跑哪一份？",
            "options": ["应用内提交的那份", "ComfyUI 里跑的那份"],
            "answered": false,
        }],
    });
    state
        .write(|tx| {
            tx.execute(
                "INSERT INTO ai_messages (id, conversation_id, role) VALUES ('m1','c1','assistant')",
                [],
            )?;
            tx.execute(
                "INSERT INTO ai_message_parts (message_id, ordinal, type, text, tool_call_id, json_payload) \
                 VALUES ('m1', 0, 'tool_result', '', 'call-1', ?1)",
                rusqlite::params![part_payload.to_string()],
            )?;
            Ok(())
        })
        .unwrap();
    let accepted = crate::ai::questions::record_answer(
        &state,
        &question_id,
        &crate::ai::questions::Answer {
            answer: "应用内提交的那份".into(),
            option_index: Some(0),
            option_indexes: Vec::new(),
        },
    )
    .unwrap();
    assert!(accepted);
    let payload_text: String = state
        .with(|conn| {
            Ok(conn.query_row(
                "SELECT json_payload FROM ai_message_parts WHERE message_id = 'm1'",
                [],
                |row| row.get(0),
            )?)
        })
        .unwrap();
    let payload: serde_json::Value = serde_json::from_str(&payload_text).unwrap();
    assert_eq!(payload["askedAll"][0]["answered"], true);
    assert_eq!(payload["askedAll"][0]["answer"], "应用内提交的那份");

    std::fs::remove_dir_all(dir).ok();
}

/// 写会话状态失败时，错误里必须带**磁盘上的当前状态**与一条**合法示例**。
///
/// 2026-12-11 审计 R4 的现场：模型把 `status` 写成 `in_progress`，报错之后整场会话
/// 再没写过状态。只回一句"只能 pending/doing/done/blocked"没有下一步的抓手。
#[test]
fn 写会话状态失败时回读当前状态并给合法示例() {
    use crate::web::routes::AppState;

    // 这几条工具都走会话锁（`session_state::mutate`），要一个运行时才 await 得起来。
    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    rt.block_on(async {
    let dir = crate::infra::testpaths::scratch("state-write-failure");
    std::fs::create_dir_all(dir.join("media")).unwrap();
    let conn = crate::infra::db::open_memory().unwrap();
    let state = AppState::new(conn, ":memory:", dir.join("media"));

    let state_dir = crate::ai::session_state::dir(&dir.join("ai"));
    let mut snapshot = crate::ai::session_state::SessionState::default();
    snapshot.task = "旧任务：整理风格".into();
    snapshot.plan = vec![crate::ai::session_state::PlanStep {
        step: "读出参考图".into(),
        status: "done".into(),
    }];
    crate::ai::session_state::save(&state_dir, "c1", &snapshot).unwrap();

    let failure = session_state_tool(
        &state,
        "c1",
        &json!({
            "action": "update",
            "plan": [{"step": "写提示词", "status": "in_progress"}],
        }),
        &mut ToolSession::default(),
    )
    .await
    .unwrap_err();
    assert_eq!(failure.code, "INVALID_ARGUMENT");
    assert!(
        failure.message.contains("当前任务：旧任务：整理风格"),
        "要回读磁盘上的当前状态：{}",
        failure.message
    );
    assert!(
        failure.message.contains("1. [已完成] 读出参考图"),
        "回读要包含计划：{}",
        failure.message
    );
    assert!(
        failure.message.contains("合法写法示例")
            && failure.message.contains("\"status\":\"doing\""),
        "要给一条能直接照着改的合法示例：{}",
        failure.message
    );

    // 失败的写入不许落盘（当前状态还是旧的那份）。
    let (after, _) = crate::ai::session_state::read(&state_dir, "c1");
    assert_eq!(after.plan.len(), 1);
    assert_eq!(after.plan[0].status, "done");

    std::fs::remove_dir_all(dir).ok();
    });
}

/// 状态文件**读不了**时：不许当成空状态写回去，也不许谎报"已更新"。
///
/// 2026-12-11 审计 P1-2：以前坏文件按空状态处理，下一次 `update` 就用空状态整篇
/// 覆盖 —— 一瞬间的坏文件等于把整场会话的 task / plan / facts 全清掉。
#[test]
fn 状态文件读不了时拒绝覆盖并如实报错() {
    use crate::web::routes::AppState;

    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    rt.block_on(async {
        let dir = crate::infra::testpaths::scratch("state-unreadable");
        std::fs::create_dir_all(dir.join("media")).unwrap();
        let state = AppState::new(
            crate::infra::db::open_memory().unwrap(),
            ":memory:",
            dir.join("media"),
        );
        let state_dir = crate::ai::session_state::dir(&dir.join("ai"));
        std::fs::create_dir_all(&state_dir).unwrap();
        let path = state_dir.join("c1.json");
        std::fs::write(&path, "{不是 JSON").unwrap();

        let failure = session_state_tool(
            &state,
            "c1",
            &json!({"action": "update", "task": "新的任务"}),
            &mut ToolSession::default(),
        )
        .await
        .unwrap_err();
        assert_eq!(failure.code, "STATE_READ_FAILED", "{}", failure.message);
        assert!(
            failure.message.contains("没有生效")
                && failure.message.contains("一个字节都没动"),
            "要明说这次没有覆盖它：{}",
            failure.message
        );
        assert_eq!(
            std::fs::read_to_string(&path).unwrap(),
            "{不是 JSON",
            "读不了的坏文件不许被空状态覆盖"
        );

        // 读也一样：如实说"读不了"，而不是让模型以为状态是空的。
        let read = session_state_tool(
            &state,
            "c1",
            &json!({"action": "read"}),
            &mut ToolSession::default(),
        )
        .await
        .unwrap();
        assert!(
            read.content.contains("读不了") && read.content.contains("不代表状态是空的"),
            "{}",
            read.content
        );
        assert_eq!(read.payload["readable"], json!(false));

        std::fs::remove_dir_all(dir).ok();
    });
}

/// 一个会话被两个写入者同时改（工具写 plan + 收尾记计数），**两边的改动都要在**。
///
/// 2026-12-11 审计 P1-1：以前各自"读整篇 → 改一处 → 整篇写"，后写的把先写的盖掉；
/// 而且所有写入共用同一个 `.json.tmp`，并发时还会互相踩临时文件。
/// 现在按会话串行化读改写，临时文件每次唯一 —— 这条用例钉的是"不丢账"。
#[test]
fn 同会话并发写入不会互相覆盖() {
    let dir = crate::infra::testpaths::scratch("state-concurrent");
    let state_dir = crate::ai::session_state::dir(&dir);
    let mut seed = crate::ai::session_state::SessionState::default();
    seed.task = "把发色调成冷银".into();
    crate::ai::session_state::save(&state_dir, "c1", &seed).unwrap();
    let before = crate::ai::session_state::read(&state_dir, "c1").0.updated_at;

    let rt = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(4)
        .enable_all()
        .build()
        .unwrap();
    rt.block_on(async {
        let mut handles = Vec::new();
        for _ in 0..16 {
            let dir = state_dir.clone();
            handles.push(tokio::spawn(async move {
                crate::ai::session_state::mutate(
                    &dir,
                    "c1",
                    false,
                    |current| {
                        crate::ai::session_state::bump_counter(current, "runs", 1);
                        crate::ai::session_state::remember_loaded_skill(
                            current,
                            "anima-prompt",
                            "3f5c04eb06a716a1",
                            "2026-12-11T10:00:00Z",
                        );
                        Ok(())
                    },
                )
                .await
            }));
        }
        for handle in handles {
            handle.await.unwrap().unwrap();
        }
        // 同时一路改内容（会刷新 updatedAt），一路记计数（不许刷新）。
        let dir = state_dir.clone();
        crate::ai::session_state::mutate(&dir, "c1", true, |current| {
            current.open_questions = vec!["要不要 NSFW".into()];
            Ok(())
        })
        .await
        .unwrap();
    });

    let (after, warning) = crate::ai::session_state::read(&state_dir, "c1");
    assert!(warning.is_none(), "{warning:?}");
    assert_eq!(after.task, "把发色调成冷银", "并发的计数写入不许吞掉任务");
    assert_eq!(after.counters.get("runs"), Some(&16), "16 次 +1 一次都不能丢");
    assert_eq!(after.loaded_skills.len(), 1, "同名只会有一条");
    assert_eq!(after.open_questions, vec!["要不要 NSFW".to_string()]);
    assert!(
        after.updated_at >= before,
        "内容写入要刷新时间：{} / {}",
        before,
        after.updated_at
    );
    let leftover = std::fs::read_dir(&state_dir)
        .unwrap()
        .filter_map(|entry| entry.ok())
        .any(|entry| entry.path().extension().is_some_and(|ext| ext == "tmp"));
    assert!(!leftover, "并发写入不许留下临时文件");
    std::fs::remove_dir_all(dir).ok();
}

/// 真库里的 `capture_runs.raw` 是**整条 `/history` 条目**（`{"prompt":[…], "outputs":…}`），
/// 不是裸节点图 —— 只认裸图的实现会在真库上"一条都扫不出来"（不报错）。
///
/// 2026-11-09 抽查真库抓到的：`raw` 顶层键是 `prompt` / `outputs` / `status` / `meta`。
#[test]
fn comfy_recent_successes_认得真库里的_history_形状() {
    use crate::web::routes::AppState;

    let graph = json!({
        "1": {"class_type": "CheckpointLoaderSimple", "inputs": {"ckpt_name": "anima-base-v1.0.safetensors"}},
        "6": {"class_type": "CLIPTextEncode", "inputs": {"text": "a cat", "clip": ["1", 1]}},
        "3": {"class_type": "KSampler", "inputs": {"seed": 1, "model": ["1", 0], "positive": ["6", 0], "latent_image": ["7", 0]}},
        "7": {"class_type": "EmptyLatentImage", "inputs": {"width": 512, "height": 512, "batch_size": 1}},
        "9": {"class_type": "SaveImage", "inputs": {"images": ["3", 0], "filename_prefix": "t"}}
    });
    let history_row = json!({
        "prompt": [7, "real-prompt-id", graph, {"client_id": "x"}, ["9"]],
        "outputs": { "9": { "images": [{ "filename": "unit.png" }] } },
        "status": { "status_str": "success", "completed": true }
    })
    .to_string();

    let dir = crate::infra::testpaths::scratch("recent-successes-history-shape");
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
    conn.execute(
        "INSERT INTO prompts (id, title, positive_prompt, source) VALUES (7, '真库形状', 'x', 'ComfyUI')",
        [],
    )
    .unwrap();
    conn.execute(
        "INSERT INTO capture_runs (run_key, status, title, raw, created_at, prompt_id) \
         VALUES ('history-shape', 'success', '真库形状', ?1, '2026-11-09T00:00:00.000Z', 7)",
        rusqlite::params![history_row],
    )
    .unwrap();

    let state = AppState::new(conn, ":memory:", dir.join("media"));
    let out = comfy_recent_successes(&state, &json!({"task": "t2i"})).unwrap();
    let items = out.payload["items"].as_array().unwrap();
    assert_eq!(
        items.len(),
        1,
        "history 形状的 raw 要被认出来：{}",
        out.content
    );
    assert_eq!(items[0]["runKey"], "history-shape");
    assert_eq!(items[0]["promptId"], 7);
    assert_eq!(items[0]["models"][0], "anima-base-v1.0.safetensors");
    // history 形状同样要读出参数（别只在裸图上有效）
    assert_eq!(items[0]["params"]["sampling"]["3.seed"], "1");

    std::fs::remove_dir_all(dir).ok();
}

/// 2026-11-14：`comfy_get_run` 必须带回**那一跑真实用的参数**，而不是只有状态。
///
/// 现场（用户原话："AI 非常固执地只认用软件内最近提交的工作流的参数，完全不理 ComfyUI 里
/// 最新跑通的工作流参数"）：用户在 ComfyUI 里自己跑的是 tanihara 0.8 / 增强器开，
/// 应用上次提交的是 0.45 / 关；`comfy_get_run` 只回状态与产物数，AI 就照抄了后者。
///
/// 这里钉四件事：① 参数从 raw 图里读出来（采样 / 开关 / 提示词节点）；
/// ② 正文与 JSON 说同一件事；③ `includeGraph=true` 才带 `raw`；
/// ④ 没有 raw 时如实说"读不出"，不许拿别的运行顶上。
#[test]
fn comfy_get_run_带回那一跑的真实参数() {
    use crate::web::routes::AppState;

    let graph = json!({
        "3": {"class_type": "KSampler", "inputs": {"seed": 42, "steps": 8, "cfg": 1.0}},
        "5": {"class_type": "ComfyUI-Krea2T-Enhancer", "inputs": {"enabled": true, "strength": 1.25}},
        "6": {"class_type": "CLIPTextEncode", "inputs": {"text": "a lakeshore"}},
        "9": {"class_type": "SaveImage", "inputs": {"images": ["3", 0]}}
    });

    let dir = crate::infra::testpaths::scratch("get-run-params");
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
    conn.execute(
        "INSERT INTO prompts (id, title, positive_prompt, source) VALUES (12, 'test', 'a lakeshore', 'ComfyUI')",
        [],
    )
    .unwrap();
    conn.execute(
        "INSERT INTO capture_runs (run_key, status, title, raw, created_at, prompt_id) \
         VALUES ('run-1', 'success', 'test · seed 42', ?1, '2026-11-14T03:41:53.000Z', 12)",
        rusqlite::params![graph.to_string()],
    )
    .unwrap();
    conn.execute(
        "INSERT INTO capture_runs (run_key, status, title, raw, created_at) \
         VALUES ('run-no-raw', 'success', '老记录', NULL, '2026-11-13T00:00:00.000Z')",
        [],
    )
    .unwrap();
    let state = AppState::new(conn, ":memory:", dir.join("media"));

    let out = comfy_get_run(&state, &json!({"runKey": "run-1"})).unwrap();
    assert_eq!(out.payload["params"]["sampling"]["3.steps"], "8");
    assert_eq!(out.payload["params"]["sampling"]["3.seed"], "42");
    assert_eq!(out.payload["params"]["others"]["5.enabled"], "true");
    assert_eq!(out.payload["params"]["others"]["5.strength"], "1.25");
    assert_eq!(out.payload["params"]["prompts"][0]["key"], "6.text");
    assert!(
        out.content.contains("5.enabled=true") && out.content.contains("6.text"),
        "正文要把参数写出来：{}",
        out.content
    );
    assert!(
        out.content.contains("不是应用上次提交的那份"),
        "正文要说清参数来源：{}",
        out.content
    );
    assert!(
        out.payload.get("raw").is_none(),
        "没开 includeGraph 时不该带整张图"
    );

    // 数字 promptId 也认（与 run_key 等价）
    let out = comfy_get_run(&state, &json!({"runKey": "12"})).unwrap();
    assert_eq!(out.payload["runKey"], "run-1");

    // includeGraph=true 才带 raw，且能直接传给体检工具
    let out = comfy_get_run(&state, &json!({"runKey": "run-1", "includeGraph": true})).unwrap();
    assert_eq!(out.payload["raw"]["3"]["class_type"], "KSampler");
    assert!(out.content.contains("includeGraph") || out.content.contains("raw"));

    // 没有 raw：如实说，不编参数
    let out = comfy_get_run(&state, &json!({"runKey": "run-no-raw"})).unwrap();
    assert!(out.payload.get("params").is_none(), "{}", out.payload);
    assert!(
        out.content.contains("读不出当时用的参数"),
        "没有 raw 时要如实说：{}",
        out.content
    );

    std::fs::remove_dir_all(dir).ok();
}

/// 常规预设的 AI 编辑（2026-11-15）：
///   * `save_prompt` 新建的一定是**解锁**的（AI 自己写的，后续还能改）；
///   * `update_prompt` 遇到锁定条目返回 `PRESET_LOCKED`，一个字都不改；
///   * 解锁条目改正文时，没传的字段（参数 / 标签 / 收藏）保持原样。
#[test]
fn update_prompt_refuses_locked_and_updates_unlocked_without_clearing_fields() {
    use crate::web::routes::AppState;

    let dir = crate::infra::testpaths::scratch("prompt-ai-lock");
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
            tx.execute(
                "INSERT INTO prompts (id, title, kind, positive_prompt, steps, favorite, locked)
                 VALUES (1, '用户预设', 'IMAGE', 'locked prompt', 20, 1, 1)",
                [],
            )?;
            tx.execute(
                "INSERT INTO prompts (id, title, kind, positive_prompt, steps, favorite, locked)
                 VALUES (2, '已解锁', 'IMAGE', 'unlocked prompt', 30, 1, 0)",
                [],
            )?;
            Ok(())
        })
        .unwrap();

    let refused = update_prompt(
        &state,
        &json!({"id": 1, "positivePrompt": "被 AI 改掉了"}),
    )
    .unwrap_err();
    assert_eq!(refused.code, "PRESET_LOCKED");
    let still: String = state
        .with(|conn| {
            conn.query_row("SELECT positive_prompt FROM prompts WHERE id=1", [], |r| {
                r.get(0)
            })
        })
        .unwrap();
    assert_eq!(still, "locked prompt", "锁定条目一个字都不能改");

    update_prompt(
        &state,
        &json!({"id": 2, "positivePrompt": "AI 改好的正文"}),
    )
    .unwrap();
    let (text, steps, favorite, locked): (String, i64, i64, i64) = state
        .with(|conn| {
            conn.query_row(
                "SELECT positive_prompt, steps, favorite, locked FROM prompts WHERE id=2",
                [],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
            )
        })
        .unwrap();
    assert_eq!(text, "AI 改好的正文");
    assert_eq!(steps, 30, "没传的参数要保留");
    assert_eq!(favorite, 1, "没传的收藏要保留");
    assert_eq!(locked, 0, "工具不许反过来把锁关上 / 打开");

    let created = save_prompt(
        &state,
        &json!({"title": "AI 新建", "positivePrompt": "a new preset"}),
    )
    .unwrap();
    assert_eq!(created.payload["locked"], false, "AI 新建的预设默认解锁");
    let new_id = created.payload["id"].as_i64().unwrap();
    let locked: i64 = state
        .with(|conn| {
            conn.query_row(
                "SELECT locked FROM prompts WHERE id=?1",
                rusqlite::params![new_id],
                |r| r.get(0),
            )
        })
        .unwrap();
    assert_eq!(locked, 0);

    std::fs::remove_dir_all(dir).ok();
}

/// 预设的「关联产物」要回**媒体 id + 文件名**（2026-11-20）。
///
/// 以前只回张数：模型看得到"产物 1 张"，却拿不到那张图，也就没法拿它核对新产物
/// （真库三条手动预设：直连产物 0，同款文本产物 1/2/1）。判据与界面同一份
/// （`media_of_preset`：归一化后的提示词相同），新的在前。
///
/// 同日修：正文以前只列 `关联产物: #2 #1`，模型就照着对用户说"产物 #2" ——
/// 而用户界面里只有文件名。现在正文与 `exampleMedia` 都给文件名。
#[test]
fn search_prompts_按关联产物给媒体_id_与文件名_和用户认知一致() {
    use crate::web::routes::AppState;

    let dir = crate::infra::testpaths::scratch("prompt-example-ids");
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
    let (first, second) = state
        .write(|tx| {
            // 预设自己（Manual）：没有任何产物**直连**它
            tx.execute(
                "INSERT INTO prompts (id, title, kind, positive_prompt, source)
                 VALUES (1, '雨天少女', 'IMAGE', 'a girl in the rain', 'Manual')",
                [],
            )?;
            // 自动捕获那条：提示词同款，产物挂在它身上（界面就是这样认出「关联产物」的）
            tx.execute(
                "INSERT INTO prompts (id, title, kind, positive_prompt, source)
                 VALUES (2, '出图记录', 'IMAGE', 'a girl in the rain', 'ComfyUI')",
                [],
            )?;
            let mut ids = Vec::new();
            for name in ["a.png", "b.png"] {
                tx.execute(
                    "INSERT INTO media_assets
                       (kind, title, original_name, stored_name, prompt_id, sha256)
                     VALUES ('IMAGE', ?1, ?1, ?1, 2, ?1)",
                    rusqlite::params![name],
                )?;
                ids.push(tx.last_insert_rowid());
            }
            Ok((ids[0], ids[1]))
        })
        .unwrap();

    let out = search_prompts(&state, &json!({ "id": 1 })).unwrap();
    assert_eq!(
        out.payload["items"][0]["exampleMediaIds"],
        json!([second, first]),
        "关联产物要给 id，且新的在前"
    );
    assert_eq!(
        out.payload["items"][0]["exampleMedia"][0],
        json!({"id": second, "fileName": "b.png"}),
        "文件名也要给（用户只认它），并与 id 一一对应"
    );
    assert_eq!(
        out.payload["items"][0]["mediaCount"],
        json!(2),
        "张数要与关联产物一致（2026-12-05：`hasMedia` 过滤那条路把张数冲成 0）：{}",
        out.payload
    );
    assert!(
        out.content
            .contains(&format!("关联产物: b.png（#{second}）、a.png（#{first}）")),
        "正文要给文件名在前、id 在括号里：{}",
        out.content
    );
    assert!(
        out.content.contains("对用户说这些图要用文件名"),
        "要写清对用户说话的口径：{}",
        out.content
    );
    assert!(
        out.content.contains("comfy_view_outputs(mediaId="),
        "要说清怎么真正看到画面：{}",
        out.content
    );

    // 没有关联产物的条目：不列这一行，也不许编一个 id
    state
        .write(|tx| {
            tx.execute(
                "INSERT INTO prompts (id, title, kind, positive_prompt)
                 VALUES (3, '没出过图的预设', 'IMAGE', 'nobody produced this')",
                [],
            )?;
            Ok(())
        })
        .unwrap();
    let bare = search_prompts(&state, &json!({ "id": 3 })).unwrap();
    assert_eq!(bare.payload["items"][0]["exampleMediaIds"], json!([]));
    assert_eq!(bare.payload["items"][0]["exampleMedia"], json!([]));

    // 按 id 取单条（`search_prompts(id=…)`）与按关键字搜，两边的"张数"必须是**同一个数**
    // （2026-12-05：按 id 那条走的是 `get_prompt_dto`，它刻意不现算、恒为 0；
    //  于是正文写"产物 0 张"，下一行却列着两张图）。
    let by_query = search_prompts(&state, &json!({ "query": "a girl in the rain" })).unwrap();
    let by_id_count = out.payload["items"][0]["mediaCount"].as_i64();
    let by_query_row = by_query
        .payload["items"]
        .as_array()
        .unwrap()
        .iter()
        .find(|item| item["id"] == json!(1))
        .expect("关键字搜要能搜到这条预设");
    assert_eq!(
        by_query_row["mediaCount"].as_i64(),
        by_id_count,
        "按 id 与按关键字取到的张数不一致"
    );
    assert_eq!(by_id_count, Some(2));
    assert!(
        !bare.content.contains("关联产物:"),
        "没出过图就别列这一行：{}",
        bare.content
    );

    std::fs::remove_dir_all(dir).ok();
}

/// `load_skill` 读的是**随包**的那一份，`list_skills` 也只报内置。
///
/// ⚠ **不再改进程环境变量**（2026-12-05）：`COMFYHUB_PROJECT_ROOT` 是进程级的，而用例在同一个
/// 进程里并行跑 —— 这条与下面那条各自 set / 清 `COMFYHUB_PROJECT_ROOT`，互相把对方的根冲掉，
/// 表现为"单跑绿、全量红"。现在改成把随包的 `skills\builtin` 拷进 scratch，
/// 让 `AppState::project_root_from_disk()`（不读环境）自己算出 scratch 当项目根。
///
/// 这条用例守的是两个内置提示词 skill 的**可加载性**：`prompt-engine`（成品提示词）
/// 与 `style-reverse`（从参考图反推画风）。
#[test]
fn 内置的提示词两份_能被_load_skill_读到() {
    use crate::web::routes::AppState;

    let scratch = crate::infra::testpaths::scratch("load-skill-builtin");
    std::fs::create_dir_all(scratch.join("media")).unwrap();
    crate::infra::testpaths::copy_dir(
        &std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../skills/builtin"),
        &scratch.join("skills").join("builtin"),
    )
    .expect("随包的 skills/builtin 要能拷进 scratch");

    let state = AppState::new(
        crate::infra::db::open_memory().unwrap(),
        ":memory:",
        scratch.join("media"),
    );
    assert_eq!(
        state.project_root_from_disk(),
        scratch,
        "用例的项目根必须就是 scratch（否则读的是别的投放口）"
    );
    let result = (|| -> Result<(), String> {
        // `load_skill` 成功后会写会话状态，走的是会话锁 —— 要一个运行时。
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        for name in ["prompt-engine", "style-reverse"] {
            let mut session = ToolSession::default();
            let out = rt
                .block_on(load_skill(
                    &state,
                    "conv-test",
                    &json!({ "name": name }),
                    &mut session,
                ))
                .map_err(|e| format!("{name} 加载失败：{}", e.message))?;
            let content = out.content;
            if !content.starts_with(&format!("<skill_content name=\"{name}\"")) {
                return Err(format!("{name} 的返回不是 skill_content 包裹：{content}"));
            }
            if !content.contains("## ") {
                return Err(format!(
                    "{name} 的正文没被读进来：{}",
                    &content[..content.len().min(200)]
                ));
            }
            if out.payload["source"] != json!("builtin") {
                return Err(format!(
                    "{name} 的来源应是 builtin：{:?}",
                    out.payload["source"]
                ));
            }
            // **快照卡**（2026-12-01）：工具结果要能画成"这次加载的是哪一份 skill"。
            // 少了它，界面按 `ok` 画完那张卡之后只剩一句被 `<skill_content>` 包着的预览。
            let card = &out.payload["skillSnapshot"];
            if card["name"] != json!(name) {
                return Err(format!("{name} 的快照卡没带名字：{card:?}"));
            }
            if card["digest"].as_str().unwrap_or_default().len() != 16 {
                return Err(format!("{name} 的快照卡没有文件指纹：{card:?}"));
            }
            if card["chars"].as_u64().unwrap_or(0) == 0 {
                return Err(format!("{name} 的快照卡没有正文规模：{card:?}"));
            }
            if card["excerpt"]
                .as_str()
                .map(|e| e.trim().is_empty())
                .unwrap_or(true)
            {
                return Err(format!("{name} 的快照卡没有正文开头：{card:?}"));
            }
            // references/ 要能列出来（prompt-engine 的规则表全在那里）
            if name == "prompt-engine"
                && out.payload["files"]
                    .as_array()
                    .map(|f| f.is_empty())
                    .unwrap_or(true)
            {
                return Err("prompt-engine 列不出 references/ 里的文件".to_string());
            }
        }
        let listed = list_skills(&state).map_err(|e| format!("list_skills 失败：{}", e.message))?;
        let text = listed.content;
        for name in ["prompt-engine", "style-reverse"] {
            if !text.contains(name) {
                return Err(format!("list_skills 里没有 {name}：{text}"));
            }
        }
        // 会话状态（S2 补）：两个 skill 都被记进 `loadedSkills`，且带正文 digest ——
        // 下一个 Run 的模型靠它知道"这份正文已经读过、是哪一版"，不必重复加载。
        let (snapshot, warning) = crate::ai::session_state::read(
            &crate::ai::session_state::dir(&scratch.join("ai")),
            "conv-test",
        );
        if let Some(warning) = warning {
            return Err(format!("会话状态读不了：{warning}"));
        }
        for name in ["prompt-engine", "style-reverse"] {
            let Some(skill) = snapshot
                .loaded_skills
                .iter()
                .find(|skill| skill.name == name)
            else {
                return Err(format!(
                    "加载 {name} 之后会话状态里没有它：{:?}",
                    snapshot.loaded_skills
                ));
            };
            if skill.digest.len() != 16 {
                return Err(format!("{name} 的 digest 不是 16 位：{:?}", skill.digest));
            }
        }
        Ok(())
    })();

    crate::infra::testpaths::cleanup(&scratch);
    result.unwrap();
}

/// `load_skill` 的正文**整份**回给模型，不受 32k 截断（2026-12-05，用户报）。
///
/// 现场：`r2i-prompt` 正文 46715 字符，模型只拿到前 32000，卡片上却写着"共 46715 字符"。
/// 用户的意思是"AI 需要使用完整 skill，不应该截断"。这条用例守三件事：
/// ① 超过 32k 的正文到了执行器之后**一个字不少**；
/// ② 别的工具照旧被截断（不能顺手把整条防线拆了）；
/// ③ `load_skill` 自己仍然有保险丝，越线要**如实说明**（不许悄悄砍）。
#[test]
fn load_skill_的正文整份回给模型_别的工具照旧截断() {
    use crate::web::routes::AppState;

    let scratch = crate::infra::testpaths::scratch("load-skill-whole-body");
    std::fs::create_dir_all(scratch.join("media")).unwrap();
    let storage = scratch.clone();
    let user_root = storage.join("ai").join("skills");
    std::fs::create_dir_all(&user_root).unwrap();
    // 比 32k 多出 1 万字：正好落在"旧口径必截、新口径必须完整"的那一段
    let body = format!(
        "---\nname: long-skill\ndescription: 超长正文用例\n---\n{}末尾的收尾纪律",
        "规则一段。\n".repeat(8000)
    );
    let body_chars = body.chars().count();
    assert!(
        body_chars > MAX_RESULT_CHARS + 10_000,
        "用例的正文要明显超过 32k，现在是 {body_chars}"
    );
    std::fs::write(user_root.join("long-skill.md"), &body).unwrap();

    // ⚠ 不设 `COMFYHUB_PROJECT_ROOT`：它是进程级的，与本文件另一条用例互相冲掉。
    //    scratch 就是"项目根"（`<scratch>\media` 与 `<scratch>\ai\skills` 都落在它下面）。
    let state = AppState::new(
        crate::infra::db::open_memory().unwrap(),
        ":memory:",
        scratch.join("media"),
    );
    let result = (|| -> Result<(), String> {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let mut session = ToolSession::default();
        let out = rt
            .block_on(load_skill(
                &state,
                "conv-test",
                &json!({ "name": "long-skill" }),
                &mut session,
            ))
            .map_err(|e| format!("加载失败：{}", e.message))?;
        if !out.keep_whole {
            return Err("load_skill 没有声明\"整份回给模型\"".to_string());
        }
        let (content, truncated) = crate::tools::tools::truncate_for_tool(&out.content, out.keep_whole);
        if truncated {
            return Err(format!(
                "load_skill 的正文被截断了：拿到 {} / {}",
                content.chars().count(),
                out.content.chars().count()
            ));
        }
        if content != out.content {
            return Err("整份回给模型的正文与工具输出不一致".to_string());
        }
        // 结尾判定不能写成 `ends_with("…\n</skill_content>")`：skill 带附件时，
        // 正文与收尾标签之间还会插一段附件清单（见 `attachment_catalog`）。
        // 这里要守的是"正文的下半份没被切掉"，所以定位最后一个 `</skill_content>` 再比。
        let tail = content
            .rfind("</skill_content>")
            .ok_or("没收尾标签")?;
        if !content[..tail].trim_end().ends_with("末尾的收尾纪律") {
            return Err("正文的结尾丢了 —— 截断正是从这里切掉的".to_string());
        }

        // ④ 快照卡要带**正文全文**（2026-12-06）：详情弹窗读的就是它。
        //    只随 `text` 走是不够的 —— 流式那一刻消息块还没落库，界面手上只有事件，
        //    而事件里原本只有 400 字的 `preview`（用户："为什么老给我截断？"）。
        let card_body = out.payload["skillSnapshot"]["body"]
            .as_str()
            .unwrap_or_default();
        if !card_body.ends_with("末尾的收尾纪律") {
            return Err("快照卡没带完整正文（详情弹窗只能读到半句话）".to_string());
        }

        // ② 别的工具照旧：同一条正文走普通口径必须被截，并且如实标注总长
        let (short, cut) = crate::tools::tools::truncate_result(&out.content);
        if !cut || short.chars().count() <= MAX_RESULT_CHARS {
            return Err("普通工具的 32k 截断防线被破坏了".to_string());
        }
        if !short.contains("结果过长已截断") {
            return Err("截断之后没有如实说明".to_string());
        }

        // ③ 保险丝：越过 `MAX_UNTRUNCATED_RESULT_CHARS` 仍然要截，并且照旧带说明
        let huge = "字".repeat(MAX_UNTRUNCATED_RESULT_CHARS + 1);
        let (fused, fused_cut) = crate::tools::tools::truncate_for_tool(&huge, true);
        if !fused_cut || !fused.contains("结果过长已截断") {
            return Err("保险丝没有生效，或截断时没有说明".to_string());
        }
        Ok(())
    })();

    crate::infra::testpaths::cleanup(&scratch);
    result.unwrap();
}

/// **同一个 Skill 重复加载会再给一遍全文**（2026-12-14 审计）。
///
/// 现场：请求里的大工具结果会被收起成开头 1200 字符，收起的提示写着"需要细节就重新
/// 调用 `load_skill`"——而这里原来回 `SKILL_ALREADY_LOADED`，于是那条提示是死路：
/// `load_skill` → `session_state` → 真执行的流程从第三轮起只剩半套规则。
/// 这条用例守三件事：
/// ① 第二次加载**不是错误**，正文（含必读细则与结尾）照样整份在；
/// ② 结果里说明"这是重读"，别让模型以为又加载了一个新技能；
/// ③ 已加载名单不重复记两条。
#[test]
fn load_skill_重复加载会再给一遍全文() {
    use crate::web::routes::AppState;

    let scratch = crate::infra::testpaths::scratch("load-skill-reload");
    std::fs::create_dir_all(scratch.join("media")).unwrap();
    let user_root = scratch.join("ai").join("skills");
    std::fs::create_dir_all(&user_root).unwrap();
    std::fs::write(
        user_root.join("again.md"),
        "---\nname: again\ndescription: 重复加载用例\n---\n开头的规则\n\n末尾的收尾纪律",
    )
    .unwrap();

    let state = AppState::new(
        crate::infra::db::open_memory().unwrap(),
        ":memory:",
        scratch.join("media"),
    );
    let result = (|| -> Result<(), String> {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let mut session = ToolSession::default();
        let first = rt
            .block_on(load_skill(
                &state,
                "conv-test",
                &json!({ "name": "again" }),
                &mut session,
            ))
            .map_err(|e| format!("第一次加载失败：{}", e.message))?;
        if first.content.contains("这里是重读的全文") {
            return Err("第一次加载不该带重读说明".to_string());
        }

        // ① 第二次加载是成功，不是 `SKILL_ALREADY_LOADED`
        let again = rt
            .block_on(load_skill(
                &state,
                "conv-test",
                &json!({ "name": "again" }),
                &mut session,
            ))
            .map_err(|e| format!("重复加载被拒了（收起之后就再也取不回正文）：{}", e.message))?;

        // ② 全文（结尾那一句在，说明不是只剩开头）
        if !again.content.contains("末尾的收尾纪律") {
            return Err("重复加载没有给出全文".to_string());
        }
        if !again.content.contains("这里是重读的全文") {
            return Err("重复加载没有说明这是重读".to_string());
        }
        if !again.keep_whole {
            return Err("重复加载也必须是整份回给模型".to_string());
        }

        // ③ 名单里只有一条
        if session.loaded_skills.len() != 1 {
            return Err(format!(
                "已加载名单重复记了 {} 条",
                session.loaded_skills.len()
            ));
        }
        Ok(())
    })();

    crate::infra::testpaths::cleanup(&scratch);
    result.unwrap();
}

/// `load_skill` 的正文里要带上**附件清单**（2026-12-05）。
///
/// 现场：`aesthetic-direction` 正文写着"配方在 `references/`"，8 份 references 共 8 万字，
/// 可模型只收到正文（`files` 是结构化结果，模型读不到），于是附件从来没被读过。
/// 这条用例守三件事：
/// ① 带附件的 skill，正文里出现清单，路径与用途都在；
/// ② 清单**只列不载**——正文里不能出现附件的内容本身；
/// ③ 不带附件的平铺 skill 不拼清单（别给每份 skill 尾巴上挂一段空话）。
#[test]
fn load_skill_正文带附件清单_但只列不载() {
    use crate::web::routes::AppState;

    let scratch = crate::infra::testpaths::scratch("load-skill-catalog");
    std::fs::create_dir_all(scratch.join("media")).unwrap();
    let user_root = scratch.join("ai").join("skills");
    let bundle = user_root.join("with-refs");
    std::fs::create_dir_all(bundle.join("references")).unwrap();
    std::fs::write(
        bundle.join("SKILL.md"),
        "---\nname: with-refs\ndescription: 带附件的用例\n---\n正文：配方见 references/。",
    )
    .unwrap();
    std::fs::write(
        bundle.join("references").join("framing.md"),
        "---\ndescription: 裁切边界表\n---\n# 裁切边界\n\n附件里的秘密内容：BUNDLE_SECRET_MARKER\n",
    )
    .unwrap();
    std::fs::write(
        bundle.join("references").join("plain.md"),
        "# 没有 frontmatter 的附件\n",
    )
    .unwrap();
    // 平铺 skill：没有附件
    std::fs::write(
        user_root.join("flat-one.md"),
        "---\nname: flat-one\ndescription: 平铺用例\n---\n平铺正文。",
    )
    .unwrap();

    let state = AppState::new(
        crate::infra::db::open_memory().unwrap(),
        ":memory:",
        scratch.join("media"),
    );
    let result = (|| -> Result<(), String> {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let mut session = ToolSession::default();
        let out = rt
            .block_on(load_skill(
                &state,
                "conv-test",
                &json!({ "name": "with-refs" }),
                &mut session,
            ))
            .map_err(|e| format!("加载失败：{}", e.message))?;

        // ① 清单在正文里，路径与用途都在
        if !out.content.contains("references/framing.md") {
            return Err("正文里没有列出 references/framing.md".to_string());
        }
        if !out.content.contains("裁切边界表") {
            return Err(format!(
                "附件清单没有带上用途说明（frontmatter description）：{}",
                out.content
            ));
        }
        if !out.content.contains("read_skill_file") {
            return Err("清单没有告诉模型怎么读附件".to_string());
        }
        // 读不到 frontmatter 的附件退回首个一级标题
        if !out.content.contains("没有 frontmatter 的附件") {
            return Err("无 frontmatter 的附件没有回退到标题行".to_string());
        }

        // ② 只列不载
        if out.content.contains("BUNDLE_SECRET_MARKER") {
            return Err("附件内容被预加载进正文了 —— 清单只该列路径".to_string());
        }

        // ③ 平铺 skill 不挂空清单
        let mut session2 = ToolSession::default();
        let flat = rt
            .block_on(load_skill(
                &state,
                "conv-test",
                &json!({ "name": "flat-one" }),
                &mut session2,
            ))
            .map_err(|e| format!("加载平铺 skill 失败：{}", e.message))?;
        if flat.content.contains("read_skill_file") {
            return Err("平铺 skill 不该拼附件清单".to_string());
        }
        Ok(())
    })();

    crate::infra::testpaths::cleanup(&scratch);
    result.unwrap();
}

/// `required-references` 声明的细则要**整份预加载**，读不到的要如实点名。
///
/// 现场（2026-12-05 → 12-13）：prompt-engine 正文写着"framing.md 与 traps.md 每次动笔前
/// 都要读"，而清单写着"按正文里的时机读、不要一次全读完" —— 模型一律挑省力的那条，
/// 结果两份细则从来没进过上下文，正文里那套"自相矛盾闸门"也就从来没被执行过。
/// 这条用例守四件事：
/// ① 声明过的细则，正文里拿得到全文；
/// ② 没随正文加载的那份要被点名（不许悄悄少给）；
/// ③ 没声明的附件仍然**只列不载**（预加载只对声明过的生效）；
/// ④ 附件目录里把已加载的那几份标出来，免得模型再读一遍。
#[test]
fn load_skill_预加载必读细则_读不到的如实点名() {
    use crate::web::routes::AppState;

    let scratch = crate::infra::testpaths::scratch("load-skill-required");
    std::fs::create_dir_all(scratch.join("media")).unwrap();
    let user_root = scratch.join("ai").join("skills");
    let bundle = user_root.join("req-skill");
    std::fs::create_dir_all(bundle.join("references")).unwrap();
    std::fs::write(
        bundle.join("SKILL.md"),
        "---\nname: req-skill\ndescription: 必读预加载用例\n\
         required-references: references/must.md, references/gone.md\n---\n\
         正文：动笔前先读 references/must.md。",
    )
    .unwrap();
    std::fs::write(
        bundle.join("references").join("must.md"),
        "# 必读细则\n\nREQUIRED_MARKER 这条必须随正文给到。\n",
    )
    .unwrap();
    std::fs::write(
        bundle.join("references").join("other.md"),
        "# 其余附件\n\nOTHER_MARKER 这条不该预加载。\n",
    )
    .unwrap();

    let state = AppState::new(
        crate::infra::db::open_memory().unwrap(),
        ":memory:",
        scratch.join("media"),
    );
    let result = (|| -> Result<(), String> {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let mut session = ToolSession::default();
        let out = rt
            .block_on(load_skill(
                &state,
                "conv-test",
                &json!({ "name": "req-skill" }),
                &mut session,
            ))
            .map_err(|e| format!("加载失败：{}", e.message))?;

        if !out.content.contains("REQUIRED_MARKER") {
            return Err("声明为必读的细则没有被预加载进正文".to_string());
        }
        if !out.content.contains("不需要再调 `read_skill_file`") {
            return Err("预加载之后没有告诉模型不必再读".to_string());
        }
        if !out.content.contains("references/gone.md") || !out.content.contains("没能随正文加载") {
            return Err(format!(
                "读不到的必读细则没有被如实点名：{}",
                out.content
            ));
        }
        if out.content.contains("OTHER_MARKER") {
            return Err("没声明 required-references 的附件也被预加载了".to_string());
        }
        if !out.content.contains("必读·已随正文加载") {
            return Err("附件目录没有标出哪几份已经随正文加载".to_string());
        }
        Ok(())
    })();

    crate::infra::testpaths::cleanup(&scratch);
    result.unwrap();
}

/// 提交前的自检闸门：Skill 登记了几条，没过完 `comfy_submit` 就必须被拒。
///
/// 为什么要拦在提交这一层：正文里写"出稿前必须自检"从来没有后果（模型可以跳过），
/// 只有落在会话状态里、并由工具入口真检查，它才是一次**强制执行**。
/// 这条用例守四件事：① 加载时登记；② 没过 -> `SELF_CHECK_PENDING` 且点名；
/// ③ 勾过（带证据）-> 放行；④ 别的会话不受影响。
#[test]
fn 提交前必须过完_skill_登记的自检闸门() {
    use crate::web::routes::AppState;

    let scratch = crate::infra::testpaths::scratch("submit-gate");
    std::fs::create_dir_all(scratch.join("media")).unwrap();
    let user_root = scratch.join("ai").join("skills");
    let bundle = user_root.join("gated-skill");
    std::fs::create_dir_all(&bundle).unwrap();
    std::fs::write(
        bundle.join("SKILL.md"),
        "---\nname: gated-skill\ndescription: 有闸门的用例\n\
         audit-gates: 构图与空间, 画风脊椎\n---\n正文。",
    )
    .unwrap();

    let state = AppState::new(
        crate::infra::db::open_memory().unwrap(),
        ":memory:",
        scratch.join("media"),
    );
    let result = (|| -> Result<(), String> {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let mut session = ToolSession::default();
        rt.block_on(load_skill(
            &state,
            "conv-gate",
            &json!({ "name": "gated-skill" }),
            &mut session,
        ))
        .map_err(|e| format!("加载失败：{}", e.message))?;

        // ② 没过 -> 拒，并且点名缺哪几条
        let blocked = submit_gate(&state, "conv-gate")
            .expect_err("有未通过的闸门时提交必须被拒");
        if blocked.code != "SELF_CHECK_PENDING" {
            return Err(format!("错误码不对：{}", blocked.code));
        }
        if !blocked.message.contains("构图与空间") || !blocked.message.contains("画风脊椎") {
            return Err(format!("拒绝时没有点名缺哪几条：{}", blocked.message));
        }
        if !blocked.message.contains("session_state") {
            return Err("拒绝时没有给出清账的调用方式".to_string());
        }

        // ③ 勾过一条还剩一条 -> 仍然拒；两条都过 -> 放行
        let dir = crate::ai::session_state::dir(&memory_dir(&state));
        let one = json!({
            "gates": [{ "label": "构图与空间", "status": "passed",
                        "evidence": "slot2 边界与 slot4 细节密度按远景档对过" }]
        });
        rt.block_on(crate::ai::session_state::mutate(&dir, "conv-gate", true, move |current| {
            crate::ai::session_state::apply_update(current, &one)?;
            Ok(None::<String>)
        }))
        .map_err(|e| format!("写状态失败：{}", e.message))?;
        if submit_gate(&state, "conv-gate").is_ok() {
            return Err("只过了一条闸门就放行了".to_string());
        }
        let two = json!({
            "gates": [{ "label": "画风脊椎", "status": "passed",
                        "evidence": "逐段核过渲染机制没有跨媒介漂移" }]
        });
        rt.block_on(crate::ai::session_state::mutate(&dir, "conv-gate", true, move |current| {
            crate::ai::session_state::apply_update(current, &two)?;
            Ok(None::<String>)
        }))
        .map_err(|e| format!("写状态失败：{}", e.message))?;
        if let Err(e) = submit_gate(&state, "conv-gate") {
            return Err(format!("闸门都过了仍然被拒：{}", e.message));
        }

        // ④ 别的会话没有闸门，不受影响
        if let Err(e) = submit_gate(&state, "conv-other") {
            return Err(format!("别的会话被上一单的闸门卡住了：{}", e.message));
        }
        Ok(())
    })();

    crate::infra::testpaths::cleanup(&scratch);
    result.unwrap();
}

/// 按 id 取单条时正面提示词给**全文**（2026-12-06）：画风卡示例的提示词就是改写底稿，
/// 列表路径照旧截断 —— 一次五条、每条五六千字会把上下文吃光。
#[test]
fn 按_id_取提示词给全文_列表仍然截断() {
    let dir = crate::infra::testpaths::scratch("prompt-full-body");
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
    // 超过列表截断上限（1500 字）的正文，末尾留一个只可能出现在全文里的记号。
    let body = format!("{}末尾记号KEEP_WHOLE", "水墨分面。".repeat(500));
    conn.execute(
        "INSERT INTO prompts (id, title, kind, positive_prompt, source) \
         VALUES (1, '长正文', 'IMAGE', ?1, 'Manual')",
        rusqlite::params![body],
    )
    .unwrap();
    let state = AppState::new(conn, ":memory:", dir.join("media"));

    let by_id = search_prompts(&state, &json!({ "id": 1 })).unwrap();
    assert!(
        by_id.content.contains("末尾记号KEEP_WHOLE"),
        "按 id 要回全文（示例提示词是改写底稿）：{}",
        &by_id.content[..by_id.content.len().min(200)]
    );

    let list = search_prompts(&state, &json!({ "query": "水墨分面" })).unwrap();
    assert!(
        !list.content.contains("末尾记号KEEP_WHOLE"),
        "列表一次多条，仍按 MAX_PROMPT_CHARS 截断"
    );
}

#[test]
fn 列表与搜索类结果上限比普通结果小_普通工具不受影响() {
    for name in [
        "search_character_cards",
        "search_style_cards",
        "search_prompts",
        "comfy_find_workflow",
        "comfy_recent_successes",
        "list_dir",
        "nodes",
    ] {
        assert_eq!(result_limit_for(name), LIST_RESULT_CHARS, "{name}");
    }
    assert_eq!(result_limit_for("read_file"), MAX_RESULT_CHARS);
    assert_eq!(result_limit_for("comfy_submit"), MAX_RESULT_CHARS);
    let huge = "字".repeat(40_000);
    let (short, cut) = truncate_for_tool_named("search_character_cards", &huge, false);
    assert!(cut);
    assert!(short.chars().count() <= LIST_RESULT_CHARS + 50);
    let (full, cut) = truncate_for_tool_named("read_file", &huge, false);
    assert!(cut);
    assert!(full.chars().count() > LIST_RESULT_CHARS);
    // 整份 Skill 的 keep_whole 仍然不受列表上限影响。
    let (whole, cut) = truncate_for_tool_named("load_skill", &huge, true);
    assert!(!cut);
    assert_eq!(whole.chars().count(), huge.chars().count());
}

#[test]
fn 工具分组默认只下发核心工具_展开后多出对应组() {
    let policy = crate::tools::policy::ToolPolicy::new(
        std::path::PathBuf::from(r"D:\proj"),
        crate::tools::policy::ToolPolicyConfig::default(),
    );
    let loaded = std::collections::HashSet::new();
    let core = specs_for_session(&policy, &[], &loaded);
    let has = |specs: &[crate::provider::protocol::ToolSpec], name: &str| {
        specs.iter().any(|spec| spec.name == name)
    };
    assert!(has(&core, "load_tool_group"));
    assert!(has(&core, "session_state"));
    assert!(has(&core, "search_style_cards"));
    assert!(!has(&core, "comfy_submit"));
    assert!(!has(&core, "web_search"));
    assert!(!has(&core, "write_file"));

    let mut loaded = std::collections::HashSet::new();
    crate::tools::tool_groups::load_tool_group(&json!({ "group": "image" }), &mut loaded).unwrap();
    let image = specs_for_session(&policy, &[], &loaded);
    assert!(has(&image, "comfy_submit"));
    assert!(has(&image, "comfy_load_workflow"));
    assert!(!has(&image, "web_search"));
    assert!(!has(&image, "write_file"));
}

/// 2026-12-20：提问选项指向库里已录入的记录 —— 后端按 `{kind,id}` 现查库生成只读快照
/// （不采信模型给的正文）；不存在的 id / 不认识的 kind 一律 `INVALID_ARGUMENT`，不静默降级。
#[test]
fn 提问选项指向库记录时后端现查快照并校验真实id() {
    use crate::web::routes::AppState;

    let dir = crate::infra::testpaths::scratch("ask-option-cards");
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
    let long_prompt = format!("{}完整结尾标记", "甲".repeat(6500));

    state
        .write(|tx| {
            tx.execute("INSERT INTO ai_conversations (id) VALUES ('c1')", [])?;
            tx.execute(
                "INSERT INTO ai_runs (id, conversation_id, status) VALUES ('r1','c1','running')",
                [],
            )?;
            tx.execute(
                "INSERT INTO character_cards (id, name, normalized, prompt, negative) \
                 VALUES (10, '鲸鱼娘', '鲸鱼娘', '深蓝长发蓝眼的鲸鱼娘，身高偏高挑。', '')",
                [],
            )?;
            tx.execute(
                "INSERT INTO style_cards (id, name, normalized, prompt, negative) \
                 VALUES (5, '灰蓝·哑光细线', '灰蓝·哑光细线', '灰蓝色调、哑光细线与柔和逆光。', '不要过曝')",
                [],
            )?;
            tx.execute(
                "INSERT INTO character_cards (id, name, normalized, prompt, negative) \
                 VALUES (11, '长卡', '长卡', ?1, '')",
                rusqlite::params![long_prompt],
            )?;
            tx.execute(
                "INSERT INTO prompts (id, title, kind, positive_prompt, negative_prompt, locked) \
                 VALUES (7, '暖光浴室', 'IMAGE', '暖光浴室里的半裸鲸鱼娘，雾气与瓷砖。', '模糊、变形', 1)",
                [],
            )?;
            tx.execute(
                "INSERT INTO workflow_recipes \
                   (id, name, task, skeleton_hash, source_ref, node_count, class_count, \
                    slots_json, knobs_json, warnings_json, gaps_json, notes) \
                 VALUES (3, 'anima-cafe', 't2i', 'abc123def456', 'prompt:7', 12, 11, \
                    ?1, ?2, ?3, '[]', '常用底稿：先看说明再改旋钮')",
                rusqlite::params![
                    json!([{"role":"checkpoints","fileName":"anima_v1.safetensors","overrideKey":"28.ckpt_name"}]).to_string(),
                    json!([
                        {"nodeId":"34","classType":"CLIPTextEncode","inputName":"text","kind":"prompt","value":"一位银发蓝眼少女"},
                        {"nodeId":"128","classType":"KSampler","inputName":"seed","kind":"seed","value":"123456"}
                    ])
                    .to_string(),
                    json!(["节点 42 的控件值被忽略"]).to_string(),
                ],
            )?;
            tx.execute(
                "INSERT INTO media_assets \
                   (id, kind, title, original_name, stored_name, source, nsfw, width, height) \
                 VALUES (42, 'IMAGE', '浴缸特写', 'bath.png', 'bath.png', 'ComfyUI', 1, 1024, 1536)",
                [],
            )?;
            tx.execute(
                "INSERT INTO media_assets \
                   (id, kind, title, original_name, stored_name, source, nsfw, width, height, prompt_id) \
                 VALUES (43, 'IMAGE', '横图示例', 'wide.png', 'wide.png', 'ComfyUI', 0, 1536, 1024, 7)",
                [],
            )?;
            tx.execute(
                "INSERT INTO style_card_examples (card_id, media_id) VALUES (5, 42)",
                [],
            )?;
            tx.execute(
                "INSERT INTO character_card_examples (card_id, media_id) VALUES (11, 42), (11, 43)",
                [],
            )?;
            Ok(())
        })
        .unwrap();

    // ① 选项快照：字符串项没有卡片；卡片项的标题 / 摘要 / 详情 / 缩略图都来自库
    let args = json!({
        "question": "按哪套配置来做？",
        "options": [
            "不套卡片，纯文字",
            {"text": "灰蓝路线", "card": {"kind": "style_card", "id": 5}},
            {"card": {"kind": "regular_preset", "id": 7}},
            {"card": {"kind": "workflow", "id": 3}},
            {"card": {"kind": "gallery_media", "id": 42}}
        ]
    });
    let specs = question_specs(&state, &args).unwrap();
    let spec = &specs[0];
    assert_eq!(
        spec.options,
        vec!["不套卡片，纯文字", "灰蓝路线", "暖光浴室", "anima-cafe", "浴缸特写"],
        "给了 card 的项：有 text 用 text，没给就用记录名"
    );
    assert_eq!(spec.option_cards.len(), 5);
    assert!(spec.option_cards[0].is_none(), "字符串项的卡片位是 None（不占快照）");

    let style = spec.option_cards[1].as_ref().unwrap();
    assert_eq!(style["kind"], "style_card");
    assert_eq!(style["id"], 5);
    assert_eq!(style["title"], "灰蓝·哑光细线", "快照标题必须取库里的名字，不取选项文字");
    assert_eq!(style["preview"], "灰蓝色调、哑光细线与柔和逆光。");
    assert_eq!(style["thumbUrl"], "/api/media/42/thumb", "示例缩略图取第一张挂着的产物");
    assert_eq!(style["nsfw"], true);
    let style_examples = style["examples"].as_array().unwrap();
    assert_eq!(style_examples.len(), 1);
    assert_eq!(style_examples[0]["id"], 42);
    assert_eq!(style_examples[0]["kind"], "IMAGE");
    assert_eq!(style_examples[0]["width"], 1024);
    assert_eq!(style_examples[0]["height"], 1536);
    assert_eq!(style_examples[0]["thumbUrl"], "/api/media/42/thumb");
    assert_eq!(style_examples[0]["fileUrl"], "/api/media/42/file");
    assert_eq!(style_examples[0]["nsfw"], true);
    let sections = style["sections"].as_array().unwrap();
    assert!(sections.iter().any(|s| s["label"] == "正面提示词"
        && s["value"].as_str().unwrap().contains("灰蓝色调")));
    assert!(sections.iter().any(|s| s["label"] == "负面提示词" && s["value"] == "不要过曝"));

    let preset = spec.option_cards[2].as_ref().unwrap();
    assert_eq!(preset["kind"], "regular_preset");
    let sections = preset["sections"].as_array().unwrap();
    let section = |label: &str| {
        sections
            .iter()
            .find(|s| s["label"] == label)
            .and_then(|s| s["value"].as_str())
            .unwrap_or_default()
            .to_string()
    };
    assert!(section("正面提示词").contains("暖光浴室"));
    assert!(section("负面提示词").contains("模糊"));
    assert!(section("绑定工作流").contains("未绑定"));
    assert!(section("AI 编辑权限").contains("锁定"));
    let preset_examples = preset["examples"].as_array().unwrap();
    assert_eq!(preset_examples.len(), 1, "预设的关联产物作示例图");
    assert_eq!(preset_examples[0]["id"], 43);
    assert_eq!(preset_examples[0]["width"], 1536);
    assert_eq!(preset_examples[0]["height"], 1024);

    let workflow = spec.option_cards[3].as_ref().unwrap();
    assert_eq!(workflow["kind"], "workflow");
    let preview = workflow["preview"].as_str().unwrap();
    assert!(preview.contains("文生图") && preview.contains("12 个节点") && preview.contains("2 个旋钮"));
    let sections = workflow["sections"].as_array().unwrap();
    let section = |label: &str| {
        sections
            .iter()
            .find(|s| s["label"] == label)
            .and_then(|s| s["value"].as_str())
            .unwrap_or_default()
            .to_string()
    };
    assert!(section("模型槽位").contains("checkpoints：anima_v1.safetensors"));
    assert!(section("可调旋钮").contains("34.text") && section("可调旋钮").contains("128.seed"));
    assert!(section("警告").contains("节点 42"));
    assert!(section("说明").contains("常用底稿"));

    let media = spec.option_cards[4].as_ref().unwrap();
    assert_eq!(media["kind"], "gallery_media");
    assert_eq!(media["thumbUrl"], "/api/media/42/thumb");
    assert_eq!(media["nsfw"], true);
    assert!(media["preview"].as_str().unwrap().contains("1024×1536"));
    let media_examples = media["examples"].as_array().unwrap();
    assert_eq!(media_examples.len(), 1);
    assert_eq!(media_examples[0]["id"], 42);
    assert_eq!(media_examples[0]["width"], 1024);
    assert_eq!(media_examples[0]["height"], 1536);
    assert_eq!(media_examples[0]["thumbUrl"], "/api/media/42/thumb");
    assert_eq!(media["width"], 1024);
    assert_eq!(media["height"], 1536);

    // ② 角色卡：kind 的别名也认（character）
    let character = question_specs(
        &state,
        &json!({
            "question": "用哪个角色？",
            "options": [{"card": {"kind": "character", "id": 10}}, "其他角色"]
        }),
    )
    .unwrap();
    assert_eq!(character[0].options, vec!["鲸鱼娘", "其他角色"]);
    let snap = character[0].option_cards[0].as_ref().unwrap();
    assert_eq!(snap["kind"], "character_card");
    assert!(snap["preview"].as_str().unwrap().contains("深蓝长发蓝眼"));

    // ②b 长正文不截断：6500 字以上的卡全文给出，示例图全部保留并带真实宽高
    let long_card = question_specs(
        &state,
        &json!({
            "question": "用哪个版本？",
            "options": [{"card": {"kind": "character_card", "id": 11}}, "其他版本"]
        }),
    )
    .unwrap();
    let long_snap = long_card[0].option_cards[0].as_ref().unwrap();
    let preview = long_snap["preview"].as_str().unwrap();
    assert_eq!(preview, long_prompt, "摘要就是完整正文，不能截成省略号");
    let long_sections = long_snap["sections"].as_array().unwrap();
    let positive = long_sections
        .iter()
        .find(|s| s["label"] == "正面提示词")
        .and_then(|s| s["value"].as_str())
        .unwrap();
    assert_eq!(positive, long_prompt, "长卡的正面提示词必须全文返回");
    assert!(positive.ends_with("完整结尾标记"));
    assert!(!positive.ends_with('…'));
    let long_examples = long_snap["examples"].as_array().unwrap();
    assert_eq!(long_examples.len(), 2, "卡片挂了几张示例就返回几张");
    assert_eq!(long_examples[0]["id"], 42);
    assert_eq!(long_examples[0]["width"], 1024);
    assert_eq!(long_examples[0]["height"], 1536);
    assert_eq!(long_examples[1]["id"], 43);
    assert_eq!(long_examples[1]["width"], 1536);
    assert_eq!(long_examples[1]["height"], 1024);
    assert_eq!(long_examples[1]["thumbUrl"], "/api/media/43/thumb");
    assert_eq!(long_examples[1]["nsfw"], false);

    // ③ 不存在的 id / 不认识的 kind / 非法 id 都当场报参数错（不静默退成纯文字）
    let missing = question_specs(
        &state,
        &json!({"question":"选哪个？","options":[{"card":{"kind":"style_card","id":9999}}]}),
    )
    .unwrap_err();
    assert_eq!(missing.code, "INVALID_ARGUMENT");
    assert!(missing.message.contains("不存在") && missing.message.contains("9999"));
    let unknown = question_specs(
        &state,
        &json!({"question":"选哪个？","options":[{"card":{"kind":"nope","id":1}}]}),
    )
    .unwrap_err();
    assert_eq!(unknown.code, "INVALID_ARGUMENT");
    assert!(unknown.message.contains("可选"));
    let bad_id = question_specs(
        &state,
        &json!({"question":"选哪个？","options":[{"card":{"kind":"style_card","id":0}}]}),
    )
    .unwrap_err();
    assert_eq!(bad_id.code, "INVALID_ARGUMENT");
    assert!(bad_id.message.contains("正整数"));

    // ④ 落库 + 回读：快照与选项同下标（null 占位）并保留到工具结果形状里
    let (_, records) = create_question_card(&state, "r1", "c1", &specs, true).unwrap();
    let json = records[0].to_json();
    assert!(json["optionCards"][0].is_null(), "纯文字项要占住下标");
    assert_eq!(json["optionCards"][1]["kind"], "style_card");
    assert_eq!(json["optionCards"][4]["kind"], "gallery_media");
    let fetched = crate::ai::questions::find(&state, &records[0].question_id)
        .unwrap()
        .unwrap();
    assert_eq!(
        fetched["optionCards"][1]["title"], "灰蓝·哑光细线",
        "重开 / 断线重连后快照还在"
    );
    assert_eq!(fetched["optionCards"][0], serde_json::Value::Null);

    // ⑤ 作答回写消息块（sync_part_answer）时快照不能丢：重开会话仍看到当时的卡
    let qid = records[0].question_id.clone();
    let part_payload = json!({
        "name": "ask_user_question",
        "ok": true,
        "askedAll": [records[0].to_json()],
    });
    state
        .write(|tx| {
            tx.execute(
                "INSERT INTO ai_messages (id, conversation_id, role) VALUES ('m1','c1','assistant')",
                [],
            )?;
            tx.execute(
                "INSERT INTO ai_message_parts (message_id, ordinal, type, text, tool_call_id, json_payload) \
                 VALUES ('m1', 0, 'tool_result', '', 'call-1', ?1)",
                rusqlite::params![part_payload.to_string()],
            )?;
            Ok(())
        })
        .unwrap();
    assert!(crate::ai::questions::record_answer(
        &state,
        &qid,
        &crate::ai::questions::Answer {
            answer: "灰蓝路线".into(),
            option_index: Some(1),
            option_indexes: Vec::new(),
        },
    )
    .unwrap());
    let payload_text: String = state
        .with(|conn| {
            Ok(conn.query_row(
                "SELECT json_payload FROM ai_message_parts WHERE message_id = 'm1'",
                [],
                |row| row.get(0),
            )?)
        })
        .unwrap();
    let saved: serde_json::Value = serde_json::from_str(&payload_text).unwrap();
    assert_eq!(saved["askedAll"][0]["answer"], "灰蓝路线");
    assert_eq!(saved["askedAll"][0]["optionCards"][1]["kind"], "style_card");
    assert!(
        saved["askedAll"][0]["optionCards"][1]["sections"]
            .as_array()
            .is_some_and(|s| !s.is_empty()),
        "回写答案只改答案字段，选项快照要原样保留"
    );

    std::fs::remove_dir_all(dir).ok();
}
