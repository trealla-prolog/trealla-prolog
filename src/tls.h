#pragma once

// TLS and the hashes crypto_data_hash/3 needs, behind one interface. tls_openssl.c serves OpenSSL, LibreSSL and
// wolfSSL's OpenSSL compatibility layer, tls_mbedtls.c mbed TLS 4. A socket here is the OS's own (a SOCKET on Windows).

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct tls_conn_ tls_conn;

// Besides a byte count, tls_read() and tls_write() can say to wait for the socket and call again. tls_read()
// gives 0 at end of file (a close_notify, a peer gone without one, or a failure), or -1 with errno EINTR when a
// signal cut it short; tls_write() gives 0 on failure, and may write less than asked.

#define TLS_WANT_READ (-2)
#define TLS_WANT_WRITE (-3)

// Servers share one context, holding the key and certificate the last tls_server_setup() loaded. A listening
// socket's hold is taken there and dropped by tls_server_release(), an accepted connection's by tls_close().
// A failed setup takes none, prints nothing, and sets reason to key_load_failed or certificate_load_failed.

extern bool tls_server_setup(const char *keyfile, const char *certfile, const char **reason);
extern void tls_server_release(void);
extern tls_conn *tls_accept(intptr_t sock);

// tls_accept() in steps, for a non-blocking socket: tls_accept_start() sets up without a word sent, then each
// tls_handshake() gives 1 when done, 0 on failure, or TLS_WANT_READ or TLS_WANT_WRITE to wait for the socket and call
// again. One not done is dropped with tls_close().

extern tls_conn *tls_accept_start(intptr_t sock);
extern int tls_handshake(tls_conn *c);

// reason is set when it fails: unavailable, cacert_load_failed, certificate_verify_failed, hostname_mismatch,
// ip_address_mismatch or handshake_failed.

extern tls_conn *tls_connect(intptr_t sock, const char *hostname, bool verify, const char *cafile, const char **reason);

// tls_connect() in steps, as tls_accept_start() is: tls_connect_start() fails only as setting up can (unavailable,
// cacert_load_failed, handshake_failed), tls_handshake() goes on from there, and tls_connect_failed() gives the
// reason a handshake failed before the one not done is dropped with tls_close().

extern tls_conn *tls_connect_start(intptr_t sock, const char *hostname, bool verify, const char *cafile, const char **reason);
extern const char *tls_connect_failed(tls_conn *c);

extern int tls_read(tls_conn *c, void *dst, int len);
extern int tls_write(tls_conn *c, const void *src, int len);
extern const char *tls_servername(tls_conn *c);
extern void tls_close(tls_conn *c);

// Digests, named below as SWI-Prolog's library(crypto) names them. A library may lack some: mbed TLS has neither
// BLAKE2 nor SHA-512/256, LibreSSL no BLAKE2.

enum tls_hash {
	TLS_SHA256, TLS_SHA384, TLS_SHA512, TLS_SHA1, TLS_SHA224, TLS_SHA512_256, TLS_MD5, TLS_RIPEMD160,
	TLS_SHA3_224, TLS_SHA3_256, TLS_SHA3_384, TLS_SHA3_512, TLS_BLAKE2S256, TLS_BLAKE2B512
};

#define TLS_HASH_MAX 64

// The digest of data, an HMAC when key is not NULL, into out: its length, or 0 on failure or for a digest the
// library lacks.

extern size_t tls_hash(enum tls_hash algo, const void *key, size_t keylen, const void *data, size_t len, unsigned char *out);

// A digest in steps: tls_hash_new() and tls_hash_copy() give NULL on failure, or for a digest the library lacks.
// tls_hash_final() gives the digest's length, 0 on failure, after which a context can only be freed.

typedef struct tls_hash_ctx_ tls_hash_ctx;

extern tls_hash_ctx *tls_hash_new(enum tls_hash algo);
extern bool tls_hash_update(tls_hash_ctx *c, const void *data, size_t len);
extern tls_hash_ctx *tls_hash_copy(const tls_hash_ctx *c);
extern size_t tls_hash_final(tls_hash_ctx *c, unsigned char *out);
extern void tls_hash_free(tls_hash_ctx *c);

// PBKDF2 (RFC 8018) with algo's HMAC: len bytes into out, or false.

extern bool tls_pbkdf2(enum tls_hash algo, const void *pw, size_t pwlen, const void *salt, size_t saltlen, unsigned iterations, unsigned char *out, size_t len);

// A symmetric cipher by OpenSSL's name, such as aes-128-cbc, aes-256-gcm or chacha20-poly1305: under mbed TLS AES
// in ECB, CBC, CTR or GCM mode, or ChaCha20-Poly1305. tls_crypt() encrypts or decrypts len bytes of in into out,
// with room for len and a block more, setting *outlen. The key is as long as the cipher says, and so is the IV, but
// an authenticating (AEAD) cipher takes the IV length given and a cipher taking no IV ignores it. A block cipher
// pads as PKCS#7 unless padding is false. An AEAD cipher must have a tag, written on encrypting and checked on
// decrypting, which aad is authenticated by too; any other must not have one (TLS_CRYPT_TAG, as for a tag length
// refused). TLS_CRYPT_FAILED says decryption failed, for a bad padding or tag alike.

enum {
	TLS_CRYPT_OK = 1, TLS_CRYPT_FAILED = 0, TLS_CRYPT_ERROR = -1, TLS_CRYPT_CIPHER = -2, TLS_CRYPT_KEY = -3,
	TLS_CRYPT_IV = -4, TLS_CRYPT_NO_TAG = -5, TLS_CRYPT_TAG = -6, TLS_CRYPT_LENGTH = -7
};

#define TLS_BLOCK_MAX 32

// Whether a cipher authenticates: 1 if so, 0 if not, -1 for one the library lacks.

extern int tls_cipher_aead(const char *cipher);

extern int tls_crypt(const char *cipher, bool encrypt, const unsigned char *key, size_t keylen, const unsigned char *iv, size_t ivlen, const unsigned char *aad, size_t aadlen, bool padding, const unsigned char *in, size_t len, unsigned char *out, size_t *outlen, unsigned char *tag, size_t taglen);

// Ed25519 (RFC 8032) from a 32-byte seed, and X25519 (RFC 7748). Each gives 1, 0 for a signature that doesn't
// verify or an X25519 result of all zeros (a point of small order), or -1 when the library can't: mbed TLS has no
// Ed25519.

extern int tls_ed25519_public(const unsigned char *seed, unsigned char *pub);
extern int tls_ed25519_sign(const unsigned char *seed, const void *data, size_t len, unsigned char *sig);
extern int tls_ed25519_verify(const unsigned char *pub, const void *data, size_t len, const unsigned char *sig);
extern int tls_x25519(const unsigned char *scalar, const unsigned char *point, unsigned char *out);

// ECDSA on prime256v1, secp384r1 or secp521r1, as OpenSSL names them. A private key is its scalar, as long as the
// curve's order, and a public one its point uncompressed (04, X, Y), both big-endian; a signature is DER, as
// SWI-Prolog's library(crypto) has it, and the data is signed as it is, a hash. tls_ecdsa_sign() gives the
// signature's length, 0 on failure; tls_ecdsa_verify() gives 1 for a good signature, 0 for a bad one and -1 when it
// can't tell.

#define TLS_EC_POINT_MAX 133
#define TLS_EC_SCALAR_MAX 66
#define TLS_ECDSA_SIG_MAX 141			// 139 at most, but wolfSSL asks for room for a sign byte r and s never need

extern size_t tls_ecdsa_sign(const char *curve, const unsigned char *priv, size_t privlen, const void *data, size_t len, unsigned char *sig);
extern int tls_ecdsa_verify(const char *curve, const unsigned char *pub, size_t publen, const void *data, size_t len, const unsigned char *sig, size_t siglen);

// Whether the library can sign and verify data on curve: always but in wolfSSL, which refuses data that is zero, and
// more than 64 bytes on secp521r1.

extern bool tls_ecdsa_data_ok(const char *curve, const void *data, size_t len);

// RSA signatures with PKCS#1 v1.5 padding (RFC 8017) of a digest already made by algo. A key is its PKCS#1 DER, an
// RSAPrivateKey or an RSAPublicKey, its modulus at most TLS_RSA_MAX bytes, as long as a signature is; mbed TLS and
// wolfSSL may take less, 4096 bits as they come. tls_rsa_sign() gives the signature's length, 0 if the key won't do or
// -1 for a digest the library won't sign with; tls_rsa_verify() 1 for a good signature, 0 for a bad one, or -1 if the
// key doesn't load.

#define TLS_RSA_MAX 2048				// 16384 bits, OpenSSL's own limit
#define TLS_RSA_DER_MAX 12288			// room for a private key of that size

extern int tls_rsa_sign(enum tls_hash algo, const unsigned char *key, size_t keylen, const void *digest, size_t len, unsigned char *sig);
extern int tls_rsa_verify(enum tls_hash algo, const unsigned char *key, size_t keylen, const void *digest, size_t len, const unsigned char *sig, size_t siglen);

// RSA encryption (RFC 8017) with a key as above, in and out as long as its modulus or, for the plain text, shorter as
// the padding needs; without padding, in must be below the modulus. The private key encrypts only as a signature does,
// so not with OAEP, which is with SHA-1. 1 when done, 0 if it failed, -1 for a padding the library can't do with that
// key, or -2 if the key doesn't load.

enum tls_rsa_op { TLS_RSA_PUBLIC_ENCRYPT, TLS_RSA_PRIVATE_DECRYPT, TLS_RSA_PRIVATE_ENCRYPT };
enum tls_rsa_padding { TLS_RSA_PKCS1, TLS_RSA_OAEP, TLS_RSA_NONE };

extern int tls_rsa_crypt(enum tls_rsa_op op, enum tls_rsa_padding padding, const unsigned char *key, size_t keylen, const unsigned char *in, size_t len, unsigned char *out, size_t *outlen);

// Zeroes key material where the compiler can't leave it out.

extern void tls_cleanse(void *p, size_t n);

// A key, PEM or DER, a private one decrypted with password if it is encrypted: 1 for an EC key on one of the curves
// above, giving its curve, its point and, if private, its scalar; 2 for an Ed25519 key where the library has them,
// giving its 32-byte public key and, if private, its 32-byte seed; 3 for an RSA key, giving its PKCS#1 DER in rsa,
// which has room for TLS_RSA_DER_MAX bytes; 0 for another kind, named in *kind (ec for another curve, rsa for a PSS
// key or one too long, ed25519, x25519, dh, dsa or unknown); -1 if it doesn't load.

extern int tls_load_ec_key(const void *data, size_t len, const char *password, bool private, const char **curve, unsigned char *priv, size_t *privlen, unsigned char *pub, size_t *publen, const char **kind, unsigned char *rsa, size_t *rsalen);

#if defined(_WIN32)
// Hands each certificate in Windows' ROOT store to add(), for a backend with no loader of its own: how many.
extern int tls_windows_roots(void (*add)(void *arg, const unsigned char *der, size_t len), void *arg);
#endif
