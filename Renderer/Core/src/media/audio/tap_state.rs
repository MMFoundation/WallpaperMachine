//! What the capture backend holds, read once for each decision about the tap.

use super::AudioCaptureBackend;

/// What the backend reports right now: whether its tap runs, whether a
/// teardown left cleanup pending, and whether it idles because its target app
/// plays nothing. The three are independent and every combination is kept: a
/// tap can still run while its cleanup is pending.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct TapState {
    pub(super) running: bool,
    pub(super) cleanup: bool,
    pub(super) idle_for_target: bool,
}

impl TapState {
    pub(super) fn read<B: AudioCaptureBackend>(backend: &B) -> Self {
        Self {
            running: backend.is_running(),
            cleanup: backend.has_pending_cleanup(),
            idle_for_target: backend.is_idle_for_target(),
        }
    }

    /// Healthy capture: the tap runs and no cleanup is pending.
    pub(super) fn capturing(self) -> bool {
        self.running && !self.cleanup
    }

    /// Whether a stop has something to release: a tap, unfinished cleanup or
    /// an idle wait for the target app.
    pub(super) fn holds_resources(self) -> bool {
        self.running || self.cleanup || self.idle_for_target
    }

    /// Capture is where it was asked to be, so an owed rebuild is paid.
    pub(super) fn settled(self) -> bool {
        self.capturing() || self.idle_for_target
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn each_tap_state_answers_the_three_questions() {
        // (running, cleanup, idle_for_target) => (capturing, holds_resources, settled)
        let table = [
            ((false, false, false), (false, false, false)),
            ((true, false, false), (true, true, true)),
            ((false, true, false), (false, true, false)),
            ((false, false, true), (false, true, true)),
            ((true, true, false), (false, true, false)),
            ((true, false, true), (true, true, true)),
            ((false, true, true), (false, true, true)),
            ((true, true, true), (false, true, true)),
        ];
        for ((running, cleanup, idle_for_target), expected) in table {
            let tap = TapState {
                running,
                cleanup,
                idle_for_target,
            };
            let answers = (tap.capturing(), tap.holds_resources(), tap.settled());
            assert_eq!(answers, expected, "{tap:?}");
        }
    }
}
