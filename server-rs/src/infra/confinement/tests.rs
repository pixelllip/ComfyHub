//! `confinement` 的单元测试（主体代码在 [`confinement`](super) —— 与主体分离）。
//!
//! `use super::*;` 照旧：子模块能看见父模块的私有项，所以用例一行都不用改。

use super::*;

use crate::infra::testpaths::scratch;

#[test]
fn 探到写不进就如实报_且把系统错误原样带出去() {
    let good = Path::new("C:/good");
    let bad = Path::new("D:/bad");
    let report = probe(
        &[("产物目录", Some(good)), ("ComfyUI 工作区", Some(bad))],
        &|p| {
            if p == good {
                Ok(())
            } else {
                Err("PermissionDenied（os error 5）".to_string())
            }
        },
    );
    assert!(report.restricted);
    // ⚠ 错误原因必须在里面：只报"哪个目录"不报"报什么错"，
    // 就会重演 2026-09-28 那次"现象对、结论错"（当时把 Err 吞成了 false）。
    assert_eq!(
        report.blocked_paths,
        vec!["ComfyUI 工作区 D:/bad（PermissionDenied（os error 5））".to_string()]
    );
    assert_eq!(
        report.checked_paths.len(),
        2,
        "探过几处要如实说，否则看不出覆盖没覆盖全"
    );
}

#[test]
fn 没配的目录跳过_不算受限() {
    // 传 `None` = "没配"，不是"写不进" —— 混进受限里会误导成另一个毛病
    let report = probe(&[("ComfyUI 工作区", None)], &|_| Err("x".into()));
    assert!(!report.restricted, "{:?}", report);
    assert!(report.checked_paths.is_empty());
    assert_eq!(report.summary(), "正常（探过 0 处）");
}

/// 2026-12-11 现场：`e2e-capture-test` 被打断后留在库里的 `outputDir` 指向一个已被删掉的
/// 测试目录，后端每次启动都说"本进程用了低完整性（Low IL）令牌"，而令牌其实是 Medium。
///
/// 判据：**目录不存在不是受限**，要进「跳过」那一栏把原因说出来 —— 探针没覆盖到的东西
/// 不能假装覆盖了，也不能换一个说法（Low IL）去解释另一个毛病。
#[test]
fn 目录不存在不算受限_只进跳过那一栏() {
    // ⚠ 判据按**系统错误码**认：`os error 2 目录不存在` 与
    //   `entitynotfound（os error 0）` 是这台上真正出现过的两种写法（后者是旧文案，
    //   曾原样印在横幅上）—— 两种都必须落到「跳过」，不许说成 Low 令牌。
    for reason in ["os error 2 目录不存在", "目录不存在"] {
        let report = probe(&[("产物目录", Some(Path::new("D:/没有这个目录")))], &|_| {
            Err(reason.to_string())
        });
        assert!(!report.restricted, "{reason} 与令牌无关：{:?}", report);
        assert!(report.blocked_paths.is_empty(), "{reason}");
        assert_eq!(
            report.skipped_paths,
            vec![format!("产物目录 D:/没有这个目录（{reason}）")]
        );
        assert_eq!(report.checked_paths.len(), 1, "探过还是要如实数");
        assert_eq!(
            report.summary(),
            "正常（探过 1 处；1 处没探成，不是令牌的问题）"
        );
    }
}

#[test]
fn 路径落在文件上也不算受限() {
    for reason in ["os error 267 路径的一部分不是目录", "os error 53 网络路径没找到"] {
        let report = probe(&[("产物目录", Some(Path::new("D:/x")))], &|_| {
            Err(reason.to_string())
        });
        assert!(!report.restricted, "{reason}：{:?}", report);
        assert_eq!(report.skipped_paths.len(), 1, "{reason}");
    }
}

#[test]
fn 真正的权限错误照样算受限() {
    // os error 5 才是 Low 写不了 Medium 的样子 —— 别为了压掉误报把真受限也放过去
    let report = probe(&[("产物目录", Some(Path::new("D:/x")))], &|_| {
        Err("os error 5 拒绝访问".to_string())
    });
    assert!(report.restricted, "{:?}", report);
    assert_eq!(report.blocked_paths.len(), 1);
    assert!(report.skipped_paths.is_empty());
    assert_eq!(
        report.summary(),
        "受限（写不进 产物目录 D:/x（os error 5 拒绝访问））"
    );
}

#[test]
fn 全都写得进就不受限() {
    let report = probe(&[("产物目录", Some(Path::new("C:/x")))], &|_| Ok(()));
    assert!(!report.restricted);
    assert_eq!(report.summary(), "正常（探过 1 处）");
}

#[test]
fn 留证与清证_并且只认当前后端() {
    let root = scratch("marker");
    let restricted = Report {
        restricted: true,
        blocked_paths: vec!["ComfyUI 工作区 D:\\x".to_string()],
        checked_paths: vec!["产物目录 D:\\o".to_string()],
        skipped_paths: Vec::new(),
    };
    assert!(apply(&root, &restricted, 4242).is_some());
    assert!(path(&root).is_file());
    assert_eq!(read(&root).unwrap().blocked_paths, restricted.blocked_paths);

    // 别的后端来读：旧标记无权代表现状
    assert!(belongs_to(&root, 999).is_none());
    assert!(belongs_to(&root, 4242).unwrap().restricted);

    // 探到正常 → 立即清除（不能让过期标记持续显示）
    assert!(apply(&root, &Report::default(), 4242).is_none());
    assert!(!path(&root).exists());
    assert!(read(&root).is_none());

    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn 坏文件与缺文件都回_none_而不是崩() {
    let root = scratch("broken");
    assert!(read(&root).is_none());
    assert!(belongs_to(&root, 1).is_none());
    std::fs::create_dir_all(root.join(crate::web::api_port_file::RUN_DIR)).unwrap();
    std::fs::write(path(&root), "{ 半截 JSON").unwrap();
    assert!(read(&root).is_none());
    // 写出了但 `restricted: false` 的也要当"没受限"
    std::fs::write(path(&root), r#"{"restricted":false,"pid":1}"#).unwrap();
    assert!(read(&root).is_none());
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn 真探一次_项目内的临时目录一定写得进() {
    // `probe_dir` 本身不许依赖"这台机器的项目外目录可不可写"，
    // 所以只断言项目内这一条 —— 它正是受限会话里仍然成立的那一半。
    let root = scratch("real");
    assert!(dir_writable(&root));
    probe_dir(&root).expect("项目内一定写得进");
    // 不存在的目录：NotFound + 人话原因，不是"写不进"
    let missing = root.join("不存在");
    let err = probe_dir(&missing).unwrap_err();
    assert_eq!(err.kind(), std::io::ErrorKind::NotFound);
    assert!(err.to_string().contains("目录不存在"), "{}", err);

    // ⚠ **不依赖这台机器哪个目录不可写**（那正是本模块存在的理由）。
    // 用一个同名**目录**占住探针名，`create_new` 必然撞上真实的系统错误
    // （Windows 上"在目录的位置建文件"回 ERROR_ACCESS_DENIED）。
    // 这样"OS 错误被原样带出去"这条就能在**任何**机器上钉住。
    let blocker = root.join(format!(".comfyhub-write-probe-{}", std::process::id()));
    std::fs::create_dir(&blocker).unwrap();
    let denied = probe_dir(&root).unwrap_err();
    assert_eq!(
        denied.raw_os_error(),
        Some(5),
        "要拿到系统的原始错误码：{denied}"
    );
    assert!(
        format!("{denied}").contains("os error 5"),
        "系统错误要带 os error：{denied}"
    );
    std::fs::remove_dir(&blocker).unwrap();
    assert!(dir_writable(&root), "占位去掉后要恢复写得进");
    let _ = std::fs::remove_dir_all(root);
}

/// `Blocker::of` 是"这是令牌的问题，还是路径的问题"的**唯一**判据（`refresh` 与导出共用）。
///
/// 判据必须落在真实的系统错误上，而不是"反正探不成"：目录不存在 → `Absent`
/// （不是低完整性令牌），同名目录占住探针名 → `Denied`（真的是写不进）。
#[test]
fn 写不进与没这个东西要分开判() {
    let root = scratch("blocker");
    assert_eq!(Blocker::of(&root), Blocker::None);
    assert_eq!(
        Blocker::of(&root.join("不存在").join("更深")),
        Blocker::Absent,
        "目录不存在不是 Low 令牌，别拿它去说「受限」"
    );

    // 同名**目录**占住探针名：`create_new` 必然撞上真实的系统错误（Windows 上是 os error 5）
    let blocker = root.join(format!(".comfyhub-write-probe-{}", std::process::id()));
    std::fs::create_dir(&blocker).unwrap();
    assert_eq!(Blocker::of(&root), Blocker::Denied);
    std::fs::remove_dir(&blocker).unwrap();
    assert_eq!(Blocker::of(&root), Blocker::None);
    let _ = std::fs::remove_dir_all(root);
}

/// 界面上那份 JSON（`GET /api/system/confinement`）：**判据与结论一起给**。
///
/// 只说明"受限"无法自查，说明"后端映像位于工作区内"即可自行核对 ——
/// 2026-09-28 那批现场描述就是这么被写歪的（现象对、结论错）。
#[test]
fn 界面那份结论要带判据与修法() {
    let root = scratch("describe");
    let conn = crate::infra::db::open_memory().unwrap();
    let schema = std::fs::read_to_string(
        Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("..")
            .join("db")
            .join("schema.sqlite.sql"),
    )
    .expect("读得到真 schema");
    conn.execute_batch(&schema).expect("建 schema");
    let state = crate::web::routes::AppState::new(
        conn,
        root.to_string_lossy().as_ref(),
        root.join("media"),
    );
    crate::comfy::capture::save_capture_config(
        &state,
        crate::comfy::capture::CaptureConfig {
            output_dir: Some(root.join("output").display().to_string()),
            ..Default::default()
        },
    )
    .expect("存捕获配置");
    std::fs::create_dir_all(root.join("output")).unwrap();

    // ⚠ **不断言 restricted 的取值**：`resolve_workspace` 在本机是能探到真的 ComfyUI 的，
    //   那份目录在本会话（映像在工作区内的测试二进制）恰好写不进去 → 结论是 true。
    //   "这台机器哪个目录可写"是环境属性，不是被测行为（AGENTS §12 纪律）。
    let json = describe(&state);
    let restricted = json["restricted"].as_bool().expect("restricted 必须是布尔");
    assert!(json["blockedPaths"].is_array());
    assert!(json["checkedPaths"].is_array());
    // 「跳过」那一栏必须露出来：探不成的那几处原因要说给人看
    assert!(
        json["skippedPaths"].is_array(),
        "没探成的目录要单独一栏，不能悄悄消失"
    );
    assert_eq!(
        json["remedy"].is_null(),
        !restricted,
        "修法只在真受限时给（不受限时那行是噪音）"
    );
    // 判据那一半：映像路径与"它在不在自己的运行根目录里"
    assert!(json["serverImage"].is_string(), "要说清后端映像在哪儿");
    assert!(json["imageInsideProjectRoot"].is_boolean());
    assert_eq!(json["pid"], serde_json::json!(std::process::id()));
    assert!(!json["summary"].as_str().unwrap().is_empty());
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn 修法文案指向发布包而不是让用户改_acl() {
    let text = remedy_text();
    assert!(
        text.contains("pack-release.ps1"),
        "要给出真正管用的那一步：{text}"
    );
    assert!(
        text.contains("COMFYHUB_SERVER_EXE"),
        "已有工作区外的产物时也要有路：{text}"
    );
    for wrong in ["权限", "ACL", "换个终端", "双击 ComfyUI"] {
        assert!(!text.contains(wrong), "别再说错的处方（{wrong}）：{text}");
    }
}
