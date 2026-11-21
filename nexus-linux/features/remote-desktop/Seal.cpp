#include "Seal.hpp"

#include <openssl/evp.h>
#include <openssl/rand.h>

namespace nexus {

Bytes sealBytes(const DesktopKey& key, const Bytes& extra, const Bytes& plain) {
    Bytes out(12 + plain.size() + 16);
    RAND_bytes(out.data(), 12);
    EVP_CIPHER_CTX* context = EVP_CIPHER_CTX_new();
    int length = 0;
    EVP_EncryptInit_ex(context, EVP_aes_256_gcm(), nullptr, nullptr, nullptr);
    EVP_CIPHER_CTX_ctrl(context, EVP_CTRL_GCM_SET_IVLEN, 12, nullptr);
    EVP_EncryptInit_ex(context, nullptr, nullptr, key.data(), out.data());
    if (!extra.empty()) {
        EVP_EncryptUpdate(context, nullptr, &length, extra.data(), static_cast<int>(extra.size()));
    }
    if (!plain.empty()) {
        EVP_EncryptUpdate(context, out.data() + 12, &length, plain.data(), static_cast<int>(plain.size()));
    }
    EVP_EncryptFinal_ex(context, out.data() + 12 + plain.size(), &length);
    EVP_CIPHER_CTX_ctrl(context, EVP_CTRL_GCM_GET_TAG, 16, out.data() + 12 + plain.size());
    EVP_CIPHER_CTX_free(context);
    return out;
}

std::optional<Bytes> openBytes(const DesktopKey& key, const Bytes& extra, const Bytes& sealed) {
    if (sealed.size() < 28) {
        return std::nullopt;
    }
    const std::size_t cipherSize = sealed.size() - 28;
    Bytes plain(cipherSize);
    EVP_CIPHER_CTX* context = EVP_CIPHER_CTX_new();
    int length = 0;
    EVP_DecryptInit_ex(context, EVP_aes_256_gcm(), nullptr, nullptr, nullptr);
    EVP_CIPHER_CTX_ctrl(context, EVP_CTRL_GCM_SET_IVLEN, 12, nullptr);
    EVP_DecryptInit_ex(context, nullptr, nullptr, key.data(), sealed.data());
    if (!extra.empty()) {
        EVP_DecryptUpdate(context, nullptr, &length, extra.data(), static_cast<int>(extra.size()));
    }
    if (cipherSize > 0) {
        EVP_DecryptUpdate(context, plain.data(), &length, sealed.data() + 12, static_cast<int>(cipherSize));
    }
    EVP_CIPHER_CTX_ctrl(context, EVP_CTRL_GCM_SET_TAG, 16, const_cast<std::uint8_t*>(sealed.data() + 12 + cipherSize));
    const int ok = EVP_DecryptFinal_ex(context, plain.data() + cipherSize, &length);
    EVP_CIPHER_CTX_free(context);
    if (ok <= 0) {
        return std::nullopt;
    }
    return plain;
}

bool clearKind(DesktopKind kind) {
    return kind == DesktopKind::Hello || kind == DesktopKind::Challenge || kind == DesktopKind::Reject || kind == DesktopKind::Probe || kind == DesktopKind::Present;
}

Bytes handshakeContext(const Bytes& viewerNonce, const Bytes& hostNonce) {
    Bytes context{'N', 'X', 'R', 'D'};
    context.insert(context.end(), viewerNonce.begin(), viewerNonce.end());
    context.insert(context.end(), hostNonce.begin(), hostNonce.end());
    return context;
}

Bytes handshakeNonce() {
    Bytes nonce(DesktopPacket::kNonceSize);
    RAND_bytes(nonce.data(), static_cast<int>(nonce.size()));
    return nonce;
}

Bytes helloPayload(const std::string& rotatingId, const Bytes& nonce) {
    Bytes payload(rotatingId.begin(), rotatingId.end());
    payload.insert(payload.end(), nonce.begin(), nonce.end());
    return payload;
}

std::optional<std::pair<std::string, Bytes>> readHello(const Bytes& payload) {
    if (payload.size() != 36 + static_cast<std::size_t>(DesktopPacket::kNonceSize)) {
        return std::nullopt;
    }
    std::string id(payload.begin(), payload.begin() + 36);
    for (char& c : id) {
        const bool hex = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
        if (!hex && c != '-') {
            return std::nullopt;
        }
        if (c >= 'A' && c <= 'F') {
            c = static_cast<char>(c - 'A' + 'a');
        }
    }
    return std::make_pair(id, Bytes(payload.begin() + 36, payload.end()));
}

DesktopPacket protect(DesktopPacket packet, const std::optional<DesktopKey>& key) {
    if (!key || clearKind(packet.kind)) {
        return packet;
    }
    packet.payload = sealBytes(*key, packet.header(), packet.payload);
    return packet;
}

std::optional<DesktopPacket> reveal(DesktopPacket packet, const std::optional<DesktopKey>& key) {
    if (clearKind(packet.kind)) {
        return packet;
    }
    if (!key) {
        return std::nullopt;
    }
    auto plain = openBytes(*key, packet.header(), packet.payload);
    if (!plain) {
        return std::nullopt;
    }
    packet.payload = std::move(*plain);
    return packet;
}

}
