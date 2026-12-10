//! The title's run on the console: log, settings, the game's files, the pad, the sound, the
//! display, then the game frame by frame until the player quits.
// SPDX-License-Identifier: GPL-3.0-or-later

use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use mm2_ps5_sys::{audio, gpu, pad, platform, say, step};
use mm2_viewer::host::Host;
use mm2_viewer::{Game, Pull};

use crate::config::Config;
use crate::{dualsense, gamedata};

/// The console's screen: VideoOut's mode, nothing a window has.
struct Screen {
    size: (u32, u32),
    refresh_millihertz: u32,
}

impl Host for Screen {
    fn size(&self) -> (u32, u32) {
        self.size
    }
    fn refresh_millihertz(&self) -> Option<u32> {
        (self.refresh_millihertz > 0).then_some(self.refresh_millihertz)
    }
}

pub fn main(data_dir: &str, title_dir: &str) -> u32 {
    mm2_ps5_sys::log_panics();
    step("start");
    say(&format!("OpenMCM2 for PS5, build {}", env!("MM2_BUILD_ID")));
    let (data, title) = (Path::new(data_dir), Path::new(title_dir));

    step("config");
    let conf = data.join("game.conf");
    let (config, problems) = Config::parse(&std::fs::read_to_string(&conf).unwrap_or_default());
    for p in problems {
        say(&format!("WARN {}: {p}", conf.display()));
    }
    say(&format!("     {config:?}"));
    match config.log {
        Some(to) => match mm2_ps5_sys::start_udp(to) {
            Ok(()) => say(&format!("ok   UDP log to {to}")),
            Err(e) => say(&format!("WARN UDP log: {e}")),
        },
        None => say("     UDP log off (log_host=<IP> in game.conf turns it on)"),
    }
    match mm2_ps5_sys::capture_stderr("game: ") {
        Ok(()) => say("ok   the game's messages (stderr) go to this log"),
        Err(e) => say(&format!("WARN stderr not captured: {e}")),
    }
    step("system");
    say(&format!("     {}", platform::sysinfo()));

    step("game data");
    let apps = gamedata::app_dirs(title, &gamedata::drive_roots());
    let shown: Vec<String> = apps.iter().map(|a| a.display().to_string()).collect();
    say(&format!("     app in {}", shown.join(", ")));
    let places = gamedata::places(config.game_dir.as_deref(), data, &apps);
    // The game's own places first (and where the last start found it), then images and the demo
    // put there, then a wider look over every drive.
    let mut own = places.clone();
    own.push(data.to_path_buf());
    let mut game_dir = gamedata::remembered(data).or_else(|| gamedata::find(&places));
    if game_dir.is_none() {
        game_dir = unpack_image(data, &crate::cdimage::candidates(&own), &apps, true);
    }
    if game_dir.is_none() {
        game_dir = unpack_demo(data, crate::nocd::find_demo(&own), &apps, true);
    }
    if game_dir.is_none() {
        game_dir = look_further(data, &apps);
    }
    if let Some(dir) = &game_dir {
        gamedata::remember(data, dir);
    }
    let free_pack = free_pack(data);
    match &game_dir {
        Some(dir) if mm2_settings::is_demo(dir) => say(&format!("ok   the free demo in {}", dir.display())),
        Some(dir) => {
            say(&format!("ok   game files in {}", dir.display()));
            tile_icon(dir, &apps);
        }
        None => {
            let looked: Vec<String> = places.iter().map(|p| p.display().to_string()).collect();
            let then = if free_pack.is_some() { "the Free Pack alone" } else { "the Course Builder only" };
            say(&format!("WARN no game files (UI/MAINMENU.DAT) in {}: {then}", looked.join(", ")));
        }
    }
    let user = data.join("user");
    let _ = std::fs::create_dir_all(&user);
    mm2_settings::set_user_dir(user.clone());
    say(&format!("     saves in {}", user.display()));
    match crate::launch::vibration_on_once(&user) {
        Ok(true) => say("ok   vibration on (once; the game's own setting rules from now on)"),
        Ok(false) => {}
        Err(e) => say(&format!("WARN vibration default: {e}")),
    }

    step("game: prepare");
    // With no game files the Course Builder still works (its tracks are baked into the saves folder).
    let saved = if mm2_settings::Settings::path().is_file() {
        crate::launch::saved(&mm2_settings::Settings::load())
    } else {
        Vec::new()
    };
    let music = data.join("music");
    let _ = std::fs::create_dir_all(&music);
    // A high-res texture pack, if the player put one in /data/openmcm2/hires.
    let hires = data.join("hires");
    let _ = std::fs::create_dir_all(&hires);
    let pack = crate::launch::has_pack(&hires).then_some(hires.as_path());
    let args = crate::launch::args(game_dir.as_deref(), free_pack.as_deref(), &config.args, &saved, &music, pack);
    say(&format!("     {}", args.join(" ")));
    let mut game = match Game::new(args) {
        Ok(g) => g,
        Err(e) => {
            say(&format!("FAIL the game would not start: {e}"));
            platform::notify(&format!("OpenMCM2: the game would not start ({e})"));
            if game_dir.is_none() {
                no_game_files(&apps[0].join(gamedata::GAME_DATA));
            }
            return 1;
        }
    };

    step("pad");
    // The pad as a source even if it is not there yet: it is looked for again every few seconds.
    let pad_hold = match pad::init() {
        Ok(_) => {
            let opened = match open_pad() {
                Ok(handle) => {
                    say(&format!("ok   DualSense open (handle {handle})"));
                    true
                }
                Err(e) => {
                    say(&format!("WARN no pad yet: {e} (looked for again every {} s)", dualsense::RETRY.as_secs()));
                    false
                }
            };
            if opened {
                match pad::vibration_mode_rc() {
                    0 => say("ok   vibration: the classic two motors"),
                    rc => say(&format!("WARN scePadSetVibrationMode: {rc:#x} (the pad may not vibrate)")),
                }
            }
            let link = dualsense::Link::new(pad::read, pad::open, pad::rumble, opened, say);
            let hold = link.hold.clone();
            game.set_pads(Box::new(link));
            Some(hold)
        }
        Err((step, detail)) => {
            say(&format!("WARN no pad services: step {step}, result {detail:#x} (the game runs on without a pad)"));
            None
        }
    };

    step("sound");
    let playing = Arc::new(AtomicBool::new(true));
    let sound = start_sound(game.pull_audio(audio::RATE as f32), playing.clone());

    step("gpu: display");
    let display = match gpu::display(c"openmcm2") {
        Ok(d) => d,
        Err(e) => {
            say(&format!("FAIL display: {e}"));
            return 1;
        }
    };
    say(&format!("     {}", display.report));
    let gpu::Display { instance, adapter, surface, width, height, refresh_millihertz, .. } = display;
    let info = adapter.get_info();
    say(&format!("     {} ({:?}), {width}x{height} at {:.2} Hz", info.name, info.backend, refresh_millihertz as f32 / 1000.0));

    step("game: start");
    let screen = Screen { size: (width, height), refresh_millihertz };
    if let Err(e) = game.start_on(Box::new(screen), surface, adapter) {
        say(&format!("FAIL the game could not draw: {e}"));
        return 1;
    }

    step("game: running");
    if game_dir.is_some() || free_pack.is_some() {
        platform::notify("OpenMCM2");
    } else {
        platform::notify(&format!(
            "OpenMCM2: no game files, so only the Course Builder. To race, put your Motocross Madness 2 CD (or its .iso, or the free demo's MCM2PCG.exe) in {}, or the Free Pack in /data/openmcm2/freepack",
            apps[0].join(gamedata::GAME_DATA).display()
        ));
    }
    let (mut frames, mut since, started) = (0u32, Instant::now(), Instant::now());
    let mut held = false;
    while game.frame() {
        // The system's menu (the PS button) over the game, or no pad: the race stands still.
        let menu = pad_hold.as_ref().is_some_and(|m| m.load(Ordering::Relaxed));
        if menu != held {
            held = menu;
            game.hold(held);
            say(if held { "     race held: the system's menu is open or the pad is gone" } else { "     race goes on" });
        }
        frames += 1;
        if since.elapsed() >= Duration::from_secs(10) {
            say(&format!(
                "     {:.0} s: {:.1} fps; {}",
                started.elapsed().as_secs_f32(),
                frames as f32 / since.elapsed().as_secs_f32(),
                platform::heapinfo()
            ));
            (frames, since) = (0, Instant::now());
        }
    }

    step("game: quit");
    if pad_hold.is_some() {
        pad::rumble(0, 0);
    }
    game.exit();
    playing.store(false, Ordering::Relaxed);
    let _ = sound.map(|t| t.join());
    drop(game);
    drop(instance);
    say("DONE OpenMCM2: the player quit");
    0
}

/// The first Motocross Madness 2 CD among `images`, unpacked once. One the player put in the
/// game's own places (`own`) is unpacked beside it (GameData/GAME; /data/openmcm2/game for one in
/// /data/openmcm2 itself or a folder it can't write to) and deleted after (drop_image); one found
/// elsewhere (a USB drive's collection, say) is unpacked into the app's GameData/GAME and left
/// where it is.
fn unpack_image(data: &Path, images: &[std::path::PathBuf], apps: &[std::path::PathBuf], own: bool) -> Option<std::path::PathBuf> {
    if images.is_empty() {
        return None;
    }
    let Some(image) = images.iter().find(|i| crate::cdimage::is_mcm2(i)).cloned() else {
        let shown: Vec<String> = images.iter().take(5).map(|i| i.display().to_string()).collect();
        say(&format!("WARN no Motocross Madness 2 CD (GAME/UI/MAINMENU.DAT) among the images {}", shown.join(", ")));
        if own {
            platform::notify("OpenMCM2: that CD image isn't Motocross Madness 2");
        }
        return None;
    };
    say(&format!("     CD image {}", image.display()));
    platform::notify(if own {
        "OpenMCM2: unpacking your Motocross Madness 2 CD image (once, a few seconds; the image is deleted after)"
    } else {
        "OpenMCM2: unpacking your Motocross Madness 2 CD image (once, a few seconds)"
    });
    let first = if own {
        image.parent().filter(|d| *d != data).map(|d| d.join("GAME"))
    } else {
        Some(apps[0].join(gamedata::GAME_DATA).join("GAME"))
    };
    let started = std::time::Instant::now();
    let mut result = Err(std::io::Error::other("nowhere to unpack to"));
    let mut dest = data.join("game");
    for to in first.into_iter().chain([data.join("game")]) {
        result = crate::cdimage::unpack(&image, &to);
        dest = to;
        match &result {
            Ok(_) => break,
            Err(e) => say(&format!("WARN unpacking to {}: {e}", dest.display())),
        }
    }
    match result {
        Ok(bytes) => {
            say(&format!("ok   unpacked {} MB to {} in {:.1} s", bytes >> 20, dest.display(), started.elapsed().as_secs_f32()));
            if own {
                drop_image(&image, &dest);
            }
            Some(dest)
        }
        Err(e) => {
            say(&format!("FAIL unpacking {}: {e}", image.display()));
            platform::notify(&format!("OpenMCM2: the CD image would not unpack ({e})"));
            None
        }
    }
}

/// Nothing in the game's own places: a look over the console's storage, its extended storage and
/// the USB drives (5 folders deep, a few seconds at most) for a game folder, a CD image or the
/// demo, wherever the player keeps them. What it finds is remembered (gamedata::remember).
fn look_further(data: &Path, apps: &[std::path::PathBuf]) -> Option<std::path::PathBuf> {
    let started = std::time::Instant::now();
    let mut skip = vec![data.to_path_buf()];
    skip.extend(apps.iter().cloned());
    let found = gamedata::scan(&gamedata::scan_roots(), &skip, 5, 200_000, std::time::Duration::from_secs(6));
    say(&format!(
        "     looked further: {} folders, {} entries in {:.2} s{}; {} game folder(s), {} image(s)",
        found.dirs,
        found.entries,
        started.elapsed().as_secs_f32(),
        if found.cut_short { " (cut short)" } else { "" },
        found.games.len(),
        found.images.len()
    ));
    if let Some(dir) = found.games.first() {
        return Some(dir.clone());
    }
    unpack_image(data, &found.images, apps, false)
        .or_else(|| unpack_demo(data, found.exes.iter().find(|p| crate::nocd::is_demo_exe(p)).cloned(), apps, false))
}

/// The tile's icon from the player's CD (icon.rs), made at each start (a tenth of a second) and
/// written where the app's isn't it yet: after the first start, and after an update brought the
/// package's own icon back.
fn tile_icon(game_dir: &Path, apps: &[std::path::PathBuf]) {
    match crate::icon::from_cd(game_dir) {
        Ok((png, design)) => {
            let lines = crate::icon::install(&png, &crate::icon::targets(apps));
            for line in &lines {
                say(&format!("{line} ({design})"));
            }
            // The tile takes an icon in only when the app is installed (ShadowMountPlus refuses
            // that while a game runs, so the app can't do it itself): say so once, when it's new.
            if lines.iter().any(|l| l.starts_with("ok")) {
                platform::notify("OpenMCM2: your CD's icon is ready. The home screen shows it once OpenMCM2 is installed again (ShadowMountPlus: uninstall, then scan)");
            }
        }
        Err(e) => say(&format!("WARN no icon from the CD: {e}")),
    }
}

/// The image, once its files are unpacked and the game finds them there, is deleted: it would
/// otherwise take its size twice over. Only a one-file image (.iso, .img, .nrg); a .cue or .mds
/// names other files, which stay, and so does it.
fn drop_image(image: &Path, unpacked: &Path) {
    let one_file = image
        .extension()
        .and_then(|e| e.to_str())
        .is_some_and(|e| ["iso", "img", "nrg"].contains(&e.to_ascii_lowercase().as_str()));
    if !one_file || !gamedata::is_game(unpacked) {
        return;
    }
    match std::fs::remove_file(image) {
        Ok(()) => say(&format!("ok   deleted {} (its files are unpacked)", image.display())),
        Err(e) => say(&format!("WARN keeping {}: {e}", image.display())),
    }
}

/// No CD: the free demo's installer (MCM2PCG.exe), unpacked once into the app's GameData/GAME
/// (or /data/openmcm2/game). One the player put in the game's own places is deleted after.
fn unpack_demo(data: &Path, exe: Option<std::path::PathBuf>, apps: &[std::path::PathBuf], own: bool) -> Option<std::path::PathBuf> {
    let exe = exe?;
    say(&format!("     the demo's installer {}", exe.display()));
    platform::notify("OpenMCM2: unpacking the free Motocross Madness 2 demo (once)");
    let mut last = String::new();
    for dest in [apps[0].join(gamedata::GAME_DATA).join("GAME"), data.join("game")] {
        match crate::nocd::unpack_demo(&exe, &dest) {
            Ok(n) => {
                say(&format!("ok   the demo's {n} files in {}", dest.display()));
                if own {
                    match std::fs::remove_file(&exe) {
                        Ok(()) => say(&format!("ok   deleted {}", exe.display())),
                        Err(e) => say(&format!("WARN keeping {}: {e}", exe.display())),
                    }
                }
                return Some(dest);
            }
            Err(e) => {
                say(&format!("WARN the demo into {}: {e}", dest.display()));
                last = e;
            }
        }
    }
    platform::notify(&format!("OpenMCM2: the demo would not unpack ({last})"));
    None
}

/// OpenMCM2's Free Pack in /data/openmcm2/freepack: zips the player put there are unpacked (once,
/// then deleted). The folder, if it holds a pack.
fn free_pack(data: &Path) -> Option<std::path::PathBuf> {
    let dir = data.join("freepack");
    let _ = std::fs::create_dir_all(&dir);
    let zips = crate::nocd::pack_zips(&dir);
    if !zips.is_empty() {
        platform::notify("OpenMCM2: unpacking the Free Pack (once, about a minute)");
        let started = std::time::Instant::now();
        for z in &zips {
            match crate::nocd::unpack_zip(z, &dir) {
                Ok(n) => say(&format!("ok   {} files from {}", n, z.display())),
                Err(e) => say(&format!("WARN {}: {e}", z.display())),
            }
        }
        say(&format!("     Free Pack zips unpacked in {:.1} s", started.elapsed().as_secs_f32()));
    }
    let pack = crate::nocd::is_pack(&dir).then_some(dir);
    if let Some(p) = &pack {
        say(&format!("ok   the Free Pack in {}", p.display()));
    }
    pack
}

/// Opens the user's controller (a few tries: it may still be pairing).
fn open_pad() -> Result<i32, String> {
    let mut last = 0;
    for _ in 0..30 {
        match pad::open() {
            Ok(handle) => return Ok(handle),
            Err(detail) => last = detail,
        }
        std::thread::sleep(Duration::from_millis(100));
    }
    Err(format!("scePadOpen: {last:#x}"))
}

/// The game's mix to AudioOut on a thread of its own, until `playing` ends.
fn start_sound(pull: Pull, playing: Arc<AtomicBool>) -> Option<std::thread::JoinHandle<()>> {
    let port = [1024u32, 512, 256].into_iter().find_map(|g| match audio::Port::open(g) {
        Ok(p) => Some(p),
        Err((step, detail)) => {
            say(&format!("WARN AudioOut with {g}-frame grains: step {step}, result {detail:#x}"));
            None
        }
    });
    let Some(port) = port else {
        say("WARN no sound: AudioOut would not open (the game runs on silent)");
        return None;
    };
    say(&format!("ok   AudioOut port {}, {}-frame grains, 48 kHz", port.id(), port.grain()));
    let spawned = std::thread::Builder::new().name("sound".into()).spawn(move || {
        let n = port.grain() as usize * 2;
        let (mut mix, mut out) = (vec![0.0f32; n], vec![0i16; n]);
        let mut refused = 0u32;
        while playing.load(Ordering::Relaxed) {
            pull.fill(&mut mix);
            audio::to_s16(&mix, &mut out);
            if !port.output(&out) {
                refused += 1;
                if refused == 1 || refused % 1000 == 0 {
                    say(&format!("WARN AudioOut refused {refused} grains"));
                }
            }
        }
        say(&format!("     AudioOut closed ({:#x})", port.close()));
    });
    match spawned {
        Ok(t) => Some(t),
        Err(e) => {
            say(&format!("WARN no sound thread: {e}"));
            None
        }
    }
}

/// No game files: says how to add them, on the screen (amber, 20 s) and in a toast.
fn no_game_files(where_to: &Path) {
    let msg = format!(
        "OpenMCM2: game files missing. Copy your Motocross Madness 2 CD to {}",
        where_to.display()
    );
    platform::notify(&msg);
    say(&format!("     {msg}"));
    match gpu::create() {
        Ok(g) => {
            let t = Instant::now();
            while t.elapsed() < Duration::from_secs(20) {
                let _ = gpu::present_clear(&g, 0.55, 0.35, 0.0);
            }
        }
        Err(e) => say(&format!("WARN display: {e}")),
    }
}
