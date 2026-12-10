# OpenMCM2 for PS5

[OpenMCM2](https://github.com/crspytopgn/openmcm2), the open-source engine for Motocross Madness 2 (2000),
as a native app for jailbroken PS5 consoles: 4K at the display's refresh rate (120 Hz where the TV
offers it), the DualSense, the console's sound. Nothing of the game is included: you bring your own
Motocross Madness 2 CD (or play the free demo / OpenMCM2's Free Pack).

Unofficial, non-commercial fan project. Not made, endorsed or supported by Microsoft, Rainbow Studios
or Sony Interactive Entertainment.

## Playing

Download `PPSA20002.zip` from the releases and follow its `HOW TO INSTALL.txt` (also in
[`ps5/game/package/`](ps5/game/package/HOW%20TO%20INSTALL.txt)). In short: install the app (Recomp Store or
by hand into `/data/homebrew/`), put your CD image or the CD's files in `PPSA20002/GameData/`, start
it from the home screen. Tested on firmware 13.60.

## What is where

| Path | What |
|---|---|
| `ps5/game` | The PS5 title (PPSA20002): finds and unpacks the game files, runs the engine on RADV, DualSense, AudioOut |
| `ps5/sys` | What every title shares: logging, crash handler, display, pad, audio |
| `ps5/shell` | The C start-up code of a title (imports, crash handler, pad and audio calls) |
| `ps5/diag-title` | A diagnostics title (PPSA20003) that checks GPU, shaders, pad and sound on a console |
| `ps5/tools` | Build, package and deploy scripts |
| `toolchain` | The build container (Arch Linux, LLVM, Rust nightly) and `b0.sh`, which runs every build step in it |
| `openmcm2` | The engine (submodule; the `ps5/platform` branch adds the interface a console front end needs) |
| `third_party` | Pinned submodules: PS5_Vulkan, PS5_Mesa (RADV for the PS5), the PS5 payload SDKs, ps5-rust, RUFFLE5 |

## Building

Needs Docker (on a Mac it runs as linux/amd64) and a few GB of disk.

```sh
git clone --recursive https://github.com/Stormy-Dev/openmcm2-ps5
cd openmcm2-ps5
bash toolchain/b0.sh image          # the build container
bash toolchain/b0.sh radv           # static RADV (Mesa for the PS5), ~10 min
bash toolchain/b0.sh game           # → ps5/game/build/app/PPSA20002
cd ps5 && python3 tools/package.py game <version> --ps5-repo <url> --engine-repo <url>
```

The engine's own tests run on any desktop: `cd openmcm2 && cargo test --workspace --exclude mm2-launcher`;
the PS5 crates' platform-neutral parts with `cargo test` in `ps5/` for the host target.

For deploying to a console during development, put `PS5_FTP=ftp://<console IP>:2121` (and for the
diagnostics title `MM2_LOG_HOST=<your computer's IP>`) in `ps5/tools/local.env`; it is not committed.

## Licence

The PS5 code in this repository is GPL-3.0-or-later (`LICENSE`), as it links PS5_Vulkan/RADV and builds
on RUFFLE5. The engine (OpenMCM2) is MIT OR Apache-2.0. A release's `licenses/` folder lists every
component and its licence. This repository contains no Sony SDK files and no part of Motocross
Madness 2. Motocross Madness is a trademark of Microsoft Corporation; PlayStation and PS5 are
trademarks of Sony Interactive Entertainment.

## Thanks

- crspytopgn for [OpenMCM2](https://github.com/crspytopgn/openmcm2)
- mpereiraesaa for [PS5_Vulkan](https://github.com/mpereiraesaa/PS5_Vulkan) and [PS5_Mesa](https://github.com/mpereiraesaa/PS5_Mesa)
- TheUnwelcomed for [RUFFLE5](https://github.com/TheUnwelcomed/RUFFLE5), the first Rust + wgpu title on RADV
- neokuze for [ps5-rust](https://github.com/neokuze/ps5-rust)
- the [ps5-payload-dev SDK](https://github.com/ps5-payload-dev/sdk) and [PS5_PayloadSDK](https://github.com/mihawk-99/PS5_PayloadSDK) authors

Made with AI assistance (Claude); every build was tested on a real console before release.
