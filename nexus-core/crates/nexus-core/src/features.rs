use crate::capability::Capability;
use crate::error::NexusError;
use crate::permissions::PermissionRequirement;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FeatureStatus {
    Implemented,
    Prototype,
    Stub,
    Unsupported,
    PlatformSpecific,
    Future,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FeatureState {
    Idle,
    Requested,
    Active,
    Completed,
    Failed,
}

pub trait Feature {
    fn name(&self) -> &'static str;
    fn capability(&self) -> Capability;
    fn permission(&self) -> PermissionRequirement;
    fn status(&self) -> FeatureStatus;
    fn state(&self) -> FeatureState;
    fn start(&mut self) -> Result<(), NexusError>;
}

macro_rules! stub {
    ($ty:ident, $name:expr, $cap:ident, $perm:expr, $status:ident, $err:ident) => {
        pub struct $ty {
            state: FeatureState,
        }

        impl $ty {
            pub fn new() -> Self {
                Self { state: FeatureState::Idle }
            }
        }

        impl Default for $ty {
            fn default() -> Self {
                Self::new()
            }
        }

        impl Feature for $ty {
            fn name(&self) -> &'static str {
                $name
            }
            fn capability(&self) -> Capability {
                Capability::$cap
            }
            fn permission(&self) -> PermissionRequirement {
                PermissionRequirement {
                    feature: $name.into(),
                    permission: $perm.into(),
                }
            }
            fn status(&self) -> FeatureStatus {
                FeatureStatus::$status
            }
            fn state(&self) -> FeatureState {
                self.state
            }
            fn start(&mut self) -> Result<(), NexusError> {
                self.state = FeatureState::Failed;
                Err(NexusError::$err)
            }
        }
    };
}

stub!(ActivityHandoff, "activity-handoff", Handoff, "user-activity", PlatformSpecific, Unsupported);
stub!(RemoteCamera, "remote-camera", Camera, "camera", PlatformSpecific, Unsupported);
stub!(RemoteAudio, "remote-audio", RemoteAudio, "microphone", PlatformSpecific, Unsupported);
stub!(RemoteInput, "remote-input", RemoteInput, "input-monitoring", PlatformSpecific, Unsupported);
stub!(VirtualDisplay, "virtual-display", Display, "screen-capture", PlatformSpecific, Unsupported);
stub!(ScreenMirror, "screen-mirror", ScreenMirroring, "screen-capture", PlatformSpecific, Unsupported);
// These features run in the apps. The core carries their FEATURE_MESSAGE frames and the sound stream,
// checks the schema and the trust, and owns nothing platform-side, so calling them here is Unsupported.
stub!(MediaStreaming, "media-streaming", MediaStreaming, "media-playback", PlatformSpecific, Unsupported);
stub!(NotificationMirror, "notifications", Notifications, "notifications", PlatformSpecific, Unsupported);
stub!(Calls, "calls", Calls, "user-action", PlatformSpecific, Unsupported);
stub!(Messages, "messages", Messages, "user-action", PlatformSpecific, Unsupported);
stub!(DeviceControl, "device-control", DeviceControl, "accessibility", PlatformSpecific, Unsupported);
stub!(Presence, "presence", Presence, "local-network", PlatformSpecific, Unsupported);
stub!(PhotoLibrary, "photo-library", Photos, "photos", PlatformSpecific, Unsupported);
stub!(Contacts, "contacts", Contacts, "contacts", PlatformSpecific, Unsupported);
stub!(CalendarFeature, "calendar", Calendar, "calendar", PlatformSpecific, Unsupported);
stub!(MediaControl, "media-control", MediaControl, "accessibility", PlatformSpecific, Unsupported);
stub!(QuietModeFeature, "quiet-mode", QuietMode, "notification-policy", PlatformSpecific, Unsupported);

pub struct DeviceContextFeature;

impl Feature for DeviceContextFeature {
    fn name(&self) -> &'static str {
        "device-context"
    }
    fn capability(&self) -> Capability {
        Capability::DeviceContext
    }
    fn permission(&self) -> PermissionRequirement {
        PermissionRequirement {
            feature: "device-context".into(),
            permission: "device-info".into(),
        }
    }
    fn status(&self) -> FeatureStatus {
        FeatureStatus::Implemented
    }
    fn state(&self) -> FeatureState {
        FeatureState::Idle
    }
    fn start(&mut self) -> Result<(), NexusError> {
        Ok(())
    }
}

pub struct SecureApprovalFeature;

impl Feature for SecureApprovalFeature {
    fn name(&self) -> &'static str {
        "secure-approval"
    }
    fn capability(&self) -> Capability {
        Capability::SecureApproval
    }
    fn permission(&self) -> PermissionRequirement {
        PermissionRequirement {
            feature: "secure-approval".into(),
            permission: "local-authentication".into(),
        }
    }
    fn status(&self) -> FeatureStatus {
        FeatureStatus::Implemented
    }
    fn state(&self) -> FeatureState {
        FeatureState::Idle
    }
    fn start(&mut self) -> Result<(), NexusError> {
        Ok(())
    }
}

pub struct BatteryFeature;

impl Feature for BatteryFeature {
    fn name(&self) -> &'static str {
        "battery"
    }
    fn capability(&self) -> Capability {
        Capability::Battery
    }
    fn permission(&self) -> PermissionRequirement {
        PermissionRequirement {
            feature: "battery".into(),
            permission: "device-info".into(),
        }
    }
    fn status(&self) -> FeatureStatus {
        FeatureStatus::Implemented
    }
    fn state(&self) -> FeatureState {
        FeatureState::Idle
    }
    fn start(&mut self) -> Result<(), NexusError> {
        Ok(())
    }
}

pub struct ClipboardSyncFeature;

impl Feature for ClipboardSyncFeature {
    fn name(&self) -> &'static str {
        "clipboard-sync"
    }
    fn capability(&self) -> Capability {
        Capability::Clipboard
    }
    fn permission(&self) -> PermissionRequirement {
        PermissionRequirement {
            feature: "clipboard-sync".into(),
            permission: "clipboard.read".into(),
        }
    }
    fn status(&self) -> FeatureStatus {
        FeatureStatus::Implemented
    }
    fn state(&self) -> FeatureState {
        FeatureState::Idle
    }
    fn start(&mut self) -> Result<(), NexusError> {
        Ok(())
    }
}

pub struct FileTransferFeature;

impl Feature for FileTransferFeature {
    fn name(&self) -> &'static str {
        "file-transfer"
    }
    fn capability(&self) -> Capability {
        Capability::FileTransfer
    }
    fn permission(&self) -> PermissionRequirement {
        PermissionRequirement {
            feature: "file-transfer".into(),
            permission: "filesystem.read".into(),
        }
    }
    fn status(&self) -> FeatureStatus {
        FeatureStatus::Implemented
    }
    fn state(&self) -> FeatureState {
        FeatureState::Idle
    }
    fn start(&mut self) -> Result<(), NexusError> {
        Ok(())
    }
}

pub fn feature_catalog() -> Vec<(&'static str, FeatureStatus, &'static str)> {
    vec![
        ("file-transfer", FeatureStatus::Implemented, "filesystem.read"),
        ("clipboard-sync", FeatureStatus::Implemented, "clipboard.read"),
        ("activity-handoff", FeatureStatus::PlatformSpecific, "user-activity"),
        ("remote-camera", FeatureStatus::PlatformSpecific, "camera"),
        ("remote-audio", FeatureStatus::PlatformSpecific, "microphone"),
        ("remote-input", FeatureStatus::PlatformSpecific, "input-monitoring"),
        ("virtual-display", FeatureStatus::PlatformSpecific, "screen-capture"),
        ("screen-mirror", FeatureStatus::PlatformSpecific, "screen-capture"),
        ("media-streaming", FeatureStatus::PlatformSpecific, "media-playback"),
        ("notifications", FeatureStatus::PlatformSpecific, "notifications"),
        ("calls", FeatureStatus::PlatformSpecific, "user-action"),
        ("messages", FeatureStatus::PlatformSpecific, "user-action"),
        ("device-context", FeatureStatus::Implemented, "device-info"),
        ("battery", FeatureStatus::Implemented, "device-info"),
        ("secure-approval", FeatureStatus::Implemented, "local-authentication"),
        ("device-control", FeatureStatus::PlatformSpecific, "accessibility"),
        ("presence", FeatureStatus::PlatformSpecific, "local-network"),
        ("photo-library", FeatureStatus::PlatformSpecific, "photos"),
        ("contacts", FeatureStatus::PlatformSpecific, "contacts"),
        ("calendar", FeatureStatus::PlatformSpecific, "calendar"),
        ("media-control", FeatureStatus::PlatformSpecific, "accessibility"),
        ("quiet-mode", FeatureStatus::PlatformSpecific, "notification-policy"),
    ]
}

pub fn invoke_stub(name: &str) -> Result<(), NexusError> {
    let mut feature: Box<dyn Feature> = match name {
        "activity-handoff" => Box::new(ActivityHandoff::new()),
        "remote-camera" => Box::new(RemoteCamera::new()),
        "remote-audio" => Box::new(RemoteAudio::new()),
        "remote-input" => Box::new(RemoteInput::new()),
        "virtual-display" => Box::new(VirtualDisplay::new()),
        "screen-mirror" => Box::new(ScreenMirror::new()),
        "media-streaming" => Box::new(MediaStreaming::new()),
        "notifications" => Box::new(NotificationMirror::new()),
        "calls" => Box::new(Calls::new()),
        "messages" => Box::new(Messages::new()),
        "secure-approval" => {
            let mut feature = SecureApprovalFeature;
            return feature.start();
        }
        "device-control" => Box::new(DeviceControl::new()),
        "presence" => Box::new(Presence::new()),
        "photo-library" => Box::new(PhotoLibrary::new()),
        "contacts" => Box::new(Contacts::new()),
        "calendar" => Box::new(CalendarFeature::new()),
        "media-control" => Box::new(MediaControl::new()),
        "quiet-mode" => Box::new(QuietModeFeature::new()),
        "device-context" => {
            let mut feature = DeviceContextFeature;
            return feature.start();
        }
        "battery" => {
            let mut feature = BatteryFeature;
            return feature.start();
        }
        "file-transfer" => {
            let mut feature = FileTransferFeature;
            return feature.start();
        }
        "clipboard-sync" => {
            let mut feature = ClipboardSyncFeature;
            return feature.start();
        }
        _ => return Err(NexusError::InvalidArgument(format!("unknown feature {name}"))),
    };
    feature.start()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stubs_do_not_report_success() {
        for (name, status, _) in feature_catalog() {
            if status == FeatureStatus::Implemented {
                continue;
            }
            let err = invoke_stub(name).unwrap_err();
            assert!(matches!(err, NexusError::NotImplemented | NexusError::Unsupported), "{name}");
        }
    }

    #[test]
    fn stub_state_machine_fails_closed() {
        let mut handoff = ActivityHandoff::new();
        assert_eq!(handoff.state(), FeatureState::Idle);
        assert!(handoff.start().is_err());
        assert_eq!(handoff.state(), FeatureState::Failed);
    }

    #[test]
    fn platform_features_are_owned_outside_the_core() {
        for name in ["remote-camera", "remote-audio", "remote-input", "screen-mirror"] {
            let (_, status, _) = feature_catalog().into_iter().find(|(item, _, _)| *item == name).unwrap();
            assert_eq!(status, FeatureStatus::PlatformSpecific, "{name}");
            assert!(matches!(invoke_stub(name), Err(NexusError::Unsupported)), "{name}");
        }
    }
}
