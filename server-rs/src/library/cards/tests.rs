//! `cards` 的单元测试：角色卡 / 画风卡共用这一份仓储。
//!
//! 重点盯四条（都是会**静默**出错的）：
//!  ① 正面提示词只有**一版**（2026-10-24 收敛：自然语言），合并保存时没给的字段不许被抹掉；
//!  ② 角色卡与画风卡同名时必须是**两条独立记录**；
//!  ③ 示例产物必须校验存在性、保持加入顺序、上限报错而不是截断；
//!  ④ 工具正文要**明确说出正面提示词还空着** —— 少了这句，模型就会以为卡已经写完整了。

use super::*;

fn conn() -> Connection {
    let conn = crate::infra::db::open_memory().unwrap();
    let schema_path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("..")
        .join("db")
        .join("schema.sqlite.sql");
    let schema = std::fs::read_to_string(&schema_path)
        .unwrap_or_else(|e| panic!("读不到 {}：{e}", schema_path.display()));
    conn.execute_batch(&schema).expect("建 schema");
    crate::infra::db::assert_ready(&conn).unwrap();
    conn
}

fn input(name: &str) -> CardInput {
    CardInput {
        name: name.into(),
        prompt: Some("A quiet girl with red eyes and silver hair.".into()),
        negative: Some("blurry, low quality".into()),
    }
}

fn media(conn: &Connection, name: &str) -> i64 {
    conn.execute(
        "INSERT INTO media_assets (kind, title, original_name, stored_name) \
         VALUES ('IMAGE', ?1, ?1, ?1)",
        params![name],
    )
    .unwrap();
    conn.last_insert_rowid()
}

fn test_state() -> AppState {
    AppState::new(
        conn(),
        ":memory:",
        crate::infra::testpaths::scratch("media"),
    )
}

#[test]
fn 建卡读回正文与示例列表() {
    let conn = conn();
    let id = create(&conn, CardKind::Character, &input("Shinku")).unwrap();
    let got = get(&conn, CardKind::Character, id).unwrap().unwrap();
    assert_eq!(
        got.prompt.as_deref(),
        Some("A quiet girl with red eyes and silver hair.")
    );
    assert_eq!(got.negative.as_deref(), Some("blurry, low quality"));
    assert!(got.examples.is_empty(), "新卡没有示例");
    let json = serde_json::to_value(&got).unwrap();
    assert!(json.get("examples").unwrap().is_array());
    assert!(json.get("prompt").is_some());
    assert!(
        json.get("tagPrompt").is_none(),
        "卡片只有一版正文，tag 字段不许再出现：{json}"
    );
}

#[test]
fn 空字段落_null_而不是空串() {
    let conn = conn();
    let card = CardInput {
        name: "空卡".into(),
        prompt: Some("   ".into()),
        negative: Some("\n".into()),
    };
    let id = create(&conn, CardKind::Style, &card).unwrap();
    let got = get(&conn, CardKind::Style, id).unwrap().unwrap();
    assert!(got.prompt.is_none() && got.negative.is_none());
    let json = card_json(&got);
    assert!(json.get("prompt").is_none(), "整键省略：{json}");
    assert!(json.get("negative").is_none(), "整键省略：{json}");
}

#[test]
fn 同名合并不抹掉这次没给的字段() {
    let conn = conn();
    let (id1, created1) = save(&conn, CardKind::Character, input("Iroi")).unwrap();
    assert!(created1);

    // 第二轮只补正文：负面提示词必须原样保留
    let second = CardInput {
        name: "iroi".into(),
        prompt: Some("Iroi, green hair and sheep horns, standing under a lamp.".into()),
        negative: None,
    };
    let (id2, created2) = save(&conn, CardKind::Character, second).unwrap();
    assert!(!created2, "同名必须走合并");
    assert_eq!(id1, id2);

    let got = get(&conn, CardKind::Character, id1).unwrap().unwrap();
    assert_eq!(
        got.negative.as_deref(),
        Some("blurry, low quality"),
        "没给负面时不许抹掉"
    );
    assert!(got.prompt.unwrap().contains("green hair"));

    // 第三轮只改负面：正文必须原样保留
    let third = CardInput {
        name: "iroi".into(),
        prompt: None,
        negative: Some("lowres".into()),
    };
    save(&conn, CardKind::Character, third).unwrap();
    let got = get(&conn, CardKind::Character, id1).unwrap().unwrap();
    assert_eq!(got.negative.as_deref(), Some("lowres"));
    assert!(got.prompt.unwrap().contains("green hair"));
}

#[test]
fn 正文是整段替换不是追加() {
    let conn = conn();
    let (id, _) = save(&conn, CardKind::Character, input("Shinku")).unwrap();
    let second = CardInput {
        name: "Shinku".into(),
        prompt: Some("Now with blue eyes.".into()),
        negative: None,
    };
    save(&conn, CardKind::Character, second).unwrap();
    let got = get(&conn, CardKind::Character, id).unwrap().unwrap();
    assert_eq!(got.prompt.as_deref(), Some("Now with blue eyes."));
}

#[test]
fn 全量替换会清掉没给的字段() {
    let conn = conn();
    let id = create(&conn, CardKind::Style, &input("赛博国风")).unwrap();
    let replaced = CardInput {
        name: "赛博国风".into(),
        ..Default::default()
    };
    assert!(update(&conn, CardKind::Style, id, &replaced).unwrap());
    let got = get(&conn, CardKind::Style, id).unwrap().unwrap();
    assert!(got.prompt.is_none() && got.negative.is_none());
}

#[test]
fn 字段超长报错而不是截断() {
    let conn = conn();
    let long = "x".repeat(MAX_PROMPT_CHARS + 1);
    let card = CardInput {
        name: "x".into(),
        prompt: Some(long.clone()),
        negative: None,
    };
    let err = create(&conn, CardKind::Style, &card).unwrap_err();
    let message = format!("{err:?}");
    assert!(message.contains("正面提示词 超出上限"), "{message}");
    assert!(message.contains("不要指望被悄悄截断"), "{message}");

    let card = CardInput {
        name: "x".into(),
        prompt: None,
        negative: Some(long),
    };
    let err = create(&conn, CardKind::Character, &card).unwrap_err();
    assert!(format!("{err:?}").contains("负面提示词 超出上限"));
    assert!(create(&conn, CardKind::Character, &CardInput::default()).is_err());
    let long_name = "名".repeat(MAX_NAME_CHARS + 1);
    assert!(create(
        &conn,
        CardKind::Character,
        &CardInput {
            name: long_name,
            ..Default::default()
        }
    )
    .is_err());
}

#[test]
fn 搜索命中正文与负面() {
    let conn = conn();
    create(&conn, CardKind::Character, &input("Shinku")).unwrap();
    create(
        &conn,
        CardKind::Character,
        &CardInput {
            name: "Iroi".into(),
            prompt: Some("Sheep horns under a street lamp.".into()),
            negative: Some("green skin".into()),
        },
    )
    .unwrap();

    assert_eq!(
        list(&conn, CardKind::Character, None, MAX_SEARCH)
            .unwrap()
            .len(),
        2
    );
    assert_eq!(
        list(&conn, CardKind::Character, Some("shin"), MAX_SEARCH)
            .unwrap()
            .len(),
        1
    );
    assert_eq!(
        list(&conn, CardKind::Character, Some("sheep horns"), MAX_SEARCH)
            .unwrap()
            .len(),
        1,
        "正文要命中"
    );
    assert_eq!(
        list(&conn, CardKind::Character, Some("green skin"), MAX_SEARCH)
            .unwrap()
            .len(),
        1,
        "负面提示词要命中"
    );
    assert!(list(&conn, CardKind::Character, Some("不存在"), MAX_SEARCH)
        .unwrap()
        .is_empty());
}

#[test]
fn 搜索按空格切词并且命中多的排前面() {
    let conn = conn();
    create(
        &conn,
        CardKind::Style,
        &CardInput {
            name: "波普赛璐璐硬边平涂".into(),
            prompt: Some("A screen-printed pop poster with hard edges.".into()),
            negative: None,
        },
    )
    .unwrap();
    create(
        &conn,
        CardKind::Style,
        &CardInput {
            name: "波普拼贴".into(),
            prompt: Some("Torn paper collage.".into()),
            negative: None,
        },
    )
    .unwrap();

    // 旧实现把 "波普 平涂" 整串当一个子串，一个都查不到。
    let hit = list(&conn, CardKind::Style, Some("波普 平涂"), MAX_SEARCH).unwrap();
    assert_eq!(hit.len(), 2, "分词后至少有一张能命中");
    assert_eq!(
        hit[0].name, "波普赛璐璐硬边平涂",
        "两段都命中的那张要排在最前"
    );

    // 两段都命中的排在只命中一段的前面。
    let hit = list(&conn, CardKind::Style, Some("波普 硬边"), MAX_SEARCH).unwrap();
    assert_eq!(hit.len(), 2);
    assert_eq!(hit[0].name, "波普赛璐璐硬边平涂");
}

#[test]
fn 角色卡与画风卡同名也是两条记录() {
    let conn = conn();
    let character = create(&conn, CardKind::Character, &input("月光")).unwrap();
    let style = create(
        &conn,
        CardKind::Style,
        &CardInput {
            name: "月光".into(),
            prompt: Some("A cool moonlight palette with soft edges.".into()),
            negative: None,
        },
    )
    .unwrap();
    // 两张表各自自增，id 可以撞（都是 1）—— **种类 + id** 才是主键。
    let c = get(&conn, CardKind::Character, character).unwrap().unwrap();
    let s = get(&conn, CardKind::Style, style).unwrap().unwrap();
    assert!(c.prompt.unwrap().contains("red eyes"));
    assert!(s.prompt.unwrap().contains("moonlight"));
    assert_eq!(
        list(&conn, CardKind::Character, Some("月光"), MAX_SEARCH)
            .unwrap()
            .len(),
        1
    );
    assert_eq!(
        list(&conn, CardKind::Style, Some("月光"), MAX_SEARCH)
            .unwrap()
            .len(),
        1
    );
}

#[test]
fn 示例产物保持加入顺序_并且不能超限() {
    let conn = conn();
    let id = create(&conn, CardKind::Style, &input("赛博国风")).unwrap();
    let a = media(&conn, "a.png");
    let b = media(&conn, "b.png");
    let c = media(&conn, "c.png");

    let examples = replace_examples(&conn, CardKind::Style, id, &[c, a, b, a]).unwrap();
    assert_eq!(
        examples.iter().map(|e| e.id).collect::<Vec<_>>(),
        vec![c, a, b],
        "去重且保持顺序"
    );
    assert_eq!(examples[0].file_url, format!("/api/media/{c}/file"));
    assert_eq!(examples[0].thumb_url, format!("/api/media/{c}/thumb"));

    // 追加不会重复插入
    add_examples(&conn, CardKind::Style, id, &[b, c]).unwrap();
    assert_eq!(list_examples(&conn, CardKind::Style, id).unwrap().len(), 3);

    // 上限：报错而不是截断
    let ids: Vec<i64> = (0..=MAX_EXAMPLES)
        .map(|i| media(&conn, &format!("x{i}.png")))
        .collect();
    let err = replace_examples(&conn, CardKind::Style, id, &ids).unwrap_err();
    assert!(format!("{err:?}").contains("最多"), "{err:?}");

    // 不存在的产物 id 要如实拒绝
    let err = replace_examples(&conn, CardKind::Style, id, &[999999]).unwrap_err();
    assert!(format!("{err:?}").contains("999999"), "{err:?}");
}

#[test]
fn 删产物会从卡片示例里自动摘掉() {
    let conn = conn();
    let id = create(&conn, CardKind::Character, &input("Shinku")).unwrap();
    let a = media(&conn, "a.png");
    let b = media(&conn, "b.png");
    replace_examples(&conn, CardKind::Character, id, &[a, b]).unwrap();
    conn.execute("DELETE FROM media_assets WHERE id = ?1", params![a])
        .unwrap();
    let left = list_examples(&conn, CardKind::Character, id).unwrap();
    assert_eq!(
        left.iter().map(|e| e.id).collect::<Vec<_>>(),
        vec![b],
        "外键级联要摘掉"
    );
}

#[test]
fn 工具_正文空着就明说() {
    let state = test_state();
    let first = tool_save(
        &state,
        CardKind::Character,
        &serde_json::json!({ "name": "Shinku" }),
    )
    .unwrap();
    assert!(
        first.content.contains("已保存角色卡 #1「Shinku」（新建）"),
        "{}",
        first.content
    );
    assert!(
        first.content.contains("正面提示词:（空）"),
        "{}",
        first.content
    );
    assert!(
        first.content.contains("还空着**正面提示词**"),
        "{}",
        first.content
    );
    assert!(first.content.contains("600+ token"), "{}", first.content);

    // 第二轮补正文：负面提示词不许被抹掉
    let second = tool_save(
        &state,
        CardKind::Character,
        &serde_json::json!({
            "name": "shinku",
            "prompt": "A girl with red eyes, head to toe, layered clothing, every detail described."
        }),
    )
    .unwrap();
    assert!(
        second.content.contains("（合并更新）"),
        "{}",
        second.content
    );
    assert!(second.payload["prompt"]
        .as_str()
        .unwrap()
        .contains("head to toe"));
    assert!(!second.content.contains("还空着"), "{}", second.content);

    // 画风卡同样会提醒（文案里给出 100~200 token 的目标）
    let style = tool_save(
        &state,
        CardKind::Style,
        &serde_json::json!({ "name": "赛博国风" }),
    )
    .unwrap();
    assert!(style.content.contains("已保存画风卡"), "{}", style.content);
    assert!(style.content.contains("100~200 token"), "{}", style.content);
}

#[test]
fn 工具_save_可以顺手挂示例产物() {
    let conn = conn();
    let media_id = media(&conn, "example.png");
    let state = AppState::new(conn, ":memory:", crate::infra::testpaths::scratch("media"));

    let saved = tool_save(
        &state,
        CardKind::Style,
        &serde_json::json!({
            "name": "赛博国风",
            "prompt": "semi-thick line work, low-chroma blue-gray field, warm islands, luminous finish",
            "exampleMediaIds": [media_id]
        }),
    )
    .unwrap();
    assert_eq!(saved.payload["examples"][0]["id"], media_id);
    assert!(saved.content.contains("示例产物（1）"), "{}", saved.content);

    // 非整数项要报错，不许静默丢掉（否则 AI 以为挂上了、界面却没有）
    let err = tool_save(
        &state,
        CardKind::Style,
        &serde_json::json!({ "name": "另一张", "exampleMediaIds": [media_id, "oops"] }),
    )
    .unwrap_err();
    assert_eq!(err.code, "INVALID_ARGUMENT");
    assert!(err.message.contains("oops"), "{}", err.message);
}

#[test]
fn 工具_view_examples_把示例图交给执行器附给模型() {
    let conn = conn();
    let media_id = media(&conn, "example.png");
    // 示例要带**提示词底稿**：`view_card_examples` 得把它的 promptId 交给模型，
    // 否则 AI 只能凭画面重写一条，画风与细节都容易散（2026-12-06）。
    conn.execute(
        "INSERT INTO prompts (id, title, positive_prompt, source) \
         VALUES (7, '示例出图', 'Contemporary ink on xuan paper, three washes deep.', 'Manual')",
        [],
    )
    .unwrap();
    conn.execute(
        "UPDATE media_assets SET prompt_id = 7 WHERE id = ?1",
        params![media_id],
    )
    .unwrap();
    // 示例要能附给模型，文件必须真的在 storage 里（`resolve_media` 只认磁盘）。
    let dir = crate::infra::testpaths::scratch("cards-view-examples");
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(dir.join("example.png"), b"fake-image-bytes").unwrap();
    let state = AppState::new(conn, ":memory:", dir);

    let saved = tool_save(
        &state,
        CardKind::Style,
        &serde_json::json!({
            "name": "赛博国风",
            "prompt": "semi-thick line work, low-chroma blue-gray field",
            "exampleMediaIds": [media_id]
        }),
    )
    .unwrap();
    let card_id = saved.payload["id"].as_i64().unwrap();

    // ① 按 id：正文说明 + referenceImages（执行器据此附图）
    let out = tool_view_examples(
        &state,
        &serde_json::json!({ "kind": "style", "cardId": card_id }),
    )
    .unwrap();
    assert!(out.content.contains("画风卡"), "{}", out.content);
    assert!(
        out.content.contains(&format!("example.png（#{media_id}）")),
        "示例要用文件名在前（用户只认文件名）：{}",
        out.content
    );
    assert_eq!(out.payload["count"], 1);
    assert_eq!(out.payload["items"][0]["fileName"], "example.png");
    assert_eq!(
        out.payload["items"][0]["promptId"],
        7,
        "示例要带着生成它的提示词 id：{}",
        out.payload
    );
    assert!(
        out.content.contains("生成提示词: #7")
            && out.content.contains("search_prompts(id=7)"),
        "正文要指路到整段提示词（示例的提示词底稿）：{}",
        out.content
    );
    assert_eq!(
        out.payload["referenceImages"][0]["nodeId"],
        media_id.to_string()
    );
    assert!(out.payload["referenceImages"][0]["label"]
        .as_str()
        .unwrap()
        .contains("画风卡示例"));

    // ② 按卡名（中文 kind 也认）
    let by_name = tool_view_examples(
        &state,
        &serde_json::json!({ "kind": "画风", "name": "赛博国风" }),
    )
    .unwrap();
    assert_eq!(by_name.payload["count"], 1);

    // ③ 卡不存在 / 参数不完整：如实报错，不编造示例
    let err = tool_view_examples(
        &state,
        &serde_json::json!({ "kind": "style", "name": "没有这张" }),
    )
    .unwrap_err();
    assert_eq!(err.code, "NOT_FOUND");
    assert!(
        err.message.contains("search_style_cards"),
        "{}",
        err.message
    );
    let err = tool_view_examples(&state, &serde_json::json!({ "kind": "未知" })).unwrap_err();
    assert_eq!(err.code, "INVALID_ARGUMENT");
    let err = tool_view_examples(&state, &serde_json::json!({ "kind": "style" })).unwrap_err();
    assert_eq!(err.code, "INVALID_ARGUMENT");
}

/// 2026-11-21：对答案看不清细节时可以只附**某一张示例的局部**（`exampleId` + `region`）。
/// 裁切在 `reference_attach` 里从原图按原始分辨率做；这里要守住两件事：
/// ① 一页有多张时必须点名裁哪张（不许自己挑一张）；② `exampleId` 不裁切就没意义，要说出来。
#[test]
fn 工具_view_examples_可以只附某一张的局部() {
    let conn = conn();
    let first = media(&conn, "first.png");
    let second = media(&conn, "second.png");
    let dir = crate::infra::testpaths::scratch("cards-view-examples-crop");
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(dir.join("first.png"), b"fake-image-bytes").unwrap();
    std::fs::write(dir.join("second.png"), b"fake-image-bytes").unwrap();
    let state = AppState::new(conn, ":memory:", dir.clone());

    let saved = tool_save(
        &state,
        CardKind::Character,
        &serde_json::json!({
            "name": "Shinku",
            "prompt": "A girl with red eyes.",
            "exampleMediaIds": [first, second]
        }),
    )
    .unwrap();
    let card_id = saved.payload["id"].as_i64().unwrap();

    // ① 点名裁第一张：只附这一张的局部（不是两张整图）
    let out = tool_view_examples(
        &state,
        &serde_json::json!({
            "kind": "character", "cardId": card_id,
            "exampleId": first, "region": "0.1,0.2,0.3,0.4"
        }),
    )
    .unwrap();
    let references = out.payload["referenceImages"].as_array().unwrap();
    assert_eq!(references.len(), 1, "裁切只附那一张：{}", out.content);
    assert_eq!(references[0]["nodeId"], first.to_string());
    assert_eq!(references[0]["region"], "0.100,0.200,0.300,0.400");
    assert!(
        references[0]["label"].as_str().unwrap().contains("局部"),
        "标签要说清是局部：{}",
        references[0]["label"]
    );
    assert!(
        out.content.contains("局部") && out.content.contains("不是整张"),
        "正文要说清这次附的是局部：{}",
        out.content
    );

    // ② 一页两张、不给 exampleId：报错并列出候选（不许自己挑一张）
    let err = tool_view_examples(
        &state,
        &serde_json::json!({ "kind": "character", "cardId": card_id, "region": "0.1,0.2,0.3,0.4" }),
    )
    .unwrap_err();
    assert_eq!(err.code, "INVALID_ARGUMENT");
    assert!(
        err.message.contains(&format!("#{first}")) && err.message.contains(&format!("#{second}")),
        "要列出这一页的候选：{}",
        err.message
    );

    // ③ exampleId 不配 region：说清它只在裁切时用
    let err = tool_view_examples(
        &state,
        &serde_json::json!({ "kind": "character", "cardId": card_id, "exampleId": first }),
    )
    .unwrap_err();
    assert_eq!(err.code, "INVALID_ARGUMENT");
    assert!(err.message.contains("region"), "{}", err.message);

    // ④ 这一页只有一张时可以省 exampleId
    let only = tool_view_examples(
        &state,
        &serde_json::json!({
            "kind": "character", "cardId": card_id,
            "limit": 1, "region": "0.1,0.2,0.3,0.4"
        }),
    )
    .unwrap();
    assert_eq!(only.payload["referenceImages"].as_array().unwrap().len(), 1);

    std::fs::remove_dir_all(dir).ok();
}

#[test]
fn 工具_搜索查不到时给对下一步() {
    let state = test_state();
    let err = tool_search(
        &state,
        CardKind::Style,
        &serde_json::json!({ "query": "厚涂" }),
    )
    .unwrap_err();
    assert_eq!(err.code, "NOT_FOUND");
    assert!(err.message.contains("画风卡"), "{}", err.message);
    assert!(err.message.contains("save_style_card"), "{}", err.message);
    assert!(err.message.contains("100~200 token"), "{}", err.message);

    let err = tool_search(
        &state,
        CardKind::Character,
        &serde_json::json!({ "query": "shinku" }),
    )
    .unwrap_err();
    assert!(
        err.message.contains("save_character_card"),
        "{}",
        err.message
    );
    assert!(err.message.contains("danbooru_lookup"), "{}", err.message);
}

#[test]
fn 正文形状把正文与示例都画出来() {
    let conn = conn();
    let id = create(&conn, CardKind::Character, &input("Shinku")).unwrap();
    let sample = media(&conn, "sample.png");
    replace_examples(&conn, CardKind::Character, id, &[sample]).unwrap();
    let card = get(&conn, CardKind::Character, id).unwrap().unwrap();
    let text = render_card(CardKind::Character, &card);
    assert!(text.contains("#1「Shinku」（角色卡）"), "{text}");
    assert!(text.contains("正面提示词: A quiet girl"), "{text}");
    assert!(text.contains("负面提示词: blurry, low quality"), "{text}");
    assert!(
        text.contains(&format!("示例产物（1）: sample.png（#{sample}）")),
        "示例要用文件名在前（用户只认文件名）：{text}"
    );
    assert!(!text.contains("tag"), "卡片正文不许再出现 tag 版：{text}");

    let empty = CardDto {
        id: 2,
        name: "空的".into(),
        prompt: None,
        negative: None,
        created_at: None,
        updated_at: None,
        examples: Vec::new(),
    };
    let text = render_card(CardKind::Style, &empty);
    assert!(text.contains("正面提示词:（空）"), "{text}");
    assert!(text.contains("示例产物:（无）"), "{text}");
}

#[test]
fn 直接建同名卡是_400_那一档而不是_500() {
    let conn = conn();
    create(&conn, CardKind::Style, &input("赛博国风")).unwrap();
    let err = create(&conn, CardKind::Style, &input("赛博国风")).unwrap_err();
    assert!(
        matches!(err, WriteError::Conflict(_)),
        "同名的 POST 要能被界面理解成 400：{err:?}"
    );
    let message = format!("{err:?}");
    assert!(message.contains("同名画风卡已经存在"), "{message}");
}

#[test]
fn 删除与不存在的行为() {
    let conn = conn();
    let id = create(&conn, CardKind::Character, &input("Shinku")).unwrap();
    assert!(delete(&conn, CardKind::Character, id).unwrap());
    assert!(
        !delete(&conn, CardKind::Character, id).unwrap(),
        "删第二次要如实说没删到"
    );
    assert!(get(&conn, CardKind::Character, id).unwrap().is_none());
    assert!(!update(&conn, CardKind::Character, id, &input("Shinku")).unwrap());
}

// ---------------------------------------------------------------------------
//  按名字找卡（2026-11-20：中文名查到 v1、看不见英文名建的 v2 / v3）
// ---------------------------------------------------------------------------

#[test]
fn 名字片段按中英文与版本号切() {
    assert_eq!(
        name_tokens("御崎澪（Misaki Mio）"),
        vec!["御崎澪", "misaki", "mio"]
    );
    assert_eq!(name_tokens("Misaki Mio v3"), vec!["misaki", "mio"]);
    assert!(
        name_tokens("DeepSeek娘——Q 版大肥鱼")
            .iter()
            .any(|t| t == "deepseek"),
        "拉丁片段与汉字要分开切：{:?}",
        name_tokens("DeepSeek娘——Q 版大肥鱼")
    );
}

/// 用户嘴里说的是「御崎澪」，卡名是「御崎澪（Misaki Mio）」：必须对得上。
#[test]
fn 工具_view_examples_按部分卡名也能找到那张卡() {
    let conn = conn();
    let id = create(&conn, CardKind::Character, &input("御崎澪（Misaki Mio）")).unwrap();
    let state = AppState::new(
        conn,
        ":memory:",
        crate::infra::testpaths::scratch("cards-partial-name"),
    );
    let out = tool_view_examples(
        &state,
        &serde_json::json!({ "kind": "character", "name": "御崎澪" }),
    )
    .unwrap();
    assert_eq!(out.payload["card"]["id"], id, "{}", out.content);
}

/// 名字对上多张：如实报多张，并把每张的 id 摆出来让模型挑，不许自己挑一张糊弄过去。
#[test]
fn 工具_view_examples_名字对上多张时给候选而不是乱选一张() {
    let conn = conn();
    let v1 = create(&conn, CardKind::Character, &input("御崎澪（Misaki Mio）")).unwrap();
    let v2 = create(&conn, CardKind::Character, &input("Misaki Mio v2")).unwrap();
    let v3 = create(&conn, CardKind::Character, &input("Misaki Mio v3")).unwrap();
    let state = AppState::new(
        conn,
        ":memory:",
        crate::infra::testpaths::scratch("cards-ambiguous-name"),
    );
    let err = tool_view_examples(
        &state,
        &serde_json::json!({ "kind": "character", "name": "Misaki Mio" }),
    )
    .unwrap_err();
    assert_eq!(err.code, "INVALID_ARGUMENT");
    for id in [v1, v2, v3] {
        assert!(
            err.message.contains(&format!("#{id}")),
            "候选里要有 #{id}：{}",
            err.message
        );
    }
    assert!(err.message.contains("cardId"), "{}", err.message);
}

/// 搜中文名只命中 v1 时，必须把英文名建的 v2 / v3 一起摆出来（附它们的示例文件名）。
#[test]
fn 搜索命中一张时把同一个人物的其它版本卡也列出来() {
    let conn = conn();
    let sample = media(&conn, "test_01715_.png");
    let v1 = create(&conn, CardKind::Character, &input("御崎澪（Misaki Mio）")).unwrap();
    replace_examples(&conn, CardKind::Character, v1, &[sample]).unwrap();
    let v3 = create(&conn, CardKind::Character, &input("Misaki Mio v3")).unwrap();
    let v3_sample = media(&conn, "test_01745_.png");
    replace_examples(&conn, CardKind::Character, v3, &[v3_sample]).unwrap();
    let state = AppState::new(
        conn,
        ":memory:",
        crate::infra::testpaths::scratch("cards-siblings-search"),
    );

    let out = tool_search(
        &state,
        CardKind::Character,
        &serde_json::json!({ "query": "御崎澪" }),
    )
    .unwrap();
    assert_eq!(out.payload["count"], 1, "中文名只命中 v1：{}", out.content);
    assert!(
        out.content.contains(&format!("#{v3}「Misaki Mio v3」")),
        "同一个人物的 v3 卡要出现在搜索结果里：{}",
        out.content
    );
    assert!(
        out.content.contains("test_01745_.png"),
        "示例文件名要一起给，不然模型还要再查一轮：{}",
        out.content
    );
    assert_eq!(out.payload["related"][0]["id"], v3);
}

/// 这张卡没有示例时，回答里要给出**兄弟卡**的示例 —— 否则模型会对用户说"本机没有参考图"。
#[test]
fn 这张卡没示例时把兄弟卡的示例也说出来() {
    let conn = conn();
    let blank = create(&conn, CardKind::Character, &input("御崎澪（Misaki Mio）")).unwrap();
    let v3 = create(&conn, CardKind::Character, &input("Misaki Mio v3")).unwrap();
    let sample = media(&conn, "test_01745_.png");
    replace_examples(&conn, CardKind::Character, v3, &[sample]).unwrap();
    let state = AppState::new(
        conn,
        ":memory:",
        crate::infra::testpaths::scratch("cards-siblings-empty"),
    );

    let out = tool_view_examples(
        &state,
        &serde_json::json!({ "kind": "character", "cardId": blank }),
    )
    .unwrap();
    assert!(out.content.contains("还没有挂示例图"), "{}", out.content);
    assert!(
        out.content.contains("同一个人物还有这些卡"),
        "{}",
        out.content
    );
    assert!(out.content.contains("test_01745_.png"), "{}", out.content);
}

/// 一张都对不上时，名字沾边的卡要列出来，模型据此换 cardId 就行。
#[test]
fn 找不到卡时列出名字相近的() {
    let conn = conn();
    create(&conn, CardKind::Character, &input("御崎澪（Misaki Mio）")).unwrap();
    let state = AppState::new(
        conn,
        ":memory:",
        crate::infra::testpaths::scratch("cards-near-name"),
    );
    let err = tool_view_examples(
        &state,
        &serde_json::json!({ "kind": "character", "name": "御崎澪 v9" }),
    )
    .unwrap_err();
    assert_eq!(err.code, "NOT_FOUND");
    assert!(
        err.message.contains("Misaki Mio"),
        "名字相近的卡要摆出来：{}",
        err.message
    );
}

/// **默认只回 5 张时，必须写明本机一共几张**（2026-12-05 用户报）。
///
/// 现场：AI 生成提示词前查了 `search_style_cards`，拿到默认的 5 条（其中 3 条是水墨），
/// 就当成"用户库里的全部画风卡"，顺手把水墨定成了这次的方向 —— 用户的原话是
/// "谁问你用水墨了？"。判据只有一条：**返回里的条数不许被读成总数**，
/// 所以正文第一句与 json 的 `total` 都必须是库里真实的总数。
#[test]
fn 工具_搜索只列一部分时写明本机一共几张() {
    let conn = conn();
    // 12 张画风卡，标题各不相同（免得被当成同名合并）
    for i in 0..12 {
        create(&conn, CardKind::Style, &input(&format!("画风{i}"))).unwrap();
    }
    let state = AppState::new(
        conn,
        ":memory:",
        crate::infra::testpaths::scratch("cards-total"),
    );

    let out = tool_search(&state, CardKind::Style, &serde_json::json!({})).unwrap();
    // ① 默认 3 条（2026-12-20 从 5 收紧），但正文要说清"一共 12 张、还有 9 张没列"
    assert_eq!(out.payload["count"], 3, "默认只回 3 条");
    assert_eq!(out.payload["total"], 12, "{}", out.payload);
    assert_eq!(out.payload["returned"], 3, "{}", out.payload);
    assert_eq!(out.payload["hasMore"], true, "{}", out.payload);
    assert!(
        out.content.contains("本机一共有 12 张"),
        "正文第一句就要给出总数：{}",
        out.content
    );
    assert!(
        out.content.contains("还有 9 张这次没列出来"),
        "少了这句，模型会把这一页当全集：{}",
        out.content
    );
    assert!(
        out.content.contains("别把这几张当成本机的全部卡片"),
        "{}",
        out.content
    );

    // ② 列全了就说"全部列出来了"（不许反过来让模型以为还有没列完的）
    let all = tool_search(
        &state,
        CardKind::Style,
        &serde_json::json!({ "limit": 20 }),
    )
    .unwrap();
    assert_eq!(all.payload["total"], 12, "{}", all.payload);
    assert_eq!(all.payload["hasMore"], false, "{}", all.payload);
    assert!(
        all.content.contains("这次全部列出来了"),
        "{}",
        all.content
    );
    assert!(!all.content.contains("没列出来"), "{}", all.content);

    // ③ 搜不到时也要给出库里的总数：否则模型会说"你库里没有这张卡"
    let err = tool_search(
        &state,
        CardKind::Style,
        &serde_json::json!({ "query": "水墨" }),
    )
    .unwrap_err();
    assert_eq!(err.code, "NOT_FOUND");
    assert!(
        err.message.contains("库里共 12 张"),
        "没命中 ≠ 库里没有：{}",
        err.message
    );
}
