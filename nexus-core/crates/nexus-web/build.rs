fn main() {
    // include_dir! embeds the shell, but on stable Rust it cannot track changes outside the crate.
    println!("cargo:rerun-if-changed=../../../nexus-web/dist");
}
