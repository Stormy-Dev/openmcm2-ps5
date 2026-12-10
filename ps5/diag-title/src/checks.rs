//! T1 checks that need no GPU: Rust std, file system, game data, memory. Platform-neutral, so they
//! run as tests on the Mac too. Each returns lines of `(passed, text)`; a `false` counts as a failure
//! only where the check says so (a folder that may legitimately be missing is reported, not failed).
// SPDX-License-Identifier: GPL-3.0-or-later

use std::collections::HashMap;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::time::Instant;

pub type Lines = Vec<(bool, String)>;

/// Threads, time, hashing (std's RandomState needs the getrandom backend), env.
pub fn std_checks() -> Lines {
    let mut out = Lines::new();
    let cpus = std::thread::available_parallelism().map(|n| n.get()).unwrap_or(0);
    out.push((cpus > 0, format!("available_parallelism = {cpus}")));

    let t = Instant::now();
    let handles: Vec<_> = (0..8u64)
        .map(|i| {
            std::thread::Builder::new()
                .name(format!("diag-{i}"))
                .stack_size(2 << 20)
                .spawn(move || (0..2_000_000u64).fold(i, |a, x| a.wrapping_mul(31).wrapping_add(x)))
        })
        .collect();
    let mut joined = 0;
    let mut spawn_err = None;
    for h in handles {
        match h {
            Ok(h) => {
                if h.join().is_ok() {
                    joined += 1;
                }
            }
            Err(e) => spawn_err = Some(e.to_string()),
        }
    }
    out.push((
        joined == 8,
        format!("8 threads spawned+joined: {joined} ok in {:.1} ms{}", t.elapsed().as_secs_f64() * 1e3, spawn_err.map(|e| format!(", spawn error: {e}")).unwrap_or_default()),
    ));

    let m = std::sync::Arc::new(std::sync::Mutex::new(0u64));
    let hs: Vec<_> = (0..4)
        .map(|_| {
            let m = m.clone();
            std::thread::spawn(move || {
                for _ in 0..10_000 {
                    *m.lock().unwrap() += 1;
                }
            })
        })
        .collect();
    let all = hs.into_iter().all(|h| h.join().is_ok());
    let v = *m.lock().unwrap();
    out.push((all && v == 40_000, format!("mutex across 4 threads: {v} (want 40000)")));

    let mut finest = u128::MAX;
    let mut last = Instant::now();
    for _ in 0..10_000 {
        let now = Instant::now();
        let d = now.duration_since(last).as_nanos();
        if d > 0 {
            finest = finest.min(d);
        }
        last = now;
    }
    out.push((finest < 1_000_000, format!("Instant resolution: {finest} ns")));
    let st = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
    out.push((st > 1_700_000_000, format!("SystemTime: {st} s since 1970")));

    let mut h: HashMap<u32, u32> = HashMap::new();
    for i in 0..1000 {
        h.insert(i, i * 2);
    }
    out.push((h.len() == 1000 && h[&999] == 1998, "HashMap with RandomState (getrandom backend)".into()));

    let cwd = std::env::current_dir().map(|p| p.display().to_string()).unwrap_or_else(|e| format!("error: {e}"));
    out.push((true, format!("current_dir = {cwd}; args = {:?}", std::env::args().collect::<Vec<_>>())));
    let home = std::env::var("HOME").unwrap_or_else(|_| "(unset)".into());
    out.push((true, format!("HOME = {home}")));
    out
}

/// How a folder may be used: listed, written, read back, removed. `must` marks folders the game
/// needs (a failure there counts); the others are only reported.
pub fn fs_probe(dir: &Path, must_write: bool, big_test: bool) -> Lines {
    let mut out = Lines::new();
    let d = dir.display();
    match std::fs::metadata(dir) {
        Ok(m) => out.push((true, format!("{d}: exists, dir={}, readonly={}", m.is_dir(), m.permissions().readonly()))),
        Err(e) => {
            out.push((!must_write, format!("{d}: {e}")));
            return out;
        }
    }
    match std::fs::read_dir(dir) {
        Ok(rd) => {
            let mut n = 0;
            let mut errs = 0;
            for e in rd.take(5000) {
                match e {
                    Ok(_) => n += 1,
                    Err(_) => errs += 1,
                }
            }
            out.push((errs == 0, format!("{d}: read_dir lists {n} entries ({errs} errors)")));
        }
        Err(e) => out.push((false, format!("{d}: read_dir: {e}"))),
    }
    let probe = dir.join(".openmcm2-diag-probe");
    let data: Vec<u8> = (0..4096u32).map(|i| (i * 7 % 251) as u8).collect();
    let write = std::fs::File::create(&probe).and_then(|mut f| f.write_all(&data).and_then(|_| f.sync_all()));
    match write {
        Ok(()) => {
            let back = std::fs::read(&probe);
            let same = back.as_ref().is_ok_and(|b| *b == data);
            let removed = std::fs::remove_file(&probe);
            out.push((same && removed.is_ok(), format!("{d}: write+read+remove 4 KiB: read back {}, remove {:?}", if same { "same" } else { "DIFFERENT" }, removed.err().map(|e| e.to_string()))));
        }
        Err(e) => out.push((!must_write, format!("{d}: not writable: {e}"))),
    }
    if big_test {
        out.extend(throughput(dir));
    }
    out
}

/// 64 MiB written and read back in 1 MiB blocks: the folder's speed.
fn throughput(dir: &Path) -> Lines {
    let path = dir.join(".openmcm2-diag-speed");
    let block: Vec<u8> = (0..(1 << 20)).map(|i: u32| (i % 253) as u8).collect();
    let t = Instant::now();
    let w = std::fs::File::create(&path).and_then(|mut f| {
        for _ in 0..64 {
            f.write_all(&block)?;
        }
        f.sync_all()
    });
    let wt = t.elapsed().as_secs_f64();
    let res = match w {
        Err(e) => vec![(false, format!("{}: 64 MiB write: {e}", dir.display()))],
        Ok(()) => {
            let t = Instant::now();
            let mut buf = vec![0u8; 1 << 20];
            let mut total = 0usize;
            let r = std::fs::File::open(&path).and_then(|mut f| loop {
                let n = f.read(&mut buf)?;
                if n == 0 {
                    break Ok(());
                }
                total += n;
            });
            let rt = t.elapsed().as_secs_f64();
            vec![(
                r.is_ok() && total == 64 << 20,
                format!("{}: 64 MiB write {:.0} MB/s, read {:.0} MB/s (read {total} bytes{})", dir.display(), 64.0 / wt, 64.0 / rt, r.err().map(|e| format!(", error {e}")).unwrap_or_default()),
            )]
        }
    };
    let _ = std::fs::remove_file(&path);
    res
}

/// A game-data folder: file count, total size, the largest file's read speed. Never names or
/// content (CLAUDE.md: no game data in logs).
pub fn gamedata_probe(dir: &Path) -> Lines {
    let d = dir.display();
    if !dir.is_dir() {
        return vec![(true, format!("{d}: no game data here"))];
    }
    let mut files = 0u64;
    let mut bytes = 0u64;
    let mut largest: Option<(u64, PathBuf)> = None;
    let mut errors = 0u64;
    let mut stack = vec![(dir.to_path_buf(), 0)];
    while let Some((p, depth)) = stack.pop() {
        let Ok(rd) = std::fs::read_dir(&p) else {
            errors += 1;
            continue;
        };
        for e in rd.flatten() {
            let path = e.path();
            match e.metadata() {
                Ok(m) if m.is_dir() && depth < 6 => stack.push((path, depth + 1)),
                Ok(m) if m.is_file() => {
                    files += 1;
                    bytes += m.len();
                    if largest.as_ref().is_none_or(|l| m.len() > l.0) {
                        largest = Some((m.len(), path));
                    }
                }
                Ok(_) => {}
                Err(_) => errors += 1,
            }
        }
    }
    let mut out = vec![(errors == 0 && files > 0, format!("{d}: {files} files, {} MiB, {errors} unreadable entries", bytes >> 20))];
    if let Some((len, path)) = largest {
        let t = Instant::now();
        let r = std::fs::read(&path);
        let s = t.elapsed().as_secs_f64();
        out.push((r.as_ref().is_ok_and(|b| b.len() as u64 == len), format!("{d}: largest file ({} KiB) read in {:.1} ms = {:.0} MB/s", len >> 10, s * 1e3, len as f64 / 1e6 / s.max(1e-9))));
    }
    out
}

/// How much memory the allocator gives, in 128 MiB steps up to `limit_mib`, each page touched.
/// Uses try_reserve, so running out is a result, not an abort.
pub fn memory_probe(limit_mib: u64) -> Lines {
    const STEP: usize = 128 << 20;
    let mut held: Vec<Vec<u8>> = Vec::new();
    let t = Instant::now();
    let mut why = String::from("limit reached");
    while (held.len() as u64 * 128) < limit_mib {
        let mut v: Vec<u8> = Vec::new();
        if let Err(e) = v.try_reserve_exact(STEP) {
            why = format!("allocator refused: {e}");
            break;
        }
        // SAFETY: capacity is STEP; every byte is written below before it is read.
        unsafe { v.set_len(STEP) };
        for i in (0..STEP).step_by(4096) {
            v[i] = (i >> 12) as u8;
        }
        held.push(v);
    }
    let got = held.len() as u64 * 128;
    let ok = held.iter().enumerate().all(|(_, v)| (0..STEP).step_by(1 << 20).all(|i| v[i] == (i >> 12) as u8));
    let secs = t.elapsed().as_secs_f64();
    drop(held);
    vec![(got >= 1024 && ok, format!("allocated and touched {got} MiB in {secs:.2} s ({why}); contents {}", if ok { "intact" } else { "CORRUPT" }))]
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn std_checks_pass_on_the_host() {
        for (ok, line) in std_checks() {
            assert!(ok, "{line}");
        }
    }

    #[test]
    fn fs_probe_reports_writable_and_missing() {
        let dir = std::env::temp_dir().join(format!("mm2diag-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let lines = fs_probe(&dir, true, true);
        assert!(lines.iter().all(|l| l.0), "{lines:?}");
        assert!(!dir.join(".openmcm2-diag-probe").exists() && !dir.join(".openmcm2-diag-speed").exists());
        let missing = fs_probe(&dir.join("nope"), false, false);
        assert!(missing.len() == 1 && missing[0].0);
        assert!(!fs_probe(&dir.join("nope"), true, false)[0].0);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn gamedata_probe_counts_without_names() {
        let dir = std::env::temp_dir().join(format!("mm2game-{}", std::process::id()));
        std::fs::create_dir_all(dir.join("sub")).unwrap();
        std::fs::write(dir.join("SECRET_NAME.RES"), vec![1u8; 3000]).unwrap();
        std::fs::write(dir.join("sub").join("b.cab"), vec![2u8; 10]).unwrap();
        let lines = gamedata_probe(&dir);
        assert!(lines.iter().all(|l| l.0), "{lines:?}");
        assert!(lines[0].1.contains("2 files"));
        assert!(lines.iter().all(|l| !l.1.contains("SECRET") && !l.1.contains("cab")), "names leaked: {lines:?}");
        std::fs::remove_dir_all(&dir).unwrap();
        assert!(gamedata_probe(&dir)[0].1.contains("no game data"));
    }

    #[test]
    fn memory_probe_gets_a_gib() {
        let l = memory_probe(1024);
        assert!(l[0].0, "{}", l[0].1);
    }
}
