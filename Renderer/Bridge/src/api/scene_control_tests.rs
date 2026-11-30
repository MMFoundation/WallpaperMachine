//! The seventeen live scene controls on the engines the bridge's tests drive.
//!
//! A live control is one change to one open scene: a volume, a position, a
//! pointer edge. Bridge tests read what reached the engine through the fake's
//! per-kind accessors (`audio_volume_calls`, `framing_calls`, ...), so a control
//! lands once in its own accessor and in no other, and only when the call runs,
//! whether the fake is called directly or through the `ArcEngineFacade` the
//! bridge holds. The fake also writes some controls into the scene's remembered
//! assignment, refuses three of them when a test arms a fault, and holds the
//! capture switch on request. Behind the same wrapper, the independently
//! authored `ControlledEngine` answers each control with its own setter.

use std::{
    mem::discriminant,
    panic::{AssertUnwindSafe, catch_unwind},
    task::{Context, Poll},
    time::Duration,
};

use futures_util::{FutureExt, future::BoxFuture, task::noop_waker_ref};
use wallpaper_core::{
    DisplayDesc, DisplayIdentity, DisplaySnapshotEntry, EngineError, WallpaperAssignment,
    media::{MediaPollResult, audio::AudioVolume},
    project::{ScalingMode, SceneFraming, SceneHandle, SceneTemplate},
};

use super::{
    ArcEngineFacade,
    mounted_lifecycle::{ControlledEngine, EngineObservation, OperationPhase},
};
use crate::engine::{EngineFacade, FakeEngineFacade};

type Call<T> = BoxFuture<'static, Result<T, EngineError>>;

/// One live control: how the bridge sends it and what each engine makes of it.
struct Control {
    send: fn(&dyn EngineFacade, SceneHandle) -> Call<()>,
    /// Everything the fake's accessor for this kind of control holds.
    read: fn(&FakeEngineFacade) -> Vec<Recorded>,
    /// The one entry that accessor holds once the call has run.
    recorded: fn(SceneHandle) -> Recorded,
    /// What the fake writes into the scene's remembered assignment.
    remembered: Option<fn(&mut SceneTemplate)>,
    controlled: Controlled,
}

/// What `ControlledEngine` makes of a control.
enum Controlled {
    /// Observed as started, then as applied.
    Observed(fn(SceneHandle, OperationPhase) -> EngineObservation),
    /// Outside its scenarios: running the call panics, naming the setter.
    Unsupported(&'static str),
}

/// One entry of one of the fake's per-kind accessors.
#[derive(Clone, Debug, PartialEq)]
enum Recorded {
    Media(SceneHandle, bool, MediaPollResult),
    Volume(SceneHandle, f32),
    Muted(SceneHandle, bool),
    AudioResponse(SceneHandle, bool),
    MediaIntegration(SceneHandle, bool),
    MediaEvent(SceneHandle, String),
    MediaArtwork(SceneHandle, u32, u32, usize),
    AudioCapture(SceneHandle, bool),
    ScalingMode(SceneHandle, ScalingMode),
    ScalingFactor(SceneHandle, f64),
    Framing(SceneHandle, SceneFraming),
    PreviewFraming(SceneHandle, SceneFraming),
    Fps(SceneHandle, u32),
    RenderScale(SceneHandle, f32),
    MousePosition(SceneHandle, f64, f64),
    MouseButton(SceneHandle, u32, bool),
    MouseEntered(SceneHandle, bool),
}

const POSITION: SceneFraming = SceneFraming {
    pan_x: 0.2,
    pan_y: 0.8,
};
const DRAG: SceneFraming = SceneFraming {
    pan_x: 0.7,
    pan_y: 0.3,
};
const MEDIA_EVENT: &str = r#"{"type":"playback","state":"playing"}"#;

const CONTROLS: [Control; 17] = [
    Control {
        send: |engine, handle| engine.update_media(handle, true, MediaPollResult::default()),
        read: |fake| {
            fake.media_calls()
                .into_iter()
                .map(|(h, on, state)| Recorded::Media(h, on, state))
                .collect()
        },
        recorded: |handle| Recorded::Media(handle, true, MediaPollResult::default()),
        remembered: None,
        controlled: Controlled::Unsupported("update_media"),
    },
    Control {
        send: |engine, handle| engine.set_audio_volume(handle, quarter_volume()),
        read: |fake| {
            fake.audio_volume_calls()
                .into_iter()
                .map(|(h, volume)| Recorded::Volume(h, volume))
                .collect()
        },
        recorded: |handle| Recorded::Volume(handle, 0.25),
        remembered: Some(|template| template.audio_volume = quarter_volume()),
        controlled: Controlled::Observed(|handle, phase| EngineObservation::Volume {
            handle,
            volume: quarter_volume(),
            phase,
        }),
    },
    Control {
        send: |engine, handle| engine.set_audio_muted(handle, true),
        read: |fake| {
            fake.audio_muted_calls()
                .into_iter()
                .map(|(h, muted)| Recorded::Muted(h, muted))
                .collect()
        },
        recorded: |handle| Recorded::Muted(handle, true),
        remembered: Some(|template| template.audio_muted = true),
        controlled: Controlled::Observed(|handle, phase| EngineObservation::Muted {
            handle,
            muted: true,
            phase,
        }),
    },
    Control {
        send: |engine, handle| engine.set_audio_response_enabled(handle, true),
        read: |fake| {
            fake.audio_response_calls()
                .into_iter()
                .map(|(h, on)| Recorded::AudioResponse(h, on))
                .collect()
        },
        recorded: |handle| Recorded::AudioResponse(handle, true),
        remembered: Some(|template| template.audio_response_enabled = true),
        controlled: Controlled::Observed(|handle, phase| EngineObservation::AudioResponse {
            handle,
            enabled: true,
            phase,
        }),
    },
    Control {
        send: |engine, handle| engine.set_media_integration_enabled(handle, true),
        read: |fake| {
            fake.media_integration_calls()
                .into_iter()
                .map(|(h, on)| Recorded::MediaIntegration(h, on))
                .collect()
        },
        recorded: |handle| Recorded::MediaIntegration(handle, true),
        remembered: Some(|template| template.media_integration_enabled = true),
        controlled: Controlled::Observed(|handle, phase| EngineObservation::MediaIntegration {
            handle,
            enabled: true,
            phase,
        }),
    },
    Control {
        send: |engine, handle| engine.submit_media_event_json(handle, MEDIA_EVENT.to_owned()),
        read: |fake| {
            fake.media_event_calls()
                .into_iter()
                .map(|(h, json)| Recorded::MediaEvent(h, json))
                .collect()
        },
        recorded: |handle| Recorded::MediaEvent(handle, MEDIA_EVENT.to_owned()),
        remembered: None,
        controlled: Controlled::Unsupported("submit_media_event_json"),
    },
    Control {
        send: |engine, handle| engine.apply_system_media_artwork(handle, 2, 1, vec![9; 8]),
        read: |fake| {
            fake.media_artwork_calls()
                .into_iter()
                .map(|(h, w, ht, len)| Recorded::MediaArtwork(h, w, ht, len))
                .collect()
        },
        recorded: |handle| Recorded::MediaArtwork(handle, 2, 1, 8),
        remembered: None,
        controlled: Controlled::Unsupported("apply_system_media_artwork"),
    },
    Control {
        send: |engine, handle| engine.set_audio_capture_enabled(handle, true),
        read: |fake| {
            fake.audio_capture_calls()
                .into_iter()
                .map(|(h, on)| Recorded::AudioCapture(h, on))
                .collect()
        },
        recorded: |handle| Recorded::AudioCapture(handle, true),
        remembered: None,
        controlled: Controlled::Observed(|handle, phase| EngineObservation::Capture {
            handle,
            enabled: true,
            phase,
        }),
    },
    Control {
        send: |engine, handle| engine.set_scaling_mode(handle, ScalingMode::Fit),
        read: |fake| {
            fake.scaling_mode_calls()
                .into_iter()
                .map(|(h, mode)| Recorded::ScalingMode(h, mode))
                .collect()
        },
        recorded: |handle| Recorded::ScalingMode(handle, ScalingMode::Fit),
        remembered: Some(|template| template.scaling_mode = ScalingMode::Fit),
        controlled: Controlled::Observed(|handle, phase| EngineObservation::ScalingMode {
            handle,
            mode: ScalingMode::Fit,
            phase,
        }),
    },
    Control {
        send: |engine, handle| engine.set_scaling_factor(handle, 1.75),
        read: |fake| {
            fake.scaling_factor_calls()
                .into_iter()
                .map(|(h, factor)| Recorded::ScalingFactor(h, factor))
                .collect()
        },
        recorded: |handle| Recorded::ScalingFactor(handle, 1.75),
        remembered: Some(|template| template.scaling_factor = 1.75),
        controlled: Controlled::Observed(|handle, phase| EngineObservation::ScalingFactor {
            handle,
            factor: 1.75,
            phase,
        }),
    },
    Control {
        send: |engine, handle| engine.set_framing(handle, POSITION),
        read: |fake| {
            fake.framing_calls()
                .into_iter()
                .map(|(h, framing)| Recorded::Framing(h, framing))
                .collect()
        },
        recorded: |handle| Recorded::Framing(handle, POSITION),
        remembered: Some(|template| template.framing = POSITION),
        controlled: Controlled::Observed(|handle, phase| EngineObservation::Framing {
            handle,
            framing: POSITION,
            phase,
        }),
    },
    Control {
        send: |engine, handle| engine.preview_framing(handle, DRAG),
        read: |fake| {
            fake.preview_framing_calls()
                .into_iter()
                .map(|(h, framing)| Recorded::PreviewFraming(h, framing))
                .collect()
        },
        recorded: |handle| Recorded::PreviewFraming(handle, DRAG),
        remembered: None,
        controlled: Controlled::Observed(|handle, phase| EngineObservation::PreviewFraming {
            handle,
            framing: DRAG,
            phase,
        }),
    },
    Control {
        send: |engine, handle| engine.set_fps(handle, 24),
        read: |fake| {
            fake.fps_calls()
                .into_iter()
                .map(|(h, fps)| Recorded::Fps(h, fps))
                .collect()
        },
        recorded: |handle| Recorded::Fps(handle, 24),
        remembered: Some(|template| template.fps = 24),
        controlled: Controlled::Observed(|handle, phase| EngineObservation::Fps {
            handle,
            fps: 24,
            phase,
        }),
    },
    Control {
        send: |engine, handle| engine.set_render_scale(handle, 0.5),
        read: |fake| {
            fake.render_scale_calls()
                .into_iter()
                .map(|(h, scale)| Recorded::RenderScale(h, scale))
                .collect()
        },
        recorded: |handle| Recorded::RenderScale(handle, 0.5),
        remembered: None,
        controlled: Controlled::Observed(|handle, phase| EngineObservation::RenderScale {
            handle,
            scale: 0.5,
            phase,
        }),
    },
    Control {
        send: |engine, handle| engine.set_mouse_position(handle, 0.25, 0.75),
        read: |fake| {
            fake.mouse_position_calls()
                .into_iter()
                .map(|(h, x, y)| Recorded::MousePosition(h, x, y))
                .collect()
        },
        recorded: |handle| Recorded::MousePosition(handle, 0.25, 0.75),
        remembered: None,
        controlled: Controlled::Unsupported("set_mouse_position"),
    },
    Control {
        send: |engine, handle| engine.set_mouse_button(handle, 2, true),
        read: |fake| {
            fake.mouse_button_calls()
                .into_iter()
                .map(|(h, button, down)| Recorded::MouseButton(h, button, down))
                .collect()
        },
        recorded: |handle| Recorded::MouseButton(handle, 2, true),
        remembered: None,
        controlled: Controlled::Unsupported("set_mouse_button"),
    },
    Control {
        send: |engine, handle| engine.set_mouse_entered(handle, true),
        read: |fake| {
            fake.mouse_entered_calls()
                .into_iter()
                .map(|(h, entered)| Recorded::MouseEntered(h, entered))
                .collect()
        },
        recorded: |handle| Recorded::MouseEntered(handle, true),
        remembered: None,
        controlled: Controlled::Unsupported("set_mouse_entered"),
    },
];

fn quarter_volume() -> AudioVolume {
    AudioVolume::try_from(0.25).expect("a quarter is a valid volume")
}

fn scene_handle() -> SceneHandle {
    SceneHandle::new(41)
}

fn template() -> SceneTemplate {
    SceneTemplate::builder("/workshop/content/431960/live/project.json")
        .build()
        .expect("a scene path alone builds a template")
}

/// A display showing a scene of its own, on `scene_handle()`.
fn scene_row(template: SceneTemplate) -> DisplaySnapshotEntry {
    DisplaySnapshotEntry {
        identity: DisplayIdentity::default(),
        desc: DisplayDesc::new(1, 0, 0, 1920, 1080, 2.0),
        handle: Some(scene_handle()),
        accepts_pointer_input: false,
        paused: false,
        window_active: true,
        assignment: Some(WallpaperAssignment::Direct(template)),
    }
}

fn fake_with_scene() -> FakeEngineFacade {
    let fake = FakeEngineFacade::default();
    fake.set_snapshot(vec![scene_row(template())]);
    fake
}

/// Runs a call that nothing holds; the fake and the controlled engine finish it at once.
fn run<T>(call: Call<T>) -> Result<T, EngineError> {
    call.now_or_never().expect("nothing holds this call")
}

fn registered(fake: &FakeEngineFacade, handle: SceneHandle) -> bool {
    run(fake.audio_capture_registered(handle)).expect("the fake always answers")
}

/// Everything the fake's seventeen per-kind accessors hold, one accessor after another.
fn recorded(fake: &FakeEngineFacade) -> Vec<Recorded> {
    CONTROLS
        .iter()
        .flat_map(|control| (control.read)(fake))
        .collect()
}

#[test]
fn a_control_lands_once_in_its_own_accessor_and_only_when_the_call_runs() {
    let routes: [fn(&FakeEngineFacade) -> Box<dyn EngineFacade>; 2] = [
        |fake| Box::new(fake.clone()),
        |fake| Box::new(ArcEngineFacade::new(fake.clone())),
    ];
    for route in routes {
        for control in &CONTROLS {
            let fake = fake_with_scene();
            let call = (control.send)(route(&fake).as_ref(), scene_handle());
            assert!(
                recorded(&fake).is_empty(),
                "nothing is recorded before the call runs"
            );
            run(call).expect("a control nothing refuses is applied");
            assert_eq!(recorded(&fake), vec![(control.recorded)(scene_handle())]);
        }
    }
}

#[test]
fn the_fake_remembers_only_the_controls_a_scene_assignment_carries() {
    for control in &CONTROLS {
        let fake = fake_with_scene();
        run((control.send)(&fake, scene_handle())).expect("a control nothing refuses is applied");
        let mut expected = template();
        if let Some(remember) = control.remembered {
            remember(&mut expected);
            assert_ne!(
                expected,
                template(),
                "a remembered value must differ from the default"
            );
        }
        assert_eq!(fake.display_snapshot(), vec![scene_row(expected)]);
    }
}

#[test]
fn each_accessor_keeps_its_own_order_when_controls_of_every_kind_interleave() {
    let fake = fake_with_scene();
    let (first, second) = (scene_handle(), SceneHandle::new(42));
    for handle in [first, second] {
        for control in &CONTROLS {
            run((control.send)(&fake, handle)).expect("a control nothing refuses is applied");
        }
    }
    let all = recorded(&fake);
    assert_eq!(all.len(), 2 * CONTROLS.len());
    for control in &CONTROLS {
        let expected = vec![(control.recorded)(first), (control.recorded)(second)];
        let kind = discriminant(&expected[0]);
        let of_kind: Vec<_> = all
            .iter()
            .filter(|entry| discriminant(*entry) == kind)
            .cloned()
            .collect();
        assert_eq!(of_kind, expected);
    }
}

#[test]
fn with_every_fault_armed_only_capture_framing_and_render_scale_are_refused() {
    let mut refused = Vec::new();
    for control in &CONTROLS {
        let fake = fake_with_scene();
        fake.fail_next_pause();
        fake.fail_next_display_pause();
        fake.fail_next_suspend();
        fake.fail_next_disable_capture();
        fake.fail_next_framing();
        fake.fail_next_render_scale();
        fake.fail_next_property_preview();
        fake.fail_next_close();
        fake.fail_next_refresh();
        fake.fail_reconcile_with("reconcile refused");
        fake.fail_audio_capture_with(Some("capture refused".to_owned()));
        if let Err(error) = run((control.send)(&fake, scene_handle())) {
            assert!(matches!(error, EngineError::Platform(_)), "{error:?}");
            refused.push((control.recorded)(scene_handle()));
        }
    }
    let scene = scene_handle();
    assert_eq!(
        refused,
        vec![
            Recorded::AudioCapture(scene, true),
            Recorded::Framing(scene, POSITION),
            Recorded::RenderScale(scene, 0.5),
        ]
    );
}

#[test]
fn a_refused_position_is_recorded_as_asked_for_and_not_remembered() {
    let fake = fake_with_scene();
    fake.fail_next_framing();

    let result = run(fake.set_framing(scene_handle(), POSITION));

    assert!(
        matches!(result, Err(EngineError::Platform(_))),
        "{result:?}"
    );
    assert_eq!(fake.framing_calls(), vec![(scene_handle(), POSITION)]);
    assert_eq!(fake.display_snapshot(), vec![scene_row(template())]);
}

#[test]
fn a_refused_render_scale_is_recorded_as_asked_for() {
    let fake = fake_with_scene();
    fake.fail_next_render_scale();

    let result = run(fake.set_render_scale(scene_handle(), 0.5));

    assert!(
        matches!(result, Err(EngineError::Platform(_))),
        "{result:?}"
    );
    assert_eq!(fake.render_scale_calls(), vec![(scene_handle(), 0.5)]);
}

#[test]
fn a_refused_capture_change_is_not_recorded_and_each_fault_refuses_one_direction() {
    let fake = fake_with_scene();
    let scene = scene_handle();
    fake.fail_audio_capture_with(Some("capture refused".to_owned()));

    let capture = run(fake.set_audio_capture_enabled(scene, true));
    assert!(
        matches!(capture, Err(EngineError::Platform(_))),
        "{capture:?}"
    );
    assert!(
        !registered(&fake, scene),
        "a refused capture registers nothing"
    );
    run(fake.set_audio_capture_enabled(scene, false)).expect("a capture fault refuses no release");

    fake.fail_audio_capture_with(None);
    fake.fail_next_disable_capture();
    run(fake.set_audio_capture_enabled(scene, true)).expect("a release fault refuses no capture");
    let release = run(fake.set_audio_capture_enabled(scene, false));
    assert!(
        matches!(release, Err(EngineError::Platform(_))),
        "{release:?}"
    );

    assert_eq!(
        fake.audio_capture_calls(),
        vec![(scene, false), (scene, true)]
    );
    assert!(
        registered(&fake, scene),
        "a refused release leaves the capture registered"
    );
}

#[test]
fn a_scene_is_registered_for_capture_by_its_own_last_accepted_change() {
    let fake = FakeEngineFacade::default();
    let (one, other) = (SceneHandle::new(1), SceneHandle::new(2));
    assert!(!registered(&fake, one));

    run(fake.set_audio_capture_enabled(one, true)).expect("capture is applied");
    assert!(registered(&fake, one));
    assert!(!registered(&fake, other));

    run(fake.set_audio_capture_enabled(other, true)).expect("capture is applied");
    run(fake.set_audio_capture_enabled(one, false)).expect("release is applied");
    assert!(!registered(&fake, one));
    assert!(registered(&fake, other));
}

#[test]
fn only_the_capture_switch_waits_for_its_hold_and_records_once_released() {
    let fake = fake_with_scene();
    let hold = fake.block_next_audio_capture();
    let mut waiting = Vec::new();
    for control in &CONTROLS {
        let mut call = (control.send)(&fake, scene_handle());
        match call.poll_unpin(&mut Context::from_waker(noop_waker_ref())) {
            Poll::Ready(result) => result.expect("a control nothing holds is applied"),
            Poll::Pending => waiting.push(call),
        }
    }
    assert_eq!(waiting.len(), 1, "one control waits for the capture hold");
    assert!(hold.wait_until_blocked(Duration::ZERO));
    assert!(
        fake.audio_capture_calls().is_empty(),
        "a held capture is not recorded yet"
    );

    hold.release();
    run(waiting.remove(0)).expect("a released capture is applied");

    assert_eq!(fake.audio_capture_calls(), vec![(scene_handle(), true)]);
}

#[test]
fn behind_the_bridge_wrapper_the_controlled_engine_answers_each_control_with_its_own_setter() {
    for control in &CONTROLS {
        let controlled = ControlledEngine::new(vec![scene_row(template())]);
        let call = (control.send)(&ArcEngineFacade::new(controlled.clone()), scene_handle());
        match control.controlled {
            Controlled::Observed(observed) => {
                run(call).expect("the controlled engine applies it");
                assert_eq!(
                    controlled.observations(),
                    vec![
                        observed(scene_handle(), OperationPhase::Started),
                        observed(scene_handle(), OperationPhase::Applied),
                    ]
                );
            }
            Controlled::Unsupported(setter) => {
                let panic = catch_unwind(AssertUnwindSafe(|| run(call)))
                    .expect_err("the controlled engine refuses to run it");
                let message = panic.downcast_ref::<String>().map_or("", String::as_str);
                assert!(
                    message.contains(setter),
                    "{message:?} names another setter than {setter}"
                );
                assert!(controlled.observations().is_empty());
            }
        }
    }
}
