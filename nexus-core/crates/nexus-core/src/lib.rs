//! Nexus node: identity, trust, session, and the feature surface.
//! Platform UIs are not linked here. The device private key is sealed with DPAPI on Windows and the login keychain on Mac.

mod capability;
mod error;
mod events;
mod features;
mod identity;
mod node;
mod permissions;
mod secret;
mod session;
mod trust;

pub use capability::{capability_bits, capability_names, intersection, parse_capability, Capability};
pub use error::NexusError;
pub use events::NexusEvent;
pub use features::{feature_catalog, Feature, FeatureStatus};
pub use identity::{Identity, IdentityStore, Platform};
pub use node::{NodeConfig, NexusNode, PeerInfo, SightSource};
pub use nexus_protocol::FIND_PACKET_LEN;
pub use session::{note_media_worker, take_media_pace, MediaNotice, MediaPace};
pub use permissions::{gate, PermissionRequirement};
pub use secret::set_keychain_group;
pub use trust::{TrustDecision, TrustState, TrustStore};
