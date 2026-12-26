#include "QuietBluetooth.hpp"

#include <openssl/evp.h>
#include <algorithm>
#include <memory>

namespace nexus {

bool isQuietPacket(const std::vector<std::uint8_t>& packet) {
    return packet.size() == 155 && std::equal(packet.begin(), packet.begin() + 4, "NXQ1");
}

std::optional<QuietState> openQuiet(const std::vector<std::uint8_t>& packet, std::uint64_t now, const QuietKey& key) {
    if (!isQuietPacket(packet)) return std::nullopt;
    std::array<std::uint8_t, 107> body{};
    std::array<std::uint8_t, 16> tag{};
    std::copy_n(packet.begin() + 139, tag.size(), tag.begin());
    std::unique_ptr<EVP_CIPHER_CTX, decltype(&EVP_CIPHER_CTX_free)> ctx(EVP_CIPHER_CTX_new(), EVP_CIPHER_CTX_free);
    int size = 0;
    if (!ctx || EVP_DecryptInit_ex(ctx.get(), EVP_aes_256_gcm(), nullptr, key.data(), packet.data() + 20) != 1
        || EVP_DecryptUpdate(ctx.get(), nullptr, &size, packet.data(), 20) != 1
        || EVP_DecryptUpdate(ctx.get(), body.data(), &size, packet.data() + 32, 107) != 1 || size != 107
        || EVP_CIPHER_CTX_ctrl(ctx.get(), EVP_CTRL_GCM_SET_TAG, 16, tag.data()) != 1
        || EVP_DecryptFinal_ex(ctx.get(), body.data(), &size) != 1 || size != 0) return std::nullopt;
    std::uint64_t sent = 0, since = 0;
    for (unsigned i = 0; i < 8; ++i) {
        sent = (sent << 8) | body[i];
        since = (since << 8) | body[9 + i];
    }
    if (std::max(sent, now) - std::min(sent, now) > 60 || body[8] > 1) return std::nullopt;
    return QuietState{body[8] == 1, since};
}

std::vector<std::uint8_t> sealQuiet(const std::array<std::uint8_t, 16>& presence, QuietState state,
                                    std::uint64_t sent, const QuietKey& key, const QuietNonce& nonce) {
    std::vector<std::uint8_t> packet(155);
    std::copy_n("NXQ1", 4, packet.begin());
    std::copy(presence.begin(), presence.end(), packet.begin() + 4);
    std::copy(nonce.begin(), nonce.end(), packet.begin() + 20);
    std::array<std::uint8_t, 107> body{};
    for (unsigned i = 0; i < 8; ++i) {
        body[7 - i] = static_cast<std::uint8_t>(sent >> (i * 8));
        body[16 - i] = static_cast<std::uint8_t>(state.since >> (i * 8));
    }
    body[8] = state.on ? 1 : 0;
    std::unique_ptr<EVP_CIPHER_CTX, decltype(&EVP_CIPHER_CTX_free)> ctx(EVP_CIPHER_CTX_new(), EVP_CIPHER_CTX_free);
    int size = 0;
    if (!ctx || EVP_EncryptInit_ex(ctx.get(), EVP_aes_256_gcm(), nullptr, key.data(), nonce.data()) != 1
        || EVP_EncryptUpdate(ctx.get(), nullptr, &size, packet.data(), 20) != 1
        || EVP_EncryptUpdate(ctx.get(), packet.data() + 32, &size, body.data(), 107) != 1 || size != 107
        || EVP_EncryptFinal_ex(ctx.get(), packet.data() + 139, &size) != 1 || size != 0
        || EVP_CIPHER_CTX_ctrl(ctx.get(), EVP_CTRL_GCM_GET_TAG, 16, packet.data() + 139) != 1) {
        return {};
    }
    return packet;
}

}
