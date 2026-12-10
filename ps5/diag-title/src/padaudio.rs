//! T3: the DualSense (scePad) and the speaker (AudioOut), through RUFFLE5's hardware-verified C
//! layer (shell/pad.c). The pure parts — button names, what a pad session saw, the test tone — are
//! platform-neutral and tested on the Mac; the console calls are behind `target_vendor = "sie"`.
// SPDX-License-Identifier: GPL-3.0-or-later

pub use mm2_ps5_sys::pad::{names, PadState, BUTTONS, INTERCEPTED, TOUCHPAD};

/// Everything a pad session saw: which buttons, how far each axis went.
#[derive(Debug, Default, Clone)]
pub struct Seen {
    pub samples: u32,
    pub buttons: u32,
    pub min: [u8; 6],
    pub max: [u8; 6],
    pub touches: u32,
    started: bool,
}

impl Seen {
    pub fn add(&mut self, s: &PadState) {
        let axes = [s.left_x, s.left_y, s.right_x, s.right_y, s.left_trigger, s.right_trigger];
        if !self.started {
            self.min = axes;
            self.max = axes;
            self.started = true;
        }
        for i in 0..6 {
            self.min[i] = self.min[i].min(axes[i]);
            self.max[i] = self.max[i].max(axes[i]);
        }
        self.samples += 1;
        self.buttons |= s.buttons & !INTERCEPTED;
        if s.touch_count > 0 {
            self.touches += 1;
        }
    }

    pub fn summary(&self) -> String {
        const AXES: [&str; 6] = ["LX", "LY", "RX", "RY", "L2", "R2"];
        let axes: Vec<String> = (0..6).map(|i| format!("{} {}..{}", AXES[i], self.min[i], self.max[i])).collect();
        let missing: Vec<&str> = BUTTONS.iter().filter(|(b, _)| self.buttons & b == 0).map(|(_, n)| *n).collect();
        format!(
            "{} samples; buttons seen [{}]; not pressed [{}]; axes {}; touch samples {}",
            self.samples,
            names(self.buttons).join(" "),
            missing.join(" "),
            axes.join(", "),
            self.touches
        )
    }
}

/// `frames` frames of interleaved s16 stereo: a sine at `hz`, continuing at `phase` (returned).
pub fn tone(hz: f32, frames: usize, phase: f32, volume: f32) -> (Vec<i16>, f32) {
    let step = hz * std::f32::consts::TAU / 48_000.0;
    let mut p = phase;
    let mut out = Vec::with_capacity(frames * 2);
    for _ in 0..frames {
        let v = (p.sin() * volume * i16::MAX as f32) as i16;
        out.push(v);
        out.push(v);
        p = (p + step) % std::f32::consts::TAU;
    }
    (out, p)
}

#[cfg(target_vendor = "sie")]
pub mod console {
    use super::*;
    use crate::{gpu, platform, say, step};
    use mm2_ps5_sys::{audio::Port, pad};
    use std::time::{Duration, Instant};

    /// Opens the pad and logs every change for `secs` seconds while the screen follows the left
    /// stick. Returns the number of failures (0 or 1).
    pub fn pad(g: &gpu::Gpu, secs: u64) -> u32 {
        step("pad: init");
        match pad::init() {
            Ok(user) => say(&format!("ok   pad services up, user {user}")),
            Err((rc, detail)) => {
                say(&format!("FAIL pad services: step {rc}, result {detail:#x}"));
                return 1;
            }
        }
        step("pad: open");
        let t = Instant::now();
        let mut opened = pad::open();
        for _ in 1..30 {
            if opened.is_ok() {
                break;
            }
            std::thread::sleep(Duration::from_millis(100));
            opened = pad::open();
        }
        match opened {
            Ok(handle) => say(&format!("ok   controller open (handle {handle}) after {:.0} ms", t.elapsed().as_secs_f64() * 1e3)),
            Err(detail) => {
                say(&format!("FAIL scePadOpen: {detail:#x} after {:.1} s", t.elapsed().as_secs_f64()));
                return 1;
            }
        }
        step("pad: interactive");
        say(&format!("     PRESS EVERY BUTTON, move both sticks and triggers: {secs} s (screen follows the left stick)"));
        platform::notify(&format!("OpenMCM2 Diag: press every button, move sticks + triggers ({secs} s)"));
        let mut seen = Seen::default();
        let mut last = PadState::default();
        let mut reads = (0u32, 0u32, 0u32);
        let t = Instant::now();
        while t.elapsed() < Duration::from_secs(secs) {
            match pad::read() {
                pad::Read::New(s) => {
                    reads.0 += 1;
                    seen.add(&s);
                    if s.buttons != last.buttons {
                        say(&format!("     pad: {:<40} sticks L {:>3},{:>3} R {:>3},{:>3} triggers {:>3},{:>3}", names(s.buttons).join(" "), s.left_x, s.left_y, s.right_x, s.right_y, s.left_trigger, s.right_trigger));
                    }
                    last = s;
                }
                pad::Read::Same => reads.1 += 1,
                pad::Read::Refused => reads.2 += 1,
            }
            let r = last.left_x as f64 / 255.0;
            let b = last.left_y as f64 / 255.0;
            let gr = last.right_trigger as f64 / 255.0;
            let _ = gpu::present_clear(g, r * 0.6, 0.1 + gr * 0.6, b * 0.6);
        }
        say(&format!("ok   pad reads: {} new, {} unchanged, {} refused", reads.0, reads.1, reads.2));
        say(&format!("     {}", seen.summary()));
        u32::from(reads.0 == 0 || reads.2 > 0)
    }

    /// Two tones through AudioOut: 440 Hz then 660 Hz, 1 s each; checks the output keeps 48 kHz.
    pub fn audio() -> u32 {
        step("audio: open");
        let mut port = None;
        for g in [1024u32, 512, 256] {
            match Port::open(g) {
                Ok(p) => {
                    port = Some(p);
                    break;
                }
                Err((step, detail)) => say(&format!("WARN AudioOut open with {g}-frame grains: step {step}, result {detail:#x}")),
            }
        }
        let Some(port) = port else {
            say("FAIL AudioOut would not open");
            return 1;
        };
        let grain = port.grain();
        say(&format!("ok   AudioOut port {}, {grain}-frame grains, 48 kHz s16 stereo", port.id()));
        step("audio: tones");
        platform::notify("OpenMCM2 Diag: two test tones now");
        let mut failures = 0;
        let mut phase = 0.0;
        for hz in [440.0f32, 660.0] {
            let t = Instant::now();
            let mut frames = 0usize;
            let mut refused = 0u32;
            while frames < 48_000 {
                let (buf, p) = tone(hz, grain as usize, phase, 0.25);
                phase = p;
                if !port.output(&buf) {
                    refused += 1;
                }
                frames += grain as usize;
            }
            let secs = t.elapsed().as_secs_f64();
            let rate = frames as f64 / secs;
            let ok = refused == 0 && (40_000.0..56_000.0).contains(&rate);
            failures += u32::from(!ok);
            say(&format!("{} {hz} Hz: {frames} frames in {secs:.2} s = {rate:.0} frames/s, {refused} refused", if ok { "ok  " } else { "FAIL" }));
        }
        let rc = port.close();
        say(&format!("     AudioOut closed ({rc:#x})"));
        failures
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_of_bits() {
        assert_eq!(names(0x4000 | 0x2000), vec!["Circle", "Cross"]);
        assert_eq!(names(TOUCHPAD | INTERCEPTED), vec!["Touchpad", "(system)"]);
        assert!(names(0).is_empty());
    }

    #[test]
    fn seen_tracks_buttons_and_axes() {
        let mut s = Seen::default();
        s.add(&PadState { buttons: 0x4000, left_x: 128, left_y: 128, right_x: 128, right_y: 128, ..Default::default() });
        s.add(&PadState { buttons: 0x0010 | INTERCEPTED, left_x: 0, left_y: 255, right_x: 128, right_y: 128, right_trigger: 255, touch_count: 1, ..Default::default() });
        assert_eq!(s.samples, 2);
        assert_eq!(s.buttons, 0x4010);
        assert_eq!((s.min[0], s.max[0], s.max[1], s.max[5]), (0, 128, 255, 255));
        let sum = s.summary();
        assert!(sum.contains("buttons seen [Up Cross]") && sum.contains("LX 0..128") && sum.contains("touch samples 1"), "{sum}");
        assert!(sum.contains("not pressed [L3 R3 Options"), "{sum}");
    }

    #[test]
    fn tone_is_continuous_and_bounded() {
        let (a, p) = tone(440.0, 1024, 0.0, 0.25);
        assert_eq!(a.len(), 2048);
        assert!(a.iter().all(|v| v.unsigned_abs() <= (i16::MAX as f32 * 0.25) as u16 + 1));
        assert_eq!(a[0], a[1]);
        let (b, _) = tone(440.0, 1, p, 0.25);
        let expect = ((p.sin()) * 0.25 * i16::MAX as f32) as i16;
        assert_eq!(b[0], expect);
        // no jump between grains: the step is ~0.0576 rad → at most ~0.0576*8191 ≈ 472
        let last = a[a.len() - 2] as i32;
        assert!((b[0] as i32 - last).abs() < 500);
    }
}
