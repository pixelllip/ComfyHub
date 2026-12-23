//! `prompt_recover` 的用例：两种格式各钉一条"开关只走选中的那一支"。

use super::*;
use serde_json::json;

fn ui_node(id: i64, class: &str, widgets: Value, inputs: Value, outputs: Value) -> Value {
    json!({
        "id": id,
        "type": class,
        "widgets_values": widgets,
        "inputs": inputs,
        "outputs": outputs,
    })
}

fn ui_workflow(nodes: Vec<Value>, links: Value) -> Value {
    json!({ "nodes": nodes, "links": links })
}

#[test]
fn api_开关只走被选中的那一支() {
    let graph = json!({
        "1": {"class_type": "CLIPTextEncode", "inputs": {"text": "错的分支"}},
        "2": {"class_type": "CLIPTextEncode", "inputs": {"text": "对的分支"}},
        "3": {"class_type": "ComfySwitchNode", "inputs": {
            "on_true": ["1", 0], "on_false": ["2", 0], "switch": false
        }},
        "4": {"class_type": "KSampler", "inputs": {
            "positive": ["3", 0], "negative": ["5", 0],
            "model": ["6", 0], "latent_image": ["7", 0]
        }},
        "5": {"class_type": "CLIPTextEncode", "inputs": {"text": "负向"}},
        "6": {"class_type": "CheckpointLoaderSimple", "inputs": {}},
        "7": {"class_type": "EmptyLatentImage", "inputs": {}}
    });
    let recovered = recover(&graph, None).expect("应该找得到");
    assert_eq!(recovered.positive, "对的分支");
    assert_eq!(recovered.negative.as_deref(), Some("负向"));
    assert_eq!(recovered.via, "api-switch");
}

#[test]
fn api_开关的布尔值来自上游节点时也认() {
    let graph = json!({
        "1": {"class_type": "CLIPTextEncode", "inputs": {"text": "alpha prompt"}},
        "2": {"class_type": "CLIPTextEncode", "inputs": {"text": "beta prompt"}},
        "8": {"class_type": "PrimitiveBoolean", "inputs": {"value": false}},
        "3": {"class_type": "ComfySwitchNode", "inputs": {
            "on_true": ["1", 0], "on_false": ["2", 0], "switch": ["8", 0]
        }},
        "4": {"class_type": "KSampler", "inputs": {"positive": ["3", 0]}}
    });
    let recovered = recover(&graph, None).expect("应该找得到");
    assert_eq!(recovered.positive, "beta prompt");
}

#[test]
fn ui_开关按控件值选分支() {
    let nodes = vec![
        ui_node(
            1,
            "CLIPTextEncode",
            json!(["错的分支"]),
            json!([]),
            json!([{"name": "CONDITIONING", "type": "CONDITIONING", "links": [20]}]),
        ),
        ui_node(
            2,
            "CLIPTextEncode",
            json!(["对的分支"]),
            json!([]),
            json!([{"name": "CONDITIONING", "type": "CONDITIONING", "links": [21]}]),
        ),
        ui_node(
            3,
            "ComfySwitchNode",
            json!([false]),
            json!([
                {"name": "on_true", "type": "CONDITIONING", "link": 20},
                {"name": "on_false", "type": "CONDITIONING", "link": 21}
            ]),
            json!([{"name": "CONDITIONING", "type": "CONDITIONING", "links": [22]}]),
        ),
        ui_node(
            4,
            "KSampler",
            json!([1, "randomize", 20, 7.0, "euler", "normal", 1.0]),
            json!([
                {"name": "positive", "type": "CONDITIONING", "link": 22},
                {"name": "negative", "type": "CONDITIONING", "link": 23}
            ]),
            json!([]),
        ),
        ui_node(
            5,
            "CLIPTextEncode",
            json!(["不该被当成正向"]),
            json!([]),
            json!([{"name": "CONDITIONING", "type": "CONDITIONING", "links": [23]}]),
        ),
    ];
    let links = json!([
        [20, 1, 0, 3, 0, "CONDITIONING"],
        [21, 2, 0, 3, 1, "CONDITIONING"],
        [22, 3, 0, 4, 0, "CONDITIONING"],
        [23, 5, 0, 4, 1, "CONDITIONING"]
    ]);
    let recovered = recover(&ui_workflow(nodes, links), None).expect("应该找得到");
    assert_eq!(recovered.positive, "对的分支");
    assert_eq!(recovered.negative.as_deref(), Some("不该被当成正向"));
    assert_eq!(recovered.via, "ui-upstream");
}

#[test]
fn 认不出的格式回_none() {
    assert!(recover(&json!("not a workflow"), None).is_none());
    assert!(recover(&json!({ "hello": "world" }), None).is_none());
}
