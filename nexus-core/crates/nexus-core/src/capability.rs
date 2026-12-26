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
    // Bits from here on are newer than every released core. They are not signed into HELLO, see `signed_bits_of_names`.
    Photos,
    Contacts,
    Calendar,
    MediaControl,
    /// Do not disturb, kept the same on a computer and a phone.
    QuietMode,
    /// The device can receive phone-side features, even when its platform is iOS.
    PhoneClient,
    /// The platform implements call state, controls, and call history.
    CallsRemote,
    /// The platform implements SMS threads, sending, and delivery reports.
    MessagesSync,
}

impl Capability {
    pub const fn bit(self) -> u64 {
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
            Self::Photos => "photos",
            Self::Contacts => "contacts",
            Self::Calendar => "calendar",
            Self::MediaControl => "media-control",
            Self::QuietMode => "quiet-mode",
            Self::PhoneClient => "phone-client",
            Self::CallsRemote => "calls-remote",
            Self::MessagesSync => "messages-sync",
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
        "photos" => Capability::Photos,
        "contacts" => Capability::Contacts,
        "calendar" => Capability::Calendar,
        "media-control" => Capability::MediaControl,
        "quiet-mode" => Capability::QuietMode,
        "phone-client" => Capability::PhoneClient,
        "calls-remote" => Capability::CallsRemote,
        "messages-sync" => Capability::MessagesSync,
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

/// The bits a released core knows: everything up to and including `FindDevice`.
pub const SIGNED_MASK: u64 = (Capability::FindDevice.bit() << 1) - 1;

/// The capability bits signed into HELLO. An older core drops names it does not know before it checks
/// the signature, so a newer name must not be in the signed bits or the older core rejects the HELLO.
/// The list itself still carries every name, inside the mutually authenticated TLS session.
pub fn signed_bits_of_names(names: &[String]) -> u64 {
    bits_of_names(names) & SIGNED_MASK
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
    fn newer_names_stay_out_of_the_signature() {
        let old: Vec<String> = ["file-transfer", "clipboard", "find-device"].iter().map(|s| s.to_string()).collect();
        let mut new = old.clone();
        new.extend(["photos", "contacts", "calendar", "media-control", "quiet-mode", "phone-client", "calls-remote", "messages-sync"].iter().map(|s| s.to_string()));
        assert_eq!(signed_bits_of_names(&new), signed_bits_of_names(&old));
        assert_eq!(signed_bits_of_names(&old), bits_of_names(&old));
        for cap in [Capability::Photos, Capability::Contacts, Capability::Calendar, Capability::MediaControl, Capability::QuietMode, Capability::PhoneClient, Capability::CallsRemote, Capability::MessagesSync] {
            assert_eq!(parse_capability(cap.wire_name()), Some(cap));
            assert_eq!(cap.bit() & SIGNED_MASK, 0);
        }
    }

    #[test]
    fn core_advertises_only_file_transfer() {
        assert_eq!(advertised(), vec![Capability::FileTransfer]);
        assert_eq!(capability_bits(&advertised()), Capability::FileTransfer.bit());
    }
}
