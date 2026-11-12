#pragma once

namespace nexus {

// Registers the Secret Service (GNOME Keyring, KWallet) as the store for the device key.
// The key is kept there under the login keyring; identity.json keeps only a marker.
// Call once before nexus_core_create. Without a Secret Service the core keeps the key in identity.json (0600).
void installKeyStore();

}
