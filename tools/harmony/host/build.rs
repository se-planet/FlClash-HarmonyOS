use std::{env, fs, path::PathBuf};

fn main() {
    // The macOS unit-test binary uses Apple's linker, not the OHOS NDK.
    if env::var("CARGO_CFG_TARGET_ENV").as_deref() != Ok("ohos") {
        return;
    }
    let out = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    let lib = PathBuf::from(env::var_os("NDK").unwrap()).join("llvm/lib/aarch64-linux-ohos");
    let script = format!(
        "GROUP ( {} {} )",
        lib.join("libc++_static.a").display(),
        lib.join("libc++abi.a").display()
    );
    fs::write(out.join("libstdc++.a"), script).unwrap();
    println!("cargo:rustc-link-search=native={}", out.display());
    println!("cargo:rustc-link-arg=-Wl,--no-undefined");
    println!("cargo:rerun-if-env-changed=NDK");
}
