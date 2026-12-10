#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""tools/package.py <title folder> <version> [--ps5-repo URL] [--engine-repo URL]

Makes the release package of a built title, laid out as Recomp Store packages are (a folder named
for the title ID in <title>/release/<TITLEID>.zip):

  <TITLEID>/eboot.bin, sce_module/, sce_sys/, build-id.txt   the build (toolchain/b0.sh <title>)
  <TITLEID>/game/PUT YOUR CD HERE.txt                        where the player's own CD goes
  <TITLEID>/licenses/                                        tools/licenses.py
  <TITLEID>/HOW TO INSTALL.txt                               <title>/package/HOW TO INSTALL.txt
  <TITLEID>/build-manifest.json                              version, build, the sources' revisions,
                                                             ai_assisted, each file's SHA-256
The zip is reproducible (fixed dates and order); its SHA-256 is printed for the store's catalog.

A release must name where its exact source is (GPL-3.0): --ps5-repo and --engine-repo, public
repositories holding the commits the build ID names. Without them the package is marked
"not for release" in its manifest, for testing only. Both source trees must be clean and at the
commits the build was made from.
"""
import argparse, hashlib, json, pathlib, shutil, subprocess, sys, zipfile

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent
ENGINE = ROOT.parent / "openmcm2"
STAMP = (2026, 1, 1, 0, 0, 0)


def die(msg):
    sys.exit(f"package.py: {msg}")


def git(repo, *args):
    return subprocess.check_output(["git", "-C", str(repo), *args], text=True).strip()


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("title")
    ap.add_argument("version")
    ap.add_argument("--ps5-repo")
    ap.add_argument("--engine-repo")
    a = ap.parse_args()
    title = pathlib.Path(a.title).resolve()
    param = json.loads((title / "sce_sys" / "param.json").read_text())
    tid = param["titleId"]
    app = title / "build" / "app" / tid
    if not (app / "eboot.bin").is_file():
        die(f"no build at {app}: toolchain/b0.sh {title.name} first")
    build_id = (app / "build-id.txt").read_text().strip()
    # game-<date>-mm2.<engine commit>-ps5.<ps5 commit>
    try:
        engine_rev = build_id.split("-mm2.")[1].split("-ps5.")[0]
        ps5_rev = build_id.split("-ps5.")[1]
    except IndexError:
        die(f"build ID {build_id!r} names no revisions")
    for repo, rev in ((ROOT, ps5_rev), (ENGINE, engine_rev)):
        if git(repo, "status", "--porcelain", "--untracked-files=no"):
            die(f"{repo} has uncommitted changes: commit, rebuild, then package")
        head = git(repo, "rev-parse", "HEAD")
        if not head.startswith(rev):
            die(f"{repo} is at {head[:7]}, the build was made from {rev}: rebuild first")
    release = a.ps5_repo is not None and a.engine_repo is not None

    out = title / "release"
    stage = out / tid
    if out.exists():
        shutil.rmtree(out)
    shutil.copytree(app, stage)
    pkg = title / "package"
    for f in sorted(pkg.rglob("*")) if pkg.is_dir() else []:
        if f.is_file():
            dest = stage / f.relative_to(pkg)
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(f, dest)
    subprocess.check_call([sys.executable, str(HERE / "licenses.py"), str(title), str(stage / "licenses")])

    files = {str(p.relative_to(stage)): sha256(p) for p in sorted(stage.rglob("*")) if p.is_file()}
    manifest = {
        "name": f"{param['localizedParameters']['en-US']['titleName']} {a.version}",
        "title": tid,
        "version": a.version,
        "build": build_id,
        "ai_assisted": True,
        "release": release,
        "sources": {
            "ps5": {"repo": a.ps5_repo or "not published yet", "commit": git(ROOT, "rev-parse", "HEAD")},
            "engine": {"repo": a.engine_repo or "not published yet", "commit": git(ENGINE, "rev-parse", "HEAD"),
                       "upstream": "https://github.com/crspytopgn/openmcm2"},
        },
        "game_data": "none: the player brings their own Motocross Madness 2 CD",
        "files": files,
    }
    (stage / "build-manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")

    zpath = out / f"{tid}.zip"
    with zipfile.ZipFile(zpath, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for p in sorted(stage.rglob("*")):
            if p.is_file():
                info = zipfile.ZipInfo(str(p.relative_to(out)), STAMP)
                info.compress_type = zipfile.ZIP_DEFLATED
                info.external_attr = 0o644 << 16
                z.writestr(info, p.read_bytes(), compresslevel=9)
    size = zpath.stat().st_size
    print(f"   {zpath} ({size / 1e6:.1f} MB, {len(files) + 1} files)")
    print(f"   sha256 {sha256(zpath)}")
    print(f"   build {build_id}, version {a.version}")
    if not release:
        print("   NOT FOR RELEASE: no --ps5-repo/--engine-repo, so the manifest names no public source")


if __name__ == "__main__":
    main()
