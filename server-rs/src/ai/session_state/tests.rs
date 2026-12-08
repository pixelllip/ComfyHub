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
        })
        .collect();
    let block = prompt(&huge);
    assert!(block.encode_utf16().count() <= PROMPT_CHARS + 100);
    assert!(block.contains("后面还有内容没放进来"), "{block}");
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
            })
            .collect(),
        ..Default::default()
    };
    let err = save(&dir, "conv-1", &state).unwrap_err();
    assert_eq!(err.code, "STATE_TOO_LARGE");
    assert!(!dir.join("conv-1.json").exists(), "失败时不许留下半个文件");
}
