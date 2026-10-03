# Nearby Drop protocol version 1 (NX01, retired)

The macOS app speaks NXS1 through Nexus Core. This file is the retired NX01 protocol, kept for the existing protocol tests. The app does not send NX01. nexus-windows still uses NX01.

This document is the contract between the macOS client and any other implementation, including Windows. It does not depend on Swift. Integers are big-endian. Strings are UTF-8. UUID strings are RFC 4122 and parsed case-insensitively; this implementation writes them in lowercase.

The protocol carries discovery metadata and file bytes directly between two devices. There is no account server and no cloud relay in version 1.

## Discovery

### Local network

DNS-SD service type: `_nearbydrop._tcp`

The SRV record carries the TCP port. TXT keys:

| Key | Value |
| --- | --- |
| `id` | Device UUID |
| `name` | Display name, at most 40 bytes |
| `ver` | `1` |
| `os` | `macos`, `windows`, `linux`, `ios`, or `android` |
| `caps` | Comma-separated capabilities. Version 1 sends `file-transfer` only |
| `pk` | Base64 of the 65-byte uncompressed P-256 public key (`0x04 \|\| X \|\| Y`) |
| `fp` | Lowercase hex SHA-256 of `pk`'s raw 65 bytes |
| `port` | Decimal TCP port, same as the SRV port |

Reserved capability names, not advertised as working in this version: `folder-transfer`, `clipboard`, `notifications`, `remote-control`.

### Bluetooth Low Energy

BLE announces presence only. File bytes never go over BLE.

- Service UUID: `6F3C2A91-8B14-4E7D-9A0C-5D1E8F2B4C70`
- Device info characteristic (read): `6F3C2A91-8B14-4E7D-9A0C-5D1E8F2B4C71`

Advertised service data, 19 bytes:

1. `version` u8 = 1
2. capability bits u16
3. `deviceId` 16 bytes

Capability bits: bit 0 file transfer, bit 1 folder transfer, bit 2 clipboard, bit 3 notifications, bit 4 remote control.

Device info characteristic:

1. `version` u8
2. platform u8 (`1` macOS, `2` Windows, `3` Linux, `4` iOS, `5` Android)
3. capability bits u16
4. `deviceId` 16 bytes
5. name length u8, then that many UTF-8 bytes (max 64)
6. key length u8, then the 65-byte public key

## Transport

File transfer uses TCP plus TLS 1.3 with mutual authentication. Each device presents a self-signed P-256 certificate whose public key is the same P-256 key as `pk`, and each side requires a peer certificate. Certificate validation against the system trust store is not required. After the handshake the peer certificate DER is hashed with SHA-256 and must equal `certificateFingerprint` inside the signed `HELLO`.

The TCP initiator is the file sender for that connection. The listener is the receiver. Either operating system may be either role.

## Framing

A TCP byte stream is not message-aligned. Read until a full frame is buffered.

| Offset | Size | Field |
| --- | --- | --- |
| 0 | 4 | Magic ASCII `NX01` |
| 4 | 1 | Version = 1 |
| 5 | 2 | Message type |
| 7 | 1 | Flags, write `0` |
| 8 | 4 | Payload length |
| 12 | N | Payload |

Control payloads are at most 64 KiB. `FILE_CHUNK` payload is at most 32 + 64 KiB. Reject any larger length before reading the body. Unknown types and any version other than 1 are errors.

| Type | Value | Payload |
| --- | --- | --- |
| `HELLO` | 1 | JSON |
| `PAIR_REQUEST` | 2 | JSON |
| `PAIR_RESPONSE` | 3 | JSON |
| `DEVICE_INFO` | 4 | JSON |
| `TRANSFER_REQUEST` | 5 | JSON |
| `TRANSFER_ACCEPT` | 6 | JSON |
| `TRANSFER_REJECT` | 7 | JSON |
| `FILE_METADATA` | 8 | JSON |
| `FILE_CHUNK` | 9 | binary |
| `TRANSFER_COMPLETE` | 10 | JSON |
| `ERROR` | 11 | JSON |
| `CANCEL` | 12 | JSON |

JSON objects use UTF-8. Field names are case-sensitive. Implementations must not assume a particular key order. Signatures are never computed over JSON.

## Identity

P-256 / ECDSA with SHA-256, via a standard library (CryptoKit, .NET `ECDsa`, and so on). The private key never leaves the device. On macOS it stays in the Keychain.

Signatures on the wire are the raw 64-byte `R \|\| S` form, base64. Public keys on the wire are the 65-byte uncompressed point, base64.

Trust is the pair `(deviceId, SHA-256(publicKey))`. A changed display name does not grant trust. A changed key is a different device and needs a new confirmation. A rejected peer is stored as blocked for that same pair.

### HELLO signature input

```
"NX-HELLO" ASCII (8)
deviceId (16)
name length u16
name UTF-8 (1...64 bytes)
platform u8
protocolVersion u8 = 1
capabilityBits u16
publicKey (65)
nonce (16)
certificateFingerprint (32)
```

`HELLO` JSON:

```json
{
  "capabilities": ["file-transfer"],
  "certificateFingerprint": "<64 lowercase hex chars>",
  "deviceId": "<uuid>",
  "deviceName": "<1-64 byte utf-8>",
  "nonce": "<base64 of 16 bytes>",
  "platform": "windows",
  "protocolVersion": 1,
  "publicKey": "<base64>",
  "signature": "<base64 of 64 bytes>"
}
```

### PAIR_REQUEST signature input

```
"NX-PAIR-REQ" ASCII (11)
deviceId (16)
nonce (16)
```

JSON: `deviceId`, `nonce`, `signature`. `deviceId` must match `HELLO`.

### PAIR_RESPONSE signature input

```
"NX-PAIR-RES" ASCII (11)
deviceId (16)          responder
accepted u8            1 or 0
nonce (16)             echo of the request nonce
```

JSON: `deviceId`, `accepted`, `nonce`, `signature`.

## Session

1. TLS 1.3.
2. Both sides send `HELLO`, then read one `HELLO`.
3. Initiator sends `PAIR_REQUEST`.
4. Listener checks the signature and the trust record.
   - trusted key: `PAIR_RESPONSE` accepted
   - blocked key: `PAIR_RESPONSE` rejected, then close
   - unknown key: ask the user, then accepted or rejected
5. Only after an accepted pair may file messages be sent.

Timeouts used by this client: 10 s for the handshake, 120 s for pairing and for accept/decline, 30 s of silence during chunks, 60 s for the final hash result.

## File transfer

`TRANSFER_REQUEST`:

```json
{"fileCount": 1, "totalBytes": 13000, "transferId": "<uuid>"}
```

Then `fileCount` times `FILE_METADATA`, indexes starting at 0:

```json
{
  "fileIndex": 0,
  "filename": "photo.jpg",
  "kind": "file",
  "mimeType": "image/jpeg",
  "sha256": "<64 lowercase hex chars>",
  "size": 13000,
  "transferId": "<uuid>"
}
```

`kind` must be `file`. `folder` is reserved and rejected. `filename` is a single path component. Reject empty names, `.`, `..`, any `/`, `\`, `:`, NUL or other control character, and Windows reserved stems (`CON`, `PRN`, `AUX`, `NUL`, `COM1`–`COM9`, `LPT1`–`LPT9`) with or without an extension. The receiver joins only the sanitized name onto a directory it chose and checks that the result stays inside that directory.

The receiver answers `TRANSFER_ACCEPT` or `TRANSFER_REJECT`:

```json
{"transferId": "<uuid>"}
```

Chunks are sequential and contiguous per file, and files are sent in index order. `FILE_CHUNK` payload:

| Offset | Size | Field |
| --- | --- | --- |
| 0 | 16 | transferId |
| 16 | 4 | fileIndex |
| 20 | 8 | offset |
| 28 | 4 | data length |
| 32 | N | file bytes |

`data length` equals `N` and is at most 64 KiB. `offset` equals the number of bytes already received for that file. The sum of chunk bytes must equal `size`. Do not buffer the whole file; hash with SHA-256 while streaming to a temporary file.

When the sender has written every byte it sends `TRANSFER_COMPLETE`. The receiver checks size and hash, moves the temporary file into place, and replies `TRANSFER_COMPLETE`. On mismatch it sends `ERROR` and deletes the temporary file.

```json
{"transferId": "<uuid>"}
```

`CANCEL`:

```json
{"reason": "user", "transferId": "<uuid>"}
```

`ERROR`:

```json
{"code": "hash_mismatch", "message": "File hash did not match", "transferId": "<uuid>"}
```

Stable `code` values: `transfer_cancelled`, `hash_mismatch`, `size_mismatch`, `invalid_name`, `rejected`, `timeout`, `protocol`, `busy`, `unsupported`, `identity`, `blocked`.

Limits: at most 64 files per transfer, and at most 100 GiB for one file or one transfer. One active transfer per remote device.

## What version 1 does not do

Clipboard sync, notifications, remote control, folders, internet relay, accounts, and a server database are out of scope. The capability bits and `TransportKind.internet` exist so a later version can add them without rewriting the frame format.
