//! `workflow_load` 的单元测试（主体代码在 [`workflow_load`](super) —— 与主体分离）。
//!
//! `use super::*;` 照旧：子模块能看见父模块的私有项，所以用例一行都不用改。

use super::*;

#[test]
fn node_graph_detection_matches_the_capture_side() {
    let api: Map<String, Value> =
        serde_json::from_str(r#"{"1":{"class_type":"KSampler","inputs":{}}}"#).unwrap();
    assert!(is_node_graph(&api));
    assert!(!is_node_graph(&Map::new()), "空图不算节点图");
    let ui: Map<String, Value> = serde_json::from_str(r#"{"nodes":[],"links":[]}"#).unwrap();
    assert!(!is_node_graph(&ui));
    // 混着 `extra_data` 那种（`prompt` + `extra_data`）不算节点图
    let mixed: Map<String, Value> =
        serde_json::from_str(r#"{"prompt":{},"extra_data":{}}"#).unwrap();
    assert!(!is_node_graph(&mixed));
}

/// **自己写的 API 图被拒时，错误要说清是哪个键不像节点**（2026-09-27 活实例踩出来的）。
///
/// 现场：AI 搭的工作流第一版顶层带了 `_comment`、节点里也塞了注释 → `NOT_A_WORKFLOW`。
/// 它自己改成纯净格式才读进去（白花一轮）。这条用例钉住"提示里点得出那个键"。
#[test]
fn api_格式提示要点出哪个顶层键不像节点() {
    // 顶层多了一个字符串键 —— 这正是 AI 第一版的样子
    let polluted: Map<String, Value> = serde_json::from_str(
        r#"{"_comment":"给人看的注释","1":{"class_type":"KSampler","inputs":{}}}"#,
    )
    .unwrap();
    assert!(!is_node_graph(&polluted), "有一个非节点键就不算 API 图");
    let hint = api_format_hint(&polluted);
    assert!(hint.contains("_comment"), "要点出是哪个键：{hint}");
    assert!(
        hint.contains("class_type"),
        "要说清合法节点长什么样：{hint}"
    );

    // 纯净的 API 图：不需要提示（正常情况下也走不到这条错误上）
    let clean: Map<String, Value> =
        serde_json::from_str(r#"{"1":{"class_type":"KSampler","inputs":{}}}"#).unwrap();
    assert!(api_format_hint(&clean).is_empty());
    // ⚠ 节点**内部**的 `_meta` 是允许的（项目自带的四份工作流每个节点都带它）
    assert!(is_node_graph(&clean));
    let with_meta: Map<String, Value> = serde_json::from_str(
        r#"{"1":{"_meta":{"title":"采样"},"class_type":"KSampler","inputs":{}}}"#,
    )
    .unwrap();
    assert!(
        is_node_graph(&with_meta),
        "节点内的 _meta 不该被判死（自带工作流都这么写）"
    );
}

#[test]
fn summarize_splits_widgets_from_linked_inputs() {
    let graph: Map<String, Value> = serde_json::from_str(
        r#"{"5":{"class_type":"KSampler","_meta":{"title":"采样"},"inputs":{
             "model":["1",0],"seed":123,"steps":20}}}"#,
    )
    .unwrap();
    let summary = summarize_nodes(&graph, None, None);
    let node = &summary[0];
    assert_eq!(node["id"], "5");
    assert_eq!(node["classType"], "KSampler");
    assert_eq!(node["title"], "采样");
    assert_eq!(node["widgets"], json!(["seed", "steps"]));
    assert_eq!(node["linked"], json!(["model"]));
    assert!(
        node.get("doc").is_none(),
        "拿不到 /object_info 时不许给 doc（不猜）"
    );
}

/// 每个节点带一行「显示名 · 分类」（2026-12-11）：模型据此认出 `Krea2ControlApply` 这种类名，
/// 省掉为了"这节点干什么"再发一次查询。
#[test]
fn summarize_attaches_one_line_doc_per_class() {
    let graph: Map<String, Value> = serde_json::from_str(
        r#"{"3":{"class_type":"KSampler","inputs":{}},
            "6":{"class_type":"CLIPTextEncode","inputs":{}},
            "7":{"class_type":"CLIPTextEncode","inputs":{}}}"#,
    )
    .unwrap();
    let mut docs = std::collections::HashMap::new();
    docs.insert("KSampler".to_string(), "model/sampling".to_string());
    docs.insert(
        "CLIPTextEncode".to_string(),
        "CLIP文本编码 · conditioning".to_string(),
    );
    let summary = summarize_nodes(&graph, Some(&docs), None);
    let by_id: std::collections::HashMap<&str, &Value> = summary
        .as_array()
        .unwrap()
        .iter()
        .filter_map(|n| Some((n.get("id")?.as_str()?, n)))
        .collect();
    assert_eq!(by_id["3"]["doc"], "model/sampling");
    assert_eq!(by_id["6"]["doc"], "CLIP文本编码 · conditioning");
}

/// 2026-12-13：模型只能猜枚举值（把 `3:2 (Photo)` 写成 `3:2 (Landscape Photo)`，
/// ComfyUI 回 `value_not_in_list`）。摘要里必须带上 `/object_info` 的合法候选。
#[test]
fn summarize_attaches_choices_for_combo_widgets() {
    let graph: Map<String, Value> = serde_json::from_str(
        r#"{"12":{"class_type":"EmptyLatentImage","inputs":{"width":1024,"height":1024,
             "aspect_ratio":"3:2 (Photo)"}}}"#,
    )
    .unwrap();
    let info: Map<String, Value> = serde_json::from_str(
        r#"{"EmptyLatentImage":{"input":{
             "required":{
               "aspect_ratio":[["1:1 (Square)","3:2 (Photo)","2:3 (Portrait)"],{}],
               "width":["INT",{"default":1024}]
             }}}}"#,
    )
    .unwrap();
    let summary = summarize_nodes(&graph, None, Some(&info));
    let node = &summary[0];
    assert_eq!(
        node["choices"]["aspect_ratio"],
        json!(["1:1 (Square)", "3:2 (Photo)", "2:3 (Portrait)"]),
        "下拉框要带合法候选"
    );
    assert!(
        node["choices"].get("width").is_none(),
        "数字输入不是下拉框，不许编候选"
    );
    // 候选上限：超过 40 个时截断并如实说总数
    let many: Vec<String> = (0..80)
        .map(|i| format!("model-{i:03}.safetensors"))
        .collect();
    let info: Map<String, Value> = json!({
        "CheckpointLoaderSimple": {"input": {"required": {
            "ckpt_name": [Value::Array(many.iter().map(|m| json!(m)).collect::<Vec<_>>()), {}]
        }}}
    })
    .as_object()
    .cloned()
    .unwrap();
    let graph: Map<String, Value> = serde_json::from_str(
        r#"{"4":{"class_type":"CheckpointLoaderSimple","inputs":{"ckpt_name":"x.safetensors"}}}"#,
    )
    .unwrap();
    let summary = summarize_nodes(&graph, None, Some(&info));
    let list = summary[0]["choices"]["ckpt_name"].as_array().unwrap();
    assert_eq!(list.len(), 41, "40 个候选 + 一行省略说明");
    assert!(
        list.last().unwrap().as_str().unwrap().contains("共 80 个"),
        "候选被截断时必须说明总数"
    );
}

#[test]
fn sha256_is_stable_and_content_addressed() {
    let a = sha256_hex(b"hello");
    assert_eq!(a, sha256_hex(b"hello"));
    assert_ne!(a, sha256_hex(b"hello "));
    assert_eq!(a.len(), 64);
}
