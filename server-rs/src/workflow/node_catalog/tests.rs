//! `node_catalog` 的用例：**只测纯函数**（解析 / 搜索 / 截断 / 相对路径）。
//!
//! 为什么不测 `tool_describe` 那类异步入口：它们只做"取一次 `/object_info` 再调用这里"，
//! 取数路径已经被 `object_info_cache` 与集成用例钉住；在这里再造一个假 ComfyUI 只会
//! 让用例变慢，而真正会回归的是"解析形状"那几条。

use super::*;
use serde_json::json;

/// 一份真机上抄下来的 `KSampler`（字段名与真机逐字一致）。
fn ksampler() -> Value {
    json!({
        "input": {
            "required": {
                "model": ["MODEL", {"tooltip": "The model used for denoising the input latent."}],
                // 真机上 seed 的 max 是**整数** 18446744073709551615（u64::MAX）。
                // ⚠ 写成浮点会被舍入成 18446744073709552000 —— 这里按真机形状给整数，
                //   并在下面钉住"照着抄回去不超范围"。
                "seed": ["INT", {"default": 0, "min": 0, "max": 18446744073709551615u64,
                                 "control_after_generate": true}],
                "steps": ["INT", {"default": 20, "min": 1, "max": 10000}],
                "cfg": ["FLOAT", {"default": 8.0, "min": 0.0, "max": 100.0}],
                "sampler_name": [["euler", "er_sde", "res_2s"], {"tooltip": "The algorithm used."}],
                "scheduler": [["simple", "sgm_uniform"], {}],
                "positive": ["CONDITIONING", {}],
                "latent_image": ["LATENT", {}],
                "denoise": ["FLOAT", {"default": 1.0, "min": 0.0, "max": 1.0}]
            }
        },
        "output": ["LATENT"],
        "output_name": ["LATENT"],
        "name": "KSampler",
        "display_name": "KSampler",
        "description": "Uses the provided model to denoise the latent image.",
        "python_module": "nodes",
        "category": "model/sampling",
        "output_node": false
    })
}

#[test]
fn 一个类的说明书_控件与插口分得开_枚举给候选_数值给范围不给默认值() {
    let doc = describe("KSampler", &ksampler()).expect("认得出来");
    assert_eq!(doc.class_type, "KSampler");
    assert_eq!(doc.category.as_deref(), Some("model/sampling"));
    assert_eq!(doc.outputs, vec!["LATENT".to_string()]);
    assert!(!doc.output_node);

    let seed = doc.inputs.iter().find(|i| i.name == "seed").unwrap();
    assert!(seed.widget, "INT 是控件");
    // 数值型的默认值**不报**（与实例无关，只会让两份说明逐字节不同）
    assert_eq!(seed.default, None, "seed 的默认值不该出现在说明里");
    assert_eq!(seed.range.as_deref(), Some("0..18446744073709551615"));

    let sampler = doc
        .inputs
        .iter()
        .find(|i| i.name == "sampler_name")
        .unwrap();
    assert!(sampler.widget);
    assert_eq!(sampler.type_name, "COMBO");
    assert_eq!(sampler.candidates, vec!["euler", "er_sde", "res_2s"]);

    // 连线型（没有控件声明）：不是控件，也没有候选
    let positive = doc.inputs.iter().find(|i| i.name == "positive").unwrap();
    assert!(!positive.widget);
    assert!(positive.candidates.is_empty());
    assert!(positive.tooltip.is_none());
}

#[test]
fn 新格式的_combo_也能取到候选() {
    // 新格式：`["COMBO", {"options":[…], "default":"b"}]`（与老格式 `[["a","b"], …]` 混在同一个实例里）
    let raw = json!({
        "input": { "required": { "mode": ["COMBO", {"options": ["a", "b"], "default": "b"}] } },
        "output": [], "category": "test"
    });
    let doc = describe("X", &raw).unwrap();
    let mode = &doc.inputs[0];
    assert_eq!(mode.type_name, "COMBO");
    assert_eq!(mode.candidates, vec!["a", "b"]);
    assert_eq!(mode.default.as_deref(), Some("b"));
}

#[test]
fn 候选太多只给前几条_数量照实报() {
    let many: Vec<String> = (0..200).map(|i| format!("m{i}.safetensors")).collect();
    let raw = json!({
        "input": { "required": { "ckpt_name": [many, {"tooltip": "模型文件名"}] } },
        "output": []
    });
    let doc = describe("CheckpointLoaderSimple", &raw).unwrap();
    let ckpt = &doc.inputs[0];
    assert_eq!(ckpt.candidates.len(), MAX_CANDIDATES);
    assert_eq!(
        ckpt.to_json()["candidateCount"],
        json!(200),
        "截断了也必须说清楚一共多少（否则模型会把前 10 条当成全部）"
    );
}

#[test]
fn 作者写的_html_说明去掉标签_超长截断并如实标注() {
    let long = format!(
        "<div id=\"x\">短说明</div>\n\n\n{}",
        "很长的正文".repeat(400)
    );
    let raw = json!({
        "input": {},
        "display_name": "MyNode",
        "description": long,
        "category": "custom"
    });
    let doc = describe("MyNode", &raw).unwrap();
    let desc = doc.description.as_deref().unwrap();
    assert!(!desc.contains("<div"), "HTML 标签不许留在说明里：{desc}");
    assert!(desc.starts_with("短说明"));
    assert!(desc.contains("已截断"), "截断了必须如实说：{desc}");
}

#[test]
fn 空定义当成没有这个类() {
    assert!(describe("Nope", &json!({})).is_none());
    assert!(describe("Nope", &json!([])).is_none());
}

#[test]
fn 搜索按类名_显示名_分类命中_能按分类列一族() {
    let info = json!({
        "KSampler": {"input": {}, "display_name": "KSampler", "category": "model/sampling"},
        "CheckpointLoaderSimple": {"input": {}, "display_name": "Load Checkpoint", "category": "model/loaders"},
        "EmptyLatentImage": {"input": {}, "category": "latent"},
        "SaveImage": {"input": {"required": {}}, "display_name": "Save Image", "category": "image", "output_node": true}
    });
    let map = info.as_object().unwrap().clone();
    let catalog = class_catalog(Some(&map));
    assert_eq!(catalog.len(), 4);

    // 类名
    let hits = search(&catalog, "KSampler", None, 10);
    assert_eq!(hits.len(), 1);
    // 显示名（大小写不敏感）
    let hits = search(&catalog, "load checkpoint", None, 10);
    assert_eq!(hits[0].class_type, "CheckpointLoaderSimple");
    // 分类（子串）：`model/` 一次列出整族加载器
    let hits = search(&catalog, "", Some("model/"), 10);
    assert_eq!(hits.len(), 2);
    // 输出节点标记（模型据此判断"这张图能不能出产物"）
    let save = search(&catalog, "saveimage", None, 10);
    assert!(save[0].output_node);

    // 一条都不命中
    assert!(search(&catalog, "不存在的节点", None, 10).is_empty());
}

#[test]
fn 拿不到_object_info_时目录为空_不猜() {
    assert!(class_catalog(None).is_empty());
}

#[test]
fn 候选里有这个文件_反斜杠与大小写都算同一个() {
    let info = json!({
        "CheckpointLoaderSimple": {
            "input": { "required": { "ckpt_name": [["SDXL\\a.safetensors", "b.ckpt"], {}] } }
        }
    });
    let map = info.as_object().unwrap().clone();
    assert_eq!(
        has_candidate(
            &map,
            "CheckpointLoaderSimple",
            "ckpt_name",
            "sdxl/a.safetensors"
        ),
        Some(true)
    );
    assert_eq!(
        has_candidate(&map, "CheckpointLoaderSimple", "ckpt_name", "c.safetensors"),
        Some(false)
    );
    // 不是枚举型 → 问不出来（None 不是"没有"）
    assert_eq!(has_candidate(&map, "KSampler", "steps", "20"), None);
}

#[test]
fn 一行说明只要显示名与分类_类名相同就省掉() {
    let doc = describe("KSampler", &ksampler()).unwrap();
    // display_name 与类名相同 → 只剩分类（省字，模型已经知道类名）
    assert_eq!(doc.one_line().as_deref(), Some("model/sampling"));

    let bare = json!({"input": {}, "display_name": "Save Image", "category": "image"});
    assert_eq!(
        describe("SaveImage", &bare).unwrap().one_line().as_deref(),
        Some("Save Image · image")
    );
    // 什么都没有 → 不出这一行
    let nothing = json!({"input": {}});
    assert!(describe("X", &nothing).unwrap().one_line().is_none());
}

#[test]
fn 摘要只查图里真有的类() {
    let info = json!({
        "KSampler": {"input": {}, "category": "model/sampling"},
        "CLIPTextEncode": {"input": {}, "display_name": "CLIP 文本编码", "category": "conditioning"}
    });
    let map = info.as_object().unwrap().clone();
    let graph = json!({
        "3": {"class_type": "KSampler", "inputs": {}},
        "6": {"class_type": "CLIPTextEncode", "inputs": {}},
        "7": {"class_type": "CLIPTextEncode", "inputs": {}}
    });
    let lines = one_liners(Some(&map), graph.as_object().unwrap());
    assert_eq!(lines.len(), 2);
    assert_eq!(lines["KSampler"], "model/sampling");
    assert_eq!(lines["CLIPTextEncode"], "CLIP 文本编码 · conditioning");
}

#[test]
fn 数字范围不出现_点零() {
    assert_eq!(num(1024.0), "1024");
    assert_eq!(num(0.01), "0.01");
}
