use std::fs;
use std::io::{BufRead, BufReader};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

fn bin() -> PathBuf {
    PathBuf::from(env!("CARGO_BIN_EXE_nexus"))
}

struct Child {
    child: std::process::Child,
    port: u16,
}

impl Child {
    fn receive(data: &Path, save: &Path, auto: bool) -> Self {
        let mut cmd = Command::new(bin());
        cmd.args(["--data-dir", data.to_str().unwrap(), "--save-dir", save.to_str().unwrap(), "receive", "--port", "0", "--once"]);
        if auto {
            cmd.arg("--auto-accept");
        } else {
            cmd.arg("--auto-files");
        }
        let mut child = cmd.stdout(Stdio::piped()).stderr(Stdio::piped()).spawn().unwrap();
        let mut port = String::new();
        let mut stdout = BufReader::new(child.stdout.take().unwrap());
        stdout.read_line(&mut port).unwrap();
        let port = port.trim().trim_start_matches("port ").parse().unwrap();
        Self { child, port }
    }

    fn wait(mut self) -> String {
        let status = self.child.wait().unwrap();
        let mut err = String::new();
        if let Some(stderr) = self.child.stderr.as_mut() {
            use std::io::Read;
            stderr.read_to_string(&mut err).ok();
        }
        assert!(status.success(), "{err}");
        err
    }
}

#[test]
fn two_cli_processes_pair_transfer_and_reconnect() {
    let root = std::env::temp_dir().join(format!("nexus-cli-{}", std::process::id()));
    let a = root.join("a");
    let b = root.join("b");
    let a_in = a.join("in");
    let b_in = b.join("in");
    fs::create_dir_all(&a_in).unwrap();
    fs::create_dir_all(&b_in).unwrap();
    let payload = b"loopback-file";
    let from_b = b.join("out.bin");
    fs::write(&from_b, payload).unwrap();

    let recv = Child::receive(&a, &a_in, true);
    let port = recv.port;
    let send = Command::new(bin())
        .args(["--data-dir", b.to_str().unwrap(), "send", &format!("127.0.0.1:{port}"), from_b.to_str().unwrap()])
        .output()
        .unwrap();
    assert!(send.status.success(), "{}", String::from_utf8_lossy(&send.stderr));
    let stdout = String::from_utf8(send.stdout).unwrap();
    assert!(stdout.contains("capabilities file-transfer"), "{stdout}");
    assert!(stdout.contains("sha256 "), "{stdout}");
    recv.wait();
    assert_eq!(fs::read(a_in.join("out.bin")).unwrap(), payload);

    let again = Child::receive(&a, &a_in, false);
    let from_b2 = b.join("out2.bin");
    fs::write(&from_b2, b"second").unwrap();
    let send2 = Command::new(bin())
        .args(["--data-dir", b.to_str().unwrap(), "send", &format!("127.0.0.1:{}", again.port), from_b2.to_str().unwrap()])
        .output()
        .unwrap();
    assert!(send2.status.success(), "{}", String::from_utf8_lossy(&send2.stderr));
    again.wait();
    assert_eq!(fs::read(a_in.join("out2.bin")).unwrap(), b"second");

    let back = Child::receive(&b, &b_in, true);
    let from_a = a.join("back.bin");
    fs::write(&from_a, b"back").unwrap();
    let send3 = Command::new(bin())
        .args(["--data-dir", a.to_str().unwrap(), "send", &format!("127.0.0.1:{}", back.port), from_a.to_str().unwrap()])
        .output()
        .unwrap();
    assert!(send3.status.success(), "{}", String::from_utf8_lossy(&send3.stderr));
    back.wait();
    assert_eq!(fs::read(b_in.join("back.bin")).unwrap(), b"back");

    // Features that live in the apps fail with a real error from the core, never a fake success.
    let stub = Command::new(bin()).args(["--data-dir", a.to_str().unwrap(), "call", "media-streaming"]).output().unwrap();
    assert!(!stub.status.success());
    let err = String::from_utf8_lossy(&stub.stderr);
    assert!(err.contains("unsupported"), "{err}");

    let caps = Command::new(bin()).args(["--data-dir", a.to_str().unwrap(), "capabilities"]).output().unwrap();
    assert_eq!(String::from_utf8(caps.stdout).unwrap().trim(), "file-transfer");
    // Each process kept its device key in the keychain; take both out again.
    for dir in [&a, &b] {
        let text = fs::read_to_string(dir.join("identity.json")).unwrap_or_default();
        if let Some(id) = text.split("\"deviceId\"").nth(1).and_then(|rest| rest.split('"').nth(1)) {
            nexus_core::discard_device_key(id);
        }
    }
    let _ = fs::remove_dir_all(root);
}
