//! The DualSense as the game reads a pad: what DirectInput gives for an Xbox pad (mm2-viewer's
//! `PadState`), from the console's state (mm2-ps5-sys `pad`).
// SPDX-License-Identifier: GPL-3.0-or-later

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use mm2_ps5_sys::pad as ps;
use mm2_viewer::{PadState, DPAD_DOWN, DPAD_LEFT, DPAD_RIGHT, DPAD_UP};
#[cfg(target_vendor = "sie")]
use mm2_viewer::{PadFamily, PadSource};

/// Each DualSense button and the DirectInput button it stands for: the face buttons in the Xbox
/// pad's places (✕ = A, ○ = B, □ = X, △ = Y), the shoulders, the touchpad's click as Back (the
/// Create button is the system's), Options as Start, the stick clicks, then the D-pad.
pub const MAP: [(u32, i32); 14] = [
    (ps::CROSS, 0),
    (ps::CIRCLE, 1),
    (ps::SQUARE, 2),
    (ps::TRIANGLE, 3),
    (ps::L1, 4),
    (ps::R1, 5),
    (ps::TOUCHPAD, 6),
    (ps::OPTIONS, 7),
    (ps::L3, 8),
    (ps::R3, 9),
    (ps::UP, DPAD_UP),
    (ps::DOWN, DPAD_DOWN),
    (ps::LEFT, DPAD_LEFT),
    (ps::RIGHT, DPAD_RIGHT),
];

/// A stick's 0..255 (resting near 128) as −1..1.
fn stick(v: u8) -> f32 {
    ((v as f32 - 127.5) / 127.5).clamp(-1.0, 1.0)
}

/// The console's pad state as the game reads it. While the system holds the pad (its menu over the
/// game), nothing is pressed.
pub fn to_game(s: &ps::PadState) -> PadState {
    if s.buttons & ps::INTERCEPTED != 0 {
        return PadState::default();
    }
    let buttons = MAP.iter().filter(|(b, _)| s.buttons & b != 0).fold(0u32, |m, &(_, n)| m | 1 << n);
    PadState {
        buttons,
        // Both Y axes grow downwards on the DualSense too: towards the rider.
        sticks: [stick(s.left_x), stick(s.left_y), stick(s.right_x), stick(s.right_y)],
        triggers: [s.left_trigger as f32 / 255.0, s.right_trigger as f32 / 255.0],
    }
}

/// How long to wait between tries to open the pad again once it is gone.
pub const RETRY: Duration = Duration::from_secs(2);

/// The DualSense as the game's pad source, over the console's `read` and `open` (passed in, so the
/// host's tests drive it): a pad that goes away (switched off, battery flat) is opened again every
/// [`RETRY`] until it is back, and so is one that was not there at the start. While the system's
/// menu has the pad, or there is no pad, `hold` is set (the run holds the race then, `Game::hold`).
pub struct Link<R, O, V> {
    read: R,
    open: O,
    /// The console's scePadSetVibration: heavy and light motor, 0..255, its result.
    vibrate: V,
    /// The motors as last sent (sent again only when they change).
    motors: [u8; 2],
    /// A refused vibration was logged already.
    vibrate_warned: bool,
    log: fn(&str),
    /// The pad as last read; none while it is gone.
    last: Option<PadState>,
    /// A handle is open.
    opened: bool,
    /// When to try `open` again.
    retry_at: Instant,
    /// The console has said "connected" at least once (only then does a 0 there mean gone).
    seen_connected: bool,
    /// The last sample said "not connected", after one that said it was.
    away: bool,
    /// The system's menu has the pad, or no pad is there: the race should stand still.
    pub hold: Arc<AtomicBool>,
}

impl<R: FnMut() -> ps::Read, O: FnMut() -> Result<i32, i32>, V: FnMut(u8, u8) -> i32> Link<R, O, V> {
    /// The pad as the start left it: `opened` if `open` worked then.
    pub fn new(read: R, open: O, vibrate: V, opened: bool, log: fn(&str)) -> Self {
        Link {
            read,
            open,
            vibrate,
            motors: [0; 2],
            vibrate_warned: false,
            log,
            last: opened.then(PadState::default),
            opened,
            retry_at: Instant::now() + RETRY,
            seen_connected: false,
            away: false,
            hold: Arc::new(AtomicBool::new(!opened)),
        }
    }

    /// This frame's state at `now`.
    pub fn poll(&mut self, now: Instant) -> Option<PadState> {
        if !self.opened {
            if now < self.retry_at {
                return None;
            }
            match (self.open)() {
                Ok(h) => {
                    (self.log)(&format!("ok   DualSense open again (handle {h})"));
                    self.opened = true;
                    self.last = Some(PadState::default());
                    self.motors = [0; 2];
                    self.hold.store(false, Ordering::Relaxed);
                    self.seen_connected = false;
                    self.away = false;
                }
                Err(_) => {
                    self.retry_at = now + RETRY;
                    return None;
                }
            }
        }
        match (self.read)() {
            ps::Read::New(s) => {
                self.seen_connected |= s.connected != 0;
                let away = self.seen_connected && s.connected == 0;
                if away != self.away {
                    (self.log)(if away { "     DualSense not connected" } else { "ok   DualSense connected again" });
                    self.away = away;
                }
                let system = s.buttons & ps::INTERCEPTED != 0;
                self.hold.store(system || away, Ordering::Relaxed);
                self.last = (!away).then(|| to_game(&s));
            }
            ps::Read::Same => {}
            ps::Read::Refused => {
                (self.log)("WARN DualSense read refused: the pad is gone, opening it again");
                self.opened = false;
                self.retry_at = now + RETRY;
                self.last = None;
                self.hold.store(true, Ordering::Relaxed);
            }
        }
        self.last
    }

    /// The game's vibration (heavy, light; 0 to 1) to the pad's motors, sent when it changes.
    pub fn set_motors(&mut self, strength: [f32; 2]) {
        let m = strength.map(|s| (s.clamp(0.0, 1.0) * 255.0).round() as u8);
        if !self.opened || m == self.motors {
            return;
        }
        self.motors = m;
        let rc = (self.vibrate)(m[0], m[1]);
        if rc < 0 && !self.vibrate_warned {
            self.vibrate_warned = true;
            (self.log)(&format!("WARN scePadSetVibration refused: {rc:#x} (no more of these)"));
        }
    }
}

#[cfg(target_vendor = "sie")]
impl<R: FnMut() -> ps::Read, O: FnMut() -> Result<i32, i32>, V: FnMut(u8, u8) -> i32> PadSource for Link<R, O, V> {
    fn read(&mut self) -> Option<PadState> {
        self.poll(Instant::now())
    }

    fn name(&self) -> String {
        "DualSense Wireless Controller".into()
    }

    fn family(&self) -> PadFamily {
        PadFamily::PlayStation
    }

    fn can_rumble(&self) -> bool {
        true
    }

    fn rumble(&mut self, strength: [f32; 2]) {
        self.set_motors(strength);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn buttons_go_to_the_xbox_pads_places() {
        let s = |buttons| ps::PadState { buttons, left_x: 128, left_y: 128, right_x: 128, right_y: 128, ..Default::default() };
        assert_eq!(to_game(&s(ps::CROSS)).buttons, 1);
        assert_eq!(to_game(&s(ps::CIRCLE | ps::TRIANGLE)).buttons, 0b1010);
        assert_eq!(to_game(&s(ps::OPTIONS)).buttons, 1 << 7);
        assert_eq!(to_game(&s(ps::UP | ps::RIGHT)).buttons, 1 << DPAD_UP | 1 << DPAD_RIGHT);
        // L2 and R2 are the triggers, not buttons.
        assert_eq!(to_game(&s(ps::L2 | ps::R2)).buttons, 0);
        // Every mapped button lands on its own bit.
        let all = MAP.iter().fold(0, |m, (b, _)| m | b);
        assert_eq!(to_game(&s(all)).buttons.count_ones(), 14);
    }

    #[test]
    fn sticks_and_triggers() {
        let p = to_game(&ps::PadState { left_x: 0, left_y: 255, right_x: 128, right_y: 127, left_trigger: 255, right_trigger: 0, ..Default::default() });
        assert_eq!(p.sticks[0], -1.0);
        assert_eq!(p.sticks[1], 1.0, "pulled back is down, positive");
        assert!(p.sticks[2].abs() < 0.01 && p.sticks[3].abs() < 0.01);
        assert_eq!(p.triggers, [1.0, 0.0]);
    }

    #[test]
    fn nothing_while_the_system_has_the_pad() {
        let p = to_game(&ps::PadState { buttons: ps::CROSS | ps::INTERCEPTED, left_x: 0, left_trigger: 255, ..Default::default() });
        assert_eq!(p, PadState::default());
    }

    fn link(reads: Vec<ps::Read>, opens: Vec<Result<i32, i32>>, opened: bool) -> Link<impl FnMut() -> ps::Read, impl FnMut() -> Result<i32, i32>, impl FnMut(u8, u8) -> i32> {
        let (mut reads, mut opens) = (reads.into_iter(), opens.into_iter());
        Link::new(move || reads.next().unwrap_or(ps::Read::Same), move || opens.next().unwrap_or(Err(-1)), |_, _| 0, opened, |_| {})
    }

    #[test]
    fn the_motors_get_each_change_once() {
        let sent = std::rc::Rc::new(std::cell::RefCell::new(Vec::new()));
        let s = sent.clone();
        let mut l = Link::new(|| ps::Read::Same, || Ok(1), move |a, b| { s.borrow_mut().push((a, b)); 0 }, true, |_| {});
        l.set_motors([0.0, 0.0]);
        l.set_motors([1.0, 0.5]);
        l.set_motors([1.0, 0.5]);
        l.set_motors([2.0, -1.0]);
        l.set_motors([0.0, 0.0]);
        assert_eq!(*sent.borrow(), [(255, 128), (255, 0), (0, 0)], "rest is the start; repeats and the clamp");
        let s2 = sent.clone();
        let mut gone = Link::new(|| ps::Read::Same, || Err(-1), move |a, b| { s2.borrow_mut().push((a, b)); 0 }, false, |_| {});
        gone.set_motors([1.0, 1.0]);
        assert_eq!(sent.borrow().len(), 3, "no pad, nothing sent");
    }

    fn sample(buttons: u32, connected: i32) -> ps::Read {
        ps::Read::New(ps::PadState { buttons, left_x: 128, left_y: 128, right_x: 128, right_y: 128, connected, ..Default::default() })
    }

    #[test]
    fn a_gone_pad_is_opened_again() {
        let t = Instant::now();
        let mut l = link(vec![sample(ps::CROSS, 1), ps::Read::Refused, sample(ps::CIRCLE, 1)], vec![Err(-5), Ok(7)], true);
        assert_eq!(l.poll(t).unwrap().buttons, 1);
        assert_eq!(l.poll(t), None, "refused: gone");
        assert!(l.hold.load(Ordering::Relaxed));
        assert_eq!(l.poll(t + RETRY / 2), None, "no try before RETRY");
        assert_eq!(l.poll(t + RETRY), None, "the first try fails");
        assert_eq!(l.poll(t + RETRY * 3 / 2), None, "and waits again");
        assert_eq!(l.poll(t + RETRY * 2).unwrap().buttons, 0b10, "open again, read");
    }

    #[test]
    fn a_pad_missing_at_the_start_is_looked_for() {
        let t = Instant::now();
        let mut l = link(vec![sample(ps::CROSS, 1)], vec![Ok(3)], false);
        assert_eq!(l.poll(t), None);
        assert!(l.hold.load(Ordering::Relaxed), "no pad: a race waits");
        assert_eq!(l.poll(t + RETRY * 2).unwrap().buttons, 1);
        assert!(!l.hold.load(Ordering::Relaxed));
    }

    #[test]
    fn not_connected_only_after_connected() {
        let t = Instant::now();
        // A console that never sets the field: the pad stays the game's.
        let mut l = link(vec![sample(ps::CROSS, 0), sample(ps::CROSS, 0)], vec![], true);
        assert!(l.poll(t).is_some() && l.poll(t).is_some());
        let mut l = link(vec![sample(ps::CROSS, 1), sample(ps::CROSS, 0), sample(ps::CIRCLE, 1)], vec![], true);
        let hold = l.hold.clone();
        assert!(l.poll(t).is_some());
        assert_eq!(l.poll(t), None, "switched off");
        assert!(hold.load(Ordering::Relaxed), "the race waits for the pad (seen on G10: it rode on)");
        assert_eq!(l.poll(t).unwrap().buttons, 0b10, "back");
        assert!(!hold.load(Ordering::Relaxed));
    }

    #[test]
    fn the_system_menu_is_flagged() {
        let t = Instant::now();
        let mut l = link(vec![sample(ps::CROSS | ps::INTERCEPTED, 1), ps::Read::Same, sample(0, 1)], vec![], true);
        let system = l.hold.clone();
        assert_eq!(l.poll(t), Some(PadState::default()));
        assert!(system.load(Ordering::Relaxed));
        l.poll(t);
        assert!(system.load(Ordering::Relaxed), "still, until a new sample");
        l.poll(t);
        assert!(!system.load(Ordering::Relaxed));
    }
}
