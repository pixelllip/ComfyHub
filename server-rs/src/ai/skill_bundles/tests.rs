//! `skill_bundles` 的单元测试（主体在 [`skill_bundles`](super)）。

use super::*;

fn installed(names: &[&str]) -> Vec<String> {
    names.iter().map(|n| n.to_string()).collect()
}

#[test]
fn 出厂定义的名字与档位都对得上_且不重复() {
    let bundles = defaults();
    assert!(!bundles.is_empty());
    let mut seen_bundles: Vec<String> = Vec::new();
    for bundle in &bundles {
        assert!(
            crate::ai::skills::validate_name(&bundle.name).is_ok(),
            "组合名要是 kebab-case：{}",
            bundle.name
        );
        assert!(!bundle.title.trim().is_empty(), "{} 没有标题", bundle.name);
        assert!(!bundle.triggers.is_empty(), "{} 没有触发词", bundle.name);
        assert!(
            !seen_bundles.contains(&bundle.name),
            "组合名重复：{}",
            bundle.name
        );
        seen_bundles.push(bundle.name.clone());

        // 同一个名字不许同时躺在两档里（判档会偏向更严的那一档，但那是兜底，不是写法）
        for name in bundle.all_names() {
            if name.contains(WILDCARD) {
                // 2026-12-12 起通配也可以落在默认档（`anima-prompting` 的 `anima-*`）：
                // 默认档的通配说的是"装了几份就启用几份"，没装不算这一组缺项。
                assert!(
                    bundle.required.iter().any(|r| r.trim() == name)
                        || bundle.default.iter().any(|d| d.trim() == name),
                    "{} 的通配 {} 只能出现在必载或默认档（可选档的通配没有勾选入口）",
                    bundle.name,
                    name
                );
                continue;
            }
            let tiers = [
                bundle.required.iter().any(|r| r.trim() == name),
                bundle.default.iter().any(|d| d.trim() == name),
                bundle.optional.iter().any(|o| o.trim() == name),
            ];
            assert_eq!(
                tiers.iter().filter(|t| **t).count(),
                1,
                "{} 里 {name} 出现在不止一档",
                bundle.name
            );
            assert!(
                crate::ai::skills::validate_name(&name).is_ok(),
                "{} 的名字不合法：{name}",
                bundle.name
            );
        }
    }
}

#[test]
fn 必载项都是出厂包里就有的名字() {
    // 这条防的是"出厂组合点了一个本机根本没有的 skill 名"：
    // 那种错误在界面上表现为"必载的那份一直缺失"，而每次都要人去猜是不是没装。
    //
    // ⚠ 通配条目**不在源码树上断言**：`anima-*` 那一族是用户在
    // `<storage>\ai\skills` 里自己装的，出厂包里本来就没有。它的缺失由
    // [`expand`] 在运行期如实报出来（见 `展开通配并报出缺失的必载`）。
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("..")
        .join("skills")
        .join("builtin");
    if !root.is_dir() {
        return; // 发布包里没有源码树：这条只在源码树上检查
    }
    let names: Vec<String> = std::fs::read_dir(&root)
        .unwrap()
        .filter_map(|e| e.ok())
        .filter(|e| e.path().is_dir())
        .map(|e| e.file_name().to_string_lossy().to_string())
        .collect();
    for bundle in defaults() {
        for pattern in &bundle.required {
            if pattern.contains(WILDCARD) {
                continue;
            }
            assert!(
                names.contains(pattern),
                "{} 的必载项 {pattern} 不在 skills/builtin 里",
                bundle.name
            );
        }
    }
}

#[test]
fn 判档顺序是必载大于默认大于可选() {
    let required = vec!["a".to_string()];
    let default = vec!["b".to_string()];
    let optional = vec!["c".to_string()];
    assert_eq!(
        classify(&required, &default, &optional, "a"),
        Some(SkillTier::Required)
    );
    assert_eq!(
        classify(&required, &default, &optional, "b"),
        Some(SkillTier::Default)
    );
    assert_eq!(
        classify(&required, &default, &optional, "c"),
        Some(SkillTier::Optional)
    );
    assert_eq!(classify(&required, &default, &optional, "d"), None);
    assert_eq!(classify(&required, &default, &optional, "  "), None);
    // 写错位置时偏向更严的一档
    assert_eq!(
        classify(&required, &default, &["a".to_string()], "a"),
        Some(SkillTier::Required)
    );
    assert!(SkillTier::Required.removable() == false);
    assert!(SkillTier::Default.removable());
}

#[test]
fn 通配只按前缀匹配() {
    // 2026-12-12 起 `anima-*` 落在 anima-prompting 的**默认档**（训练退出必载），
    // 所以这里判的是默认档的前缀匹配，不再判必载。
    let bundle = find("anima-prompting").unwrap();
    assert_eq!(bundle.classify("anima-prompt"), Some(SkillTier::Default));
    assert_eq!(
        bundle.classify("anima-nsfw-prompt"),
        Some(SkillTier::Default)
    );
    assert_eq!(bundle.classify("anima"), None);
    assert_eq!(bundle.classify("xanima-prompt"), None);
    // 必载档只剩具体名字：`three-view-prompt` 在 character-assets 里仍是必载
    let assets = find("character-assets").unwrap();
    assert_eq!(
        assets.classify("three-view-prompt"),
        Some(SkillTier::Required)
    );
    assert_eq!(assets.classify("anima-prompt"), None);
    // 通配不参与默认 / 可选的匹配：写进默认档的 `a-*` 不会让任意 a-xxx 变成默认
    let default = vec!["a-*".to_string()];
    assert_eq!(
        classify(&[], &default, &[], "a-1"),
        Some(SkillTier::Default)
    );
}

#[test]
fn 必载项不受用户选择影响() {
    let bundle = find("character-prompt").unwrap();
    // 用户把默认项全勾掉，只留必载
    let chosen: Vec<String> = vec!["prompt-engine".to_string()];
    let enabled = bundle.enabled_for(&chosen);
    assert!(enabled.contains(&"prompt-engine".to_string()));
    assert!(!enabled.contains(&"part-asset-sheet".to_string()));
    // 用户把必载项"勾掉"也勾不掉：它本来就不在 chosen 里，结果里照样有
    assert!(bundle
        .enabled_for(&[])
        .contains(&"prompt-engine".to_string()));
}

#[test]
fn 默认项要用户勾上才算数_可选项同样() {
    let bundle = find("image-generation").unwrap();
    let chosen: Vec<String> = vec!["krea-2".to_string()];
    let enabled = bundle.enabled_for(&chosen);
    assert_eq!(enabled, vec!["krea-2".to_string()]);
    // 默认项没勾 = 用户去掉了
    let defaults = selected_defaults(&bundle, &chosen);
    assert_eq!(defaults, vec!["krea-2".to_string()]);
}

#[test]
fn 展开通配并报出缺失的必载() {
    // 2026-12-12 起 character-assets 的必载只剩一个具体名字（训练退出必载栏），
    // 通配展开由下面 `默认档的通配装几份就启用几份_没装不算缺项` 负责。
    let bundle = find("character-assets").unwrap();
    let (resolved, missing) = expand(&bundle, &installed(&["three-view-prompt"]));
    assert!(missing.is_empty());
    assert_eq!(resolved, vec!["three-view-prompt".to_string()]);

    // 本机一份都没有：必载如实报出来，不能表现成"这一组照常跑完了"
    let (resolved, missing) = expand(&bundle, &installed(&[]));
    assert!(resolved.is_empty());
    assert_eq!(missing, vec!["three-view-prompt".to_string()]);

    // 必载里写通配的语义没变：用它所在的组钉住（`character-assets` 现在不用通配了）
    let probe = SkillBundle {
        name: "probe".to_string(),
        title: "探针".to_string(),
        triggers: installed(&["探针"]),
        required: installed(&["anima-*"]),
        default: vec![],
        optional: vec![],
    };
    let (resolved, missing) = expand(&probe, &installed(&["anima-prompt", "anima-scene-prompt"]));
    assert!(missing.is_empty());
    assert_eq!(
        resolved,
        vec!["anima-prompt".to_string(), "anima-scene-prompt".to_string()]
    );
    // 一份 anima 都没装：必载通配要如实报出来
    let (resolved, missing) = expand(&probe, &installed(&["three-view-prompt"]));
    assert!(resolved.is_empty());
    assert_eq!(missing, vec!["anima-*".to_string()]);
}

#[test]
fn 默认档的通配装几份就启用几份_没装不算缺项() {
    // `anima-prompting` 的 `anima-*` 在默认档：它说的是"装了几份就启用几份"。
    // 装 0 份时它既不在启用名单里，也不进 `missingRequired`（那是必载的缺项）。
    let bundle = find("anima-prompting").unwrap();
    // 编辑器里默认勾上的是**具体名字**；`anima-*` 这一行不可取消，跟着一起算。
    let chosen = bundle.default.clone();

    let none: Vec<String> = vec![];
    let enabled = bundle.enabled_names(&chosen, &none);
    // ① 与 `enabled_for` 同一条：通配条目本身（`anima-*`）在「将启用」里不算；
    // ② 展开出来的具体名字按本机清单算：装 0 份就是一张空表，不是少一项必载。
    assert!(
        !enabled.iter().any(|n| n.contains(WILDCARD)),
        "没装就不该冒出一个带星号的名字：{enabled:?}"
    );
    assert!(expand(&bundle, &none).1.is_empty(), "默认档没装不算缺项");

    let two = installed(&["anima-prompt", "three-view-prompt", "anima-scene-prompt"]);
    assert_eq!(
        bundle.enabled_names(&chosen, &two),
        vec!["anima-prompt".to_string(), "anima-scene-prompt".to_string()],
        "通配展开成具体名字，且按本机清单的顺序；别的前缀不许混进来"
    );

    // 展开后的名单与 `enabled_for`（不展开的那份）必须是同一套判据：
    // 默认档去掉 `anima-*` 这一条后，两者给出的具体名字应当一致。
    let plain = SkillBundle {
        default: vec![],
        ..bundle.clone()
    };
    assert!(plain.enabled_names(&chosen, &two).is_empty());

    // 与不展开的 `enabled_for` 对齐：用户对具体名字的勾选两边都算数。
    // 这一组只有通配时没有具体名字可勾，于是「勾了什么」不该凭空冒出来。
    assert!(!bundle
        .enabled_for(&[])
        .contains(&"aesthetic-direction".to_string()));
    let with_specific = SkillBundle {
        default: installed(&["a", "anima-*"]),
        ..bundle.clone()
    };
    assert_eq!(
        with_specific.enabled_for(&installed(&["a"])),
        vec!["a".to_string(), "anima-*".to_string()],
        "不展开那份照旧带通配；展开这份给出具体名字"
    );
    assert_eq!(
        with_specific.enabled_names(&installed(&["a"]), &two),
        vec![
            "a".to_string(),
            "anima-prompt".to_string(),
            "anima-scene-prompt".to_string()
        ]
    );
}

#[test]
fn 训练不进必载栏() {
    // 2026-12-12 用户定："训练 skill 暂不考虑"。训练相关的字眼出现在任何一组的
    // **必载**档，都意味着"用户只是要写张提示词"也会被强推训练方法论。
    for bundle in defaults() {
        for name in &bundle.required {
            let lower = name.to_lowercase();
            assert!(
                !lower.contains("lora") && !lower.contains("train"),
                "{} 的必载档里还有训练相关的 {}",
                bundle.name,
                name
            );
        }
    }
    assert!(
        bundles_containing("lora-training").is_empty(),
        "训练已经从技能组合里移除"
    );
}

#[test]
fn 出厂定义覆盖了本机两处_skill_目录里的工作用_skill() {
    // 组合是"按任务预先定好要读哪几份"，可 `<storage>\ai\skills` 里还有一批装好的
    // skill 在出厂定义里一份都没有 —— 用户在编辑器里根本看不见它们，只能靠模型
    // 自己在目录里现挑（2026-11-20 那次"漏读骨架"就是这么来的）。
    //
    // 这条只要求"有名字能点"，不要求它们在默认档：装了什么就该能勾什么。
    //
    // ⚠ 白名单是按**功能**判的，不按名字前缀：实验类（`*-test` / `e2e-*`）、
    // 演示类（`hello-*`）、以及没有组合场景的辅助 skill 不必进组合。
    let mut roots: Vec<std::path::PathBuf> = vec![std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("..")
        .join("skills")
        .join("builtin")];
    // 本机数据目录（`data-dir.json` 指着的那个）里用户自己装的
    let data_dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("..")
        .join("data-dir.json");
    if let Ok(text) = std::fs::read_to_string(&data_dir) {
        if let Ok(json) = serde_json::from_str::<serde_json::Value>(&text) {
            if let Some(dir) = json.get("dataDir").and_then(|v| v.as_str()) {
                roots.push(
                    std::path::Path::new(dir)
                        .join("storage")
                        .join("ai")
                        .join("skills"),
                );
            }
        }
    }
    roots.push(
        std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("..")
            .join("storage")
            .join("ai")
            .join("skills"),
    );

    let covered: Vec<String> = defaults().into_iter().flat_map(|b| b.all_names()).collect();
    let mut uncovered: Vec<String> = Vec::new();
    for root in &roots {
        let Ok(entries) = std::fs::read_dir(root) else {
            continue; // 这台机器上没有这个目录（发布包里就没有源码树）
        };
        for entry in entries.filter_map(|e| e.ok()) {
            if !entry.path().is_dir() {
                continue;
            }
            let name = entry.file_name().to_string_lossy().to_string();
            if !entry.path().join("SKILL.md").is_file() {
                continue;
            }
            if covered.iter().any(|pattern| matches(pattern, &name)) {
                continue;
            }
            uncovered.push(name);
        }
    }
    uncovered.sort();
    uncovered.dedup();
    assert!(
        uncovered.is_empty(),
        "这些装着的 skill 在出厂组合里一份都没有，用户勾不到：{uncovered:?}"
    );
}

#[test]
fn 同一份_skill_只出现在一个组合里_除非登记为跨组共用() {
    // 同一个名字躺在两组里，编辑器里就会出现两个勾选框、两处"将启用"的名单，
    // 而用户只勾其中一处 —— 这是"我明明勾了它却没生效"的经典来源。
    // 例外只认两个：
    // ① `card-writer` / `style-reverse`：写回卡片、反推画风这两件事，写成品提示词、
    //    设定图、定画风三组都会用到（`aesthetic-direction` 同样在三组里出现）；
    // ② `music-video-subtitle-generator`：MV 贴字既属视频（画面）也属音乐（歌词）。
    let shared: &[&str] = &[
        "style-reverse",
        "three-view-prompt",
        "part-asset-sheet",
        "music-video-subtitle-generator",
    ];
    let all = defaults();
    for bundle in &all {
        for name in bundle.all_names() {
            if shared.iter().any(|s| *s == name) {
                continue;
            }
            let owners: Vec<String> = all
                .iter()
                .filter(|b| b.classify(&name).is_some())
                .map(|b| b.name.clone())
                .collect();
            assert_eq!(
                owners,
                vec![bundle.name.clone()],
                "{name} 同时出现在 {owners:?} 里"
            );
        }
    }
}

#[test]
fn 触发词不撞_除非登记在册() {
    // 触发器按"话里出现任意一个触发词"判，所以**一个触发词同时命中两组**就是
    // 编辑器里两组一起亮、用户还得自己挑。这条盯的是"别添新撞车"，不是"一个都不许有"。
    //
    // 判据与 [`ambiguous_triggers`] 同一条（名字里含触发词，或触发词里含 ≥4 字的
    // 名字）。截至 2026-12-12 实际只有一处：
    //   `anima` ↔ `3d-animation-short-generator` —— 名字里带 anima 就算，
    //   是误报，但"两组都亮"比"漏掉一个"安全，所以留着并登记在这里。
    // 新增组合或改触发词之后，这张清单要跟着改；改不动就说明撞车真的变多了。
    let mut found: Vec<String> = Vec::new();
    for bundle in &defaults() {
        for (trigger, owner, name) in ambiguous_triggers(bundle, &defaults()) {
            found.push(format!("{} 组：{trigger} ↔ {owner}/{name}", bundle.name));
        }
    }
    found.sort();
    let mut expected: Vec<String> = [
        "anima-prompting 组：Anima ↔ video-production/3d-animation-short-generator",
        "anima-prompting 组：anima ↔ video-production/3d-animation-short-generator",
    ]
    .into_iter()
    .map(|s| s.to_string())
    .collect();
    expected.sort();
    assert_eq!(
        found, expected,
        "出厂组合之间出现了新的触发词撞车：先把触发词收窄，收不动再登记在这里并写清理由"
    );
}

#[test]
fn 出厂定义可以序列化成界面直接读的形状() {
    let json = serde_json::to_value(defaults()).unwrap();
    let first = &json[0];
    for key in [
        "name", "title", "triggers", "required", "default", "optional",
    ] {
        assert!(first.get(key).is_some(), "界面要读的键缺了：{key}");
    }
    // 键名是 camelCase（与其它界面端点一致）
    assert!(first.get("whenToUse").is_none());
}

#[test]
fn 落盘的形状与本模块的_dto_同形() {
    // 用户改动落盘用的是同一个结构（`<storage>\ai\skill-bundles.json`）：
    // 这里钉住"存进去再读回来还是同一组"，免得字段名一处改了另一处没跟上。
    let bundle = find("style-direction").unwrap();
    let text = serde_json::to_string(&bundle).unwrap();
    let back: SkillBundle = serde_json::from_str(&text).unwrap();
    assert_eq!(back, bundle);
}

#[test]
fn 可读配置样例与出厂常量逐组一致() {
    // `config\skill-bundles.default.json` 是给人看的样例（改配置时照着它改）。
    // 样例与常量一旦分叉，改的人会按样例改，而实际生效的是常量 —— 那种分叉查不出来。
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("..")
        .join("config")
        .join("skill-bundles.default.json");
    let Ok(text) = std::fs::read_to_string(&path) else {
        return; // 发布包里没有源码树配置：这条只在源码树上检查
    };
    let json: serde_json::Value = serde_json::from_str(&text).unwrap();
    assert_eq!(
        json.get("version").and_then(|v| v.as_u64()),
        Some(BUNDLES_VERSION as u64),
        "样例的 version 与 BUNDLES_VERSION 不一致"
    );
    let bundles: Vec<SkillBundle> =
        serde_json::from_value(json.get("bundles").unwrap().clone()).unwrap();
    assert_eq!(bundles, defaults(), "样例与出厂常量不一致");
}

#[test]
fn 用户原话命中组合后启用必载和默认_可选不自动启用() {
    let installed = installed(&[
        "prompt-engine",
        "three-view-prompt",
        "style-reverse",
        "part-asset-sheet",
    ]);
    let active = active_for_input("帮我用角色卡写一段提示词", &installed, &HashMap::new());
    let character = active
        .iter()
        .find(|bundle| bundle.name == "character-prompt")
        .expect("角色卡 / 提示词应命中 character-prompt");
    assert!(character.matched_triggers.contains(&"角色卡".to_string()));
    assert_eq!(
        character.enabled,
        vec![
            "prompt-engine".to_string(),
            "three-view-prompt".to_string()
        ],
        "必载必在；默认项出厂默认启用；可选 style-reverse 不应自动启用"
    );
    assert!(character.missing_required.is_empty());

    // 用户把默认项取消、改勾可选：宿主按本轮勾选落地；必载仍取消不掉。
    let mut chosen = HashMap::new();
    chosen.insert(
        "character-prompt".to_string(),
        vec!["style-reverse".to_string()],
    );
    let active = active_for_input("帮我用角色卡写一段提示词", &installed, &chosen);
    let character = active
        .iter()
        .find(|bundle| bundle.name == "character-prompt")
        .unwrap();
    assert_eq!(
        character.enabled,
        vec!["prompt-engine".to_string(), "style-reverse".to_string()]
    );
}

#[test]
fn 没有命中触发词就不启用任何组合_必载缺失要如实报() {
    assert!(active_for_input("今天天气如何", &installed(&["prompt-engine"]), &HashMap::new())
        .is_empty());

    let active = active_for_input(
        "做一张三视图设定图",
        &installed(&["part-asset-sheet"]),
        &HashMap::new(),
    );
    let assets = active
        .iter()
        .find(|bundle| bundle.name == "character-assets")
        .unwrap();
    assert_eq!(assets.enabled, vec!["part-asset-sheet".to_string()]);
    assert_eq!(assets.missing_required, vec!["three-view-prompt".to_string()]);
    let prompt = runtime_prompt(&active);
    assert!(prompt.contains("本轮命中的 Skill 组合"));
    assert!(prompt.contains("part-asset-sheet"));
    assert!(prompt.contains("缺少必载"));
    assert!(prompt.contains("three-view-prompt"));
}

#[test]
fn 英文触发词按词边界匹配_anima_不误吞_animation() {
    let anima = installed(&["anima-prompt", "anima-scene-prompt"]);
    assert!(
        active_for_input("做一个 3d animation short", &anima, &HashMap::new())
            .iter()
            .all(|bundle| bundle.name != "anima-prompting"),
        "animation 是另一个词，不能触发整族 Anima 的必读/默认加载"
    );
    assert!(
        active_for_input("用Anima模型写提示词", &anima, &HashMap::new())
            .iter()
            .any(|bundle| bundle.name == "anima-prompting"),
        "中文紧邻 Anima 仍然命中"
    );
    assert!(
        active_for_input("danbooru tag 写法", &anima, &HashMap::new())
            .iter()
            .any(|bundle| bundle.name == "anima-prompting"),
        "独立英文词命中"
    );
    assert!(
        active_for_input("做一支MV", &anima, &HashMap::new())
            .iter()
            .any(|bundle| bundle.name == "video-production"),
        "MV 紧邻中文字符仍按词命中"
    );
}
