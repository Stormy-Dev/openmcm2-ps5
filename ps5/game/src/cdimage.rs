//! A Motocross Madness 2 CD image (.iso, or .bin/.cue, .img, .mdf, .nrg) where the game's files are
//! looked for: its GAME folder is unpacked once, so a player (or a store's setup) can bring the image
//! as it is. The image is read by OpenMCM2's own reader (mm2-launcher's iso.rs, the launcher's
//! import uses it the same way).
// SPDX-License-Identifier: GPL-3.0-or-later

use std::io;
use std::path::{Path, PathBuf};

#[allow(dead_code)] // the launcher's reader; this uses its open/find/walk/read_file
#[path = "../../../openmcm2/crates/mm2-launcher/src/iso.rs"]
mod iso;

/// The endings of the images the reader takes (a .cue names its .bin).
const IMAGES: [&str; 7] = ["iso", "cue", "bin", "img", "mds", "mdf", "nrg"];

/// Whether `path`'s name is a CD image's (not a hidden file).
pub fn is_image_name(path: &Path) -> bool {
    let ext = path.extension().and_then(|e| e.to_str()).map(str::to_ascii_lowercase);
    ext.is_some_and(|e| IMAGES.contains(&e.as_str())) && !path.file_name().and_then(|n| n.to_str()).is_some_and(|n| n.starts_with('.'))
}

/// The CD images in `dirs`, in their order (by name within one, a .cue or .mds before the files it
/// names), for the first Motocross Madness 2 among them.
pub fn candidates(dirs: &[PathBuf]) -> Vec<PathBuf> {
    let mut all = Vec::new();
    for dir in dirs {
        let mut found: Vec<PathBuf> = std::fs::read_dir(dir)
            .map(|d| d.filter_map(Result::ok).map(|e| e.path()).filter(|p| p.is_file() && is_image_name(p)).collect())
            .unwrap_or_default();
        found.sort_by_key(|p| {
            let index = p.extension().is_some_and(|e| e.eq_ignore_ascii_case("cue") || e.eq_ignore_ascii_case("mds"));
            (!index, p.clone())
        });
        all.extend(found);
    }
    all
}

/// The first CD image in `dirs` (in their order, by name within one), a .cue before its .bin.
#[allow(dead_code)]
pub fn find(dirs: &[PathBuf]) -> Option<PathBuf> {
    dirs.iter().find_map(|dir| {
        let mut found: Vec<PathBuf> = std::fs::read_dir(dir)
            .ok()?
            .filter_map(Result::ok)
            .map(|e| e.path())
            .filter(|p| p.is_file())
            .filter(|p| {
                let ext = p.extension().and_then(|e| e.to_str()).map(str::to_ascii_lowercase);
                ext.is_some_and(|e| IMAGES.contains(&e.as_str()))
                    && !p.file_name().and_then(|n| n.to_str()).is_some_and(|n| n.starts_with('.'))
            })
            .collect();
        // A .cue or .mds names the data file beside it: it comes first.
        found.sort_by_key(|p| {
            let index = p.extension().is_some_and(|e| e.eq_ignore_ascii_case("cue") || e.eq_ignore_ascii_case("mds"));
            (!index, p.clone())
        });
        found.into_iter().next()
    })
}

/// Whether `image` is a Motocross Madness 2 CD (it has GAME/UI/MAINMENU.DAT).
pub fn is_mcm2(image: &Path) -> bool {
    iso::Image::open(image).and_then(|mut i| i.find("GAME/UI/MAINMENU.DAT")).is_ok_and(|f| f.is_some())
}

/// Unpacks the image's GAME folder to `dest` (through `dest.part`, so a cut-off run leaves no half
/// game behind) and says how many bytes of files it wrote.
pub fn unpack(image: &Path, dest: &Path) -> io::Result<u64> {
    let mut img = iso::Image::open(image)?;
    let game = img
        .find("GAME")?
        .filter(|g| g.dir)
        .ok_or_else(|| io::Error::other("no GAME folder on this CD image: is it Motocross Madness 2?"))?;
    let files = img.walk(&game)?;
    let tmp = dest.with_extension("part");
    if tmp.exists() {
        std::fs::remove_dir_all(&tmp)?;
    }
    std::fs::create_dir_all(&tmp)?;
    let mut bytes = 0;
    for (rel, e) in &files {
        let out = tmp.join(rel);
        if e.dir {
            std::fs::create_dir_all(&out)?;
        } else {
            if let Some(parent) = out.parent() {
                std::fs::create_dir_all(parent)?;
            }
            std::fs::write(&out, img.read_file(e)?)?;
            bytes += e.size;
        }
    }
    if !tmp.join("UI").join("MAINMENU.DAT").is_file() {
        let _ = std::fs::remove_dir_all(&tmp);
        return Err(io::Error::other("the CD image's GAME folder has no UI/MAINMENU.DAT"));
    }
    if dest.exists() {
        std::fs::remove_dir_all(dest)?;
    }
    std::fs::rename(&tmp, dest)?;
    Ok(bytes)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A cooked image built by hand: PVD at sector 16, the root at 18, GAME at 19, GAME/UI at 20 and
    /// GAME/UI/MAINMENU.DAT at 21.
    fn image() -> Vec<u8> {
        let mut cooked = vec![0u8; 22 * 2048];
        let rec = |name: &[u8], lba: u32, size: u32, dir: bool| {
            let mut r = vec![0u8; 33 + name.len() + (1 - name.len() % 2)];
            r[0] = r.len() as u8;
            r[2..6].copy_from_slice(&lba.to_le_bytes());
            r[10..14].copy_from_slice(&size.to_le_bytes());
            r[25] = if dir { 2 } else { 0 };
            r[32] = name.len() as u8;
            r[33..33 + name.len()].copy_from_slice(name);
            r
        };
        let folder = |me: u32, parent: u32, child: Vec<u8>| {
            let mut f = rec(&[0], me, 2048, true);
            f.extend(rec(&[1], parent, 2048, true));
            f.extend(child);
            f
        };
        let pvd = &mut cooked[16 * 2048..17 * 2048];
        pvd[0] = 1;
        pvd[1..6].copy_from_slice(b"CD001");
        pvd[156..190].copy_from_slice(&rec(&[0], 18, 2048, true));
        let sectors = [
            (18, folder(18, 18, rec(b"GAME", 19, 2048, true))),
            (19, folder(19, 18, rec(b"UI", 20, 2048, true))),
            (20, folder(20, 19, rec(b"MAINMENU.DAT;1", 21, 4, false))),
        ];
        for (at, bytes) in sectors {
            cooked[at * 2048..at * 2048 + bytes.len()].copy_from_slice(&bytes);
        }
        cooked[21 * 2048..21 * 2048 + 4].copy_from_slice(b"menu");
        cooked
    }

    #[test]
    fn an_images_game_folder_unpacks_once() {
        let root = std::env::temp_dir().join(format!("mm2-ps5-cdimage-{}", std::process::id()));
        let (title, data) = (root.join("title/game"), root.join("data"));
        std::fs::create_dir_all(&title).unwrap();
        std::fs::create_dir_all(&data).unwrap();
        assert_eq!(find(&[title.clone(), data.clone()]), None);
        std::fs::write(data.join("notes.txt"), b"x").unwrap();
        std::fs::write(title.join("MCM2.ISO"), image()).unwrap();
        std::fs::write(title.join("._MCM2.ISO"), b"x").unwrap();
        let found = find(&[title.clone(), data.clone()]).unwrap();
        assert_eq!(found, title.join("MCM2.ISO"));
        assert!(is_mcm2(&found));
        let dest = data.join("game");
        assert_eq!(unpack(&found, &dest).unwrap(), 4);
        assert_eq!(std::fs::read(dest.join("UI/MAINMENU.DAT")).unwrap(), b"menu");
        assert!(crate::gamedata::is_game(&dest));
        assert!(!dest.with_extension("part").exists());
        std::fs::write(title.join("other.iso"), b"not a CD").unwrap();
        assert!(!is_mcm2(&title.join("other.iso")));
        std::fs::remove_dir_all(&root).unwrap();
    }
}
