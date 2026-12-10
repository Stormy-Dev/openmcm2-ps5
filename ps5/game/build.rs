//! The build id (tools/build-title.sh sets MM2_BUILD_ID) for the log.
fn main() {
    println!("cargo:rerun-if-env-changed=MM2_BUILD_ID");
    let id = std::env::var("MM2_BUILD_ID").unwrap_or_else(|_| "dev".into());
    println!("cargo:rustc-env=MM2_BUILD_ID={id}");
}
