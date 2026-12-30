#include "CVNC.h"

#ifdef __APPLE__
#include <CommonCrypto/CommonCryptor.h>
#else
#include <string.h>
// Swift's offline Linux image provides the OpenSSL 3 runtime, but may lack
// development headers. Only use opaque handles from that versioned ABI.
#if __has_include(<openssl/evp.h>)
#include <openssl/evp.h>
#else
typedef struct evp_cipher_ctx_st EVP_CIPHER_CTX;
typedef struct evp_cipher_st EVP_CIPHER;
EVP_CIPHER_CTX *EVP_CIPHER_CTX_new(void);
void EVP_CIPHER_CTX_free(EVP_CIPHER_CTX *);
const EVP_CIPHER *EVP_des_ede_ecb(void);
int EVP_EncryptInit(EVP_CIPHER_CTX *, const EVP_CIPHER *, const uint8_t *, const uint8_t *);
int EVP_CIPHER_CTX_set_padding(EVP_CIPHER_CTX *, int);
int EVP_EncryptUpdate(EVP_CIPHER_CTX *, uint8_t *, int *, const uint8_t *, int);
int EVP_EncryptFinal_ex(EVP_CIPHER_CTX *, uint8_t *, int *);
#endif
#endif

void vnc_clear(void *bytes, size_t count) {
    volatile uint8_t *p = bytes;
    while (count--) *p++ = 0;
}

// Only for the two blocks of classic VNC Authentication (no padding).
bool vnc_encrypt(const uint8_t key[8], const uint8_t challenge[16], uint8_t response[16]) {
#ifdef __APPLE__
    size_t written = 0;
    return CCCrypt(kCCEncrypt, kCCAlgorithmDES, kCCOptionECBMode, key, 8, NULL,
                   challenge, 16, response, 16, &written) == kCCSuccess && written == 16;
#else
    // With both keys identical, EDE is exactly single DES. This works with
    // the default OpenSSL 3 provider without loading a legacy provider.
    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    if (!ctx) return false;
    uint8_t keys[16], blocks[24];
    memcpy(keys, key, 8);
    memcpy(keys + 8, key, 8);
    int written = 0, tail = 0;
    bool ok = EVP_EncryptInit(ctx, EVP_des_ede_ecb(), keys, NULL) == 1 &&
              EVP_CIPHER_CTX_set_padding(ctx, 0) == 1 &&
              EVP_EncryptUpdate(ctx, blocks, &written, challenge, 16) == 1 &&
              written == 16 && EVP_EncryptFinal_ex(ctx, blocks + written, &tail) == 1 && tail == 0;
    if (ok) memcpy(response, blocks, 16);
    vnc_clear(keys, sizeof keys);
    vnc_clear(blocks, sizeof blocks);
    EVP_CIPHER_CTX_free(ctx);
    return ok;
#endif
}
