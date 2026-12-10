#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""tools/licenses.py <title folder> <out dir>: every licence a title's package carries.

The title is GPL-3.0-or-later as a whole. Into <out dir> go:
  GPL-3.0.txt                  this project's licence (LICENSE)
  OpenMCM2-MIT.txt, -Apache    OpenMCM2, the game engine (MIT OR Apache-2.0)
  Mesa/…                       the RADV Vulkan driver's licences (PS5_Mesa's licenses/)
  PS5_Vulkan-NOTICE.md         PS5_Vulkan's notices (its runtime and the driver build, GPL-3.0)
  LLVM-exception.txt           the LLVM runtime pieces' Apache-2.0 WITH LLVM-exception
  THIRD-PARTY-CRATES.txt       each Rust crate linked in: name, version, licence, source, and the
                               licence files it ships, in full
  README.txt                   what is where, and where the source is
Run on the host after a build; needs cargo (for `cargo metadata`) and the crates in the registry.
"""
import json, os, pathlib, shutil, subprocess, sys

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent                      # ps5/
TOP = ROOT.parent                       # ~/openmcm2-ps5
THIRD = TOP / "third_party"
OPENMCM2 = TOP / "openmcm2"
LICENCE_NAMES = ("license", "licence", "copying", "notice", "unlicense")


def need(path):
    if not path.exists():
        sys.exit(f"licenses.py: {path} missing")
    return path


def crates(title_dir):
    """The crates the title's package links (normal dependencies, for the console's FreeBSD-shaped
    target), with their metadata."""
    package = None
    for line in (title_dir / "Cargo.toml").read_text().splitlines():
        if line.startswith("name = "):
            package = line.split('"')[1]
            break
    meta = json.loads(subprocess.check_output(
        ["cargo", "metadata", "--format-version", "1", "--filter-platform", "x86_64-unknown-freebsd"],
        cwd=ROOT))
    nodes = {n["id"]: n for n in meta["resolve"]["nodes"]}
    pkgs = {p["id"]: p for p in meta["packages"]}
    root = next(p["id"] for p in meta["packages"] if p["name"] == package)
    seen, stack = set(), [root]
    while stack:
        i = stack.pop()
        if i in seen:
            continue
        seen.add(i)
        for d in nodes[i]["deps"]:
            if any(k["kind"] in (None, "normal") for k in d["dep_kinds"]):
                stack.append(d["pkg"])
    return sorted((pkgs[i] for i in seen), key=lambda p: (p["name"], p["version"]))


def licence_files(pkg):
    d = pathlib.Path(pkg["manifest_path"]).parent
    files = [f for f in sorted(d.iterdir()) if f.is_file() and f.name.lower().startswith(LICENCE_NAMES)]
    if pkg.get("license_file"):
        f = d / pkg["license_file"]
        if f.is_file() and f not in files:
            files.append(f)
    return files


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    title_dir, out = pathlib.Path(sys.argv[1]).resolve(), pathlib.Path(sys.argv[2])
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)
    shutil.copy(need(ROOT / "LICENSE"), out / "GPL-3.0.txt")
    shutil.copy(need(OPENMCM2 / "LICENSE-MIT"), out / "OpenMCM2-MIT.txt")
    shutil.copy(need(OPENMCM2 / "LICENSE-APACHE"), out / "OpenMCM2-Apache-2.0.txt")
    shutil.copytree(need(THIRD / "PS5_Mesa" / "licenses"), out / "Mesa")
    shutil.copy(need(THIRD / "PS5_Vulkan" / "NOTICE.md"), out / "PS5_Vulkan-NOTICE.md")

    lines, llvm, missing = [], None, []
    for p in crates(title_dir):
        files = licence_files(p)
        source = p.get("repository") or (f"https://crates.io/crates/{p['name']}" if p.get("source") else "this project")
        lines.append("=" * 100)
        lines.append(f"{p['name']} {p['version']}  —  {p.get('license') or 'see its licence file'}")
        lines.append(f"source: {source}")
        if not files and p.get("source"):
            missing.append(p["name"])
        for f in files:
            if "LLVM-exception" in f.name and llvm is None:
                llvm = f
            lines.append("-" * 100)
            lines.append(f"{f.name}:")
            lines.append(f.read_text(errors="replace").rstrip())
        lines.append("")
    (out / "THIRD-PARTY-CRATES.txt").write_text(
        "The Rust crates linked into this title, with the licence files each ships.\n"
        "Crates without a file of their own are under the licence named (texts in this folder and\n"
        "in other crates' entries: MIT, Apache-2.0, BSD, Zlib, ISC, Unicode-3.0, MPL-2.0, LGPL-2.1).\n"
        "The Rust standard library (core, alloc, std and their crates) is MIT OR Apache-2.0.\n\n"
        + "\n".join(lines))
    if llvm:
        shutil.copy(llvm, out / "LLVM-exception.txt")
    (out / "README.txt").write_text(
        "OpenMCM2 for PS5 is free software under the GNU GPL, version 3 or later (GPL-3.0.txt).\n"
        "It is built from:\n"
        "  - OpenMCM2, the Motocross Madness 2 engine: https://github.com/crspytopgn/openmcm2\n"
        "    (MIT OR Apache-2.0: OpenMCM2-MIT.txt, OpenMCM2-Apache-2.0.txt)\n"
        "  - the PS5 title around it (this package's source; see build-manifest.json for the exact\n"
        "    revisions and where to get them), GPL-3.0-or-later\n"
        "  - RADV, Mesa's Vulkan driver, in PS5_Mesa's fork (MIT and others: Mesa/)\n"
        "  - PS5_Vulkan's runtime and RUFFLE5's title kit (GPL-3.0-or-later: PS5_Vulkan-NOTICE.md)\n"
        "  - the public ps5-payload-sdk (GPL-3.0-or-later) and LLVM's runtime pieces\n"
        "    (Apache-2.0 WITH LLVM-exception: LLVM-exception.txt)\n"
        "  - the Rust crates in THIRD-PARTY-CRATES.txt\n"
        "The package's icon (sce_sys/icon0.png) is an illustration made with Google Gemini\n"
        "(game/art/icon-source-gemini.jpeg in the source). After your CD is in place, the app makes\n"
        "the tile's icon from your own CD instead.\n"
        "No Sony SDK file and nothing of the game Motocross Madness 2 is in this package: you bring\n"
        "your own CD.\n\n"
        "Source: the GPL-3.0 asks that the complete source of this build be available. build-manifest.json\n"
        "names both repositories and the exact commits; the same source is offered for at least three\n"
        "years from the release, on request through the repositories' issue trackers.\n"
        "THIRD-PARTY-CRATES.txt: two crates ship no licence file of their own: profiling (MIT OR\n"
        "Apache-2.0) and spirv (Apache-2.0); the licence texts are OpenMCM2-MIT.txt and\n"
        "OpenMCM2-Apache-2.0.txt.\n")
    print(f"licenses: {len(list(out.rglob('*')))} files in {out}"
          + (f"; crates without a licence file of their own: {', '.join(sorted(set(missing)))}" if missing else ""))


if __name__ == "__main__":
    main()
