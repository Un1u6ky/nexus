use std::path::PathBuf;
use std::process::ExitCode;
use std::time::Duration;

use clap::{Parser, Subcommand};
use nexus_core::{FeatureStatus, NexusEvent, NexusNode, NodeConfig};

#[derive(Parser)]
#[command(name = "nexus", about = "Nexus device core")]
struct Cli {
    #[arg(long, global = true, default_value = "nexus-data")]
    data_dir: PathBuf,
    #[arg(long, global = true)]
    save_dir: Option<PathBuf>,
    #[arg(long, global = true, default_value = "Nexus")]
    name: String,
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// Print this device's identity.
    Devices,
    /// Browse the local network, or list connected peers with --loopback.
    Discover {
        #[arg(long)]
        loopback: bool,
    },
    /// Send one file to host:port.
    Send {
        device: String,
        file: PathBuf,
    },
    /// Listen for one or more files.
    Receive {
        #[arg(long, default_value_t = 0)]
        port: u16,
        #[arg(long)]
        auto_accept: bool,
        #[arg(long)]
        auto_files: bool,
        #[arg(long)]
        once: bool,
    },
    /// List trusted and blocked devices.
    Trusted,
    /// Common capabilities with a connected host:port.
    Features {
        device: String,
    },
    /// Capabilities this core advertises.
    Capabilities,
    /// Events recorded by a short-lived node.
    Events,
    /// Pair and ping host:port.
    Ping {
        device: String,
    },
    /// Invoke a feature. Stubs exit with a real error.
    Call {
        feature: String,
    },
    /// Make a new release signing key. Keep the file offline; put the printed public key into nexus-update.
    ReleaseKeygen {
        #[arg(long)]
        out: PathBuf,
    },
    /// Write latest.json and latest.json.sig for the release files in a folder.
    ReleaseSign {
        dir: PathBuf,
        #[arg(long)]
        key: PathBuf,
        #[arg(long)]
        version: String,
        #[arg(long, default_value = "")]
        date: String,
        /// A plain-text file with the release notes.
        #[arg(long)]
        notes: Option<PathBuf>,
        #[arg(long)]
        min_version: Option<String>,
    },
    /// Check latest.json and its signature with the keys built into this build, and print the offer.
    ReleaseVerify {
        dir: PathBuf,
        #[arg(long, default_value = "0")]
        current: String,
    },
}

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(err) => {
            eprintln!("{err}");
            ExitCode::from(2)
        }
    }
}

fn run() -> Result<(), nexus_core::NexusError> {
    let cli = Cli::parse();
    let mut config = NodeConfig::new(&cli.data_dir, &cli.name);
    if let Some(save) = cli.save_dir {
        config.save_dir = save;
    }
    match cli.command {
        command @ (Command::ReleaseKeygen { .. } | Command::ReleaseSign { .. } | Command::ReleaseVerify { .. }) => {
            release(command).map_err(nexus_core::NexusError::InvalidArgument)
        }
        Command::Devices => {
            let node = NexusNode::open(config)?;
            let id = node.identity();
            println!("{}\t{}\t{}", id.device_id, id.device_name, id.public_key_fingerprint);
            Ok(())
        }
        Command::Discover { loopback } => {
            config.loopback_only = loopback;
            let node = NexusNode::open(config)?;
            if !loopback {
                node.start()?;
                std::thread::sleep(Duration::from_millis(400));
            }
            for peer in node.discover()? {
                println!("{}\t{}\t{}:{}", peer.device_id, peer.name, peer.host, peer.port);
            }
            Ok(())
        }
        Command::Capabilities => {
            let node = NexusNode::open(config)?;
            for name in node.capabilities() {
                println!("{name}");
            }
            Ok(())
        }
        Command::Events => {
            let node = NexusNode::open(config)?;
            for event in node.events() {
                println!("{event:?}");
            }
            Ok(())
        }
        Command::Trusted => {
            let node = NexusNode::open(config)?;
            for record in node.trusted() {
                println!("{}\t{}\t{:?}", record.device_id, record.public_key_fingerprint, record.state);
            }
            Ok(())
        }
        Command::Call { feature } => {
            let node = NexusNode::open(config)?;
            match node.feature_status(&feature) {
                Some(FeatureStatus::Implemented) => {
                    node.invoke_feature(&feature)?;
                    println!("implemented");
                    Ok(())
                }
                Some(_) => node.invoke_feature(&feature),
                None => Err(nexus_core::NexusError::InvalidArgument(format!("unknown feature {feature}"))),
            }
        }
        Command::Receive { port, auto_accept, auto_files, once } => {
            config.listen_port = port;
            config.auto_accept_pairing = auto_accept;
            config.auto_accept_files = auto_accept || auto_files;
            config.loopback_only = true;
            let node = NexusNode::open(config)?;
            let actual = node.start()?;
            println!("port {actual}");
            let _ = std::io::Write::flush(&mut std::io::stdout());
            if once {
                node.wait_for(Duration::from_secs(30), |event| {
                    matches!(event, NexusEvent::TransferCompleted { .. } | NexusEvent::TransferFailed { .. })
                })?;
            } else {
                node.wait_for(Duration::from_secs(3600), |_| false)?;
            }
            Ok(())
        }
        Command::Send { device, file } => {
            config.auto_accept_pairing = true;
            config.auto_accept_files = true;
            config.loopback_only = true;
            let node = NexusNode::open(config)?;
            let id = if let Ok(uuid) = uuid::Uuid::parse_str(&device) {
                node.start()?;
                node.connect_device(uuid)?
            } else {
                let (host, port) = split_host(&device)?;
                node.connect(&host, port)?
            };
            let common = node.features(id)?;
            println!("capabilities {}", common.join(","));
            let hash = node.send_file(id, &file)?;
            println!("sha256 {hash}");
            Ok(())
        }
        Command::Features { device } => {
            let (host, port) = split_host(&device)?;
            config.auto_accept_pairing = true;
            config.loopback_only = true;
            let node = NexusNode::open(config)?;
            let id = node.connect(&host, port)?;
            for name in node.features(id)? {
                println!("{name}");
            }
            Ok(())
        }
        Command::Ping { device } => {
            let (host, port) = split_host(&device)?;
            config.auto_accept_pairing = true;
            config.loopback_only = true;
            let node = NexusNode::open(config)?;
            let id = node.connect(&host, port)?;
            node.ping(id)?;
            println!("pong {id}");
            Ok(())
        }
    }
}

fn split_host(device: &str) -> Result<(String, u16), nexus_core::NexusError> {
    let (host, port) = device
        .rsplit_once(':')
        .ok_or_else(|| nexus_core::NexusError::InvalidArgument("expected host:port".into()))?;
    let port = port
        .parse()
        .map_err(|_| nexus_core::NexusError::InvalidArgument("bad port".into()))?;
    Ok((host.to_string(), port))
}

fn release(command: Command) -> Result<(), String> {
    use nexus_update::sign;
    match command {
        Command::ReleaseKeygen { out } => {
            if out.exists() {
                return Err(format!("{} already exists; a new key would orphan every installed Nexus", out.display()));
            }
            if let Some(parent) = out.parent() {
                std::fs::create_dir_all(parent).map_err(|e| e.to_string())?;
            }
            let (pkcs8, public) = sign::keygen()?;
            write_private(&out, &pkcs8)?;
            println!("{public}");
            Ok(())
        }
        Command::ReleaseSign { dir, key, version, date, notes, min_version } => {
            let pkcs8 = std::fs::read(&key).map_err(|e| format!("{}: {e}", key.display()))?;
            let public = sign::public_key(&pkcs8)?;
            if !nexus_update::RELEASE_KEYS.contains(&public.as_str()) {
                return Err("this key is not in RELEASE_KEYS of this build; installed apps would refuse the list".into());
            }
            let notes = match notes {
                Some(path) => std::fs::read_to_string(&path).map_err(|e| format!("{}: {e}", path.display()))?,
                None => String::new(),
            };
            let manifest = sign::manifest_for(&dir, &version, &date, notes.trim(), min_version.as_deref())?;
            let mut json = serde_json::to_vec_pretty(&manifest).map_err(|e| e.to_string())?;
            json.push(b'\n');
            let sig = sign::sign(&pkcs8, &json)?;
            std::fs::write(dir.join("latest.json"), &json).map_err(|e| e.to_string())?;
            std::fs::write(dir.join("latest.json.sig"), format!("{sig}\n")).map_err(|e| e.to_string())?;
            for file in &manifest.files {
                println!("{}\t{}\t{}", file.kind, file.size, file.name);
            }
            Ok(())
        }
        Command::ReleaseVerify { dir, current } => {
            let json = std::fs::read(dir.join("latest.json")).map_err(|e| e.to_string())?;
            let sig = std::fs::read(dir.join("latest.json.sig")).map_err(|e| e.to_string())?;
            let manifest = nexus_update::verify_manifest(&json, &sig).map_err(|e| e.to_string())?;
            for file in &manifest.files {
                nexus_update::verify_file(&json, &sig, &file.name, &dir.join(&file.name)).map_err(|e| format!("{}: {e}", file.name))?;
            }
            let offer = nexus_update::check(&json, &sig, &current, "macos-dmg").map_err(|e| e.to_string())?;
            println!("{}", serde_json::to_string_pretty(&offer).map_err(|e| e.to_string())?);
            Ok(())
        }
        _ => unreachable!(),
    }
}

#[cfg(unix)]
fn write_private(path: &std::path::Path, bytes: &[u8]) -> Result<(), String> {
    use std::io::Write;
    use std::os::unix::fs::OpenOptionsExt;
    let mut file = std::fs::OpenOptions::new().write(true).create_new(true).mode(0o600).open(path).map_err(|e| e.to_string())?;
    file.write_all(bytes).map_err(|e| e.to_string())
}

#[cfg(not(unix))]
fn write_private(path: &std::path::Path, bytes: &[u8]) -> Result<(), String> {
    std::fs::write(path, bytes).map_err(|e| e.to_string())
}
