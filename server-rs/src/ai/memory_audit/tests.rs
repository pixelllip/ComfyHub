//! `memory_audit` 的单元测试：认指针 + 真去库里核对。

use super::*;

fn scratch_state(tag: &str) -> crate::web::routes::AppState {
    let dir = crate::infra::testpaths::scratch(tag);
    std::fs::create_dir_all(dir.join("media")).unwrap();
    let conn = crate::infra::db::open_memory().unwrap();
    let schema = std::fs::read_to_string(
        std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("..")
            .join("db")
            .join("schema.sqlite.sql"),
    )
    .unwrap();
    conn.execute_batch(&schema).unwrap();
    crate::web::routes::AppState::new(conn, ":memory:", dir.join("media"))
}

#[test]
fn 证据里认得产物_id_promptid_runkey_与文件名() {
    let evidence = "moss_comic_apartment_v3_00001.png (#3434, promptId 3458, \
                    runKey bfd68fce-a427-4b6f-af8e-8d017ae2b99d, 2026-12-22)";
    let refs = evidence_refs(evidence);
    assert_eq!(refs.media_ids, vec![3434]);
    assert_eq!(refs.prompt_ids, vec![3458]);
    assert_eq!(
        refs.run_keys,
        vec!["bfd68fce-a427-4b6f-af8e-8d017ae2b99d".to_string()]
    );
    assert_eq!(
        refs.file_names,
        vec!["moss_comic_apartment_v3_00001.png".to_string()]
    );

    // `seed` 与日期不算可核对的指针。
    assert!(evidence_refs("seed 20261205, 2026-12-22").is_empty());
    // `promptId=3458` / 裸 uuid 也认。
    let refs = evidence_refs("promptId=3458 bfd68fce-a427-4b6f-af8e-8d017ae2b99d");
    assert_eq!(refs.prompt_ids, vec![3458]);
    assert_eq!(refs.run_keys.len(), 1);
}

fn seed_run(state: &crate::web::routes::AppState) {
    state
        .with(|conn| {
            conn.execute(
                "INSERT INTO prompts (id, positive_prompt) VALUES (3458, 'x')",
                [],
            )?;
            conn.execute(
                "INSERT INTO media_assets (id, prompt_id, kind, original_name, stored_name) \
                 VALUES (3434, 3458, 'IMAGE', 'moss_comic_apartment_v3_00001.png', 'stored.png')",
                [],
            )?;
            conn.execute(
                "INSERT INTO capture_runs (run_key, prompt_id) \
                 VALUES ('bfd68fce-a427-4b6f-af8e-8d017ae2b99d', 3458)",
                [],
            )?;
            Ok(())
        })
        .unwrap();
}

#[test]
fn 实测证据都在库里且对得上的才通过() {
    let state = scratch_state("memory-audit-ok");
    seed_run(&state);

    let evidence = "moss_comic_apartment_v3_00001.png (#3434, promptId 3458, \
                    runKey bfd68fce-a427-4b6f-af8e-8d017ae2b99d)";
    assert!(verify_measured_evidence(&state, evidence).is_ok());
    // 只给一个能查到的指针也够。
    assert!(verify_measured_evidence(&state, "#3434").is_ok());
    assert!(verify_measured_evidence(&state, "promptId 3458").is_ok());
}

#[test]
fn 查不到_过期_对不上的证据都拒写() {
    let state = scratch_state("memory-audit-bad");
    seed_run(&state);

    // 没有可核对的指针。
    let error = verify_measured_evidence(&state, "seed 20261205, 2026-12-22").unwrap_err();
    assert_eq!(error.code, "MEMORY_EVIDENCE_UNVERIFIABLE");

    // 库里没有这个 id。
    let error = verify_measured_evidence(&state, "#999999").unwrap_err();
    assert_eq!(error.code, "MEMORY_EVIDENCE_NOT_FOUND");
    assert!(error.message.contains("#999999"), "{}", error.message);

    // 指向不存在的 prompt。
    let error = verify_measured_evidence(&state, "promptId 999999").unwrap_err();
    assert_eq!(error.code, "MEMORY_EVIDENCE_NOT_FOUND");

    // 指针互相打架（media 的 prompt 与单写的 promptId 不是一个）。
    state
        .with(|conn| {
            conn.execute(
                "INSERT INTO prompts (id, positive_prompt) VALUES (4000, 'x')",
                [],
            )?;
            Ok(())
        })
        .unwrap();
    let error = verify_measured_evidence(&state, "#3434 promptId 4000").unwrap_err();
    assert_eq!(error.code, "MEMORY_EVIDENCE_MISMATCH");

    // 超过 30 天的记录不能当这次的实测依据。
    state
        .with(|conn| {
            conn.execute(
                "INSERT INTO prompts (id, positive_prompt, created_at) \
                 VALUES (1, 'x', '2020-01-01T00:00:00.000Z')",
                [],
            )?;
            Ok(())
        })
        .unwrap();
    let error = verify_measured_evidence(&state, "promptId 1").unwrap_err();
    assert_eq!(error.code, "MEMORY_EVIDENCE_STALE");
}

#[test]
fn 偏好的原话要真的在用户消息里() {
    let state = scratch_state("memory-audit-quote");
    state
        .with(|conn| {
            conn.execute("INSERT INTO ai_conversations (id) VALUES ('c1')", [])?;
            conn.execute(
                "INSERT INTO ai_messages (id, conversation_id, seq, role, text) \
                 VALUES ('m1', 'c1', 1, 'assistant', '用户偏好竖幅')",
                [],
            )?;
            conn.execute(
                "INSERT INTO ai_messages (id, conversation_id, seq, role, text) \
                 VALUES ('m2', 'c1', 2, 'user', '以后交付一律 4:3 画幅，带字幕')",
                [],
            )?;
            Ok(())
        })
        .unwrap();

    // 原话摘录（允许引号 / 空白差异）可以。
    assert!(verify_preference_quote(&state, "c1", "以后交付一律 4:3 画幅").is_ok());
    assert!(verify_preference_quote(&state, "c1", "“4:3 画幅”").is_ok());
    // 只有助手说过的不算。
    let error = verify_preference_quote(&state, "c1", "用户偏好竖幅").unwrap_err();
    assert_eq!(error.code, "MEMORY_PREFERENCE_UNVERIFIED");
    assert!(error.message.contains("用户偏好竖幅"), "{}", error.message);
    // 空 / 太短不行。
    assert_eq!(
        verify_preference_quote(&state, "c1", " ").unwrap_err().code,
        "MEMORY_PREFERENCE_UNVERIFIED"
    );
    // 别的会话里的原话不算。
    assert_eq!(
        verify_preference_quote(&state, "c2", "4:3 画幅")
            .unwrap_err()
            .code,
        "MEMORY_PREFERENCE_UNVERIFIED"
    );
}
