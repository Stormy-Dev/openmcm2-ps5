//! OpenMCM2 on the PS5: the game itself (mm2-viewer's `Game`), driven by this title.
//!
//! The title finds the game's files (the player's own Motocross Madness 2 CD, copied over: nothing of
//! the game ships with it), keeps the saves in /data/openmcm2/user, reads the DualSense, plays the
//! game's mix through AudioOut and draws on the static RADV at the display's size. Everything is
//! logged as with the diag title: /data/openmcm2/openmcm2.log and, over UDP, the Mac
//! (tools/logrecv.py); the game's own messages (its stderr) go there too.
//!
//! Music in races: the player's own .ogg/.wav in /data/openmcm2/music (none there: none, as in the
//! original), at launch::MUSIC until changed on the Sound page, which says where the folder is. The game's
//! saved choices (launcher.ini in the saves folder) come back at each start (launch.rs).
//!
//! /data/openmcm2/game.conf (optional, key=value): log_host, log_port, game_dir (where the game's
//! files are, instead of looking), args (more of mm2-viewer's options, e.g. `--enhanced`).
// SPDX-License-Identifier: GPL-3.0-or-later

pub mod cdimage;
/// What mm2-launcher's iso.rs (included by cdimage.rs) calls as `crate::game`.
mod game {
    pub(crate) use crate::gamedata::find_ci;
}
pub mod config;
pub mod dualsense;
pub mod gamedata;
pub mod icon;
pub mod launch;
pub mod nocd;

#[cfg(target_vendor = "sie")]
mod run;

/// Entry from the C shell (shell/main.c). Returns 0, or 1 when the game could not run.
#[cfg(target_vendor = "sie")]
#[no_mangle]
pub extern "C" fn mm2_title_main(data_dir: *const std::ffi::c_char, title_dir: *const std::ffi::c_char) -> std::ffi::c_int {
    let data_dir = unsafe { std::ffi::CStr::from_ptr(data_dir) }.to_string_lossy().into_owned();
    let title_dir = unsafe { std::ffi::CStr::from_ptr(title_dir) }.to_string_lossy().into_owned();
    run::main(&data_dir, &title_dir) as std::ffi::c_int
}
