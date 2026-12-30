//! Playlist and rule switches own an assignment, never an editor draft.
//! The same operation restores a screen that was empty before an override.

use kameo::message::{Context, Message};
use kameo::reply::DelegatedReply;
use wallpaper_core::DisplaySnapshotEntry;
use wallpaper_core::project::SceneDesc;

use crate::actor::messages::{AllSnapshotsReply, AssignSavedWallpaper};
use crate::api::{BridgeError, BridgeWallpaperKind};
use crate::config::{AppConfig, SerializedSelector, WallpaperConfig};
use crate::engine::EngineFacade;

use super::{BridgeActor, Ticket, coordinate_failure, receiving_error};

struct SavedAssignmentFinished {
    ticket: Ticket,
    request: AssignSavedWallpaper,
    candidate: AppConfig,
    scenes: Vec<SceneDesc>,
}

fn changed() -> BridgeError {
    BridgeError::invalid_input("the display or its wallpaper changed during the operation")
}

impl AppConfig {
    /// Resolve the current role and physical display together. A selector
    /// remembered while its monitor is unplugged is not an eligible target.
    pub(in crate::actor::bridge) fn assignment_target(
        &self,
        displays: &[DisplaySnapshotEntry],
        display_id: &str,
        expected_physical: Option<u32>,
        expected_wallpaper: Option<&str>,
    ) -> Result<(SerializedSelector, u32), BridgeError> {
        let row = self
            .monitor_rows(displays)
            .into_iter()
            .find(|row| row.connected && row.selector.id() == display_id)
            .ok_or_else(changed)?;
        let physical = displays
            .get(row.display_index.ok_or_else(changed)?)
            .ok_or_else(changed)?
            .desc
            .display_id;
        if !row.config.enabled
            || row.config.is_mirror()
            || expected_physical.is_some_and(|id| id != physical)
            || row.config.wallpaper.as_deref() != expected_wallpaper
        {
            return Err(changed());
        }
        Ok((row.selector, physical))
    }
}

impl AssignSavedWallpaper {
    fn target(
        &self,
        app: &AppConfig,
        displays: &[DisplaySnapshotEntry],
    ) -> Result<(SerializedSelector, u32), BridgeError> {
        app.assignment_target(
            displays,
            &self.display_id,
            self.physical_display_id,
            self.expected_wallpaper_id.as_deref(),
        )
    }

    fn assign(&self, app: &mut AppConfig, selector: SerializedSelector) {
        let primary = selector == SerializedSelector::Primary;
        app.ensure_monitor(selector)
            .wallpaper
            .clone_from(&self.wallpaper_id);
        // A temporarily promoted mirror or disabled screen keeps its own
        // settings when the main-display role goes back to the original screen.
        if primary && let Some(alias) = app.primary_display.clone() {
            let physical = app.ensure_monitor(alias);
            if physical.enabled && !physical.is_mirror() {
                physical.wallpaper.clone_from(&self.wallpaper_id);
            }
        }
    }
}

impl<E: EngineFacade + Clone> BridgeActor<E> {
    fn load_saved_assignment(&mut self, id: &str) -> Result<(), BridgeError> {
        let Some(entry) = self
            .state
            .library
            .iter()
            .find(|entry| entry.id == id && entry.supported)
        else {
            return Err(BridgeError::invalid_input(
                "automatic wallpaper is unavailable",
            ));
        };
        let kind = match entry.kind {
            BridgeWallpaperKind::ProjectScene => "scene",
            BridgeWallpaperKind::Video => "video",
            BridgeWallpaperKind::Webpage => "web",
            BridgeWallpaperKind::Unknown => {
                return Err(BridgeError::invalid_input(
                    "unsupported automatic wallpaper",
                ));
            }
        };
        if self.state.held_wallpapers.contains(id) {
            return Err(BridgeError::engine(
                "wallpaper is held after repeated load failures",
            ));
        }
        if !self.state.wallpaper_configs.contains_key(id) {
            let config = if let Some(draft) = self.state.wallpaper_drafts.get(id) {
                draft.committed().clone()
            } else {
                self.config_store
                    .as_ref()
                    .map(|store| store.read_wallpaper(id))
                    .transpose()?
                    .flatten()
                    .unwrap_or_else(|| WallpaperConfig::new_for(id, kind))
            };
            self.state.wallpaper_configs.insert(id.to_owned(), config);
        }
        Ok(())
    }
}

impl<E: EngineFacade + Clone> Message<AssignSavedWallpaper> for BridgeActor<E> {
    type Reply = DelegatedReply<AllSnapshotsReply>;

    async fn handle(
        &mut self,
        mut request: AssignSavedWallpaper,
        ctx: &mut Context<Self, Self::Reply>,
    ) -> Self::Reply {
        let displays = self.engine.display_snapshot();
        let mut candidate = self.state.app_config.normalized(&displays);
        let (selector, physical) = match request.target(&candidate, &displays) {
            Ok(target) => target,
            Err(error) => return ctx.reply(Err(error)),
        };
        if let Some(id) = &request.wallpaper_id
            && let Err(error) = self.load_saved_assignment(id)
        {
            return ctx.reply(Err(error));
        }
        if request.expected_wallpaper_id == request.wallpaper_id {
            return ctx.reply(Ok(self.all_snapshots()));
        }
        request.physical_display_id = Some(physical);
        request.assign(&mut candidate, selector);
        let work = self.capture_reconcile_work(
            candidate.clone(),
            self.state.wallpaper_configs.clone(),
            false,
        );
        if let Err(error) = work.predict(&displays) {
            return ctx.reply(Err(error));
        }
        let ticket = self.reserve_operation();
        let actor = ctx.actor_ref().clone();
        ctx.spawn(async move {
            match work.run().await {
                Ok(scenes) => actor
                    .ask(SavedAssignmentFinished {
                        ticket,
                        request,
                        candidate,
                        scenes,
                    })
                    .await
                    .map_err(receiving_error),
                Err(error) => {
                    coordinate_failure(&actor, ticket, &error, None).await;
                    Err(error)
                }
            }
        })
    }
}

impl<E: EngineFacade + Clone> Message<SavedAssignmentFinished> for BridgeActor<E> {
    type Reply = AllSnapshotsReply;

    async fn handle(
        &mut self,
        msg: SavedAssignmentFinished,
        ctx: &mut Context<Self, Self::Reply>,
    ) -> Self::Reply {
        let displays = self.engine.display_snapshot();
        if !self.operation_is_current(msg.ticket)
            || msg
                .request
                .target(&self.state.app_config.normalized(&displays), &displays)
                .is_err()
        {
            self.stale_operation(msg.ticket, ctx.actor_ref().clone());
            return Err(changed());
        }
        self.refresh_mouse_polling_policy();
        self.align_live_pause_with_policy().await;
        if let Err(error) = self.save_app_config(&msg.candidate) {
            // The renderer may already have moved. Reconcile from the actual
            // owner; never write a stale assignment over a later user command.
            self.fail_inline_operation(msg.ticket, &error, ctx.actor_ref().clone());
            return Err(error);
        }
        self.state.app_config = msg.candidate;
        for id in msg
            .request
            .expected_wallpaper_id
            .iter()
            .chain(&msg.request.wallpaper_id)
        {
            let enabled = self.state.enabled_selectors(id);
            if let Some(draft) = self.state.wallpaper_drafts.get_mut(id) {
                draft.follow_playback(enabled);
            }
        }
        let result = self.publish_operation_scenes(&msg.scenes).await;
        self.complete_inline_operation(msg.ticket, ctx.actor_ref().clone());
        result?;
        Ok(self.all_snapshots())
    }
}
