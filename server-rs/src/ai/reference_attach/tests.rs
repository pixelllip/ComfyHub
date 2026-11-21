//! `reference_attach` 的单元测试：只喂临时目录里的真图，不碰 ComfyUI、不出网。

use super::*;
use crate::infra::testpaths;
use serde_json::json;

fn write_png(dir: &Path, name: &str, width: u32, height: u32) -> String {
    let path = dir.join(name);
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent).unwrap();
    }
    let image = image::RgbImage::from_pixel(width, height, image::Rgb([30, 60, 90]));
    image.save(&path).unwrap();
    path.to_string_lossy().to_string()
}

fn refs(entries: Vec<Value>) -> Value {
    json!({ "referenceImages": entries })
}

fn entry(node: &str, file: &str, path: &str, exists: bool) -> Value {
    json!({ "nodeId": node, "file": file, "path": path, "exists": exists })
}

fn crop_entry(node: &str, file: &str, path: &str, region: &str) -> Value {
    let mut value = entry(node, file, path, true);
    value["region"] = json!(region);
    value
}

#[test]
fn 大图缩到_1024_长边且正文写明原始分辨率() {
    let root = testpaths::scratch("ref-attach-big");
    let path = write_png(&root, "ref.png", 1600, 900);
    let result = refs(vec![entry("42", "ref.png", &path, true)]);

    let mut budget = Budget::default();
    let mut already = HashSet::new();
    let batch = plan(&result, true, &mut budget, &mut already).expect("能看图就该附上");
    assert_eq!(batch.images.len(), 1);
    assert_eq!(batch.images[0].mime_type, "image/jpeg");
    assert!(
        batch.images[0].base64.starts_with("/9j/"),
        "base64 应该是一张 JPEG"
    );
    assert!(batch.text.contains("原图 1600×900"), "{}", batch.text);
    assert!(batch.text.contains("1024×576"), "{}", batch.text);
    assert!(batch.text.contains("等比缩图"), "{}", batch.text);
    // 文件名在前（用户只认它），"节点 42 / 产物 #N"只是补充说明。
    assert!(
        batch.text.contains("- ref.png（节点 42）"),
        "附图的正文要以文件名开头：{}",
        batch.text
    );
    assert_eq!(budget.attached(), 1);

    // 同一张路径不重复占上下文（模型可能拿不同参数再 load 一次）
    assert!(plan(&result, true, &mut budget, &mut already).is_none());
    testpaths::cleanup(&root);
}

#[test]
fn 小图原尺寸附上并照写分辨率() {
    let root = testpaths::scratch("ref-attach-small");
    let path = write_png(&root, "small.png", 320, 200);
    let result = refs(vec![entry("7", "small.png", &path, true)]);
    let batch = plan(&result, true, &mut Budget::default(), &mut HashSet::new()).unwrap();
    assert_eq!(batch.images.len(), 1);
    assert!(batch.text.contains("原图 320×200"), "{}", batch.text);
    assert!(batch.text.contains("原尺寸附上"), "{}", batch.text);
    testpaths::cleanup(&root);
}

#[test]
fn 模型不收图或协议不支持就一张都不发() {
    let root = testpaths::scratch("ref-attach-capability");
    let path = write_png(&root, "ref.png", 64, 64);
    let result = refs(vec![entry("1", "ref.png", &path, true)]);
    assert!(plan(&result, false, &mut Budget::default(), &mut HashSet::new()).is_none());
    // 判据本身：模型声明了图片 + 适配器实现了 inline_base64 才叫"能收图"
    assert!(supports_images(true, "openai-completions"));
    assert!(supports_images(true, "anthropic-messages"));
    assert!(!supports_images(false, "openai-completions"));
    assert!(!supports_images(true, "unknown-wire"));
    testpaths::cleanup(&root);
}

#[test]
fn 文件不在时跳过但要写进没附上的那一句() {
    let root = testpaths::scratch("ref-attach-missing");
    let path = write_png(&root, "ok.png", 64, 64);
    let result = refs(vec![
        entry("1", "gone.png", "", false),
        entry("2", "ok.png", &path, true),
    ]);
    let batch = plan(&result, true, &mut Budget::default(), &mut HashSet::new()).unwrap();
    assert_eq!(batch.images.len(), 1);
    assert!(batch.text.contains("没附上的"), "{}", batch.text);
    assert!(batch.text.contains("gone.png"), "{}", batch.text);
    // 落库清单**只记真的附上了的那几条**：没通过准入的图不能变成"重试时再附一次"
    assert_eq!(batch.entries.len(), 1);
    assert_eq!(batch.entries[0]["path"], path.as_str());
    testpaths::cleanup(&root);
}

#[test]
fn 每批最多四张_每轮最多六张() {
    let root = testpaths::scratch("ref-attach-budget");
    let mut entries: Vec<Value> = Vec::new();
    for index in 0..5 {
        let path = write_png(&root, &format!("r{index}.png"), 80, 60);
        entries.push(entry(
            &index.to_string(),
            &format!("r{index}.png"),
            &path,
            true,
        ));
    }
    let result = refs(entries);
    let mut budget = Budget::default();
    let mut already = HashSet::new();
    let first = plan(&result, true, &mut budget, &mut already).unwrap();
    assert_eq!(
        first.images.len(),
        MAX_PER_RESULT,
        "单次结果最多 {MAX_PER_RESULT} 张"
    );
    assert_eq!(budget.attached(), MAX_PER_RESULT);

    // 换一批新图：这次 Run 的总额度只剩两张
    let mut more: Vec<Value> = Vec::new();
    for index in 5..9 {
        let path = write_png(&root, &format!("r{index}.png"), 80, 60);
        more.push(entry(
            &index.to_string(),
            &format!("r{index}.png"),
            &path,
            true,
        ));
    }
    let second = plan(&refs(more), true, &mut budget, &mut already).unwrap();
    assert_eq!(second.images.len(), MAX_PER_RUN - MAX_PER_RESULT);
    assert_eq!(budget.attached(), MAX_PER_RUN);
    // 到顶之后一张都不给
    let third = write_png(&root, "last.png", 80, 60);
    assert!(plan(
        &refs(vec![entry("99", "last.png", &third, true)]),
        true,
        &mut budget,
        &mut already
    )
    .is_none());
    testpaths::cleanup(&root);
}

/// 2026-11-21：缩到 1024 的整图里，原图上只占一小块的元素只剩几十像素。带 `region`
/// 时要从**原文件按原始分辨率**裁那一块 —— 裁出来的那一块自己吃满 1024 长边。
#[test]
fn 局部裁切从原图按原始分辨率裁那一块() {
    let root = testpaths::scratch("ref-attach-crop");
    let path = write_png(&root, "big.png", 1600, 900);
    let result = refs(vec![crop_entry(
        "12",
        "big.png",
        &path,
        "0.25,0.5,0.25,0.25",
    )]);

    let mut budget = Budget::default();
    let batch = plan(&result, true, &mut budget, &mut HashSet::new()).expect("局部要能附上");
    assert_eq!(batch.images.len(), 1);
    // 1600×900 上裁 x=25%、y=50%、宽高各 25% → 原图像素 (400,450) 起 400×225
    assert!(
        batch.text.contains("局部 x,y,w,h=0.250,0.500,0.250,0.250"),
        "{}",
        batch.text
    );
    assert!(batch.text.contains("原图像素 400×225"), "{}", batch.text);
    assert!(
        batch.text.contains("400×225 的局部原尺寸"),
        "小图不放大，按原尺寸附：{}",
        batch.text
    );
    // 原始分辨率照样要告诉模型（它据此判断"这块占全图多大"）
    assert!(batch.text.contains("原图 1600×900"), "{}", batch.text);
    // 裁切**不占**整图的额度，自己那份记在 crops 上
    assert_eq!(budget.crops(), 1);
    assert_eq!(budget.attached(), 0, "裁切不该挤掉看清整张的额度");
    testpaths::cleanup(&root);
}

/// 同一张图裁两个不同的位置 = 两张不同的图，都要能看到；同一块再要一次不重复占上下文。
#[test]
fn 同一张图的不同局部都要能看到() {
    let root = testpaths::scratch("ref-attach-crop-dedupe");
    let path = write_png(&root, "big.png", 1600, 900);
    let mut budget = Budget::default();
    let mut already = HashSet::new();

    // 先看整张
    let whole = plan(
        &refs(vec![entry("12", "big.png", &path, true)]),
        true,
        &mut budget,
        &mut already,
    )
    .expect("整张要能附上");
    assert_eq!(whole.images.len(), 1);

    // 再裁一块：路径相同、框不同 → 仍然是新的一张
    let crop = plan(
        &refs(vec![crop_entry("12", "big.png", &path, "0.1,0.1,0.2,0.2")]),
        true,
        &mut budget,
        &mut already,
    )
    .expect("同一张图的局部要能再附一次");
    assert_eq!(crop.images.len(), 1);

    // 同一块再要一次：不重复
    assert!(plan(
        &refs(vec![crop_entry("12", "big.png", &path, "0.1,0.1,0.2,0.2")]),
        true,
        &mut budget,
        &mut already,
    )
    .is_none());
    testpaths::cleanup(&root);
}

/// 框写错（不是 4 个 0~1 的数）→ 写进"没附上的"，**绝不退回整张图**：
/// 显示的局部与模型以为的局部不一致，比直接报错更难排查。
#[test]
fn 局部框写错就不附也不退回整张图() {
    let root = testpaths::scratch("ref-attach-crop-bad-region");
    let path = write_png(&root, "big.png", 1600, 900);
    let result = refs(vec![
        crop_entry("12", "big.png", &path, "左半边"),
        crop_entry("12", "big.png", &path, "0.1,0.1,0.2,0.2"),
    ]);
    let batch = plan(&result, true, &mut Budget::default(), &mut HashSet::new())
        .expect("另一条合法的局部要能附上");
    assert_eq!(batch.images.len(), 1);
    assert!(batch.text.contains("没附上的"), "{}", batch.text);
    assert!(
        batch.text.contains("不是 4 个 0~1 的数"),
        "要说清框该怎么写：{}",
        batch.text
    );
    assert_eq!(
        batch.entries.len(),
        1,
        "写错框的那条不能变成\"附过\"（重试时会重复裁）"
    );
    testpaths::cleanup(&root);
}

/// 裁切有自己的每 Run 预算：到顶之后再裁不附，但**整图额度还在**（两件事互不侵占）。
#[test]
fn 裁切有单独预算不挤占整图额度() {
    let root = testpaths::scratch("ref-attach-crop-budget");
    let path = write_png(&root, "big.png", 1600, 900);
    let mut budget = Budget::default();
    let mut already = HashSet::new();
    let regions = [
        "0.0,0.0,0.2,0.2",
        "0.2,0.0,0.2,0.2",
        "0.4,0.0,0.2,0.2",
        "0.6,0.0,0.2,0.2",
    ];

    for (index, region) in regions.iter().enumerate() {
        let batch = plan(
            &refs(vec![crop_entry(
                &index.to_string(),
                "big.png",
                &path,
                region,
            )]),
            true,
            &mut budget,
            &mut already,
        )
        .expect("预算之内都要附上");
        assert_eq!(batch.images.len(), 1);
    }
    assert_eq!(budget.crops(), MAX_CROPS_PER_RUN);

    // 到顶之后再裁：不附（不静默 —— 调用方会拿到"已达上限"那句）
    assert!(plan(
        &refs(vec![crop_entry("9", "big.png", &path, "0.8,0.0,0.2,0.2")]),
        true,
        &mut budget,
        &mut already,
    )
    .is_none());

    // 整图额度不受裁切影响
    let whole = plan(
        &refs(vec![entry("12", "big.png", &path, true)]),
        true,
        &mut budget,
        &mut already,
    )
    .expect("裁满之后整图照样要能看");
    assert_eq!(whole.images.len(), 1);
    assert_eq!(budget.attached(), 1);
    testpaths::cleanup(&root);
}
