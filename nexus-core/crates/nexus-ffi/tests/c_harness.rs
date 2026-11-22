use std::path::{Path, PathBuf};
use std::process::Command;

/// Builds `tests/ffi-harness/main.c` against the core and runs it: two cores pair over loopback, send a file,
/// and the program checks the SHA-256 and the events. On Mac and Linux it links the static library, as the Mac,
/// iPhone, and Linux apps do. On Windows it links `nexus_ffi.dll` through its import library, as the Windows app
/// does: the static library there also needs import libraries from the cargo registry.
#[test]
fn c_harness_links_the_static_library_and_checks_sha256() {
    let target = profile_dir();
    let manifest = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    let source = manifest.join("../../tests/ffi-harness/main.c");
    let include = manifest.join("../../include");
    let work = std::env::temp_dir().join(format!("nexus-ffi-harness-{}", std::process::id()));
    std::fs::create_dir_all(&work).unwrap();
    let out = build(&target, &source, &include, &work);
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
    let _ = std::fs::remove_dir_all(work);
}

/// `target/debug` (or `release`): the folder above the test program's `deps` (before Rust 1.100) or `build`.
fn profile_dir() -> PathBuf {
    let exe = std::env::current_exe().unwrap();
    exe.ancestors()
        .find(|dir| matches!(dir.file_name().and_then(|name| name.to_str()), Some("deps" | "build")))
        .and_then(Path::parent)
        .unwrap_or_else(|| panic!("no target folder above {}", exe.display()))
        .to_path_buf()
}

/// The newest `name` cargo made for nexus-ffi: beside the profile, in `deps`, or, since Rust 1.100, in the
/// library's own `build/nexus-ffi/<hash>/out`. The newest one, so an old copy left by an earlier build never wins.
fn core_file(target: &Path, name: &str) -> PathBuf {
    let mut places = vec![target.join(name), target.join("deps").join(name)];
    if let Ok(entries) = std::fs::read_dir(target.join("build").join("nexus-ffi")) {
        places.extend(entries.flatten().map(|entry| entry.path().join("out").join(name)));
    }
    places
        .into_iter()
        .filter(|path| path.exists())
        .max_by_key(|path| path.metadata().and_then(|meta| meta.modified()).ok())
        .unwrap_or_else(|| panic!("{name} not found under {}", target.display()))
}

#[cfg(not(windows))]
fn build(target: &Path, source: &Path, include: &Path, work: &Path) -> PathBuf {
    let lib = core_file(target, "libnexus_ffi.a");
    let out = work.join("harness");
    // On a Mac the core keeps its device key in the keychain and reads the network setup, so the
    // static library needs these system frameworks, as the Mac and iPhone apps link them.
    let frameworks: &[&str] = if cfg!(target_os = "macos") {
        &["-framework", "Security", "-framework", "CoreFoundation", "-framework", "SystemConfiguration"]
    } else {
        &[]
    };
    let system: &[&str] = if cfg!(target_os = "macos") { &["-liconv", "-lSystem", "-lc", "-lm", "-lpthread"] } else { &["-lc", "-lm", "-lpthread", "-ldl"] };
    let compile = Command::new("cc")
        .arg("-o")
        .arg(&out)
        .arg(source)
        .arg(&lib)
        .arg(format!("-I{}", include.display()))
        .args(system)
        .args(frameworks)
        .output()
        .expect("cc");
    assert!(
        compile.status.success(),
        "cc failed\n{}{}",
        String::from_utf8_lossy(&compile.stdout),
        String::from_utf8_lossy(&compile.stderr)
    );
    out
}

#[cfg(windows)]
fn build(target: &Path, source: &Path, include: &Path, work: &Path) -> PathBuf {
    // The import library sits beside the DLL cargo made with it.
    let import = core_file(target, "nexus_ffi.dll.lib");
    let dll = import.with_file_name("nexus_ffi.dll");
    assert!(dll.exists(), "nexus_ffi.dll not found beside {}", import.display());
    let triple = if cfg!(target_arch = "aarch64") { "aarch64-pc-windows-msvc" } else { "x86_64-pc-windows-msvc" };
    let mut cl = cc::windows_registry::find(triple, "cl.exe").expect("Visual Studio's C compiler (cl.exe) was not found");
    let out = work.join("harness.exe");
    let compile = cl
        .current_dir(work)
        .arg("/nologo")
        .arg(format!("/I{}", include.display()))
        .arg(source)
        .arg(&import)
        .arg(format!("/Fe{}", out.display()))
        .output()
        .expect("cl");
    assert!(
        compile.status.success(),
        "cl failed\n{}{}",
        String::from_utf8_lossy(&compile.stdout),
        String::from_utf8_lossy(&compile.stderr)
    );
    // The program finds the DLL beside itself.
    std::fs::copy(&dll, work.join("nexus_ffi.dll")).unwrap();
    out
}
