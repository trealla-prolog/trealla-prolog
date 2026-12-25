#pragma once

#include <stddef.h>
#include <stdint.h>

// SHA-1 (FIPS 180-4), built in so builds without a TLS library have it: the WebSocket handshake needs it.

#define SHA1_DIGEST_LEN 20

// In steps: a context holds no pointers, so it is copied by assignment.

typedef struct {
	uint32_t h[5];
	uint64_t len;
	unsigned char buf[64];
	size_t used;
} sha1_ctx;

extern void sha1_init(sha1_ctx *c);
extern void sha1_update(sha1_ctx *c, const unsigned char *p, size_t n);
extern void sha1_final(sha1_ctx *c, unsigned char out[SHA1_DIGEST_LEN]);

extern void sha1(const void *data, size_t len, unsigned char out[SHA1_DIGEST_LEN]);
extern void hmac_sha1(const void *key, size_t keylen, const void *data, size_t len, unsigned char out[SHA1_DIGEST_LEN]);
