fn main() {
    let lib = format!("{}/../../.deps/vt/lib", env!("CARGO_MANIFEST_DIR"));
    let archive = format!("{lib}/libghostty-vt.a");
    assert!(std::path::Path::new(&archive).exists(), "run scripts/deps.sh vt first");
    // By full path: `-l` would pick the dylib that sits next to it.
    println!("cargo:rustc-link-arg={archive}");
    println!("cargo:rustc-link-lib=c++");
    println!("cargo:rerun-if-changed={archive}");
}
