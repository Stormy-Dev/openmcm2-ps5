//! Playing without the CD, as OpenMCM2 does on the desktop: Microsoft's free Motocross Madness 2
//! demo (MCM2PCG.exe, which the player downloads from the Internet Archive; it never comes with
//! OpenMCM2) and OpenMCM2's Free Pack (new art for every track, bike and screen, CC-BY/CC0).
//!
//! The console has no web access from the title, so the player copies the files over:
//! - the demo's MCM2PCG.exe into the app's GameData (or /data/openmcm2): unpacked once into
//!   GameData/GAME, like a CD image, then deleted;
//! - the Free Pack's zip(s) into /data/openmcm2/freepack: unpacked there once, then deleted.
//! With the demo, the pack fills in what it lacks; with neither CD nor demo, the pack alone is the
//! whole game, in the new look menus.
// SPDX-License-Identifier: GPL-3.0-or-later

use std::io::Read;
use std::path::{Component, Path, PathBuf};

/// The Free Pack's folder holds this once it is unpacked.
const PACK_MARK: &str = "stockmap.toml";

/// Whether `p` is the demo's installer (an .exe of the demo's exact size).
pub fn is_demo_exe(p: &Path) -> bool {
    p.extension().is_some_and(|e| e.eq_ignore_ascii_case("exe")) && std::fs::metadata(p).is_ok_and(|m| m.len() == mm2_formats::demo::SIZE)
}

/// The demo's installer among the files in `dirs`.
pub fn find_demo(dirs: &[PathBuf]) -> Option<PathBuf> {
    dirs.iter().filter_map(|d| std::fs::read_dir(d).ok()).flatten().flatten().map(|e| e.path()).find(|p| is_demo_exe(p))
}

/// Unpacks the demo's installer into `dest` (through `dest`.part): its files, the marker the game
/// knows a demo by, and the profile folder the game saves in.
pub fn unpack_demo(exe: &Path, dest: &Path) -> Result<usize, String> {
    let bytes = std::fs::read(exe).map_err(|e| format!("{}: {e}", exe.display()))?;
    let files = mm2_formats::demo::unpack(&bytes, |_, _| {}).map_err(|e| e.to_string())?;
    let tmp = dest.with_extension("part");
    let _ = std::fs::remove_dir_all(&tmp);
    for (rel, data) in &files {
        let out = tmp.join(rel);
        if let Some(parent) = out.parent() {
            std::fs::create_dir_all(parent).map_err(|e| format!("{}: {e}", parent.display()))?;
        }
        std::fs::write(&out, data).map_err(|e| format!("{}: {e}", out.display()))?;
    }
    std::fs::create_dir_all(tmp.join("UI").join("PROFILE")).map_err(|e| e.to_string())?;
    if dest.exists() {
        std::fs::remove_dir_all(dest).map_err(|e| format!("{}: {e}", dest.display()))?;
    }
    std::fs::rename(&tmp, dest).map_err(|e| format!("{}: {e}", dest.display()))?;
    Ok(files.len())
}

/// Whether `dir` holds an unpacked Free Pack.
pub fn is_pack(dir: &Path) -> bool {
    dir.join(PACK_MARK).is_file()
}

/// The zips waiting in the pack's folder.
pub fn pack_zips(dir: &Path) -> Vec<PathBuf> {
    let mut zips: Vec<PathBuf> = std::fs::read_dir(dir)
        .map(|d| {
            d.flatten()
                .map(|e| e.path())
                .filter(|p| p.extension().is_some_and(|e| e.eq_ignore_ascii_case("zip")))
                .collect()
        })
        .unwrap_or_default();
    zips.sort();
    zips
}

/// A zip entry's path inside `dir`, or None for one that would land outside it.
fn inside(dir: &Path, name: &str) -> Option<PathBuf> {
    let rel = Path::new(name);
    if rel.components().any(|c| !matches!(c, Component::Normal(_))) {
        return None;
    }
    Some(dir.join(rel))
}

/// Unpacks one zip into `dir` (each file through a .part-new beside it), and deletes the zip. A
/// whole Free Pack zip may hold everything in one folder (`freepack/...`): that folder is dropped.
pub fn unpack_zip(zip: &Path, dir: &Path) -> Result<usize, String> {
    let file = std::fs::File::open(zip).map_err(|e| format!("{}: {e}", zip.display()))?;
    let mut z = zip::ZipArchive::new(file).map_err(|e| format!("{}: {e}", zip.display()))?;
    let names: Vec<String> = (0..z.len()).filter_map(|i| z.by_index(i).ok().and_then(|f| f.name().map(|n| n.to_string()).ok())).collect();
    let marked = names.iter().find(|n| n.rsplit('/').next() == Some(PACK_MARK)).cloned();
    let strip = marked.and_then(|m| m.strip_suffix(PACK_MARK).map(str::to_string)).unwrap_or_default();
    let mut written = 0;
    for i in 0..z.len() {
        let mut f = z.by_index(i).map_err(|e| e.to_string())?;
        if f.is_dir() {
            continue;
        }
        let name = f.name().map(|n| n.to_string()).unwrap_or_default();
        let name = name.strip_prefix(&strip).unwrap_or(&name);
        let Some(out) = inside(dir, name) else { continue };
        if let Some(parent) = out.parent() {
            std::fs::create_dir_all(parent).map_err(|e| format!("{}: {e}", parent.display()))?;
        }
        let tmp = out.with_extension("part-new");
        let mut data = Vec::new();
        f.read_to_end(&mut data).map_err(|e| format!("{name}: {e}"))?;
        std::fs::write(&tmp, &data).map_err(|e| format!("{}: {e}", tmp.display()))?;
        std::fs::rename(&tmp, &out).map_err(|e| format!("{}: {e}", out.display()))?;
        written += 1;
    }
    std::fs::remove_file(zip).map_err(|e| format!("{}: {e}", zip.display()))?;
    Ok(written)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    fn zip_of(path: &Path, files: &[(&str, &[u8])]) {
        let mut w = zip::ZipWriter::new(std::fs::File::create(path).unwrap());
        for (name, data) in files {
            w.start_file(*name, zip::write::SimpleFileOptions::default()).unwrap();
            w.write_all(data).unwrap();
        }
        w.finish().unwrap();
    }

    #[test]
    fn a_pack_from_its_zips() {
        let dir = std::env::temp_dir().join(format!("mm2-ps5-pack-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        zip_of(&dir.join("freepack-base.zip"), &[("stockmap.toml", b"x"), ("ui/a.png", b"a")]);
        zip_of(&dir.join("freepack-bikes.zip"), &[("bikes/b.glb", b"b"), ("../escape.txt", b"no")]);
        assert!(!is_pack(&dir));
        assert_eq!(pack_zips(&dir).len(), 2);
        for z in pack_zips(&dir) {
            unpack_zip(&z, &dir).unwrap();
        }
        assert!(is_pack(&dir));
        assert_eq!(std::fs::read(dir.join("bikes/b.glb")).unwrap(), b"b");
        assert!(!dir.parent().unwrap().join("escape.txt").exists(), "nothing lands outside");
        assert!(pack_zips(&dir).is_empty(), "the zips are gone");
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn one_zip_with_the_pack_in_a_folder() {
        let dir = std::env::temp_dir().join(format!("mm2-ps5-pack1-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        zip_of(&dir.join("OpenMCM2-FreePack.zip"), &[("freepack/stockmap.toml", b"x"), ("freepack/sky/s.png", b"s")]);
        unpack_zip(&dir.join("OpenMCM2-FreePack.zip"), &dir).unwrap();
        assert!(is_pack(&dir));
        assert!(dir.join("sky/s.png").is_file());
        std::fs::remove_dir_all(&dir).unwrap();
    }

    /// The real files: MM2_PS5_NOCD=<dir with MCM2PCG.exe and freepack/*.zip> (copies, they're deleted).
    #[test]
    #[ignore]
    fn the_real_demo_and_pack() {
        let Ok(dir) = std::env::var("MM2_PS5_NOCD") else { return };
        let dir = PathBuf::from(dir);
        let exe = find_demo(&[dir.clone()]).expect("the demo");
        let n = unpack_demo(&exe, &dir.join("GAME")).unwrap();
        assert!(n > 10 && mm2_settings::is_demo(&dir.join("GAME")) && dir.join("GAME/UI/MAINMENU.DAT").is_file());
        let pack = dir.join("freepack");
        for z in pack_zips(&pack) {
            unpack_zip(&z, &pack).unwrap();
        }
        assert!(is_pack(&pack) && pack_zips(&pack).is_empty());
    }

    #[test]
    fn the_demo_by_its_size() {
        let dir = std::env::temp_dir().join(format!("mm2-ps5-demo-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("setup.exe"), b"not it").unwrap();
        assert_eq!(find_demo(&[dir.clone()]), None);
        let f = std::fs::File::create(dir.join("MCM2PCG.EXE")).unwrap();
        f.set_len(mm2_formats::demo::SIZE).unwrap();
        assert_eq!(find_demo(&[dir.clone()]), Some(dir.join("MCM2PCG.EXE")));
        assert!(unpack_demo(&dir.join("MCM2PCG.EXE"), &dir.join("GAME")).is_err(), "zeros aren't the demo");
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
