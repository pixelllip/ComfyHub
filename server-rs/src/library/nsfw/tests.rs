//! `nsfw::looks_nsfw` 的回归：**认得出明确的成人内容，也不误伤正常题材**。
//!
//! 两个方向的用例都必须有：只测"能认出来"会让规则越加越宽，最后回到"开关一开全糊"。

use super::*;

#[test]
fn 明确的成人标签与解剖词都认得() {
    assert!(looks_nsfw("masterpiece, best quality, nsfw, highres"));
    assert!(looks_nsfw("1girl, hetero, sex, explicit anatomy"));
    assert!(looks_nsfw("nude, nipples, uncensored"));
    assert!(looks_nsfw("a woman on her knees, fellatio, cum on face"));
    assert!(
        looks_nsfw("rating:explicit, pussy, spread legs"),
        "`rating:explicit` 里的 explicit 也要认"
    );
    assert!(looks_nsfw("全裸的少女，乳头，性交"));
    assert!(looks_nsfw("半裸，阴部特写"));
}

#[test]
fn 散文里的暴露描述按两个词挨着才认() {
    assert!(
        looks_nsfw("She wears an open shirt with one breast bare under the lace edge."),
        "`one breast bare` 是明确的露胸"
    );
    assert!(
        looks_nsfw("Her shorts are pulled down to her thighs, showing white panties."),
        "`panties ... pulled` 在 4 个词内"
    );
    assert!(looks_nsfw("completely naked in the dim room"));
    assert!(looks_nsfw("she stands there without clothes"));
}

#[test]
fn 正常题材一个都不许误伤() {
    // 这几条是这台机器真库里出现的写法（2026-12-06 核对过，全部是正常图）
    assert!(!looks_nsfw("1girl, swimsuit, bare shoulders, beach"));
    assert!(!looks_nsfw("lingerie shop, cleavage, seductive smile"));
    assert!(!looks_nsfw("a tailored jacket with a breast pocket"));
    assert!(!looks_nsfw(
        "the circumference of the trunk is three metres"
    ));
    assert!(!looks_nsfw("naked branches against the winter sky"));
    assert!(!looks_nsfw("naked tree, rocks and dry grass"));
    // `sex` 必须按词边界：sexy 不是 sex
    assert!(!looks_nsfw("a sexy pose, bare shoulders"));
}

#[test]
fn 中文裸色与分级的边界() {
    assert!(!looks_nsfw("裸色连衣裙，高级灰背景"), "裸色是颜色");
    assert!(looks_nsfw("成人内容，R18"));
}

#[test]
fn 空提示词不算() {
    assert!(!looks_nsfw(""));
    assert!(!looks_nsfw("   "));
}
