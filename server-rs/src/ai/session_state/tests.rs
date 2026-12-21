//! `session_state` 的单元测试（主体代码在 [`session_state`](super) —— 与主体分离）。

use super::*;

fn scratch(name: &str) -> PathBuf {
    crate::infra::testpaths::scratch(name)
}

/// 存取一轮：内容原样回来，`updatedAt` 会被写上，且不留临时文件。
#[test]
fn 存进去再读出来内容一致() {
    let dir = scratch("state-roundtrip");
    let mut state = SessionState::default();
    state.task = "把角色的发色调成冷银".into();
    state.plan = vec![
        PlanStep {
            step: "确认角色卡".into(),
            status: "done".into(),
        },
        PlanStep {
            step: "改提示词并出图".into(),
            status: "doing".into(),
        },
    ];
    state.facts.push(Fact {
        key: "画风".into(),
        value: "低饱和、硬光".into(),
        ..Default::default()
    });
    save(&dir, "conv-1", &state).unwrap();

    let (loaded, warning) = read(&dir, "conv-1");
    assert!(warning.is_none(), "{warning:?}");
    assert_eq!(loaded.task, state.task);
    assert_eq!(loaded.plan, state.plan);
    assert_eq!(loaded.facts, state.facts);
    assert_eq!(loaded.version, 1);
    assert!(!loaded.updated_at.is_empty(), "更新时间要写进去");
    assert_eq!(loaded.done_steps(), 1);

    let leftover = std::fs::read_dir(&dir)
        .unwrap()
        .filter_map(|entry| entry.ok())
        .any(|entry| entry.path().extension().is_some_and(|ext| ext == "tmp"));
    assert!(!leftover, "落盘不许留下 .json.tmp");
}

/// 不存在的会话 = 空状态，不是错误。
#[test]
fn 没有状态文件就是空状态() {
    let dir = scratch("state-missing");
    let (state, warning) = read(&dir, "conv-404");
    assert!(state.is_empty());
    assert!(warning.is_none());
}

/// 会话 id 会来自 HTTP，拼路径前必须校验（不许借它穿越目录）。
#[test]
fn 非法会话_id_拒绝拼路径() {
    let dir = scratch("state-id");
    for bad in ["", "../x", "a/b", "a\\b", "a b", "会话"] {
        assert!(path_for(&dir, bad).is_err(), "这个 id 不该被接受：{bad:?}");
        let (state, warning) = read(&dir, bad);
        assert!(state.is_empty());
        assert!(warning.is_some());
    }
    assert!(path_for(&dir, "conv_1-ok").is_ok());
}

/// 文件坏了：按空状态继续，但必须把原因交出来（日志要留痕）。
#[test]
fn 坏文件按空状态处理但如实报告() {
    let dir = scratch("state-corrupt");
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(dir.join("conv-1.json"), "{不是 JSON").unwrap();
    let (state, warning) = read(&dir, "conv-1");
    assert!(state.is_empty());
    assert!(
        warning
            .as_deref()
            .is_some_and(|text| text.contains("不是合法 JSON")),
        "{warning:?}"
    );
}

/// 合并语义：任务替换、计划整段替换、事实按键 upsert、未决问题替换。
#[test]
fn 更新按字段合并而不是整篇覆盖() {
    let mut state = SessionState::default();
    apply_update(
        &mut state,
        &serde_json::json!({
            "task": "第一版任务",
            "plan": [{"step": "a", "status": "pending"}],
            "facts": {"底模": "krea2"},
            "openQuestions": ["要不要 NSFW"]
        }),
    )
    .unwrap();
    apply_update(
        &mut state,
        &serde_json::json!({
            "task": "第二版任务",
            "plan": [{"step": "a", "status": "done"}, {"step": "b", "status": "doing"}],
            "facts": {"画风": "低饱和"},
            "removeFacts": ["底模"],
            "openQuestions": []
        }),
    )
    .unwrap();
    assert_eq!(state.task, "第二版任务");
    assert_eq!(state.plan.len(), 2);
    assert_eq!(state.plan[0].status, "done");
    assert_eq!(state.facts.len(), 1, "removeFacts 删掉了旧的");
    assert_eq!(state.facts[0].key, "画风");
    assert!(state.open_questions.is_empty());
}

/// 没给的字段不动（`task` 不传 = 保留原任务）。
#[test]
fn 没给的字段保持原样() {
    let mut state = SessionState {
        task: "任务".into(),
        ..Default::default()
    };
    apply_update(&mut state, &serde_json::json!({"facts": {"x": "y"}})).unwrap();
    assert_eq!(state.task, "任务");
    assert_eq!(state.facts.len(), 1);
}

/// 超限一律报错（不许静默截断），且错误要说人话。
#[test]
fn 超限报错而不是截断() {
    let mut state = SessionState::default();
    let long_task = "长".repeat(MAX_TASK_CHARS + 1);
    let err = apply_update(&mut state, &serde_json::json!({"task": long_task})).unwrap_err();
    assert_eq!(err.code, "INVALID_ARGUMENT");
    assert!(err.message.contains("当前任务太长"), "{}", err.message);

    let bad_status = apply_update(
        &mut state,
        &serde_json::json!({"plan": [{"step": "x", "status": "进行中"}]}),
    )
    .unwrap_err();
    assert_eq!(bad_status.code, "INVALID_ARGUMENT");

    let too_many: Vec<serde_json::Value> = (0..=MAX_PLAN_STEPS)
        .map(|i| serde_json::json!({"step": format!("s{i}"), "status": "pending"}))
        .collect();
    let err = apply_update(&mut state, &serde_json::json!({"plan": too_many})).unwrap_err();
    assert!(err.message.contains("最多"), "{}", err.message);
}

/// 事实塞满：不许悄悄丢最旧的，要求模型自己移除。
#[test]
fn 事实塞满时要求显式移除() {
    let mut state = SessionState::default();
    for index in 0..MAX_FACTS {
        state.facts.push(Fact {
            key: format!("k{index}"),
            value: "v".into(),
            ..Default::default()
        });
    }
    let err = apply_update(&mut state, &serde_json::json!({"facts": {"new": "v"}})).unwrap_err();
    assert_eq!(err.code, "STATE_FACTS_FULL");
    assert_eq!(state.facts.len(), MAX_FACTS, "失败时不许改动已有事实");
}

/// 注入正文：空状态不出整段；顺序固定；超长时从尾部省略并说明。
#[test]
fn 提示词只放有内容的部分并如实说明省略() {
    assert_eq!(prompt(&SessionState::default()), "");

    let state = SessionState {
        task: "改画风".into(),
        plan: vec![PlanStep {
            step: "出图".into(),
            status: "doing".into(),
        }],
        facts: vec![Fact {
            key: "底模".into(),
            value: "krea2".into(),
            ..Default::default()
        }],
        open_questions: vec!["要不要 NSFW".into()],
        ..Default::default()
    };
    let block = prompt(&state);
    assert!(block.contains("当前任务：改画风"));
    assert!(block.contains("[进行中] 出图"));
    assert!(block.contains("- 底模：krea2"));
    assert!(block.contains("- 要不要 NSFW"));
    assert!(
        block.find("当前任务").unwrap() < block.find("计划").unwrap(),
        "顺序固定：任务 → 计划 → 事实"
    );

    let mut huge = state;
    huge.facts = (0..MAX_FACTS)
        .map(|index| Fact {
            key: format!("k{index}"),
            value: "值".repeat(MAX_FACT_VALUE_CHARS),
            ..Default::default()
        })
        .collect();
    let block = prompt(&huge);
    assert!(block.encode_utf16().count() <= PROMPT_CHARS + 100);
    assert!(block.contains("后面还有内容没放进来"), "{block}");
    // 未决问题是**必须回答**的那段：截断从尾部删，它必须活下来（2026-12-11 审计 R6）。
    assert!(
        block.contains("- 要不要 NSFW"),
        "超限时未决问题不许最先被丢：\n{block}"
    );
}

/// 整篇超过 `MAX_CHARS` 时写入失败（不是写到一半）。
#[test]
fn 整篇超限时写入失败() {
    let dir = scratch("state-too-large");
    let state = SessionState {
        facts: (0..MAX_FACTS)
            .map(|index| Fact {
                key: format!("f{index}"),
                value: "x".repeat(MAX_FACT_VALUE_CHARS),
                ..Default::default()
            })
            .collect(),
        ..Default::default()
    };
    let err = save(&dir, "conv-1", &state).unwrap_err();
    assert_eq!(err.code, "STATE_TOO_LARGE");
    assert!(!dir.join("conv-1.json").exists(), "失败时不许留下半个文件");
}

/// 事实的**来源与时间**：模型写的标"模型"，自动沉淀的标哪一跑；
/// 旧文件只有 key / value，也必须照常读进来（缺省即空串）。
#[test]
fn 事实记下来源与时间_旧文件缺这两项也能读() {
    let mut state = SessionState::default();
    apply_update_from(
        &mut state,
        &serde_json::json!({"facts": {"最近产出": "#2280"}}),
        "自动沉淀 Run 12345678",
        "2026-12-08T12:55:55.042Z",
    )
    .unwrap();
    let fact = &state.facts[0];
    assert_eq!(fact.source, "自动沉淀 Run 12345678");
    assert_eq!(fact.at, "2026-12-08T12:55:55.042Z");
    let block = prompt(&state);
    assert!(
        block.contains("（自动沉淀 Run 12345678 · 2026-12-08）"),
        "注入正文要带来源与日期：\n{block}"
    );

    // 默认入口是"模型"写的，时间取现在。
    let mut model_state = SessionState::default();
    apply_update(
        &mut model_state,
        &serde_json::json!({"facts": {"底模": "krea2"}}),
    )
    .unwrap();
    assert_eq!(model_state.facts[0].source, "模型");
    assert!(model_state.facts[0].at.ends_with('Z'));

    // 旧文件（只有 key / value）：不许整篇判成坏文件。
    let dir = scratch("state-old-fact");
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(
        dir.join("conv-old.json"),
        r#"{"version":1,"task":"旧任务","facts":[{"key":"底模","value":"krea2"}]}"#,
    )
    .unwrap();
    let (loaded, warning) = read(&dir, "conv-old");
    assert!(warning.is_none(), "{warning:?}");
    assert_eq!(loaded.facts[0].value, "krea2");
    assert!(loaded.facts[0].source.is_empty());
    assert!(loaded.facts[0].at.is_empty());
}

/// 已加载 Skill：同名的覆盖 digest 与时间（不堆条数）；记录满了挤掉最旧的一条，
/// 并且**必须说明挤掉了谁**（不许静默少一条）。
#[test]
fn 已加载_skill_同名覆盖_满了挤最旧并说明() {
    let mut state = SessionState::default();
    assert!(remember_loaded_skill(&mut state, "a", "d1", "2026-12-08T10:00:00Z").is_none());
    assert!(remember_loaded_skill(&mut state, "a", "d2", "2026-12-08T11:00:00Z").is_none());
    assert_eq!(state.loaded_skills.len(), 1, "同名不该占两条");
    assert_eq!(state.loaded_skills[0].digest, "d2");
    assert_eq!(state.loaded_skills[0].at, "2026-12-08T11:00:00Z");

    for index in 0..MAX_LOADED_SKILLS - 1 {
        remember_loaded_skill(
            &mut state,
            &format!("s{index}"),
            "d",
            &format!("2026-12-08T12:{index:02}:00Z"),
        );
    }
    assert_eq!(state.loaded_skills.len(), MAX_LOADED_SKILLS);
    let note = remember_loaded_skill(&mut state, "new-one", "d", "2026-12-08T13:00:00Z")
        .expect("记录满了必须说明挤掉了哪一条");
    assert!(note.contains("挤出去"), "{note}");
    assert_eq!(state.loaded_skills.len(), MAX_LOADED_SKILLS);
    assert!(state.loaded_skills.iter().any(|skill| skill.name == "new-one"));
    assert!(
        !state.loaded_skills.iter().any(|skill| skill.name == "a"),
        "被挤掉的应该是时间最早的那一条"
    );
}

/// 已加载 Skill 进注入正文；累计计数**不进**（每跑都变会废掉前缀缓存）。
#[test]
fn 提示词带上已加载_skill_但累计计数不进提示词() {
    let mut state = SessionState::default();
    remember_loaded_skill(
        &mut state,
        "anima-prompt",
        "3f5c04eb06a716a1",
        "2026-12-08T10:00:00Z",
    );
    bump_counter(&mut state, "runs", 2);
    bump_counter(&mut state, "toolCalls", 7);
    bump_counter(&mut state, "runs", 1);
    assert_eq!(state.counters["runs"], 3);
    let block = prompt(&state);
    assert!(block.contains("已加载的 Skill"), "{block}");
    assert!(block.contains("- anima-prompt（3f5c04eb）"), "{block}");
    assert!(
        !block.contains("本会话累计"),
        "计数每跑都变，放进系统提示会把跨 Run 的前缀缓存整段作废：\n{block}"
    );
    // 工具读数也不含计数（同一份正文）。
    assert!(!render_for_tool(&state).contains("本会话累计"));
}

/// 只改计数时**不许顶新 `updatedAt`**：界面上的"更新于"要能回答"这份状态是不是过时的"，
/// 每次收尾都刷新时间会让它永远显示刚刚（2026-12-11 审计 R5）。
#[test]
fn 计数落盘不顶新更新时间_内容变化才刷新() {
    let dir = scratch("state-keep-time");
    let mut state = SessionState::default();
    state.task = "改画风".into();
    state.updated_at = "2026-12-08T00:00:00.000Z".into();
    bump_counter(&mut state, "runs", 1);
    save_keeping_time(&dir, "c1", &state).unwrap();
    let (loaded, warning) = read(&dir, "c1");
    assert!(warning.is_none(), "{warning:?}");
    assert_eq!(
        loaded.updated_at, "2026-12-08T00:00:00.000Z",
        "计数不是内容，不许刷新内容时间"
    );

    // 内容真的变了（普通 save）：时间必须刷新。
    save(&dir, "c1", &loaded).unwrap();
    let (touched, _) = read(&dir, "c1");
    assert_ne!(touched.updated_at, "2026-12-08T00:00:00.000Z");
}

/// 工具结果里那行计划进度：有 doing 就报它，全完成就明说，blocked 不冒充下一步。
#[test]
fn 计划进度一行报当前步骤() {
    let mut state = SessionState::default();
    assert_eq!(progress_line(&state), "");
    state.plan = vec![
        PlanStep {
            step: "定风格".into(),
            status: "done".into(),
        },
        PlanStep {
            step: "写提示词".into(),
            status: "doing".into(),
        },
        PlanStep {
            step: "出图".into(),
            status: "pending".into(),
        },
    ];
    let line = progress_line(&state);
    assert!(line.contains("1/3"), "{line}");
    assert!(line.contains("第 2 步「写提示词」（进行中）"), "{line}");

    state.plan[1].status = "blocked".into();
    let line = progress_line(&state);
    assert!(line.contains("第 3 步「出图」（待办）"), "{line}");

    for step in &mut state.plan {
        step.status = "done".into();
    }
    assert!(progress_line(&state).contains("计划全部完成（3/3）"));
}

/// 自检闸门：登记幂等、排在计划之前注入、必须带证据才能勾过、换任务自动清账。
///
/// 这一组守的是"B 端唯一能真的拦住提交的东西"：`comfy_submit` 入口读的就是
/// [`pending_gate_labels`]，所以"待过"的判定与清账规则必须在这里钉死。
#[test]
fn 自检闸门_登记幂等_带证据才能过_换任务清账() {
    let mut state = SessionState::default();
    state.task = "石阶全身 2.5D".into();

    // 登记：同名不重复，passed 也不会被重置回待办
    let labels = vec!["构图与空间".to_string(), "画风脊椎".to_string()];
    let first = register_gates(&mut state, &labels, "skill:prompt-engine")
        .expect("第一次登记要告诉模型登记了哪几条");
    assert!(first.contains("构图与空间") && first.contains("画风脊椎"), "{first}");
    assert!(first.contains("comfy_submit"), "要说明没过完会被拒：{first}");
    let again = register_gates(&mut state, &labels, "skill:prompt-engine");
    assert!(again.is_none(), "重复加载同一份不该再报一次");
    assert_eq!(state.gates.len(), 2);

    // 没过之前两条都在待办里
    assert_eq!(
        state.pending_gates().map(|g| g.label.clone()).collect::<Vec<_>>(),
        vec!["构图与空间", "画风脊椎"]
    );

    // 没写证据 -> 拒，且整次更新不落（状态还是两条待办）
    let bad = serde_json::json!({ "gates": [{ "label": "构图与空间", "status": "passed" }] });
    let err = apply_update(&mut state, &bad).unwrap_err();
    assert_eq!(err.code, "GATE_EVIDENCE_REQUIRED");
    assert!(err.message.contains("evidence"));
    assert_eq!(state.pending_gates().count(), 2);

    // 证据太短同样拒（8 字下限）
    let short = serde_json::json!({
        "gates": [{ "label": "构图与空间", "status": "passed", "evidence": "过了" }]
    });
    assert_eq!(
        apply_update(&mut state, &short).unwrap_err().code,
        "GATE_EVIDENCE_REQUIRED"
    );

    // 带证据 -> 过一条，剩一条
    let ok = serde_json::json!({
        "gates": [{
            "label": "构图与空间",
            "status": "passed",
            "evidence": "全身容纳句与 slot4 细节密度按远景档核对过"
        }]
    });
    apply_update(&mut state, &ok).unwrap();
    assert_eq!(state.pending_gates().count(), 1);
    assert_eq!(state.passed_gates(), 1);

    // 注入顺序：闸门在计划之前（截断从尾部删，排后面就第一个被丢）
    state.plan = vec![PlanStep {
        step: "写提示词".into(),
        status: "doing".into(),
    }];
    let text = prompt(&state);
    let gate_at = text.find("自检闸门").expect("提示词里要有闸门");
    let plan_at = text.find("计划").expect("提示词里要有计划");
    assert!(gate_at < plan_at, "闸门必须排在计划之前：{text}");
    assert!(text.contains("[待过] 画风脊椎"), "{text}");

    // 换任务：上一单没勾完的闸门不许把新任务卡死
    let switched = serde_json::json!({ "task": "换一张竖幅全身" });
    apply_update(&mut state, &switched).unwrap();
    assert!(state.gates.is_empty(), "换任务后旧闸门应当清掉");
}

#[test]
fn 无变化的更新不算变化_增量回执不回显整份状态() {
    let mut state = SessionState::default();
    let first = serde_json::json!({
        "task": "整理这组图",
        "plan": [{"step": "确认角色卡", "status": "done"}, {"step": "出图", "status": "doing"}],
        "facts": {"底模": "krea2", "尺寸": "1024x1024"}
    });
    apply_update(&mut state, &first).unwrap();
    let before = state.clone();

    // 同样的语义内容再写一次：事实的 source / at 会变，但内容没变。
    apply_update(&mut state, &first).unwrap();
    assert!(
        same_content(&before, &state),
        "只有事实的来源/时间变了，不算内容变化"
    );

    // 只改一条事实：回执只说这一条，不把整份状态抄回来。
    let second = serde_json::json!({ "facts": {"底模": "anima"} });
    apply_update(&mut state, &second).unwrap();
    let delta = render_update_delta(&before, &state);
    assert!(delta.contains("更新 底模"), "{delta}");
    assert!(delta.contains("当前共 2 条"), "{delta}");
    assert!(!delta.contains("整理这组图"), "不该回显没变的任务：{delta}");
    assert!(!delta.contains("确认角色卡"), "不该回显没变的计划：{delta}");
    assert!(!delta.contains("尺寸"), "不该回显没变的事实：{delta}");

    // 只改计划：回执给当前进度，不给整份计划列表。
    let third = serde_json::json!({
        "plan": [{"step": "确认角色卡", "status": "done"}, {"step": "出图", "status": "done"}]
    });
    apply_update(&mut state, &third).unwrap();
    let delta = render_update_delta(&before, &state);
    assert!(delta.contains("计划已更新：计划全部完成（2/2）"), "{delta}");
    assert!(!delta.contains("确认角色卡"), "{delta}");
}

/// 自检闸门没过完时，计划不能全部标 done（2026-12-21）。
///
/// 真库现场：3 个闸门 0/3 从未 passed，但「自检并交付」每一步都被标成 done ——
/// 闸门只在 `comfy_submit` 入口拦，只写文本时完全不起作用。
#[test]
fn 闸门没过完时计划不能全部标done() {
    let mut state = SessionState::default();
    state.task = "写提示词".into();
    register_gates(
        &mut state,
        &["构图与空间".to_string(), "画风脊椎".to_string()],
        "skill:prompt-engine",
    );

    let all_done = serde_json::json!({
        "plan": [
            {"step": "写提示词", "status": "done"},
            {"step": "自检并交付", "status": "done"}
        ]
    });
    let err = apply_update(&mut state, &all_done).unwrap_err();
    assert_eq!(err.code, "SELF_CHECK_PENDING");
    assert!(
        err.message.contains("构图与空间") && err.message.contains("evidence"),
        "要列出没过的闸门并告诉模型怎么过：{}",
        err.message
    );
    // 留一步没完成：照常写
    let partial = serde_json::json!({
        "plan": [
            {"step": "写提示词", "status": "done"},
            {"step": "自检并交付", "status": "doing"}
        ]
    });
    apply_update(&mut state, &partial).unwrap();
    assert_eq!(state.done_steps(), 1);

    // 同一次更新里把闸门都过完（带证据）再标 done：通过
    let both = serde_json::json!({
        "plan": [
            {"step": "写提示词", "status": "done"},
            {"step": "自检并交付", "status": "done"}
        ],
        "gates": [
            {"label": "构图与空间", "status": "passed", "evidence": "全身容纳句与 slot4 细节密度按远景档核对过"},
            {"label": "画风脊椎", "status": "passed", "evidence": "画风卡七槽逐项对照，无缺槽"}
        ]
    });
    apply_update(&mut state, &both).unwrap();
    assert_eq!(state.done_steps(), 2);
    assert_eq!(state.pending_gates().count(), 0);
}
