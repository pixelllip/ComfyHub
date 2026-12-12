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
                assert!(
                    bundle.required.iter().any(|r| r.trim() == name),
                    "{} 的通配 {} 只能出现在必载档",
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
fn 出厂定义里的必载项都在本机出厂_skill_目录里() {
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
    assert_eq!(classify(&required, &default, &optional, "a"), Some(SkillTier::Required));
    assert_eq!(classify(&required, &default, &optional, "b"), Some(SkillTier::Default));
    assert_eq!(classify(&required, &default, &optional, "c"), Some(SkillTier::Optional));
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
    let bundle = find("character-assets").unwrap();
    assert_eq!(bundle.classify("anima-prompt"), Some(SkillTier::Required));
    assert_eq!(bundle.classify("anima-nsfw-prompt"), Some(SkillTier::Required));
    assert_eq!(bundle.classify("three-view-prompt"), Some(SkillTier::Required));
    assert_eq!(bundle.classify("anima"), None);
    assert_eq!(bundle.classify("xanima-prompt"), None);
    // 通配不参与默认 / 可选的匹配：写进默认档的 `a-*` 不会让任意 a-xxx 变成默认
    let default = vec!["a-*".to_string()];
    assert_eq!(classify(&[], &default, &[], "a-1"), Some(SkillTier::Default));
}

#[test]
fn 必载项不受用户选择影响() {
    let bundle = find("character-prompt").unwrap();
    // 用户把默认项全勾掉，只留必载
    let chosen: Vec<String> = vec!["prompt-engine".to_string()];
    let enabled = bundle.enabled_for(&chosen);
    assert!(enabled.contains(&"prompt-engine".to_string()));
    assert!(!enabled.contains(&"aesthetic-direction".to_string()));
    // 用户把必载项"勾掉"也勾不掉：它本来就不在 chosen 里，结果里照样有
    assert!(bundle.enabled_for(&[]).contains(&"prompt-engine".to_string()));
}

#[test]
fn 默认项要用户勾上才算数_可选项同样() {
    let bundle = find("image-generation").unwrap();
    let chosen: Vec<String> = vec![
        "comfy-workflow-guide".to_string(),
        "krea-2".to_string(),
        "workflow-recipe".to_string(),
    ];
    let enabled = bundle.enabled_for(&chosen);
    assert_eq!(
        enabled,
        vec![
            "comfy-workflow-guide".to_string(),
            "krea-2".to_string(),
            "workflow-recipe".to_string()
        ],
        "顺序是必载 → 默认 → 可选"
    );
    // 默认项没勾 = 用户去掉了
    let defaults = selected_defaults(&bundle, &chosen);
    assert_eq!(defaults, vec!["krea-2".to_string()]);
}

#[test]
fn 展开通配并报出缺失的必载() {
    let bundle = find("character-assets").unwrap();
    let (resolved, missing) = expand(
        &bundle,
        &installed(&["three-view-prompt", "anima-prompt", "anima-scene-prompt"]),
    );
    assert!(missing.is_empty());
    assert_eq!(
        resolved,
        vec![
            "three-view-prompt".to_string(),
            "anima-prompt".to_string(),
            "anima-scene-prompt".to_string()
        ]
    );

    // 一份 anima 都没装：必载通配要如实报出来，不能悄悄少一项
    let (resolved, missing) = expand(&bundle, &installed(&["three-view-prompt"]));
    assert_eq!(resolved, vec!["three-view-prompt".to_string()]);
    assert_eq!(missing, vec!["anima-*".to_string()]);

    // 本机一份都没有：两项都缺
    let (resolved, missing) = expand(&bundle, &installed(&[]));
    assert!(resolved.is_empty());
    assert_eq!(
        missing,
        vec!["three-view-prompt".to_string(), "anima-*".to_string()]
    );
}

#[test]
fn 出厂定义可以序列化成界面直接读的形状() {
    let json = serde_json::to_value(defaults()).unwrap();
    let first = &json[0];
    for key in ["name", "title", "triggers", "required", "default", "optional"] {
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

