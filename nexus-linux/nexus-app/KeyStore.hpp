#pragma once

namespace nexus {

// Registers the Secret Service (GNOME Keyring, KWallet) as the store for the device key.
// The key is kept there under the login keyring; identity.json keeps only a marker.
// Call once before nexus_core_create. Without a Secret Service the core keeps the key in identity.json (0600).
void installKeyStore();

// True when identity.json in dataDir keeps the device key in the Secret Service and its default
// collection is locked, as after an automatic sign-in. The core cannot open until it is unlocked.
bool keyringLocked(const char* dataDir);

// Asks the Secret Service to unlock its default collection. The system shows its own password prompt.
// Blocks until the person answers it, so call it off the window thread. True when the collection is open.
bool unlockKeyring();

// Settings › Uninstall Nexus: removes the device key of the identity in dataDir from the Secret Service, or every
// Nexus device key when dataDir has no identity. True when it is gone.
bool forgetKeys(const char* dataDir);

}
