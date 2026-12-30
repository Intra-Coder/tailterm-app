// The offline Swift image needs only the OpenSSL 3 runtime.
#if __has_include(<openssl/sha.h>)
#include <openssl/sha.h>
#else
#include <stddef.h>
unsigned char *SHA256(const unsigned char *data, size_t count, unsigned char *digest);
#endif
