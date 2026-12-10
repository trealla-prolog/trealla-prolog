#pragma once

#include <stddef.h>

// SHA-1 (FIPS 180-4), built in so builds without a TLS library have it: the WebSocket handshake needs it.

#define SHA1_DIGEST_LEN 20

extern void sha1(const void *data, size_t len, unsigned char out[SHA1_DIGEST_LEN]);
extern void hmac_sha1(const void *key, size_t keylen, const void *data, size_t len, unsigned char out[SHA1_DIGEST_LEN]);
