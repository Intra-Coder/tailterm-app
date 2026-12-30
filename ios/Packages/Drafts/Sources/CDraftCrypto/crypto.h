#pragma once
#include <limits.h>
#include <stddef.h>

// The offline Swift CI image ships the OpenSSL 3 runtime without development headers.
#if __has_include(<openssl/evp.h>)
#include <openssl/crypto.h>
#include <openssl/evp.h>
#include <openssl/hmac.h>
#include <openssl/sha.h>
#else
typedef struct evp_cipher_ctx_st EVP_CIPHER_CTX;
typedef struct evp_cipher_st EVP_CIPHER;
typedef struct evp_md_st EVP_MD;
typedef struct engine_st ENGINE;
EVP_CIPHER_CTX *EVP_CIPHER_CTX_new(void);
void EVP_CIPHER_CTX_free(EVP_CIPHER_CTX *);
const EVP_CIPHER *EVP_aes_256_gcm(void);
int EVP_CipherInit_ex(EVP_CIPHER_CTX *, const EVP_CIPHER *, ENGINE *,
                      const unsigned char *, const unsigned char *, int);
int EVP_CipherUpdate(EVP_CIPHER_CTX *, unsigned char *, int *, const unsigned char *, int);
int EVP_CipherFinal_ex(EVP_CIPHER_CTX *, unsigned char *, int *);
int EVP_CIPHER_CTX_ctrl(EVP_CIPHER_CTX *, int, int, void *);
#define EVP_CTRL_AEAD_GET_TAG 0x10
#define EVP_CTRL_AEAD_SET_TAG 0x11
const EVP_MD *EVP_sha256(void);
unsigned char *HMAC(const EVP_MD *, const void *, int, const unsigned char *, size_t,
                    unsigned char *, unsigned int *);
unsigned char *SHA256(const unsigned char *, size_t, unsigned char *);
int CRYPTO_memcmp(const void *, const void *, size_t);
#endif

// key[32], nonce[12], tag[16]. Caller reserves one extra block in output.
// Only return 0 for an authentication failure. Provider errors are not evidence of damage.
static inline int draft_gcm(int seal, const unsigned char *key, const unsigned char *nonce,
                            const unsigned char *aad, size_t aadLen,
                            const unsigned char *input, size_t size,
                            unsigned char *output, unsigned char *tag) {
    if (size > INT_MAX || aadLen > INT_MAX) return -1;
    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    if (!ctx) return -1;
    int result = -1, n = 0, last = 0;
    if (EVP_CipherInit_ex(ctx, EVP_aes_256_gcm(), NULL, key, nonce, seal) != 1) goto done;
    if (aadLen && EVP_CipherUpdate(ctx, NULL, &n, aad, (int)aadLen) != 1) goto done;
    n = 0;
    if (size && EVP_CipherUpdate(ctx, output, &n, input, (int)size) != 1) goto done;
    if (!seal && EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_AEAD_SET_TAG, 16, tag) != 1) goto done;
    if (EVP_CipherFinal_ex(ctx, output + n, &last) != 1) {
        if (!seal) result = 0;
        goto done;
    }
    if ((size_t)n + last != size) goto done;
    if (seal && EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_AEAD_GET_TAG, 16, tag) != 1) goto done;
    result = 1;
done:
    EVP_CIPHER_CTX_free(ctx);
    return result;
}
