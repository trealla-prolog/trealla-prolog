// TLS through mbed TLS: 4.x, and 3.6 LTS with the random generator handed over that 4.x keeps to itself.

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

tls_conn *tls_connect(intptr_t sock, const char *hostname, bool verify, const char *cafile, const char **reason)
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

	if (handshake(c)) {
		uint32_t flags = mbedtls_ssl_get_verify_result(&c->ssl);

		// A certificate that fails for any other reason fails for that, as OpenSSL checks the name last.
		if ((flags == MBEDTLS_X509_BADCERT_CN_MISMATCH) && verify)
			*reason = is_ip_address(hostname) ? "ip_address_mismatch" : "hostname_mismatch";
		else if (flags && (flags != (uint32_t)-1) && verify)
			*reason = "certificate_verify_failed";

		free_conn(c);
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

size_t tls_hash(enum tls_hash algo, const void *key, size_t keylen, const void *data, size_t len, unsigned char *out)
{
	if (!tls_start())
		return 0;

	psa_algorithm_t alg = algo == TLS_SHA512 ? PSA_ALG_SHA_512 : algo == TLS_SHA384 ? PSA_ALG_SHA_384 : PSA_ALG_SHA_256;
	size_t n = 0;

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

void tls_cleanse(void *p, size_t n)
{
	mbedtls_platform_zeroize(p, n);
}

// A PEM key is parsed with its terminating NUL counted, as mbed TLS asks.

int tls_load_ec_key(const void *data, size_t len, const char *password, bool private, const char **curve, unsigned char *priv, size_t *privlen, unsigned char *pub, size_t *publen, const char **kind)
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
			*kind = "rsa";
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
