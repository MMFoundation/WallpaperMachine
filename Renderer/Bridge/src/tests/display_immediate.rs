use super::per_wallpaper_quality::two_scene_bridge;
use crate::{
    api::{BridgeEngineOptionId, BridgePropertyValue},
    config::{ConfigStore, SerializedSelector},
    paths::BridgePaths,
};

#[tokio::test]
async fn quick_scale_uses_the_inherited_picture_and_preserves_its_other_settings() {
    use super::fixture_values::{direct_entry, identified};
    use super::live_scene_fixture::{bridge, installed, showing};
    use crate::config::{AppConfig, FramingCfg, MonitorRender, WallpaperConfig};
    use crate::display::DisplaySnapshotExt;

    let (engine, _release) = super::display_position::new_engine();
    let display = identified("main", 7, 60);
    let inherited = MonitorRender {
        selector: display.connected_selector(),
        scaling_factor: 1.5,
        scaling_mode: "fit".into(),
        frame_rate: Some(24),
        framing: FramingCfg {
            pan_x: 0.25,
            pan_y: 0.75,
        },
        volume: Some(0.25),
        muted: Some(true),
    };
    engine.set_snapshot(vec![direct_entry(display, 1, "100")]);
    let app = AppConfig {
        monitors: vec![showing(SerializedSelector::Primary, "100")],
        ..AppConfig::default()
    };
    let mut config = WallpaperConfig::new_for("100", "scene");
    config.monitors.push(inherited.clone());
    let fixture = bridge(&engine, installed(app, vec![("100", Some(config))]), true);
    let before = fixture
        .bridge
        .wallpaper_options_snapshot("100".into())
        .await
        .unwrap();
    assert_eq!(before.display_configurations[0].scaling_factor, 1.5);
    let preview = fixture
        .bridge
        .edit_scaling_factor("100".into(), "primary".into(), 1.0)
        .await
        .unwrap();
    assert!(preview.wallpaper_options.display_configurations[0].staged);
    assert_eq!(
        preview.wallpaper_options.display_configurations[0].target_fps,
        24
    );
    assert!(
        fixture
            .bridge
            .save_display_scaling_factor("100".into(), "primary".into(), Some(7), 1.25)
            .await
            .unwrap()
            .is_none()
    );
    let restored = fixture
        .bridge
        .cancel_wallpaper_options("100".into())
        .await
        .unwrap();
    assert_eq!(
        restored.wallpaper_options.display_configurations,
        before.display_configurations
    );
    let reset = fixture
        .bridge
        .save_display_scaling_factor("100".into(), "primary".into(), Some(7), 1.0)
        .await
        .unwrap()
        .unwrap();
    assert!(!reset.wallpaper_options.dirty);
    let mut expected = before.display_configurations[0].clone();
    expected.scaling_factor = 1.0;
    assert_eq!(reset.wallpaper_options.display_configurations[0], expected);
    let handle = wallpaper_core::project::SceneHandle::new(1);
    assert_eq!(
        engine.scaling_factor_calls(),
        [(handle, 1.0), (handle, 1.5), (handle, 1.0)]
    );
    let store = ConfigStore::open(fixture.home.path().join("support"));
    let saved = store.load_wallpaper("100").unwrap();
    assert_eq!(saved.monitors[0], inherited);
    assert_eq!(
        saved.monitors[1],
        MonitorRender {
            selector: SerializedSelector::Primary,
            scaling_factor: 1.0,
            ..inherited
        }
    );
}

#[tokio::test]
async fn quick_scale_saves_only_the_named_display_and_preserves_the_other_drafts() {
    let home = tempfile::tempdir().unwrap();
    let store = ConfigStore::open(home.path().join("config"));
    let (engine, _release) = super::display_position::new_engine();
    let bridge = two_scene_bridge(&engine, store.clone(), BridgePaths::for_home(home.path())).await;
    bridge.select_wallpaper("200".into()).await.unwrap();
    bridge
        .edit_scaling_factor("100".into(), "9".into(), 1.75)
        .await
        .unwrap();
    bridge
        .set_display_config_enabled("100".into(), "9".into(), true)
        .await
        .unwrap();
    bridge
        .edit_engine_option(
            "100".into(),
            BridgeEngineOptionId::ColorEnabled,
            BridgePropertyValue::Bool { value: true },
        )
        .await
        .unwrap();
    let original = bridge
        .wallpaper_options_snapshot("100".into())
        .await
        .unwrap();
    let reconciles = engine.reconcile_call_count();
    let controls = engine.scaling_factor_calls().len();
    let before = store.load().unwrap().config;
    let result = bridge
        .save_display_scaling_factor("100".into(), "primary".into(), Some(7), 1.25)
        .await
        .unwrap()
        .unwrap();
    assert_eq!(result.app.selected_wallpaper_id.as_deref(), Some("200"));
    let edited = result.wallpaper_options;
    assert!(edited.dirty);
    assert_eq!(edited.engine_options, original.engine_options);
    assert_eq!(
        edited.display_configurations[1],
        original.display_configurations[1]
    );
    assert!(!edited.display_configurations[0].staged);
    assert_eq!(edited.display_configurations[0].scaling_factor, 1.25);
    let saved = store.load_wallpaper("100").unwrap();
    assert!(
        saved
            .monitors
            .iter()
            .any(|row| row.selector == SerializedSelector::Primary && row.scaling_factor == 1.25)
    );
    assert!(!saved.monitors.iter().any(|row| row.scaling_factor == 1.75));
    assert_eq!(
        store.load().unwrap().config,
        before,
        "no assignment or selection was persisted"
    );
    assert_eq!(engine.scaling_factor_calls().len(), controls + 1);
    bridge
        .save_display_scaling_factor("100".into(), "primary".into(), Some(7), 1.25)
        .await
        .unwrap()
        .unwrap();
    assert_eq!(
        engine.scaling_factor_calls().len(),
        controls + 1,
        "same value is a no-op"
    );
    assert_eq!(engine.reconcile_call_count(), reconciles);
    let cancelled = bridge.cancel_wallpaper_options("100".into()).await.unwrap();
    assert_eq!(
        cancelled.wallpaper_options.display_configurations[0].scaling_factor,
        1.25
    );
    assert!(!cancelled.wallpaper_options.dirty);
}

#[tokio::test]
async fn quick_scale_refuses_stale_targets_failed_saves_and_same_field_conflicts() {
    let home = tempfile::tempdir().unwrap();
    let store = ConfigStore::open(home.path().join("config"));
    let (engine, _release) = super::display_position::new_engine();
    let bridge = two_scene_bridge(&engine, store.clone(), BridgePaths::for_home(home.path())).await;
    let save = |wallpaper: &str, physical, factor| {
        bridge.save_display_scaling_factor(
            wallpaper.into(),
            "primary".into(),
            Some(physical),
            factor,
        )
    };
    let before = engine.scaling_factor_calls();
    assert!(save("200", 7, 1.5).await.is_err());
    assert!(save("100", 9, 1.5).await.is_err());
    assert!(save("100", 7, 0.0).await.is_err());
    let file = store.root().join("wallpapers/100.json");
    std::fs::remove_file(&file).unwrap();
    std::fs::create_dir(&file).unwrap();
    assert!(save("100", 7, 1.5).await.is_err());
    let after = bridge
        .wallpaper_options_snapshot("100".into())
        .await
        .unwrap();
    assert!(!after.dirty);
    assert_eq!(after.display_configurations[0].scaling_factor, 1.0);
    assert_eq!(engine.scaling_factor_calls(), before);
    std::fs::remove_dir(&file).unwrap();
    bridge
        .edit_scaling_factor("100".into(), "primary".into(), 1.75)
        .await
        .unwrap();
    let previous = engine.scaling_factor_calls();
    assert!(save("100", 7, 1.5).await.unwrap().is_none());
    let pending = bridge
        .wallpaper_options_snapshot("100".into())
        .await
        .unwrap();
    assert!(pending.dirty);
    assert_eq!(pending.display_configurations[0].scaling_factor, 1.75);
    assert_eq!(engine.scaling_factor_calls(), previous);
    assert!(!file.exists());
}
