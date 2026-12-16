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

extern int tls_read(tls_conn *c, void *dst, int len);
extern int tls_write(tls_conn *c, const void *src, int len);
extern const char *tls_servername(tls_conn *c);
extern void tls_close(tls_conn *c);

enum tls_hash { TLS_SHA256, TLS_SHA384, TLS_SHA512 };

#define TLS_HASH_MAX 64

// The digest of data, an HMAC when key is not NULL, into out: its length, or 0 on failure.

extern size_t tls_hash(enum tls_hash algo, const void *key, size_t keylen, const void *data, size_t len, unsigned char *out);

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

// Zeroes key material where the compiler can't leave it out.

extern void tls_cleanse(void *p, size_t n);

// A key, PEM or DER, a private one decrypted with password if it is encrypted: 1 for an EC key on one of the curves
// above, giving its curve, its point and, if private, its scalar; 0 for another kind, named in *kind (ec for another
// curve, rsa, ed25519, x25519, dh, dsa or unknown); -1 if it doesn't load.

extern int tls_load_ec_key(const void *data, size_t len, const char *password, bool private, const char **curve, unsigned char *priv, size_t *privlen, unsigned char *pub, size_t *publen, const char **kind);

#if defined(_WIN32)
// Hands each certificate in Windows' ROOT store to add(), for a backend with no loader of its own: how many.
extern int tls_windows_roots(void (*add)(void *arg, const unsigned char *der, size_t len), void *arg);
#endif
