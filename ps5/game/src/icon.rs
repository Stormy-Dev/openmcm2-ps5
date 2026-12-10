//! The home screen tile's icon, made from the player's own CD, 512×512, in the game's menu style:
//! the enduro loading screen's helmeted rider (UI/LOADEND.DAT) with the main menu's chrome logo
//! (UI/MAINMENU.DAT) glowing blue below; failing that the start screen's logo and rider
//! (UI/INTRO3.DAT). The package carries a neutral
//! icon of its own, as it carries nothing of the game; this replaces it once the CD is there. The
//! system copies an app's sce_sys/icon0.png to the tile when it registers the app.
// SPDX-License-Identifier: GPL-3.0-or-later

use std::path::{Path, PathBuf};

/// The icon's size: a PS5 tile's icon0.png.
pub const SIZE: usize = 512;
/// The start screen's logo and rider (x, y, w, h of the 640×480 picture, above the legal text).
const ART: (f32, f32, f32, f32) = (40.0, 0.0, 560.0, 320.0);
/// The rows whose colours fill the icon above and below the art: the sky's top, the ground.
const SKY: (u32, u32) = (0, 14);
const GROUND: (u32, u32) = (300, 330);
/// How far the art fades into the background at its top and bottom.
const FADE: usize = 30;

/// An RGB picture, top row first.
pub struct Picture {
    pub width: usize,
    pub height: usize,
    pub rgb: Vec<[f32; 3]>,
}

impl Picture {
    pub fn from_rgba(width: usize, height: usize, rgba: &[u8]) -> Picture {
        let rgb = rgba.chunks_exact(4).map(|p| [p[0] as f32, p[1] as f32, p[2] as f32]).collect();
        Picture { width, height, rgb }
    }

    fn at(&self, x: usize, y: usize) -> [f32; 3] {
        self.rgb[y.min(self.height - 1) * self.width + x.min(self.width - 1)]
    }

    /// Bilinear sample at (x, y) in pixels.
    fn sample(&self, x: f32, y: f32) -> [f32; 3] {
        let (x, y) = ((x - 0.5).max(0.0), (y - 0.5).max(0.0));
        let (x0, y0) = (x.floor() as usize, y.floor() as usize);
        let (fx, fy) = (x - x0 as f32, y - y0 as f32);
        let mix = |a: [f32; 3], b: [f32; 3], t: f32| [0, 1, 2].map(|i| a[i] + (b[i] - a[i]) * t);
        mix(mix(self.at(x0, y0), self.at(x0 + 1, y0), fx), mix(self.at(x0, y0 + 1), self.at(x0 + 1, y0 + 1), fx), fy)
    }

    /// The mean colour of each column between rows `from` and `to`, spread over the icon's width
    /// and blurred sideways.
    fn band(&self, (from, to): (u32, u32)) -> Vec<[f32; 3]> {
        let (from, to) = (from as usize, (to as usize).clamp(from as usize + 1, self.height));
        let cols: Vec<[f32; 3]> = (0..SIZE)
            .map(|i| {
                let x = i * self.width / SIZE;
                let mut sum = [0.0; 3];
                for y in from..to {
                    let p = self.at(x, y);
                    (0..3).for_each(|c| sum[c] += p[c]);
                }
                sum.map(|s| s / (to - from) as f32)
            })
            .collect();
        let r = 24isize;
        (0..SIZE as isize)
            .map(|i| {
                let mut sum = [0.0; 3];
                for j in i - r..=i + r {
                    let p = cols[j.clamp(0, SIZE as isize - 1) as usize];
                    (0..3).for_each(|c| sum[c] += p[c]);
                }
                sum.map(|s| s / (2 * r + 1) as f32)
            })
            .collect()
    }
}

/// The icon from the start screen's picture: its sky above, its ground below, the logo and rider in
/// the middle, fading into them.
pub fn compose(start: &Picture) -> Vec<u8> {
    let (sky, ground) = (start.band(SKY), start.band(GROUND));
    let scale = ART.2 / SIZE as f32;
    let art_h = (ART.3 / scale).round() as usize;
    let top = (SIZE - art_h) / 2;
    let mut out = Vec::with_capacity(SIZE * SIZE * 3);
    for y in 0..SIZE {
        let t = y as f32 / (SIZE - 1) as f32;
        let t = t * t * (3.0 - 2.0 * t);
        for x in 0..SIZE {
            let back = [0, 1, 2].map(|c| sky[x][c] + (ground[x][c] - sky[x][c]) * t);
            let px = if (top..top + art_h).contains(&y) {
                let row = y - top;
                let edge = row.min(art_h - 1 - row);
                let a = ((edge + 1) as f32 / FADE as f32).min(1.0);
                let art = start.sample(ART.0 + (x as f32 + 0.5) * scale, ART.1 + (row as f32 + 0.5) * scale);
                [0, 1, 2].map(|c| back[c] + (art[c] - back[c]) * a)
            } else {
                back
            };
            out.extend(px.map(|v| v.round().clamp(0.0, 255.0) as u8));
        }
    }
    out
}

/// The part of `src` at (x, y, w, h), scaled to `ow`×`oh`.
fn scaled(src: &Picture, (x, y, w, h): (f32, f32, f32, f32), ow: usize, oh: usize) -> Picture {
    let mut rgb = Vec::with_capacity(ow * oh);
    for j in 0..oh {
        for i in 0..ow {
            rgb.push(src.sample(x + (i as f32 + 0.5) * w / ow as f32, y + (j as f32 + 0.5) * h / oh as f32));
        }
    }
    Picture { width: ow, height: oh, rgb }
}

/// A box blur of radius `r`, three times (near enough a Gaussian).
fn blur(m: &mut [f32], w: usize, h: usize, r: isize) {
    let mut tmp = vec![0.0; m.len()];
    for _ in 0..3 {
        for y in 0..h {
            for x in 0..w {
                let mut s = 0.0;
                for k in -r..=r {
                    s += m[y * w + (x as isize + k).clamp(0, w as isize - 1) as usize];
                }
                tmp[y * w + x] = s / (2 * r + 1) as f32;
            }
        }
        for y in 0..h {
            for x in 0..w {
                let mut s = 0.0;
                for k in -r..=r {
                    s += tmp[(y as isize + k).clamp(0, h as isize - 1) as usize * w + x];
                }
                m[y * w + x] = s / (2 * r + 1) as f32;
            }
        }
    }
}

/// Where a loading screen's art and the logo go in a menu-style icon.
pub struct Layout {
    /// The art's square (x, y, side) in the 640×480 loading screen, clear of its progress bar.
    pub art: (f32, f32, f32),
    /// The logo's width, and its top-left corner in the icon.
    pub logo_w: usize,
    pub logo_at: (usize, usize),
    /// Darkened towards the logo: from the bottom (or the top), over this many rows.
    pub shade_bottom: bool,
    pub shade_rows: usize,
}

pub const ENDURO: Layout = Layout { art: (180.0, 70.0, 410.0), logo_w: 470, logo_at: (21, 0), shade_bottom: true, shade_rows: 210 };
/// The chrome logo in the main menu's 640×480 background.
const LOGO: (f32, f32, f32, f32) = (392.0, 4.0, 244.0, 94.0);

/// A menu-style icon: the loading screen's art, darkened to the menus' purple towards the logo, the
/// chrome logo keyed off its dark ground and glowing blue.
pub fn menu_style(screen: &Picture, menu: &Picture, l: &Layout) -> Vec<u8> {
    let mut c = scaled(screen, (l.art.0, l.art.1, l.art.2, l.art.2), SIZE, SIZE);
    let purple = [12.0, 8.0, 30.0];
    for i in 0..l.shade_rows {
        let a = 200.0 / 255.0 * (1.0 - i as f32 / l.shade_rows as f32);
        let y = if l.shade_bottom { SIZE - 1 - i } else { i };
        for x in 0..SIZE {
            let p = &mut c.rgb[y * SIZE + x];
            *p = [0, 1, 2].map(|k| p[k] + (purple[k] - p[k]) * a);
        }
    }
    let lh = (l.logo_w as f32 * LOGO.3 / LOGO.2).round() as usize;
    let logo = scaled(menu, LOGO, l.logo_w, lh);
    let (lx, ly) = (l.logo_at.0, if l.shade_bottom { SIZE - lh - 26 } else { l.logo_at.1 });
    let key: Vec<f32> = logo.rgb.iter().map(|p| ((0.299 * p[0] + 0.587 * p[1] + 0.114 * p[2] - 38.0) * 4.0 / 255.0).clamp(0.0, 1.0)).collect();
    let mut glow = vec![0.0; SIZE * SIZE];
    for y in 0..lh {
        for x in 0..l.logo_w {
            glow[(ly + y) * SIZE + lx + x] = key[y * l.logo_w + x];
        }
    }
    blur(&mut glow, SIZE, SIZE, 6);
    let blue = [90.0, 110.0, 255.0];
    for (p, g) in c.rgb.iter_mut().zip(&glow) {
        let a = (g * 1.6).min(1.0);
        *p = [0, 1, 2].map(|k| p[k] + (blue[k] - p[k]) * a);
    }
    for y in 0..lh {
        for x in 0..l.logo_w {
            let (a, q) = (key[y * l.logo_w + x], logo.rgb[y * l.logo_w + x]);
            let p = &mut c.rgb[(ly + y) * SIZE + lx + x];
            *p = [0, 1, 2].map(|k| p[k] + (q[k] - p[k]) * a);
        }
    }
    c.rgb.iter().flat_map(|p| p.map(|v| v.round().clamp(0.0, 255.0) as u8)).collect()
}

/// PNG bytes of a SIZE×SIZE RGB picture.
pub fn png(rgb: &[u8]) -> Result<Vec<u8>, String> {
    let mut bytes = Vec::new();
    let mut enc = png::Encoder::new(&mut bytes, SIZE as u32, SIZE as u32);
    enc.set_color(png::ColorType::Rgb);
    enc.set_depth(png::BitDepth::Eight);
    let mut w = enc.write_header().map_err(|e| e.to_string())?;
    w.write_image_data(rgb).map_err(|e| e.to_string())?;
    w.finish().map_err(|e| e.to_string())?;
    Ok(bytes)
}

/// A 640×480 picture from one of the CD's UI archives (the entry whose name ends in `name`).
fn screen(game_dir: &Path, dat: &str, name: &str) -> Result<Picture, String> {
    let path = crate::gamedata::find_ci(&game_dir.join("UI"), dat).ok_or(format!("no UI/{dat}"))?;
    let bytes = std::fs::read(&path).map_err(|e| format!("{}: {e}", path.display()))?;
    let archive = mm2_formats::rs2::Archive::parse(&bytes).map_err(|e| format!("{dat}: {e}"))?;
    let entry = archive
        .entries()
        .iter()
        .find(|e| e.name.to_ascii_lowercase().ends_with(name))
        .ok_or(format!("no {name} in {dat}"))?;
    let tga = mm2_formats::tga::parse(archive.data(entry)).map_err(|e| format!("{name}: {e}"))?;
    if (tga.width, tga.height) != (640, 480) {
        return Err(format!("{name} is {}×{}, not 640×480", tga.width, tga.height));
    }
    Ok(Picture::from_rgba(640, 480, &tga.rgba))
}

/// The icon made from the CD whose GAME folder is `game_dir`, and which design it is.
pub fn from_cd(game_dir: &Path) -> Result<(Vec<u8>, &'static str), String> {
    let menu = screen(game_dir, "MAINMENU.DAT", "background_01.tga");
    let mut why = Vec::new();
    for (dat, name, layout, design) in [("LOADEND.DAT", "enduro.tga", &ENDURO, "enduro rider")] {
        match (&menu, screen(game_dir, dat, name)) {
            (Ok(menu), Ok(art)) => return Ok((png(&menu_style(&art, menu, layout))?, design)),
            (Err(e), _) => why.push(e.clone()),
            (_, Err(e)) => why.push(e),
        }
    }
    let start = screen(game_dir, "INTRO3.DAT", "mcm2_legalscreen01.tga").map_err(|e| format!("{}; {e}", why.join("; ")))?;
    Ok((png(&compose(&start))?, "start screen"))
}

/// Where the tile's icon is: each app folder's sce_sys/icon0.png. (The system's copy in
/// /user/appmeta is out of the app's reach: the console copies the app's when it registers it.)
pub fn targets(apps: &[PathBuf]) -> Vec<PathBuf> {
    apps.iter().map(|a| a.join("sce_sys/icon0.png")).collect()
}

/// Writes `png` to each target that doesn't hold it yet (through a .part file); a line for the log
/// for each it wrote or couldn't.
pub fn install(png: &[u8], targets: &[PathBuf]) -> Vec<String> {
    targets
        .iter()
        .filter(|t| std::fs::read(t).map_or(true, |had| had != png))
        .map(|t| {
            let part = t.with_extension("png.part");
            let r = std::fs::write(&part, png).and_then(|_| std::fs::rename(&part, t));
            match r {
                Ok(()) => format!("ok   icon {}", t.display()),
                Err(e) => {
                    let _ = std::fs::remove_file(&part);
                    format!("WARN icon {}: {e}", t.display())
                }
            }
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sky_above_art_between_ground_below() {
        // A made-up start screen: blue sky rows, red art, green ground rows.
        let (w, h) = (640, 480);
        let mut rgba = Vec::new();
        for y in 0..h {
            for _ in 0..w {
                rgba.extend(match y {
                    0..14 => [0, 0, 255, 255],
                    300..330 => [0, 255, 0, 255],
                    _ => [255, 0, 0, 255],
                });
            }
        }
        let rgb = compose(&Picture::from_rgba(w, h, &rgba));
        assert_eq!(rgb.len(), SIZE * SIZE * 3);
        let px = |x: usize, y: usize| &rgb[(y * SIZE + x) * 3..(y * SIZE + x) * 3 + 3];
        assert_eq!(px(256, 0), [0, 0, 255], "the sky at the top");
        assert_eq!(px(256, SIZE - 1), [0, 255, 0], "the ground at the bottom");
        assert_eq!(px(256, SIZE / 2 - 60)[0], 255, "the art in the middle");
        let png = png(&rgb).unwrap();
        assert_eq!(&png[1..4], b"PNG");
    }

    #[test]
    fn the_logo_glows_where_the_layout_puts_it() {
        let flat = |c: u8| Picture::from_rgba(640, 480, &[c, c, c, 255].repeat(640 * 480));
        // Art mid grey, the menu all bright: the logo (keyed by brightness) covers its box.
        let rgb = menu_style(&flat(100), &flat(250), &ENDURO);
        let px = |x: usize, y: usize| rgb[(y * SIZE + x) * 3];
        assert_eq!(px(256, SIZE - 60), 250, "the logo at the bottom");
        assert!(px(256, 100) < 110, "the art above it");
        assert!(px(256, 100) > 90);
    }

    #[test]
    fn written_where_the_tile_looks() {
        let root = std::env::temp_dir().join(format!("mm2-ps5-icon-{}", std::process::id()));
        let app = root.join("PPSA20002");
        std::fs::create_dir_all(app.join("sce_sys")).unwrap();
        let t = targets(&[app.clone()]);
        assert_eq!(t, [app.join("sce_sys/icon0.png")]);
        let lines = install(b"icon", &t);
        assert!(lines[0].starts_with("ok"), "{lines:?}");
        assert_eq!(std::fs::read(&t[0]).unwrap(), b"icon");
        assert!(install(b"icon", &t).is_empty(), "the same icon isn't written again");
        std::fs::remove_dir_all(&root).unwrap();
    }
}
