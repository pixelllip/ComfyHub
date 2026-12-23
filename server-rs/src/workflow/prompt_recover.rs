//! 从一份**已有**的工作流里把提示词正文找回来（补录用）。
//!
//! # 它解决什么
//!
//! 画廊里有些产物没有关联提示词：上传时没带提示词、捕获时解析器没认出复杂工作流、
//! 或者老数据本来就没记。文件本身（PNG 内嵌的 `prompt` / `workflow`）与
//! `media_assets.workflow_json` 里往往还留着当时那张图，所以"补录"就是把图再读一遍。
//!
//! # 两条路，判据不同
//!
//! * **API 节点图**：节点输入里直接带着连线与字面量。这里顺着采样器的
//!   `positive` / `conditioning` 往上走，遇到开关节点按它**这次的值**选分支
//!   （`on_true` / `on_false`），最后取编码器的文本或运行时输出（`PreviewAny` 一类）。
//! * **界面格式工作流**：`widgets_values` 只有位置、没有类型，而且开关是"控件值 + 两条都接
//!   的线"。这里复用 [`crate::workflow::workflow_blueprint::build`] 建好的节点-连线模型，
//!   从采样器（没有就从事个出口节点）逆着连线走，同样按开关值只走被选中的那一支。
//!
//! 找不到就回 `None`：**绝不拿别的文本顶替**（那可能是备注、负向或扩写指令）。

use std::collections::{HashMap, HashSet, VecDeque};

use serde_json::{Map, Value};

use crate::workflow::workflow_blueprint::{self, Blueprint, Node};

/// 找回来的提示词。
#[derive(Debug, Clone, PartialEq)]
pub struct Recovered {
    pub positive: String,
    pub negative: Option<String>,
    /// 正文来自哪个节点（id）。界面可以用它高亮，排查时也知道是谁。
    pub node: Option<String>,
    /// `api-switch` / `api-parse` / `ui-upstream` / `ui-scan`。
    pub via: &'static str,
}

/// 主入口：工作流原文（API 图或界面格式）→ 提示词。
///
/// `outputs` 只有 API 图用得上：它是 `/history` 里这一跑的 `outputs`，
/// 运行时才生成的文本（`PreviewAny` / `ShowText`）只出现在那里。
pub fn recover(raw: &Value, outputs: Option<&Map<String, Value>>) -> Option<Recovered> {
    let object = raw.as_object()?;
    if crate::workflow::workflow_convert::is_node_graph(object) {
        return recover_api(object, outputs);
    }
    if crate::workflow::workflow_convert::is_ui_workflow(object) {
        return recover_ui(object);
    }
    None
}

// ---------------------------------------------------------------------------
//  API 节点图
// ---------------------------------------------------------------------------

/// `["12", 0]` → `("12", 0)`；不是连线就 `None`。
fn link_of(value: &Value) -> Option<(&str, i64)> {
    let array = value.as_array()?;
    let id = array.first()?.as_str()?;
    let slot = array.get(1).and_then(Value::as_i64).unwrap_or(0);
    Some((id, slot))
}

fn api_inputs(node: &Map<String, Value>) -> Option<&Map<String, Value>> {
    node.get("inputs").and_then(Value::as_object)
}

fn api_class(node: &Map<String, Value>) -> String {
    node.get("class_type")
        .and_then(Value::as_str)
        .unwrap_or("")
        .to_ascii_lowercase()
}

/// 开关节点这次实际走哪一支。
///
/// 认的形状：输入里有 `on_true` / `on_false`（rgthree、ComfySwitchNode、
/// ImpactSwitch 一类）。决定值按 `switch` → `enabled` → `boolean` → `value` 的顺序找；
/// 它是**连线**时再去上游节点读字面量（很多工作流用一个 `PrimitiveBoolean` 驱动开关）。
fn api_active_branch(
    graph: &Map<String, Value>,
    inputs: &Map<String, Value>,
    depth: usize,
) -> Option<&'static str> {
    if !(inputs.contains_key("on_true") || inputs.contains_key("on_false")) {
        return None;
    }
    for key in ["switch", "enabled", "boolean", "value", "state", "select"] {
        let Some(value) = inputs.get(key) else {
            continue;
        };
        match switch_value(graph, value, depth) {
            Some(SwitchValue::True) => return Some("on_true"),
            Some(SwitchValue::False) => return Some("on_false"),
            None => {}
        }
    }
    None
}

enum SwitchValue {
    True,
    False,
}

/// 开关决定值的字面量；是连线就顺着连线找一层（最多 6 层，防环）。
fn switch_value(graph: &Map<String, Value>, value: &Value, depth: usize) -> Option<SwitchValue> {
    if depth > 6 {
        return None;
    }
    match value {
        Value::Bool(true) => Some(SwitchValue::True),
        Value::Bool(false) => Some(SwitchValue::False),
        Value::Number(number) => Some(if number.as_f64().unwrap_or(0.0) == 0.0 {
            SwitchValue::False
        } else {
            SwitchValue::True
        }),
        Value::String(text) => match text.trim().to_ascii_lowercase().as_str() {
            "true" | "1" | "on" | "yes" | "enabled" => Some(SwitchValue::True),
            "false" | "0" | "off" | "no" | "disabled" => Some(SwitchValue::False),
            _ => None,
        },
        Value::Array(_) => {
            let (id, _) = link_of(value)?;
            let node = graph.get(id)?.as_object()?;
            let inputs = api_inputs(node)?;
            for key in ["value", "boolean", "switch", "enabled", "state", "text"] {
                if let Some(inner) = inputs.get(key) {
                    if let Some(found) = switch_value(graph, inner, depth + 1) {
                        return Some(found);
                    }
                }
            }
            None
        }
        _ => None,
    }
}

/// 运行时输出的文本（`PreviewAny` / `ShowText` 一类）。
fn api_runtime_text(outputs: Option<&Map<String, Value>>, id: &str) -> Option<String> {
    let node = outputs?.get(id)?.as_object()?;
    match node.get("text")? {
        Value::Array(items) => {
            let joined = items
                .iter()
                .filter_map(Value::as_str)
                .map(str::trim)
                .filter(|text| !text.is_empty())
                .collect::<Vec<_>>()
                .join("\n");
            (!joined.is_empty()).then_some(joined)
        }
        Value::String(text) => {
            let trimmed = text.trim();
            (!trimmed.is_empty()).then(|| trimmed.to_string())
        }
        _ => None,
    }
}

fn is_api_sampler(node: &Map<String, Value>) -> bool {
    if api_class(node).contains("sampler") {
        return true;
    }
    let Some(inputs) = api_inputs(node) else {
        return false;
    };
    (inputs.contains_key("positive")
        && (inputs.contains_key("negative") || inputs.contains_key("latent_image")))
        || (inputs.contains_key("steps") && inputs.contains_key("cfg"))
}

/// 从一个节点往上游走，收集文本候选；开关只走被选中的那一支。
fn api_walk(
    graph: &Map<String, Value>,
    outputs: Option<&Map<String, Value>>,
    start: &str,
    base: i32,
    skip_negative: bool,
    out: &mut Vec<Candidate>,
) {
    let mut queue: VecDeque<(String, usize, i32)> = VecDeque::new();
    queue.push_back((start.to_string(), 0, base));
    let mut seen: HashSet<String> = HashSet::new();
    while let Some((id, depth, score)) = queue.pop_front() {
        if depth > 24 || !seen.insert(id.clone()) {
            continue;
        }
        let Some(node) = graph.get(&id).and_then(Value::as_object) else {
            continue;
        };
        if let Some(text) = api_runtime_text(outputs, &id) {
            out.push(Candidate {
                text,
                node: id.clone(),
                score: score + 6,
            });
        }
        let Some(inputs) = api_inputs(node) else {
            continue;
        };
        for (key, value) in inputs {
            let Value::String(text) = value else {
                continue;
            };
            let trimmed = text.trim();
            let widget_score = text_score(Some(key), trimmed);
            if widget_score > -100 {
                out.push(Candidate {
                    text: trimmed.to_string(),
                    node: id.clone(),
                    score: score + widget_score,
                });
            }
        }
        let active = api_active_branch(graph, inputs, 0);
        for (key, value) in inputs {
            let Some((from, _)) = link_of(value) else {
                continue;
            };
            let name = key.to_ascii_lowercase();
            if skip_negative && (name.contains("negative") || name == "neg") {
                continue;
            }
            if let Some(active) = active {
                if (key == "on_true" || key == "on_false") && key != active {
                    continue;
                }
            }
            if matches!(
                name.as_str(),
                "model"
                    | "clip"
                    | "vae"
                    | "latent_image"
                    | "samples"
                    | "image"
                    | "noise"
                    | "sigmas"
                    | "sampler"
            ) {
                continue;
            }
            let mut next = score;
            if name.contains("positive")
                || name == "conditioning"
                || name.starts_with("conditioning")
            {
                next += 3;
            }
            if name.contains("negative") {
                next -= 6;
            }
            queue.push_back((from.to_string(), depth + 1, next));
        }
    }
}

fn recover_api(
    graph: &Map<String, Value>,
    outputs: Option<&Map<String, Value>>,
) -> Option<Recovered> {
    let mut positive: Vec<Candidate> = Vec::new();
    let mut negative: Vec<Candidate> = Vec::new();
    for (id, node) in graph {
        let Some(node) = node.as_object() else {
            continue;
        };
        if !is_api_sampler(node) {
            continue;
        }
        let Some(inputs) = api_inputs(node) else {
            continue;
        };
        for (key, value) in inputs {
            let Some((from, _)) = link_of(value) else {
                continue;
            };
            let name = key.to_ascii_lowercase();
            if name.contains("negative") || name == "neg" {
                api_walk(graph, outputs, from, 0, false, &mut negative);
            } else if name.contains("positive")
                || name == "conditioning"
                || name.starts_with("conditioning")
                || name == "guider"
            {
                let base = if name.contains("positive") { 6 } else { 2 };
                api_walk(graph, outputs, from, base, true, &mut positive);
            }
        }
        // 采样器自己的文本输入（少数自定义采样器把正文直接放在自己身上）
        for (key, value) in inputs {
            let Value::String(text) = value else {
                continue;
            };
            let trimmed = text.trim();
            let widget_score = text_score(Some(key), trimmed);
            if widget_score > -100 {
                positive.push(Candidate {
                    text: trimmed.to_string(),
                    node: id.clone(),
                    score: widget_score,
                });
            }
        }
    }

    let positive = best(positive, 0);
    if let Some(candidate) = positive {
        return Some(Recovered {
            positive: candidate.text,
            negative: best(negative, 0).map(|item| item.text),
            node: Some(candidate.node),
            via: "api-switch",
        });
    }
    // 没有可跟的采样器：退回通用的图解析（它认得全局的文本节点）
    let parsed = crate::workflow::graph_parse::parse(Some(graph));
    if !parsed.positive.trim().is_empty() {
        return Some(Recovered {
            positive: parsed.positive.trim().to_string(),
            negative: parsed.negative.filter(|text| !text.trim().is_empty()),
            node: None,
            via: "api-parse",
        });
    }
    None
}

// ---------------------------------------------------------------------------
//  界面格式工作流
// ---------------------------------------------------------------------------

struct UiGraph<'a> {
    nodes: HashMap<&'a str, &'a Node>,
    /// 连线 id → 连线的起点节点
    by_link: HashMap<i64, &'a str>,
    /// 节点 id → 它的输入边（目标插口名 → 上游节点）
    incoming: HashMap<&'a str, Vec<(&'a str, &'a str)>>,
}

impl<'a> UiGraph<'a> {
    fn new(blueprint: &'a Blueprint) -> Self {
        let nodes: HashMap<&str, &Node> = blueprint
            .nodes
            .iter()
            .map(|node| (node.id.as_str(), node))
            .collect();
        let mut by_link = HashMap::new();
        for edge in &blueprint.edges {
            if let Some(id) = edge.id {
                by_link.insert(id, edge.from.0.as_str());
            }
        }
        let mut incoming: HashMap<&str, Vec<(&str, &str)>> = HashMap::new();
        for node in &blueprint.nodes {
            for port in &node.inputs {
                let Some(link) = port.link else { continue };
                let Some(from) = by_link.get(&link) else {
                    continue;
                };
                incoming
                    .entry(node.id.as_str())
                    .or_default()
                    .push((port.name.as_str(), from));
            }
        }
        Self {
            nodes,
            by_link,
            incoming,
        }
    }

    fn upstream(&self, node_id: &str) -> &[(&str, &str)] {
        self.incoming.get(node_id).map(Vec::as_slice).unwrap_or(&[])
    }
}

/// 界面格式的开关：找到被选中的那一支插口名。
fn ui_active_branch(node: &Node) -> Option<String> {
    let has_branch = node
        .inputs
        .iter()
        .any(|port| port.name == "on_true" || port.name == "on_false");
    if !has_branch {
        return None;
    }
    let branch_of = |value: &Value| -> Option<String> {
        match value {
            Value::Bool(true) => Some("on_true".to_string()),
            Value::Bool(false) => Some("on_false".to_string()),
            Value::Number(number) => Some(if number.as_f64().unwrap_or(0.0) == 0.0 {
                "on_false".to_string()
            } else {
                "on_true".to_string()
            }),
            Value::String(text) => match text.trim().to_ascii_lowercase().as_str() {
                "true" | "1" | "on" | "yes" | "enabled" => Some("on_true".to_string()),
                "false" | "0" | "off" | "no" | "disabled" => Some("on_false".to_string()),
                _ => None,
            },
            _ => None,
        }
    };
    for widget in &node.widgets {
        let name = widget.name.as_deref().unwrap_or("").to_ascii_lowercase();
        let interesting = ["switch", "enabled", "boolean", "value", "state", "select"]
            .iter()
            .any(|key| name == *key);
        if !interesting {
            continue;
        }
        if let Some(branch) = branch_of(&widget.value) {
            return Some(branch);
        }
    }
    // 没有 `/object_info` 时控件只有位置、没有名字：恰好一个布尔值（或 0/1）就认它。
    let booleans: Vec<&Value> = node
        .widgets
        .iter()
        .map(|widget| &widget.value)
        .filter(|value| matches!(value, Value::Bool(_)))
        .collect();
    if booleans.len() == 1 {
        return branch_of(booleans[0]);
    }
    let zeros_and_ones: Vec<&Value> = node
        .widgets
        .iter()
        .map(|widget| &widget.value)
        .filter(|value| {
            matches!(value, Value::Number(number) if number.as_f64() == Some(0.0) || number.as_f64() == Some(1.0))
        })
        .collect();
    if zeros_and_ones.len() == 1 {
        return branch_of(zeros_and_ones[0]);
    }
    None
}

fn is_sampler(node: &Node) -> bool {
    let class = node.class.to_ascii_lowercase();
    if class.contains("sampler") {
        return true;
    }
    let has = |name: &str| {
        node.widgets
            .iter()
            .any(|widget| widget.name.as_deref() == Some(name))
    };
    has("steps") && (has("cfg") || has("sampler_name"))
}

/// 出口节点（保存 / 预览）：没有采样器时从这里逆着找。
fn is_output_node(node: &Node) -> bool {
    let class = node.class.to_ascii_lowercase();
    class.contains("save") || class.contains("preview") || class.contains("output")
}

/// 控件名里明显不是提示词正文的那些。
fn is_non_text_name(name: &str) -> bool {
    let name = name.to_ascii_lowercase();
    matches!(
        name.as_str(),
        "seed"
            | "noise_seed"
            | "steps"
            | "cfg"
            | "sampler_name"
            | "scheduler"
            | "denoise"
            | "width"
            | "height"
            | "batch_size"
            | "filename_prefix"
            | "lora_name"
            | "ckpt_name"
            | "model_name"
            | "unet_name"
            | "vae_name"
            | "weight"
            | "strength_model"
            | "strength_clip"
            | "guidance"
            | "shift"
            | "sigma_max"
            | "sigma_min"
            | "control_after_generate"
            | "mode"
            | "index"
            | "enabled"
            | "switch"
    ) || name.ends_with("_name")
        || name.contains("prefix")
}

/// 一段控件文本有多像"正向提示词"。
fn text_score(name: Option<&str>, value: &str) -> i32 {
    let name = name.unwrap_or("").to_ascii_lowercase();
    if is_non_text_name(&name) {
        return -100;
    }
    let mut score = 0;
    if name.contains("positive") {
        score += 8;
    }
    if name == "text" || name.contains("prompt") {
        score += 5;
    }
    if name.contains("caption") {
        score += 4;
    }
    if name.contains("negative") || name == "neg" {
        score -= 10;
    }
    if name.contains("system") || name.contains("instruction") {
        score -= 5;
    }
    let chars = value.chars().count();
    if chars < 2 {
        return -100;
    }
    // 正文通常比参数长；但别让一段超长备注碾压真正接在正向链上的那段。
    score += (chars.min(600) / 60) as i32;
    if value.trim().parse::<f64>().is_ok() {
        score -= 20;
    }
    // 文件路径 / 模型名不是正文：没有名字可依据时（老存档），长度会把它们抬上来。
    let lower = value.to_ascii_lowercase();
    if value.contains('\\')
        || value.contains('/')
        || [
            ".png", ".jpg", ".jpeg", ".webp", ".json", ".safetensors", ".ckpt", ".pt", ".bin",
        ]
        .iter()
        .any(|ext| lower.ends_with(ext))
    {
        score -= 12;
    }
    score
}

struct Candidate {
    text: String,
    node: String,
    score: i32,
}

/// 从 `start` 逆着连线走，收集文本候选。
fn walk_ui(
    graph: &UiGraph<'_>,
    start: &str,
    base: i32,
    skip_negative: bool,
    out: &mut Vec<Candidate>,
) {
    let mut queue: VecDeque<(String, usize, i32)> = VecDeque::new();
    queue.push_back((start.to_string(), 0, base));
    let mut seen: HashSet<String> = HashSet::new();
    while let Some((id, depth, score)) = queue.pop_front() {
        if depth > 24 || !seen.insert(id.clone()) {
            continue;
        }
        let Some(node) = graph.nodes.get(id.as_str()) else {
            continue;
        };
        // 静音的节点不参与出图；旁路（mode=4）只是直通，继续往上走。
        if node.mode == 2 {
            continue;
        }
        for widget in &node.widgets {
            if let Value::String(text) = &widget.value {
                let trimmed = text.trim();
                let widget_score = text_score(widget.name.as_deref(), trimmed);
                if widget_score > -100 {
                    out.push(Candidate {
                        text: trimmed.to_string(),
                        node: id.clone(),
                        score: score + widget_score,
                    });
                }
            }
        }
        let active = ui_active_branch(node);
        for (input_name, from) in graph.upstream(&id) {
            let input_name = *input_name;
            let name = input_name.to_ascii_lowercase();
            if skip_negative && (name.contains("negative") || name == "neg") {
                continue;
            }
            if let Some(active) = active.as_deref() {
                // 开关：只走被选中的那一支（on_true / on_false 以外的输入照常）
                if (input_name == "on_true" || input_name == "on_false") && input_name != active {
                    continue;
                }
            }
            let mut next = score;
            if name.contains("positive")
                || name == "conditioning"
                || name.starts_with("conditioning")
            {
                next += 3;
            }
            if name.contains("negative") {
                next -= 6;
            }
            if name == "model" || name == "clip" || name == "vae" || name == "latent" {
                next -= 4;
            }
            queue.push_back(((*from).to_string(), depth + 1, next));
        }
    }
}

fn best(candidates: Vec<Candidate>, min_score: i32) -> Option<Candidate> {
    candidates
        .into_iter()
        .filter(|candidate| candidate.score >= min_score)
        .max_by(|a, b| {
            a.score
                .cmp(&b.score)
                .then_with(|| a.text.len().cmp(&b.text.len()))
        })
}

fn recover_ui(workflow: &Map<String, Value>) -> Option<Recovered> {
    let blueprint = workflow_blueprint::build(&Value::Object(workflow.clone()), None, false);
    if blueprint.nodes.is_empty() {
        return None;
    }
    let graph = UiGraph::new(&blueprint);

    let mut positive: Vec<Candidate> = Vec::new();
    let mut negative: Vec<Candidate> = Vec::new();
    let mut found_sampler = false;
    for node in &blueprint.nodes {
        if !is_sampler(node) {
            continue;
        }
        found_sampler = true;
        for port in &node.inputs {
            let name = port.name.to_ascii_lowercase();
            let Some(link) = port.link else { continue };
            let Some(from) = graph.by_link.get(&link) else {
                continue;
            };
            if name.contains("negative") || name == "neg" {
                walk_ui(&graph, from, 0, false, &mut negative);
            } else if name.contains("positive")
                || name == "conditioning"
                || name.starts_with("conditioning")
                || name == "guider"
                || name == "model"
            {
                let base = if name.contains("positive") { 6 } else { 2 };
                walk_ui(&graph, from, base, true, &mut positive);
            }
        }
    }

    if !found_sampler || positive.is_empty() {
        // 没有采样器（或采样器上没有可跟的线）：从出口节点逆着走一遍
        for node in &blueprint.nodes {
            if is_output_node(node) {
                walk_ui(&graph, &node.id, 0, true, &mut positive);
            }
        }
    }
    if positive.is_empty() {
        // 最后的兜底：整张图里的文本控件按"像不像正文"排一遍
        for node in &blueprint.nodes {
            for widget in &node.widgets {
                if let Value::String(text) = &widget.value {
                    let trimmed = text.trim();
                    let score = text_score(widget.name.as_deref(), trimmed);
                    if score > -100 {
                        positive.push(Candidate {
                            text: trimmed.to_string(),
                            node: node.id.clone(),
                            score,
                        });
                    }
                }
            }
        }
    }

    let positive = best(positive, 0)?;
    let negative = best(negative, 0).map(|candidate| candidate.text);
    Some(Recovered {
        positive: positive.text,
        negative,
        node: Some(positive.node),
        via: if found_sampler {
            "ui-upstream"
        } else {
            "ui-scan"
        },
    })
}

#[cfg(test)]
mod tests;
