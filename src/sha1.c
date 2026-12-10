#include <stdint.h>
#include <string.h>

#include "sha1.h"

typedef struct {
	uint32_t h[5];
	uint64_t len;
	unsigned char buf[64];
	size_t used;
} sha1_ctx;

#define ROL(x, n) (((x) << (n)) | ((x) >> (32 - (n))))

// Bytes are read and written one at a time, so the result is the same on either byte order.

static void sha1_block(uint32_t h[5], const unsigned char *p)
{
	uint32_t w[80];

	for (int i = 0; i < 16; i++)
		w[i] = ((uint32_t)p[i*4] << 24) | ((uint32_t)p[i*4+1] << 16) | ((uint32_t)p[i*4+2] << 8) | (uint32_t)p[i*4+3];

	for (int i = 16; i < 80; i++)
		w[i] = ROL(w[i-3] ^ w[i-8] ^ w[i-14] ^ w[i-16], 1);

	uint32_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4];

	for (int i = 0; i < 80; i++) {
		uint32_t f, k;

		if (i < 20) {
			f = (b & c) | (~b & d);
			k = 0x5A827999;
		} else if (i < 40) {
			f = b ^ c ^ d;
			k = 0x6ED9EBA1;
		} else if (i < 60) {
			f = (b & c) | (b & d) | (c & d);
			k = 0x8F1BBCDC;
		} else {
			f = b ^ c ^ d;
			k = 0xCA62C1D6;
		}

		uint32_t t = ROL(a, 5) + f + e + k + w[i];
		e = d;
		d = c;
		c = ROL(b, 30);
		b = a;
		a = t;
	}

	h[0] += a;
	h[1] += b;
	h[2] += c;
	h[3] += d;
	h[4] += e;
}

static void sha1_init(sha1_ctx *c)
{
	c->h[0] = 0x67452301;
	c->h[1] = 0xEFCDAB89;
	c->h[2] = 0x98BADCFE;
	c->h[3] = 0x10325476;
	c->h[4] = 0xC3D2E1F0;
	c->len = 0;
	c->used = 0;
}

static void sha1_update(sha1_ctx *c, const unsigned char *p, size_t n)
{
	if (!n)
		return;

	c->len += n;

	if (c->used) {
		size_t take = (64 - c->used) < n ? (64 - c->used) : n;
		memcpy(c->buf + c->used, p, take);
		c->used += take;
		p += take;
		n -= take;

		if (c->used < 64)
			return;

		sha1_block(c->h, c->buf);
		c->used = 0;
	}

	for (; n >= 64; p += 64, n -= 64)
		sha1_block(c->h, p);

	if (n)
		memcpy(c->buf, p, n);

	c->used = n;
}

static void sha1_final(sha1_ctx *c, unsigned char out[SHA1_DIGEST_LEN])
{
	static const unsigned char zeros[64] = {0};
	const unsigned char one = 0x80;
	uint64_t bits = c->len * 8;
	unsigned char lenbuf[8];

	for (int i = 0; i < 8; i++)
		lenbuf[i] = (unsigned char)(bits >> (56 - (i*8)));

	sha1_update(c, &one, 1);
	sha1_update(c, zeros, c->used <= 56 ? 56 - c->used : 120 - c->used);
	sha1_update(c, lenbuf, 8);

	for (int i = 0; i < SHA1_DIGEST_LEN; i++)
		out[i] = (unsigned char)(c->h[i/4] >> (24 - ((i%4)*8)));
}

void sha1(const void *data, size_t len, unsigned char out[SHA1_DIGEST_LEN])
{
	sha1_ctx c;
	sha1_init(&c);
	sha1_update(&c, data, len);
	sha1_final(&c, out);
}

// RFC 2104: a key longer than a block is hashed first.

void hmac_sha1(const void *key, size_t keylen, const void *data, size_t len, unsigned char out[SHA1_DIGEST_LEN])
{
	unsigned char k[64] = {0}, pad[64], inner[SHA1_DIGEST_LEN];
	sha1_ctx c;

	if (keylen > sizeof(k))
		sha1(key, keylen, k);
	else if (keylen)
		memcpy(k, key, keylen);

	for (int i = 0; i < 64; i++)
		pad[i] = k[i] ^ 0x36;

	sha1_init(&c);
	sha1_update(&c, pad, sizeof(pad));
	sha1_update(&c, data, len);
	sha1_final(&c, inner);

	for (int i = 0; i < 64; i++)
		pad[i] = k[i] ^ 0x5C;

	sha1_init(&c);
	sha1_update(&c, pad, sizeof(pad));
	sha1_update(&c, inner, sizeof(inner));
	sha1_final(&c, out);
}
