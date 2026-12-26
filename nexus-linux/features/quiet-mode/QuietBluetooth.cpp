#include "QuietBluetooth.hpp"

#include <openssl/evp.h>
#include <algorithm>
#include <memory>

namespace nexus {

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
