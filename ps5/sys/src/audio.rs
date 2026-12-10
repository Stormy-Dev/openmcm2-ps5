//! AudioOut through RUFFLE5's shell/pad.c: one port, 48 kHz, interleaved s16 stereo, a fixed
//! number of frames per output (the grain). `output` blocks until the port takes the next grain,
//! so a loop of outputs keeps the 48 kHz pace (console test T3: ~48000 frames/s).
// SPDX-License-Identifier: GPL-3.0-or-later

/// The output's rate.
pub const RATE: u32 = 48_000;

/// Interleaved f32 stereo (−1..1) to s16, clamped.
pub fn to_s16(from: &[f32], to: &mut [i16]) {
    for (o, &v) in to.iter_mut().zip(from) {
        *o = (v.clamp(-1.0, 1.0) * i16::MAX as f32) as i16;
    }
}

#[cfg(target_vendor = "sie")]
mod console {
    extern "C" {
        fn ps5_audio_open(frames: u32, detail: *mut i32) -> i32;
        fn ps5_audio_output(port: i32, frames: *const i16) -> i32;
        fn ps5_audio_close(port: i32) -> i32;
    }

    /// An open AudioOut port.
    pub struct Port {
        port: i32,
        grain: u32,
    }

    impl Port {
        /// Opens a port taking `grain` frames per output: or the failing step and its result.
        pub fn open(grain: u32) -> Result<Port, (i32, i32)> {
            let mut detail = 0;
            match unsafe { ps5_audio_open(grain, &mut detail) } {
                port if port >= 0 => Ok(Port { port, grain }),
                step => Err((step, detail)),
            }
        }

        pub fn id(&self) -> i32 {
            self.port
        }

        pub fn grain(&self) -> u32 {
            self.grain
        }

        /// Plays one grain (`grain` frames, interleaved stereo); waits for the port. False when
        /// the port refused it.
        pub fn output(&self, frames: &[i16]) -> bool {
            assert_eq!(frames.len(), self.grain as usize * 2, "one grain of stereo frames");
            unsafe { ps5_audio_output(self.port, frames.as_ptr()) >= 0 }
        }

        /// Plays a grain of silence and closes the port: sceAudioOutClose's result.
        pub fn close(self) -> i32 {
            let silence = vec![0i16; self.grain as usize * 2];
            let port = self.port;
            std::mem::forget(self);
            unsafe {
                ps5_audio_output(port, silence.as_ptr());
                ps5_audio_close(port)
            }
        }
    }

    impl Drop for Port {
        fn drop(&mut self) {
            unsafe { ps5_audio_close(self.port) };
        }
    }
}

#[cfg(target_vendor = "sie")]
pub use console::Port;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn s16_from_float_is_clamped() {
        let mut out = [0i16; 4];
        to_s16(&[0.0, 1.0, -2.0, 0.5], &mut out);
        assert_eq!(out, [0, i16::MAX, -i16::MAX, i16::MAX / 2]);
    }
}
