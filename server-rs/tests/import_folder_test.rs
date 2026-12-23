//! `POST /api/capture/import`（**A3 的另一半**）的回归防线 —— 把"盘上已经生成好的产物"
//! 导进画廊，并**用 PNG 内嵌的 prompt 元数据还原出提示词**。
//!
//! # 这一组在防什么
//!
//! 这条路是"以前跑的一堆图"进库的唯一入口。三件事出错都不会报错、只会**缺少内容**：
//!  1. **PNG 内嵌元数据没读出来** → 图进来了，但只是一张没有来历的图（没有提示词、没有参数）；
//!  2. **判重失效** → 同一个目录导两次，画廊里多一份；
//!  3. **把自己 storage 里的文件又导一遍** → 每导一次多几份副本（指数增长）。
//!
//! 夹具用 `png` crate 写**带真 tEXt 文本块**的 PNG（ComfyUI 就是这么写的），
//! 所以"读内嵌图 → 还原参数"这条路是真的被走了一遍。

use axum::body::Body;
use axum::http::{Request, StatusCode};
use http_body_util::BodyExt;
use rusqlite::Connection;
use serde_json::{json, Value};
use tower::ServiceExt;

use comfyhub_server_rs::web::routes::{router, AppState};

fn temp_dir(label: &str) -> std::path::PathBuf {
    let dir = comfyhub_server_rs::infra::testpaths::scratch(&format!("import-{label}"));
    std::fs::create_dir_all(dir.join("storage").join("media")).unwrap();
    dir
}

fn state(dir: &std::path::Path) -> AppState {
    let conn = Connection::open_in_memory().unwrap();
    let schema_path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("..")
        .join("db")
        .join("schema.sqlite.sql");
    let schema = std::fs::read_to_string(&schema_path).expect("读 schema");
    conn.execute_batch(&schema).expect("建 schema");
    AppState::new(conn, ":memory:", dir.join("storage").join("media"))
}

/// 写一张真 PNG（可选带 `prompt` / `workflow` 文本块 —— ComfyUI 就是这么写的）。
///
/// ⚠ `variant` 必须每张图不同：入库按**内容 sha256** 判重，像素一样就会被当成"同一份文件"。
fn write_png(path: &std::path::Path, variant: u8, texts: &[(&str, &str)]) {
    let file = std::fs::File::create(path).unwrap();
    let mut encoder = png::Encoder::new(std::io::BufWriter::new(file), 8, 6);
    encoder.set_color(png::ColorType::Rgb);
    encoder.set_depth(png::BitDepth::Eight);
    for (key, value) in texts {
        encoder
            .add_text_chunk(key.to_string(), value.to_string())
            .unwrap();
    }
    let mut writer = encoder.write_header().unwrap();
    let data: Vec<u8> = (0..(8 * 6 * 3))
        .map(|i| ((i + variant as usize * 7) % 251) as u8)
        .collect();
    writer.write_image_data(&data).unwrap();
    writer.finish().unwrap();
}

/// 一份**最小的 API 格式节点图**（`graph_parse` 能解析出提示词 / seed / 宽度）。
fn api_graph() -> String {
    api_graph_with("imported cat, masterpiece")
}

fn api_graph_with(positive: &str) -> String {
    json!({
        "3": {
            "class_type": "KSampler",
            "inputs": { "seed": 20260926, "steps": 8, "cfg": 1.0, "denoise": 1.0, "model": ["4", 0] }
        },
        "4": {
            "class_type": "CheckpointLoaderSimple",
            "inputs": { "ckpt_name": "krea2.safetensors" }
        },
        "6": { "class_type": "CLIPTextEncode", "inputs": { "text": positive, "clip": ["4", 1] } },
        "9": { "class_type": "SaveImage", "inputs": { "filename_prefix": "imported_probe", "images": ["3", 0] } }
    })
    .to_string()
}

async fn post_json(state: &AppState, path: &str, body: Value) -> (StatusCode, Value) {
    let request = Request::builder()
        .method("POST")
        .uri(path)
        .header("content-type", "application/json")
        .body(Body::from(body.to_string()))
        .unwrap();
    let response = router(state.clone()).oneshot(request).await.unwrap();
    let status = response.status();
    let bytes = response.into_body().collect().await.unwrap().to_bytes();
    let body = serde_json::from_slice::<Value>(&bytes).unwrap_or(Value::Null);
    (status, body)
}

/// 一份最小界面工作流：`CLIPTextEncode → KSampler.positive`。
fn ui_workflow(positive: &str) -> String {
    json!({
        "nodes": [
            {
                "id": 1, "type": "CLIPTextEncode", "widgets_values": [positive],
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
    })
    .to_string()
}

#[tokio::test]
async fn 补录_从_png_内嵌的界面工作流给没提示词的产物补一条() {
    let dir = temp_dir("backfill");
    let media_dir = dir.join("storage").join("media");
    write_png(
        &media_dir.join("manual.png"),
        7,
        &[("workflow", &ui_workflow("embedded fox"))],
    );
    let state = state(&dir);
    let media_id: i64 = state
        .with(|conn| {
            conn.execute(
                "INSERT INTO media_assets
                   (kind, title, original_name, stored_name, mime_type, size_bytes, sha256, source)
                 VALUES ('IMAGE','manual','manual.png','manual.png','image/png',1,?1,'ComfyUI')",
                rusqlite::params!["a".repeat(64)],
            )?;
            Ok(conn.last_insert_rowid())
        })
        .unwrap();
    let prompts_before: i64 = state
        .with(|conn| Ok(conn.query_row("SELECT COUNT(*) FROM prompts", [], |row| row.get(0))?))
        .unwrap();
    assert_eq!(prompts_before, 0, "先确认这条产物真的没有提示词");

    let (status, body) = post_json(
        &state,
        &format!("/api/media/{media_id}/prompt/backfill"),
        json!({}),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let prompt_id = body["promptId"].as_i64().expect("应该建出提示词");
    assert_eq!(body["recovered"], json!(true), "{body}");

    let (positive, linked, workflow_saved): (String, Option<i64>, Option<String>) = state
        .with(|conn| {
            conn.query_row(
                "SELECT p.positive_prompt, m.prompt_id, m.workflow_json
                   FROM prompts p JOIN media_assets m ON m.prompt_id = p.id
                  WHERE p.id = ?1",
                rusqlite::params![prompt_id],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            )
        })
        .unwrap();
    assert_eq!(positive, "embedded fox");
    assert_eq!(linked, Some(prompt_id), "产物要挂到新提示词上");
    assert!(
        workflow_saved.is_some_and(|text| !text.trim().is_empty()),
        "PNG 内嵌的工作流要存回产物，蓝图入口才有东西可看"
    );
}

#[tokio::test]
async fn 导入目录_用_png_内嵌的_prompt_还原出提示词() {
    let dir = temp_dir("happy");
    let source = dir.join("in");
    std::fs::create_dir_all(&source).unwrap();
    // ① 带 prompt + workflow 元数据的那张（ComfyUI 的常态）
    write_png(
        &source.join("with_meta.png"),
        1,
        &[
            ("prompt", &api_graph()),
            ("workflow", "{\"nodes\":[],\"links\":[]}"),
        ],
    );
    // ② 没有元数据的普通图（照样要能进画廊，只是不会建提示词）
    write_png(&source.join("plain.png"), 2, &[]);
    // ③ 非媒体文件：不该被扫到
    std::fs::write(source.join("notes.txt"), b"hello").unwrap();
    // ④ 子目录里的图（recursive=true 时也要收）
    let nested = source.join("sub");
    std::fs::create_dir_all(&nested).unwrap();
    write_png(&nested.join("nested.png"), 3, &[]);

    let state = state(&dir);
    let (status, body) = post_json(
        &state,
        "/api/capture/import",
        json!({ "dir": source.display().to_string() }),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(
        body["scanned"],
        json!(3),
        "三张图都要被扫到（txt 不算）：{body}"
    );
    assert_eq!(body["imported"], json!(3), "{body}");
    assert_eq!(body["duplicates"], json!(0), "{body}");
    assert_eq!(body["failed"], json!(0), "{body}");
    assert_eq!(
        body["promptsCreated"],
        json!(1),
        "只有带元数据的那张建提示词：{body}"
    );
    let prompt_ids = body["promptIds"].as_array().unwrap();
    assert_eq!(prompt_ids.len(), 1, "{body}");

    // 提示词里的参数真的来自内嵌的图（不是猜的）
    let (title, seed, positive): (String, Option<i64>, String) = state
        .with(|conn| {
            conn.query_row(
                "SELECT title, seed, positive_prompt FROM prompts WHERE id = ?1",
                rusqlite::params![prompt_ids[0].as_i64().unwrap()],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            )
        })
        .unwrap();
    assert_eq!(positive, "imported cat, masterpiece");
    assert_eq!(seed, Some(20260926));
    assert!(title.contains("seed 20260926"), "标题要带 seed：{title}");

    // 产物挂在那条提示词上（画廊里点进去能看到参数）
    let linked: i64 = state
        .with(|conn| {
            conn.query_row(
                "SELECT COUNT(*) FROM media_assets WHERE prompt_id = ?1",
                rusqlite::params![prompt_ids[0].as_i64().unwrap()],
                |row| row.get(0),
            )
        })
        .unwrap();
    assert_eq!(linked, 1, "带元数据那张要关联到提示词");

    // ⑤ 再导一次：同一份内容不许重复入库
    let (_, again) = post_json(
        &state,
        "/api/capture/import",
        json!({ "dir": source.display().to_string() }),
    )
    .await;
    assert_eq!(again["imported"], json!(0), "{again}");
    assert_eq!(again["duplicates"], json!(3), "{again}");
    let media_count: i64 = state
        .with(|conn| conn.query_row("SELECT COUNT(*) FROM media_assets", [], |r| r.get(0)))
        .unwrap();
    assert_eq!(media_count, 3, "导两次仍然只有三份产物");

    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn 不递归_与_自己的_storage_都不许被导入() {
    let dir = temp_dir("scope");
    let source = dir.join("in");
    let nested = source.join("sub");
    std::fs::create_dir_all(&nested).unwrap();
    write_png(&source.join("top.png"), 4, &[]);
    write_png(&nested.join("deep.png"), 5, &[]);
    // 自己的 storage 里也放一张：绝不能被"再导一遍"
    write_png(&dir.join("storage").join("media").join("mine.png"), 6, &[]);

    let state = state(&dir);
    let (status, body) = post_json(
        &state,
        "/api/capture/import",
        json!({ "dir": source.display().to_string(), "recursive": false }),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["scanned"], json!(1), "不递归时只看顶层：{body}");

    // 直接对着 storage 目录导：里面的文件要全被跳过（scanned=0）
    let (status, body) = post_json(
        &state,
        "/api/capture/import",
        json!({ "dir": dir.join("storage").display().to_string() }),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(
        body["scanned"],
        json!(0),
        "自己的 storage 一个都不许导：{body}"
    );

    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn 导入目录_按提示词把成人内容标出来_但不生成_nsfw_标签() {
    let dir = temp_dir("nsfw");
    let source = dir.join("in");
    std::fs::create_dir_all(&source).unwrap();
    // 用户自己在 ComfyUI 里跑的那种：没有 `extra.nsfw`，只有提示词本身写着 nsfw
    write_png(
        &source.join("explicit.png"),
        7,
        &[(
            "prompt",
            &api_graph_with("1girl, nsfw, nipples, uncensored"),
        )],
    );
    // 正常题材：不许跟着糊
    write_png(
        &source.join("normal.png"),
        8,
        &[("prompt", &api_graph_with("1girl, swimsuit, beach"))],
    );

    let state = state(&dir);
    let (status, body) = post_json(
        &state,
        "/api/capture/import",
        json!({ "dir": source.display().to_string() }),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["imported"], json!(2), "{body}");

    let rows: Vec<(String, i64, i64)> = state
        .with(|conn| {
            let mut stmt = conn.prepare(
                "SELECT m.original_name, m.nsfw, \
                   (SELECT COUNT(*) FROM media_tags mt JOIN tags t ON t.id = mt.tag_id \
                     WHERE mt.media_id = m.id AND t.name = 'NSFW') \
                 FROM media_assets m ORDER BY m.id",
            )?;
            let found = stmt
                .query_map([], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(found)
        })
        .unwrap();
    let explicit = rows
        .iter()
        .find(|(name, _, _)| name == "explicit.png")
        .expect("成人内容那张要入库");
    let normal = rows
        .iter()
        .find(|(name, _, _)| name == "normal.png")
        .expect("正常那张也要入库");
    assert_eq!(explicit.1, 1, "提示词写着 nsfw 的产物必须补标记：{rows:?}");
    assert_eq!(explicit.2, 0, "NSFW 只保留标记，不再生成标签：{rows:?}");
    assert_eq!(normal.1, 0, "正常题材不许被糊住：{rows:?}");
    assert_eq!(normal.2, 0, "{rows:?}");

    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn 目录不存在与缺_dir_都是人话_400() {
    let dir = temp_dir("errors");
    let state = state(&dir);
    let (status, body) = post_json(
        &state,
        "/api/capture/import",
        json!({ "dir": "D:\\definitely-not-here" }),
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert!(
        body["error"].as_str().unwrap().contains("目录不存在"),
        "{body}"
    );

    let (status, body) = post_json(&state, "/api/capture/import", json!({})).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(body["error"], json!("dir 不能为空"));

    let _ = std::fs::remove_dir_all(dir);
}

/// 一个最小的假 ComfyUI：只认 `/history`，回一份给定的 JSON。
async fn fake_history(body: &'static str) -> (String, tokio::task::JoinHandle<()>) {
    use tokio::io::AsyncWriteExt;
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let handle = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            tokio::spawn(async move {
                let mut buf = [0u8; 8192];
                let _ = tokio::io::AsyncReadExt::read(&mut socket, &mut buf).await;
                let response = format!(
                    "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{}",
                    body.len(),
                    body
                );
                let _ = socket.write_all(response.as_bytes()).await;
                let _ = socket.shutdown().await;
            });
        }
    });
    (format!("http://{addr}"), handle)
}

/// **应用离线期间 ComfyUI 重启过**：`/history` 已经清空，但 output 目录里的 PNG 还在，
/// 内嵌的 prompt / workflow 还在。启动补收要把它们连工作流一起收进库；
/// 仍挂在 `/history` 里的文件要留给轮询，不能先建成 import: 提示词。
#[tokio::test]
async fn 启动补收_history_已丢失的产物与工作流_且跳过_history_里还挂着的文件() {
    let dir = temp_dir("auto-backfill");
    let output = dir.join("output");
    std::fs::create_dir_all(&output).unwrap();
    let workflow = "{\"nodes\":[{\"id\":1,\"type\":\"SaveImage\"}],\"links\":[]}";
    write_png(
        &output.join("with_meta.png"),
        21,
        &[("prompt", &api_graph()), ("workflow", workflow)],
    );
    write_png(&output.join("plain.png"), 22, &[]);
    // 这一张还在 ComfyUI 的 /history 里：轮询会按 prompt_id 入库，启动补收必须跳过。
    write_png(&output.join("in_history.png"), 23, &[]);

    let history: &'static str = Box::leak(
        json!({
            "run-still-in-history": {
                "outputs": {"9": {"images": [{"filename": "in_history.png", "type": "output"}]}},
                "status": {"completed": true, "status_str": "success"}
            }
        })
        .to_string()
        .into_boxed_str(),
    );
    let (url, handle) = fake_history(history).await;
    let state = state(&dir);
    // 上次在线是很久以前 → 三张图都是“离线期间生成的”
    state
        .write(|tx| {
            tx.execute(
                "INSERT INTO app_settings (k, v) VALUES ('capture.outputWatermark', '2020-01-01T00:00:00Z')",
                [],
            )?;
            Ok(())
        })
        .unwrap();

    let config = comfyhub_server_rs::comfy::capture::CaptureConfig {
        comfy_url: url.clone(),
        output_dir: Some(output.display().to_string()),
        ..Default::default()
    };
    let first =
        comfyhub_server_rs::comfy::capture_import::auto_import_recent_outputs(&state, &config)
            .await
            .unwrap();
    assert_eq!(first["scanned"], json!(3), "{first}");
    assert_eq!(first["imported"], json!(2), "{first}");
    assert_eq!(first["promptsCreated"], json!(1), "{first}");
    assert_eq!(first["failed"], json!(0), "{first}");
    assert_eq!(
        first["skippedInHistory"],
        json!(1),
        "还在 /history 里的文件必须留给轮询：{first}"
    );

    let (positive, workflow_json): (String, String) = state
        .with(|conn| {
            conn.query_row(
                "SELECT positive_prompt, workflow_json FROM prompts WHERE source_ref LIKE 'import:%'",
                [],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
        })
        .unwrap();
    assert_eq!(positive, "imported cat, masterpiece");
    assert_eq!(
        serde_json::from_str::<Value>(&workflow_json).unwrap(),
        serde_json::from_str::<Value>(workflow).unwrap(),
        "PNG 内嵌的工作流要原样进库"
    );
    let linked: i64 = state
        .with(|conn| {
            conn.query_row(
                "SELECT COUNT(*) FROM media_assets WHERE prompt_id IS NOT NULL",
                [],
                |row| row.get(0),
            )
        })
        .unwrap();
    assert_eq!(linked, 1, "带元数据的那张图要挂到提示词上");
    let total_media: i64 = state
        .with(|conn| conn.query_row("SELECT COUNT(*) FROM media_assets", [], |row| row.get(0)))
        .unwrap();
    assert_eq!(total_media, 2, "普通图也要收进来，history 里那张不能重复");

    // 再跑一次：扫描窗口固定是最近 24 小时，同一批文件只会被判重，
    // 不会再多出提示词 / 产物。
    let again =
        comfyhub_server_rs::comfy::capture_import::auto_import_recent_outputs(&state, &config)
            .await
            .unwrap();
    assert_eq!(again["imported"], json!(0), "{again}");
    assert_eq!(again["duplicates"], json!(2), "{again}");
    assert_eq!(again["skippedInHistory"], json!(1), "{again}");
    let prompts_after: i64 = state
        .with(|conn| conn.query_row("SELECT COUNT(*) FROM prompts", [], |r| r.get(0)))
        .unwrap();
    let media_after: i64 = state
        .with(|conn| conn.query_row("SELECT COUNT(*) FROM media_assets", [], |r| r.get(0)))
        .unwrap();
    assert_eq!(prompts_after, 1);
    assert_eq!(media_after, 2);

    handle.abort();
    let _ = std::fs::remove_dir_all(dir);
}
