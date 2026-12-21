//! `tool_collapse` 的单元测试。

use super::*;

/// 阈值以下一个字节都不动；阈值以上才收，而且收完一定比原来短。
#[test]
fn 只收超过阈值的那一段() {
    let small = "小".repeat(CHARS);
    assert!(!should_collapse("read_file", &small));
    assert_eq!(collapsed_chars("read_file", &small), CHARS);
    assert_eq!(
        collapsed("read_file", &small),
        small,
        "没超过阈值就原样返回（别把正常结果换成说明）"
    );

    let big = "大".repeat(CHARS + 1);
    assert!(should_collapse("read_file", &big));
    let out = collapsed("read_file", &big);
    assert!(out.starts_with("[工具结果已收回"));
    assert!(out.contains("`read_file`"), "要点名是哪个工具");
    assert!(
        out.chars().count() < CHARS,
        "收完必须明显比原来短（否则等于没省）"
    );
    assert!(
        out.contains(&"大".repeat(HEAD)),
        "开头要保留够模型接着用的那一段"
    );
    assert!(
        collapsed_chars("read_file", &big) >= out.chars().count(),
        "估算不许小于实际（小于就会超预算）"
    );
}

/// 豁免名单里的工具太长也不收：那是用户的话与这一跑的状态。
#[test]
fn 问答与会话状态永不降级() {
    let long = "答".repeat(CHARS * 3);
    for name in EXEMPT {
        assert!(!should_collapse(name, &long));
        assert_eq!(collapsed(name, &long), long);
        assert_eq!(collapsed_chars(name, &long), long.chars().count());
    }
    // 名字为空（老数据里认不出是谁）也要能收，只是**不替它担保可以重跑**。
    assert!(should_collapse("", &long));
    let unnamed = collapsed("", &long);
    assert!(unnamed.contains("只有确认它是只读查询才能重新调用"));
    assert!(!unnamed.contains("重新调用它"));
}

/// `load_skill` 正文是会话级 sticky：超过阈值也不收（2026-12-21）。
///
/// 原来它会被收成 800 字头，下一个 Run 的模型只能再 `load_skill` 一次换回全文；
/// 真库里同会话同 skill 重复加载 110 次 / 约 91.6 万 token。正文不再收回之后，
/// 历史里的那一份全文仍然可读，模型不需要重复加载。
#[test]
fn 已加载的_skill_正文永不降级() {
    let big = "规则".repeat(CHARS);
    assert!(!should_collapse("load_skill", &big));
    assert_eq!(collapsed("load_skill", &big), big);
    assert_eq!(collapsed_chars("load_skill", &big), big.chars().count());
}

/// **只读工具才许写"重新调用"**（2026-12-14 审计）。
///
/// 现场：`comfy_submit` 的结果真有超过 8000 字符的，旧文案一律写"需要细节就重新调用 `X`"
/// —— 模型照着做就是**再出一次图**。写工具与不认识的工具都只能给"别重跑"的说法。
#[test]
fn 只读工具才建议重新调用() {
    let big = "结果".repeat(CHARS);

    // 只读 + 幂等：可以点名重调
    let read = collapsed("read_file", &big);
    assert!(
        read.contains("重新调用 `read_file`"),
        "只读工具要告诉模型怎么取回：{read}"
    );
    assert!(
        read.contains("只读"),
        "要说明重调没有副作用（否则模型不敢取回）"
    );
    assert!(collapsed_chars("read_file", &big) >= read.chars().count());

    // 写数据：绝不许出现"重新调用"
    for name in ["comfy_submit", "write_file", "remember"] {
        let out = collapsed(name, &big);
        assert!(
            !out.contains(&format!("重新调用 `{name}`")),
            "{name} 是写操作，提示重调等于让模型重复执行：{out}"
        );
        assert!(
            out.contains("可能有副作用"),
            "{name} 要说明为什么不能重跑：{out}"
        );
        assert!(collapsed_chars(name, &big) >= out.chars().count());
    }

    // 不认识的（运行时才拉到的 MCP 工具）：也不许替它担保
    let unknown = collapsed("mcp__something", &big);
    assert!(
        unknown.contains("可能有副作用"),
        "不认识的工具按「可能有副作用」处理：{unknown}"
    );

    assert!(!retry_is_safe("comfy_submit"));
    assert!(!retry_is_safe("mcp__something"));
    assert!(!retry_is_safe(""));

    // `comfy_load_workflow` 标着 `mutating = false`（它不改用户的文件），但每调一次都会
    // 往库里插一条 prompt —— 不能进重调名单，否则模型为了看 20KB 的节点图重复建条目。
    assert!(!retry_is_safe("comfy_load_workflow"));
    assert!(collapsed("comfy_load_workflow", &big).contains("可能有副作用"));
}

/// 重调名单**只许放真的只读工具**：静态清单里标了写数据的、或已经不存在的名字，
/// 一旦混进来，收起的提示就会在真实跑里变成"重复出图 / 重复写文件"。
#[test]
fn 重调名单里只有真的只读工具() {
    for name in RETRY_SAFE {
        assert!(
            crate::tools::tools::is_known(name),
            "重调名单里的 `{name}` 不在工具清单里（改名之后忘了同步？）"
        );
        assert!(
            !crate::tools::tools::is_mutating(name),
            "重调名单里的 `{name}` 标了会写数据 —— 不许提示模型重复调用"
        );
    }
}

/// 纯函数：同一份输入永远同一份输出（这条是前缀缓存的地基）。
#[test]
fn 同一份输入永远同一份输出() {
    let big = "规则".repeat(CHARS);
    assert_eq!(collapsed("read_file", &big), collapsed("read_file", &big));
}
