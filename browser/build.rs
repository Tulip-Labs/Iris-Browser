//! libcef.so and its resources sit next to the binary (cef-dll-sys copies
//! them there, and the Nix package installs them there): find them by
//! $ORIGIN, not by LD_LIBRARY_PATH.
fn main() {
    println!("cargo::rustc-link-arg-bins=-Wl,-rpath,$ORIGIN");
}
