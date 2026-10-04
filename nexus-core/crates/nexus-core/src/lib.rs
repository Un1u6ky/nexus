//! Nexus node: identity, trust, session, and the feature surface.
//! Platform UIs are not linked here. Keychain and DPAPI are future adapters.

mod capability;
mod error;
mod events;
mod features;
mod identity;
mod node;
mod permissions;
mod relay;
mod session;
mod trust;

pub use capability::{capability_bits, capability_names, intersection, parse_capability, Capability};
pub use error::NexusError;
pub use events::NexusEvent;
pub use features::{feature_catalog, Feature, FeatureStatus};
pub use identity::{Identity, IdentityStore, Platform};
pub use node::{NodeConfig, NexusNode, PeerInfo};
pub use permissions::{gate, PermissionRequirement};
pub use trust::{TrustDecision, TrustState, TrustStore};
