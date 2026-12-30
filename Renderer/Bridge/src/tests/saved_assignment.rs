//! A running wallpaper can change without becoming an inspector selection.
use super::engine_release::EngineRelease;
use super::fixture_values::anonymous;
use super::per_wallpaper_quality::two_scene_bridge;
use crate::{
    api::WallpaperBridge, config::ConfigStore, engine::FakeEngineFacade, paths::BridgePaths,
};

async fn fixture() -> (
    tempfile::TempDir,
    ConfigStore,
    FakeEngineFacade,
    WallpaperBridge,
    EngineRelease,
) {
    let temp = tempfile::tempdir().unwrap();
    let store = ConfigStore::open(temp.path().join("config"));
    let engine = FakeEngineFacade::default();
    let bridge = two_scene_bridge(
        &engine,
        store.clone(),
        BridgePaths::for_home(temp.path().to_path_buf()),
    )
    .await;
    let release = EngineRelease::of(&engine);
    (temp, store, engine, bridge, release)
}

#[tokio::test]
async fn rotation_uses_saved_scale_preserves_both_drafts_and_later_apply_or_revert() {
    for apply in [true, false] {
        let (_home, store, engine, bridge, _release) = fixture().await;
        bridge.select_wallpaper("300".into()).await.unwrap();
        bridge
            .edit_scaling_factor("300".into(), "primary".into(), 1.75)
            .await
            .unwrap();
        bridge.select_wallpaper("100".into()).await.unwrap();
        bridge
            .edit_scaling_factor("100".into(), "primary".into(), 1.25)
            .await
            .unwrap();
        let unchanged = engine.reconcile_call_count();
        for (from, to) in [("100", "100"), ("100", "300"), ("300", "100")] {
            let reply = bridge
                .assign_saved_wallpaper(
                    "primary".into(),
                    Some(7),
                    Some(from.into()),
                    Some(to.into()),
                )
                .await
                .unwrap();
            assert_eq!(reply.app.selected_wallpaper_id.as_deref(), Some("100"));
            let options = reply.wallpaper_options.unwrap();
            assert_eq!(options.wallpaper_id, "100");
            assert!(options.dirty);
            assert_eq!(options.display_configurations[0].scaling_factor, 1.25);
            let other = bridge
                .wallpaper_options_snapshot("300".into())
                .await
                .unwrap();
            assert_eq!(other.display_configurations[0].scaling_factor, 1.75);
            assert!(other.dirty);
            assert!(
                reply
                    .monitor_information
                    .rows
                    .iter()
                    .any(|r| r.display_id == "primary" && r.wallpaper_id == to)
            );
            assert!(
                reply
                    .monitor_information
                    .rows
                    .iter()
                    .any(|r| r.display_id == "9" && r.wallpaper_id == "200")
            );
            if from == to {
                assert_eq!(engine.reconcile_call_count(), unchanged);
            } else {
                assert_eq!(
                    engine
                        .rendered_scenes()
                        .iter()
                        .find(|s| s.display.display_id == 7)
                        .unwrap()
                        .scaling_factor,
                    1.0
                );
                let saved = store.load().unwrap().config;
                assert_eq!(
                    saved.general.last_selected_wallpaper.as_deref(),
                    Some("100")
                );
                assert!(
                    store.read_wallpaper(to).unwrap().iter().all(|config| {
                        config.monitors.iter().all(|row| row.scaling_factor == 1.0)
                    })
                );
            }
        }
        let reply = if apply {
            bridge
                .apply_wallpaper_options("100".into(), true)
                .await
                .unwrap()
        } else {
            bridge.cancel_wallpaper_options("100".into()).await.unwrap()
        };
        assert!(!reply.wallpaper_options.dirty);
        let scale = if apply { 1.25 } else { 1.0 };
        assert_eq!(
            reply.wallpaper_options.display_configurations[0].scaling_factor,
            scale
        );
        assert_eq!(
            engine
                .rendered_scenes()
                .iter()
                .find(|s| s.display.display_id == 7)
                .unwrap()
                .scaling_factor,
            scale
        );
    }
}

#[tokio::test]
async fn a_checkbox_can_be_changed_again_when_playback_now_matches_the_edit() {
    for (id, initially_on) in [("100", true), ("300", false)] {
        let (_home, _, _, bridge, _release) = fixture().await;
        bridge
            .set_display_config_enabled(id.into(), "primary".into(), !initially_on)
            .await
            .unwrap();
        bridge
            .assign_saved_wallpaper(
                "primary".into(),
                Some(7),
                Some("100".into()),
                Some("300".into()),
            )
            .await
            .unwrap();
        let staged = bridge.wallpaper_options_snapshot(id.into()).await.unwrap();
        assert!(staged.dirty && staged.display_configurations[0].staged);
        assert_eq!(staged.display_configurations[0].enabled, !initially_on);
        let edited = bridge
            .set_display_config_enabled(id.into(), "primary".into(), initially_on)
            .await
            .unwrap()
            .wallpaper_options;
        assert!(edited.dirty && edited.display_configurations[0].staged);
        assert_eq!(edited.display_configurations[0].enabled, initially_on);
        let applied = bridge
            .apply_wallpaper_options(id.into(), true)
            .await
            .unwrap();
        assert!(!applied.wallpaper_options.dirty);
        assert_eq!(
            applied
                .monitor_information
                .rows
                .iter()
                .find(|row| row.display_id == "primary")
                .map(|row| row.wallpaper_id.as_str()),
            initially_on.then_some(id)
        );
    }
}

#[tokio::test]
async fn applying_a_scale_preview_after_another_screen_rotates_reaches_the_renderer() {
    let (_home, _, engine, bridge, _release) = fixture().await;
    bridge
        .edit_scaling_factor("200".into(), "9".into(), 1.5)
        .await
        .unwrap();
    bridge
        .assign_saved_wallpaper(
            "primary".into(),
            Some(7),
            Some("100".into()),
            Some("300".into()),
        )
        .await
        .unwrap();
    let scale = || {
        engine
            .rendered_scenes()
            .iter()
            .find(|scene| scene.display.display_id == 9)
            .unwrap()
            .scaling_factor
    };
    assert_eq!(scale(), 1.0);
    let result = bridge
        .apply_wallpaper_options("200".into(), true)
        .await
        .unwrap();
    assert!(!result.wallpaper_options.dirty);
    assert_eq!(scale(), 1.5);
}

#[tokio::test]
async fn editing_one_display_does_not_retake_a_different_display_after_rotation() {
    let (_home, _, _, bridge, _release) = fixture().await;
    bridge.select_wallpaper("100".into()).await.unwrap();
    bridge
        .set_display_config_enabled("100".into(), "9".into(), true)
        .await
        .unwrap();
    let reply = bridge
        .assign_saved_wallpaper(
            "primary".into(),
            Some(7),
            Some("100".into()),
            Some("300".into()),
        )
        .await
        .unwrap();
    let options = reply.wallpaper_options.unwrap();
    assert!(options.dirty);
    assert!(!options.display_configurations[0].enabled);
    assert!(options.display_configurations[1].enabled && options.display_configurations[1].staged);
    let applied = bridge
        .apply_wallpaper_options("100".into(), true)
        .await
        .unwrap();
    assert!(
        applied
            .monitor_information
            .rows
            .iter()
            .any(|r| r.display_id == "primary" && r.wallpaper_id == "300")
    );
    assert!(
        applied
            .monitor_information
            .rows
            .iter()
            .any(|r| r.display_id == "9" && r.wallpaper_id == "100")
    );
}

#[tokio::test]
async fn a_third_monitor_arriving_or_changing_does_not_clear_another_screens_edits() {
    let (_home, _, engine, bridge, _release) = fixture().await;
    // Competing drafts for screen 9, one removing and one adding an assignment.
    for (id, enabled) in [("200", false), ("300", true)] {
        bridge
            .set_display_config_enabled(id.into(), "9".into(), enabled)
            .await
            .unwrap();
    }
    engine.set_snapshot_after_refresh(
        [7, 9, 11]
            .into_iter()
            .map(|id| anonymous(id, 1.0, 60, true))
            .collect(),
    );
    for refresh in [true, false] {
        if refresh {
            bridge.refresh_displays().await.unwrap();
        } else {
            bridge
                .set_display_enabled("11".into(), false)
                .await
                .unwrap();
        }
        for (id, enabled) in [("200", false), ("300", true)] {
            let options = bridge.wallpaper_options_snapshot(id.into()).await.unwrap();
            let row = options
                .display_configurations
                .iter()
                .find(|r| r.display_id == "9")
                .unwrap();
            assert!(options.dirty && row.staged);
            assert_eq!(row.enabled, enabled);
        }
    }
    let cancelled = bridge.cancel_wallpaper_options("200".into()).await.unwrap();
    assert!(!cancelled.wallpaper_options.dirty);
    assert!(
        cancelled
            .wallpaper_options
            .display_configurations
            .iter()
            .any(|r| r.display_id == "9" && r.enabled && !r.staged)
    );
    let applied = bridge
        .apply_wallpaper_options("300".into(), true)
        .await
        .unwrap();
    assert!(!applied.wallpaper_options.dirty);
    let rows = applied.monitor_information.rows;
    assert!(
        rows.iter()
            .any(|r| r.display_id == "primary" && r.wallpaper_id == "100")
    );
    assert!(
        rows.iter()
            .any(|r| r.display_id == "9" && r.wallpaper_id == "300")
    );
    assert!(!rows.iter().any(|r| r.display_id == "11"));
}

#[tokio::test]
async fn disabling_a_draft_target_retires_only_its_own_checkbox() {
    let (_home, _, _, bridge, _release) = fixture().await;
    for display in ["primary", "9"] {
        bridge
            .set_display_config_enabled("300".into(), display.into(), true)
            .await
            .unwrap();
    }
    bridge.set_display_enabled("9".into(), false).await.unwrap();
    let options = bridge
        .wallpaper_options_snapshot("300".into())
        .await
        .unwrap();
    assert!(
        options
            .display_configurations
            .iter()
            .any(|r| r.display_id == "primary" && r.staged && r.enabled)
    );
    let applied = bridge
        .apply_wallpaper_options("300".into(), true)
        .await
        .unwrap();
    assert!(
        applied
            .settings
            .displays
            .iter()
            .any(|r| r.display_id == "9" && !r.enabled)
    );
    assert!(
        applied
            .monitor_information
            .rows
            .iter()
            .any(|r| r.display_id == "primary" && r.wallpaper_id == "300")
    );
}

#[tokio::test]
async fn newer_inspector_selection_supersedes_a_blocked_assignment_without_restoring_the_old_editor()
 {
    let (_home, _, engine, bridge, _release) = fixture().await;
    let bridge = std::sync::Arc::new(bridge);
    bridge.select_wallpaper("100".into()).await.unwrap();
    bridge
        .edit_scaling_factor("100".into(), "primary".into(), 1.25)
        .await
        .unwrap();
    let gate = engine.block_next_reconcile();
    let background = bridge.clone();
    let task = std::thread::spawn(move || {
        tokio::runtime::Runtime::new()
            .unwrap()
            .block_on(background.assign_saved_wallpaper(
                "primary".into(),
                Some(7),
                Some("100".into()),
                Some("300".into()),
            ))
    });
    assert!(gate.wait_until_blocked(std::time::Duration::from_secs(5)));
    let selected = bridge.select_wallpaper("200".into()).await;
    gate.release();
    selected.unwrap();
    assert!(task.join().unwrap().is_err());
    let actual = bridge.all_snapshots().await.unwrap();
    assert_eq!(actual.app.selected_wallpaper_id.as_deref(), Some("200"));
    assert_eq!(actual.wallpaper_options.unwrap().wallpaper_id, "200");
    assert_eq!(actual.monitor_information.rows[0].wallpaper_id, "100");
    assert!(
        bridge
            .wallpaper_options_snapshot("100".into())
            .await
            .unwrap()
            .dirty
    );
}

#[tokio::test]
async fn stale_assignment_or_failed_save_keeps_selection_and_edits() {
    let (home, _, engine, bridge, _release) = fixture().await;
    bridge.select_wallpaper("100".into()).await.unwrap();
    bridge
        .edit_scaling_factor("100".into(), "primary".into(), 1.25)
        .await
        .unwrap();
    let before = engine.reconcile_call_count();
    for (physical, expected) in [(9, "100"), (7, "300")] {
        assert!(
            bridge
                .assign_saved_wallpaper(
                    "primary".into(),
                    Some(physical),
                    Some(expected.into()),
                    Some("300".into()),
                )
                .await
                .is_err()
        );
    }
    assert_eq!(engine.reconcile_call_count(), before);
    let path = home.path().join("config/config.toml");
    std::fs::remove_file(&path).unwrap();
    std::fs::create_dir(&path).unwrap();
    assert!(
        bridge
            .assign_saved_wallpaper(
                "primary".into(),
                Some(7),
                Some("100".into()),
                Some("300".into()),
            )
            .await
            .is_err()
    );
    let actual = bridge.all_snapshots().await.unwrap();
    assert_eq!(actual.app.selected_wallpaper_id.as_deref(), Some("100"));
    assert!(actual.wallpaper_options.unwrap().dirty);
    assert_eq!(actual.monitor_information.rows[0].wallpaper_id, "100");
    tokio::time::timeout(std::time::Duration::from_secs(5), async {
        while !bridge.operation_repairs_idle_for_test().await.unwrap() {
            tokio::task::yield_now().await;
        }
    })
    .await
    .unwrap();
    std::fs::remove_dir(path).unwrap();
    let scale = || {
        let scenes = engine.rendered_scenes();
        let primary = scenes
            .iter()
            .find(|scene| scene.display.display_id == 7)
            .unwrap();
        assert!(primary.scene_path.ends_with("/100/project.json"));
        primary.scaling_factor
    };
    assert_eq!(scale(), 1.0);
    bridge
        .apply_wallpaper_options("100".into(), true)
        .await
        .unwrap();
    assert_eq!(scale(), 1.25);
}
