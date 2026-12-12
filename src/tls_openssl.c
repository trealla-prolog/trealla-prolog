// TLS through OpenSSL's API: OpenSSL itself, LibreSSL, or wolfSSL's compatibility layer (USE_WOLFSSL).

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN		// keeps out wincrypt.h, whose X509_NAME LibreSSL's headers otherwise collide with
#endif

#include <errno.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>

#if USE_WOLFSSL
#include <wolfssl/options.h>
#include <wolfssl/openssl/ssl.h>
#include <wolfssl/openssl/err.h>
#include <wolfssl/openssl/evp.h>
#include <wolfssl/openssl/hmac.h>
#include <wolfssl/openssl/x509v3.h>
#else
#include <openssl/ssl.h>
#include <openssl/err.h>
#include <openssl/evp.h>
#include <openssl/hmac.h>
#include <openssl/x509v3.h>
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

tls_conn *tls_connect(intptr_t sock, const char *hostname, bool verify, const char *cafile, const char **reason)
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

	if (SSL_connect(ssl) <= 0) {
		long v = SSL_get_verify_result(ssl);
		*reason = v != X509_V_OK ? "certificate_verify_failed" : "handshake_failed";
#if TLS_CHECKS_HOST
		*reason = v == X509_V_ERR_HOSTNAME_MISMATCH ? "hostname_mismatch"
			: v == X509_V_ERR_IP_ADDRESS_MISMATCH ? "ip_address_mismatch"
			: *reason;
#endif
		SSL_free(ssl);
		ERR_clear_error();
		return NULL;
	}

	return (tls_conn*)ssl;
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

size_t tls_hash(enum tls_hash algo, const void *key, size_t keylen, const void *data, size_t len, unsigned char *out)
{
	const EVP_MD *md = algo == TLS_SHA512 ? EVP_sha512() : algo == TLS_SHA384 ? EVP_sha384() : EVP_sha256();
	unsigned n = 0;

	if (key)
		return HMAC(md, key, (int)keylen, data, len, out, &n) ? n : 0;

	return EVP_Digest(data, len, out, &n, md, NULL) ? n : 0;
}
