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
    /// host:port of a `nexus relay`. Used when the peer has no LAN address.
    #[arg(long, global = true)]
    relay: Option<String>,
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
    /// Splice two peers. The bytes after the handshake are TLS, unread by the relay.
    Relay {
        #[arg(long, default_value_t = 7878)]
        port: u16,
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
    config.relay = cli.relay.clone().or_else(|| std::env::var("NEXUS_RELAY").ok());
    match cli.command {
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
        Command::Relay { port } => {
            let addr = format!("0.0.0.0:{port}")
                .parse()
                .map_err(|_| nexus_core::NexusError::InvalidArgument("bad relay port".into()))?;
            println!("relay {addr}");
            let _ = std::io::Write::flush(&mut std::io::stdout());
            NexusNode::serve_relay(addr)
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
