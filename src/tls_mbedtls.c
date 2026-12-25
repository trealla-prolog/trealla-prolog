// TLS through mbed TLS: 4.x, and 3.6 LTS with the random generator handed over that 4.x keeps to itself.

#include <ctype.h>
#include <errno.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#include <winsock2.h>
#else
#include <sys/socket.h>
#endif

#include <mbedtls/build_info.h>
#include <mbedtls/error.h>
#include <mbedtls/net_sockets.h>
#include <mbedtls/pk.h>
#include <mbedtls/platform_util.h>
#include <mbedtls/ssl.h>
#include <mbedtls/x509_crt.h>
#include <psa/crypto.h>

#if (MBEDTLS_VERSION_MAJOR < 3) || ((MBEDTLS_VERSION_MAJOR == 3) && (MBEDTLS_VERSION_MINOR < 6))
#error "mbed TLS 3.6 or later is needed"
#endif

#include <mbedtls/psa_util.h>

#if (MBEDTLS_VERSION_MAJOR == 3) && defined(MBEDTLS_PKCS5_C)
#include <mbedtls/pkcs5.h>
#endif

#if USE_THREADS && !defined(MBEDTLS_THREADING_C)
#warning "mbed TLS was built without MBEDTLS_THREADING_C: TLS in two threads at once is unsafe"
#endif

#if USE_THREADS
#include <pthread.h>
#endif

#include "tls.h"

struct tls_conn_ {
	mbedtls_ssl_context ssl;
	mbedtls_ssl_config conf;	// a client's own; a server connection uses the shared one
	mbedtls_x509_crt ca;
	intptr_t sock;
	char *servername;			// the name a client asked a server for (SNI)
	bool is_server, eintr, handshaken;
	bool verify, is_ip;			// a client's, for tls_connect_failed()
};

// The shared server configuration. Each tls_server_setup() adds its key and certificate (a list, kept until the
// configuration goes), and a handshake is served the first that suits it.

typedef struct server_cert_ {
	struct server_cert_ *next;
	mbedtls_x509_crt cert;
	mbedtls_pk_context key;
} server_cert;

static mbedtls_ssl_config g_server_conf;
static server_cert *g_server_certs = NULL;
static int g_server_holds = 0;

#if USE_THREADS
static pthread_mutex_t g_server_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_once_t g_psa_once = PTHREAD_ONCE_INIT;
#define SERVER_LOCK() pthread_mutex_lock(&g_server_lock)
#define SERVER_UNLOCK() pthread_mutex_unlock(&g_server_lock)
#else
#define SERVER_LOCK()
#define SERVER_UNLOCK()
#endif

static bool g_psa_ok = false;

static void psa_start(void)
{
	g_psa_ok = psa_crypto_init() == PSA_SUCCESS;
}

// PSA, which every hash, key and handshake goes through, is started once.

static bool tls_start(void)
{
#if USE_THREADS
	pthread_once(&g_psa_once, psa_start);
#else
	if (!g_psa_ok)
		psa_start();
#endif
	return g_psa_ok;
}

static void conf_rng(mbedtls_ssl_config *conf)
{
#if MBEDTLS_VERSION_MAJOR < 4
	mbedtls_ssl_conf_rng(conf, mbedtls_psa_get_random, MBEDTLS_PSA_RANDOM_STATE);
#else
	(void) conf;
#endif
}

static int parse_keyfile(mbedtls_pk_context *key, const char *keyfile)
{
#if MBEDTLS_VERSION_MAJOR < 4
	return mbedtls_pk_parse_keyfile(key, keyfile, NULL, mbedtls_psa_get_random, MBEDTLS_PSA_RANDOM_STATE);
#else
	return mbedtls_pk_parse_keyfile(key, keyfile, NULL);
#endif
}

// The socket, read and written directly. A signal is a want, marked so tls_read() can say EINTR.

#if defined(_WIN32)
#define SOCK(c) ((SOCKET)(c)->sock)
#define WOULD_BLOCK() (WSAGetLastError() == WSAEWOULDBLOCK)
#define INTERRUPTED() (WSAGetLastError() == WSAEINTR)
#else
#define SOCK(c) ((int)(c)->sock)
#define WOULD_BLOCK() ((errno == EAGAIN) || (errno == EWOULDBLOCK))
#define INTERRUPTED() (errno == EINTR)
#endif

static int bio_send(void *arg, const unsigned char *buf, size_t len)
{
	tls_conn *c = arg;
	int n = send(SOCK(c), (const char*)buf, len > 0x7fffffff ? 0x7fffffff : (int)len, 0);

	if (n >= 0)
		return n;

	if (WOULD_BLOCK())
		return MBEDTLS_ERR_SSL_WANT_WRITE;

	if (INTERRUPTED()) {
		c->eintr = true;
		return MBEDTLS_ERR_SSL_WANT_WRITE;
	}

	return MBEDTLS_ERR_NET_SEND_FAILED;
}

static int bio_recv(void *arg, unsigned char *buf, size_t len)
{
	tls_conn *c = arg;
	int n = recv(SOCK(c), (char*)buf, len > 0x7fffffff ? 0x7fffffff : (int)len, 0);

	if (n >= 0)
		return n;

	if (WOULD_BLOCK())
		return MBEDTLS_ERR_SSL_WANT_READ;

	if (INTERRUPTED()) {
		c->eintr = true;
		return MBEDTLS_ERR_SSL_WANT_READ;
	}

	return MBEDTLS_ERR_NET_RECV_FAILED;
}

// The handshake, or as far as a non-blocking socket lets it get: a want a signal caused goes again.

static int handshake(tls_conn *c)
{
	int ret;

	do {
		c->eintr = false;
		ret = mbedtls_ssl_handshake(&c->ssl);
	} while (((ret == MBEDTLS_ERR_SSL_WANT_READ) || (ret == MBEDTLS_ERR_SSL_WANT_WRITE)) && c->eintr);

	c->handshaken = !ret;
	return ret;
}

static tls_conn *new_conn(intptr_t sock, bool is_server)
{
	tls_conn *c = calloc(1, sizeof(tls_conn));

	if (!c)
		return NULL;

	mbedtls_ssl_init(&c->ssl);
	mbedtls_ssl_config_init(&c->conf);
	mbedtls_x509_crt_init(&c->ca);
	mbedtls_ssl_set_user_data_p(&c->ssl, c);
	c->sock = sock;
	c->is_server = is_server;
	return c;
}

static void free_conn(tls_conn *c)
{
	mbedtls_ssl_free(&c->ssl);
	mbedtls_ssl_config_free(&c->conf);
	mbedtls_x509_crt_free(&c->ca);
	free(c->servername);
	free(c);
}

static int server_sni(void *arg, mbedtls_ssl_context *ssl, const unsigned char *name, size_t len)
{
	tls_conn *c = mbedtls_ssl_get_user_data_p(ssl);
	char *s = malloc(len + 1);

	if (s) {
		memcpy(s, name, len);
		s[len] = '\0';
		free(c->servername);
		c->servername = s;
	}

	return 0;					// and serve the configured certificate
}

static void server_free(void)
{
	mbedtls_ssl_config_free(&g_server_conf);

	while (g_server_certs) {
		server_cert *sc = g_server_certs;
		g_server_certs = sc->next;
		mbedtls_x509_crt_free(&sc->cert);
		mbedtls_pk_free(&sc->key);
		free(sc);
	}
}

// Takes a hold on the shared server configuration, made by the first: false (with no hold) if it can't be.

static bool server_hold(void)
{
	if (!tls_start())
		return false;

	bool ok = true;
	SERVER_LOCK();

	if (!g_server_holds) {
		mbedtls_ssl_config_init(&g_server_conf);

		if (mbedtls_ssl_config_defaults(&g_server_conf, MBEDTLS_SSL_IS_SERVER,
			MBEDTLS_SSL_TRANSPORT_STREAM, MBEDTLS_SSL_PRESET_DEFAULT)) {
			mbedtls_ssl_config_free(&g_server_conf);
			ok = false;
		} else {
			conf_rng(&g_server_conf);
			mbedtls_ssl_conf_sni(&g_server_conf, server_sni, NULL);
		}
	}

	if (ok)
		g_server_holds++;

	SERVER_UNLOCK();
	return ok;
}

void tls_server_release(void)
{
	SERVER_LOCK();

	if (g_server_holds && !--g_server_holds)
		server_free();

	SERVER_UNLOCK();
}

bool tls_server_setup(const char *keyfile, const char *certfile, const char **reason)
{
	*reason = "key_load_failed";

	if (!server_hold())
		return false;

	if (!certfile)
		certfile = keyfile;

	server_cert *sc = calloc(1, sizeof(server_cert));

	if (!sc) {
		tls_server_release();
		return false;
	}

	mbedtls_x509_crt_init(&sc->cert);
	mbedtls_pk_init(&sc->key);
	int ret = parse_keyfile(&sc->key, keyfile);

	// Nothing printed: the caller raises an error naming the file.

	if (ret) {
	} else if ((ret = mbedtls_x509_crt_parse_file(&sc->cert, certfile)) < 0) {
		*reason = "certificate_load_failed";
	} else {
		SERVER_LOCK();
		ret = mbedtls_ssl_conf_own_cert(&g_server_conf, &sc->cert, &sc->key);

		if (!ret) {
			sc->next = g_server_certs;
			g_server_certs = sc;
		}

		SERVER_UNLOCK();

		if (ret)
			*reason = "certificate_load_failed";
	}

	if (ret) {
		mbedtls_x509_crt_free(&sc->cert);
		mbedtls_pk_free(&sc->key);
		free(sc);
		tls_server_release();
		return false;
	}

	*reason = NULL;
	return true;
}

tls_conn *tls_accept_start(intptr_t sock)
{
	if (!server_hold())
		return NULL;

	tls_conn *c = new_conn(sock, true);

	if (!c) {
		tls_server_release();
		return NULL;
	}

	mbedtls_ssl_set_bio(&c->ssl, c, bio_send, bio_recv, NULL);

	if (mbedtls_ssl_setup(&c->ssl, &g_server_conf)) {
		tls_close(c);
		return NULL;
	}

	return c;
}

// A client that refuses the certificate is no error of ours to print: the handshake just fails.

int tls_handshake(tls_conn *c)
{
	int ret = handshake(c);

	if (!ret)
		return 1;

	if (ret == MBEDTLS_ERR_SSL_WANT_READ)
		return TLS_WANT_READ;

	if (ret == MBEDTLS_ERR_SSL_WANT_WRITE)
		return TLS_WANT_WRITE;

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

#if defined(_WIN32)
static void add_root(void *arg, const unsigned char *der, size_t len)
{
	mbedtls_x509_crt_parse_der((mbedtls_x509_crt*)arg, der, len);	// one it can't read is skipped
}
#endif

// What the system trusts: Windows' store, else the first CA bundle found where OpenSSL builds usually look for
// one (SSL_CERT_FILE and SSL_CERT_DIR first, as OpenSSL reads them, then the build's TLS_CA_FILE), else a
// directory of certificates. On macOS Homebrew's bundle comes first: the system's own file isn't kept current.

static bool system_roots(mbedtls_x509_crt *ca)
{
#if defined(_WIN32)
	tls_windows_roots(add_root, ca);
#else
	static const char *files[] = {
#ifdef TLS_CA_FILE
		TLS_CA_FILE,
#endif
#if defined(__APPLE__) || defined(__COSMOPOLITAN__)	// a cosmo binary may be running on macOS, whose own is stale
		"/opt/homebrew/etc/ca-certificates/cert.pem",
		"/usr/local/etc/ca-certificates/cert.pem",
#endif
		"/etc/ssl/certs/ca-certificates.crt",				// Debian, Ubuntu, Arch, Gentoo
		"/etc/pki/tls/certs/ca-bundle.crt",					// Fedora, RHEL
		"/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem",	// CentOS, RHEL 7
		"/etc/ssl/ca-bundle.pem",							// openSUSE
		"/etc/ssl/cert.pem",								// macOS, Alpine, OpenBSD, FreeBSD
		"/usr/local/etc/ssl/cert.pem",						// FreeBSD ports
		"/usr/local/share/certs/ca-root-nss.crt",			// FreeBSD
		NULL
	};

	const char *file = getenv("SSL_CERT_FILE");

	if (file && (mbedtls_x509_crt_parse_file(ca, file) >= 0) && ca->version)
		return true;

	const char *dir = getenv("SSL_CERT_DIR");

	if (dir && (mbedtls_x509_crt_parse_path(ca, dir) >= 0) && ca->version)
		return true;

	for (int i = 0; files[i]; i++) {
		if ((mbedtls_x509_crt_parse_file(ca, files[i]) >= 0) && ca->version)
			return true;
	}

	mbedtls_x509_crt_parse_path(ca, "/etc/ssl/certs");
#endif

	return ca->version != 0;		// at least one certificate read
}

static bool is_ip_address(const char *s)
{
	if (strchr(s, ':'))
		return true;				// IPv6: a host name has no colon

	return strspn(s, "0123456789.") == strlen(s);
}

tls_conn *tls_connect_start(intptr_t sock, const char *hostname, bool verify, const char *cafile, const char **reason)
{
	*reason = "handshake_failed";

	if (!tls_start())
		return NULL;

	tls_conn *c = new_conn(sock, false);

	if (!c)
		return NULL;

	if (mbedtls_ssl_config_defaults(&c->conf, MBEDTLS_SSL_IS_CLIENT,
		MBEDTLS_SSL_TRANSPORT_STREAM, MBEDTLS_SSL_PRESET_DEFAULT)) {
		free_conn(c);
		return NULL;
	}

	conf_rng(&c->conf);

	if (verify) {
		if (cafile ? ((mbedtls_x509_crt_parse_file(&c->ca, cafile) < 0) || !c->ca.version) : !system_roots(&c->ca)) {
			free_conn(c);
			*reason = "cacert_load_failed";
			return NULL;
		}

		mbedtls_ssl_conf_ca_chain(&c->conf, &c->ca, NULL);
		mbedtls_ssl_conf_authmode(&c->conf, MBEDTLS_SSL_VERIFY_REQUIRED);
	} else
		mbedtls_ssl_conf_authmode(&c->conf, MBEDTLS_SSL_VERIFY_NONE);

	// The name checked and sent as SNI: mbed TLS checks an address against the certificate's IP addresses.

	if (mbedtls_ssl_setup(&c->ssl, &c->conf) || mbedtls_ssl_set_hostname(&c->ssl, hostname)) {
		free_conn(c);
		return NULL;
	}

	mbedtls_ssl_set_bio(&c->ssl, c, bio_send, bio_recv, NULL);
	c->verify = verify;
	c->is_ip = is_ip_address(hostname);
	*reason = NULL;
	return c;
}

const char *tls_connect_failed(tls_conn *c)
{
	uint32_t flags = mbedtls_ssl_get_verify_result(&c->ssl);

	// A certificate that fails for any other reason fails for that, as OpenSSL checks the name last.
	if ((flags == MBEDTLS_X509_BADCERT_CN_MISMATCH) && c->verify)
		return c->is_ip ? "ip_address_mismatch" : "hostname_mismatch";

	if (flags && (flags != (uint32_t)-1) && c->verify)
		return "certificate_verify_failed";

	return "handshake_failed";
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
	for (;;) {
		c->eintr = false;
		int n = mbedtls_ssl_read(&c->ssl, dst, len);

		if (n > 0)
			return n;

		if ((n == MBEDTLS_ERR_SSL_WANT_READ) || (n == MBEDTLS_ERR_SSL_WANT_WRITE)) {
			if (c->eintr) {
				errno = EINTR;
				return -1;
			}

			return n == MBEDTLS_ERR_SSL_WANT_READ ? TLS_WANT_READ : TLS_WANT_WRITE;
		}

#ifdef MBEDTLS_ERR_SSL_RECEIVED_NEW_SESSION_TICKET
		if (n == MBEDTLS_ERR_SSL_RECEIVED_NEW_SESSION_TICKET)
			continue;				// TLS 1.3 sends one after the handshake: not data
#endif

		return 0;
	}
}

int tls_write(tls_conn *c, const void *src, int len)
{
	c->eintr = false;
	int n = mbedtls_ssl_write(&c->ssl, src, len);

	if (n > 0)
		return n;

	if ((n == MBEDTLS_ERR_SSL_WANT_READ) || (n == MBEDTLS_ERR_SSL_WANT_WRITE))
		return n == MBEDTLS_ERR_SSL_WANT_READ ? TLS_WANT_READ : TLS_WANT_WRITE;

	return 0;
}

const char *tls_servername(tls_conn *c)
{
	return c->servername;
}

void tls_close(tls_conn *c)
{
	bool is_server = c->is_server;

	if (c->handshaken)
		mbedtls_ssl_close_notify(&c->ssl);

	free_conn(c);

	if (is_server)
		tls_server_release();
}

// Hashes and HMACs through PSA, where 4.x keeps them. An empty HMAC key is given as one zero byte, which PSA
// accepts where it refuses none, and which HMAC pads to the same block of zeros.

static psa_algorithm_t hash_alg(enum tls_hash algo)
{
	switch (algo) {
	case TLS_SHA256: return PSA_ALG_SHA_256;
	case TLS_SHA384: return PSA_ALG_SHA_384;
	case TLS_SHA512: return PSA_ALG_SHA_512;
	case TLS_SHA1: return PSA_ALG_SHA_1;
	case TLS_SHA224: return PSA_ALG_SHA_224;
	case TLS_MD5: return PSA_ALG_MD5;
	case TLS_RIPEMD160: return PSA_ALG_RIPEMD160;
	case TLS_SHA3_224: return PSA_ALG_SHA3_224;
	case TLS_SHA3_256: return PSA_ALG_SHA3_256;
	case TLS_SHA3_384: return PSA_ALG_SHA3_384;
	case TLS_SHA3_512: return PSA_ALG_SHA3_512;
	default: return PSA_ALG_NONE;		// SHA-512/256 and BLAKE2, which mbed TLS lacks
	}
}

size_t tls_hash(enum tls_hash algo, const void *key, size_t keylen, const void *data, size_t len, unsigned char *out)
{
	psa_algorithm_t alg = hash_alg(algo);
	size_t n = 0;

	if ((alg == PSA_ALG_NONE) || !tls_start())
		return 0;

	if (!key)
		return psa_hash_compute(alg, data, len, out, TLS_HASH_MAX, &n) == PSA_SUCCESS ? n : 0;

	static const unsigned char zero = 0;
	psa_key_attributes_t attr = PSA_KEY_ATTRIBUTES_INIT;
	psa_set_key_type(&attr, PSA_KEY_TYPE_HMAC);
	psa_set_key_usage_flags(&attr, PSA_KEY_USAGE_SIGN_MESSAGE);
	psa_set_key_algorithm(&attr, PSA_ALG_HMAC(alg));
	mbedtls_svc_key_id_t id;

	if (psa_import_key(&attr, keylen ? key : &zero, keylen ? keylen : 1, &id) != PSA_SUCCESS)
		return 0;

	psa_status_t st = psa_mac_compute(id, PSA_ALG_HMAC(alg), data, len, out, TLS_HASH_MAX, &n);
	psa_destroy_key(id);
	return st == PSA_SUCCESS ? n : 0;
}

struct tls_hash_ctx_ {
	psa_hash_operation_t op;
};

tls_hash_ctx *tls_hash_new(enum tls_hash algo)
{
	psa_algorithm_t alg = hash_alg(algo);

	if ((alg == PSA_ALG_NONE) || !tls_start())
		return NULL;

	tls_hash_ctx *c = calloc(1, sizeof(*c));

	if (!c)
		return NULL;

	c->op = psa_hash_operation_init();

	if (psa_hash_setup(&c->op, alg) != PSA_SUCCESS) {
		tls_hash_free(c);
		return NULL;
	}

	return c;
}

bool tls_hash_update(tls_hash_ctx *c, const void *data, size_t len)
{
	return !len || (psa_hash_update(&c->op, data, len) == PSA_SUCCESS);
}

tls_hash_ctx *tls_hash_copy(const tls_hash_ctx *c)
{
	tls_hash_ctx *c2 = calloc(1, sizeof(*c2));

	if (!c2)
		return NULL;

	c2->op = psa_hash_operation_init();

	if (psa_hash_clone(&c->op, &c2->op) != PSA_SUCCESS) {
		tls_hash_free(c2);
		return NULL;
	}

	return c2;
}

size_t tls_hash_final(tls_hash_ctx *c, unsigned char *out)
{
	size_t n = 0;
	return psa_hash_finish(&c->op, out, TLS_HASH_MAX, &n) == PSA_SUCCESS ? n : 0;
}

void tls_hash_free(tls_hash_ctx *c)
{
	if (!c)
		return;

	psa_hash_abort(&c->op);
	free(c);
}

bool tls_pbkdf2(enum tls_hash algo, const void *pw, size_t pwlen, const void *salt, size_t saltlen, unsigned iterations, unsigned char *out, size_t len)
{
	psa_algorithm_t alg = hash_alg(algo);

	if ((alg == PSA_ALG_NONE) || !tls_start())
		return false;

	psa_key_derivation_operation_t op = PSA_KEY_DERIVATION_OPERATION_INIT;
	bool ok = (psa_key_derivation_setup(&op, PSA_ALG_PBKDF2_HMAC(alg)) == PSA_SUCCESS)
		&& (psa_key_derivation_input_integer(&op, PSA_KEY_DERIVATION_INPUT_COST, iterations) == PSA_SUCCESS)
		&& (psa_key_derivation_input_bytes(&op, PSA_KEY_DERIVATION_INPUT_SALT, salt, saltlen) == PSA_SUCCESS)
		&& (psa_key_derivation_input_bytes(&op, PSA_KEY_DERIVATION_INPUT_PASSWORD, pw, pwlen) == PSA_SUCCESS)
		&& (psa_key_derivation_output_bytes(&op, out, len) == PSA_SUCCESS);
	psa_key_derivation_abort(&op);

	// 3.6 builds PSA's PBKDF2 only when configured through PSA, which isn't the default; its PKCS#5 module has it.

#if (MBEDTLS_VERSION_MAJOR == 3) && defined(MBEDTLS_PKCS5_C)
	if (!ok)
		ok = !mbedtls_pkcs5_pbkdf2_hmac_ext(mbedtls_md_type_from_psa_alg(alg), pw, pwlen, salt, saltlen, iterations,
			(uint32_t)len, out);
#endif

	return ok;
}

// The ciphers PSA offers, by OpenSSL's names. Block ciphers run unpadded, padding done here, as PSA has no PKCS#7
// for ECB.

static const struct {
	const char *name;
	psa_key_type_t type;
	size_t keylen, ivlen, block;
	psa_algorithm_t alg;
	bool aead;
} g_ciphers[] = {
	{"aes-128-ecb", PSA_KEY_TYPE_AES, 16, 0, 16, PSA_ALG_ECB_NO_PADDING, false},
	{"aes-192-ecb", PSA_KEY_TYPE_AES, 24, 0, 16, PSA_ALG_ECB_NO_PADDING, false},
	{"aes-256-ecb", PSA_KEY_TYPE_AES, 32, 0, 16, PSA_ALG_ECB_NO_PADDING, false},
	{"aes-128-cbc", PSA_KEY_TYPE_AES, 16, 16, 16, PSA_ALG_CBC_NO_PADDING, false},
	{"aes-192-cbc", PSA_KEY_TYPE_AES, 24, 16, 16, PSA_ALG_CBC_NO_PADDING, false},
	{"aes-256-cbc", PSA_KEY_TYPE_AES, 32, 16, 16, PSA_ALG_CBC_NO_PADDING, false},
	{"aes-128-ctr", PSA_KEY_TYPE_AES, 16, 16, 1, PSA_ALG_CTR, false},
	{"aes-192-ctr", PSA_KEY_TYPE_AES, 24, 16, 1, PSA_ALG_CTR, false},
	{"aes-256-ctr", PSA_KEY_TYPE_AES, 32, 16, 1, PSA_ALG_CTR, false},
	{"aes-128-gcm", PSA_KEY_TYPE_AES, 16, 12, 1, PSA_ALG_GCM, true},
	{"aes-192-gcm", PSA_KEY_TYPE_AES, 24, 12, 1, PSA_ALG_GCM, true},
	{"aes-256-gcm", PSA_KEY_TYPE_AES, 32, 12, 1, PSA_ALG_GCM, true},
	{"chacha20-poly1305", PSA_KEY_TYPE_CHACHA20, 32, 12, 1, PSA_ALG_CHACHA20_POLY1305, true},
};

static int crypt_key(psa_key_type_t type, size_t keylen, psa_algorithm_t alg, const unsigned char *key, mbedtls_svc_key_id_t *id)
{
	psa_key_attributes_t attr = PSA_KEY_ATTRIBUTES_INIT;
	psa_set_key_type(&attr, type);
	psa_set_key_bits(&attr, keylen * 8);
	psa_set_key_usage_flags(&attr, PSA_KEY_USAGE_ENCRYPT | PSA_KEY_USAGE_DECRYPT);
	psa_set_key_algorithm(&attr, alg);
	return psa_import_key(&attr, key, keylen, id) == PSA_SUCCESS ? TLS_CRYPT_OK : TLS_CRYPT_ERROR;
}

// GCM takes a tag of 4, 8 or 12 to 16 bytes and any IV length; ChaCha20-Poly1305 a tag of 16 and an IV of 12.

static int crypt_aead(int c, bool enc, const unsigned char *key, const unsigned char *iv, size_t ivlen, const unsigned char *aad, size_t aadlen, const unsigned char *in, size_t len, unsigned char *out, size_t *outlen, unsigned char *tag, size_t taglen)
{
	bool gcm = g_ciphers[c].alg == PSA_ALG_GCM;

	if (gcm ? !ivlen : (ivlen != 12))
		return TLS_CRYPT_IV;

	if (gcm ? ((taglen != 4) && (taglen != 8) && ((taglen < 12) || (taglen > 16))) : (taglen != 16))
		return TLS_CRYPT_TAG;

	psa_algorithm_t alg = PSA_ALG_AEAD_WITH_SHORTENED_TAG(g_ciphers[c].alg, taglen);
	mbedtls_svc_key_id_t id;
	unsigned char *buf = malloc(len + taglen + 1);

	if (!buf)
		return TLS_CRYPT_ERROR;

	int rc = crypt_key(g_ciphers[c].type, g_ciphers[c].keylen, alg, key, &id);
	bool have_key = rc == TLS_CRYPT_OK;
	size_t n = 0;

	if ((rc == TLS_CRYPT_OK) && enc) {
		if ((psa_aead_encrypt(id, alg, iv, ivlen, aad, aadlen, in, len, buf, len + taglen, &n) != PSA_SUCCESS)
			|| (n != len + taglen))
			rc = TLS_CRYPT_ERROR;
		else {
			memcpy(out, buf, len);
			memcpy(tag, buf + len, taglen);
			*outlen = len;
		}
	} else if (rc == TLS_CRYPT_OK) {
		memcpy(buf, in, len);
		memcpy(buf + len, tag, taglen);
		psa_status_t st = psa_aead_decrypt(id, alg, iv, ivlen, aad, aadlen, buf, len + taglen, out, len + 1, &n);

		if (st == PSA_ERROR_INVALID_SIGNATURE)
			rc = TLS_CRYPT_FAILED;
		else if (st != PSA_SUCCESS)
			rc = TLS_CRYPT_ERROR;
		else
			*outlen = n;
	}

	if (have_key)
		psa_destroy_key(id);

	mbedtls_platform_zeroize(buf, len + taglen);
	free(buf);
	return rc;
}

// A name in any case, as OpenSSL takes them.

static bool same_name(const char *a, const char *b)
{
	while (*a && (tolower((unsigned char)*a) == tolower((unsigned char)*b)))
		a++, b++;

	return !*a && !*b;
}

int tls_cipher_aead(const char *name)
{
	for (size_t c = 0; c < sizeof(g_ciphers)/sizeof(*g_ciphers); c++) {
		if (same_name(g_ciphers[c].name, name))
			return g_ciphers[c].aead;
	}

	return -1;
}

int tls_crypt(const char *name, bool enc, const unsigned char *key, size_t keylen, const unsigned char *iv, size_t ivlen, const unsigned char *aad, size_t aadlen, bool padding, const unsigned char *in, size_t len, unsigned char *out, size_t *outlen, unsigned char *tag, size_t taglen)
{
	int c = 0, nciphers = sizeof(g_ciphers)/sizeof(*g_ciphers);

	while ((c < nciphers) && !same_name(g_ciphers[c].name, name))
		c++;

	*outlen = 0;

	if (c == nciphers)
		return TLS_CRYPT_CIPHER;

	if (g_ciphers[c].aead != (tag != NULL))
		return g_ciphers[c].aead ? TLS_CRYPT_NO_TAG : TLS_CRYPT_TAG;

	if (keylen != g_ciphers[c].keylen)
		return TLS_CRYPT_KEY;

	if (!tls_start())
		return TLS_CRYPT_ERROR;

	if (g_ciphers[c].aead)
		return crypt_aead(c, enc, key, iv, ivlen, aad, aadlen, in, len, out, outlen, tag, taglen);

	size_t block = g_ciphers[c].block, pad = 0;
	padding = padding && (block > 1);

	if (g_ciphers[c].ivlen && (ivlen != g_ciphers[c].ivlen))
		return TLS_CRYPT_IV;

	if (!padding && (len % block))
		return enc ? TLS_CRYPT_LENGTH : TLS_CRYPT_FAILED;

	if (padding && !enc && (!len || (len % block)))
		return TLS_CRYPT_FAILED;

	if (padding && enc)
		pad = block - (len % block);

	unsigned char *buf = malloc(len + pad + 1);

	if (!buf)
		return TLS_CRYPT_ERROR;

	memcpy(buf, in, len);
	memset(buf + len, (int)pad, pad);
	mbedtls_svc_key_id_t id;
	int rc = crypt_key(g_ciphers[c].type, keylen, g_ciphers[c].alg, key, &id);

	if (rc == TLS_CRYPT_OK) {
		psa_cipher_operation_t op = PSA_CIPHER_OPERATION_INIT;
		size_t n = 0, last = 0;
		bool ok = (enc ? psa_cipher_encrypt_setup(&op, id, g_ciphers[c].alg)
			: psa_cipher_decrypt_setup(&op, id, g_ciphers[c].alg)) == PSA_SUCCESS;
		ok = ok && (!g_ciphers[c].ivlen || (psa_cipher_set_iv(&op, iv, ivlen) == PSA_SUCCESS));
		ok = ok && (psa_cipher_update(&op, buf, len + pad, out, len + pad + block, &n) == PSA_SUCCESS);
		ok = ok && (psa_cipher_finish(&op, out + n, len + pad + block - n, &last) == PSA_SUCCESS);
		psa_cipher_abort(&op);
		psa_destroy_key(id);
		n += last;

		if (!ok)
			rc = TLS_CRYPT_ERROR;
		else if (padding && !enc) {
			size_t p = out[n-1];
			unsigned char bad = (p < 1) || (p > block);

			for (size_t i = 0; !bad && (i < p); i++)
				bad |= out[n-1-i] != p;

			if (bad)
				rc = TLS_CRYPT_FAILED;
			else
				*outlen = n - p;
		} else
			*outlen = n;
	}

	mbedtls_platform_zeroize(buf, len + pad);
	free(buf);
	return rc;
}

// mbed TLS has no Ed25519.

int tls_ed25519_public(const unsigned char *seed, unsigned char *pub)
{
	(void)seed, (void)pub;
	return -1;
}

int tls_ed25519_sign(const unsigned char *seed, const void *data, size_t len, unsigned char *sig)
{
	(void)seed, (void)data, (void)len, (void)sig;
	return -1;
}

int tls_ed25519_verify(const unsigned char *pub, const void *data, size_t len, const unsigned char *sig)
{
	(void)pub, (void)data, (void)len, (void)sig;
	return -1;
}

// X25519 as an ECDH on Montgomery's curve, which clamps the scalar as RFC 7748 does.

int tls_x25519(const unsigned char *scalar, const unsigned char *point, unsigned char *out)
{
	if (!tls_start())
		return -1;

	psa_key_attributes_t attr = PSA_KEY_ATTRIBUTES_INIT;
	psa_set_key_type(&attr, PSA_KEY_TYPE_ECC_KEY_PAIR(PSA_ECC_FAMILY_MONTGOMERY));
	psa_set_key_bits(&attr, 255);
	psa_set_key_usage_flags(&attr, PSA_KEY_USAGE_DERIVE);
	psa_set_key_algorithm(&attr, PSA_ALG_ECDH);
	mbedtls_svc_key_id_t id;
	psa_status_t st = psa_import_key(&attr, scalar, 32, &id);

	if (st != PSA_SUCCESS)
		return st == PSA_ERROR_NOT_SUPPORTED ? -1 : 0;

	size_t n = 0;
	st = psa_raw_key_agreement(PSA_ALG_ECDH, id, point, 32, out, 32, &n);
	psa_destroy_key(id);

	if (st == PSA_ERROR_NOT_SUPPORTED)
		return -1;

	unsigned char any = 0;

	for (int i = 0; (st == PSA_SUCCESS) && (i < 32); i++)
		any |= out[i];

	return (st == PSA_SUCCESS) && (n == 32) && any ? 1 : 0;
}

// ECDSA, through PSA. A signature is DER outside, r and s inside.

static const struct { const char *name; size_t bits; } g_curves[] = {
	{"prime256v1", 256}, {"secp384r1", 384}, {"secp521r1", 521}, {NULL, 0}
};

static size_t curve_bits(const char *curve)
{
	for (int i = 0; g_curves[i].name; i++) {
		if (!strcmp(g_curves[i].name, curve))
			return g_curves[i].bits;
	}

	return 0;
}

static const char *bits_curve(size_t bits)
{
	for (int i = 0; g_curves[i].name; i++) {
		if (g_curves[i].bits == bits)
			return g_curves[i].name;
	}

	return NULL;
}

static bool ec_import(size_t bits, bool private, const unsigned char *k, size_t klen, psa_key_usage_t usage, mbedtls_svc_key_id_t *id)
{
	psa_key_attributes_t attr = PSA_KEY_ATTRIBUTES_INIT;
	psa_set_key_type(&attr, private ? PSA_KEY_TYPE_ECC_KEY_PAIR(PSA_ECC_FAMILY_SECP_R1) : PSA_KEY_TYPE_ECC_PUBLIC_KEY(PSA_ECC_FAMILY_SECP_R1));
	psa_set_key_bits(&attr, bits);
	psa_set_key_usage_flags(&attr, usage);
	psa_set_key_algorithm(&attr, PSA_ALG_ECDSA_ANY);
	return psa_import_key(&attr, k, klen, id) == PSA_SUCCESS;
}

size_t tls_ecdsa_sign(const char *curve, const unsigned char *priv, size_t privlen, const void *data, size_t len, unsigned char *sig)
{
	size_t bits = curve_bits(curve), rawlen = 0, n = 0;
	unsigned char raw[2*TLS_EC_SCALAR_MAX];
	mbedtls_svc_key_id_t id;

	if (!bits || !tls_start() || !ec_import(bits, true, priv, privlen, PSA_KEY_USAGE_SIGN_HASH, &id))
		return 0;

	if (psa_sign_hash(id, PSA_ALG_ECDSA_ANY, data, len, raw, sizeof(raw), &rawlen) != PSA_SUCCESS
		|| mbedtls_ecdsa_raw_to_der(bits, raw, rawlen, sig, TLS_ECDSA_SIG_MAX, &n))
		n = 0;

	psa_destroy_key(id);
	return n;
}

int tls_ecdsa_verify(const char *curve, const unsigned char *pub, size_t publen, const void *data, size_t len, const unsigned char *sig, size_t siglen)
{
	size_t bits = curve_bits(curve), rawlen = 0;
	unsigned char raw[2*TLS_EC_SCALAR_MAX];
	mbedtls_svc_key_id_t id;

	if (!bits || !tls_start() || !ec_import(bits, false, pub, publen, PSA_KEY_USAGE_VERIFY_HASH, &id))
		return -1;

	int ok = 0;
	unsigned char der[TLS_ECDSA_SIG_MAX];
	size_t derlen = 0;

	// DER as OpenSSL takes it: one that mbed TLS reads but doesn't write back the same is refused
	if (!mbedtls_ecdsa_der_to_raw(bits, sig, siglen, raw, sizeof(raw), &rawlen)
		&& !mbedtls_ecdsa_raw_to_der(bits, raw, rawlen, der, sizeof(der), &derlen)
		&& (derlen == siglen) && !memcmp(der, sig, siglen)) {
		psa_status_t st = psa_verify_hash(id, PSA_ALG_ECDSA_ANY, data, len, raw, rawlen);
		ok = st == PSA_SUCCESS ? 1 : st == PSA_ERROR_INVALID_SIGNATURE ? 0 : -1;
	}

	psa_destroy_key(id);
	return ok;
}

bool tls_ecdsa_data_ok(const char *curve, const void *data, size_t len)
{
	(void)curve, (void)data, (void)len;
	return true;
}

// RSA, through PSA, whose own form for a key is PKCS#1 DER.

static bool rsa_import(psa_algorithm_t alg, bool private, psa_key_usage_t usage, const unsigned char *k, size_t klen, mbedtls_svc_key_id_t *id)
{
	psa_key_attributes_t attr = PSA_KEY_ATTRIBUTES_INIT;
	psa_set_key_type(&attr, private ? PSA_KEY_TYPE_RSA_KEY_PAIR : PSA_KEY_TYPE_RSA_PUBLIC_KEY);
	psa_set_key_usage_flags(&attr, usage);
	psa_set_key_algorithm(&attr, alg);
	return psa_import_key(&attr, k, klen, id) == PSA_SUCCESS;
}

int tls_rsa_sign(enum tls_hash algo, const unsigned char *key, size_t keylen, const void *digest, size_t len, unsigned char *sig)
{
	unsigned char tmp[TLS_HASH_MAX];
	mbedtls_svc_key_id_t id;
	size_t n = 0;

	if (!tls_hash(algo, NULL, 0, "", 0, tmp))
		return -1;

	psa_algorithm_t alg = PSA_ALG_RSA_PKCS1V15_SIGN(hash_alg(algo));

	if (!rsa_import(alg, true, PSA_KEY_USAGE_SIGN_HASH, key, keylen, &id))
		return 0;

	if (psa_sign_hash(id, alg, digest, len, sig, TLS_RSA_MAX, &n) != PSA_SUCCESS)
		n = 0;

	psa_destroy_key(id);
	return (int)n;
}

int tls_rsa_verify(enum tls_hash algo, const unsigned char *key, size_t keylen, const void *digest, size_t len, const unsigned char *sig, size_t siglen)
{
	psa_algorithm_t alg = PSA_ALG_RSA_PKCS1V15_SIGN(hash_alg(algo));
	mbedtls_svc_key_id_t id;

	if (!tls_start() || !rsa_import(alg, false, PSA_KEY_USAGE_VERIFY_HASH, key, keylen, &id))
		return -1;

	int ok = psa_verify_hash(id, alg, digest, len, sig, siglen) == PSA_SUCCESS ? 1 : 0;
	psa_destroy_key(id);
	return ok;
}

// PSA has no RSA without padding.

int tls_rsa_crypt(enum tls_rsa_op op, enum tls_rsa_padding padding, const unsigned char *key, size_t keylen, const unsigned char *in, size_t len, unsigned char *out, size_t *outlen)
{
	const bool sign = op == TLS_RSA_PRIVATE_ENCRYPT, encrypt = op == TLS_RSA_PUBLIC_ENCRYPT;
	mbedtls_svc_key_id_t id;
	*outlen = 0;

	if ((padding == TLS_RSA_NONE) || (sign && (padding == TLS_RSA_OAEP)))
		return -1;

	psa_algorithm_t alg = sign ? PSA_ALG_RSA_PKCS1V15_SIGN_RAW
		: padding == TLS_RSA_OAEP ? PSA_ALG_RSA_OAEP(PSA_ALG_SHA_1) : PSA_ALG_RSA_PKCS1V15_CRYPT;

	if (!tls_start() || !rsa_import(alg, !encrypt, sign ? PSA_KEY_USAGE_SIGN_HASH : encrypt ? PSA_KEY_USAGE_ENCRYPT : PSA_KEY_USAGE_DECRYPT, key, keylen, &id))
		return -2;

	const psa_status_t st = sign ? psa_sign_hash(id, alg, in, len, out, TLS_RSA_MAX, outlen)
		: encrypt ? psa_asymmetric_encrypt(id, alg, in, len, NULL, 0, out, TLS_RSA_MAX, outlen)
		: psa_asymmetric_decrypt(id, alg, in, len, NULL, 0, out, TLS_RSA_MAX, outlen);

	psa_destroy_key(id);
	return st == PSA_SUCCESS;
}

void tls_cleanse(void *p, size_t n)
{
	mbedtls_platform_zeroize(p, n);
}

// A PEM key is parsed with its terminating NUL counted, as mbed TLS asks.

int tls_load_ec_key(const void *data, size_t len, const char *password, bool private, const char **curve, unsigned char *priv, size_t *privlen, unsigned char *pub, size_t *publen, const char **kind, unsigned char *rsa, size_t *rsalen)
{
	*curve = *kind = NULL;

	if (!tls_start())
		return -1;

	unsigned char *buf = malloc(len + 1);

	if (!buf)
		return -1;

	memcpy(buf, data, len);
	buf[len] = '\0';
	size_t n = strstr((char*)buf, "-----BEGIN ") ? len + 1 : len;
	const unsigned char *pw = (const unsigned char*)(password ? password : "");
	mbedtls_pk_context pk;
	mbedtls_pk_init(&pk);
	int r;

	if (private)
#if MBEDTLS_VERSION_MAJOR < 4
		r = mbedtls_pk_parse_key(&pk, buf, n, pw, strlen((const char*)pw), mbedtls_psa_get_random, MBEDTLS_PSA_RANDOM_STATE);
#else
		r = mbedtls_pk_parse_key(&pk, buf, n, pw, strlen((const char*)pw));
#endif
	else
		r = mbedtls_pk_parse_public_key(&pk, buf, n);

	mbedtls_platform_zeroize(buf, len);
	free(buf);

	if (r) {
		mbedtls_pk_free(&pk);
		return -1;
	}

	psa_key_attributes_t attr = PSA_KEY_ATTRIBUTES_INIT;
	int ok = 0;

	if (mbedtls_pk_get_psa_attributes(&pk, private ? PSA_KEY_USAGE_SIGN_HASH : PSA_KEY_USAGE_VERIFY_HASH, &attr)) {
		*kind = "unknown";
	} else {
		psa_key_type_t t = psa_get_key_type(&attr);
		size_t bits = psa_get_key_bits(&attr);

		if (PSA_KEY_TYPE_IS_ECC(t) && (PSA_KEY_TYPE_ECC_GET_FAMILY(t) == PSA_ECC_FAMILY_SECP_R1) && bits_curve(bits)) {
			mbedtls_svc_key_id_t id;
			psa_set_key_usage_flags(&attr, psa_get_key_usage_flags(&attr) | PSA_KEY_USAGE_EXPORT);

			if (!mbedtls_pk_import_into_psa(&pk, &attr, &id)) {
				ok = psa_export_public_key(id, pub, TLS_EC_POINT_MAX, publen) == PSA_SUCCESS;

				if (ok && private)
					ok = psa_export_key(id, priv, TLS_EC_SCALAR_MAX, privlen) == PSA_SUCCESS;
				else
					*privlen = 0;

				psa_destroy_key(id);
			}

			if (!ok) {
				psa_reset_key_attributes(&attr);
				mbedtls_pk_free(&pk);
				return -1;
			}

			*curve = bits_curve(bits);
		} else if (PSA_KEY_TYPE_IS_ECC(t)) {
			*kind = (PSA_KEY_TYPE_ECC_GET_FAMILY(t) == PSA_ECC_FAMILY_MONTGOMERY) ? "x25519"
				: (PSA_KEY_TYPE_ECC_GET_FAMILY(t) == PSA_ECC_FAMILY_TWISTED_EDWARDS) ? "ed25519" : "ec";
		} else if (PSA_KEY_TYPE_IS_RSA(t)) {
			mbedtls_svc_key_id_t id;
			*kind = "rsa";
			psa_set_key_usage_flags(&attr, psa_get_key_usage_flags(&attr) | PSA_KEY_USAGE_EXPORT);

			if (!mbedtls_pk_import_into_psa(&pk, &attr, &id)) {		// not one longer than PSA takes
				if ((private ? psa_export_key(id, rsa, TLS_RSA_DER_MAX, rsalen)
					: psa_export_public_key(id, rsa, TLS_RSA_DER_MAX, rsalen)) == PSA_SUCCESS)
					ok = 3;

				psa_destroy_key(id);
			}
		} else if (PSA_KEY_TYPE_IS_DH(t)) {
			*kind = "dh";
		} else {
			*kind = "unknown";
		}
	}

	psa_reset_key_attributes(&attr);
	mbedtls_pk_free(&pk);
	return ok;
}
