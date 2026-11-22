//! Nexus node: identity, trust, session, and the feature surface.
//! Platform UIs are not linked here. The device private key is sealed with DPAPI on Windows, the keychain on Mac and iPhone, and the key store the app registers on Android (Keystore) and Linux (Secret Service).
// Wire bodies and C calls carry many plain fields, and each platform branch under `cfg` ends in its own `return`.
#![allow(clippy::too_many_arguments, clippy::type_complexity, clippy::needless_return)]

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
pub use session::MediaNotice;
#[cfg(feature = "fuzz")]
pub use session::ClipboardReassembly;
pub use permissions::{gate, PermissionRequirement};
pub use secret::{set_key_store, set_keychain_group, KeyStore};
#[doc(hidden)]
pub use secret::discard as discard_device_key;
pub use trust::{TrustDecision, TrustState, TrustStore};
