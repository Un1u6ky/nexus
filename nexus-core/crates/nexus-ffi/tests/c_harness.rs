use std::path::PathBuf;
use std::process::Command;

#[test]
fn c_harness_links_the_static_library_and_checks_sha256() {
    let exe = std::env::current_exe().unwrap();
    let lib = exe.parent().unwrap().parent().unwrap().join("libnexus_ffi.a");
    assert!(lib.exists(), "static library not found at {}", lib.display());
    let manifest = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    let source = manifest.join("../../tests/ffi-harness/main.c");
    let include = manifest.join("../../include");
    let out = std::env::temp_dir().join(format!("nexus-ffi-harness-{}", std::process::id()));
    // On a Mac the core keeps its device key in the keychain and reads the network setup, so the
    // static library needs these system frameworks, as the Mac and iPhone apps link them.
    let frameworks: &[&str] = if cfg!(target_os = "macos") {
        &["-framework", "Security", "-framework", "CoreFoundation", "-framework", "SystemConfiguration"]
    } else {
        &[]
    };
    let compile = Command::new("cc")
        .arg("-o")
        .arg(&out)
        .arg(&source)
        .arg(&lib)
        .arg(format!("-I{}", include.display()))
        .args(["-liconv", "-lSystem", "-lc", "-lm", "-lpthread"])
        .args(frameworks)
        .output()
        .expect("cc");
    assert!(
        compile.status.success(),
        "cc failed\n{}{}",
        String::from_utf8_lossy(&compile.stdout),
        String::from_utf8_lossy(&compile.stderr)
    );
    let run = Command::new(&out).output().expect("harness");
    let stdout = String::from_utf8_lossy(&run.stdout);
    let stderr = String::from_utf8_lossy(&run.stderr);
    for id in stdout.lines().filter_map(|line| line.strip_prefix("device ")) {
        nexus_core::discard_device_key(id.trim());
    }
    assert!(run.status.success(), "harness failed\n{stdout}{stderr}");
    assert!(stdout.contains("event DeviceFound"), "{stdout}");
    assert!(stdout.contains("event TransferProgress"), "{stdout}");
    assert!(stdout.contains("sha256 match"), "{stdout}");
    let _ = std::fs::remove_file(out);
}
