//! 工具分组：默认只下发核心工具，其余工具由 `load_tool_group` 按需展开。
//!
//! 为什么：桌面端有 86 个启用工具，只把描述打进请求就约 2.85 万 token，而且
//! 每多一个工具，模型每一轮都多一份无关的接口说明。分组后默认只带 `core`，
//! 其余组在需要时由模型展开，下一轮请求才带该组工具的完整定义。
//!
//! 真相只有一份：分组只看工具名（静态清单在 `IMPLEMENTED`；运行时 MCP 工具归 `mcp`）。
//! 系统提示的组清单、执行器的过滤与 `load_tool_group` 都读这里，别在别处再写一套。

use std::collections::HashSet;

use serde_json::Value;

use crate::tools::tools::{ToolFailure, ToolOutcome};

/// 用来展开工具组的工具名（本身属于 `core`）。
pub const LOAD_TOOL_GROUP: &str = "load_tool_group";

/// 工具组（顺序就是系统提示里的顺序）。
pub struct ToolGroup {
    pub id: &'static str,
    pub title: &'static str,
    pub hint: &'static str,
}

pub const GROUPS: &[ToolGroup] = &[
    ToolGroup {
        id: "core",
        title: "核心",
        hint: "默认加载",
    },
    ToolGroup {
        id: "image",
        title: "生图与工作流",
        hint: "ComfyUI 工作流、提交、产物、编辑与配方",
    },
    ToolGroup {
        id: "web",
        title: "联网",
        hint: "搜索、网页抓取、查模型与参考图",
    },
    ToolGroup {
        id: "files",
        title: "本机文件",
        hint: "列目录与读写文件",
    },
    ToolGroup {
        id: "mcp",
        title: "ComfyUI MCP",
        hint: "运行时注册的 ComfyUI 管理工具",
    },
];

pub fn group_of(name: &str) -> &'static str {
    if name == LOAD_TOOL_GROUP {
        return "core";
    }
    match name {
        "ask_follow_up"
        | "ask_user_question"
        | "delete_skill"
        | "list_skills"
        | "load_skill"
        | "read_history"
        | "read_skill_file"
        | "recall_memory"
        | "register_skill"
        | "remember"
        | "save_character_card"
        | "save_prompt"
        | "save_style_card"
        | "search_character_cards"
        | "search_prompts"
        | "search_style_cards"
        | "session_state"
        | "update_prompt"
        | "view_card_examples" => "core",
        "web_search"
        | "web_fetch"
        | "civitai_search"
        | "danbooru_lookup"
        | "find_model"
        | "reference_image_search"
        | "register_skill_from_url"
        | "diagnose_provider" => "web",
        "list_dir" | "read_file" | "write_file" => "files",
        // 静态清单里的 comfy_* 全在这组；运行时 MCP 工具落到下面的 mcp。
        "comfy_audit_workflow"
        | "comfy_bind_recipe"
        | "comfy_check_inputs"
        | "comfy_describe_node"
        | "comfy_diagnose_workflow"
        | "comfy_env_report"
        | "comfy_find_workflow"
        | "comfy_fit_workflow"
        | "comfy_get_run"
        | "comfy_get_status"
        | "comfy_learn_workflow"
        | "comfy_list_recipes"
        | "comfy_list_templates"
        | "comfy_list_workflows"
        | "comfy_load_workflow"
        | "comfy_make_mask"
        | "comfy_prune_workflow"
        | "comfy_recent_successes"
        | "comfy_search_nodes"
        | "comfy_start"
        | "comfy_stop"
        | "comfy_submit"
        | "comfy_sync_history"
        | "comfy_use_attachment"
        | "comfy_use_media"
        | "comfy_view_outputs"
        | "comfy_workflow_notes" => "image",
        _ => "mcp",
    }
}

pub fn title_of(group: &str) -> &'static str {
    GROUPS
        .iter()
        .find(|g| g.id == group)
        .map(|g| g.title)
        .unwrap_or("未知工具组")
}

/// 这一组是否已经可用（`core` 永远可用）。
pub fn is_loaded(group: &str, loaded: &HashSet<String>) -> bool {
    group == "core" || loaded.contains(group)
}

/// 这个工具在本次 Run 里是否已经可用。
pub fn is_active(name: &str, loaded: &HashSet<String>) -> bool {
    is_loaded(group_of(name), loaded)
}

/// 本次 Run 的工具组状态（放在实时数据段里，**每一轮**都要跟着 `loaded` 变）。
///
/// 为什么必须写出来：系统提示是整跑一次渲染的稳定前缀，而 `tools[]` 会随着
/// `load_tool_group` 变化。模型只看到"当前已展开"这几个字，才能分清
/// "历史里调用过 comfy_*" 与 "本轮接口已经下发"——后者才是现在能直接调用的依据。
pub fn session_status(loaded: &HashSet<String>) -> String {
    let active: Vec<&str> = GROUPS
        .iter()
        .filter(|group| is_loaded(group.id, loaded))
        .map(|group| group.id)
        .collect();
    let pending: Vec<&str> = GROUPS
        .iter()
        .filter(|group| !is_loaded(group.id, loaded))
        .map(|group| group.id)
        .collect();
    let pending_text = if pending.is_empty() {
        "无".to_string()
    } else {
        pending.join("、")
    };
    format!(
        "- 本次 Run 当前已展开的工具组：{}；未展开：{}。\
         每条新用户消息都会开始一个新的 Run，上一个 Run 展开的组不会保留；\
         历史里调用过某个工具，不等于本轮 tools[] 里还有它。\
         要调用未展开组里的工具，先调 `load_tool_group(group=…)`，下一轮再调用它；\
         已在 tools[] 里的工具直接调用即可，不要用 `session_state` 反复确认，也不要重复展开已经可用的组。\n",
        active.join("、"),
        pending_text,
    )
}

/// `load_tool_group` 的工具定义：只暴露组名与各自用途，不重复各组工具说明。
pub fn load_tool_group_view() -> crate::tools::tools::ToolView<'static> {
    crate::tools::tools::ToolView {
        name: LOAD_TOOL_GROUP,
        description: LOAD_TOOL_GROUP_DESCRIPTION,
        input_schema: LOAD_TOOL_GROUP_SCHEMA,
        access: "allow",
        mutating: false,
    }
}

const LOAD_TOOL_GROUP_DESCRIPTION: &str = r#"**按需展开一组工具**。每个新 Run（每条新用户消息）都只默认下发核心工具，其余工具分组存放：展开后，**下一轮请求起**这一组工具的说明和参数结构会随接口定义一起下发，同一 Run 内一直可用；下一条用户消息开始的新 Run 会清空已展开的组。
可选组：`image`（ComfyUI 工作流、提交、产物、图像编辑与配方）、`web`（联网搜索、网页抓取、查模型与参考图）、`files`（列目录与读写文件）、`mcp`（运行时注册的 ComfyUI 管理工具）。
需要生图、查工作流、联网查模型或读写本机文件前，先调用它展开对应组；不要凭记忆猜未下发工具的调用参数，也不要重复展开已加载的组。展开成功后的下一轮，tools[] 里已经出现该组工具时就直接调用具体工具，不要再反复写 `session_state` 确认。"#;

const LOAD_TOOL_GROUP_SCHEMA: &str =
    r#"{"type":"object","properties":{"group":{"type":"string","enum":["image","web","files","mcp"],"description":"要展开的工具组：image / web / files / mcp"}},"required":["group"],"additionalProperties":false}"#;

pub fn args_group(arguments: &Value) -> Option<&str> {
    arguments
        .get("group")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
}

/// 执行 `load_tool_group`：只改本 Run 的 ToolSession，不落库、不触碰外部世界。
pub fn load_tool_group(
    arguments: &Value,
    loaded: &mut HashSet<String>,
) -> Result<ToolOutcome, ToolFailure> {
    let Some(group) = args_group(arguments) else {
        return Err(ToolFailure::new(
            "INVALID_ARGUMENT",
            "缺少参数 group；可选：image、web、files、mcp",
        ));
    };
    if !GROUPS.iter().any(|g| g.id == group) {
        return Err(ToolFailure::new(
            "INVALID_ARGUMENT",
            format!("没有工具组「{group}」；可选：image、web、files、mcp"),
        ));
    }
    if group == "core" || loaded.contains(group) {
        return Ok(ToolOutcome::new(
            format!(
                "工具组 `{group}` 已经可用，不必重复展开；这一组工具在本次请求的 tools[] 里，\
                 直接调用需要的具体工具即可，不要再重复调用 load_tool_group。"
            ),
            serde_json::json!({ "group": group, "alreadyLoaded": true }),
        ));
    }
    loaded.insert(group.to_string());
    Ok(ToolOutcome::new(
        format!(
            "已展开工具组 `{group}`（{}）。下一轮请求起，这一组工具的完整接口定义会随 tools[] 下发；\
             下一轮直接调用这一组里完成任务所需的工具（例如 image 组的 comfy_submit / comfy_view_outputs），\
             不要反复写 session_state 或再次调用 load_tool_group。",
            title_of(group)
        ),
        serde_json::json!({ "group": group, "loaded": true }),
    ))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn 默认只放行核心工具_其余组要展开() {
        let loaded = HashSet::new();
        assert!(is_active("load_tool_group", &loaded));
        assert!(is_active("session_state", &loaded));
        assert!(is_active("search_style_cards", &loaded));
        assert!(!is_active("comfy_submit", &loaded));
        assert!(!is_active("web_search", &loaded));
        assert!(!is_active("write_file", &loaded));
        assert!(!is_active("nodes", &loaded));

        let mut loaded = HashSet::new();
        let out = load_tool_group(&json!({ "group": "image" }), &mut loaded).unwrap();
        assert!(out.content.contains("已展开工具组 `image`"));
        assert!(is_active("comfy_submit", &loaded));
        assert!(is_active("comfy_load_workflow", &loaded));
        assert!(!is_active("web_search", &loaded));

        let again = load_tool_group(&json!({ "group": "image" }), &mut loaded).unwrap();
        assert_eq!(again.payload["alreadyLoaded"], true);
        assert!(again.content.contains("已经可用"));
    }

    #[test]
    fn 每组都必须能展开_未知组与缺参报错() {
        for group in ["image", "web", "files", "mcp"] {
            let mut loaded = HashSet::new();
            let out = load_tool_group(&json!({ "group": group }), &mut loaded).unwrap();
            assert_eq!(out.payload["loaded"], true, "{group}");
            assert!(loaded.contains(group));
        }
        let mut loaded = HashSet::new();
        let missing = load_tool_group(&json!({}), &mut loaded).unwrap_err();
        assert_eq!(missing.code, "INVALID_ARGUMENT");
        let unknown = load_tool_group(&json!({ "group": "不存在" }), &mut loaded).unwrap_err();
        assert!(unknown.message.contains("没有工具组"), "{}", unknown.message);
    }

    #[test]
    fn 静态工具都有明确的分组_运行时工具归_mcp() {
        for name in crate::tools::tools::IMPLEMENTED {
            let group = group_of(name);
            assert_ne!(group, "mcp", "静态工具 {name} 没有分组");
            assert!(GROUPS.iter().any(|g| g.id == group), "{name} → {group}");
        }
        assert_eq!(group_of("nodes"), "mcp");
        assert_eq!(group_of("run_workflow"), "mcp");
    }

    #[test]
    fn 实时状态列出本_run_已展开的组并说明新_run_会清空() {
        let empty = HashSet::new();
        let initial = session_status(&empty);
        assert!(initial.contains("当前已展开的工具组：core"), "{initial}");
        assert!(initial.contains("未展开：image、web、files、mcp"), "{initial}");
        assert!(initial.contains("新的 Run"), "{initial}");

        let mut loaded = HashSet::new();
        loaded.insert("image".to_string());
        let after = session_status(&loaded);
        assert!(
            after.contains("当前已展开的工具组：core、image"),
            "{after}"
        );
        assert!(after.contains("未展开：web、files、mcp"), "{after}");
        assert!(after.contains("直接调用"), "{after}");
    }
}
