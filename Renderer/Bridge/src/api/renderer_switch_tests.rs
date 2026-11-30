//! The five renderer switches on the test engines. An engine overrides
//! `set_renderer_switch` or all five named setters, and the defaults carry a
//! switch from one to the other: the fake takes `set_renderer_switch`, while
//! the mounted tests' `ControlledEngine` keeps its named setters. Either way a
//! switch lands on its own setter, called directly or through the
//! `ArcEngineFacade` the bridge holds.

use wallpaper_core::{EngineError, RendererSwitch};

use super::{ArcEngineFacade, mounted_lifecycle::ControlledEngine};
use crate::engine::{EngineFacade, FakeEngineFacade};

/// One switch: the named setter that pushes it, and what the fake recorded.
struct Switch {
    switch: RendererSwitch,
    setter: &'static str,
    named: fn(&dyn EngineFacade, bool) -> Result<(), EngineError>,
    pushed: fn(&FakeEngineFacade) -> Vec<bool>,
}

const SWITCHES: [Switch; 5] = [
    Switch {
        switch: RendererSwitch::SceneOptimization,
        setter: "set_scene_optimization_enabled",
        named: |engine, on| engine.set_scene_optimization_enabled(on),
        pushed: FakeEngineFacade::scene_optimization_calls,
    },
    Switch {
        switch: RendererSwitch::SceneOnDemand,
        setter: "set_scene_on_demand_enabled",
        named: |engine, on| engine.set_scene_on_demand_enabled(on),
        pushed: FakeEngineFacade::scene_on_demand_calls,
    },
    Switch {
        switch: RendererSwitch::VideoPlaneSampling,
        setter: "set_scene_video_plane_sampling_enabled",
        named: |engine, on| engine.set_scene_video_plane_sampling_enabled(on),
        pushed: FakeEngineFacade::scene_video_plane_sampling_calls,
    },
    Switch {
        switch: RendererSwitch::DisplayFraming,
        setter: "set_scene_display_framing_enabled",
        named: |engine, on| engine.set_scene_display_framing_enabled(on),
        pushed: FakeEngineFacade::scene_display_framing_calls,
    },
    Switch {
        switch: RendererSwitch::MetalFxUpscaling,
        setter: "set_metalfx_upscaling_enabled",
        named: |engine, on| engine.set_metalfx_upscaling_enabled(on),
        pushed: FakeEngineFacade::metalfx_upscaling_calls,
    },
];

#[test]
fn a_switch_reaches_its_own_named_setter_on_an_engine_that_keeps_them() {
    let routes: [fn(&ControlledEngine) -> Box<dyn EngineFacade>; 2] = [
        |engine| Box::new(engine.clone()),
        |engine| Box::new(ArcEngineFacade::new(engine.clone())),
    ];
    for route in routes {
        for each in &SWITCHES {
            let engine = ControlledEngine::new(Vec::new());
            route(&engine)
                .set_renderer_switch(each.switch, true)
                .unwrap();

            let named = ControlledEngine::new(Vec::new());
            (each.named)(&named, true).unwrap();
            assert!(
                !named.observations().is_empty(),
                "{} is observed",
                each.setter
            );
            assert_eq!(
                engine.observations(),
                named.observations(),
                "{:?} does what {} does",
                each.switch,
                each.setter
            );
        }
    }
}

#[test]
fn a_named_setter_reaches_its_own_switch_on_an_engine_that_takes_switches() {
    let routes: [fn(&FakeEngineFacade) -> Box<dyn EngineFacade>; 2] = [
        |fake| Box::new(fake.clone()),
        |fake| Box::new(ArcEngineFacade::new(fake.clone())),
    ];
    for route in routes {
        for each in &SWITCHES {
            let fake = FakeEngineFacade::default();
            (each.named)(route(&fake).as_ref(), true).unwrap();

            assert_eq!(
                fake.renderer_switch_order(),
                [each.setter],
                "{:?}",
                each.switch
            );
            assert_eq!(
                (each.pushed)(&fake),
                [true],
                "{} pushes its value",
                each.setter
            );
        }
    }
}
