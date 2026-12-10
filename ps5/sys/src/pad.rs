//! The DualSense through scePad, as RUFFLE5's hardware-verified shell/pad.c reads it: the state and
//! its button bits are platform-neutral (and tested on the Mac); the calls are console only.
// SPDX-License-Identifier: GPL-3.0-or-later

/// What shell/pad.c hands over (repr(C), the same layout as its `struct ps5_pad_state`). Sticks
/// and triggers 0..255, the sticks resting near 128, Y growing downwards.
#[repr(C)]
#[derive(Clone, Copy, Default, Debug, PartialEq)]
pub struct PadState {
    pub buttons: u32,
    pub left_x: u8,
    pub left_y: u8,
    pub right_x: u8,
    pub right_y: u8,
    pub left_trigger: u8,
    pub right_trigger: u8,
    pub touch_count: u8,
    pub touch_id: u8,
    pub touch_x: u16,
    pub touch_y: u16,
    pub connected: i32,
}

pub const L3: u32 = 0x0000_0002;
pub const R3: u32 = 0x0000_0004;
pub const OPTIONS: u32 = 0x0000_0008;
pub const UP: u32 = 0x0000_0010;
pub const RIGHT: u32 = 0x0000_0020;
pub const DOWN: u32 = 0x0000_0040;
pub const LEFT: u32 = 0x0000_0080;
pub const L2: u32 = 0x0000_0100;
pub const R2: u32 = 0x0000_0200;
pub const L1: u32 = 0x0000_0400;
pub const R1: u32 = 0x0000_0800;
pub const TRIANGLE: u32 = 0x0000_1000;
pub const CIRCLE: u32 = 0x0000_2000;
pub const CROSS: u32 = 0x0000_4000;
pub const SQUARE: u32 = 0x0000_8000;
pub const TOUCHPAD: u32 = 0x0010_0000;
/// Set while the system holds the pad (PS button overlay).
pub const INTERCEPTED: u32 = 0x8000_0000;

/// The console's button bits (PS5_RetroArch input_ps5.cpp, as RUFFLE5 uses them), with names.
pub const BUTTONS: [(u32, &str); 15] = [
    (L3, "L3"),
    (R3, "R3"),
    (OPTIONS, "Options"),
    (UP, "Up"),
    (RIGHT, "Right"),
    (DOWN, "Down"),
    (LEFT, "Left"),
    (L2, "L2"),
    (R2, "R2"),
    (L1, "L1"),
    (R1, "R1"),
    (TRIANGLE, "Triangle"),
    (CIRCLE, "Circle"),
    (CROSS, "Cross"),
    (SQUARE, "Square"),
];

/// The names of the buttons set in `bits`.
pub fn names(bits: u32) -> Vec<&'static str> {
    let mut v: Vec<&'static str> = BUTTONS.iter().filter(|(b, _)| bits & b != 0).map(|(_, n)| *n).collect();
    if bits & TOUCHPAD != 0 {
        v.push("Touchpad");
    }
    if bits & INTERCEPTED != 0 {
        v.push("(system)");
    }
    v
}

/// One read of the pad.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Read {
    /// A new state.
    New(PadState),
    /// Nothing new since the last read.
    Same,
    /// The read failed (the pad is gone, say).
    Refused,
}

#[cfg(target_vendor = "sie")]
mod console {
    use super::{PadState, Read};

    extern "C" {
        fn ps5_pad_init(detail: *mut i32) -> i32;
        fn ps5_pad_open(detail: *mut i32) -> i32;
        fn ps5_pad_read(out: *mut PadState) -> i32;
        fn ps5_pad_rumble(large: u8, small: u8) -> i32;
        fn ps5_pad_vibration_mode_rc() -> i32;
    }

    /// Starts the pad services: the user's id, or the failing step and its result.
    pub fn init() -> Result<i32, (i32, i32)> {
        let mut detail = 0;
        match unsafe { ps5_pad_init(&mut detail) } {
            0 => Ok(detail),
            step => Err((step, detail)),
        }
    }

    /// Opens the user's controller: its handle, or scePadOpen's result.
    pub fn open() -> Result<i32, i32> {
        let mut detail = 0;
        match unsafe { ps5_pad_open(&mut detail) } {
            0 => Ok(detail),
            _ => Err(detail),
        }
    }

    /// Runs the opened pad's heavy and light motors (0..255): scePadSetVibration's result.
    pub fn rumble(large: u8, small: u8) -> i32 {
        unsafe { ps5_pad_rumble(large, small) }
    }

    /// scePadSetVibrationMode's result when the pad was last opened (0: the motors are driven).
    pub fn vibration_mode_rc() -> i32 {
        unsafe { ps5_pad_vibration_mode_rc() }
    }

    /// Reads the controller opened by [`open`].
    pub fn read() -> Read {
        let mut s = PadState::default();
        match unsafe { ps5_pad_read(&mut s) } {
            1 => Read::New(s),
            0 => Read::Same,
            _ => Read::Refused,
        }
    }
}

#[cfg(target_vendor = "sie")]
pub use console::{init, open, read, rumble, vibration_mode_rc};

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_of_bits() {
        assert_eq!(names(CROSS | L1), vec!["L1", "Cross"]);
        assert_eq!(names(TOUCHPAD | INTERCEPTED), vec!["Touchpad", "(system)"]);
        assert!(names(0).is_empty());
    }
}
