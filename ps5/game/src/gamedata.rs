//! Where the game's files are: the player's own copy of the Motocross Madness 2 CD.
//!
//! As Recomp Store's packages keep them: in a folder of the app's own (`GameData`, as elripalda's
//! ports name it; the store's setup copies the player's image there), wherever the app is installed
//! (/data/homebrew, or an extended storage or USB drive's homebrew folder). /data/openmcm2/game is
//! looked in too, for a copy made by hand. With nothing there, a look over every drive (scan) finds
//! a game folder or image wherever the player keeps it, and the place is remembered.
// SPDX-License-Identifier: GPL-3.0-or-later

use std::path::{Path, PathBuf};

/// The file that marks a game folder (as mm2-viewer looks for it).
pub fn is_game(dir: &Path) -> bool {
    dir.join("UI").join("MAINMENU.DAT").is_file()
}

/// The app's own folder for the game's files.
pub const GAME_DATA: &str = "GameData";

/// The drives an app may be installed on besides /data: the console's extended storage and USB
/// drives, each with its own `homebrew` folder.
pub fn drive_roots() -> Vec<PathBuf> {
    let mut roots = vec![PathBuf::from("/mnt/ext0"), PathBuf::from("/mnt/ext1")];
    roots.extend((0..8).map(|i| PathBuf::from(format!("/mnt/usb{i}"))));
    roots
}

/// Where this app is installed: `title_dir` (the shell's /data/homebrew/<id>) and the same folder
/// on any of `roots` that holds an eboot.bin; `title_dir` alone if none does.
pub fn app_dirs(title_dir: &Path, roots: &[PathBuf]) -> Vec<PathBuf> {
    let id = title_dir.file_name().map(PathBuf::from).unwrap_or_default();
    let found: Vec<PathBuf> = std::iter::once(title_dir.to_path_buf())
        .chain(roots.iter().map(|r| r.join("homebrew").join(&id)))
        .filter(|d| d.join("eboot.bin").is_file())
        .collect();
    if found.is_empty() {
        vec![title_dir.to_path_buf()]
    } else {
        found
    }
}

/// The places looked in, in order: the folder game.conf names, each app folder's `GameData` (and
/// `game`, the name of the first builds) and /data/openmcm2/game.
pub fn places(configured: Option<&Path>, data_dir: &Path, apps: &[PathBuf]) -> Vec<PathBuf> {
    configured
        .map(Path::to_path_buf)
        .into_iter()
        .chain(apps.iter().flat_map(|a| [a.join(GAME_DATA), a.join("game")]))
        .chain([data_dir.join("game")])
        .collect()
}

/// Where the last start found the game, so the next one needn't look (a game folder anywhere).
const REMEMBERED: &str = "game-path.txt";

/// The game folder the last start found, if it is still there.
pub fn remembered(data_dir: &Path) -> Option<PathBuf> {
    let text = std::fs::read_to_string(data_dir.join(REMEMBERED)).ok()?;
    let dir = PathBuf::from(text.trim());
    is_game(&dir).then_some(dir)
}

/// Keeps `game_dir` for the next start.
pub fn remember(data_dir: &Path, game_dir: &Path) {
    let file = data_dir.join(REMEMBERED);
    let text = game_dir.display().to_string();
    if std::fs::read_to_string(&file).ok().as_deref() != Some(text.as_str()) {
        let _ = std::fs::write(file, text);
    }
}

/// Where a wider look starts: the console's own storage, its extended storage (M.2/USB) and the
/// USB drives.
pub fn scan_roots() -> Vec<PathBuf> {
    let mut roots = vec![PathBuf::from("/data")];
    roots.extend(drive_roots());
    roots
}

/// What a wider look found, each in the order met (shallow first).
#[derive(Debug, Default)]
pub struct Found {
    pub games: Vec<PathBuf>,
    pub images: Vec<PathBuf>,
    pub exes: Vec<PathBuf>,
    pub dirs: usize,
    pub entries: usize,
    pub cut_short: bool,
}

/// Folders a look never goes into: system and app folders, and OpenMCM2's own (packs, saves).
fn skipped(name: &str, skip: &[PathBuf], path: &Path) -> bool {
    name.starts_with('.')
        || ["sce_sys", "sce_module", "$RECYCLE.BIN", "System Volume Information"].iter().any(|s| name.eq_ignore_ascii_case(s))
        || skip.iter().any(|s| s == path)
}

/// A CD image's size (a .cue or .mds lists its data file, and is small): keeps out the .bin files
/// apps keep (eboot.bin, shader caches) and DVD or console images.
fn cd_sized(path: &Path) -> bool {
    let name = path.file_name().map(|n| n.to_string_lossy().to_ascii_lowercase()).unwrap_or_default();
    if name == "eboot.bin" {
        return false;
    }
    if name.ends_with(".cue") || name.ends_with(".mds") {
        return true;
    }
    std::fs::metadata(path).is_ok_and(|m| (100 << 20..=900 << 20).contains(&m.len()))
}

/// Looks through `roots` breadth first, `depth` folders deep, for a game folder (UI/MAINMENU.DAT,
/// a CD's GAME folder too; the look stops there), CD images and .exe files, within `max_entries` entries and `budget`
/// time: a few thousand folders take a fraction of a second on the console's drive.
pub fn scan(roots: &[PathBuf], skip: &[PathBuf], depth: usize, max_entries: usize, budget: std::time::Duration) -> Found {
    let started = std::time::Instant::now();
    let mut found = Found::default();
    let mut level: Vec<PathBuf> = roots.iter().filter(|r| r.is_dir()).cloned().collect();
    for _ in 0..=depth {
        let mut next = Vec::new();
        for dir in level {
            if found.entries >= max_entries || started.elapsed() > budget {
                found.cut_short = true;
                return found;
            }
            found.dirs += 1;
            if is_game(&dir) {
                // A game folder is what's wanted most: the look stops at the first.
                found.games.push(dir);
                return found;
            }
            let Ok(entries) = std::fs::read_dir(&dir) else { continue };
            let entries: Vec<std::fs::DirEntry> = entries.flatten().collect();
            found.entries += entries.len();
            // An installed game or app (eboot.bin, sce_sys): its own files, often tens of
            // thousands, aren't looked through.
            let app = entries.iter().any(|e| {
                let n = e.file_name();
                let n = n.to_string_lossy();
                n.eq_ignore_ascii_case("eboot.bin") || n.eq_ignore_ascii_case("sce_sys")
            });
            for e in entries {
                let path = e.path();
                let name = e.file_name().to_string_lossy().into_owned();
                let Ok(kind) = e.file_type() else { continue };
                if kind.is_dir() {
                    if !app && !skipped(&name, skip, &path) {
                        next.push(path);
                    }
                } else if crate::cdimage::is_image_name(&path) && cd_sized(&path) {
                    found.images.push(path);
                } else if path.extension().is_some_and(|x| x.eq_ignore_ascii_case("exe")) {
                    found.exes.push(path);
                }
            }
        }
        next.sort();
        level = next;
    }
    found
}

/// `rel` under `dir` whatever the case of each part (`/`-separated), if it is there.
pub fn find_ci(dir: &Path, rel: &str) -> Option<PathBuf> {
    let mut here = dir.to_path_buf();
    for part in rel.split('/') {
        let exact = here.join(part);
        here = if exact.exists() {
            exact
        } else {
            std::fs::read_dir(&here)
                .ok()?
                .flatten()
                .find(|e| e.file_name().to_string_lossy().eq_ignore_ascii_case(part))?
                .path()
        };
    }
    Some(here)
}

/// The first of `places` that holds the game: the game folder itself, or the whole CD copied (its
/// `GAME` folder).
pub fn find(places: &[PathBuf]) -> Option<PathBuf> {
    places.iter().flat_map(|d| [d.clone(), d.join("GAME")]).find(|d| is_game(d))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_first_folder_with_the_menus_wins() {
        let root = std::env::temp_dir().join(format!("mm2-ps5-gamedata-{}", std::process::id()));
        let (data, title) = (root.join("data"), root.join("title"));
        let list = places(Some(&root.join("nowhere")), &data, &[title.clone()]);
        assert_eq!(list, [root.join("nowhere"), title.join("GameData"), title.join("game"), data.join("game")]);
        assert_eq!(find(&list), None);
        // The whole CD copied: its GAME folder.
        std::fs::create_dir_all(data.join("game/GAME/UI")).unwrap();
        std::fs::write(data.join("game/GAME/UI/MAINMENU.DAT"), b"").unwrap();
        assert_eq!(find(&list), Some(data.join("game/GAME")));
        std::fs::create_dir_all(data.join("game/UI")).unwrap();
        std::fs::write(data.join("game/UI/MAINMENU.DAT"), b"").unwrap();
        assert_eq!(find(&list), Some(data.join("game")));
        std::fs::create_dir_all(title.join("game/UI")).unwrap();
        std::fs::write(title.join("game/UI/MAINMENU.DAT"), b"").unwrap();
        assert_eq!(find(&list), Some(title.join("game")));
        std::fs::create_dir_all(title.join("GameData/UI")).unwrap();
        std::fs::write(title.join("GameData/UI/MAINMENU.DAT"), b"").unwrap();
        assert_eq!(find(&list), Some(title.join("GameData")));
        std::fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn a_wider_look() {
        let root = std::env::temp_dir().join(format!("mm2-ps5-scan-{}", std::process::id()));
        let cd = root.join("usb/Games/MCM2 CD/GAME");
        std::fs::create_dir_all(cd.join("UI")).unwrap();
        std::fs::write(cd.join("UI/MAINMENU.DAT"), b"").unwrap();
        std::fs::create_dir_all(root.join("data/isos")).unwrap();
        std::fs::File::create(root.join("data/isos/Motocross Madness 2.ISO")).unwrap().set_len(600 << 20).unwrap();
        std::fs::write(root.join("data/isos/small.iso"), b"").unwrap();
        std::fs::create_dir_all(root.join("data/SomeGame-PPSA00001/deep")).unwrap();
        std::fs::write(root.join("data/SomeGame-PPSA00001/eboot.bin"), b"").unwrap();
        std::fs::File::create(root.join("data/SomeGame-PPSA00001/deep/x.iso")).unwrap().set_len(600 << 20).unwrap();
        std::fs::write(root.join("data/isos/notes.txt"), b"").unwrap();
        std::fs::create_dir_all(root.join("data/own/freepack/deep")).unwrap();
        std::fs::write(root.join("data/own/freepack/deep/x.iso"), b"").unwrap();
        let roots = [root.join("data"), root.join("usb"), root.join("not-there")];
        let f = scan(&roots, &[root.join("data/own")], 5, 10_000, std::time::Duration::from_secs(5));
        assert_eq!(f.games, [cd.clone()]);
        assert_eq!(f.images, [root.join("data/isos/Motocross Madness 2.ISO")], "not in a skipped folder or an app, nor too small");
        let short = scan(&roots, &[], 5, 3, std::time::Duration::from_secs(5));
        assert!(short.cut_short);
        remember(&root, &cd);
        assert_eq!(remembered(&root), Some(cd.clone()));
        std::fs::remove_dir_all(root.join("usb")).unwrap();
        assert_eq!(remembered(&root), None, "a drive that's gone");
        std::fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn the_app_on_another_drive() {
        let root = std::env::temp_dir().join(format!("mm2-ps5-apps-{}", std::process::id()));
        let title = root.join("data/homebrew/PPSA20002");
        let ext1 = root.join("ext1");
        let roots = [root.join("ext0"), ext1.clone()];
        assert_eq!(app_dirs(&title, &roots), [title.clone()], "nothing installed: the shell's folder");
        std::fs::create_dir_all(ext1.join("homebrew/PPSA20002")).unwrap();
        std::fs::write(ext1.join("homebrew/PPSA20002/eboot.bin"), b"").unwrap();
        assert_eq!(app_dirs(&title, &roots), [ext1.join("homebrew/PPSA20002")]);
        std::fs::create_dir_all(&title).unwrap();
        std::fs::write(title.join("eboot.bin"), b"").unwrap();
        assert_eq!(app_dirs(&title, &roots), [title.clone(), ext1.join("homebrew/PPSA20002")]);
        std::fs::remove_dir_all(&root).unwrap();
    }
}
