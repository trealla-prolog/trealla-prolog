// TLS through OpenSSL's API: OpenSSL itself, LibreSSL, or wolfSSL's compatibility layer (USE_WOLFSSL).

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN		// keeps out wincrypt.h, whose X509_NAME LibreSSL's headers otherwise collide with
#endif

#include <errno.h>
#include <ctype.h>
#include <limits.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if USE_WOLFSSL
#include <wolfssl/options.h>
#include <wolfssl/openssl/ssl.h>
#include <wolfssl/openssl/err.h>
#include <wolfssl/openssl/evp.h>
#include <wolfssl/openssl/hmac.h>
#include <wolfssl/openssl/x509v3.h>
#include <wolfssl/openssl/pem.h>
#include <wolfssl/openssl/ec.h>
#include <wolfssl/openssl/ecdsa.h>
#include <wolfssl/openssl/rsa.h>
#include <wolfssl/openssl/objects.h>
#include <wolfssl/wolfcrypt/hash.h>
#include <wolfssl/wolfcrypt/ecc.h>
#include <wolfssl/wolfcrypt/asn_public.h>
#include <wolfssl/wolfcrypt/rsa.h>
#else
#include <openssl/ssl.h>
#include <openssl/err.h>
#include <openssl/evp.h>
#include <openssl/hmac.h>
#include <openssl/x509v3.h>
#include <openssl/pem.h>
#include <openssl/rsa.h>
#endif

// OpenSSL 3 builds EC keys from parameters, where its EC_KEY calls are deprecated; LibreSSL and wolfSSL have only those.

#if (OPENSSL_VERSION_NUMBER >= 0x30000000L) && !defined(LIBRESSL_VERSION_NUMBER) && !USE_WOLFSSL
#define TLS_EC_PARAMS 1
#include <openssl/core_names.h>
#include <openssl/param_build.h>
#elif !USE_WOLFSSL
#include <openssl/ec.h>
#include <openssl/ecdsa.h>
#include <openssl/objects.h>
#endif

#if USE_THREADS
#include <pthread.h>
#endif

#include "tls.h"

#if OPENSSL_VERSION_NUMBER > 0x10100000L
#define TLS_SERVER_METHOD_FUNC TLS_server_method
#define TLS_CLIENT_METHOD_FUNC TLS_client_method
#else
#warning "TLS is not available, falling back to SSL23 (deprecated)"
#define TLS_SERVER_METHOD_FUNC SSLv23_server_method
#define TLS_CLIENT_METHOD_FUNC SSLv23_client_method
#endif

// Before 1.0.2 OpenSSL can't check a certificate names the host, so
// verify(true) is refused there rather than half done.

#if OPENSSL_VERSION_NUMBER >= 0x10002000L
#define TLS_CHECKS_HOST 1
#else
#define TLS_CHECKS_HOST 0
#define SSL_is_server(s) ((s)->server)
#endif

// OpenSSL from 3.2 reads Windows' store itself; LibreSSL, wolfSSL and older OpenSSL are handed its roots.
// LibreSSL calls itself OpenSSL 2.0 and wolfSSL 1.1, so neither passes for 3.2. Define as 0 to test the fallback.

#ifndef TLS_WINSTORE
#if defined(_WIN32) && (OPENSSL_VERSION_NUMBER >= 0x30200000L) && !defined(LIBRESSL_VERSION_NUMBER) && !USE_WOLFSSL
#define TLS_WINSTORE 1
#else
#define TLS_WINSTORE 0
#endif
#endif

static SSL_CTX *g_server_ctx = NULL;
static int g_server_holds = 0;

#if USE_THREADS
static pthread_mutex_t g_server_lock = PTHREAD_MUTEX_INITIALIZER;
#define SERVER_LOCK() pthread_mutex_lock(&g_server_lock)
#define SERVER_UNLOCK() pthread_mutex_unlock(&g_server_lock)
#else
#define SERVER_LOCK()
#define SERVER_UNLOCK()
#endif

// Takes a hold on the shared server context, made by the first: what it is, or NULL (with no hold taken).

static SSL_CTX *server_hold(void)
{
	SERVER_LOCK();

	if (!g_server_holds) {
		SSL_load_error_strings();
		g_server_ctx = SSL_CTX_new(TLS_SERVER_METHOD_FUNC());

		if (g_server_ctx)
			SSL_CTX_set_options(g_server_ctx, SSL_OP_CIPHER_SERVER_PREFERENCE);
	}

	SSL_CTX *ctx = g_server_ctx;

	if (ctx)
		g_server_holds++;

	SERVER_UNLOCK();
	return ctx;
}

void tls_server_release(void)
{
	SERVER_LOCK();

	if (g_server_holds && !--g_server_holds) {
		SSL_CTX_free(g_server_ctx);
		g_server_ctx = NULL;
	}

	SERVER_UNLOCK();
}

bool tls_server_setup(const char *keyfile, const char *certfile, const char **reason)
{
	SSL_CTX *ctx = server_hold();
	*reason = "key_load_failed";

	if (!ctx)
		return false;

	if (!certfile)
		certfile = keyfile;

	// Nothing printed: the caller raises an error naming the file. The error queue is cleared, as SSL_get_error() wants.

	if (!SSL_CTX_use_PrivateKey_file(ctx, keyfile, SSL_FILETYPE_PEM)) {
		ERR_clear_error();
		tls_server_release();
		return false;
	}

	if (!SSL_CTX_use_certificate_file(ctx, certfile, SSL_FILETYPE_PEM)) {
		ERR_clear_error();
		tls_server_release();
		*reason = "certificate_load_failed";
		return false;
	}

	SSL_CTX_load_verify_locations(ctx, certfile, NULL);
	SSL_CTX_set_default_verify_paths(ctx);
	*reason = NULL;
	return true;
}

tls_conn *tls_accept_start(intptr_t sock)
{
	SSL_CTX *ctx = server_hold();
	SSL *ssl = ctx ? SSL_new(ctx) : NULL;

	if (!ssl) {
		if (ctx)
			tls_server_release();

		return NULL;
	}

	SSL_set_fd(ssl, (int)sock);
	SSL_set_accept_state(ssl);
	return (tls_conn*)ssl;
}

// A client that refuses the certificate is no error of ours to print: the handshake just fails.

int tls_handshake(tls_conn *c)
{
	SSL *ssl = (SSL*)c;
	int n = SSL_do_handshake(ssl);

	if (n > 0)
		return 1;

	int err = SSL_get_error(ssl, n);

	if (err == SSL_ERROR_WANT_READ)
		return TLS_WANT_READ;

	if (err == SSL_ERROR_WANT_WRITE)
		return TLS_WANT_WRITE;

	ERR_clear_error();
	return 0;
}

tls_conn *tls_accept(intptr_t sock)
{
	tls_conn *c = tls_accept_start(sock);

	if (c && (tls_handshake(c) != 1)) {
		tls_close(c);
		return NULL;
	}

	return c;
}

#if defined(_WIN32) && !TLS_WINSTORE
static void add_root(void *arg, const unsigned char *der, size_t len)
{
	const unsigned char *p = der;
	X509 *x = d2i_X509(NULL, &p, (long)len);

	if (x) {
		X509_STORE_add_cert((X509_STORE*)arg, x);	// a duplicate is refused, harmlessly
		X509_free(x);
	}
}
#endif

// A client gets its own context, so verification settings never leak into
// the server's shared one, and the SSL keeps it alive until SSL_free().

tls_conn *tls_connect_start(intptr_t sock, const char *hostname, bool verify, const char *cafile, const char **reason)
{
	*reason = NULL;

	if (verify && !TLS_CHECKS_HOST) {
		*reason = "unavailable";
		return NULL;
	}

	SSL_CTX *ctx = SSL_CTX_new(TLS_CLIENT_METHOD_FUNC());

	if (!ctx) {
		*reason = "handshake_failed";
		return NULL;
	}

	if (verify) {
		if (cafile ? !SSL_CTX_load_verify_locations(ctx, cafile, NULL) : !SSL_CTX_set_default_verify_paths(ctx)) {
			SSL_CTX_free(ctx);
			ERR_clear_error();
			*reason = "cacert_load_failed";
			return NULL;
		}

		// OpenSSL on Windows has no CA bundle of its own, so trust what Windows does, as its other programs do.
#if TLS_WINSTORE
		if (!cafile && !SSL_CTX_load_verify_store(ctx, "org.openssl.winstore://"))
			ERR_clear_error();
#elif defined(_WIN32)
		if (!cafile) {
			tls_windows_roots(add_root, SSL_CTX_get_cert_store(ctx));
			ERR_clear_error();
		}
#endif

		SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER, NULL);
	}

	SSL *ssl = SSL_new(ctx);
	SSL_CTX_free(ctx);

	if (!ssl) {
		*reason = "handshake_failed";
		return NULL;
	}

	// A numeric host is checked against the certificate's IP addresses and,
	// per RFC 6066, never sent as SNI.

	ASN1_OCTET_STRING *ip = a2i_IPADDRESS(hostname);	// OpenSSL's parser, so no socket headers
	bool is_ip = ip != NULL;
	ASN1_OCTET_STRING_free(ip);

#if TLS_CHECKS_HOST
	if (verify) {
		if (is_ip)
			X509_VERIFY_PARAM_set1_ip_asc(SSL_get0_param(ssl), hostname);
		else
			X509_VERIFY_PARAM_set1_host(SSL_get0_param(ssl), hostname, 0);
	}
#endif

	if (!is_ip)
		SSL_set_tlsext_host_name(ssl, hostname);

	SSL_set_fd(ssl, (int)sock);
	SSL_set_connect_state(ssl);
	return (tls_conn*)ssl;
}

const char *tls_connect_failed(tls_conn *c)
{
	long v = SSL_get_verify_result((SSL*)c);
	const char *reason = v != X509_V_OK ? "certificate_verify_failed" : "handshake_failed";
#if TLS_CHECKS_HOST
	reason = v == X509_V_ERR_HOSTNAME_MISMATCH ? "hostname_mismatch"
		: v == X509_V_ERR_IP_ADDRESS_MISMATCH ? "ip_address_mismatch"
		: reason;
#endif
	ERR_clear_error();
	return reason;
}

tls_conn *tls_connect(intptr_t sock, const char *hostname, bool verify, const char *cafile, const char **reason)
{
	tls_conn *c = tls_connect_start(sock, hostname, verify, cafile, reason);

	if (c && (tls_handshake(c) != 1)) {
		*reason = tls_connect_failed(c);
		tls_close(c);
		return NULL;
	}

	return c;
}

int tls_read(tls_conn *c, void *dst, int len)
{
	SSL *ssl = (SSL*)c;
	int n = SSL_read(ssl, dst, len);

	if (n > 0)
		return n;

	int err = SSL_get_error(ssl, n);

	if (err == SSL_ERROR_WANT_READ)
		return TLS_WANT_READ;

	if (err == SSL_ERROR_WANT_WRITE)
		return TLS_WANT_WRITE;

	if ((err == SSL_ERROR_SYSCALL) && (errno == EINTR))
		return -1;

	ERR_clear_error();
	return 0;
}

int tls_write(tls_conn *c, const void *src, int len)
{
	SSL *ssl = (SSL*)c;
	int n = SSL_write(ssl, src, len);

	if (n > 0)
		return n;

	int err = SSL_get_error(ssl, n);

	if (err == SSL_ERROR_WANT_READ)
		return TLS_WANT_READ;

	if (err == SSL_ERROR_WANT_WRITE)
		return TLS_WANT_WRITE;

	ERR_clear_error();
	return 0;
}

const char *tls_servername(tls_conn *c)
{
	return SSL_get_servername((SSL*)c, TLSEXT_NAMETYPE_host_name);
}

void tls_close(tls_conn *c)
{
	SSL *ssl = (SSL*)c;
	bool is_server = SSL_is_server(ssl);

	if (SSL_is_init_finished(ssl))	// a handshake that failed or was given up on has no close_notify to send
		SSL_shutdown(ssl);

	SSL_free(ssl);
	ERR_clear_error();

	if (is_server)
		tls_server_release();
}

// A digest by its long name, which every library here looks up: NULL for one it lacks.

static const EVP_MD *tls_md(enum tls_hash algo)
{
	static const char *names[] = {
		"sha256", "sha384", "sha512", "sha1", "sha224", "sha512-256", "md5", "ripemd160",
		"sha3-224", "sha3-256", "sha3-384", "sha3-512", "blake2s256", "blake2b512"
	};

	if ((unsigned)algo >= sizeof(names)/sizeof(*names))
		return NULL;

	const EVP_MD *md = EVP_get_digestbyname(names[algo]);

	if (!md) {											// wolfSSL knows some only in upper case, as SHA3-256
		char up[16];
		size_t i = 0;

		for (; names[algo][i]; i++)
			up[i] = (char)toupper((unsigned char)names[algo][i]);

		up[i] = '\0';
		md = EVP_get_digestbyname(up);
	}

	ERR_clear_error();
	return md;
}

size_t tls_hash(enum tls_hash algo, const void *key, size_t keylen, const void *data, size_t len, unsigned char *out)
{
	const EVP_MD *md = tls_md(algo);
	unsigned n = 0;

	if (!md || (EVP_MD_size(md) > TLS_HASH_MAX))
		return 0;

	if (key)
		n = HMAC(md, key, (int)keylen, data, len, out, &n) ? n : 0;
	else
		n = EVP_Digest(data, len, out, &n, md, NULL) ? n : 0;

	ERR_clear_error();
	return n;
}

// A tls_hash_ctx is an EVP_MD_CTX. wolfSSL counts an update's bytes in 32 bits.

tls_hash_ctx *tls_hash_new(enum tls_hash algo)
{
	const EVP_MD *md = tls_md(algo);
	EVP_MD_CTX *ctx = md && (EVP_MD_size(md) <= TLS_HASH_MAX) ? EVP_MD_CTX_new() : NULL;

	if (ctx && (EVP_DigestInit_ex(ctx, md, NULL) != 1)) {
		EVP_MD_CTX_free(ctx);
		ctx = NULL;
	}

	ERR_clear_error();
	return (tls_hash_ctx*)ctx;
}

bool tls_hash_update(tls_hash_ctx *c, const void *data, size_t len)
{
	const unsigned char *p = data;
	const size_t max = 1 << 30;
	bool ok = true;

	while (ok && len) {
		size_t n = len < max ? len : max;
		ok = EVP_DigestUpdate((EVP_MD_CTX*)c, p, n) == 1;
		p += n;
		len -= n;
	}

	ERR_clear_error();
	return ok;
}

tls_hash_ctx *tls_hash_copy(const tls_hash_ctx *c)
{
	EVP_MD_CTX *ctx = EVP_MD_CTX_new();

	if (ctx && (EVP_MD_CTX_copy_ex(ctx, (const EVP_MD_CTX*)c) != 1)) {
		EVP_MD_CTX_free(ctx);
		ctx = NULL;
	}

	ERR_clear_error();
	return (tls_hash_ctx*)ctx;
}

size_t tls_hash_final(tls_hash_ctx *c, unsigned char *out)
{
	unsigned n = 0;
	const bool ok = EVP_DigestFinal_ex((EVP_MD_CTX*)c, out, &n) == 1;
	ERR_clear_error();
	return ok ? n : 0;
}

void tls_hash_free(tls_hash_ctx *c)
{
	EVP_MD_CTX_free((EVP_MD_CTX*)c);
}

bool tls_pbkdf2(enum tls_hash algo, const void *pw, size_t pwlen, const void *salt, size_t saltlen, unsigned iterations, unsigned char *out, size_t len)
{
	const EVP_MD *md = tls_md(algo);
	bool ok = md && (pwlen <= INT_MAX) && (saltlen <= INT_MAX) && (iterations <= INT_MAX) && (len <= INT_MAX)
		&& PKCS5_PBKDF2_HMAC(pw, (int)pwlen, salt, (int)saltlen, (int)iterations, md, (int)len, out) == 1;
	ERR_clear_error();
	return ok;
}

// Ciphers, as SWI-Prolog's library(crypto) sets them up: a key of another length only for a cipher whose key length
// varies, and an IV of another length only for an AEAD cipher.

static int crypt_init(EVP_CIPHER_CTX *ctx, const EVP_CIPHER *cipher, bool enc, const unsigned char *key, size_t keylen, const unsigned char *iv, size_t ivlen)
{
	if (EVP_CipherInit_ex(ctx, cipher, NULL, NULL, NULL, enc) != 1)
		return TLS_CRYPT_ERROR;

	if (keylen != (size_t)EVP_CIPHER_CTX_key_length(ctx)) {
		if (!(EVP_CIPHER_flags(cipher) & EVP_CIPH_VARIABLE_LENGTH) || (keylen > INT_MAX)
			|| (EVP_CIPHER_CTX_set_key_length(ctx, (int)keylen) != 1))
			return TLS_CRYPT_KEY;
	}

	int civlen = EVP_CIPHER_CTX_iv_length(ctx);

	if (!civlen)
		iv = NULL;
	else if (ivlen != (size_t)civlen) {
		if (!(EVP_CIPHER_flags(cipher) & EVP_CIPH_FLAG_AEAD_CIPHER) || !ivlen || (ivlen > INT_MAX)
			|| (EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_AEAD_SET_IVLEN, (int)ivlen, NULL) != 1))
			return TLS_CRYPT_IV;
	}

	if (EVP_CipherInit_ex(ctx, NULL, NULL, key, iv, enc) == 1)
		return TLS_CRYPT_OK;

	return iv && (ivlen != (size_t)civlen) ? TLS_CRYPT_IV : TLS_CRYPT_ERROR;	// wolfSSL refuses a GCM IV under 8 bytes here
}

int tls_cipher_aead(const char *name)
{
	const EVP_CIPHER *cipher = EVP_get_cipherbyname(name);
	ERR_clear_error();
	return !cipher ? -1 : (EVP_CIPHER_flags(cipher) & EVP_CIPH_FLAG_AEAD_CIPHER) ? 1 : 0;
}

// In wolfSSL 5.8.4, though not 5.9.6, EVP_CipherFinal_ex() doesn't check a ChaCha20-Poly1305 tag: it puts the one it
// computes in place of the one given and succeeds. So the one it then holds is compared here, for every AEAD cipher;
// it is the one given where wolfSSL did check it.

#if USE_WOLFSSL
static bool wolf_tag_ok(EVP_CIPHER_CTX *ctx, const unsigned char *tag, size_t taglen)
{
	unsigned char held[EVP_MAX_BLOCK_LENGTH];
	volatile unsigned char diff = 0;

	if (!taglen || (taglen > sizeof(held)) || (EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_AEAD_GET_TAG, (int)taglen, held) != 1))
		return false;

	for (size_t i = 0; i < taglen; i++)		// all of it, whichever byte differs
		diff |= held[i] ^ tag[i];

	OPENSSL_cleanse(held, sizeof(held));
	return !diff;
}
#endif

int tls_crypt(const char *name, bool enc, const unsigned char *key, size_t keylen, const unsigned char *iv, size_t ivlen, const unsigned char *aad, size_t aadlen, bool padding, const unsigned char *in, size_t len, unsigned char *out, size_t *outlen, unsigned char *tag, size_t taglen)
{
	const EVP_CIPHER *cipher = EVP_get_cipherbyname(name);

	if (!cipher) {
		ERR_clear_error();
		return TLS_CRYPT_CIPHER;
	}

	bool aead = EVP_CIPHER_flags(cipher) & EVP_CIPH_FLAG_AEAD_CIPHER;

	if (aead != (tag != NULL))
		return aead ? TLS_CRYPT_NO_TAG : TLS_CRYPT_TAG;

	if ((len > INT_MAX - TLS_BLOCK_MAX) || (aadlen > INT_MAX) || (taglen > INT_MAX)
		|| (EVP_CIPHER_block_size(cipher) > TLS_BLOCK_MAX))
		return TLS_CRYPT_ERROR;

	EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();

	if (!ctx)
		return TLS_CRYPT_ERROR;

	int rc = crypt_init(ctx, cipher, enc, key, keylen, iv, ivlen), n = 0, last = 0;

	if ((rc == TLS_CRYPT_OK) && aead && !enc && (EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_AEAD_SET_TAG, (int)taglen, tag) != 1))
		rc = TLS_CRYPT_TAG;

	if (rc == TLS_CRYPT_OK) {
		EVP_CIPHER_CTX_set_padding(ctx, padding);

		if (aadlen && (EVP_CipherUpdate(ctx, NULL, &n, aad, (int)aadlen) != 1))
			rc = TLS_CRYPT_ERROR;
		else if (EVP_CipherUpdate(ctx, out, &n, in, (int)len) != 1)
			rc = TLS_CRYPT_ERROR;
		else if (EVP_CipherFinal_ex(ctx, out + n, &last) != 1)
			rc = enc ? (padding ? TLS_CRYPT_ERROR : TLS_CRYPT_LENGTH) : TLS_CRYPT_FAILED;
		else if (aead && enc && (EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_AEAD_GET_TAG, (int)taglen, tag) != 1))
			rc = TLS_CRYPT_TAG;
#if USE_WOLFSSL
		else if (aead && !enc && !wolf_tag_ok(ctx, tag, taglen))
			rc = TLS_CRYPT_FAILED;
#endif
	}

	*outlen = (size_t)n + (size_t)last;
	EVP_CIPHER_CTX_free(ctx);
	ERR_clear_error();
	return rc;
}

// Ed25519 and X25519 on raw keys, where the library has them: OpenSSL from 1.1.1, LibreSSL from 3.7.

#if defined(EVP_PKEY_ED25519) && defined(EVP_PKEY_X25519) && !USE_WOLFSSL
#define TLS_HAS_25519 1
#else
#define TLS_HAS_25519 0
#endif

int tls_ed25519_public(const unsigned char *seed, unsigned char *pub)
{
#if TLS_HAS_25519
	EVP_PKEY *pkey = EVP_PKEY_new_raw_private_key(EVP_PKEY_ED25519, NULL, seed, 32);
	size_t n = 32;
	int ok = pkey && (EVP_PKEY_get_raw_public_key(pkey, pub, &n) == 1) && (n == 32);
	EVP_PKEY_free(pkey);
	ERR_clear_error();
	return ok ? 1 : -1;
#else
	(void)seed, (void)pub;
	return -1;
#endif
}

int tls_ed25519_sign(const unsigned char *seed, const void *data, size_t len, unsigned char *sig)
{
#if TLS_HAS_25519
	EVP_PKEY *pkey = EVP_PKEY_new_raw_private_key(EVP_PKEY_ED25519, NULL, seed, 32);
	EVP_MD_CTX *ctx = EVP_MD_CTX_new();
	size_t n = 64;
	int ok = pkey && ctx && (EVP_DigestSignInit(ctx, NULL, NULL, NULL, pkey) == 1)
		&& (EVP_DigestSign(ctx, sig, &n, data, len) == 1) && (n == 64);
	EVP_MD_CTX_free(ctx);
	EVP_PKEY_free(pkey);
	ERR_clear_error();
	return ok ? 1 : -1;
#else
	(void)seed, (void)data, (void)len, (void)sig;
	return -1;
#endif
}

int tls_ed25519_verify(const unsigned char *pub, const void *data, size_t len, const unsigned char *sig)
{
#if TLS_HAS_25519
	EVP_PKEY *pkey = EVP_PKEY_new_raw_public_key(EVP_PKEY_ED25519, NULL, pub, 32);
	EVP_MD_CTX *ctx = EVP_MD_CTX_new();
	int ok = -1;

	if (!pkey)
		ok = 0;						// not a point on the curve
	else if (ctx && (EVP_DigestVerifyInit(ctx, NULL, NULL, NULL, pkey) == 1))
		ok = EVP_DigestVerify(ctx, sig, 64, data, len) == 1;

	EVP_MD_CTX_free(ctx);
	EVP_PKEY_free(pkey);
	ERR_clear_error();
	return ok;
#else
	(void)pub, (void)data, (void)len, (void)sig;
	return -1;
#endif
}

int tls_x25519(const unsigned char *scalar, const unsigned char *point, unsigned char *out)
{
#if TLS_HAS_25519
	EVP_PKEY *priv = EVP_PKEY_new_raw_private_key(EVP_PKEY_X25519, NULL, scalar, 32);
	EVP_PKEY *peer = EVP_PKEY_new_raw_public_key(EVP_PKEY_X25519, NULL, point, 32);
	EVP_PKEY_CTX *ctx = priv ? EVP_PKEY_CTX_new(priv, NULL) : NULL;
	size_t n = 32;
	int ok = -1;

	if (peer && ctx && (EVP_PKEY_derive_init(ctx) == 1) && (EVP_PKEY_derive_set_peer(ctx, peer) == 1))
		ok = (EVP_PKEY_derive(ctx, out, &n) == 1) && (n == 32);

	unsigned char any = 0;

	for (int i = 0; (ok == 1) && (i < 32); i++)
		any |= out[i];

	if ((ok == 1) && !any)
		ok = 0;

	EVP_PKEY_CTX_free(ctx);
	EVP_PKEY_free(peer);
	EVP_PKEY_free(priv);
	ERR_clear_error();
	return ok;
#else
	(void)scalar, (void)point, (void)out;
	return -1;
#endif
}

// ECDSA

static const struct { const char *name; size_t bytes; } g_curves[] = {
	{"prime256v1", 32}, {"secp384r1", 48}, {"secp521r1", 66}, {NULL, 0}
};

static const char *known_curve(const char *name)
{
	for (int i = 0; g_curves[i].name; i++) {
		if (!strcmp(g_curves[i].name, name))
			return g_curves[i].name;
	}

	return NULL;
}

static size_t curve_bytes(const char *curve)
{
	for (int i = 0; g_curves[i].name; i++) {
		if (!strcmp(g_curves[i].name, curve))
			return g_curves[i].bytes;
	}

	return 0;
}

// A BIGNUM as exactly n bytes, big-endian: false if it needs more.

static bool bn_bytes(const BIGNUM *bn, unsigned char *out, size_t n)
{
	size_t len = (size_t)BN_num_bytes(bn);

	if (len > n)
		return false;

	memset(out, 0, n - len);
	BN_bn2bin(bn, out + (n - len));
	return true;
}

#if TLS_EC_PARAMS

static EVP_PKEY *ec_pkey(const char *curve, const unsigned char *priv, size_t privlen, const unsigned char *pub, size_t publen)
{
	OSSL_PARAM_BLD *bld = OSSL_PARAM_BLD_new();
	OSSL_PARAM *params = NULL;
	EVP_PKEY_CTX *ctx = NULL;
	EVP_PKEY *pkey = NULL;
	BIGNUM *bn = NULL;
	bool ok = bld && OSSL_PARAM_BLD_push_utf8_string(bld, OSSL_PKEY_PARAM_GROUP_NAME, curve, 0);

	if (ok && priv)
		ok = (bn = BN_bin2bn(priv, (int)privlen, NULL)) && OSSL_PARAM_BLD_push_BN(bld, OSSL_PKEY_PARAM_PRIV_KEY, bn);

	if (ok && pub)
		ok = OSSL_PARAM_BLD_push_octet_string(bld, OSSL_PKEY_PARAM_PUB_KEY, pub, publen);

	ok = ok && (params = OSSL_PARAM_BLD_to_param(bld)) && (ctx = EVP_PKEY_CTX_new_from_name(NULL, "EC", NULL));

	if (ok && ((EVP_PKEY_fromdata_init(ctx) <= 0)
		|| (EVP_PKEY_fromdata(ctx, &pkey, priv ? EVP_PKEY_KEYPAIR : EVP_PKEY_PUBLIC_KEY, params) <= 0)))
		pkey = NULL;

	OSSL_PARAM *d = params ? OSSL_PARAM_locate(params, OSSL_PKEY_PARAM_PRIV_KEY) : NULL;

	if (d)
		OPENSSL_cleanse(d->data, d->data_size);

	EVP_PKEY_CTX_free(ctx);
	OSSL_PARAM_free(params);
	OSSL_PARAM_BLD_free(bld);
	BN_clear_free(bn);
	return pkey;
}

size_t tls_ecdsa_sign(const char *curve, const unsigned char *priv, size_t privlen, const void *data, size_t len, unsigned char *sig)
{
	EVP_PKEY *pkey = known_curve(curve) ? ec_pkey(curve, priv, privlen, NULL, 0) : NULL;
	EVP_PKEY_CTX *ctx = pkey ? EVP_PKEY_CTX_new_from_pkey(NULL, pkey, NULL) : NULL;
	size_t n = TLS_ECDSA_SIG_MAX;

	if (!ctx || (EVP_PKEY_sign_init(ctx) <= 0) || (EVP_PKEY_sign(ctx, sig, &n, data, len) <= 0))
		n = 0;

	EVP_PKEY_CTX_free(ctx);
	EVP_PKEY_free(pkey);
	ERR_clear_error();
	return n;
}

int tls_ecdsa_verify(const char *curve, const unsigned char *pub, size_t publen, const void *data, size_t len, const unsigned char *sig, size_t siglen)
{
	EVP_PKEY *pkey = known_curve(curve) ? ec_pkey(curve, NULL, 0, pub, publen) : NULL;
	EVP_PKEY_CTX *ctx = pkey ? EVP_PKEY_CTX_new_from_pkey(NULL, pkey, NULL) : NULL;
	int ok = -1;

	if (ctx && (EVP_PKEY_verify_init(ctx) > 0))
		ok = EVP_PKEY_verify(ctx, sig, siglen, data, len) == 1 ? 1 : 0;

	EVP_PKEY_CTX_free(ctx);
	EVP_PKEY_free(pkey);
	ERR_clear_error();
	return ok;
}

static bool ec_parts(EVP_PKEY *pkey, bool private, const char **curve, unsigned char *priv, size_t *privlen, unsigned char *pub, size_t *publen)
{
	char name[64];
	size_t namelen = 0, n;
	BIGNUM *d = NULL, *x = NULL, *y = NULL;

	if (!EVP_PKEY_get_group_name(pkey, name, sizeof(name), &namelen) || !(*curve = known_curve(name)))
		return false;

	n = curve_bytes(*curve);
	bool ok = EVP_PKEY_get_bn_param(pkey, OSSL_PKEY_PARAM_EC_PUB_X, &x) && EVP_PKEY_get_bn_param(pkey, OSSL_PKEY_PARAM_EC_PUB_Y, &y)
		&& bn_bytes(x, pub + 1, n) && bn_bytes(y, pub + 1 + n, n);

	if (ok && private)
		ok = EVP_PKEY_get_bn_param(pkey, OSSL_PKEY_PARAM_PRIV_KEY, &d) && bn_bytes(d, priv, n);

	pub[0] = 4;
	*publen = 1 + 2*n;
	*privlen = private ? n : 0;
	BN_clear_free(d);
	BN_free(x);
	BN_free(y);
	return ok;
}

#else

static EC_KEY *ec_key(const char *curve, const unsigned char *priv, size_t privlen, const unsigned char *pub, size_t publen)
{
	EC_KEY *k = EC_KEY_new_by_curve_name(OBJ_sn2nid(curve));
	EC_POINT *pt = NULL;
	BIGNUM *bn = NULL;
	bool ok = k != NULL;

	if (ok && priv)
		ok = (bn = BN_bin2bn(priv, (int)privlen, NULL)) && EC_KEY_set_private_key(k, bn);

	if (ok && pub)
		ok = (pt = EC_POINT_new(EC_KEY_get0_group(k))) && EC_POINT_oct2point(EC_KEY_get0_group(k), pt, pub, publen, NULL)
			&& (EC_POINT_is_on_curve(EC_KEY_get0_group(k), pt, NULL) == 1)		// which wolfSSL doesn't check above
			&& EC_KEY_set_public_key(k, pt);

	EC_POINT_free(pt);
	BN_clear_free(bn);

	if (!ok) {
		EC_KEY_free(k);
		return NULL;
	}

	return k;
}

// wolfSSL takes only a digest's length. Data made the curve's length, padded with zeros in front or cut, is the same
// number to ECDSA; on secp521r1 it is padded to the longest digest, and longer data refused by tls_ecdsa_data_ok().

#if USE_WOLFSSL
static size_t wolf_digest_len(const char *curve)
{
	size_t n = curve_bytes(curve);
	return n > WC_MAX_DIGEST_SIZE ? WC_MAX_DIGEST_SIZE : n;
}
#endif

static const void *ecdsa_digest(const char *curve, const void *data, size_t *len, unsigned char *tmp)
{
#if USE_WOLFSSL
	size_t n = wolf_digest_len(curve);

	if (*len < n) {
		memset(tmp, 0, n - *len);
		memcpy(tmp + (n - *len), data, *len);
		*len = n;
		return tmp;
	}

	if (*len > n) {
		if (curve_bytes(curve) > n)
			return NULL;

		*len = n;
	}
#else
	(void)curve, (void)len, (void)tmp;
#endif
	return data;
}

size_t tls_ecdsa_sign(const char *curve, const unsigned char *priv, size_t privlen, const void *data, size_t len, unsigned char *sig)
{
	unsigned char tmp[TLS_EC_SCALAR_MAX];
	data = known_curve(curve) ? ecdsa_digest(curve, data, &len, tmp) : NULL;
	EC_KEY *k = data ? ec_key(curve, priv, privlen, NULL, 0) : NULL;
	unsigned n = TLS_ECDSA_SIG_MAX;					// wolfSSL reads it as the room there is

	if (!k || (ECDSA_size(k) > TLS_ECDSA_SIG_MAX) || !ECDSA_sign(0, data, (int)len, sig, &n, k))
		n = 0;

	EC_KEY_free(k);
	ERR_clear_error();
	return n;
}

int tls_ecdsa_verify(const char *curve, const unsigned char *pub, size_t publen, const void *data, size_t len, const unsigned char *sig, size_t siglen)
{
	unsigned char tmp[TLS_EC_SCALAR_MAX];
	data = known_curve(curve) ? ecdsa_digest(curve, data, &len, tmp) : NULL;
	EC_KEY *k = data ? ec_key(curve, NULL, 0, pub, publen) : NULL;
	int ok = !k ? -1 : ECDSA_verify(0, data, (int)len, sig, (int)siglen, k) == 1 ? 1 : 0;
	EC_KEY_free(k);
	ERR_clear_error();
	return ok;
}

#if USE_WOLFSSL
// wolfSSL's EC_KEY loses a private key whose point isn't in the file; wolfCrypt reads it from the key's DER.

static bool wolf_ec_parts(EVP_PKEY *pkey, size_t n, unsigned char *priv, unsigned char *pub, size_t *publen)
{
	unsigned char *der = NULL;
	int len = i2d_PrivateKey(pkey, &der);
	word32 idx = 0, pl = TLS_EC_POINT_MAX, dl = (word32)n;
	ecc_key key;
	bool ok = (len > 0) && !wc_ecc_init(&key);

	if (ok) {
		ok = !wc_EccPrivateKeyDecode(der, &idx, &key, (word32)len) && !wc_ecc_make_pub(&key, NULL)
			&& !wc_ecc_export_x963(&key, pub, &pl) && !wc_ecc_export_private_only(&key, priv, &dl) && (dl == n);
		wc_ecc_free(&key);
	}

	if (der) {
		tls_cleanse(der, (size_t)len);
		OPENSSL_free(der);
	}

	*publen = pl;
	return ok;
}
#endif

static bool ec_parts(EVP_PKEY *pkey, bool private, const char **curve, unsigned char *priv, size_t *privlen, unsigned char *pub, size_t *publen)
{
	EC_KEY *k = EVP_PKEY_get1_EC_KEY(pkey);
	const EC_GROUP *g = k ? EC_KEY_get0_group(k) : NULL;
	const char *name = g ? OBJ_nid2sn(EC_GROUP_get_curve_name(g)) : NULL;
	const BIGNUM *d = k ? EC_KEY_get0_private_key(k) : NULL;
	const EC_POINT *pt = k ? EC_KEY_get0_public_key(k) : NULL;
	bool ok = name && (*curve = known_curve(name));
	size_t n = ok ? curve_bytes(*curve) : 0;
	*privlen = private ? n : 0;

#if USE_WOLFSSL
	if (ok && private && (!d || !pt || EC_POINT_is_at_infinity(g, pt))) {
		EC_KEY_free(k);
		return wolf_ec_parts(pkey, n, priv, pub, publen);
	}
#endif

	ok = ok && pt && ((*publen = EC_POINT_point2oct(g, pt, POINT_CONVERSION_UNCOMPRESSED, pub, TLS_EC_POINT_MAX, NULL)) != 0);

	if (ok && private)
		ok = d && bn_bytes(d, priv, n);

	EC_KEY_free(k);
	return ok;
}

#endif

bool tls_ecdsa_data_ok(const char *curve, const void *data, size_t len)
{
#if USE_WOLFSSL
	const unsigned char *b = data;
	size_t n = wolf_digest_len(curve), i = 0;

	while ((i < len) && (i < n) && !b[i])			// the part ECDSA takes isn't zero
		i++;

	return (i < len) && (i < n) && ((curve_bytes(curve) <= n) || (len <= n));
#else
	(void)curve, (void)data, (void)len;
	return true;
#endif
}

// RSA. wolfSSL's EVP_PKEY_sign() signs the bare digest, without naming its algorithm in the padding, so there the
// RSA calls, deprecated in OpenSSL 3, are used.

#if USE_WOLFSSL

int tls_rsa_sign(enum tls_hash algo, const unsigned char *key, size_t keylen, const void *digest, size_t len, unsigned char *sig)
{
	const EVP_MD *md = tls_md(algo);

	if (!md)
		return -1;

	const unsigned char *p = key;
	RSA *rsa = d2i_RSAPrivateKey(NULL, &p, (long)keylen);
	unsigned n = TLS_RSA_MAX;

	if (!rsa || (RSA_size(rsa) > TLS_RSA_MAX) || (RSA_sign(EVP_MD_type(md), digest, (unsigned)len, sig, &n, rsa) != 1))
		n = 0;

	RSA_free(rsa);
	ERR_clear_error();
	return (int)n;
}

int tls_rsa_verify(enum tls_hash algo, const unsigned char *key, size_t keylen, const void *digest, size_t len, const unsigned char *sig, size_t siglen)
{
	const EVP_MD *md = tls_md(algo);
	const unsigned char *p = key;
	RSA *rsa = d2i_RSAPublicKey(NULL, &p, (long)keylen);
	int ok = -1;

	if (rsa)
		ok = md && (RSA_verify(EVP_MD_type(md), digest, (unsigned)len, sig, (unsigned)siglen, rsa) == 1) ? 1 : 0;

	RSA_free(rsa);
	ERR_clear_error();
	return ok;
}

int tls_rsa_crypt(enum tls_rsa_op op, enum tls_rsa_padding padding, const unsigned char *key, size_t keylen, const unsigned char *in, size_t len, unsigned char *out, size_t *outlen)
{
	const int pad = padding == TLS_RSA_PKCS1 ? RSA_PKCS1_PADDING : padding == TLS_RSA_OAEP ? RSA_PKCS1_OAEP_PADDING : RSA_NO_PADDING;
	const unsigned char *p = key;
	RSA *rsa = op == TLS_RSA_PUBLIC_ENCRYPT ? d2i_RSAPublicKey(NULL, &p, (long)keylen) : d2i_RSAPrivateKey(NULL, &p, (long)keylen);
	const bool loaded = rsa && (RSA_size(rsa) <= TLS_RSA_MAX);
	int n = -1;

	if (loaded)
		n = op == TLS_RSA_PUBLIC_ENCRYPT ? RSA_public_encrypt((int)len, in, out, rsa, pad)
			: op == TLS_RSA_PRIVATE_DECRYPT ? RSA_private_decrypt((int)len, in, out, rsa, pad)
			: RSA_private_encrypt((int)len, in, out, rsa, pad);

	RSA_free(rsa);
	ERR_clear_error();
	*outlen = n > 0 ? (size_t)n : 0;
	return !loaded ? -2 : n >= 0;
}

// i2d_RSAPublicKey() wraps the key as an SPKI one here, so the PKCS#1 of a public key is had from wolfCrypt.

static bool rsa_der(EVP_PKEY *pkey, bool private, unsigned char *out, size_t *outlen)
{
	RSA *rsa = EVP_PKEY_get1_RSA(pkey);
	int n = 0;

	if (rsa && private) {
		n = i2d_RSAPrivateKey(rsa, NULL);
		n = (n > 0) && (n <= TLS_RSA_DER_MAX) ? i2d_RSAPrivateKey(rsa, &out) : 0;
	} else if (rsa)
		n = wc_RsaKeyToPublicDer_ex((RsaKey*)rsa->internal, out, TLS_RSA_DER_MAX, 0);

	RSA_free(rsa);
	*outlen = n > 0 ? (size_t)n : 0;
	return n > 0;
}

#else

int tls_rsa_sign(enum tls_hash algo, const unsigned char *key, size_t keylen, const void *digest, size_t len, unsigned char *sig)
{
	const unsigned char *p = key;
	EVP_PKEY *pkey = d2i_PrivateKey(EVP_PKEY_RSA, NULL, &p, (long)keylen);
	EVP_PKEY_CTX *ctx = pkey ? EVP_PKEY_CTX_new(pkey, NULL) : NULL;
	const EVP_MD *md = tls_md(algo);
	size_t n = TLS_RSA_MAX;
	int r = 0;

	if (ctx && (EVP_PKEY_sign_init(ctx) > 0) && (EVP_PKEY_CTX_set_rsa_padding(ctx, RSA_PKCS1_PADDING) > 0)) {
		if (!md || (EVP_PKEY_CTX_set_signature_md(ctx, md) <= 0))	// one a security policy forbids, say
			r = -1;
		else if (EVP_PKEY_sign(ctx, sig, &n, digest, len) > 0)
			r = (int)n;
	}

	EVP_PKEY_CTX_free(ctx);
	EVP_PKEY_free(pkey);
	ERR_clear_error();
	return r;
}

int tls_rsa_verify(enum tls_hash algo, const unsigned char *key, size_t keylen, const void *digest, size_t len, const unsigned char *sig, size_t siglen)
{
	const unsigned char *p = key;
	EVP_PKEY *pkey = d2i_PublicKey(EVP_PKEY_RSA, NULL, &p, (long)keylen);
	EVP_PKEY_CTX *ctx = pkey ? EVP_PKEY_CTX_new(pkey, NULL) : NULL;
	const EVP_MD *md = tls_md(algo);
	int ok = -1;

	if (ctx && (EVP_PKEY_verify_init(ctx) > 0) && (EVP_PKEY_CTX_set_rsa_padding(ctx, RSA_PKCS1_PADDING) > 0))
		ok = md && (EVP_PKEY_CTX_set_signature_md(ctx, md) > 0) && (EVP_PKEY_verify(ctx, sig, siglen, digest, len) == 1) ? 1 : 0;

	EVP_PKEY_CTX_free(ctx);
	EVP_PKEY_free(pkey);
	ERR_clear_error();
	return ok;
}

int tls_rsa_crypt(enum tls_rsa_op op, enum tls_rsa_padding padding, const unsigned char *key, size_t keylen, const unsigned char *in, size_t len, unsigned char *out, size_t *outlen)
{
	const int pad = padding == TLS_RSA_PKCS1 ? RSA_PKCS1_PADDING : padding == TLS_RSA_OAEP ? RSA_PKCS1_OAEP_PADDING : RSA_NO_PADDING;
	const unsigned char *p = key;
	EVP_PKEY *pkey = op == TLS_RSA_PUBLIC_ENCRYPT ? d2i_PublicKey(EVP_PKEY_RSA, NULL, &p, (long)keylen) : d2i_PrivateKey(EVP_PKEY_RSA, NULL, &p, (long)keylen);
	EVP_PKEY_CTX *ctx = pkey ? EVP_PKEY_CTX_new(pkey, NULL) : NULL;
	int r = ctx ? 0 : -2;
	*outlen = TLS_RSA_MAX;

	if (ctx) {
		int ok = op == TLS_RSA_PUBLIC_ENCRYPT ? EVP_PKEY_encrypt_init(ctx) : op == TLS_RSA_PRIVATE_DECRYPT ? EVP_PKEY_decrypt_init(ctx) : EVP_PKEY_sign_init(ctx);

		if ((ok <= 0) || (EVP_PKEY_CTX_set_rsa_padding(ctx, pad) <= 0))
			r = -1;
		else
			r = (op == TLS_RSA_PUBLIC_ENCRYPT ? EVP_PKEY_encrypt(ctx, out, outlen, in, len)
				: op == TLS_RSA_PRIVATE_DECRYPT ? EVP_PKEY_decrypt(ctx, out, outlen, in, len)
				: EVP_PKEY_sign(ctx, out, outlen, in, len)) > 0;
	}

	EVP_PKEY_CTX_free(ctx);
	EVP_PKEY_free(pkey);
	ERR_clear_error();
	return r;
}

static bool rsa_der(EVP_PKEY *pkey, bool private, unsigned char *out, size_t *outlen)
{
	int n = private ? i2d_PrivateKey(pkey, NULL) : i2d_PublicKey(pkey, NULL);

	if ((n <= 0) || (n > TLS_RSA_DER_MAX))
		return false;

	n = private ? i2d_PrivateKey(pkey, &out) : i2d_PublicKey(pkey, &out);
	*outlen = n > 0 ? (size_t)n : 0;
	return n > 0;
}

#endif

void tls_cleanse(void *p, size_t n)
{
	OPENSSL_cleanse(p, n);
}

static int pem_password(char *buf, int size, int rwflag, void *u)
{
	(void)rwflag;
	const char *pw = u ? u : "";
	int n = (int)strlen(pw);

	if (n > size)
		return 0;

	memcpy(buf, pw, n);
	return n;
}

int tls_load_ec_key(const void *data, size_t len, const char *password, bool private, const char **curve, unsigned char *priv, size_t *privlen, unsigned char *pub, size_t *publen, const char **kind, unsigned char *rsa, size_t *rsalen)
{
	EVP_PKEY *pkey = NULL;
	*curve = *kind = NULL;

	for (int der = 0; !pkey && (der < 2); der++) {
		BIO *bio = BIO_new_mem_buf((void*)data, (int)len);

		if (!bio)
			break;

		if (private)
			pkey = der ? d2i_PrivateKey_bio(bio, NULL) : PEM_read_bio_PrivateKey(bio, NULL, pem_password, (void*)password);
		else
			pkey = der ? d2i_PUBKEY_bio(bio, NULL) : PEM_read_bio_PUBKEY(bio, NULL, NULL, NULL);

		BIO_free(bio);
	}

	if (!pkey) {
		ERR_clear_error();
		return -1;
	}

	int id = EVP_PKEY_base_id(pkey), ok = 0;

	if (id == EVP_PKEY_EC) {
		ok = ec_parts(pkey, private, curve, priv, privlen, pub, publen) ? 1 : 0;

		if (!ok)
			*kind = "ec";
	} else if (id == EVP_PKEY_RSA) {
		*kind = "rsa";
		ok = rsa_der(pkey, private, rsa, rsalen) ? 3 : 0;
	}
#ifdef EVP_PKEY_RSA_PSS
	else if (id == EVP_PKEY_RSA_PSS)
		*kind = "rsa";
#endif
#ifdef EVP_PKEY_ED25519
	else if (id == EVP_PKEY_ED25519) {
		*kind = "ed25519";
#if TLS_HAS_25519
		size_t n = 32, m = 32;

		if ((EVP_PKEY_get_raw_public_key(pkey, pub, &n) == 1) && (n == 32)
			&& (!private || ((EVP_PKEY_get_raw_private_key(pkey, priv, &m) == 1) && (m == 32)))) {
			*curve = "ed25519";
			*publen = 32;
			*privlen = private ? 32 : 0;
			ok = 2;
		}
#endif
	}
#endif
#ifdef EVP_PKEY_X25519
	else if (id == EVP_PKEY_X25519)
		*kind = "x25519";
#endif
#ifdef EVP_PKEY_DH
	else if (id == EVP_PKEY_DH)
		*kind = "dh";
#endif
#ifdef EVP_PKEY_DSA
	else if (id == EVP_PKEY_DSA)
		*kind = "dsa";
#endif
	else
		*kind = "unknown";

	EVP_PKEY_free(pkey);
	ERR_clear_error();
	return ok;
}
