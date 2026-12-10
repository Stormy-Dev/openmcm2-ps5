//! OpenMCM2 PS5 diagnostic title: T1 (system) + T2 (GPU) in one console run.
//!
//! Every step is logged before it starts and when it ends — to /data/openmcm2/diag.log (C shell)
//! and, line by line over UDP, to the Mac (tools/logrecv.py) — so a hang or crash shows the step it
//! happened in. Checks, in order:
//!   T1  build/config, system info, Rust std (threads, time, hashing), file system rights in every
//!       folder the game might use, OpenMCM2 game data (counts and sizes only, never names or
//!       content), memory (how much the platform heap gives in 128 MiB steps).
//!   T2  wgpu on the static RADV (adapter, features, limits), present, then every OpenMCM2 shader
//!       (shaders/, made by mm2-viewer's own composition) compiled into every pipeline it has.
//!   T3  the DualSense: every button, stick and trigger for a few seconds (the screen follows the
//!       left stick); the speaker: two test tones through AudioOut, checking it keeps 48 kHz.
//! The screen shows blue while working, then green (all passed) or red (something failed).
//!
//! /data/openmcm2/diag.conf (optional, key=value): log_host, log_port, skip_shaders=1, skip_rt=1,
//! memory_limit_mib, skip_pad=1, skip_audio=1, pad_seconds.
// SPDX-License-Identifier: GPL-3.0-or-later

pub mod corpus {
    include!(concat!(env!("OUT_DIR"), "/corpus.rs"));
}
pub mod checks;
pub mod padaudio;
pub mod shadertest;

#[cfg(target_vendor = "sie")]
mod run;

// The log, the shell's calls and the GPU are every title's (mm2-ps5-sys).
#[cfg(target_vendor = "sie")]
pub(crate) use mm2_ps5_sys::gpu;
pub use mm2_ps5_sys::{platform, say, start_udp, step, DEFAULT_LOG_PORT};

use std::net::SocketAddrV4;

/// The settings in diag.conf (all optional).
#[derive(Debug, Clone)]
pub struct Config {
    pub log: Option<SocketAddrV4>,
    pub skip_shaders: bool,
    pub skip_rt: bool,
    pub memory_limit_mib: u64,
    pub skip_pad: bool,
    pub skip_audio: bool,
    pub pad_seconds: u64,
}

impl Config {
    pub fn parse(text: &str) -> (Config, Vec<String>) {
        let mut c = Config {
            log: None,
            skip_shaders: false,
            skip_rt: false,
            memory_limit_mib: 4096,
            skip_pad: false,
            skip_audio: false,
            pad_seconds: 15,
        };
        let mut problems = Vec::new();
        let (mut host, mut port) = (mm2_ps5_sys::build_log_host(), DEFAULT_LOG_PORT);
        for line in text.lines().map(str::trim).filter(|l| !l.is_empty() && !l.starts_with('#')) {
            let Some((k, v)) = line.split_once('=') else {
                problems.push(format!("not key=value: {line}"));
                continue;
            };
            let (k, v) = (k.trim(), v.trim());
            let ok = match k {
                "log_host" => v.parse().map(|ip| host = Some(ip)).is_ok(),
                "log_port" => v.parse().map(|p| port = p).is_ok(),
                "skip_shaders" => v.parse::<u8>().map(|b| c.skip_shaders = b != 0).is_ok(),
                "skip_rt" => v.parse::<u8>().map(|b| c.skip_rt = b != 0).is_ok(),
                "memory_limit_mib" => v.parse().map(|m| c.memory_limit_mib = m).is_ok(),
                "skip_pad" => v.parse::<u8>().map(|b| c.skip_pad = b != 0).is_ok(),
                "skip_audio" => v.parse::<u8>().map(|b| c.skip_audio = b != 0).is_ok(),
                "pad_seconds" => v.parse::<u64>().map(|s| c.pad_seconds = s.clamp(1, 120)).is_ok(),
                _ => false,
            };
            if !ok {
                problems.push(format!("ignored: {line}"));
            }
        }
        c.log = host.map(|ip| SocketAddrV4::new(ip, port));
        (c, problems)
    }
}

/// Entry from the C shell (shell/main.c). Returns the number of failed checks.
#[cfg(target_vendor = "sie")]
#[no_mangle]
pub extern "C" fn mm2_title_main(data_dir: *const std::ffi::c_char, title_dir: *const std::ffi::c_char) -> std::ffi::c_int {
    let data_dir = unsafe { std::ffi::CStr::from_ptr(data_dir) }.to_string_lossy().into_owned();
    let title_dir = unsafe { std::ffi::CStr::from_ptr(title_dir) }.to_string_lossy().into_owned();
    run::main(&data_dir, &title_dir) as std::ffi::c_int
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn config_defaults_and_overrides() {
        let (c, p) = Config::parse("");
        assert_eq!(c.log, mm2_ps5_sys::build_log_host().map(|h| SocketAddrV4::new(h, DEFAULT_LOG_PORT)));
        assert!(p.is_empty() && !c.skip_rt && !c.skip_shaders);
        let (c, p) = Config::parse("# x\nlog_host = 10.0.0.5\nlog_port=7000\nskip_rt=1\nbogus=2\nnokey\npad_seconds=500\nskip_audio=1\n");
        assert_eq!((c.pad_seconds, c.skip_audio, c.skip_pad), (120, true, false));
        assert_eq!(c.log.unwrap().to_string(), "10.0.0.5:7000");
        assert!(c.skip_rt);
        assert_eq!(p.len(), 2);
    }

    #[test]
    fn corpus_is_complete() {
        let plain = corpus::CORPUS.iter().filter(|c| !c.1).count();
        let rt = corpus::CORPUS.iter().filter(|c| c.1).count();
        assert_eq!((plain, rt), (22, 13), "re-run tools/dump-shaders.sh?");
    }
}
