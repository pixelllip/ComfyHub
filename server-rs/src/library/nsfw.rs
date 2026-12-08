//! 从**提示词正文**判断一条产物是不是成人内容。
//!
//! # 为什么需要它
//!
//! `media_assets.nsfw` 以前只有两个来源：`comfy_submit(nsfw=true)` 的显式声明，与界面上的
//! 手动标记。用户在 ComfyUI 里自己跑的那些（自动捕获）两条都不经过，于是**提示词里明明写着
//! `nsfw` / `explicit anatomy`，产物却一条都没被标记**（2026-12-06 核对真库：`nsfw` 提示词
//! 对应的 6 张图全是 `nsfw=0`，`NSFW` 标签的使用次数也是 0）。模糊开关开着也不会糊它们。
//!
//! 自动标签（`auto_tag::infer`）当时只看"有没有被标记过"来决定要不要打 `NSFW` 标签，
//! 这是**循环依赖**：没有标记 → 没有标签 → 也不会回头去标记。这里补上缺失的那一步：
//! 从提示词本身认出成人内容，让入库那条路同时写标记与标签。
//!
//! # 判据宁可少认，不许乱认
//!
//! 打错一张的代价是把正常图糊住（2026-09-20 的"开关一开全糊"就是这么来的），
//! 所以这里**只认明确的词**：
//!
//! | 档 | 例子 | 处理 |
//! | --- | --- | --- |
//! | Danbooru 分级 / 成人标签 | `nsfw`、`explicit`、`uncensored` | 直接命中 |
//! | 明确的解剖 / 行为词 | `nipples`、`pussy`、`sex`、`creampie` | 直接命中 |
//! | 中文成人词 | `全裸`、`乳头`、`性交`、`射精` | 直接命中 |
//! | 暴露描述（两词相邻） | `one breast bare`、`panties pulled down` | 同一句 4 个词内同时出现才算 |
//!
//! 刻意**不认**的词：`breast` / `panties` / `lingerie` / `cleavage` / `sexy` / `bare shoulders`
//! 单独出现（泳装、内衣、露肩都是正常题材）；LoRA / 底模文件名（`krea2 nsfw v3` 在这台机器上
//! 被用在大量正常图上）；`naked` 单独出现（`naked branches` 会误伤，只认 `naked woman` 这类组合）。

/// Danbooru / 英文散文中**单独出现就足以判定**的词。
///
/// 全部按词边界匹配（见 [`crate::library::auto_tag::keyword_matches`]）：
/// `sex` 不会命中 `sexy`，`cum` 不会命中 `circumference`。
const STRONG_EN: &[&str] = &[
    // 分级 / 站点标签
    "nsfw",
    "explicit",
    "r18",
    "uncensored",
    // 裸体
    "nude",
    "nudity",
    "topless",
    "bottomless",
    // 解剖
    "nipple",
    "nipples",
    "areola",
    "areolae",
    "pussy",
    "penis",
    "vagina",
    "vulva",
    "clitoris",
    "anus",
    "testicles",
    // 性行为 / 体液
    "sex",
    "intercourse",
    "penetration",
    "copulation",
    "fellatio",
    "blowjob",
    "cunnilingus",
    "handjob",
    "paizuri",
    "masturbation",
    "masturbating",
    "orgasm",
    "ahegao",
    "cum",
    "semen",
    "creampie",
    "ejaculation",
    "ejaculate",
    "squirting",
];

/// 中文成人词。中文不分词，按子串匹配。
const STRONG_ZH: &[&str] = &[
    "裸体",
    "全裸",
    "半裸",
    "裸身",
    "裸露",
    "露点",
    "露乳",
    "露胸",
    "露臀",
    "乳头",
    "乳首",
    "下体",
    "阴部",
    "私处",
    "阴茎",
    "肉棒",
    "阴道",
    "小穴",
    "阴蒂",
    "肛交",
    "性交",
    "做爱",
    "口交",
    "自慰",
    "射精",
    "精液",
    "潮吹",
    "高潮",
    "淫荡",
    "成人内容",
    "色情",
];

/// 需要两个词**挨着出现**才算的暴露描述：`(身体词, 状态词, 最多隔几个词)`。
///
/// 只认同**同一句**里这个距离内的组合：`bare shoulders, a tailored jacket with a breast
/// pocket` 这种分开写的不算。`panties` 那一档给 8 个词，是因为现场那句
/// `shorts are pulled down to her thighs, showing white panties` 中间隔了 7 个词。
const EXPOSURE_PAIRS: &[(&str, &str, usize)] = &[
    ("breast", "bare", 3),
    ("breast", "exposed", 3),
    ("breast", "nude", 3),
    ("breasts", "bare", 3),
    ("breasts", "exposed", 3),
    ("breasts", "nude", 3),
    ("nipple", "bare", 3),
    ("nipple", "visible", 3),
    ("panties", "pulled", 8),
    ("panties", "exposed", 8),
    ("panties", "visible", 8),
    ("butt", "bare", 3),
    ("ass", "bare", 3),
    ("legs", "spread", 4),
    ("naked", "girl", 3),
    ("naked", "woman", 3),
    ("naked", "body", 3),
    ("naked", "figure", 3),
    ("naked", "breasts", 3),
    ("completely", "naked", 2),
    ("fully", "naked", 2),
    ("without", "clothes", 3),
];

/// 这条提示词是否**明确**在写成人内容。
///
/// 只看正向提示词：负面提示词里常出现 `nsfw`（"生成正常内容"），拿它当判据会把正常图全糊住。
pub fn looks_nsfw(prompt: &str) -> bool {
    if prompt.trim().is_empty() {
        return false;
    }
    let text = prompt.to_lowercase();
    if STRONG_EN
        .iter()
        .any(|keyword| crate::library::auto_tag::keyword_matches(&text, keyword))
    {
        return true;
    }
    if STRONG_ZH.iter().any(|keyword| prompt.contains(keyword)) {
        return true;
    }
    EXPOSURE_PAIRS
        .iter()
        .any(|(body, state, window)| words_near(&text, body, state, *window))
}

/// `a` 与 `b` 是否在同一句的 `window` 个词内出现（英文按字母 / 数字切词）。
fn words_near(text: &str, a: &str, b: &str, window: usize) -> bool {
    let words: Vec<&str> = text
        .split(|c: char| !c.is_ascii_alphanumeric())
        .filter(|word| !word.is_empty())
        .collect();
    for (index, word) in words.iter().enumerate() {
        if *word != a {
            continue;
        }
        let start = index.saturating_sub(window);
        let end = (index + window + 1).min(words.len());
        if words[start..end].contains(&b) {
            return true;
        }
    }
    false
}

#[cfg(test)]
mod tests;
