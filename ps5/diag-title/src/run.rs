//! The console run: T1 then T2, every step logged (see lib.rs).
// SPDX-License-Identifier: GPL-3.0-or-later

use crate::{checks, gpu, platform, say, shadertest, step, Config};
use std::path::Path;
use std::time::{Duration, Instant};

const BLUE: (f64, f64, f64) = (0.05, 0.15, 0.45);
const GREEN: (f64, f64, f64) = (0.05, 0.45, 0.12);
const RED: (f64, f64, f64) = (0.55, 0.05, 0.05);

/// Logs lines, counting the failed ones.
fn report(lines: checks::Lines, failures: &mut u32) {
    for (ok, line) in lines {
        if !ok {
            *failures += 1;
        }
        say(&format!("{} {line}", if ok { "ok  " } else { "FAIL" }));
    }
}

struct Logger;
impl log::Log for Logger {
    fn enabled(&self, m: &log::Metadata) -> bool {
        if m.target().starts_with("wgpu_hal") || m.target().starts_with("wgpu_core") {
            m.level() <= log::Level::Info
        } else {
            m.level() <= log::Level::Warn
        }
    }
    fn log(&self, r: &log::Record) {
        if self.enabled(r.metadata()) {
            say(&format!("[{} {}] {}", r.level(), r.target(), r.args()));
        }
    }
    fn flush(&self) {}
}
static LOGGER: Logger = Logger;

pub fn main(data_dir: &str, title_dir: &str) -> u32 {
    let mut failures = 0u32;
    step("start");
    say(&format!("openmcm2-ps5-diag build {} ({} shaders embedded)", crate::corpus::BUILD_ID, crate::corpus::CORPUS.len()));
    if log::set_logger(&LOGGER).is_ok() {
        log::set_max_level(log::LevelFilter::Info);
    }
    std::panic::set_hook(Box::new(|info| {
        let msg = info
            .payload()
            .downcast_ref::<&str>()
            .map(|s| s.to_string())
            .or_else(|| info.payload().downcast_ref::<String>().cloned())
            .unwrap_or_else(|| "(no message)".into());
        let at = info.location().map(|l| format!("{}:{}", l.file(), l.line())).unwrap_or_default();
        say(&format!("*** PANIC at {at}: {msg}"));
        platform::notify(&format!("OpenMCM2 Diag: panic: {msg}"));
    }));

    step("config");
    let conf_path = Path::new(data_dir).join("diag.conf");
    let (config, problems) = match std::fs::read_to_string(&conf_path) {
        Ok(text) => Config::parse(&text),
        Err(e) => {
            say(&format!("ok   no {} ({e}): defaults", conf_path.display()));
            Config::parse("")
        }
    };
    for p in problems {
        say(&format!("WARN diag.conf {p}"));
    }
    match config.log.map(|to| (to, crate::start_udp(to))) {
        Some((to, Ok(()))) => say(&format!("ok   UDP log to {to} (build {})", crate::corpus::BUILD_ID)),
        Some((to, Err(e))) => {
            failures += 1;
            say(&format!("FAIL UDP log to {to}: {e}"));
        }
        None => say("     UDP log off (log_host= in diag.conf, or MM2_LOG_HOST at build time)"),
    }
    say(&format!("     config {config:?}"));

    step("system");
    say(&format!("ok   {}", platform::sysinfo()));
    say(&format!("ok   {}", platform::heapinfo()));

    step("std");
    report(checks::std_checks(), &mut failures);

    step("file system");
    report(checks::fs_probe(Path::new(data_dir), true, true), &mut failures);
    report(checks::fs_probe(Path::new(title_dir), false, false), &mut failures);
    for dir in ["/app0", "/download0", "/data", "/mnt/usb0", "/mnt/usb1", "/user/download"] {
        report(checks::fs_probe(Path::new(dir), false, false), &mut failures);
    }

    step("game data");
    for dir in [
        format!("{data_dir}/game"),
        format!("{title_dir}/game"),
        "/mnt/usb0/openmcm2/game".into(),
        "/mnt/usb1/openmcm2/game".into(),
    ] {
        report(checks::gamedata_probe(Path::new(&dir)), &mut failures);
    }

    step("memory");
    report(checks::memory_probe(config.memory_limit_mib), &mut failures);
    say(&format!("     after: {}", platform::heapinfo()));

    step("gpu: create");
    let t = Instant::now();
    let gpu = match gpu::create() {
        Ok(g) => g,
        Err(e) => {
            say(&format!("FAIL wgpu on RADV: {e}"));
            platform::notify("OpenMCM2 Diag: GPU did not start (see log)");
            return failures + 1;
        }
    };
    say(&format!("ok   wgpu on RADV in {:.0} ms: {}x{} {:?}", t.elapsed().as_secs_f64() * 1e3, gpu.width, gpu.height, gpu.format));
    say(&format!("     {}", gpu.report));
    say(&format!("     adapter {:?}", gpu.adapter.get_info()));
    say(&format!("     device features {:?}", gpu.device.features()));
    say(&format!("     device limits {:?}", gpu.device.limits()));
    gpu.device.on_uncaptured_error(std::sync::Arc::new(|e: wgpu::Error| say(&format!("FAIL uncaptured wgpu error: {e}"))));

    step("gpu: present");
    let t = Instant::now();
    let mut frames = 0u32;
    let mut present_failed = None;
    while t.elapsed() < Duration::from_secs(2) {
        let k = (t.elapsed().as_secs_f64() * 3.0).sin() * 0.1;
        if let Err(e) = gpu::present_clear(&gpu, BLUE.0, BLUE.1 + k.abs(), BLUE.2) {
            present_failed = Some(e);
            break;
        }
        frames += 1;
    }
    match present_failed {
        Some(e) => {
            failures += 1;
            say(&format!("FAIL present after {frames} frames: {e}"));
        }
        None => say(&format!("ok   {frames} frames in {:.1} s = {:.1} fps", t.elapsed().as_secs_f64(), frames as f64 / t.elapsed().as_secs_f64())),
    }

    let rays = gpu.device.features().contains(wgpu::Features::EXPERIMENTAL_RAY_QUERY);
    if config.skip_shaders {
        say("     shaders skipped (diag.conf skip_shaders=1)");
    } else {
        step("gpu: shaders");
        say(&format!("     ray query on this device: {rays}; ray-traced shaders {}", if rays && !config.skip_rt { "included" } else { "skipped" }));
        let total = crate::corpus::CORPUS.len();
        let (mut ok, mut failed, mut slowest) = (0u32, 0u32, (0.0f64, String::new()));
        let t_all = Instant::now();
        for (i, (name, rt, source)) in crate::corpus::CORPUS.iter().enumerate() {
            if *rt && (!rays || config.skip_rt) {
                continue;
            }
            let shade = (i as f64 / total as f64) * 0.4;
            let _ = gpu::present_clear(&gpu, BLUE.0, BLUE.1 + shade, BLUE.2 + shade);
            let outcomes = shadertest::run_shader(&gpu.device, name, source, &mut |what| platform::crash_step(&format!("shader {what}")));
            for o in outcomes {
                if o.ok {
                    ok += 1;
                    if o.ms > slowest.0 {
                        slowest = (o.ms, format!("{} / {}", o.shader, o.plan));
                    }
                    say(&format!("ok   {:<34} {:<34} {:>8.1} ms", o.shader, o.plan, o.ms));
                } else {
                    failed += 1;
                    say(&format!("FAIL {:<34} {:<34} {}", o.shader, o.plan, o.error.unwrap_or_default()));
                }
            }
        }
        failures += failed;
        say(&format!(
            "     shaders: {ok} ok, {failed} failed in {:.1} s; slowest {:.0} ms ({})",
            t_all.elapsed().as_secs_f64(),
            slowest.0,
            slowest.1
        ));
    }

    if config.skip_pad {
        say("     pad skipped (diag.conf skip_pad=1)");
    } else {
        failures += crate::padaudio::console::pad(&gpu, config.pad_seconds);
    }
    let _ = gpu::present_clear(&gpu, BLUE.0, BLUE.1, BLUE.2);
    if config.skip_audio {
        say("     audio skipped (diag.conf skip_audio=1)");
    } else {
        failures += crate::padaudio::console::audio();
    }

    step("done");
    say(&format!("     after GPU: {}", platform::heapinfo()));
    let colour = if failures == 0 { GREEN } else { RED };
    let summary = format!("OpenMCM2 Diag {}: {} ({failures} failed)", crate::corpus::BUILD_ID, if failures == 0 { "ALL OK" } else { "FAILURES" });
    say(&format!("DONE {summary}"));
    platform::notify(&summary);
    let t = Instant::now();
    while t.elapsed() < Duration::from_secs(8) {
        if gpu::present_clear(&gpu, colour.0, colour.1, colour.2).is_err() {
            break;
        }
    }
    say("     exiting to the home screen");
    failures
}
