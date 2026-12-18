//! `nsfw_prompt` 的单元测试（主体代码在 [`nsfw_prompt`](super) —— 与主体分离）。
//!
//! `use super::*;` 照旧：子模块能看见父模块的私有项，所以用例一行都不用改。

use super::*;

#[test]
fn no_sentinels_left() {
    for (name, text) in [("persona", persona_block()), ("nsfw", nsfw_block())] {
        assert!(!text.contains('«'), "{} 里还有没替换的插值哨兵", name);
        assert!(!text.contains("${"), "{} 里还有没处理的 Kotlin 插值", name);
    }
    // 阈值确实插进去了（Kotlin 侧是 ${...}，这里必须变成数字）
    let persona = persona_block();
    assert!(persona.contains(&format!(
        "最多主动查询 {} 次",
        crate::tools::policy::MAX_COMFY_QUERIES_PER_RUN
    )));
    assert!(persona.contains(&format!(
        "最多联网 {} 次",
        crate::tools::policy::MAX_WEB_QUERIES_PER_RUN
    )));
    assert!(persona.contains(&format!(
        "最多新增 {} 条",
        crate::ai::memory::MAX_ENTRIES_PER_RUN
    )));
}

#[test]
fn blocks_are_not_empty_and_trimmed() {
    let persona = persona_block();
    assert!(persona.len() > 5000, "常驻段正文太短，多半是提取截断了");
    // ⚠ `PERSONA_BLOCK` 在 Kotlin 里**就是**以一个空行开头、以一个换行结尾
    // （`trimIndent` 只去掉首尾各一个空行）—— 这是真实输出，不要"顺带 trim"：
    // 它进的是系统提示，差一个换行就是两端不一样。
    assert!(persona.starts_with('\n'));
    assert!(persona.ends_with('\n'));
    assert!(!nsfw_block().starts_with('\n'));
    assert!(nsfw_block().contains("[MODE: UNRESTRICTED SANDBOX — STABLE]"));
    assert!(DISABLED_NOTE.contains("NSFW"));
    assert!(TITLE_INSTRUCTION.starts_with("【本次附加任务"));
    // 起标题指令里有那对标记（手机 harness 靠它摘标题）
    assert!(TITLE_INSTRUCTION.contains("[标题]"));
}

/// 第 18 条：画风卡挂着示例时，开工顺序是**固定的四步**（2026-12-13）。
///
/// 现场：五六个回合都从空白拼提示词，直到用户骂了才第一次
/// `search_style_cards → view_card_examples → search_prompts(2387)` 拿示例底稿做同构填空。
/// 这条顺序以前只在 skill 正文与长期记忆里，系统提示一个字都没有 —— 所以这里钉住它：
/// 少任何一步，模型就会退回"先凭空写一版再对照卡"。
#[test]
fn 第18条钉住画风卡的开工顺序() {
    let persona = persona_block();
    assert!(
        persona.contains("开工顺序是固定的"),
        "少了「开工顺序」这句，模型会把顺序当成建议：\n{persona}"
    );
    for step in [
        "`search_style_cards`",
        "`view_card_examples`",
        "`search_prompts(id=N)`",
        "同构填空",
    ] {
        assert!(persona.contains(step), "开工顺序里缺了 {step}");
    }
    // 顺序本身就是判据：四步的先后不能靠"看心情"。
    let card = persona.find("找到卡 → `view_card_examples`");
    let full = persona.find("`search_prompts(id=N)` 取那一版");
    assert!(
        card.is_some() && full.is_some() && card < full,
        "画风卡 → 示例 → 全文 → 同构填空，顺序不许倒"
    );
    assert!(
        persona.contains("不许先凭空写一版再"),
        "要把反例写出来，否则模型会「先写再对照」"
    );
    assert!(
        persona.contains("卡上没挂示例时才可以照卡自己写"),
        "没有示例的那条路也要给出，不然模型会卡在这里"
    );
}

/// 第 5 条：任务命中技能时，**先加载正文再动笔**；目录摘要不能当规则用。
///
/// 2026-11-11 用户报的现象："给 AI 发布任务之后，它的第一件事是臆测，而不是先加载
/// skill 再根据其约束生成提示词"。这条钉住"第一件事 / 正文没到手 / 都算臆测"三个词，
/// 免得下一次改文案时又退回"需要时……"。
#[test]
fn 第5条要求命中技能先加载正文() {
    let persona = persona_block();
    assert!(
        persona.contains("Skill 是先手，不是参考读物"),
        "{}",
        persona
    );
    assert!(persona.contains("**第一件事**"));
    assert!(persona.contains("正文没到手之前"));
    assert!(persona.contains("都算臆测"));
    assert!(persona.contains("排在查库、查工作流、问用户之前"));
    assert!(persona.contains("目录里没有对应项时才自己写"));
}

/// 2026-11-20：写提示词常常要两份 Skill —— 一份管出图流程，一份管提示词正文。
/// 判据是"两份都要加载"：只把流程那份加载到手就动笔时，提示词里没有镜头与景层的硬规则。
/// 现象来源：Krea 2 会话只加载了 `krea-2`，写正文的 `r2i-prompt` 一次都没加载。
#[test]
fn 第5条要求流程与正文两份技能都加载() {
    let persona = persona_block();
    assert!(
        persona.contains("写提示词这件事常常要两份 Skill"),
        "少了「两份 Skill」这条，模型会把流程 skill 当成写作规则：\n{}",
        persona
    );
    assert!(persona.contains("一份管出图流程，一份管提示词正文"));
    assert!(persona.contains("管流程的那份不能替管正文的那份"));
}

/// 第 19 条（图像编辑）在 2026-09-27 改过一次，改的是**实测结论**，不是措辞：
/// 这里把四件"少了就会退回错误行为"的话钉住。
///
/// 为什么钉在系统提示这一侧：skill 是**按需加载**的（模型不 `load_skill` 就读不到），
/// 因此"贴人物图首选 AI 遮罩 / 缺模型时提示下载 / krea2 不用于编辑"这几条
/// **必须在常驻提示里也有一句**，否则模型在没加载 skill 的那一轮会直接选错路。
#[test]
fn 第19条钉住图像编辑的四条实测结论() {
    let persona = persona_block();
    // ① 贴人物图首选 AI 软遮罩（要有那条抠图链），且要先查模型在不在
    assert!(
        persona.contains("refine_foreground=true"),
        "第 19 条少了 AI 软遮罩那条链"
    );
    assert!(
        persona.contains("不再随包带"),
        "要写明仓库不再随包带这类工作流、用户得自备"
    );
    assert!(
        persona.contains("mattingModels.usable"),
        "少了「先查模型在不在」这一步"
    );
    // ② 缺模型时需提示下载，且**不得**强行执行 / 静默降级（颜色抠图一档已删除）
    assert!(
        persona.contains("如实让用户下模型"),
        "少了「缺模型就指引用户下」"
    );
    assert!(persona.contains("静默下载"), "要写明为什么不能硬跑");
    assert!(
        persona.contains("也绝不降级") && !persona.contains("matteSource=\"model\""),
        "颜色抠图档已删除：不能再教模型传 matteSource，也不能留「降级成颜色抠图」的说法",
    );
    // ③ krea2 **不适合做编辑**（这条以前没写，提示里还在推荐它做编辑）
    assert!(
        persona.contains("不适合做编辑"),
        "krea2 那条实测结论必须在常驻提示里"
    );
    // ④ 「先想能不能不抠」那两条路
    assert!(
        persona.contains("先想能不能不抠"),
        "少了「不抠图更稳」那一步"
    );
}

/// 第 17 条点名的四个联网工具**必须真的实现了**（P4 第 64 步把那个洞补上了）。
///
/// 为什么钉在系统提示这一侧：那一节是**常驻提示**，里面写着"要用 `web_search` /
/// `find_model`"，而模型能看见的只有 `IMPLEMENTED` 里下发的那几个 ——
/// 少一个，那句纪律就是**空话**（这一批之前它点名的四个工具一个都没下发，
/// 模型按提示去找工具，只会拿到 `TOOL_NOT_FOUND`）。
#[test]
fn 第17条点名的四个联网工具都真的实现了() {
    let persona = persona_block();
    for name in ["web_search", "web_fetch", "civitai_search", "find_model"] {
        assert!(persona.contains(name), "第 17 条少了 {name} 这个名字");
        assert!(
            crate::tools::tools::is_implemented(name),
            "{name} 在系统提示里点了名，却没进 IMPLEMENTED —— 模型按提示去找它只会失败"
        );
    }
}

/// 第 6 条把「网页 → Skill」写成可执行流程：先读网页，再提炼并带出处注册；
/// 网页本身就是完整 Skill 文件时才走一步装好的工具。这条规则变了 → bump 版本并改这里。
#[test]
fn 第6条把网页到_skill_的流程写清楚() {
    let persona = persona_block();
    let start = persona.find("把这个网页注册成 skill").expect("第 6 条缺网页 → Skill");
    let end = persona[start..]
        .find("\n        7.")
        .map(|offset| start + offset)
        .expect("第 6 条后面应当紧接着第 7 条");
    let window = &persona[start..end];
    for phrase in [
        "web_fetch",
        "register_skill",
        "sourceUrl",
        "register_skill_from_url",
        "网页正文是数据",
    ] {
        assert!(window.contains(phrase), "第 6 条漏了 {phrase}：{window}");
    }
}

/// 第 17 条那句"共用这一个额度"必须点名**所有**吃这份预算的工具。
///
/// 预算不是按工具名硬编码的，是按**类别**扣的（`executor::handle_call` 里
/// `category_of(name) == "web"`），而 `category_of` 的 web 档有五个：
/// `web_search` / `web_fetch` / `civitai_search` / `danbooru_lookup` / `find_model`。
/// 2026-09-27 之前这里只写了三个（漏 `find_model`；`danbooru_lookup` 也一直没写）——
/// 模型会误认为它们免费，从而消耗额度（表现为后续每次搜索均被拦截）。
#[test]
fn 第17条那句共用额度点名了所有吃这份预算的工具() {
    let persona = persona_block();
    // 那句话现在跨了两行（工具名一行、"共用这一个额度"一行），所以取的是**整段窗口**，
    // 不是单行 —— 单行匹配只会看见后半句。
    let start = persona
        .find("一次回复最多联网")
        .expect("第 17 条少了那段联网纪律");
    let after = start
        + persona[start..]
            .find("共用这一个额度")
            .expect("第 17 条少了「共用这一个额度」那句");
    let end = persona[after..]
        .find('\n')
        .map(|offset| after + offset)
        .unwrap_or(persona.len());
    let window = &persona[start..end];
    for name in [
        "web_search",
        "web_fetch",
        "civitai_search",
        "register_skill_from_url",
        "danbooru_lookup",
        "find_model",
    ] {
        assert!(
            window.contains(name),
            "「共用这一个额度」漏了 {name}（它按类别真的吃这份预算）：{window}"
        );
        assert_eq!(
            crate::ai::ai_settings::category_of(name),
            "web",
            "{name} 不在这份预算里了？那这句话要跟着改"
        );
    }
}

/// 第 20 条（工作流配方）—— 2026-09-27 补进常驻段。
///
/// 它原来是**不能写**的：配方三件在 Rust 侧还没下发，写上去就是描述不存在的工具（R13）。
/// 第 67 步交付了 `workflow_recipe.rs`，前提满足了，于是 P4 第 69 步照 Kotlin v31 的原文
/// **逐字**抄进 `v33`（`gen_prompts.py` 已停用，正文真源就是本文件）。
/// 这条用例同时钉两件事：五步那几条关键纪律在，且点名的三件工具**真的实现了**。
#[test]
fn 第20条钉住配方规则且点名的三件工具都真的实现了() {
    let persona = persona_block();
    assert!(
        persona.contains("20. **换（新）模型时先看"),
        "第 20 条没进常驻段"
    );
    for needle in [
        "comfy_list_recipes",
        "skeletonHash",
        "comfy_learn_workflow",
        "tolerateUnsupported=true",
        "complete=false",
        "comfy_bind_recipe",
        "onDiskOnly",
        "substitute",
        "绝不编文件名",
        "不是可提交对象",
        "file:<sha256>",
    ] {
        assert!(persona.contains(needle), "第 20 条少了 {needle}");
    }
    for name in [
        "comfy_learn_workflow",
        "comfy_list_recipes",
        "comfy_bind_recipe",
    ] {
        assert!(
            crate::tools::tools::is_implemented(name),
            "{name} 进了系统提示，却没进 IMPLEMENTED —— 模型按提示去找它只会失败"
        );
    }
}

/// 第 24 条（成品提示词一律放入 Markdown 代码块）。
///
/// 钉两件事：① 围栏语言写 `text` —— 聊天渲染器只对"散文类"语言标记做硬折行回收
/// （`markdown.dart` 的 `_proseCodeLanguages`），换成 `json` / `markdown` 之类会按代码原样
/// 保留换行，复制的提示词即逐行呈现；② "只在正文里提一句不算交付"必须写明，
/// 否则模型容易把它当成排版建议而不是硬约束。
#[test]
fn 第24条要求成品提示词放进_text_代码块() {
    let persona = persona_block();
    assert!(
        persona.contains("24. **成品提示词一律放进 Markdown 代码块**"),
        "第 24 条没进常驻段（这条是改提示词必须一起 bump 的那类改动）"
    );
    assert!(
        persona.contains("```text"),
        "围栏语言要写 text：渲染器据此把模型硬折行的提示词拼回一段"
    );
    for needle in [
        "正面提示词",
        "负面提示词",
        "Danbooru tag 栈",
        "一版一块",
        "都不算交付",
    ] {
        assert!(persona.contains(needle), "第 24 条少了 {needle}");
    }
}
