//! `capture_import` 的单元测试（主体代码在 [`capture_import`](super) —— 与主体分离）。
//!
//! `use super::*;` 照旧：子模块能看见父模块的私有项，所以用例一行都不用改。

use super::*;
use crate::comfy::capture::CaptureConfig;

fn png_with_text(label: &str, keyword: &str, text: &str) -> std::path::PathBuf {
    const SIGNATURE: [u8; 8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
    let mut data = keyword.as_bytes().to_vec();
    data.push(0);
    data.extend_from_slice(text.as_bytes());
    let mut bytes = SIGNATURE.to_vec();
    bytes.extend_from_slice(&(data.len() as u32).to_be_bytes());
    bytes.extend_from_slice(b"tEXt");
    bytes.extend_from_slice(&data);
    bytes.extend_from_slice(&[0, 0, 0, 0]); // CRC 不校验
    bytes.extend_from_slice(&0u32.to_be_bytes());
    bytes.extend_from_slice(b"IEND");
    bytes.extend_from_slice(&[0, 0, 0, 0]);
    let path = crate::infra::testpaths::scratch(&format!("import-{label}")).join("image.png");
    std::fs::write(&path, bytes).unwrap();
    path
}

#[test]
fn 内嵌_api_图能恢复出提示词() {
    let graph = json!({
        "1": {"class_type": "CLIPTextEncode", "inputs": {"text": "a red fox"}},
        "2": {"class_type": "KSampler", "inputs": {"positive": ["1", 0], "steps": 20, "cfg": 7}}
    });
    let path = png_with_text("api", "prompt", &graph.to_string());
    let embedded = read_embedded_workflow(&path, "image.png");
    assert!(embedded.graph.is_some(), "prompt 块要读出来");
    let parsed = recover_embedded(&embedded).expect("应该恢复出提示词");
    assert_eq!(parsed.positive, "a red fox");
    assert_eq!(parsed.steps, Some(20));
    let _ = std::fs::remove_file(path);
}

#[test]
fn 只有界面工作流时也能找到正文() {
    let workflow = json!({
        "nodes": [
            {
                "id": 1, "type": "CLIPTextEncode", "widgets_values": ["a blue fox"],
                "inputs": [],
                "outputs": [{"name": "CONDITIONING", "type": "CONDITIONING", "links": [10]}]
            },
            {
                "id": 2, "type": "KSampler",
                "widgets_values": [1, "randomize", 20, 7, "euler", "normal", 1],
                "inputs": [{"name": "positive", "type": "CONDITIONING", "link": 10}],
                "outputs": []
            }
        ],
        "links": [[10, 1, 0, 2, 0, "CONDITIONING"]]
    });
    let path = png_with_text("ui", "workflow", &workflow.to_string());
    let embedded = read_embedded_workflow(&path, "image.png");
    assert!(embedded.graph.is_none() && embedded.workflow.is_some());
    let parsed = recover_embedded(&embedded).expect("应该从界面工作流里找到正文");
    assert_eq!(parsed.positive, "a blue fox");
    let _ = std::fs::remove_file(path);
}

fn config() -> CaptureConfig {
    CaptureConfig {
        enabled: true,
        comfy_url: "http://127.0.0.1:8188".to_string(),
        output_dir: Some("D:\\out".to_string()),
        poll_seconds: 4,
        auto_tag: "ComfyUI".to_string(),
        max_per_poll: 20,
        download_fallback: true,
    }
}

#[test]
fn 推送体的键名映射一条都不能错() {
    let body = json!({
        "runKey": "push-1",
        "source": "ComfyUI",
        "status": "success",
        "outputs": [
            { "filename": "a.png", "subfolder": "sub", "type": "output", "nodeId": 9, "nodeType": "SaveImage" }
        ],
        "extra": { "nsfw": true },
        "title": "推来的",
        "tags": ["推送"],
        "prompt": { "1": { "class_type": "KSampler", "inputs": {} } }
    });
    let request = request_from_body(&body, "push-1", "ComfyUI", &config()).unwrap();
    assert_eq!(request.run_key, "push-1");
    assert_eq!(request.outputs.len(), 1);
    assert_eq!(request.outputs[0].filename, "a.png");
    assert_eq!(request.outputs[0].subfolder.as_deref(), Some("sub"));
    assert_eq!(request.outputs[0].type_field.as_deref(), Some("output"));
    assert_eq!(
        request.outputs[0].node_id.as_deref(),
        Some("9"),
        "数字 id 也要读出来"
    );
    assert_eq!(request.outputs[0].node_type.as_deref(), Some("SaveImage"));
    assert!(request.nsfw, "`extra.nsfw` 必须映射到 nsfw");
    assert_eq!(request.title.as_deref(), Some("推来的"));
    assert_eq!(request.tags, vec!["推送".to_string()]);
    // 没给的走配置兜底（Kotlin 同）
    assert_eq!(request.comfy_url.as_deref(), Some("http://127.0.0.1:8188"));
    assert_eq!(request.output_dir.as_deref(), Some("D:\\out"));
    assert!(request.prompt.is_some());
}

#[test]
fn 顶层_nsfw_也认且默认关闭() {
    let body = json!({ "runKey": "push-2", "nsfw": true });
    assert!(
        request_from_body(&body, "push-2", "ComfyUI", &config())
            .unwrap()
            .nsfw
    );
    let body = json!({ "runKey": "push-3" });
    assert!(
        !request_from_body(&body, "push-3", "ComfyUI", &config())
            .unwrap()
            .nsfw
    );
}

#[tokio::test]
async fn 推送_缺_run_key_要报人话() {
    let state = crate::web::routes::AppState::new(
        crate::infra::db::open_memory().unwrap(),
        ":memory:",
        crate::infra::testpaths::scratch("media"),
    );
    let error = ingest_json(&state, &json!({ "outputs": [] }))
        .await
        .expect_err("缺 runKey");
    assert_eq!(error.status, axum::http::StatusCode::BAD_REQUEST);
    assert_eq!(error.human(), "runKey 不能为空");
}

#[tokio::test]
async fn 批量导入_目录不存在要报人话() {
    let state = crate::web::routes::AppState::new(
        crate::infra::db::open_memory().unwrap(),
        ":memory:",
        crate::infra::testpaths::scratch("media"),
    );
    let error = import_workflows(&state, &json!({ "dir": "D:\\definitely-not-here" }))
        .await
        .expect_err("目录不存在");
    assert_eq!(error.status, axum::http::StatusCode::BAD_REQUEST);
    assert!(error.human().contains("目录不存在"), "{}", error.human());
}
