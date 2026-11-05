use serde::{Deserialize, Serialize};

/// What a device claims it can actually do. This core advertises only [`Capability::FileTransfer`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum Capability {
    FileTransfer,
    Clipboard,
    Handoff,
    Camera,
    Microphone,
    Display,
    RemoteInput,
    Notifications,
    Calls,
    Messages,
    // Bit 10 belonged to hotspot sharing. Later bits stay put so a signed capability set does not move.
    MediaStreaming = 11,
    DeviceControl,
    WebContinuation,
    ScreenMirroring,
    DeviceContext,
    Authentication,
    SecureApproval,
    Presence,
    RemoteAudio,
    Battery,
    /// Takes a Find device command over the LAN session too, not only over Bluetooth.
    FindDevice,
}

impl Capability {
    pub fn bit(self) -> u64 {
        1u64 << (self as u8)
    }

    pub fn wire_name(self) -> &'static str {
        match self {
            Self::FileTransfer => "file-transfer",
            Self::Clipboard => "clipboard",
            Self::Handoff => "handoff",
            Self::Camera => "camera",
            Self::Microphone => "microphone",
            Self::Display => "display",
            Self::RemoteInput => "remote-input",
            Self::Notifications => "notifications",
            Self::Calls => "calls",
            Self::Messages => "messages",
            Self::MediaStreaming => "media-streaming",
            Self::DeviceControl => "device-control",
            Self::WebContinuation => "web-continuation",
            Self::ScreenMirroring => "screen-mirroring",
            Self::DeviceContext => "device-context",
            Self::Authentication => "authentication",
            Self::SecureApproval => "secure-approval",
            Self::Presence => "presence",
            Self::RemoteAudio => "remote-audio",
            Self::Battery => "battery",
            Self::FindDevice => "find-device",
        }
    }
}

pub fn parse_capability(name: &str) -> Option<Capability> {
    Some(match name {
        "file-transfer" => Capability::FileTransfer,
        "clipboard" => Capability::Clipboard,
        "handoff" => Capability::Handoff,
        "camera" => Capability::Camera,
        "microphone" => Capability::Microphone,
        "display" => Capability::Display,
        "remote-input" => Capability::RemoteInput,
        "notifications" => Capability::Notifications,
        "calls" => Capability::Calls,
        "messages" => Capability::Messages,
        "media-streaming" => Capability::MediaStreaming,
        "device-control" => Capability::DeviceControl,
        "web-continuation" => Capability::WebContinuation,
        "screen-mirroring" => Capability::ScreenMirroring,
        "device-context" => Capability::DeviceContext,
        "authentication" => Capability::Authentication,
        "secure-approval" => Capability::SecureApproval,
        "presence" => Capability::Presence,
        "remote-audio" => Capability::RemoteAudio,
        "battery" => Capability::Battery,
        "find-device" => Capability::FindDevice,
        _ => return None,
    })
}

pub fn capability_bits(items: &[Capability]) -> u64 {
    items.iter().fold(0, |acc, item| acc | item.bit())
}

pub fn capability_names(items: &[Capability]) -> Vec<String> {
    items.iter().map(|item| item.wire_name().to_string()).collect()
}

pub fn bits_of_names(names: &[String]) -> u64 {
    names.iter().filter_map(|name| parse_capability(name)).fold(0, |acc, item| acc | item.bit())
}

pub fn intersection(local: &[String], remote: &[String]) -> Vec<String> {
    local.iter().filter(|name| remote.iter().any(|other| other == *name)).cloned().collect()
}

/// The Rust core can transfer files. Every other capability stays unadvertised until a platform implements it.
pub fn advertised() -> Vec<Capability> {
    vec![Capability::FileTransfer]
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn intersection_is_the_common_set() {
        let local = vec!["file-transfer".into(), "clipboard".into()];
        let remote = vec!["file-transfer".into(), "camera".into()];
        assert_eq!(intersection(&local, &remote), vec!["file-transfer".to_string()]);
    }

    #[test]
    fn core_advertises_only_file_transfer() {
        assert_eq!(advertised(), vec![Capability::FileTransfer]);
        assert_eq!(capability_bits(&advertised()), Capability::FileTransfer.bit());
    }
}
