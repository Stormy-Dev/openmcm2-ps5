//! What every OpenMCM2 PS5 title shares, over the C shell (shell/*.c):
//! - the log: each line to the shell's log file and, numbered, over UDP to the Mac
//!   (tools/logrecv.py); numbered steps that the crash handler names;
//! - [`platform`]: toasts, system and heap information, the crash handler's socket;
//! - [`gpu`]: wgpu on the statically linked RADV, drawing to VideoOut (console only);
//! - [`pad`]: the DualSense through scePad; [`audio`]: AudioOut, 48 kHz s16 stereo;
//! - the `getrandom` backend the console needs (console only).
//! The parts without console calls build and test on the Mac.
// SPDX-License-Identifier: GPL-3.0-or-later
// The console refuses fd 2 to the title (dup2 gives EPERM), so the game's eprintln!/println! lines
// are caught where std's print macros look first (see capture_prints).
#![cfg_attr(target_vendor = "sie", feature(internal_output_capture))]

pub mod audio;
pub mod pad;
pub mod platform;

#[cfg(target_vendor = "sie")]
pub mod gpu;
#[cfg(target_vendor = "sie")]
mod random;

use std::net::{SocketAddrV4, UdpSocket};
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::Instant;

/// The UDP log's port (tools/logrecv.py listens there).
pub const DEFAULT_LOG_PORT: u16 = 9930;

/// The diagnostics title's log host when its diag.conf names none: the developer's own machine,
/// given at build time (MM2_LOG_HOST in tools/local.env, never committed). None in other builds.
pub fn build_log_host() -> Option<std::net::Ipv4Addr> {
    option_env!("MM2_LOG_HOST").and_then(|h| h.parse().ok())
}

struct Udp {
    sock: UdpSocket,
    dest: SocketAddrV4,
}

static T0: OnceLock<Instant> = OnceLock::new();
static UDP: Mutex<Option<Udp>> = Mutex::new(None);
static SEQ: AtomicU32 = AtomicU32::new(0);
static STEP: AtomicU32 = AtomicU32::new(0);

/// One log line: time since start, to the file and the Mac.
pub fn say(s: &str) {
    let t = T0.get_or_init(Instant::now).elapsed().as_millis();
    for part in s.lines() {
        let line = format!("[{t:>7} ms] {part}");
        platform::log_line(&line);
        if let Ok(guard) = UDP.lock() {
            if let Some(u) = guard.as_ref() {
                let seq = SEQ.fetch_add(1, Ordering::Relaxed);
                let _ = u.sock.send_to(format!("{seq:05} {line}\n").as_bytes(), u.dest);
            }
        }
    }
}

/// Starts a numbered step: logged, and named to the crash handler.
pub fn step(name: &str) {
    let n = STEP.fetch_add(1, Ordering::Relaxed) + 1;
    platform::crash_step(name);
    say(&format!("STEP {n:02} {name}"));
}

/// Sends every following line to `dest` too (and lets the crash handler use the socket).
pub fn start_udp(dest: SocketAddrV4) -> Result<(), String> {
    let sock = UdpSocket::bind("0.0.0.0:0").map_err(|e| format!("bind: {e}"))?;
    platform::crash_udp(&sock, dest);
    *UDP.lock().map_err(|_| "log lock poisoned")? = Some(Udp { sock, dest });
    Ok(())
}

/// Logs a panic's message and place before the title aborts (panic = "abort": the crash handler
/// then names the signal and the step).
pub fn log_panics() {
    std::panic::set_hook(Box::new(|info| say(&format!("*** PANIC {info}"))));
}

/// Everything later written to stderr (fd 2) becomes log lines, each after `prefix`: what a
/// library prints with `eprintln!` reaches the log file and the Mac. The shell keeps its own copy
/// of the old stderr (shell/main.c), so its lines do not come round again.
#[cfg(unix)]
pub fn capture_stderr(prefix: &'static str) -> std::io::Result<()> {
    match capture_fd2(prefix) {
        Ok(()) => Ok(()),
        #[cfg(target_vendor = "sie")]
        Err(e) => match capture_prints(prefix) {
            Ok(()) => {
                say(&format!("     stderr refused ({e}); print!/eprint! lines of this thread are caught instead"));
                Ok(())
            }
            Err(_) => Err(e),
        },
        #[cfg(not(target_vendor = "sie"))]
        Err(e) => Err(e),
    }
}

/// std's print macros write to a buffer of ours instead of fd 1 and 2, in this thread only (the
/// nightly std does not hand it on to new threads, tried on the Mac); a thread sends the buffer's lines to
/// the log five times a second. Only the macros are caught, which is what the game uses.
#[cfg(target_vendor = "sie")]
fn capture_prints(prefix: &'static str) -> std::io::Result<()> {
    use std::sync::{Arc, Mutex};
    let sink = Arc::new(Mutex::new(Vec::<u8>::new()));
    std::io::set_output_capture(Some(sink.clone()));
    let drain = sink.clone();
    let spawned = std::thread::Builder::new().name("prints".into()).spawn(move || {
        // This thread's own prints (none) needn't loop back.
        std::io::set_output_capture(None);
        let mut rest = Vec::new();
        loop {
            std::thread::sleep(std::time::Duration::from_millis(200));
            if let Ok(mut b) = drain.lock() {
                rest.extend(b.drain(..));
            }
            while let Some(i) = rest.iter().position(|&c| c == b'\n') {
                let line: Vec<u8> = rest.drain(..=i).collect();
                say(&format!("{prefix}{}", String::from_utf8_lossy(&line[..line.len() - 1])));
            }
        }
    });
    if let Err(e) = spawned {
        std::io::set_output_capture(None);
        return Err(e);
    }
    Ok(())
}

fn capture_fd2(prefix: &'static str) -> std::io::Result<()> {
    use std::os::fd::AsRawFd;
    extern "C" {
        fn dup2(from: i32, to: i32) -> i32;
    }
    extern "C" {
        fn close(fd: i32) -> i32;
    }
    let (reader, writer) = std::io::pipe().map_err(|e| std::io::Error::new(e.kind(), format!("pipe: {e}")))?;
    if unsafe { dup2(writer.as_raw_fd(), 2) } < 0 {
        let refused = std::io::Error::last_os_error();
        // Not dup2 onto it, then: fd 2 closed, and the next pipe's write end takes the lowest free
        // number, which is 2.
        drop(writer);
        drop(reader);
        unsafe { close(2) };
        let (reader2, writer2) = std::io::pipe().map_err(|e| std::io::Error::new(e.kind(), format!("dup2: {refused}; pipe again: {e}")))?;
        let (r_fd, w_fd) = (reader2.as_raw_fd(), writer2.as_raw_fd());
        if r_fd != 2 && w_fd != 2 {
            return Err(std::io::Error::other(format!("dup2: {refused}; after close(2) the pipe is {r_fd}/{w_fd}")));
        }
        if r_fd == 2 {
            // The read end took 2: move it, then the write end onto 2 is again dup2's job; give up.
            return Err(std::io::Error::other(format!("dup2: {refused}; after close(2) fd 2 went to the read end")));
        }
        std::mem::forget(writer2); // fd 2 is the pipe's write end now, for good
        return spawn_reader(reader2, prefix);
    }
    drop(writer); // fd 2 holds the pipe open now
    spawn_reader(reader, prefix)
}

fn spawn_reader(reader: std::io::PipeReader, prefix: &'static str) -> std::io::Result<()> {
    use std::io::BufRead;
    std::thread::Builder::new().name("stderr".into()).spawn(move || {
        for line in std::io::BufReader::new(reader).lines() {
            match line {
                Ok(l) => say(&format!("{prefix}{l}")),
                Err(_) => break,
            }
        }
    })?;
    Ok(())
}
