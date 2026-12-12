//! `skills` 的单元测试（主体代码在 [`skills`](super) —— 与主体分离）。
//!
//! `use super::*;` 照旧：子模块能看见父模块的私有项，所以用例一行都不用改。

use super::*;
use serde_json::json;

#[test]
fn frontmatter_认块标量与引号() {
    let raw =
        "---\nname: demo\ndescription: |\n  第一行\n  第二行\nwhenToUse: '场景 X'\n---\n正文\n";
    let (meta, body) = parse_front_matter(raw);
    assert_eq!(meta.get("name").unwrap(), "demo");
    assert_eq!(meta.get("description").unwrap(), "第一行\n第二行");
    assert_eq!(meta.get("whentouse").unwrap(), "场景 X");
    // Kotlin 的 `lines()` 末尾换行不产生空行 → body 就是 "正文"（不带结尾换行）
    assert_eq!(body, "正文");

    // 折行块标量 `>` → 空格连接
    let folded = "---\ndescription: >-\n  甲\n  乙\n---\nbody";
    let (meta, _) = parse_front_matter(folded);
    assert_eq!(meta.get("description").unwrap(), "甲 乙");

    // 没有 frontmatter：meta 空、body 是原文（不许把正文吃掉）
    let (meta, body) = parse_front_matter("# 标题\n正文");
    assert!(meta.is_empty());
    assert_eq!(body, "# 标题\n正文");

    // 未闭合的 frontmatter：**整个当正文**（宁可多一段，也别把内容丢了）
    let (meta, body) = parse_front_matter("---\nname: x\n正文");
    assert!(meta.is_empty());
    assert!(body.starts_with("---"));
}

#[test]
fn 名称规则与_kotlin_一致() {
    assert!(valid_name("a"));
    assert!(valid_name("a-b-c"));
    assert!(valid_name("a1"));
    assert!(!valid_name("A"));
    assert!(!valid_name("-a"));
    assert!(!valid_name("a_b"));
    assert!(!valid_name(""));
    assert!(!valid_name(&"a".repeat(65)));
    assert!(valid_name(&"a".repeat(64)));
}

#[test]
fn 空白压平只吃_ascii_空白() {
    assert_eq!(collapse_whitespace("a\n\n b\tc"), "a b c");
    assert_eq!(collapse_whitespace("  a  ").trim(), "a");
    // 全角空格**不是** Java 的 \s：不能被吃掉（否则两端提示词不一样）
    assert_eq!(collapse_whitespace("a\u{3000}b"), "a\u{3000}b");
}

#[test]
fn 扫描认_bundle_与平铺两种形态并且非法项要标记出来() {
    let dir = crate::infra::testpaths::scratch("skills");
    let user = dir.join("user");
    std::fs::create_dir_all(user.join("good-skill")).unwrap();
    std::fs::write(
        user.join("good-skill").join("SKILL.md"),
        "---\nname: good-skill\ndescription: 好用\n---\n正文",
    )
    .unwrap();
    std::fs::write(
        user.join("flat.md"),
        "---\nname: flat\ndescription: 平铺\n---\n正文",
    )
    .unwrap();
    // 非法项：目录名与 frontmatter 的 name 不一致（不许静默忽略，也不许进 catalog）
    std::fs::create_dir_all(user.join("bad-name")).unwrap();
    std::fs::write(
        user.join("bad-name").join("SKILL.md"),
        "---\nname: other-name\ndescription: x\n---\n正文",
    )
    .unwrap();
    // 缺 description
    std::fs::write(user.join("no-desc.md"), "---\nname: no-desc\n---\n正文").unwrap();

    let entries = catalog(&dir.join("builtin"), &user);
    let names: Vec<&str> = entries.iter().map(|e| e.name.as_str()).collect();
    assert_eq!(
        names,
        vec!["flat", "good-skill"],
        "非法项不进 catalog，合法的按 name 升序"
    );

    let all = scan(&dir.join("builtin"), &user);
    assert_eq!(all.len(), 4, "scan() 照样列出非法项（界面要显示诊断）");
    assert_eq!(all.iter().filter(|e| !e.valid).count(), 2);
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn 平铺技能通过_read_body_能加载() {
    let dir = crate::infra::testpaths::scratch("skills-flat-load");
    let user = dir.join("user");
    std::fs::create_dir_all(&user).unwrap();
    std::fs::write(
        user.join("flat.md"),
        "---\nname: flat\ndescription: 平铺\n---\n正文",
    )
    .unwrap();
    let found = read_body(&dir.join("builtin"), &user, "flat").expect("找得到平铺技能");
    assert!(found.valid, "平铺技能必须能通过校验：{:?}", found.valid);
    assert_eq!(found.body, "正文");
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn 平铺文件的名字可以与_frontmatter_不同() {
    let dir = crate::infra::testpaths::scratch("skills-flat-rename");
    let user = dir.join("user");
    std::fs::create_dir_all(&user).unwrap();
    std::fs::write(
        user.join("Anima提示词.md"),
        "---\nname: anima-prompt\ndescription: 平铺改名\n---\n正文",
    )
    .unwrap();
    let found = read_body(&dir.join("builtin"), &user, "anima-prompt").expect("按 name 找得到");
    assert!(found.valid);
    assert_eq!(found.entry.name, "anima-prompt");
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn 目录注入只收_model_invocable_且尊重停用名单() {
    let dir = crate::infra::testpaths::scratch("skills-invocable");
    let user = dir.join("user");
    std::fs::create_dir_all(&user).unwrap();
    std::fs::write(
        user.join("manual.md"),
        "---\nname: manual\ndescription: 只让用户调\ndisable-model-invocation: true\n---\n正文",
    )
    .unwrap();
    std::fs::write(
        user.join("auto.md"),
        "---\nname: auto\ndescription: 模型可调\n---\n正文",
    )
    .unwrap();

    let names: Vec<String> = catalog(&dir.join("builtin"), &user)
        .into_iter()
        .map(|s| s.name)
        .collect();
    assert_eq!(names, vec!["auto"], "disable-model-invocation 的不进目录");

    let disabled: HashSet<String> = HashSet::from(["auto".to_string()]);
    let none = catalog_with(&dir.join("builtin"), &user, &disabled);
    assert!(none.is_empty(), "停用的不进目录");
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn 用户版不合法时目录回落到内置版() {
    let dir = crate::infra::testpaths::scratch("skills-override-invalid");
    let builtin = dir.join("builtin");
    let user = dir.join("user");
    std::fs::create_dir_all(&builtin).unwrap();
    std::fs::create_dir_all(&user).unwrap();
    std::fs::write(
        builtin.join("same.md"),
        "---\nname: same\ndescription: 内置\n---\n正文",
    )
    .unwrap();
    // 缺 description → 非法
    std::fs::write(user.join("same.md"), "---\nname: same\n---\n用户正文").unwrap();

    let found = catalog(&builtin, &user);
    assert_eq!(found.len(), 1);
    assert_eq!(found[0].description, "内置", "用户版非法时应回落到内置版");
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn bundle_附带文件能列出来() {
    let dir = crate::infra::testpaths::scratch("skills-bundle-files");
    let user = dir.join("user");
    let bundle = user.join("with-files");
    std::fs::create_dir_all(bundle.join("references")).unwrap();
    std::fs::write(
        bundle.join("SKILL.md"),
        "---\nname: with-files\ndescription: 带附件\n---\n正文",
    )
    .unwrap();
    std::fs::write(bundle.join("references").join("a.md"), "参考").unwrap();
    let found = read_body(&dir.join("builtin"), &user, "with-files").expect("读取技能");
    let files = bundle_files(&found);
    assert_eq!(files.len(), 1);
    assert_eq!(files[0].0, "references/a.md");
    // 平铺技能没有 bundle，列不出附带文件
    std::fs::write(
        user.join("flat.md"),
        "---\nname: flat\ndescription: 平铺\n---\n正文",
    )
    .unwrap();
    let flat = read_body(&dir.join("builtin"), &user, "flat").expect("读取平铺");
    assert!(bundle_files(&flat).is_empty());
    let _ = std::fs::remove_dir_all(&dir);
}

/// `load_skill` 结果里的**快照卡**（2026-12-01）：工具结果要能画成"这次加载的是哪一份 skill"。
///
/// 判据五条：① 名字 / 描述 / 版本原样带来；② `digest` 是**文件原文**的指纹（与 Run 的
/// `skill_snapshot` 同一个口径，卡片与库里的快照要对得上）；③ 字数按**字符**算、不是字节；
/// ④ `excerpt` 只给开头，且**正文仍整份**交给模型（卡片不是为了省正文）；
/// ⑤ 附带文件与 `bundle_files` 一致（扫描只做一次，两处不能各扫各的）。
#[test]
fn snapshot_card_带描述版本字数与正文开头() {
    let dir = crate::infra::testpaths::scratch("skills-snapshot-card");
    let user = dir.join("user");
    let bundle = user.join("card-demo");
    std::fs::create_dir_all(bundle.join("references")).unwrap();
    let body = "一".repeat(SNAPSHOT_EXCERPT_CHARS + 50);
    let raw = format!(
        "---\nname: card-demo\ndescription: 卡片用的技能\nversion: 1.2.3\n---\n{body}"
    );
    std::fs::write(bundle.join("SKILL.md"), &raw).unwrap();
    std::fs::write(bundle.join("references").join("a.md"), "参考").unwrap();

    let found = read_body(&dir.join("builtin"), &user, "card-demo").expect("读取技能");
    let files = bundle_files(&found);
    let card = found.snapshot_card(&files);

    assert_eq!(card["name"], json!("card-demo"));
    assert_eq!(card["description"], json!("卡片用的技能"));
    assert_eq!(card["version"], json!("1.2.3"));
    assert_eq!(card["source"], json!("user"));
    // 指纹与 `SkillBody.digest` 同一个值（同一个文件原文）
    assert_eq!(card["digest"], json!(found.digest));
    assert_eq!(found.digest, short_digest(&raw), "指纹必须是文件原文的");
    // 字数按字符：中文一个字算一个，按字节算会多出三倍
    assert_eq!(
        card["chars"].as_u64(),
        Some(SNAPSHOT_EXCERPT_CHARS as u64 + 50)
    );
    // 摘录只给开头、带省略号；正文本身一个字不少
    let excerpt = card["excerpt"].as_str().unwrap();
    assert!(excerpt.ends_with('…'), "截断要有省略号：{excerpt}");
    assert_eq!(
        excerpt.chars().count(),
        SNAPSHOT_EXCERPT_CHARS + 1,
        "摘录上限是 {} 个字 + 省略号",
        SNAPSHOT_EXCERPT_CHARS
    );
    assert_eq!(found.body.chars().count(), SNAPSHOT_EXCERPT_CHARS + 50);
    // `body` 是**整份**正文：界面详情弹窗读的是它（2026-12-06，用户："为什么老给我截断？"）。
    // 只认 `excerpt` 的话，流式那一刻消息块还没落库，界面手上只有事件 —— 点开永远是半句话。
    assert_eq!(card["body"].as_str(), Some(found.body.as_str()));
    assert!(
        card["body"].as_str().unwrap().chars().count()
            > card["excerpt"].as_str().unwrap().chars().count(),
        "正文全文必须比摘录长，否则摘录还是被当成了正文"
    );
    // 附带文件与 bundle_files 一致
    let listed = card["files"].as_array().unwrap();
    assert_eq!(listed.len(), files.len());
    assert_eq!(listed[0]["path"], json!("references/a.md"));
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn 同名时用户版胜出() {    let dir = crate::infra::testpaths::scratch("skills-override");
    let builtin = dir.join("builtin");
    let user = dir.join("user");
    std::fs::create_dir_all(&builtin).unwrap();
    std::fs::create_dir_all(&user).unwrap();
    std::fs::write(
        builtin.join("same.md"),
        "---\nname: same\ndescription: 内置\n---\n正文",
    )
    .unwrap();
    std::fs::write(
        user.join("same.md"),
        "---\nname: same\ndescription: 用户\n---\n正文",
    )
    .unwrap();
    let found = catalog(&builtin, &user);
    assert_eq!(found.len(), 1, "同名只留一条");
    assert_eq!(found[0].description, "用户");
    let _ = std::fs::remove_dir_all(&dir);
}

/// 随包扫描的根目录：`<项目根>/skills/builtin`。
///
/// `CARGO_MANIFEST_DIR` 就是 `server-rs/`（cargo 编译期给的），**现探**而不是写死盘符。
fn packaged_builtin_root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("..")
        .join("skills")
        .join("builtin")
}

/// 用户投放口：**临时目录**里放一份空目录，绝不碰本机真实的 `<storage>\ai\skills`
/// （那里是别的用户的 skill 正文，只读都不该做，更不该断言它的内容）。
fn empty_user_root(tag: &str) -> PathBuf {
    let dir = crate::infra::testpaths::scratch(tag)
        .join("ai")
        .join("skills");
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

/// 收尾：`ai/skills` 往上两层才是 `scratch` 目录，用官方收尾（失败也不把用例变红）。
fn drop_user_root(user: &Path) {
    if let Some(scratch) = user.parent().and_then(Path::parent) {
        crate::infra::testpaths::cleanup(scratch);
    }
}

/// 随包分发的 Skill **全部**要能过校验。
///
/// 为什么要有这条：内置 Skill 是"只读、不可删"的，坏了也不会有人去界面删它 ——
/// 表现就是 `catalog` 静默把它滤掉、模型永远看不见，而界面上只多出一条带
/// `validationError` 的卡片。这个仓库里已经踩过一次（2026-11-11 的一份内置 skill
/// 首行是 `\---`，正文整篇被转义）。所以直接把"每一份都合法"钉成用例。
#[test]
fn 随包内置的_skill_全部合法() {
    let builtin = packaged_builtin_root();
    assert!(
        builtin.is_dir(),
        "找不到随包 Skill 目录：{}",
        builtin.display()
    );
    let scanned = scan_root(&builtin, "builtin");
    assert!(
        !scanned.is_empty(),
        "{} 里一个 skill 都没扫到",
        builtin.display()
    );
    let broken: Vec<String> = scanned
        .iter()
        .filter(|(_, parsed)| !parsed.valid)
        .map(|(name, parsed)| {
            format!(
                "{name}：{}",
                parsed.validation_error.as_deref().unwrap_or("（没有原因）")
            )
        })
        .collect();
    assert!(
        broken.is_empty(),
        "随包 Skill 有不合法的（不会进系统提示）：{broken:?}"
    );
}

/// 两个"要成套用"的内置 Skill 必须真的随包、且能被 `read_body` 读到。
///
/// 名字合同来自 `skills/builtin/_README.txt`：`r2i-prompt` / `aesthetic-direction` 都写着
/// "管画风的那份在 `style-reverse`"，任一改名而其余不改时，模型会拿到一句指不到人的
/// 交叉引用。改名字时这条用例会失败，提醒把引用一起改掉。
#[test]
fn 美学统筹与画风反推随包且可加载() {
    let builtin = packaged_builtin_root();
    let user = empty_user_root("skills-packaged-aesthetic");
    for name in ["aesthetic-direction", "style-reverse"] {
        let found = read_body(&builtin, &user, name).unwrap_or_else(|| panic!("随包缺 {name}"));
        assert!(found.valid, "{name} 不合法：{:?}", {
            let scanned = scan_root(&builtin, "builtin");
            scanned
                .iter()
                .find(|(n, _)| n == name)
                .and_then(|(_, p)| p.validation_error.clone())
        });
        assert_eq!(found.source, "builtin");
        assert!(found.model_invocable, "{name} 要能被模型自己加载");
        assert!(!found.body.trim().is_empty());
        // 正文要真的能打开：有 `references/` 的那一份，附件必须跟着随包
        // （只查"正文里引用了 references/"的那些，不预设每一份都带目录）
        if found.body.contains("references/") {
            assert!(
                !bundle_files(&found).is_empty(),
                "{name} 正文引用了 references/，但目录没跟着随包"
            );
        }
    }
    // `aesthetic-direction` 的配方表全在 `references/` 里，缺了它就是一份指不到任何文件的目录
    let aesthetic =
        read_body(&builtin, &user, "aesthetic-direction").expect("随包缺 aesthetic-direction");
    assert!(
        !bundle_files(&aesthetic).is_empty(),
        "aesthetic-direction 的 references/ 没跟着随包"
    );
    // 进得了系统提示的目录（合法 + 可被模型调用 + 未停用）
    let names: Vec<String> = catalog(&builtin, &user)
        .into_iter()
        .map(|s| s.name)
        .collect();
    assert!(
        names.iter().any(|n| n == "aesthetic-direction"),
        "{names:?}"
    );
    assert!(names.iter().any(|n| n == "style-reverse"), "{names:?}");
    drop_user_root(&user);
}

/// 随包 Skill 的**目录行**必须能在系统提示里待住。
///
/// `system_prompt::render` 给每条描述 240 字、`whenToUse` 120 字。超了不是报错，
/// 而是**静默截断**——描述写到一半被切掉，剩下的半句在提示里永远是丢的。
/// 这两份的 frontmatter 最容易越写越长（v3 / v9 都是几百字），所以钉一条用例：
/// 谁再往里堆字，先在这里失败，而不是等到模型认错任务。
///
/// ⚠ **2026-12-04 起扫的是 `skills/builtin` 下全部随包 Skill**（原来只查两份）。
/// 只查两份的后果已经发生过：`r2i-prompt` 的 description 涨到 459 字、`inpaint-composite`
/// 到 651 字，全都在模型真正读到的目录行里被切掉一半，而用例一直绿 ——
/// "提示词写得对不对"看不见，先看见的是"AI 挑错了 Skill"。
/// `catalog` 的返回值不带来源，所以这里**直接按用户目录为空**来保证"扫到的都是内置的"。
#[test]
fn 随包_skill_的目录行不会被系统提示截断() {
    let builtin = packaged_builtin_root();
    let user = empty_user_root("skills-packaged-prompt-line");
    let entries = catalog(&builtin, &user);
    let mut checked = 0;
    for entry in &entries {
        let name = entry.name.as_str();
        // 上限对齐 `system_prompt::render` 的 240 / 120（多留 1 字余量给判定口径差异）
        let desc = entry.one_line_for_prompt();
        assert!(
            desc.chars().count() <= 240,
            "{name} 的 description 会进提示词就被截断（{} 字 > 240）",
            desc.chars().count()
        );
        let when = collapse_whitespace(entry.when_to_use.as_deref().unwrap_or(""));
        assert!(
            !when.is_empty(),
            "{name} 没有 whenToUse：模型只读 description 与 whenToUse 两行来挑 skill"
        );
        assert!(
            when.chars().count() <= 120,
            "{name} 的 whenToUse 会进提示词就被截断（{} 字 > 120）",
            when.chars().count()
        );
        checked += 1;
    }
    // 扫描本身不能空转：随包目录里一份都没扫到，这条用例就只是"绿"而不是"查过"
    assert!(checked >= 10, "随包 Skill 只扫到 {checked} 份，扫描根可能不对");
    drop_user_root(&user);
}

/// 词数预算只有一份口令：**景别三档**（远景 50–75 / 中景与全身 75–125 /
/// 景物"写有什么、不写长什么样"）。
///
/// 为什么要在后端钉这一条：这三句话同时活在 4 个文件里 —— `prompt-engine`
/// （现行权威）、`r2i-prompt`（历史，已标"已合并"）、`aesthetic-direction` 与它的
/// `r2i-handoff.md`。改其中一处而漏掉另一处，表现是"有的任务按 75 词收、
/// 有的还按 600 词凑"，而单看任何一份文件都发现不了。
///
/// 同时钉住**旧口径必须消失**：`600–850` 那种整篇下限一旦还在，就会与三档打架，
/// 而模型会挑"更熟悉"的那一条执行。
#[test]
fn 词数预算的景别三档在四个文件里一致() {
    let builtin = packaged_builtin_root();
    let files: [(&str, &str); 4] = [
        ("prompt-engine", "SKILL.md"),
        ("prompt-engine", "references/framing.md"),
        ("r2i-prompt", "SKILL.md"),
        ("aesthetic-direction", "references/r2i-handoff.md"),
    ];
    let mut checked = 0;
    for (skill, rel) in files {
        let path = builtin.join(skill).join(rel);
        let Ok(text) = std::fs::read_to_string(&path) else {
            continue; // 发布包里没有源码树：只在源码树上检查
        };
        checked += 1;
        // 三档的三段数字：远景 / 中景与全身 / 景物（景物不限词数，只给写法）
        assert!(
            text.contains("50") && (text.contains("75") || text.contains("50–75")),
            "{} 没写远景那一档（50–75 词）",
            path.display()
        );
        assert!(
            text.contains("75–125") || text.contains("75~125"),
            "{} 没写中景与全身那一档（75–125 词）",
            path.display()
        );
        assert!(
            text.contains("写有什么") && text.contains("不写长什么样"),
            "{} 没写景物那一档的写法",
            path.display()
        );
        // 旧口径：整篇 600–850 的"防漏下限"必须已经作废
        assert!(
            !text.contains("600–850") && !text.contains("600~850"),
            "{} 还留着旧口径「600–850」—— 它会和三档打架",
            path.display()
        );
    }
    assert!(checked >= 3, "只读到 {checked} 个 word-budget 文件，扫描根可能不对");
}

/// `aesthetic-direction` 的接线文档：词数不再设下限，**必写的画风约束**要写清。
///
/// 旧口径是"600–850 是防漏下限，不是构图上限"；现在防漏改由三样画风约束承担
/// （介质词、线 / 填充契约、色板与光的方向）。这三样漏了，出图就不是这张卡的样子，
/// 而词数少了本身不算漏。
#[test]
fn 接线文档要求必写的画风约束而不是词数下限() {
    let path = packaged_builtin_root()
        .join("aesthetic-direction")
        .join("references")
        .join("r2i-handoff.md");
    let Ok(text) = std::fs::read_to_string(&path) else {
        return; // 发布包
    };
    assert!(text.contains("不设整体下限"), "接线文档没有写清「不设整体下限」");
    assert!(text.contains("作废"), "接线文档没有把旧口径标成作废");
    assert!(text.contains("介质词"), "接线文档缺「介质词」这条必写约束");
    assert!(text.contains("填充契约"), "接线文档缺「线 / 填充契约」这条必写约束");
    assert!(text.contains("色板"), "接线文档缺「色板」这条必写约束");
}
