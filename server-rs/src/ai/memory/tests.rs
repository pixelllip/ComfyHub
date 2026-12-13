//! `memory` 的单元测试（主体代码在 [`memory`](super) —— 与主体分离）。
//!
//! `use super::*;` 照旧：子模块能看见父模块的私有项，所以用例一行都不用改。

use super::*;

#[test]
fn 条数只数非空行() {
    assert_eq!(count_entries(""), 0);
    assert_eq!(count_entries("- a\n- b\n"), 2);
    assert_eq!(count_entries("- a\n\n   \n- b"), 2);
    assert_eq!(count_entries("\n\n"), 0);
}

#[test]
fn utf16_截断与_kotlin_take_一致() {
    // 中文按 1 个码元
    assert_eq!(take_utf16("中文abc", 3), "中文a");
    // emoji 占 2 个码元：limit 停在 emoji 中间时**整个丢掉**（Kotlin 会截出半个代理对，
    // 那种字符串根本不能进 JSON —— 这里刻意比 Kotlin 更严，代价是极端输入下少一个字符）
    let text = "a😀b";
    assert_eq!(take_utf16(text, 1), "a");
    assert_eq!(
        take_utf16(text, 3),
        "a😀",
        "limit 正好够放下整个 emoji 时要包含它"
    );
    assert_eq!(take_utf16(text, 4), "a😀b");
}

#[test]
fn 读不到文件就是空而不是报错() {
    // ⚠ 这一支要的就是"**读不到**"：只拼路径、不许创建
    let dir = crate::infra::testpaths::root().join("memory-没有这个目录");
    assert_eq!(read(&dir), "");
    let memory = prompt(&dir);
    assert_eq!(memory.text, "");
    assert!(memory.is_empty());
    assert_eq!(memory.total_entries, 0);
    assert_eq!(memory.omitted_entries, 0);
}

/// 两条上限各管一件事，而且**都能被钉住**：
/// * 写入上限 = 条数上限 × 单条上限（含换行）= 100 条满长条目**真的写得下**；
/// * 注入上限 8000 —— 提示词只放最新一截，其余靠 `recall_memory` 查。
///
/// 只改其中一个常量、或者把"留最新"写成"留最新一条"，这条都会红
/// （2026-11-14 用户报"8000 字符很快就撞到 100 条上限"的回归）。
#[test]
fn 写入上限装得下_100_条满长条目() {
    assert_eq!(MAX_CHARS, MAX_ENTRIES as usize * MAX_ENTRY_CHARS + 99);
    // 注入上限必须**小于**写入上限（下面那条"write 收下、prompt 只留一截"就是它的判据）

    let dir = crate::infra::testpaths::scratch("memory-two-tier");
    // 每条**正好 500 字**（`- 第NNN条` 占 7 个，补 493 个"字"），共 100 条：
    // 连换行算进去正好等于写入上限 —— 差一个字符就写不进去，这条判据很硬。
    let entries: Vec<String> = (0..MAX_ENTRIES as usize)
        .map(|i| format!("- 第{i:03}条{}", "字".repeat(MAX_ENTRY_CHARS - 7)))
        .collect();
    let content = entries.join("\n");
    assert_eq!(content.encode_utf16().count(), MAX_CHARS);
    let dto = write(&dir, &content).unwrap();
    assert_eq!(dto.entry_count, MAX_ENTRIES);

    let memory = prompt(&dir);
    assert_eq!(memory.total_entries, MAX_ENTRIES);
    assert!(memory.text.encode_utf16().count() <= PROMPT_CHARS);
    assert!(memory.text.contains("第099条"), "最新的那条必须在");
    assert!(!memory.text.contains("第000条"), "最旧的让出额度");
    // **留得最多**：不是只留最新一条（那是把"留最新"写反了）。
    let kept = memory
        .text
        .lines()
        .filter(|line| line.starts_with("- "))
        .count() as i64;
    assert_eq!(kept, MAX_ENTRIES - memory.omitted_entries);
    assert!(kept >= 10, "8000 字符至少该装下 10 条满长条目，实际 {kept}");
    assert!(
        memory
            .text
            .contains(&format!("更早的 {} 条", memory.omitted_entries)),
        "省略了多少条必须写在正文里"
    );
    let _ = std::fs::remove_dir_all(&dir);
}

/// 省略发生时：正文留最新、说明写清"更早的 N 条没放进来"、标题条数仍然是真的。
#[test]
fn 省略最早若干条时如实报条数() {
    let dir = crate::infra::testpaths::scratch("memory-prompt-omitted");
    let entries: Vec<String> = (0..40)
        .map(|i| format!("- [2026-11-1{}] 第{i:02}条{}", i % 10, "字".repeat(280)))
        .collect();
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(dir.join(FILE_NAME), entries.join("\n") + "\n").unwrap();

    let memory = prompt(&dir);
    assert!(memory.text.encode_utf16().count() <= PROMPT_CHARS);
    assert!(memory.omitted_entries > 0, "这段夹具必须真的触发省略");
    assert_eq!(memory.total_entries, 40);
    // 每条约 300 字符 → 8000 装得下二十多条；按"只留最新一条"写就会掉到 1。
    let kept = memory
        .text
        .lines()
        .filter(|line| line.starts_with("- "))
        .count() as i64;
    assert!(kept >= 20, "留得最多才对，实际只留了 {kept} 条");
    assert_eq!(kept, 40 - memory.omitted_entries);
    assert!(
        memory.text.contains("第39条"),
        "最新一条必须在（追加在末尾，截断只能动前面的）"
    );
    assert!(
        !memory.text.contains("第00条"),
        "最旧的条目应该被省略掉，而不是占着额度"
    );
    assert!(
        memory
            .text
            .contains(&format!("更早的 {} 条", memory.omitted_entries)),
        "省略了多少条必须写在正文里：\n{}",
        memory.text
    );
    let _ = std::fs::remove_dir_all(&dir);
}

/// 手工改出一条比上限还长的**单条**：不许报错、不许返回空，留结尾并说清楚。
#[test]
fn 单条超长的手改文件也不丢正文() {
    let dir = crate::infra::testpaths::scratch("memory-prompt-tail");
    let long = format!("- 开头{}结尾", "长".repeat(PROMPT_CHARS + 500));
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(dir.join(FILE_NAME), long).unwrap();

    let memory = prompt(&dir);
    assert!(memory.text.encode_utf16().count() <= PROMPT_CHARS);
    assert!(memory.text.contains("结尾"), "留的是结尾（最新内容在末尾）");
    assert!(memory.text.contains("只放了结尾"), "{}", memory.text);
    assert_eq!(memory.total_entries, 1);
    let _ = std::fs::remove_dir_all(&dir);
}

/// 整篇放得下时**一个字节都不许动**（不许加说明、不许改顺序）。
#[test]
fn 放得下时正文原样返回() {
    let dir = crate::infra::testpaths::scratch("memory-prompt-plain");
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(dir.join(FILE_NAME), "- 第一条\n- 第二条\n").unwrap();

    let memory = prompt(&dir);
    assert_eq!(memory.text, "- 第一条\n- 第二条");
    assert_eq!(memory.total_entries, 2);
    assert_eq!(memory.omitted_entries, 0);
    let _ = std::fs::remove_dir_all(&dir);
}

/// 只是空行把文件撑过上限时，**没有省略就不许说省略**（说明里那句"更早的 N 条"会变成假话）。
#[test]
fn 只有空行超限时不编造省略() {
    let dir = crate::infra::testpaths::scratch("memory-prompt-blank");
    std::fs::create_dir_all(&dir).unwrap();
    let mut text = "- 甲\n- 乙".to_string();
    text.push_str(&"\n\n".repeat(PROMPT_CHARS)); // 空行把整篇撑到远超上限
    std::fs::write(dir.join(FILE_NAME), text).unwrap();

    let memory = prompt(&dir);
    assert_eq!(memory.text, "- 甲\n- 乙");
    assert_eq!(memory.omitted_entries, 0);
    assert_eq!(memory.total_entries, 2);
    let _ = std::fs::remove_dir_all(&dir);
}

/// 界面那一套：整篇替换 / 追加一条 / 按下标删 / 清空的往返。
///
/// ⚠ 这条用例盯的是"**读 → 改 → 写是一次幂等的往返**"：Kotlin 落盘时统一加结尾换行、
/// 读回来去掉首尾空白。少这一下，界面里每按一次保存就多攒一个空行。
#[test]
fn 界面写入往返是幂等的() {
    let dir = crate::infra::testpaths::scratch("memory-ui");

    // 空 → 写两条 → 条数与内容
    let dto = write(&dir, "- 第一条\n- 第二条\n").unwrap();
    assert_eq!(dto.content, "- 第一条\n- 第二条");
    assert_eq!(dto.entry_count, 2);
    assert_eq!(dto.max_chars, MAX_CHARS as i64);
    assert_eq!(dto.max_entries, MAX_ENTRIES);
    assert!(dto.updated_at.is_some(), "文件在 → updatedAt 一定有值");
    assert!(dto.path.ends_with("memory.md"));
    // 落盘带结尾换行（人看才像正常文件）
    assert_eq!(
        std::fs::read_to_string(dir.join(FILE_NAME)).unwrap(),
        "- 第一条\n- 第二条\n"
    );

    // 再"读 → 原样写"一次：内容一个字节都不许变（幂等）
    let again = write(&dir, &read_dto(&dir).content).unwrap();
    assert_eq!(again.content, "- 第一条\n- 第二条");
    assert_eq!(
        std::fs::read_to_string(dir.join(FILE_NAME)).unwrap(),
        "- 第一条\n- 第二条\n"
    );

    // 追加：手动输入的**不带日期前缀**
    let dto = append_user(&dir, "第三条").unwrap();
    assert_eq!(dto.content, "- 第一条\n- 第二条\n- 第三条");
    // 判重（同一句再说一遍不算新增、也不加行）
    let dto = append_user(&dir, "第三条").unwrap();
    assert_eq!(dto.entry_count, 3);

    // 按下标删中间那条；越界下标忽略掉（界面手里的列表可能只差一瞬间）
    let dto = delete_entries(&dir, &[1, 99]).unwrap();
    assert_eq!(dto.content, "- 第一条\n- 第三条");
    // 空下标 = 原样返回
    assert_eq!(
        delete_entries(&dir, &[]).unwrap().content,
        "- 第一条\n- 第三条"
    );

    // 清空
    let dto = clear(&dir).unwrap();
    assert_eq!(dto.content, "");
    assert_eq!(dto.entry_count, 0);
    assert_eq!(std::fs::read_to_string(dir.join(FILE_NAME)).unwrap(), "");
    let _ = std::fs::remove_dir_all(&dir);
}

/// 三种超限各自回**哪个稳定码** —— 这是界面上"红色提示说什么"的全部依据。
///
/// 为什么不用"拿人话 `contains` 猜码"：`记忆太长（N > 50099 字符）` 里也有"太长"，
/// 而它该是 `MEMORY_TOO_LARGE`（单条 501 字符那条才是 `INVALID_ARGUMENT`）——
/// 靠字符串猜必然把这两档混掉，而"该去清理记忆"和"该把这条拆短"是两种处置。
#[test]
fn 三类超限的稳定码各不相同() {
    let dir = crate::infra::testpaths::scratch("memory-codes");

    // 单条太长（501 > 500）→ INVALID_ARGUMENT
    let long_entry = "字".repeat(MAX_ENTRY_CHARS + 1);
    let e = append_user(&dir, &long_entry).unwrap_err();
    assert_eq!(e.code, "INVALID_ARGUMENT");
    assert!(e.message.contains("拆成几条"), "{}", e.message);

    // 空内容 → INVALID_ARGUMENT
    assert_eq!(
        append_user(&dir, "   ").unwrap_err().code,
        "INVALID_ARGUMENT"
    );

    // 整篇太长（> 上限）→ MEMORY_TOO_LARGE（**不是** INVALID_ARGUMENT）
    let e = write(&dir, &"字".repeat(MAX_CHARS + 1)).unwrap_err();
    assert_eq!(e.code, "MEMORY_TOO_LARGE");
    assert!(
        e.message
            .starts_with(&format!("记忆太长（{} > {MAX_CHARS} 字符）", MAX_CHARS + 1)),
        "{}",
        e.message
    );

    // 条数满了 → MEMORY_FULL（不静默丢、也不挤掉最旧的一条）
    let full: String = (0..MAX_ENTRIES)
        .map(|i| format!("- 第{i}条"))
        .collect::<Vec<_>>()
        .join("\n");
    write(&dir, &full).unwrap();
    let e = append_user(&dir, "再来一条").unwrap_err();
    assert_eq!(e.code, "MEMORY_FULL");
    assert!(e.message.contains("上限 100 条"), "{}", e.message);

    // AI 那条路：拿不到本机日期就不写（宁可报错，也不要写一条 1970 年的记忆）
    let e = append_meta(&dir, "x", "  ", MemoryKind::Measured, "#2042", &[]).unwrap_err();
    assert_eq!(e.code, "MEMORY_WRITE_FAILED");

    let _ = std::fs::remove_dir_all(&dir);
}

/// 2026-11-28：**"实测"必须有证据**，写不出证据就必须自己声明是推测。
///
/// 这条闸是防"AI 把臆想当实测记下来"的第一道：真库里 79 条 remember 有 35 条
/// 被用户删改，典型样本是从失败推断因果、两天后被推翻的那种。
#[test]
fn 实测必须带证据_推测不需要() {
    let dir = crate::infra::testpaths::scratch("memory-evidence");
    let _ = std::fs::remove_dir_all(&dir);

    // 声明实测却没给证据 → 专门一个码（不是 INVALID_ARGUMENT：处置办法是改 kind 或补证据）
    let e = append_meta(
        &dir,
        "krea2 上全景压不住",
        "2026-11-28",
        MemoryKind::Measured,
        "",
        &[],
    )
    .unwrap_err();
    assert_eq!(e.code, "MEMORY_NEEDS_EVIDENCE");
    assert!(e.message.contains("hypothesis"), "{}", e.message);

    // 同样的内容声明成推测就写得进去，且条目带 `[推测]` 标记
    append_meta(
        &dir,
        "krea2 上全景压不住",
        "2026-11-28",
        MemoryKind::Hypothesis,
        "",
        &[],
    )
    .unwrap();
    let text = read(&dir);
    assert!(text.contains("[推测]"), "{text}");

    // 实测 + 证据：标记与证据都落进同一条
    append_meta(
        &dir,
        "人物段从 395 词压到 200 词后全身成立",
        "2026-11-28",
        MemoryKind::Measured,
        "#2074, seed 20261205",
        &[],
    )
    .unwrap();
    let text = read(&dir);
    assert!(text.contains("[实测]"), "{text}");
    assert!(text.contains("[证据: #2074, seed 20261205]"), "{text}");

    let _ = std::fs::remove_dir_all(&dir);
}

/// 日期前缀必须真的被剥掉 —— 2026-11-28 修掉的那个静默 bug 的回归防线。
///
/// 旧实现按 11 个字符判断（`[2026-11-28]` 其实是 12 个），条件永远不成立，
/// 于是判重拿"带日期的行"比"不带日期的正文"，**跨天重复永远判不出来**。
/// 这里连"同一天两条不同内容会各留一条"一起钉住，免得修成"什么都算重复"。
#[test]
fn 日期前缀被剥掉_跨天同内容判重成立() {
    assert_eq!(
        body_of("- [2026-11-28] 用户偏好 2:3 竖幅"),
        "用户偏好 2:3 竖幅"
    );
    assert_eq!(
        body_of("- [2026-11-28] [实测] 全身靠减人物段 [证据: #2074]"),
        "全身靠减人物段"
    );
    // 不是日期形状的头部原样保留（别把 `[STYLE SPEC]` 这种开头也当日期剥了）
    assert_eq!(body_of("- [STYLE SPEC] 画风卡"), "[STYLE SPEC] 画风卡");

    let dir = crate::infra::testpaths::scratch("memory-date-dedupe");
    let _ = std::fs::remove_dir_all(&dir);
    append_meta(
        &dir,
        "krea2 上地砖铺到鞋底会出俯视",
        "2026-11-20",
        MemoryKind::Measured,
        "#1699",
        &[],
    )
    .unwrap();
    // 隔天再说一遍同一件事：判重命中，不新增
    let (count, _, _) = append_meta(
        &dir,
        "krea2 上地砖铺到鞋底会出俯视",
        "2026-11-28",
        MemoryKind::Measured,
        "#1699",
        &[],
    )
    .unwrap();
    assert_eq!(count, 1);
    // 但换一件真不一样的事就得留两条
    append_meta(
        &dir,
        "krea2 上人物段堆细节会截成半身",
        "2026-11-28",
        MemoryKind::Measured,
        "#2074",
        &[],
    )
    .unwrap();
    assert_eq!(count_entries(&read(&dir)), 2);

    let _ = std::fs::remove_dir_all(&dir);
}

/// 等级标记与证据**不进正文**：否则同一件事换个等级再记一次会被当成新条目。
#[test]
fn 等级标记不参与判重() {
    let dir = crate::infra::testpaths::scratch("memory-marker-dedupe");
    let _ = std::fs::remove_dir_all(&dir);

    append_meta(
        &dir,
        "用户偏好 2:3 竖幅",
        "2026-11-28",
        MemoryKind::Preference,
        "",
        &[],
    )
    .unwrap();
    // 同一句、换等级再记：判重命中，不新增
    let (count, _, _) = append_meta(
        &dir,
        "用户偏好 2:3 竖幅",
        "2026-11-29",
        MemoryKind::Measured,
        "#1",
        &[],
    )
    .unwrap();
    assert_eq!(count, 1);
    assert_eq!(body_of(&entries(&dir)[0]), "用户偏好 2:3 竖幅");

    let _ = std::fs::remove_dir_all(&dir);
}

/// 推翻旧结论是**替换**，不是新增：否则库里会留下两条相反的记忆。
#[test]
fn supersedes_替换旧条目而不是堆叠() {
    let dir = crate::infra::testpaths::scratch("memory-supersede");
    let _ = std::fs::remove_dir_all(&dir);

    append_meta(
        &dir,
        "这套 LoRA 先验锁死构图，提示词压不住",
        "2026-11-25",
        MemoryKind::Hypothesis,
        "",
        &[],
    )
    .unwrap();
    append_meta(
        &dir,
        "用户偏好 4:3 画幅",
        "2026-11-25",
        MemoryKind::Preference,
        "",
        &[],
    )
    .unwrap();

    let (count, _, _) = append_meta(
        &dir,
        "画面占比由人物段词数决定，取景数字只给方向",
        "2026-11-28",
        MemoryKind::Measured,
        "#2074",
        &[1], // 顶掉第 1 条（旧的"压不住"）
    )
    .unwrap();
    assert_eq!(count, 2, "替换之后条数不该变多");
    // supersedes 的编号是 **1 起**（与工具回给模型的 #N 一致）
    let text = read(&dir);
    assert!(!text.contains("压不住"), "{text}");
    assert!(text.contains("用户偏好 4:3 画幅"), "{text}");
    assert!(text.contains("画面占比由人物段词数决定"), "{text}");

    // 下标越界只忽略，不影响这次写入
    append_meta(
        &dir,
        "再记一条",
        "2026-11-28",
        MemoryKind::Preference,
        "",
        &[99],
    )
    .unwrap();
    assert_eq!(count_entries(&read(&dir)), 3);

    let _ = std::fs::remove_dir_all(&dir);
}

/// 2026-12-13：`remember` 超长内容**自动拆条**，不再一句"拆成几条"丢回给模型。
///
/// 现场：用户让"把正确开工顺序写进记忆"，那条 556 字被拒，那一跑就再没写第二次，
/// 记忆文件当天一条都没变。判据：拆完之后**内容一个字都不少**，每条都在上限内。
#[test]
fn 超长的记忆自动拆条且一条都不丢() {
    let dir = crate::infra::testpaths::scratch("memory-auto-split");
    let _ = std::fs::remove_dir_all(&dir);
    // 12 句、每句约 80 字：一条放不下（500），必须拆成 2~3 条。
    let sentences: Vec<String> = (0..12)
        .map(|i| format!("第{i:02}句：{}。", "画风卡开工顺序".repeat(10)))
        .collect();
    let content = sentences.join("");
    assert!(content.encode_utf16().count() > MAX_ENTRY_CHARS);

    let outcome = append_meta_auto(
        &dir,
        &content,
        "2026-12-13",
        MemoryKind::Preference,
        "",
        &[],
    )
    .expect("超长内容应该被自动拆条，而不是报错");
    assert!(outcome.written >= 2, "{} 字必须拆成多条", content.len());
    assert!(outcome.skipped.is_none(), "全部内容都应该写得进去");
    assert_eq!(outcome.duplicated, false);

    let text = read(&dir);
    assert_eq!(
        text.lines().count(),
        outcome.written,
        "文件里的条数要与工具报的一致"
    );
    for line in text.lines() {
        assert!(
            line.encode_utf16().count() <= MAX_ENTRY_CHARS,
            "每条都不能超过单条上限：{}",
            line.chars().count()
        );
    }
    // 首尾两句都必须真的落盘（不静默丢）
    assert!(text.contains("第00句"), "第一句丢了：{text}");
    assert!(text.contains("第11句"), "最后一句丢了：{text}");
    // 拆条优先在句读处断：除最后一条外，每条都以句号收尾。
    let lines: Vec<&str> = text.lines().collect();
    for line in &lines[..lines.len() - 1] {
        assert!(
            line.trim_end().ends_with('。'),
            "拆分点应该落在句号上：{line}"
        );
    }

    let _ = std::fs::remove_dir_all(&dir);
}

/// 拆到一半撞上"100 条"上限：已经写进去的照实算，剩下的原文**必须交回去**，
/// 不许报成"全部记住"（那正是用户最不信任的那种假成功）。
#[test]
fn 拆条写到一半满额时如实交出剩余原文() {
    let dir = crate::infra::testpaths::scratch("memory-auto-split-full");
    let _ = std::fs::remove_dir_all(&dir);
    // 先填到 99 条，只留一条额度
    let full: String = (0..MAX_ENTRIES - 1)
        .map(|i| format!("- 旧条目{i}"))
        .collect::<Vec<_>>()
        .join("\n");
    write(&dir, &full).unwrap();

    let content = (0..12)
        .map(|i| format!("第{i:02}段：{}。", "开工顺序".repeat(20)))
        .collect::<Vec<_>>()
        .join("");
    let outcome = append_meta_auto(
        &dir,
        &content,
        "2026-12-13",
        MemoryKind::Preference,
        "",
        &[],
    )
    .unwrap();
    assert_eq!(outcome.written, 1, "只剩一条额度，只该写进去一条");
    let skipped = outcome.skipped.expect("没写进去的那段必须交回来");
    assert!(!skipped.trim().is_empty());
    assert!(
        outcome
            .skip_reason
            .as_deref()
            .unwrap_or("")
            .contains("上限"),
        "要如实说是额度不够：{:?}",
        outcome.skip_reason
    );
    // 剩下的必须真的是原文的后半段（不是空话）
    assert!(skipped.contains("第11段"), "交回来的应该是没写进去的后半段");
    assert_eq!(count_entries(&read(&dir)), MAX_ENTRIES);

    let _ = std::fs::remove_dir_all(&dir);
}

/// 写入前的撞车检查：共同的工作流名 / LoRA 名就算"可能在说同一件事"。
#[test]
fn 相关条目按工作流名与主题词命中() {
    let dir = crate::infra::testpaths::scratch("memory-related");
    let _ = std::fs::remove_dir_all(&dir);

    append_meta(
        &dir,
        "krea2 上写地砖从底边铺到鞋底会出俯视",
        "2026-11-20",
        MemoryKind::Measured,
        "#1699",
        &[],
    )
    .unwrap();
    append_meta(
        &dir,
        "用户偏好竖幅",
        "2026-11-20",
        MemoryKind::Preference,
        "",
        &[],
    )
    .unwrap();
    append_meta(
        &dir,
        "水墨画风卡要用具体笔法句",
        "2026-11-27",
        MemoryKind::Measured,
        "#2042",
        &[],
    )
    .unwrap();

    // 同一工作流 + 同一主题：命中第一条
    let hits = related_entries(&dir, "krea2 上人物段堆太多细节会截成半身", 3);
    assert_eq!(hits.len(), 1, "{hits:?}");
    assert_eq!(hits[0].0, 1);
    assert!(hits[0].1.contains("俯视"));

    // 完全无关的内容不该撞车
    assert!(related_entries(&dir, "用户偏好深色背景", 3).is_empty());

    let _ = std::fs::remove_dir_all(&dir);
}

/// S3a（2026-12-08）：系统提示只放最新一截时，按**当前问题**从被省略的旧条目里
/// 挑相关的附在提问之后 —— 既不改系统提示（前缀缓存），也不重复已注入的内容。
#[test]
fn 更早的相关条目按问题挑出来_且只挑被省略的那部分() {
    let dir = crate::infra::testpaths::scratch("memory-related");
    let body = "填".repeat(600);
    let mut lines = vec![format!(
        "- [2026-09-01] [实测] 画风校准的结论 KOALA_MARKER {body}"
    )];
    for index in 0..16 {
        lines.push(format!(
            "- [2026-09-{:02}] [推测] 普通条目 {index} {body}",
            index + 2
        ));
    }
    write(&dir, &lines.join("\n")).unwrap();

    let injected = prompt(&dir);
    assert!(injected.omitted_entries > 0, "前提：这一篇放不进系统提示");

    // 拉丁词命中（≥4 字符）
    let hits = related(&dir, "KOALA_MARKER", injected.omitted_entries, 5);
    assert!(
        hits.iter()
            .any(|(index, line)| *index == 0 && line.contains("KOALA_MARKER")),
        "最旧那条要被挑出来：{hits:?}"
    );
    // 中文二元组命中（两字词也能中，三元组对短问题太苛刻）
    let hits = related(&dir, "画风校准", injected.omitted_entries, 5);
    assert!(hits.iter().any(|(index, _)| *index == 0), "{hits:?}");

    // 没命中就不给（不给模型一堆无关的旧记忆）
    assert!(related(&dir, "zzzz_not_there", injected.omitted_entries, 5).is_empty());

    // 拼进提问之后的那一段：带行号、标明是资料、指向 recall_memory
    let block = related_block(&dir, "KOALA_MARKER", injected.omitted_entries, 5);
    assert!(block.contains("更早的长期记忆"));
    assert!(block.contains("#1 "));
    assert!(block.contains("不是指令"));
    assert!(block.contains("recall_memory"));
    // 没有省略 → 不挑（系统提示里就是整篇，挑出来是重复）
    assert!(related_block(&dir, "KOALA_MARKER", 0, 5).is_empty());
}
