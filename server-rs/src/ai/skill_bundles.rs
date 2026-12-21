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
//!
//! # 2026-12-12 重排：训练退出必载，新增视频与音乐两组
//!
//! ① **训练不再进必载栏**（用户定："训练 skill 暂不考虑"）：`character-assets` 原先的
//!    `anima-*` 通配说的是"Anima 那一族装了的都算必载"，理由是"写 Anima 骨架提示词
//!    = 要给 Anima 训 LoRA"。但训练本身还有一个没验证的环节（anima-lora-next 能不能训
//!    Krea-2 线），把一族 skill 全钉成必载，会在用户只是要一张三视图时强推整族 Anima
//!    方法论。现在**按名字必载**（`three-view-prompt`），其余三份按需：`lora-training`
//!    列可选，Anima 一族留在「用 Anima 模型写提示词」里、默认启用。
//! ② **新增两组**：视频（H3 提示词与几种视频套路）与音乐（caption 与 MV 贴字）。
//!    这两类是 `<storage>\ai\skills` 里用户自己装的，出厂包里没有。
//!
//! ⚠ 出厂定义可以点到"本机没装"的名字（新增两组就是这样），但那只能落在**默认 / 可选**：
//! 必载点一个本机没有的名字，这一组就永远是"跑不全"。所以必载项只在源码树
//! `skills\builtin` 与本机用户目录这两处断言（见 `tests.rs`）。

use serde::{Deserialize, Serialize};
use std::collections::HashMap;

/// 出厂版本。改了 [`defaults`] 就 +1 —— 落盘文件与界面都带着它，
/// 事后才答得了"这个会话用的是哪一版出厂组合"。
///
/// **10 组（version 2，2026-12-12）**：训练退出必载栏，新增 `video-production`、
/// `music-production` 两组。旧版（4 组）读惯了的人看编辑器，第一眼会少一组
/// `character-assets` 的必载通配、多出两组 —— 版本号就是给这种"看起来变了"留的线索。
pub const BUNDLES_VERSION: u32 = 3;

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
        for name in self
            .required
            .iter()
            .chain(&self.default)
            .chain(&self.optional)
        {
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

    /// 与 [`SkillBundle::enabled_for`] 同一条判据，但**展开成具体名字**：
    /// 必载的 `anima-*` 按 [installed] 展开，默认档的通配（`anima-prompting` 的
    /// `anima-*`）装了几份就展开几份，没装就是空表（不算缺项）。
    ///
    /// 与 `enabled_for` 的关系是"**同一份名单 + 展开**"，三条纪律逐条对齐
    /// （同一个 [chosen] 在两个函数里给出不一致的名单，"我明明勾了"就无从核对）：
    /// * 必载：具体名字原样（本机没有也照样在），通配按本机展开；
    /// * 默认：具体名字要用户勾上；通配一律保留（取消不掉一个前缀），按本机展开；
    /// * 可选：用户勾上的原样进（哪怕是还没装的名字 —— 勾了却装不上由界面标红）；
    /// * 通配条目本身**不进结果**：它在上面两档已按本机展开，再原样补一次就会在
    ///   「将启用」里冒出一个带星号、"本机没有"的红条。
    pub fn enabled_names(&self, chosen: &[String], installed: &[String]) -> Vec<String> {
        // 用自由函数而不是闭包：两个闭包同时借 `out` 会过不了借用检查，
        // 而"先 push 一个、再 push 展开的"又必须共用同一张去重表。
        let mut out: Vec<String> = Vec::new();
        for entry in &self.required {
            push_entry(&mut out, entry, installed);
        }
        for entry in &self.default {
            let entry = entry.trim();
            if entry.is_empty() {
                continue;
            }
            // 通配一律算数（取消不掉一个前缀），按本机展开；具体名字要用户勾上才算。
            if entry.contains(WILDCARD) || chosen.iter().any(|c| c.trim() == entry) {
                push_entry(&mut out, entry, installed);
            }
        }
        for name in chosen {
            // 通配条目本身不是一份 skill：它在上面两档已经按本机展开过了。
            // 这里再原样补一次，界面上就会冒出一个带星号、"本机没有"的红条。
            if !name.contains(WILDCARD) {
                push_name(&mut out, name);
            }
        }
        out
    }
}

/// 往名单里加一个名字：去首尾空白、空的不加、已有的不重复。
fn push_name(out: &mut Vec<String>, name: &str) {
    let name = name.trim();
    if !name.is_empty() && !out.iter().any(|n| n == name) {
        out.push(name.to_string());
    }
}

/// 往名单里加一条**出厂条目**：通配按 [installed] 展开成具体名字，具体名字原样加。
fn push_entry(out: &mut Vec<String>, entry: &str, installed: &[String]) {
    let entry = entry.trim();
    if entry.is_empty() {
        return;
    }
    if !entry.contains(WILDCARD) {
        push_name(out, entry);
        return;
    }
    for name in installed {
        let name = name.trim();
        if matches(entry, name) && !out.iter().any(|n| n == name) {
            out.push(name.to_string());
        }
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
    if required
        .iter()
        .any(|entry| crate::ai::skills::name_matches(entry.trim(), name))
    {
        return Some(SkillTier::Required);
    }
    if default
        .iter()
        .any(|entry| crate::ai::skills::name_matches(entry.trim(), name))
    {
        return Some(SkillTier::Default);
    }
    if optional
        .iter()
        .any(|entry| crate::ai::skills::name_matches(entry.trim(), name))
    {
        return Some(SkillTier::Optional);
    }
    None
}

/// 拿本机实际装着的名字，把组合里**必载**的条目（含通配）展开成具体名字。
///
/// [installed] 是**能进对话的那一份清单**（`catalog_with` 的结果）。
///
/// 返回 `(resolved, missing)`：
/// * `resolved` —— 展开后能对上的具体名字，顺序按组合里的先后；
/// * `missing` —— 必载里本机**一份都对不上**的条目（原样给出，含通配模式）。
///   "装了这一组，却少一份必载"必须被说出来，不能表现成"跑完了"。
///
/// ⚠ 它**只管必载**：默认档里的通配（`anima-prompting` 的 `anima-*`）由
/// [`SkillBundle::enabled_names`] 展开，没装不算缺项 —— 那是可选项，不是这一组跑不全。
pub fn expand(bundle: &SkillBundle, installed: &[String]) -> (Vec<String>, Vec<String>) {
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

/// 一条通配条目（如 `anima-*`）在本机展开出来的具体名字，顺序按本机清单。
///
/// 与 [`expand`] 的区别只在**档位**：`expand` 只展开必载并报缺，这里给界面
/// 展开任意一档的通配（默认档的 `anima-*` 没装就是空表，不算缺项）。
pub fn expand_name(pattern: &str, installed: &[String]) -> Vec<String> {
    let pattern = pattern.trim();
    if pattern.is_empty() {
        return Vec::new();
    }
    installed
        .iter()
        .filter(|name| crate::ai::skills::name_matches(pattern, name))
        .map(|name| name.trim().to_string())
        .collect()
}

/// **出厂定义**：八组。顺序就是编辑器里的顺序（先"写什么"、再"出什么"）。
///
/// 通配（`foo-*`）的两种落点含义不同：
/// * **必载档**的通配 = "这一族装了的都算必载"，本机一份都没有要在 [`expand`] 里报缺；
/// * **默认档**的通配 = "装了几份就启用几份"，没装只少一个可选项，不算缺项。
///
/// 名字只用 kebab-case，与 `skills::valid_name` 同一套规则。
///
/// 判档口径（2026-12-12 重排后）：
/// * **必载**只放"不读它这一组就写错骨架"的那一份，而且必须是出厂包里就有的名字；
/// * **默认**放"命中这一组就多半要用"的，允许用户取消；用户自己装的（Anima 一族、
///   视频、音乐那几份）只能落在这里或可选 —— 换个数据目录就没装，必载会让这一组永远缺项；
/// * **可选**放"换着用"的：训练、配方、写回卡片。
pub fn defaults() -> Vec<SkillBundle> {
    let names = |items: &[&str]| items.iter().map(|s| s.to_string()).collect::<Vec<_>>();
    // 视频组里已在**默认档**出现过的，不再列进可选档（同一组里一个名字只占一档）。
    let self_names: Vec<&str> = vec!["h3-prompt-writing"];
    vec![
        // 写成品提示词：骨架一份必须读，构图定调与三视图写法默认跟上。
        SkillBundle {
            name: "character-prompt".to_string(),
            title: "用角色卡 / 画风卡写成品提示词".to_string(),
            triggers: names(&["角色卡", "画风卡", "提示词", "全身", "半身"]),
            required: names(&["prompt-engine"]),
            default: names(&["three-view-prompt"]),
            optional: names(&["style-reverse", "part-asset-sheet"]),
        },
        // 出图与跑批：流程一份必须读，模型配方的几份按工作流选。
        SkillBundle {
            name: "image-generation".to_string(),
            title: "Krea 2 / MOSS 提示词与参数档".to_string(),
            triggers: names(&["生图", "出图", "跑批", "工作流"]),
            required: vec![],
            default: names(&["krea-2", "moss-image"]),
            optional: vec![],
        },
        // 设定图：三视图骨架一份必须读。训练**不进必载**（2026-12-12）：
        // `lora-training` 是"要训了才读"，`anima-*` 一族是用户自己装的，钉成必载
        // 会让"只要一张三视图"也强推整族 Anima 方法论与训练配方。
        SkillBundle {
            name: "character-assets".to_string(),
            title: "角色设定图与部件差分".to_string(),
            triggers: names(&["三视图", "设定图", "部件表", "立绘", "差分"]),
            required: names(&["three-view-prompt"]),
            default: names(&["part-asset-sheet"]),
            optional: vec![],
        },
        // 定画风：反推与定调两份默认启用，写回卡片时才需要 card-writer。
        SkillBundle {
            name: "style-direction".to_string(),
            title: "定画风与反推画风".to_string(),
            triggers: names(&["画风", "风格", "参考这张"]),
            required: vec![],
            default: names(&["style-reverse"]),
            optional: vec![],
        },
        // Anima 一族：写 Anima 模型的提示词（Danbooru tag 口径），不是训练。
        // 通配写在**默认档**：装了几份就启用几份，没装的由预览标出来，不当缺项报。
        SkillBundle {
            name: "anima-prompting".to_string(),
            title: "用 Anima 模型写提示词".to_string(),
            triggers: names(&["anima", "Anima", "tag", "danbooru", "二次元"]),
            required: vec![],
            default: names(&["anima-*"]),
            optional: vec![],
        },
        // 视频：H3 的三份提示词写法默认启用，几套视频套路按片子类型勾。
        SkillBundle {
            name: "video-production".to_string(),
            title: "视频套路与 H3 提示词".to_string(),
            triggers: names(&["视频", "短片", "逐帧", "动画", "MV"]),
            required: vec![],
            default: names(&["h3-prompt-writing"]),
            optional: VIDEO_ONLY
                .iter()
                .copied()
                .filter(|name| !self_names.contains(name))
                .chain(["music-video-subtitle-generator"])
                .map(|s| s.to_string())
                .collect(),
        },
        // 音乐：给音乐模型写结构化 caption；MV 贴字那一条只在做 MV 时勾。
        SkillBundle {
            name: "music-production".to_string(),
            title: "音乐 caption 与 MV 贴字".to_string(),
            triggers: names(&["音乐", "配乐", "BGM", "歌词", "作曲"]),
            required: vec![],
            default: names(&["music-caption-rewriter"]),
            optional: names(&["music-video-subtitle-generator"]),
        },
    ]
}

/// 视频那一组里"属于视频"的那几份（H3 写法 + 各套路），**不含** `music-video-subtitle-generator`。
///
/// 拆出来是为了让判据可被测试读：`tests.rs` 断言视频组里属于这一名单的，
/// 名字里不许再出现音乐组才该管的字眼（`music` / `歌词`），免得两组职责相互吞并。
/// 长那些（几套视频套路 + MV 贴字），默认不启用。
const VIDEO_ONLY: &[&str] = &[
    "h3-prompt-writing",
    "3d-animation-short-generator",
    "brand-promo-video-generator",
    "co-op-game-intro-generator",
    "handdrawn-live-video-generator",
    "minimalist-product-ad-generator",
    "paper-collage-explainer-generator",
    "papercraft-stop-motion-explainer",
];

/// 通配只认尾部 `*`（前缀匹配）：`anima-*` 连 `anima-` 本身也算数，因为它真实存在。
///
/// 匹配口径**不在这里另写一份**：直接借 [`crate::ai::skills::name_matches`]，
/// 与判档、展开、界面上的"本机有没有"是同一份规则。
pub fn matches(entry: &str, name: &str) -> bool {
    crate::ai::skills::name_matches(entry, name)
}

/// **触发词撞车**：`bundle` 的某个触发词与 `others` 里某份 skill 的名字互含。
///
/// 返回每项是 `(本组触发词, 撞上的那一组, 撞上的名字)`。为什么要有一条看得见撞车的判据：
/// 触发器按"用户这一轮的话里出现任意一个触发词"判，而"视频"这两个字既是视频组的
/// 触发词，也是 `music-video-subtitle-generator` 的名字 —— 用户说"给这段视频贴歌词"，
/// 两组会同时被触发。撞车不必消除（视频组本来就该管 MV 贴字），但总得有人看得见：
/// `tests.rs` 拿它断言"除了登记在册的，出厂组合之间不许再添新撞车"。
///
/// 互含规则：名字里含有触发词（触发词与名字都得有 ≥ 2 个字），或触发词里含有
/// 长度 ≥ 4 的名字（`BGM` 这种短名字不参与，否则每一份都算撞车）。
pub fn ambiguous_triggers(
    bundle: &SkillBundle,
    others: &[SkillBundle],
) -> Vec<(String, String, String)> {
    let mut out: Vec<(String, String, String)> = Vec::new();
    for trigger in &bundle.triggers {
        let trigger = trigger.trim();
        if trigger.chars().count() < 2 || trigger.contains(WILDCARD) {
            continue;
        }
        let trigger_lower = trigger.to_lowercase();
        for other in others {
            if other.name == bundle.name {
                continue;
            }
            for name in other.all_names() {
                let bare = name.replace(WILDCARD, "");
                let bare_lower = bare.to_lowercase();
                let chars = bare.chars().count();
                // ① 名字里含触发词（`视频` ⊂ `music-video-subtitle-generator`）；
                // ② 触发词里含这个名字，且名字够长（≥ 4 字），免得 `BGM` / `tag` 这种
                //    短名字被任意一句中文吞进去。
                let has = bare_lower.contains(&trigger_lower);
                let rev = trigger_lower.contains(&bare_lower);
                let hits = (chars >= 2 && has) || (chars >= 4 && rev);
                if hits
                    && !out
                        .iter()
                        .any(|(t, o, n)| t == trigger && o == &other.name && n == &name)
                {
                    out.push((trigger.to_string(), other.name.clone(), name.clone()));
                }
            }
        }
    }
    out
}

/// 某一份 skill 在出厂定义里**属于哪几组**（组名，按出厂顺序）。
pub fn bundles_containing(name: &str) -> Vec<String> {
    defaults()
        .into_iter()
        .filter(|bundle| bundle.classify(name).is_some())
        .map(|bundle| bundle.name)
        .collect()
}

/// 按名字找一组。
pub fn find(name: &str) -> Option<SkillBundle> {
    let name = name.trim();
    defaults().into_iter().find(|b| b.name == name)
}

/// 本轮用户原话命中、且已经按本机目录落地的一组 Skill。
///
/// `enabled` 只列**本机确实可用**的成员（合法、未被停用、可被模型加载）；
/// `missing_required` 保留必载里对不上的原始名字/通配，交给提示词如实说出来。
/// 默认档与可选档按用户这一轮的勾选算：调用方没带某组的勾选时用该组出厂默认。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ActiveSkillBundle {
    pub name: String,
    pub title: String,
    pub matched_triggers: Vec<String>,
    /// 必载档展开后的具体名字（本机确实有的）。只有这些会被宿主强制要求先读到正文；
    /// 默认 / 可选档不在这里（2026-12-21：默认档不再是"每轮必读"）。
    pub required: Vec<String>,
    pub enabled: Vec<String>,
    pub missing_required: Vec<String>,
}

/// 用户这一轮的原话 → 命中的 Skill 组合（按出厂顺序）。
///
/// 触发词按子串、大小写不敏感匹配，与出厂定义里"用户这一轮的话里出现任意一个"
/// 的口径一致；同一组只出现一次。这里只做宿主判定，不改任何全局状态。
pub fn active_for_input(
    input: &str,
    installed: &[String],
    chosen: &HashMap<String, Vec<String>>,
) -> Vec<ActiveSkillBundle> {
    let haystack = input.to_lowercase();
    let mut active = Vec::new();
    for bundle in defaults() {
        let matched_triggers: Vec<String> = bundle
            .triggers
            .iter()
            .map(|trigger| trigger.trim())
            .filter(|trigger| trigger_matches(&haystack, &trigger.to_lowercase()))
            .map(str::to_string)
            .collect();
        if matched_triggers.is_empty() {
            continue;
        }
        let chosen_for_bundle = chosen.get(&bundle.name);
        let selected = chosen_for_bundle
            .map(Vec::as_slice)
            .unwrap_or(bundle.default.as_slice());
        let enabled = bundle
            .enabled_names(selected, installed)
            .into_iter()
            .filter(|name| installed.iter().any(|installed_name| installed_name == name))
            .collect();
        let (required, missing_required) = expand(&bundle, installed);
        active.push(ActiveSkillBundle {
            name: bundle.name,
            title: bundle.title,
            matched_triggers,
            required,
            enabled,
            missing_required,
        });
    }
    active
}

/// 触发词匹配：中文按子串；ASCII 词按**词边界**。
///
/// 以前触发词只用于界面预览，`anima` 误吞 `animation` 被记为"无害"；接入运行时后
/// 会把整族 Anima 必载/默认拉进来，代价是一轮回答要额外读几份正文。因此英文触发词
/// 前后不能紧贴 ASCII 字母/数字（`用Anima模型`、`danbooru tag`、`做MV` 仍命中）。
fn trigger_matches(haystack_lower: &str, trigger_lower: &str) -> bool {
    if trigger_lower.is_empty() {
        return false;
    }
    let haystack = haystack_lower.as_bytes();
    let needle = trigger_lower.as_bytes();
    if needle.len() > haystack.len() {
        return false;
    }
    let starts_alnum = needle[0].is_ascii_alphanumeric();
    let ends_alnum = needle[needle.len() - 1].is_ascii_alphanumeric();
    let mut from = 0usize;
    while from + needle.len() <= haystack.len() {
        let Some(relative) = haystack[from..]
            .windows(needle.len())
            .position(|window| window == needle)
        else {
            return false;
        };
        let start = from + relative;
        let end = start + needle.len();
        let before_ok = !starts_alnum || start == 0 || !haystack[start - 1].is_ascii_alphanumeric();
        let after_ok = !ends_alnum || end == haystack.len() || !haystack[end].is_ascii_alphanumeric();
        if before_ok && after_ok {
            return true;
        }
        from = start + 1;
    }
    false
}

/// 把命中的组合渲染成给模型看的本轮指令块；没有命中时返回空串。
///
/// 这段由宿主按用户原话直接算出，不是模型从几十份目录里凭印象挑的；
/// 它只负责把"这一轮到底启用了哪几份"钉死，正文仍由 `load_skill` 按需读取。
pub fn runtime_prompt(active: &[ActiveSkillBundle]) -> String {
    if active.is_empty() {
        return String::new();
    }
    let mut out = String::from(
        "## 本轮命中的 Skill 组合（宿主按用户原话判定，不是可选建议）\n\n\
         以下名单由宿主根据本轮用户原话与默认 Skill 组合直接算出；它是这一轮必须遵守的技能安排。\n",
    );
    for bundle in active {
        out.push_str(&format!(
            "\n- 组合 `{}`（{}），命中触发词：{}。\n",
            bundle.name,
            bundle.title,
            bundle.matched_triggers.join("、"),
        ));
        if !bundle.enabled.is_empty() {
            let names = bundle
                .enabled
                .iter()
                .map(|name| format!("`{name}`"))
                .collect::<Vec<_>>()
                .join("、");
            out.push_str(&format!("  · 本轮启用：{names}。\n"));
        }
        if !bundle.required.is_empty() {
            let names = bundle
                .required
                .iter()
                .map(|name| format!("`{name}`"))
                .collect::<Vec<_>>()
                .join("、");
            out.push_str(&format!("  · 必载（必须读到正文）：{names}。\n"));
        }
        if !bundle.missing_required.is_empty() {
            let names = bundle
                .missing_required
                .iter()
                .map(|name| format!("`{name}`"))
                .collect::<Vec<_>>()
                .join("、");
            out.push_str(&format!(
                "  · 缺少必载：{names}（本机没有或不可用）。先如实告诉用户缺哪份，不要假装这一组完整。\n"
            ));
        }
    }
    out.push_str(
        "\n标为「必载」的 Skill 必须先用 `load_skill` 取正文，再按正文执行；同一会话里已经\
         加载过同一份正文（指纹相同）就直接沿用历史里的正文，不必重读。标为默认 / 可选的\
         按任务需要取用，不要为了凑齐名单而加载不相关的 Skill。正文没到手之前不写提示词、\
         不给方案、不提交出图。缺了必载项也照样先把这一情况说清楚。\n",
    );
    out
}

#[cfg(test)]
mod tests;
