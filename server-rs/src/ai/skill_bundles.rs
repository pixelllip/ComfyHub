//! **默认 Skill 组合的出厂定义**（必载 / 默认 / 可选三档）。
//!
//! 一个"组合"（bundle）是一组在同一个任务里要一起用上的 Skill。为什么不靠模型每次从
//! 几十份目录里现挑：挑错的代价不是多读一份正文，而是**漏读写着骨架的那一份**
//! （2026-11-20 现场：只加载了管流程的 skill，正文按旧口径写，成图全按错的那套来）。
//! 组合把"这个任务必须读到哪几份"提前定死。
//!
//! # 三档的含义
//!
//! * **必载（required）**：命中这一组就必须 `load_skill` 取正文，缺任何一份都要先说出来；
//! * **默认（default）**：本轮启用，允许用户取消；
//! * **可选（optional）**：只摆在编辑器里让人勾，默认不启用。
//!
//! 判档顺序写死在 [`classify`] 里：**必载 > 默认 > 可选**。同一个名字同时出现在两处时，
//! 以更靠前的那一档为准 —— 一处手误不会把"必载"这条底线抹掉。
//!
//! # 为什么出厂定义是 Rust 常量
//!
//! 它是**产品决策**，不是用户数据：换一台机器、换一个数据目录都该是同一份。
//! 用户想改的只是"这一组启用哪几份"，那落盘到 `<storage>\ai\skill-bundles.json`，
//! 形状与出厂定义一致（可读样例是仓库根的 `config\skill-bundles.default.json`）。
//! 读回时只认"组合名 + 用户勾上的名字"，[`required`] 永远按出厂定义取回。
//!
//! ⚠ 这里只认名字，**不碰磁盘**：某个名字在这台机器上到底有没有那份 skill，
//! 由调用方拿 [`crate::ai::skills::catalog_with`] 的结果去对，缺了要如实说出来
//! （"必载的那份不在本机"不能表现成"这一组照常跑完了"）。

use serde::{Deserialize, Serialize};

/// 出厂版本。改了 [`defaults`] 就 +1 —— 落盘文件与界面都带着它，
/// 事后才答得了"这个会话用的是哪一版出厂组合"。
pub const BUNDLES_VERSION: u32 = 1;

/// 通配符：`anima-*` 表示同一前缀下装在本机的成员全部算数。
pub const WILDCARD: char = '*';

/// 一个 Skill 组合的出厂定义。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SkillBundle {
    /// 组合名（kebab-case，与 skill 名同一套规则）
    pub name: String,
    /// 界面上的一句话：写"什么时候用这一组"
    pub title: String,
    /// 触发词：用户这一轮的话里出现任意一个，就该启用这一组
    pub triggers: Vec<String>,
    /// 必载：缺任何一份都要先说出来
    pub required: Vec<String>,
    /// 默认启用
    pub default: Vec<String>,
    /// 只在编辑器里勾选，默认不启用
    pub optional: Vec<String>,
}

impl SkillBundle {
    /// 这一组里出现过的所有名字（三档合并、去重，按"必载 → 默认 → 可选"的先后）。
    ///
    /// 界面按它建勾选行：先列必载（不可取消），再列默认，最后列可选。
    pub fn all_names(&self) -> Vec<String> {
        let mut out: Vec<String> = Vec::new();
        for name in self.required.iter().chain(&self.default).chain(&self.optional) {
            let name = name.trim();
            if !name.is_empty() && !out.iter().any(|n| n == name) {
                out.push(name.to_string());
            }
        }
        out
    }

    /// 一个名字（或通配模式）在这组里的档位；不在这组里返回 `None`。
    pub fn classify(&self, name: &str) -> Option<SkillTier> {
        classify(&self.required, &self.default, &self.optional, name)
    }

    /// 用户这一轮勾上的名字（[chosen]）→ 真正启用的名单。
    ///
    /// 必载项**无条件**在结果里；默认项在 [chosen] 里才算数；可选项同样。
    /// 结果里的通配条目要拿本机目录展开成具体名字，这一步由 [`expand`] 做。
    pub fn enabled_for(&self, chosen: &[String]) -> Vec<String> {
        let mut out: Vec<String> = Vec::new();
        let mut push = |name: &str| {
            let name = name.trim();
            if !name.is_empty() && !out.iter().any(|n| n == name) {
                out.push(name.to_string());
            }
        };
        for name in &self.required {
            push(name);
        }
        for name in selected_defaults(self, chosen) {
            push(&name);
        }
        for name in chosen {
            push(name);
        }
        out
    }
}

/// 这一组默认要启用的名字：出厂默认里去掉用户在 [chosen] 中勾掉的那些。
///
/// 勾掉 = "在默认档里、但不在 [chosen] 里"。必载项不参与（它不在结果里也照样启用）。
/// 带通配的默认条目不能取消（取消不掉一个前缀），一律保留。
pub fn selected_defaults(bundle: &SkillBundle, chosen: &[String]) -> Vec<String> {
    bundle
        .default
        .iter()
        .map(|name| name.trim())
        .filter(|name| {
            if name.is_empty() {
                return false;
            }
            if name.contains(WILDCARD) {
                return true;
            }
            chosen.iter().any(|c| c.trim() == *name)
        })
        .map(|name| name.to_string())
        .collect()
}

/// 一个名字在一个组合里的档位。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SkillTier {
    /// 必载：命中这一组就必须加载
    Required,
    /// 默认启用，允许取消
    Default,
    /// 可选，默认不启用
    Optional,
}

impl SkillTier {
    /// 界面上的档名（与 `lib/models/ai_models.dart` 的 `AiSkillTier.label` 一致）。
    pub fn label(self) -> &'static str {
        match self {
            SkillTier::Required => "必载",
            SkillTier::Default => "默认",
            SkillTier::Optional => "可选",
        }
    }

    /// 用户在编辑器里能不能取消这一项。
    pub fn removable(self) -> bool {
        !matches!(self, SkillTier::Required)
    }
}

/// 判档：**必载 > 默认 > 可选**。三档都不含这个模式时返回 `None`。
pub fn classify(
    required: &[String],
    default: &[String],
    optional: &[String],
    name: &str,
) -> Option<SkillTier> {
    let name = name.trim();
    if name.is_empty() {
        return None;
    }
    if required.iter().any(|entry| crate::ai::skills::name_matches(entry.trim(), name)) {
        return Some(SkillTier::Required);
    }
    if default.iter().any(|entry| crate::ai::skills::name_matches(entry.trim(), name)) {
        return Some(SkillTier::Default);
    }
    if optional.iter().any(|entry| crate::ai::skills::name_matches(entry.trim(), name)) {
        return Some(SkillTier::Optional);
    }
    None
}

/// 拿本机实际装着的名字，把组合里的条目（含通配）展开成具体名字。
///
/// [installed] 是**能进对话的那一份清单**（`catalog_with` 的结果）。
///
/// 返回 `(resolved, missing)`：
/// * `resolved` —— 展开后能对上的具体名字，顺序按组合里的先后；
/// * `missing` —— 必载里本机**一份都对不上**的条目（原样给出，含通配模式）。
///   "装了这一组，却少一份必载"必须被说出来，不能表现成"跑完了"。
pub fn expand(
    bundle: &SkillBundle,
    installed: &[String],
) -> (Vec<String>, Vec<String>) {
    let mut resolved: Vec<String> = Vec::new();
    let mut missing: Vec<String> = Vec::new();
    for pattern in &bundle.required {
        let pattern = pattern.trim();
        if pattern.is_empty() {
            continue;
        }
        let hits: Vec<String> = installed
            .iter()
            .filter(|name| crate::ai::skills::name_matches(pattern, name))
            .cloned()
            .collect();
        if hits.is_empty() {
            missing.push(pattern.to_string());
            continue;
        }
        for name in hits {
            if !resolved.iter().any(|n| n == &name) {
                resolved.push(name);
            }
        }
    }
    (resolved, missing)
}

/// **出厂定义**：四组。顺序就是编辑器里的顺序。
///
/// 通配（`anima-*`）只出现在必载档 —— 它说的是"这一族装了的都算必载"。
/// 名字只用 kebab-case，与 `skills::valid_name` 同一套规则。
pub fn defaults() -> Vec<SkillBundle> {
    vec![
        // 写成品提示词：骨架一份必须读，打法与画风反推默认跟上。
        SkillBundle {
            name: "character-prompt".to_string(),
            title: "用角色卡 / 画风卡写成品提示词".to_string(),
            triggers: vec![
                "角色卡".to_string(),
                "画风卡".to_string(),
                "提示词".to_string(),
                "全身".to_string(),
                "半身".to_string(),
            ],
            required: vec!["prompt-engine".to_string()],
            default: vec![
                "aesthetic-direction".to_string(),
                "three-view-prompt".to_string(),
            ],
            optional: vec![
                "style-reverse".to_string(),
                "card-writer".to_string(),
                "img2img-reference".to_string(),
            ],
        },
        // 出图与跑批：流程一份必须读，模型配方的几份按工作流选。
        SkillBundle {
            name: "image-generation".to_string(),
            title: "生图、跑批与工作流选型".to_string(),
            triggers: vec![
                "生图".to_string(),
                "出图".to_string(),
                "跑批".to_string(),
                "工作流".to_string(),
            ],
            required: vec!["comfy-workflow-guide".to_string()],
            default: vec![
                "krea-2".to_string(),
                "moss-image".to_string(),
                "comfy-workflow-audit".to_string(),
            ],
            optional: vec![
                "workflow-recipe".to_string(),
                "inpaint-composite".to_string(),
            ],
        },
        // 设定图与训练集：三视图骨架一份必须读；Anima 那一族装了的都算必载。
        SkillBundle {
            name: "character-assets".to_string(),
            title: "角色设定图与训练集".to_string(),
            triggers: vec![
                "三视图".to_string(),
                "设定图".to_string(),
                "部件表".to_string(),
                "训练".to_string(),
            ],
            required: vec!["three-view-prompt".to_string(), "anima-*".to_string()],
            default: vec![
                "part-asset-sheet".to_string(),
                "card-writer".to_string(),
            ],
            optional: vec!["lora-training".to_string()],
        },
        // 定画风：反推与定调两份默认启用，写回卡片时才需要 card-writer。
        SkillBundle {
            name: "style-direction".to_string(),
            title: "定画风与反推画风".to_string(),
            triggers: vec![
                "画风".to_string(),
                "风格".to_string(),
                "参考这张".to_string(),
            ],
            required: vec![],
            default: vec![
                "style-reverse".to_string(),
                "aesthetic-direction".to_string(),
            ],
            optional: vec!["card-writer".to_string()],
        },
    ]
}

/// 按名字找一组。
pub fn find(name: &str) -> Option<SkillBundle> {
    let name = name.trim();
    defaults().into_iter().find(|b| b.name == name)
}

#[cfg(test)]
mod tests;
