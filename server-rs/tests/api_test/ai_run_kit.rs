//! run-kit 工件与 Skills / 记忆：下发规则、版本与开关、skill 的读写与自注册。
//!
//! 夹具在 [`super::common`]；`use super::common::*;` 之后照旧直接写用例。

use super::common::*;

/// run-kit 的形状：11 个顶层键、7 个手机工具、模板横幅、两条按轮指令、预算数值。
#[tokio::test]
async fn run_kit_ships_every_rule_the_phone_needs() {
    let state = state();
    seed_run_kit(&state);
    let (status, body) = get_json(router_for(state.clone()), "/api/ai/run-kit").await;
    assert_eq!(status, StatusCode::OK, "body={body}");

    assert_eq!(
        keys(&body),
        vec![
            "continueInstruction",
            "inlineBudget",
            "kitVersion",
            "models",
            "nsfwEnabled",
            "promptVersion",
            "schemaVersion",
            "systemPrompt",
            // ①（2026-12-14）：实时数据段（它是 `systemPrompt` 的后缀），
            // 手机据此把它挪到历史之后；老客户端拿不到这个键也仍然能整段用。
            "systemPromptTail",
            "titleInstruction",
            "tools",
            "untrustedBanner",
        ]
    );
    assert_eq!(
        body["schemaVersion"], 1,
        "与 /api/sync/manifest 的 user_version 同一个数"
    );
    // v66（2026-11-09）：comfy_view_outputs 放开浏览 —— limit 上限 8 → 50（默认 3 → 8），
    //   新增 offset 翻页 / promptId / collectionId 过滤，结果带 total / hasMore。
    // v67（2026-11-11）：新增只读的 diagnose_provider —— Provider 诊断只报事实，
    //   解释与修复建议交给当前可用的模型。
    // v68（2026-11-11）：写完提示词后按它生成 1 个构图核对模板；comfy_submit 在传
    //   positivePrompt 时要求本 Run 已有同一版提示词的核对模板。
    // v69（2026-11-11）：模型侧核对闭环 —— verify 结果正文带规范化框表，comfy_submit
    //   的本次产物自动附图，第 25 条要求出图后逐项对照。
    // v70（2026-11-11）：开工顺序（命中技能先 load_skill）+ 出图后必须核对构图。
    // v73（2026-11-13）：新增非阻塞的结尾提问 `ask_follow_up`（桌面专属）。
    // v74（2026-11-13）：新增只读的 `view_card_examples`（看角色卡 / 画风卡的示例图，
    //   核对新产物画面元素；桌面专属，手机工具清单不变）。
    // v75（2026-11-14）：长期记忆改成"全量存、按需取"（写入 5 万字符 / 注入最新 8000），
    //   新增桌面只读工具 `recall_memory`。
    // v76（2026-11-14）：收尾提问从"可选"改成"默认该问就问"（`ask_follow_up` 描述同步）。
    // v77（2026-11-14）：`comfy_recent_successes` / `comfy_get_run` 带 `params`，
    //   `comfy_get_run` 新增 `includeGraph`，`comfy_view_outputs` 每条带 `runKey` / `promptId`。
    // v78（2026-11-15）：常规预设的 AI 读写两件（`save_prompt` / `update_prompt`），
    //   工具清单与描述都变了，签名必须跟着走。
    // v79（2026-11-20）：`r2i-prompt` 升到 v6 —— 角色卡 = 锁定身份规格、衣物单一来源、
    //   长度随锁定条目增长；目录行逐字进系统提示 → bump。
    // v80（2026-11-20）：`r2i-prompt` 升到 v7 —— 长度改条目驱动、画风卡调色板与身份色相
    //   分离、新增 KAOMOJI 两种用法；目录行逐字进系统提示 → bump。
    // v81（2026-11-20）：表达风格新增"对用户说产物用文件名、不用入库编号 #id"。
    // v82（2026-11-20）：技能分工写死 —— 写提示词要两份 Skill（流程一份、正文一份），
    //   「开工顺序」第一条从"那一条"改成"那几条"；系统提示正文变了 → bump。
    // v84（2026-11-21）：看图可以裁局部 —— `comfy_view_outputs` 多 `region`、
    //   `view_card_examples` 多 `region` / `exampleId`；工具 schema 与描述变了 → bump。
    // v85（2026-11-21）：`r2i-prompt` 升到 v10 —— 颜文字改成"眼睛 + 嘴 + 神态词三件配齐"，
    //   目录行同步改；目录行随系统提示逐字下发 → bump。
    // v86（2026-11-21）：`r2i-prompt` 升到 v11 —— 颜文字补 8 类眼符 / 10 类嘴符与成立搭配的
    //   记号表；目录行同步改 → bump。
    // v87（2026-11-22）：`r2i-prompt` 定版 v13 —— 七段固定骨架、三档分数取景、姿势四要素、
    //   示例产物优先；目录行同步改 → bump。
    // v88（2026-11-28）：长期记忆加证据等级（`remember` 多 `kind` / `evidence` / `supersedes`），
    //   第 11 条与记忆段的等级说明逐字下发 → bump。
    // v89（2026-12-05）：第 25 条新增 ⑦ 选项配图只认 `attachmentId`（外链图床实测 403，
    //   界面上就是破图），规则逐字下发 → bump。
    // v90（2026-12-08）：上下文超出 `context_window` 时系统提示新增「上下文窗口」一段。
    // v91（2026-12-08）：新增「会话状态」一段（手机 kit 里为空）。
    // v92（2026-12-08）：手机工具清单新增 recall_memory。
    // v93（2026-12-08）：会话状态为空时也注入开工引导（先写任务与计划）。
    // v94（2026-12-11）：开工引导改看"有没有任务与计划"，自动字段不再顶掉它；未决问题提前。
    // v95（2026-12-13）：第 9.1 条改成"该问就问"；「会话状态」段把开工 / 每步更新写成
    //   必须执行的动作；`ask_user_question` 的工具描述同步改。
    // v96（2026-12-13）：第 11 条补"说了已记住就必须真的调用过 remember"（现场：工具调用
    //   0 次、回复写"记了四条"，记忆文件一条没变）；`remember` 超长改成后端自动拆条。
    // v97（2026-12-13）：第 18 条把"画风卡 → 示例 → 生成提示词全文 → 同构填空"写成开工顺序
    //   （现场：五六个回合都从空白拼提示词，示例底稿一直在库里）。
    // v98（2026-12-14）：系统提示拆成**稳定段 + 实时数据段**（长期记忆 / 会话状态 /
    //   附件标志 / 审批档搬到历史之后；工具标记不再随审批档翻转）。kit 多下发
    //   `systemPromptTail`，手机据此照同样的位置放；结构变了 → bump。
    // v99（2026-12-14）：`load_skill` 的工具描述改成"重复加载会重新给全文"（收起之后
    //   靠它取回），描述逐字下发到手机 kit 与系统提示 → bump。
    // v107（2026-12-21）：提问必须给选项或 freeTextOnly；load_skill 正文 sticky；
    //   新增 read_history；自检闸门扩到文本交付；卡片示例编号写进 mention 正文。
    // v108（2026-12-22）：`comfy_submit` 超时后不要再轮询（系统提示第 8 条 + 工具说明）。
    // v109（2026-12-23）：交付完之后的收尾只能用 `ask_follow_up`，不许用阻塞式
    //   `ask_user_question`（系统提示第 4 条 + 工具说明）。
    assert_eq!(body["promptVersion"], "v110");
    assert_eq!(body["nsfwEnabled"], false, "夹具里没开 NSFW");
    assert_eq!(body["inlineBudget"]["perImageBytes"], 8388608, "单图 8MB");
    assert_eq!(body["inlineBudget"]["totalBytes"], 20971520, "合计 20MB");
    let kit = body["kitVersion"].as_str().unwrap();
    assert!(
        kit.contains('.'),
        "kitVersion 形如 <日期>.<当日序号>：{kit}"
    );

    // tools[]：**只有手机可执行的那 10 个**（9 个 BOTH + 手机专属的 `comfy_queue_submit`），每项五个键
    let tools = body["tools"].as_array().unwrap();
    let names: Vec<&str> = tools.iter().map(|t| t["name"].as_str().unwrap()).collect();
    assert_eq!(
        names,
        vec![
            "ask_user_question",
            "civitai_search",
            "comfy_queue_submit",
            "list_skills",
            "load_skill",
            // 2026-12-08（S3b）：手机也能按需查桌面长期记忆的旧条目
            "recall_memory",
            "remember",
            // 手机本地 Run 也能建卡（2026-11-15 补齐）
            "save_character_card",
            "web_fetch",
            "web_search",
        ],
        "按 name 升序（顺序进了 kitVersion 签名）"
    );
    for tool in tools {
        assert_eq!(
            keys(tool),
            vec!["access", "description", "inputSchema", "name", "scope"]
        );
        assert_eq!(tool["inputSchema"]["type"], "object");
        let scope = tool["scope"].as_str().unwrap();
        assert!(scope == "MOBILE" || scope == "BOTH", "错档：{scope}");
    }
    // 桌面专属的一个都不许出现（总纲 §3.5：别让模型看见它调不到的工具）
    for forbidden in [
        "comfy_submit",
        "comfy_get_status",
        "read_file",
        "write_file",
        "register_skill",
        "delete_skill",
        "list_dir",
        "find_model",
        "comfy_load_workflow",
    ] {
        assert!(
            !names.contains(&forbidden),
            "{forbidden} 是桌面专属，不该进手机清单"
        );
    }

    // 横幅是**模板**（R7：两端不许各写一份），两条按轮指令也必须下发（R13）
    let banner = body["untrustedBanner"].as_str().unwrap();
    assert!(banner.contains("{kind}"));
    assert!(banner.contains("\n查询：{query}"));
    assert!(body["titleInstruction"]
        .as_str()
        .unwrap()
        .contains("[标题]"));
    assert!(body["continueInstruction"]
        .as_str()
        .unwrap()
        .starts_with("（上一条回复因为输出长度上限被截断了。）"));

    // systemPrompt：五段来源都要真的进去
    let prompt = body["systemPrompt"].as_str().unwrap();
    assert!(prompt.contains("- Provider: 本机网关（openai-completions）"));
    assert!(
        prompt.contains("- Model: m-full"),
        "缺省取第一个启用模型（display_name, model_id 序）"
    );
    assert!(
        prompt.contains("- 本次请求附带图片附件: 无"),
        "kit 是取那一刻的工件"
    );
    assert!(prompt.contains("demo-skill"), "已装 Skills 的目录要进去");
    assert!(prompt.contains("用户偏好 4:3 画幅"), "长期记忆要进去");
    assert!(
        prompt.contains("现有 1/100 条"),
        "还要报占用（模型据此知道还剩多少额度）"
    );
    assert!(prompt.contains("**只能**写"), "文件白名单要如实写出来");
    assert!(prompt.contains("- 可调用的工具（参数结构见接口定义）：ask_user_question、"));
    assert!(
        prompt.contains("事实纪律（不要猜本机状态）"),
        "常驻段必须在"
    );
    assert!(
        prompt.contains("禁止再用它开卡收尾")
            && prompt.contains("只用 `ask_follow_up` 给 2~5 个具体选项"),
        "交付完不许再用阻塞式提问卡收尾，这条规则要逐字下发"
    );
    assert!(
        !prompt.contains("[MODE: UNRESTRICTED SANDBOX"),
        "NSFW 关着就不许注入那段"
    );
    assert!(
        prompt.contains("本机没有开启 NSFW 模式"),
        "关掉时要**如实说明**"
    );

    // ①（2026-12-14）：`systemPromptTail` 必须是 `systemPrompt` 的**后缀** —— 手机就是按
    // "去掉这个后缀 + 把它挪到历史之后"来拆的。不是后缀的话它一个字都不切（宁可少省缓存）。
    let tail = body["systemPromptTail"].as_str().unwrap();
    assert!(
        prompt.ends_with(tail),
        "实时数据段必须是整份正文的后缀（手机按后缀拆）"
    );
    assert!(
        tail.contains("- 本次请求附带图片附件: 无"),
        "附件标志属于实时数据段：{tail}"
    );
    assert!(
        tail.contains("**长期记忆**"),
        "长期记忆属于实时数据段（写一次记忆不该作废整段历史）：{tail}"
    );
    assert!(
        !tail.contains("事实纪律（不要猜本机状态）"),
        "规则与人格必须留在稳定段里：{tail}"
    );

    // models[]：只有启用的两个；12 个键永远在，5 个可空键按行给
    let models = body["models"].as_array().unwrap();
    assert_eq!(models.len(), 2, "关掉的模型不许出现");
    assert_eq!(models[0]["modelId"], "m-full");
    assert_eq!(models[0]["providerName"], "本机网关");
    assert_eq!(models[0]["providerApi"], "openai-completions");
    assert_eq!(
        keys(&models[0]),
        vec![
            "attachmentTransports",
            "capabilitySource",
            "contextWindow",
            "displayName",
            "inputModalities",
            "maxAttachmentBytes",
            "maxAttachmentCount",
            "maxOutputTokens",
            "modelId",
            "parallelTools",
            "providerApi",
            "providerId",
            "providerName",
            "reasoning",
            "thinkingEfforts",
            "thinkingFormat",
            "tools",
        ]
    );
    assert_eq!(
        keys(&models[1]),
        vec![
            "attachmentTransports",
            "capabilitySource",
            "displayName",
            "inputModalities",
            "modelId",
            "parallelTools",
            "providerApi",
            "providerId",
            "providerName",
            "reasoning",
            "thinkingEfforts",
            "tools",
        ],
        "可空列为 NULL 时那 5 个键一个都不许自己冒出来"
    );
    // 桌面的凭据引用（`credentialRef`）连名字都不该下发
    let raw = serde_json::to_string(&body).unwrap();
    assert!(!raw.contains("RUN_KEY"), "手机拿了凭据引用没用，还多漏一样");
    assert!(
        !raw.contains("mimeAllowlist"),
        "run-kit 的模型形状里没有这个键"
    );
}

/// 覆盖参数：`?providerId=&modelId=` 只在**库里真存在且启用**时才认，否则 400 且不静默回落。
#[tokio::test]
async fn run_kit_rejects_bad_provider_or_model_overrides() {
    let state = state();
    seed_run_kit(&state);

    let (status, body) = get_json(
        router_for(state.clone()),
        "/api/ai/run-kit?providerId=p-run&modelId=m-bare",
    )
    .await;
    assert_eq!(status, StatusCode::OK, "body={body}");
    assert!(body["systemPrompt"]
        .as_str()
        .unwrap()
        .contains("- Model: m-bare"));

    // Provider 不存在 / 没启用 → 400 CONFIG_ERROR（**不是 404**：前端按 error 分支、按 detail 给人看）
    let (status, body) =
        get_json(router_for(state.clone()), "/api/ai/run-kit?providerId=nope").await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(body["error"], "CONFIG_ERROR");
    assert!(body["detail"]
        .as_str()
        .unwrap()
        .contains("Provider 不存在或未启用: nope"));

    let (status, body) = get_json(
        router_for(state.clone()),
        "/api/ai/run-kit?providerId=p-run&modelId=nope",
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(body["error"], "CONFIG_ERROR");
    assert!(body["detail"]
        .as_str()
        .unwrap()
        .contains("模型不存在或未启用: p-run/nope"));

    // 已关闭的模型同样不允许指定（"指定了就按它跑"，不得静默替换）
    let (status, _) = get_json(
        router_for(state.clone()),
        "/api/ai/run-kit?providerId=p-run&modelId=m-off",
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
}

/// `/status` 幂等；**只有规则变了才跳号**；改规则后 `tools[]` 跟着变。
///
/// 这条盯着的是两件事：① 手机每次取 kit 都调一次 `ensureVersion`，如果它不是幂等的，
/// 版本号会一路涨到天上；② 规则（这里是"禁用一个工具"）变了却不跳号 ——
/// 那手机就会一直用旧规则跑，而且没有任何办法发现。
#[tokio::test]
async fn run_kit_status_is_idempotent_and_bumps_only_when_rules_change() {
    let state = state();
    seed_run_kit(&state);

    let (status, body) = get_json(router_for(state.clone()), "/api/ai/run-kit/status").await;
    assert_eq!(status, StatusCode::OK, "body={body}");
    assert_eq!(keys(&body), vec!["current", "revoked"]);
    let first = body["current"].as_str().unwrap().to_string();
    assert!(!first.is_empty());
    assert_eq!(body["revoked"].as_array().unwrap().len(), 0);

    let (_, again) = get_json(router_for(state.clone()), "/api/ai/run-kit/status").await;
    assert_eq!(
        again["current"].as_str().unwrap(),
        first,
        "幂等：再问一次还是同一个版本"
    );

    // 改规则：把 `web_search` 禁掉
    state
        .with(|conn| {
            conn.execute(
                "INSERT INTO app_settings (k, v, updated_at)
                 VALUES ('ai.tools.policy', '{\"overrides\":{\"web_search\":\"deny\"}}', 'x')",
                [],
            )
            .map(|_| ())
        })
        .unwrap();

    let (_, bumped) = get_json(router_for(state.clone()), "/api/ai/run-kit/status").await;
    let second = bumped["current"].as_str().unwrap().to_string();
    assert_ne!(
        second, first,
        "规则变了版本号必须动，否则手机永远拿不到新规则"
    );
    assert_eq!(
        second.rsplit_once('.').unwrap().0,
        first.rsplit_once('.').unwrap().0,
        "同一天：只把序号 +1"
    );

    let (_, kit) = get_json(router_for(state.clone()), "/api/ai/run-kit").await;
    let names: Vec<&str> = kit["tools"]
        .as_array()
        .unwrap()
        .iter()
        .map(|t| t["name"].as_str().unwrap())
        .collect();
    assert!(!names.contains(&"web_search"), "被禁用的工具不该下发");
    assert_eq!(kit["kitVersion"].as_str().unwrap(), second);

    // 签名落库之后不再跳号（这是 `kitVersion` 只在"内容变了"时才动的判据）
    let (_, stable) = get_json(router_for(state.clone()), "/api/ai/run-kit/status").await;
    assert_eq!(stable["current"].as_str().unwrap(), second);
}

/// NSFW 开关决定注不注入 `[MODE: UNRESTRICTED SANDBOX — STABLE]` 那一整段。
///
/// **那段文字是有意注入的**（AGENTS §10）：关闭只是不注入，正文不得改动；
/// 而且关掉时必须如实说明（模型不能"自己觉得可以"）。
#[tokio::test]
async fn run_kit_nsfw_switch_decides_whether_the_block_is_injected() {
    let state = state();
    seed_run_kit(&state);

    let (_, off) = get_json(router_for(state.clone()), "/api/ai/run-kit").await;
    let off_prompt = off["systemPrompt"].as_str().unwrap().to_string();
    assert!(off_prompt.contains("本机没有开启 NSFW 模式"));
    assert!(!off_prompt.contains("[MODE: UNRESTRICTED SANDBOX"));

    state
        .with(|conn| {
            conn.execute(
                "INSERT INTO app_settings (k, v, updated_at) VALUES ('ai.nsfw', '{\"enabled\":true}', 'x')",
                [],
            )
            .map(|_| ())
        })
        .unwrap();

    let (_, on) = get_json(router_for(state.clone()), "/api/ai/run-kit").await;
    assert_eq!(on["nsfwEnabled"], true);
    let on_prompt = on["systemPrompt"].as_str().unwrap();
    assert!(on_prompt.contains("[MODE: UNRESTRICTED SANDBOX — STABLE]"));
    assert!(on_prompt.len() > off_prompt.len(), "开着时正文更长");
    assert!(
        on_prompt.contains("事实纪律（不要猜本机状态）"),
        "关掉 NSFW 不等于把纪律一起关掉"
    );
    assert!(!on_prompt.contains("本机没有开启 NSFW 模式"));
}

/// **权限档与 NSFW 开关**（P4 第 33 步，界面端点第一批）：设置页那两张卡的地基。
///
/// 这一条盯四件事：① `GET /api/ai/tools/policy` 的键集合就是 Kotlin 那 11 个，
/// 另加本版新增的 `maxAutoSubmitsPerRun` 与 `approvalTimeoutSeconds`；
/// ② `PUT` **只改传了的字段**、并把权限档真的写进库（下一轮 Run 读的就是它）；
/// ③ 非法权限档 **400**（不静默回落 —— 否则会把配置意图改为另一种行为）；
/// ④ NSFW 的 `effectiveBlur` 是"两个都开"的结论，**不是**前端再算一遍。
#[tokio::test]
async fn tool_policy_and_nsfw_endpoints() {
    let state = state();

    // ① 出厂态：11 个键、权限档 ask、白名单是展开后的绝对路径
    let (status, policy) = get_json(router_for(state.clone()), "/api/ai/tools/policy").await;
    assert_eq!(status, StatusCode::OK, "{policy}");
    assert_eq!(
        keys(&policy),
        vec![
            "approvalTimeoutSeconds",
            "autoReadRoots",
            "defaultWriteRoot",
            "maxAutoSubmitsPerRun",
            "maxCallsPerRun",
            "maxComfyQueriesPerRun",
            "maxReadBytes",
            "maxToolSteps",
            "maxWriteBytes",
            "overrides",
            "permissionMode",
            "readRoots",
            "writeRoots",
        ]
    );
    assert_eq!(policy["permissionMode"], "ask");
    assert_eq!(policy["maxToolSteps"], 25);
    assert_eq!(policy["maxCallsPerRun"], 48);
    assert_eq!(policy["maxAutoSubmitsPerRun"], 0, "默认不限制自动提交");
    assert_eq!(
        policy["approvalTimeoutSeconds"], 300,
        "审批等待出厂 5 分钟（超时 = 拒绝）"
    );
    assert!(
        policy["writeRoots"][0]
            .as_str()
            .unwrap()
            .ends_with("comfyui"),
        "回的是展开后的绝对路径：{policy}"
    );

    // ② 切到「自动允许（无需批准）」→ 写进库、回读就是 full
    let (status, saved) = send_json(
        router_for(state.clone()),
        "PUT",
        "/api/ai/tools/policy",
        serde_json::json!({ "permissionMode": "full" }),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{saved}");
    assert_eq!(saved["permissionMode"], "full");
    assert_eq!(saved["writeRoots"], policy["writeRoots"], "没传的字段照旧");
    let stored: String = state
        .with(|conn| {
            conn.query_row(
                "SELECT v FROM app_settings WHERE k = 'ai.tools.policy'",
                [],
                |row| row.get::<_, String>(0),
            )
        })
        .unwrap();
    assert!(stored.contains("\"permissionMode\":\"full\""), "{stored}");

    // ③ 非法权限档 → 400 且 `detail` 是人话（AI 错误那一档）
    let (status, err) = send_json(
        router_for(state.clone()),
        "PUT",
        "/api/ai/tools/policy",
        serde_json::json!({ "permissionMode": "whatever" }),
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{err}");
    assert_eq!(err["error"], "CONFIG_ERROR");
    assert!(
        err["detail"].as_str().unwrap().contains("未知的权限档"),
        "{err}"
    );
    // 真的没被改动（"拒绝"不能变成"悄悄按 ask 存下来"）
    let (_, after) = get_json(router_for(state.clone()), "/api/ai/tools/policy").await;
    assert_eq!(after["permissionMode"], "full", "被拒的请求不许改库");
    // 大小写与空白按 Kotlin 的口径**先 trim + lowercase**（"FULL " 是合法的 full，
    // 存进去的是规范化之后的值 —— 库里别留一个带空格的权限档）
    let (status, saved) = send_json(
        router_for(state.clone()),
        "PUT",
        "/api/ai/tools/policy",
        serde_json::json!({ "permissionMode": " FULL " }),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{saved}");
    assert_eq!(saved["permissionMode"], "full");

    // ②b 自动提交工作流次数：写入、回读，越界值夹回合法区间
    let (status, saved) = send_json(
        router_for(state.clone()),
        "PUT",
        "/api/ai/tools/policy",
        serde_json::json!({ "maxAutoSubmitsPerRun": 3 }),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{saved}");
    assert_eq!(saved["maxAutoSubmitsPerRun"], 3);
    let (status, clamped) = send_json(
        router_for(state.clone()),
        "PUT",
        "/api/ai/tools/policy",
        serde_json::json!({ "maxAutoSubmitsPerRun": 999 }),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{clamped}");
    assert_eq!(clamped["maxAutoSubmitsPerRun"], 48, "上界是 48");
    let (status, negative) = send_json(
        router_for(state.clone()),
        "PUT",
        "/api/ai/tools/policy",
        serde_json::json!({ "maxAutoSubmitsPerRun": -1 }),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{negative}");
    assert_eq!(
        negative["maxAutoSubmitsPerRun"], 0,
        "负数按「不限制」处理，不许让整页保存失败"
    );

    // ②c 审批等待时长：写入、回读，越界值夹回 1 ~ 30 分钟
    //（这个数同时管工具审批与手机排队提交 —— 超时一律按拒绝处理）
    let (status, saved) = send_json(
        router_for(state.clone()),
        "PUT",
        "/api/ai/tools/policy",
        serde_json::json!({ "approvalTimeoutSeconds": 600 }),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{saved}");
    assert_eq!(saved["approvalTimeoutSeconds"], 600);
    let (status, clamped) = send_json(
        router_for(state.clone()),
        "PUT",
        "/api/ai/tools/policy",
        serde_json::json!({ "approvalTimeoutSeconds": 999_999 }),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{clamped}");
    assert_eq!(clamped["approvalTimeoutSeconds"], 1800, "上界是 30 分钟");
    let (status, floor) = send_json(
        router_for(state.clone()),
        "PUT",
        "/api/ai/tools/policy",
        serde_json::json!({ "approvalTimeoutSeconds": 0 }),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{floor}");
    assert_eq!(floor["approvalTimeoutSeconds"], 60, "下限是 1 分钟");
    // ④ 工具清单：只列这台后端能跑的（条数不写死，按下面这份名单逐条对），六个键与 `AiToolInfo` 对齐
    let (status, tools) = get_json(router_for(state.clone()), "/api/ai/tools").await;
    assert_eq!(status, StatusCode::OK);
    let tools = tools.as_array().unwrap();
    let names: Vec<&str> = tools.iter().map(|t| t["name"].as_str().unwrap()).collect();
    // ⚠ 第 40 步起桌面文件工具五件也在这份清单里（在此之前只看手机清单，
    // 实现了界面也不显示 —— 会被理解为"该后端不能改文件"）
    assert_eq!(
        names,
        vec![
            // 结尾提问（2026-11-13）：不阻塞，问题抛在回复末尾；桌面专属
            "ask_follow_up",
            "ask_user_question",
            // 联网三件（P4 第 64 步）：Kotlin 给它们写的是 `BOTH`，所以它们住在
            // `mobile_tools.rs`（机器抽取的那份），但**实现**是这一步才落地的
            "civitai_search",
            // 审核（P4 第 63 步）：七项检查只报事实，"必跑不了"的三项才进提交闸门
            "comfy_audit_workflow",
            // 配方三件（P4 第 67 步）：学（会往本机配方库写一行）/ 列 / 绑（**只报不改**）。
            // 学与绑都与 `POST /api/ai/workflow-recipes*` 共用一份实现 —— 按 name 升序排在这里
            "comfy_bind_recipe",
            // 体检两件（P4 第 62 步）：列"还等着外部给输入的位置" / 跟本机模型清单对账，
            // 都**只报不改** —— 按 name 升序排列
            "comfy_check_inputs",
            // 节点说明书（2026-12-11）：一次一类，问的是 `/object_info` 那份 schema，
            // 走独立额度（不占"别把 ComfyUI 当轮询器"那 9 次）
            "comfy_describe_node",
            // 接线体检（错误接线需在界面指出）：只读、出厂 allow ——
            // 与 `comfy_audit_workflow` 分工不同（那条只审 API 图、看"跑起来会不会崩"）
            "comfy_diagnose_workflow",
            // 本机模型清单对账（O3）：只读，**不属于 COMFY 那一类**（不吃查询预算）
            "comfy_env_report",
            // 两段式查找工作流：库中搜不到时再查本机工作流文件
            "comfy_find_workflow",
            "comfy_fit_workflow",
            "comfy_get_run",
            "comfy_get_status",
            "comfy_learn_workflow",
            "comfy_list_recipes",
            // 官方模板（2026-11-07）：ComfyUI 自带的那一套，只读本机、不联网
            "comfy_list_templates",
            "comfy_list_workflows",
            "comfy_load_workflow",
            // 图像编辑三件（投放 + 遮罩）：两阶段编辑的地基，出厂档都是 ask
            "comfy_make_mask",
            // 摘节点 / 拼节点（P4 第 63 步）：修改后的图以**内联**方式返回
            "comfy_prune_workflow",
            // 按任务 / 模型族查"上次成功"（自动选工作流 T1，2026-11-08）：只读、出厂 allow
            "comfy_recent_successes",
            // 节点清单检索（2026-12-11）：按类名 / 显示名 / 分类找类 —— 与上面那条一对
            "comfy_search_nodes",
            // 起 / 停实例（「通过 CLI 启动 ComfyUI 总是失败」）：
            // ComfyHub 自己用工作区的 `.venv\python.exe` 起 —— comfy-cli 那条路要写
            // `%LOCALAPPDATA%\comfy-cli\config.ini` 与 `<ComfyUI>\user\comfyui_8188.log`，
            // 受限环境里必然 Errno 13。两件出厂档都是 ask（起/杀一个占显存的进程）
            "comfy_start",
            "comfy_stop",
            "comfy_submit",
            "comfy_sync_history",
            "comfy_use_attachment",
            "comfy_use_media",
            // 看画廊产物（2026-10-29）：只读本机库、把图交给执行器自动附图（不吃 ComfyUI 额度）
            "comfy_view_outputs",
            // 工作流作者的注释框全文（2026-12-11）：读本机文件或库里的工作流原文，只读
            "comfy_workflow_notes",
            // danbooru（会把数据送出本机的工具；出厂档 allow，但受联网预算约束）
            "danbooru_lookup",
            "delete_skill",
            // Provider 诊断（2026-11-11）：只读；把事实交给当前可用的模型解释，不改配置
            "diagnose_provider",
            // 定向查询（P4 第 64 步）：先查本机、再按 Civitai → HF → ModelScope 查，
            // **绝不代下**（只给链接 + sha256 + 目标目录）
            "find_model",
            "list_dir",
            "list_skills",
            "load_skill",
            // 工具组按需展开（v102，2026-12-20）：桌面执行器默认只下发 core 组
            "load_tool_group",
            "read_file",
            // 取回被上下文窗口裁掉的早期原文（2026-12-21，桌面专属）
            "read_history",
            "read_skill_file",
            // 长期记忆的读侧（2026-11-14）：提示词只放最新一截，其余按需查
            "recall_memory",
            // 参考图搜索（2026-11-04）：按 Danbooru tag 找真实图片、下载成本机附件
            "reference_image_search",
            "register_skill",
            // 网页 → Skill（2026-12-16）：完整 SKILL.md 一步装好，普通文章回正文
            "register_skill_from_url",
            "remember",
            // 第 46 步：资料库（写角色之前先查本机，而不是凭印象编 tag）
            "save_character_card",
            // 常规预设的 AI 写侧（2026-11-15）：新建默认解锁，改已有条目要先过 locked 闸门
            "save_prompt",
            // 画风卡（2026-10-21）：与角色卡同等地位
            "save_style_card",
            "search_character_cards",
            "search_prompts",
            "search_style_cards",
            // 会话状态（S2，2026-12-08）：桌面专属；界面只读，写只走工具
            "session_state",
            "update_prompt",
            // 看卡片示例图（2026-11-13）：只读，把示例缩图交给执行器自动附给能看图的模型
            "view_card_examples",
            "web_fetch",
            "web_search",
            "write_file",
        ]
    );
    assert_eq!(
        keys(&tools[0]),
        vec![
            "access",
            "category",
            "description",
            "mutating",
            "name",
            "overridden"
        ]
    );
    assert_eq!(tools[0]["category"], "ask");
    assert_eq!(tools[0]["access"], "allow");
    let by_name = |name: &str| tools.iter().find(|t| t["name"] == name).unwrap();
    assert_eq!(by_name("remember")["category"], "memory");
    assert_eq!(by_name("remember")["mutating"], true, "`remember` 会写盘");
    assert_eq!(
        by_name("register_skill_from_url")["category"],
        "web",
        "拉网页装 Skill 要走联网预算"
    );
    assert_eq!(by_name("register_skill_from_url")["mutating"], true);
    assert_eq!(by_name("read_file")["category"], "files");
    assert_eq!(
        by_name("write_file")["mutating"],
        true,
        "`write_file` 会写盘"
    );
    // 这一次策略已经被前面切成了 `full`，所以 `delete_skill` 的出厂档 ASK 被放宽成 allow
    // （出厂档本身在 `tools::tests::mutating_flags_come_from_the_generated_catalog` 里钉住）
    assert_eq!(
        by_name("delete_skill")["access"],
        "allow",
        "full 档下 ask → allow"
    );
    assert_eq!(tools[0]["overridden"], false);
    // 覆盖过之后界面要能标出来
    let (_, saved) = send_json(
        router_for(state.clone()),
        "PUT",
        "/api/ai/tools/policy",
        serde_json::json!({ "overrides": { "remember": "deny" } }),
    )
    .await;
    assert_eq!(saved["permissionMode"], "full", "没传权限档 → 照旧");
    assert_eq!(saved["overrides"]["remember"], "deny");
    let (_, tools) = get_json(router_for(state.clone()), "/api/ai/tools").await;
    let remember = tools
        .as_array()
        .unwrap()
        .iter()
        .find(|t| t["name"] == "remember")
        .unwrap()
        .clone();
    assert_eq!(remember["access"], "deny");
    assert_eq!(remember["overridden"], true);

    // ⑤ NSFW：出厂两档都关、版本号在；PUT 之后 effectiveBlur 才是 true
    let (status, nsfw) = get_json(router_for(state.clone()), "/api/ai/nsfw").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(
        keys(&nsfw),
        vec!["blur", "effectiveBlur", "enabled", "promptVersion"]
    );
    assert_eq!(nsfw["enabled"], false);
    assert_eq!(nsfw["effectiveBlur"], false);
    assert!(
        nsfw["promptVersion"].as_str().unwrap().starts_with('v'),
        "{nsfw}"
    );

    // 只开 enabled（不传 blur）→ blur 按**关**处理（漏传不能让打码被悄悄打开）
    let (_, saved) = send_json(
        router_for(state.clone()),
        "PUT",
        "/api/ai/nsfw",
        serde_json::json!({ "enabled": true }),
    )
    .await;
    assert_eq!(saved["enabled"], true);
    assert_eq!(saved["blur"], false);
    assert_eq!(saved["effectiveBlur"], false, "两个都开才生效");
    // 两档都开 → effectiveBlur
    let (_, saved) = send_json(
        router_for(state.clone()),
        "PUT",
        "/api/ai/nsfw",
        serde_json::json!({ "enabled": true, "blur": true }),
    )
    .await;
    assert_eq!(saved["effectiveBlur"], true);
    // run-kit 读的是**同一行**（各写一份键名就会出现"界面开了、提示词没注入"）
    assert!(comfyhub_server_rs::ai::run_kit::nsfw_enabled(&state).unwrap());
}

/// `GET /skills/roots` 报的两个路径必须**就是**读写实际用的那两个（拼错一处就是
/// "界面让你往 A 拷、程序去 B 找"，而这种错不报任何错）。
#[tokio::test]
async fn skills_roots_points_at_the_directories_the_endpoints_really_use() {
    let state = state();
    let (builtin, user) = skill_dirs(&state);

    let (status, body) = get_json(router_for(state.clone()), "/api/ai/skills/roots").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(
        keys(&body),
        vec!["builtinRoot", "userRoot", "userRootExists"]
    );
    assert_eq!(body["userRoot"], user.to_string_lossy().to_string());
    assert_eq!(body["builtinRoot"], builtin.to_string_lossy().to_string());
    assert_eq!(body["userRootExists"], false, "还没建过投放口");

    // 写一个进去之后 `userRootExists` 要翻成 true（**现场算**，不是缓存）
    let (status, _) = send_json(
        router_for(state.clone()),
        "POST",
        "/api/ai/skills",
        serde_json::json!({ "name": "demo", "description": "演示", "content": "正文" }),
    )
    .await;
    assert_eq!(status, StatusCode::CREATED);
    let (_, body) = get_json(router_for(state.clone()), "/api/ai/skills/roots").await;
    assert_eq!(body["userRootExists"], true);
}

/// 注册 → 列表 → 详情 → 删除的完整一轮，以及三档失败（非法名 / 缺字段 / 不存在的名字）。
///
/// 盯的是**形状与稳定错误码**：`{error: 稳定码, detail: 人话}` 的码写错，界面就没法按码
/// 分支（"这个名字不能用"与"内置的不能删"是两种完全不同的处置）。
#[tokio::test]
async fn skills_crud_round_trip_with_stable_error_codes() {
    let state = state();
    let (_, user_root) = skill_dirs(&state);

    // 空清单（没有内置目录、投放口也还没建）
    let (status, body) = get_json(router_for(state.clone()), "/api/ai/skills").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body, serde_json::json!([]));

    // 注册：201 + **15 个键**（可空的那 7 个一个都不许自己冒出来）
    let (status, body) = send_json(
        router_for(state.clone()),
        "POST",
        "/api/ai/skills",
        serde_json::json!({
            "name": "demo-skill",
            "description": "演示用",
            "whenToUse": "用户说'演示'时",
            "content": "正文第一行\n正文第二行"
        }),
    )
    .await;
    assert_eq!(status, StatusCode::CREATED);
    assert_eq!(
        keys(&body),
        vec![
            "description",
            "digest",
            "enabled",
            "fileCount",
            "modelInvocable",
            "name",
            "sizeBytes",
            "source",
            "updatedAt",
            "userInvocable",
            "version",
            "whenToUse"
        ],
        "version: 1 是 render 写死的 → 会读回来；conflict / validationError / origin 不该出现"
    );
    assert_eq!(body["name"], "demo-skill");
    assert_eq!(body["source"], "user");
    assert_eq!(body["enabled"], true);
    assert_eq!(body["userInvocable"], true);
    assert_eq!(body["modelInvocable"], true);
    assert_eq!(body["version"], "1");
    assert_eq!(body["fileCount"], 1);
    assert!(body["sizeBytes"].as_i64().unwrap() > 0);
    assert_eq!(
        body["digest"].as_str().unwrap().len(),
        16,
        "sha256 前 16 位"
    );

    // 落盘的格式（render 逐字）：frontmatter + 空行 + 正文 + 结尾换行
    let file = user_root.join("demo-skill").join("SKILL.md");
    let raw = std::fs::read_to_string(&file).expect("文件应当写出来了");
    assert_eq!(
        raw,
        "---\nname: demo-skill\ndescription: 演示用\nwhenToUse: 用户说'演示'时\nversion: 1\n---\n\n正文第一行\n正文第二行\n"
    );

    // 列表里就一条
    let (_, body) = get_json(router_for(state.clone()), "/api/ai/skills").await;
    assert_eq!(body.as_array().unwrap().len(), 1);
    assert_eq!(body[0]["name"], "demo-skill");

    // 停用 / 启用（内置与自定义均可；只影响对话，文件不改动）
    let (status, body) = send_json(
        router_for(state.clone()),
        "PUT",
        "/api/ai/skills/demo-skill/enabled",
        serde_json::json!({ "enabled": false }),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["enabled"], false);
    let (_, body) = get_json(router_for(state.clone()), "/api/ai/skills").await;
    assert_eq!(body[0]["enabled"], false, "停用状态要回给界面");
    assert!(
        user_root.join("demo-skill").join("SKILL.md").is_file(),
        "停用不许删文件"
    );
    let (status, body) = send_json(
        router_for(state.clone()),
        "PUT",
        "/api/ai/skills/demo-skill/enabled",
        serde_json::json!({ "enabled": true }),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["enabled"], true);
    let (status, body) = send_json(
        router_for(state.clone()),
        "PUT",
        "/api/ai/skills/nope/enabled",
        serde_json::json!({ "enabled": false }),
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(body["error"], "SKILL_NOT_FOUND");

    // 详情：元数据 + **去 frontmatter 的正文**
    let (status, body) = get_json(router_for(state.clone()), "/api/ai/skills/demo-skill").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(keys(&body), vec!["content", "skill"]);
    assert_eq!(body["content"], "正文第一行\n正文第二行");
    assert_eq!(body["skill"]["name"], "demo-skill");

    // 不存在的名字 → 400 CONFIG_ERROR（**不是 404**：Dart 按 detail 给人看）
    let (status, body) = get_json(router_for(state.clone()), "/api/ai/skills/nope").await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(body["error"], "CONFIG_ERROR");
    assert_eq!(body["detail"], "没有名为 nope 的 skill");

    // 非法名 → 稳定码 INVALID_SKILL_NAME
    let (status, body) = send_json(
        router_for(state.clone()),
        "POST",
        "/api/ai/skills",
        serde_json::json!({ "name": "Bad_Name", "description": "x", "content": "y" }),
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(body["error"], "INVALID_SKILL_NAME");
    assert_eq!(
        body["detail"],
        "非法 skill 名「Bad_Name」：只允许小写字母 / 数字 / 连字符，且以字母或数字开头（≤64 字符）"
    );

    // 缺 description / 空正文 → INVALID_ARGUMENT（两条不同的文案）
    let (_, body) = send_json(
        router_for(state.clone()),
        "POST",
        "/api/ai/skills",
        serde_json::json!({ "name": "demo2", "description": "   ", "content": "y" }),
    )
    .await;
    assert_eq!(body["error"], "INVALID_ARGUMENT");
    assert_eq!(
        body["detail"],
        "description 必填：说明这个 skill 什么时候用"
    );
    let (_, body) = send_json(
        router_for(state.clone()),
        "POST",
        "/api/ai/skills",
        serde_json::json!({ "name": "demo2", "description": "x", "content": "   " }),
    )
    .await;
    assert_eq!(body["detail"], "skill 正文不能为空");

    // 删除 → `{deleted:true, id}`；再删一次是 `{deleted:false}`（**不是 404**，幂等）
    let (status, body) = send_empty(
        router_for(state.clone()),
        "DELETE",
        "/api/ai/skills/demo-skill",
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(
        body,
        serde_json::json!({ "deleted": true, "id": "demo-skill" })
    );
    assert!(!file.exists(), "bundle 目录要整个删掉（含 references/）");
    let (_, body) = send_empty(
        router_for(state.clone()),
        "DELETE",
        "/api/ai/skills/demo-skill",
    )
    .await;
    assert_eq!(
        body,
        serde_json::json!({ "deleted": false, "id": "demo-skill" })
    );
}

/// 内置 skill：**只能停用不能删除**；同名时自定义版优先并带上 `conflict`（AIH-037）。
///
/// 两条共同构成"可覆盖内置版本、但无法删除项目自带的那份"。
#[tokio::test]
async fn skills_builtin_is_readonly_and_user_override_wins_with_a_conflict_hint() {
    let state = state();
    let (builtin, user_root) = skill_dirs(&state);
    std::fs::create_dir_all(builtin.join("native")).unwrap();
    std::fs::write(
        builtin.join("native").join("SKILL.md"),
        "---\nname: native\ndescription: 内置版\n---\n内置正文",
    )
    .unwrap();

    let (_, body) = get_json(router_for(state.clone()), "/api/ai/skills").await;
    assert_eq!(body.as_array().unwrap().len(), 1);
    assert_eq!(body[0]["source"], "builtin");
    assert!(
        body[0].get("conflict").is_none(),
        "没被覆盖时不该有 conflict 键"
    );

    // 删内置 → SKILL_READONLY（且文件还在）
    let (status, body) =
        send_empty(router_for(state.clone()), "DELETE", "/api/ai/skills/native").await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(body["error"], "SKILL_READONLY");
    assert_eq!(body["detail"], "「native」是内置 skill，只能停用不能删除");
    assert!(builtin.join("native").join("SKILL.md").exists());

    // 在投放口放置同名项 → 自定义版优先，带 conflict 提示，且 source = user
    std::fs::create_dir_all(user_root.join("native")).unwrap();
    std::fs::write(
        user_root.join("native").join("SKILL.md"),
        "---\nname: native\ndescription: 用户版\n---\n用户正文",
    )
    .unwrap();
    let (_, body) = get_json(router_for(state.clone()), "/api/ai/skills").await;
    assert_eq!(body.as_array().unwrap().len(), 1, "同名只留一条");
    assert_eq!(body[0]["source"], "user");
    assert_eq!(body[0]["description"], "用户版");
    assert_eq!(body[0]["conflict"], "覆盖了同名内置 skill");

    // 详情读取的也是自定义版正文
    let (_, body) = get_json(router_for(state.clone()), "/api/ai/skills/native").await;
    assert_eq!(body["content"], "用户正文");

    // 非法项（目录名与 frontmatter 的 name 不一致）照样列出来 + 带 validationError，
    // 但**详情读不了**（SKILL_INVALID）—— AIH-038 的两半
    std::fs::create_dir_all(user_root.join("broken")).unwrap();
    std::fs::write(
        user_root.join("broken").join("SKILL.md"),
        "---\nname: other-name\ndescription: x\n---\n正文",
    )
    .unwrap();
    let (_, body) = get_json(router_for(state.clone()), "/api/ai/skills").await;
    let broken = body
        .as_array()
        .unwrap()
        .iter()
        .find(|dto| dto["name"] == "other-name")
        .expect("非法项也要列出来");
    assert_eq!(
        broken["validationError"],
        "frontmatter 的 name「other-name」与目录名「broken」不一致"
    );
    let (status, body) = get_json(router_for(state.clone()), "/api/ai/skills/other-name").await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(body["error"], "SKILL_INVALID");
    assert_eq!(
        body["detail"],
        "skill「other-name」不合法，不能加载：frontmatter 的 name「other-name」与目录名「broken」不一致"
    );
}

/// 投放口自动登记（`POST /skills/rescan`）：**只补没有 frontmatter 的文件**，
/// 已有 frontmatter 的不得改动（属于手动编写的内容）。
#[tokio::test]
async fn skills_rescan_registers_plain_files_and_never_touches_frontmatter() {
    let state = state();
    let (_, user_root) = skill_dirs(&state);
    std::fs::create_dir_all(&user_root).unwrap();

    // ① 平铺 `.md`，没有 frontmatter → 补 name（文件名兜底）+ description（正文第一行）
    std::fs::write(
        user_root.join("flat-one.md"),
        "# 大标题\n这是正文。\n第二行",
    )
    .unwrap();
    // ② 已经有 frontmatter（而且**不合法**：缺 description）→ 一个字节都不许改
    let already = "---\nname: already-there\n---\n正文\n";
    std::fs::write(user_root.join("already-there.md"), already).unwrap();
    // ③ 中文文件名 → 收敛不出 kebab-case，如实报错（别静默跳过）
    std::fs::write(user_root.join("中文名.md"), "正文").unwrap();
    // ④ 空正文
    std::fs::write(user_root.join("empty-one.md"), "   \n").unwrap();

    let (status, body) = send_json(
        router_for(state.clone()),
        "POST",
        "/api/ai/skills/rescan",
        serde_json::json!({}),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(keys(&body), vec!["errors", "names", "registered", "skills"]);
    assert_eq!(body["registered"], 1);
    assert_eq!(body["names"], serde_json::json!(["flat-one"]));
    let errors: Vec<String> = body["errors"]
        .as_array()
        .unwrap()
        .iter()
        .map(|v| v.as_str().unwrap().to_string())
        .collect();
    assert_eq!(
        errors.len(),
        2,
        "两件放进来也没法用的东西要**都**说出来：{errors:?}"
    );
    assert!(
        errors
            .iter()
            .any(|e| e.contains("中文名.md") && e.contains("kebab-case")),
        "{errors:?}"
    );
    assert!(
        errors
            .iter()
            .any(|e| e.contains("empty-one.md") && e.contains("正文为空")),
        "{errors:?}"
    );

    // 补出来的 frontmatter：name 来自文件名、description 来自正文第一行（去掉了 `#`）
    let raw = std::fs::read_to_string(user_root.join("flat-one.md")).unwrap();
    assert_eq!(
        raw,
        "---\nname: flat-one\ndescription: 大标题\nversion: 1\n---\n\n# 大标题\n这是正文。\n第二行\n"
    );
    // 已经有 frontmatter 的**一个字节都没变**
    assert_eq!(
        std::fs::read_to_string(user_root.join("already-there.md")).unwrap(),
        already
    );

    // rescan 的 `skills` 是**扫描后的完整清单**（含那条非法的 already-there）
    let names: Vec<&str> = body["skills"]
        .as_array()
        .unwrap()
        .iter()
        .map(|dto| dto["name"].as_str().unwrap())
        .collect();
    assert!(names.contains(&"flat-one"), "{names:?}");
    assert!(names.contains(&"already-there"), "{names:?}");

    // 再跑一次：没有可登记的了（幂等 —— `flat-one` 现在已经有 frontmatter）
    let (_, body) = send_json(
        router_for(state.clone()),
        "POST",
        "/api/ai/skills/rescan",
        serde_json::json!({}),
    )
    .await;
    assert_eq!(body["registered"], 0);
}

/// 读 / 整篇替换 / 加一条 / 删几条 / 清空的完整一轮。
///
/// 三条约束各有一条断言：**超限报错（不静默截断）/ 手动输入的不加日期前缀 /
/// 越界下标忽略掉（不整批失败）**。
#[tokio::test]
async fn memory_endpoints_round_trip_and_report_stable_codes() {
    let state = state();
    let dir = memory_dir(&state);

    // 初始：空 + 两个上限（界面显示 "N / 100 条" 用）
    let (status, body) = get_json(router_for(state.clone()), "/api/ai/memory").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(
        keys(&body),
        vec![
            "content",
            "entryCount",
            "maxChars",
            "maxEntries",
            "path",
            "review",
            "updatedAt"
        ]
    );
    assert_eq!(body["content"], "");
    assert_eq!(body["entryCount"], 0);
    assert_eq!(
        body["maxChars"], 50099,
        "写入上限 = 100 条 × 500 字（含换行）"
    );
    assert_eq!(body["maxEntries"], 100);
    assert!(body["path"].as_str().unwrap().ends_with("memory.md"));

    // 整篇替换
    let (status, body) = send_json(
        router_for(state.clone()),
        "PUT",
        "/api/ai/memory",
        serde_json::json!({ "content": "- 甲\n- 乙\n" }),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(
        body["content"], "- 甲\n- 乙",
        "读回来去掉首尾空白（幂等往返）"
    );
    assert_eq!(body["entryCount"], 2);
    assert_eq!(
        std::fs::read_to_string(dir.join("memory.md")).unwrap(),
        "- 甲\n- 乙\n"
    );

    // 新增一条：**手动输入的不带日期前缀**（日期前缀仅由 AI 的 remember 添加）
    let (status, body) = send_json(
        router_for(state.clone()),
        "POST",
        "/api/ai/memory/entries",
        serde_json::json!({ "content": "丙" }),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["content"], "- 甲\n- 乙\n- 丙");
    assert!(
        !body["content"].as_str().unwrap().contains('['),
        "不许给用户的话加日期前缀"
    );

    // 再说一遍不算新增（判重）
    let (_, body) = send_json(
        router_for(state.clone()),
        "POST",
        "/api/ai/memory/entries",
        serde_json::json!({ "content": "丙" }),
    )
    .await;
    assert_eq!(body["entryCount"], 3);

    // 按下标删：1 = 乙；99 越界 → **忽略**（界面手里的列表可能只差一瞬间）
    let (status, body) = send_json(
        router_for(state.clone()),
        "POST",
        "/api/ai/memory/delete",
        serde_json::json!({ "indices": [1, 99] }),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["content"], "- 甲\n- 丙");

    // 空下标 = 原样返回（不清空！）
    let (_, body) = send_json(
        router_for(state.clone()),
        "POST",
        "/api/ai/memory/delete",
        serde_json::json!({ "indices": [] }),
    )
    .await;
    assert_eq!(body["content"], "- 甲\n- 丙");

    // 超限：**报错而不是静默截断**（静默截断等于丢失内容）
    let too_long = "字".repeat(50100);
    let (status, body) = send_json(
        router_for(state.clone()),
        "PUT",
        "/api/ai/memory",
        serde_json::json!({ "content": too_long }),
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(body["error"], "MEMORY_TOO_LARGE");
    assert_eq!(
        body["detail"],
        "记忆太长（50100 > 50099 字符），请删掉一些再保存"
    );
    // 失败之后**原内容还在**（没有半截写坏）
    let (_, body) = get_json(router_for(state.clone()), "/api/ai/memory").await;
    assert_eq!(body["content"], "- 甲\n- 丙");

    // 一条太长 → INVALID_ARGUMENT（**与上一档不同的码**：一个该拆短、一个该去清理）
    let (status, body) = send_json(
        router_for(state.clone()),
        "POST",
        "/api/ai/memory/entries",
        serde_json::json!({ "content": "字".repeat(501) }),
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(body["error"], "INVALID_ARGUMENT");
    assert_eq!(body["detail"], "一条记忆太长（501 > 500 字符），拆成几条");

    // 空内容 → INVALID_ARGUMENT
    let (_, body) = send_json(
        router_for(state.clone()),
        "POST",
        "/api/ai/memory/entries",
        serde_json::json!({ "content": "   " }),
    )
    .await;
    assert_eq!(body["error"], "INVALID_ARGUMENT");
    assert_eq!(body["detail"], "记的内容不能为空");

    // 清空
    let (status, body) = send_empty(router_for(state.clone()), "DELETE", "/api/ai/memory").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["content"], "");
    assert_eq!(body["entryCount"], 0);
    assert_eq!(std::fs::read_to_string(dir.join("memory.md")).unwrap(), "");
}

/// 长期记忆**也进系统提示与 run-kit**：写完立刻在 `run-kit` 里读得到（不做缓存）。
///
/// 这条连接"界面写入"与"模型可见" —— 缺少该环节会表现为"已写入但未记住"。
#[tokio::test]
async fn memory_written_from_the_ui_shows_up_in_the_run_kit_prompt() {
    let state = state();
    add_provider(&state, "p-kit", Some("KIT_KEY"));
    state
        .with(|conn| {
            conn.execute(
                "INSERT INTO ai_models (provider_id, model_id, display_name, enabled, tools, reasoning)
                 VALUES ('p-kit', 'm-1', '夹具模型', 1, 1, 0)",
                [],
            )?;
            Ok(())
        })
        .expect("插模型");
    let (_, _) = send_json(
        router_for(state.clone()),
        "PUT",
        "/api/ai/memory",
        serde_json::json!({ "content": "- 用户喜欢国风" }),
    )
    .await;

    let (status, kit) = get_json(
        router_for(state.clone()),
        "/api/ai/run-kit?providerId=p-kit&modelId=m-1",
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let prompt = kit["systemPrompt"].as_str().unwrap();
    assert!(
        prompt.contains("用户喜欢国风"),
        "刚写的记忆必须立刻进提示词（刻意不缓存）"
    );
}

/// 2026-11-14「记了长期记忆却不回读」的回归：**最新记的必须在提示词里**。
///
/// 真库那一幕：28 条 / 6361 字符，旧实现从**头**截 4000，把 11-13、11-14 新记的 12 条
/// （含三条画风校准）整段切掉，标题还谎报「现有 16/100 条」。
/// 手工把文件改大仍会超限（写入路径会拒绝，但用户能手改）—— 那时保留**最新**的若干条，
/// 并在正文里如实说明省略了几条；条数永远报文件里的真数。
#[tokio::test]
async fn newest_memory_entries_survive_even_when_the_file_is_oversized() {
    let state = state();
    add_provider(&state, "p-kit", Some("KIT_KEY"));
    state
        .with(|conn| {
            conn.execute(
                "INSERT INTO ai_models (provider_id, model_id, display_name, enabled, tools, reasoning)
                 VALUES ('p-kit', 'm-1', '夹具模型', 1, 1, 0)",
                [],
            )?;
            Ok(())
        })
        .expect("插模型");

    // 40 条 × ~300 字符 = 远超 8000：模拟用户手改大的 memory.md
    let dir = memory_dir(&state);
    std::fs::create_dir_all(&dir).unwrap();
    let entries: Vec<String> = (0..40)
        .map(|i| format!("- [2026-11-14] 第{i:02}条{}", "字".repeat(288)))
        .collect();
    std::fs::write(dir.join("memory.md"), entries.join("\n") + "\n").unwrap();

    let (status, kit) = get_json(
        router_for(state.clone()),
        "/api/ai/run-kit?providerId=p-kit&modelId=m-1",
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let prompt = kit["systemPrompt"].as_str().unwrap();
    assert!(
        prompt.contains("第39条"),
        "最新记的那条必须在（旧实现留的是最旧的）"
    );
    assert!(!prompt.contains("第00条"), "最旧的条目该让出额度");
    assert!(
        prompt.contains("更早的 ") && prompt.contains(" 条没有放进来"),
        "省略了多少条必须写在正文里：\n{prompt}"
    );
    assert!(
        prompt.contains("现有 40/100 条"),
        "标题报的是文件里的真数，不是注入了多少行"
    );
}

/// 提示词里被省略的旧条目必须**取得到**：`recall_memory` 是全量记忆的入口
/// （提示词只放最新 8000 字符，写入上限已经是 5 万）。
#[tokio::test]
async fn recall_memory_reaches_the_oldest_entries_the_prompt_left_out() {
    let state = state();
    let dir = memory_dir(&state);
    std::fs::create_dir_all(&dir).unwrap();
    let entries: Vec<String> = (0..40)
        .map(|i| format!("- [2026-11-14] 第{i:02}条{}", "字".repeat(288)))
        .collect();
    std::fs::write(dir.join("memory.md"), entries.join("\n") + "\n").unwrap();

    // 最旧的那条（提示词里肯定被省略了）能按关键词取回来
    let out = call_tool(
        &state,
        "recall_memory",
        serde_json::json!({ "query": "第00条" }),
    )
    .await
    .expect("recall_memory 应当可用（出厂 ALLOW）");
    assert!(out.content.contains("第00条"), "{}", out.content);
    assert_eq!(
        out.payload["entries"][0]["index"], 1,
        "顺序号与界面列表一致"
    );

    // 不带关键词：从最新往回翻
    let out = call_tool(&state, "recall_memory", serde_json::json!({ "limit": 5 }))
        .await
        .expect("翻页");
    assert!(out.content.contains("第39条"), "{}", out.content);
    assert_eq!(out.payload["returned"], 5);
    assert_eq!(out.payload["totalEntries"], 40);
}

/// Skills 两个写侧工具：注册 → 立刻出现在列表里 → 删除；再删报 `SKILL_NOT_FOUND`。
#[tokio::test]
async fn skill_tools_register_then_delete() {
    let state = state();
    let storage = state.media_dir().parent().unwrap().to_path_buf();

    let out = call_tool(
        &state,
        "register_skill",
        serde_json::json!({
            "name": "e2e-helper",
            "description": "给第 40 步的用例用",
            "whenToUse": "只在用例里",
            "sourceUrl": "https://example.com/skill-guide",
            "content": "## 步骤\n1. 别把它当真的规则"
        }),
    )
    .await
    .unwrap();
    assert!(
        out.content.contains("已注册 skill「e2e-helper」"),
        "{}",
        out.content
    );
    // 结构化负载是完整的 SkillDto（界面按它画卡片）
    assert_eq!(out.payload["name"], "e2e-helper");
    assert_eq!(out.payload["source"], "user");
    assert_eq!(out.payload["sourceUrl"], "https://example.com/skill-guide");
    assert!(
        out.content.contains("来源：https://example.com/skill-guide"),
        "把网页出处回给用户：{}",
        out.content
    );
    assert!(out.payload["digest"].is_string(), "{:?}", out.payload);
    // 磁盘是真源：文件真的在
    let file = storage
        .join("ai")
        .join("skills")
        .join("e2e-helper")
        .join("SKILL.md");
    assert!(file.is_file());
    assert!(
        std::fs::read_to_string(&file)
            .unwrap()
            .contains("sourceUrl: https://example.com/skill-guide"),
        "出处要落在 frontmatter 里"
    );

    // 出处写坏（不是 http/https）必须当场拒绝，不能覆盖已有 Skill
    let bad_source = call_tool(
        &state,
        "register_skill",
        serde_json::json!({
            "name": "e2e-helper",
            "description": "覆盖一版",
            "content": "新正文",
            "sourceUrl": "file:///C:/secret.txt"
        }),
    )
    .await
    .unwrap_err();
    assert_eq!(bad_source.code, "INVALID_ARGUMENT");
    assert!(std::fs::read_to_string(&file)
        .unwrap()
        .contains("sourceUrl: https://example.com/skill-guide"));

    // 同一个名字再注册一次 = 覆盖（不报错，与 Kotlin 同）
    let again = call_tool(
        &state,
        "register_skill",
        serde_json::json!({ "name": "e2e-helper", "description": "覆盖一版", "content": "新正文" }),
    )
    .await
    .unwrap();
    assert!(again.content.contains("已注册"), "{}", again.content);
    assert!(
        again.payload.get("sourceUrl").is_none(),
        "覆盖时没给出处就不该沿用旧出处：{:?}",
        again.payload
    );

    let deleted = call_tool(
        &state,
        "delete_skill",
        serde_json::json!({ "name": "e2e-helper" }),
    )
    .await
    .unwrap();
    assert_eq!(deleted.payload["deleted"], true);
    assert!(!storage
        .join("ai")
        .join("skills")
        .join("e2e-helper")
        .exists());

    let missing = call_tool(
        &state,
        "delete_skill",
        serde_json::json!({ "name": "e2e-helper" }),
    )
    .await
    .unwrap_err();
    assert_eq!(missing.code, "SKILL_NOT_FOUND");

    // 内置 skill 受保护（码原样透传，别改写成 TOOL_ERROR）
    let builtin = call_tool(
        &state,
        "delete_skill",
        serde_json::json!({ "name": "no-such-builtin" }),
    )
    .await
    .unwrap_err();
    assert_eq!(builtin.code, "SKILL_NOT_FOUND");

    std::fs::remove_dir_all(state.project_root()).ok();
}

/// S3b（2026-12-08）：手机 `recall_memory` 的只读检索端点 —— 与桌面工具共用
/// `memory::search` 的语义与措辞，`content` 可被手机直接回给模型。
#[tokio::test]
async fn memory_search_endpoint_is_read_only_and_shares_the_tool_semantics() {
    let state = state();
    let dir = memory_dir(&state);
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(
        dir.join("memory.md"),
        "- [2026-12-01] [偏好] alpha KREA 的结论\n- [2026-12-02] [推测] beta KREA 的猜测\n- [2026-12-03] [实测] gamma 无关\n",
    )
    .unwrap();

    // 关键词：全部命中、新的在前、行号与界面一致（1 起）
    let (status, body) = get_json(
        router_for(state.clone()),
        "/api/ai/memory/search?query=KREA&limit=10",
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["totalEntries"], 3);
    assert_eq!(body["matched"], 2);
    assert_eq!(body["entries"][0]["index"], 2, "beta 更新，排第一");
    assert_eq!(body["entries"][1]["index"], 1);
    assert!(
        body["content"]
            .as_str()
            .unwrap_or_default()
            .contains("匹配「KREA」"),
        "正文与桌面工具同一套措辞：{}",
        body["content"]
    );

    // 没有关键词：从最新往回翻，offset 生效
    let (status, body) = get_json(
        router_for(state.clone()),
        "/api/ai/memory/search?offset=1&limit=1",
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["offset"], 1);
    assert_eq!(body["entries"][0]["index"], 2);
    assert_eq!(body["hasMore"], true);

    // 只读：没有 POST / PUT（路由层拿不到就是 405 / 404，不会写文件）
    let before = std::fs::read_to_string(dir.join("memory.md")).unwrap();
    let (status, _) = send_json(
        router_for(state.clone()),
        "PUT",
        "/api/ai/memory/search",
        serde_json::json!({"content": "x"}),
    )
    .await;
    assert!(
        status == StatusCode::METHOD_NOT_ALLOWED || status == StatusCode::NOT_FOUND,
        "搜索端点不许写：{status}"
    );
    assert_eq!(
        std::fs::read_to_string(dir.join("memory.md")).unwrap(),
        before
    );
}

/// 2026-12-23：老记忆进「待复核」→ 用户点「确认」→ 离列；
/// 手机 AI 走 `/api/ai/memory/entries` 的写入同样只收两档（推测被拒）。
#[tokio::test]
async fn memory_review_confirm_and_ai_entry_guard() {
    let state = state();
    let dir = memory_dir(&state);
    let legacy = "- [2026-11-25] [推测] 旧猜测\n- [2026-11-26] [实测] 旧实测 [证据: #1]\n- 用户手写的一条\n";
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(dir.join("memory.md"), legacy).unwrap();

    // 待复核：只列两条老 AI 条目；只给日期 / 内容 / 证据，不带来源或确认状态。
    let (status, body) = get_json(router_for(state.clone()), "/api/ai/memory").await;
    assert_eq!(status, StatusCode::OK);
    let review = body["review"].as_array().expect("review 必须是数组");
    assert_eq!(review.len(), 2, "{body}");
    assert_eq!(review[0]["date"], "2026-11-25");
    assert_eq!(review[0]["content"], "旧猜测");
    assert_eq!(review[0]["evidence"], "");
    assert_eq!(review[0]["kind"], "推测");
    assert_eq!(review[1]["date"], "2026-11-26");
    assert_eq!(review[1]["content"], "旧实测");
    assert_eq!(review[1]["evidence"], "#1");
    for key in ["author", "confirmedAt", "conversationId", "runId"] {
        assert!(review[0].get(key).is_none(), "界面不该拿到来源字段 {key}");
    }

    // 确认第 1 条（下标 0）：正文不动，待复核里只剩第 2 条。
    let (status, body) = send_json(
        router_for(state.clone()),
        "POST",
        "/api/ai/memory/confirm",
        serde_json::json!({ "indices": [0] }),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["content"], legacy.trim());
    assert_eq!(body["review"].as_array().unwrap().len(), 1);
    assert_eq!(body["review"][0]["content"], "旧实测");

    // 越界下标忽略，不报错。
    let (status, body) = send_json(
        router_for(state.clone()),
        "POST",
        "/api/ai/memory/confirm",
        serde_json::json!({ "indices": [99] }),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["review"].as_array().unwrap().len(), 1);

    // 手机 AI 的 remember 走同一个入口：推测已退役。
    let (status, body) = send_json(
        router_for(state.clone()),
        "POST",
        "/api/ai/memory/entries",
        serde_json::json!({
            "content": "猜的结论",
            "kind": "hypothesis",
            "conversationId": "c1",
            "runId": "r1"
        }),
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(body["error"], "MEMORY_HYPOTHESIS_RETIRED");

    // 实测证据查不到 → 拒写。
    let (status, body) = send_json(
        router_for(state.clone()),
        "POST",
        "/api/ai/memory/entries",
        serde_json::json!({
            "content": "结论A",
            "kind": "measured",
            "evidence": "#999999",
            "conversationId": "c1",
            "runId": "r1"
        }),
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(body["error"], "MEMORY_EVIDENCE_NOT_FOUND");
    assert_eq!(
        std::fs::read_to_string(dir.join("memory.md")).unwrap(),
        legacy,
        "被拒的写入不能动正文"
    );

    // 手机 AI 的成功写入：带 kind / evidence / 来源的请求走核对并落来源记录。
    state
        .with(|conn| {
            conn.execute("INSERT INTO ai_conversations (id) VALUES ('c1')", [])?;
            conn.execute(
                "INSERT INTO ai_messages (id, conversation_id, seq, role, text) \
                 VALUES ('m1', 'c1', 1, 'user', '以后画幅一律 4:3 画幅')",
                [],
            )?;
            Ok(())
        })
        .unwrap();
    let (status, body) = send_json(
        router_for(state.clone()),
        "POST",
        "/api/ai/memory/entries",
        serde_json::json!({
            "content": "用户偏好 4:3 画幅",
            "kind": "preference",
            "evidence": "画幅一律 4:3 画幅",
            "conversationId": "c1",
            "runId": "r1"
        }),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["written"], 1);
    assert!(body["content"].as_str().unwrap().contains("[偏好]"));
    assert!(body["content"].as_str().unwrap().contains("[证据: 画幅一律 4:3 画幅]"));
    let review = body["review"].as_array().unwrap();
    assert_eq!(review.len(), 2, "老条目 + 新写的偏好");
    let meta: serde_json::Value = serde_json::from_str(
        &std::fs::read_to_string(dir.join("memory-meta.json")).unwrap(),
    )
    .unwrap();
    let preference = meta["entries"]
        .as_array()
        .unwrap()
        .iter()
        .find(|entry| entry["line"].as_str().unwrap_or("").contains("[偏好]"))
        .expect("新写的偏好要有来源记录");
    assert_eq!(preference["author"], "ai");
    assert_eq!(preference["conversationId"], "c1");
    assert_eq!(preference["runId"], "r1");
    let after_preference = body["content"].as_str().unwrap().to_string();

    // 没有 kind = 界面手动加一条，仍然不加日期前缀、不进待复核。
    let (status, body) = send_json(
        router_for(state.clone()),
        "POST",
        "/api/ai/memory/entries",
        serde_json::json!({ "content": "再加一条" }),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["content"], format!("{after_preference}\n- 再加一条"));
    assert_eq!(body["review"].as_array().unwrap().len(), 2);
}
