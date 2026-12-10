//! mm2-viewer's command line on the PS5, as the desktop launcher makes it: the game folder, the
//! player's game.conf options, the choices the game saved to launcher.ini (its Additional Tweaks and
//! the music's volume, which the game reads only from its command line), and this title's defaults.
//! mm2-viewer takes the first of an option given twice, so a saved choice comes before a default.
// SPDX-License-Identifier: GPL-3.0-or-later

use std::path::Path;

/// The music's volume until the player picks one on the Sound page (the original has none in a race;
/// on the console it is on unless turned down).
pub const MUSIC: u32 = 70;

/// The options a desktop window needs, which the console's display ignores at best.
fn desktop_only(arg: &str) -> Option<usize> {
    match arg {
        "--window" | "--screen" => Some(2),
        "--fullscreen" => Some(1),
        _ => None,
    }
}

/// The saved settings' options, without the desktop's window and without a game folder (the title
/// finds its own).
pub fn saved(settings: &mm2_settings::Settings) -> Vec<String> {
    let mut s = settings.clone();
    s.game = None;
    let all = s.args();
    let mut out = Vec::new();
    let mut i = 0;
    while i < all.len() {
        if let Some(n) = desktop_only(&all[i]) {
            i += n;
            continue;
        }
        out.push(all[i].clone());
        i += 1;
    }
    out
}

/// The marker that the console's vibration default was set (in the saves folder).
const VIBRATION_SET: &str = "ps5-vibration-on";

/// Vibration on, once per console: launcher.ini (the desktop launcher's settings, which the game also
/// writes, for example with the music's volume) has it off by default, and that default then
/// overrides the profile's Force Feedback. Once set, the player's own choice in the game stays. True
/// when it was set now.
pub fn vibration_on_once(user_dir: &Path) -> std::io::Result<bool> {
    let marker = user_dir.join(VIBRATION_SET);
    if marker.exists() {
        return Ok(false);
    }
    let mut s = if mm2_settings::Settings::path().is_file() { mm2_settings::Settings::load() } else { mm2_settings::Settings::default() };
    s.vibration = true;
    s.save()?;
    std::fs::write(&marker, b"vibration set on by the PS5 title once; the game's own setting rules after\n")?;
    Ok(true)
}

/// A high-res texture pack (PNGs made by `mm2-tools textures` and an upscaler) is used when its folder
/// holds any image.
pub fn has_pack(dir: &Path) -> bool {
    std::fs::read_dir(dir).is_ok_and(|mut d| {
        d.any(|e| e.is_ok_and(|e| e.file_name().to_string_lossy().to_ascii_lowercase().ends_with(".png")))
    })
}

/// The game's files and how they play, as the desktop launcher picks: the CD's folder; the demo,
/// with the Free Pack filling in what it lacks; the Free Pack alone, in the new look menus; or, with
/// none of them, the Course Builder.
fn game_args(game_dir: Option<&Path>, pack: Option<&Path>) -> Vec<String> {
    let s = |p: &Path| p.display().to_string();
    match (game_dir, pack) {
        (Some(g), Some(p)) if mm2_settings::is_demo(g) => vec![s(g), "--fill-from".into(), s(p)],
        (Some(g), _) => vec![s(g)],
        (None, Some(p)) => vec!["--freepack".into(), s(p), "--new-menus".into()],
        (None, None) => vec!["--course-builder".into()],
    }
}

/// The whole command line: the game (game_args), game.conf's options, the saved ones, then the
/// title's music folder and default volume, and the texture pack if any.
pub fn args(game_dir: Option<&Path>, pack: Option<&Path>, conf: &[String], saved: &[String], music_dir: &Path, hires: Option<&Path>) -> Vec<String> {
    let mut a = vec!["mm2-viewer".to_string()];
    a.extend(game_args(game_dir, pack));
    a.extend(conf.iter().cloned());
    a.extend(saved.iter().cloned());
    a.push(format!("--music-dir={}", music_dir.display()));
    a.push(format!("--music={MUSIC}"));
    if let Some(dir) = hires {
        a.push("--hires".into());
        a.push(dir.display().to_string());
    }
    a
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn vibration_on_once_then_the_players_choice() {
        let dir = std::env::temp_dir().join(format!("mm2-ps5-vib-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        mm2_settings::set_user_dir(dir.clone());
        // What the console had: saved with the desktop's default, vibration off.
        mm2_settings::Settings { music: Some(100), ..Default::default() }.save().unwrap();
        assert!(saved(&mm2_settings::Settings::load()).contains(&"--vibration=off".to_string()));
        assert!(vibration_on_once(&dir).unwrap());
        let s = mm2_settings::Settings::load();
        assert!(s.vibration && s.music == Some(100), "on, the rest kept");
        assert!(saved(&s).contains(&"--vibration=50".to_string()));
        // The player turns it off in the game: it stays off.
        mm2_settings::Settings { vibration: false, ..s }.save().unwrap();
        assert!(!vibration_on_once(&dir).unwrap());
        assert!(!mm2_settings::Settings::load().vibration);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn saved_choices_without_the_window() {
        let s = mm2_settings::Settings {
            game: Some("/elsewhere/GAME".into()),
            show_fps: true,
            fullscreen: true,
            music: Some(0),
            ..Default::default()
        };
        let a = saved(&s);
        assert!(a.iter().any(|x| x == "--show-fps"));
        assert!(a.iter().any(|x| x == "--music=0"));
        for gone in ["--window", "--screen", "--fullscreen", "/elsewhere/GAME", "1280x720"] {
            assert!(!a.iter().any(|x| x == gone), "{gone} in {a:?}");
        }
    }

    #[test]
    fn without_the_cd() {
        let root = std::env::temp_dir().join(format!("mm2-ps5-nocd-{}", std::process::id()));
        let (demo, pack) = (root.join("GAME"), root.join("freepack"));
        std::fs::create_dir_all(&demo).unwrap();
        std::fs::write(demo.join("DEMO.TXT"), b"").unwrap();
        assert_eq!(game_args(Some(&demo), Some(&pack)), [demo.display().to_string(), "--fill-from".into(), pack.display().to_string()]);
        assert_eq!(game_args(Some(&demo), None), [demo.display().to_string()]);
        assert_eq!(game_args(None, Some(&pack)), ["--freepack".to_string(), pack.display().to_string(), "--new-menus".into()]);
        let cd = root.join("CD");
        assert_eq!(game_args(Some(&cd), Some(&pack)), [cd.display().to_string()], "the CD plays as it is");
        std::fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn a_texture_pack_only_with_images_in_it() {
        let dir = std::env::temp_dir().join(format!("mm2-ps5-hires-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        assert!(!has_pack(&dir), "an empty folder is no pack");
        std::fs::write(dir.join("Barrel.TGA.png"), b"").unwrap();
        assert!(has_pack(&dir));
        let a = args(None, None, &[], &[], Path::new("/m"), Some(&dir));
        assert_eq!(a[a.len() - 2..], ["--hires".to_string(), dir.display().to_string()]);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_saved_volume_comes_before_the_default() {
        let a = args(Some(Path::new("/data/openmcm2/game")), None, &["--kmh".into()], &["--music=0".into()], Path::new("/data/openmcm2/music"), None);
        assert_eq!(a[..3], ["mm2-viewer", "/data/openmcm2/game", "--kmh"]);
        let first = a.iter().find(|x| x.starts_with("--music=")).unwrap();
        assert_eq!(first, "--music=0");
        assert_eq!(a.last().unwrap(), &format!("--music={MUSIC}"));
        assert!(a.contains(&"--music-dir=/data/openmcm2/music".to_string()));
        let a = args(None, None, &[], &[], Path::new("/m"), None);
        assert_eq!(a[1], "--course-builder");
    }
}
