//! Bundles the program archive of `zig build -Demit-program-archive=true`.

fn main() {
    println!("cargo:rerun-if-changed=build.rs");
    println!("cargo:rerun-if-env-changed=GHOSTTY_PROGRAM_DIR");
    if std::env::var_os("CARGO_FEATURE_PROGRAM").is_some() {
        let directory = std::env::var("GHOSTTY_PROGRAM_DIR").expect("GHOSTTY_PROGRAM_DIR names the archive's directory");
        println!("cargo:rerun-if-changed={directory}/libghostty-program.a");
        println!("cargo:rustc-link-search=native={directory}");
        println!("cargo:rustc-link-lib=static=ghostty-program");
    }
}
