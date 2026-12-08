//! `ai_settings` 的单元测试（主体代码在 [`ai_settings`](super) —— 与主体分离）。
//!
//! `use super::*;` 照旧：子模块能看见父模块的私有项，所以用例一行都不用改。

use super::*;

#[test]
fn 类别与权限档的线上字与_kotlin_一致() {
    // 界面按这些字选图标 / 画下拉框，拼错就是"一个都不认识"
    assert_eq!(category_of("ask_user_question"), "ask");
    assert_eq!(category_of("list_skills"), "skill");
    assert_eq!(category_of("load_skill"), "skill");
    assert_eq!(category_of("remember"), "memory");
    // 读侧（2026-11-14）：与 remember 同一组，落到 `comfy` 兜底会让它白吃 ComfyUI 额度
    assert_eq!(category_of("recall_memory"), "memory");
    // 会话状态（S2，2026-12-08）：同样不能落到 comfy 兜底，否则每次写状态都吃
    // "不许把 ComfyUI 当轮询器"的 9 次额度。
    assert_eq!(category_of("session_state"), "memory");
    assert!(!is_comfy_query("session_state"));
    assert_eq!(category_of("civitai_search"), "web");
    // ⚠ `danbooru_lookup` 与 `find_model` 都是 **WEB 档**（Kotlin `ToolRegistry` 那两条
    // 写的就是）—— 改一位，"联网预算"与界面分组会同时走偏，而两者都不会有用例变红：
    // 预算是执行器按**类别**判的（`MAX_WEB_QUERIES_PER_RUN`），分组是界面按它画的。
    assert_eq!(category_of("danbooru_lookup"), "web");
    // 参考图搜索（2026-11-04）：它出网，必须吃同一份联网额度，否则"搜图"会绕开预算。
    assert_eq!(category_of("reference_image_search"), "web");
    assert_eq!(category_of("find_model"), "web");
    assert_eq!(category_of("web_search"), "web");
    assert_eq!(category_of("web_fetch"), "web");
    assert_eq!(category_of("search_prompts"), "library");
    assert_eq!(category_of("save_character_card"), "library");
    assert_eq!(category_of("search_style_cards"), "library");
    assert_eq!(category_of("save_style_card"), "library");
    // 看某张卡的示例图（2026-11-13）：读本机库，不是 ComfyUI；落到 comfy 会白吃查询额度。
    assert_eq!(category_of("view_card_examples"), "library");
    assert!(!is_comfy_query("view_card_examples"));
    assert_eq!(category_of("comfy_submit"), "comfy");
    // 看画廊产物（2026-10-29）：读的是本机库，**不是** ComfyUI —— 落到 comfy 会白吃
    // "不许把 ComfyUI 当轮询器"那 9 次额度（改了这里不会有别的用例变红）。
    assert_eq!(category_of("comfy_view_outputs"), "library");
    assert!(!is_comfy_query("comfy_view_outputs"));
    // 训练引擎的工具必须是**独立类别**：落到 comfy 会让它吃 ComfyUI 的查询额度。
    assert_eq!(category_of("anima_studio_projects"), "train");
    assert_eq!(category_of("anima_studio_train"), "train");
    assert!(!is_comfy_query("anima_studio_projects"));
    assert!(is_comfy_query("comfy_find_workflow"));
    assert_eq!(
        access_wire(crate::tools::policy::ToolAccess::Allow),
        "allow"
    );
    assert_eq!(access_wire(crate::tools::policy::ToolAccess::Ask), "ask");
    assert_eq!(access_wire(crate::tools::policy::ToolAccess::Deny), "deny");
}

#[test]
fn policy_dto_的键集合就是_kotlin_那十一个加自动提交次数与审批等待() {
    let policy = ToolPolicy::new(PathBuf::from(r"D:\proj"), ToolPolicyConfig::default());
    let json = policy_dto(&policy, &[]);
    let mut keys: Vec<&str> = json
        .as_object()
        .unwrap()
        .keys()
        .map(String::as_str)
        .collect();
    keys.sort_unstable();
    assert_eq!(
        keys,
        vec![
            "approvalTimeoutSeconds",
            "autoReadRoots",
            "defaultWriteRoot",
            "maxAutoSubmitsPerRun",
            "maxCallsPerRun",
            "maxComfyQueriesPerRun",
            "maxReadBytes",
            "maxToolSteps",
            "maxWriteBytes",
            "overrides",
            "permissionMode",
            "readRoots",
            "writeRoots",
        ]
    );
    assert_eq!(json["approvalTimeoutSeconds"], 300);
    // GET 返回的是**展开后的绝对路径**（不是最初填写的 "comfyui" 那几个字）
    assert_eq!(json["writeRoots"][0], r"D:\proj\comfyui");
    assert_eq!(json["defaultWriteRoot"], r"D:\proj\comfyui");
    assert_eq!(json["permissionMode"], "ask");
    assert!(json["overrides"].as_object().unwrap().is_empty());
}
