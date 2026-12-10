//! Embeds the shader corpus (shaders/*.wgsl, shaders/rt/*.wgsl — written by
//! `MM2_SHADER_DUMP=… cargo test -p mm2-viewer dump_shaders -- --ignored`, see tools/dump-shaders.sh)
//! and the build ID into the title.
use std::fmt::Write as _;
use std::path::Path;

fn list(dir: &Path) -> Vec<std::path::PathBuf> {
    let mut v: Vec<_> = std::fs::read_dir(dir)
        .unwrap_or_else(|e| panic!("{}: {e} (run tools/dump-shaders.sh)", dir.display()))
        .filter_map(|e| e.ok().map(|e| e.path()))
        .filter(|p| p.extension().is_some_and(|x| x == "wgsl"))
        .collect();
    v.sort();
    v
}

fn main() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR"));
    let shaders = root.join("shaders");
    println!("cargo:rerun-if-changed={}", shaders.display());
    println!("cargo:rerun-if-changed={}", shaders.join("rt").display());
    println!("cargo:rerun-if-env-changed=MM2_BUILD_ID");
    let mut out = String::from("/// (name, ray traced, WGSL) for every shader OpenMCM2 makes.\npub const CORPUS: &[(&str, bool, &str)] = &[\n");
    for (dir, rt) in [(shaders.clone(), false), (shaders.join("rt"), true)] {
        for p in list(&dir) {
            println!("cargo:rerun-if-changed={}", p.display());
            let name = p.file_stem().unwrap().to_string_lossy().into_owned();
            writeln!(out, "    ({name:?}, {rt}, include_str!({:?})),", p.display().to_string()).unwrap();
        }
    }
    out.push_str("];\n");
    let id = std::env::var("MM2_BUILD_ID").unwrap_or_else(|_| "dev".into());
    writeln!(out, "pub const BUILD_ID: &str = {id:?};").unwrap();
    let dest = Path::new(&std::env::var("OUT_DIR").unwrap()).join("corpus.rs");
    std::fs::write(dest, out).unwrap();
}
