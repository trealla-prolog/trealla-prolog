#include <ctype.h>
#include <errno.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

// Cosmopolitan produces one binary that runs both hosted (Linux/Mac/Windows,
// with a real network stack) and booted directly with no OS at all - and
// IsMetal() is how it tells the two apart at runtime. There's no NIC driver
// in the no-OS case, so refuse up front rather than let socket() hit an
// unimplemented syscall path.
#ifdef __COSMOPOLITAN__
#define _COSMO_SOURCE	// gates dce.h below - IsMetal() is otherwise compiled out
#include <libc/dce.h>
#define NET_CHECK_METAL() do { if (IsMetal()) { errno = ENOSYS; return -1; } } while (0)
#else
#define NET_CHECK_METAL() do { } while (0)
#endif

#include "files.h"
#include "history.h"
#include "network.h"
#include "query.h"
#include "tls.h"

#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <fcntl.h>
#include <io.h>
//#define close closesocket
//#define ioctl ioctlsocket
#ifdef errno
//#undef errno
#endif
//#define errno WSAGetLastError()
#ifndef SHUT_RD
#define SHUT_RD SD_RECEIVE
#define SHUT_WR SD_SEND
#endif
// EWOULDBLOCK itself comes from internal.h (aliased to EAGAIN) - not
// WSAEWOULDBLOCK, which is WSAGetLastError()'s error space, not errno's,
// and errno can't be redefined to WSAGetLastError() either: this file
// assigns to it directly (errno = 0, errno = EINTR, ...) in several
// places, and that macro would not be an lvalue.
#else
#ifndef __wasi__
#include <netdb.h>
#endif
#include <arpa/inet.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <sys/ioctl.h>
#if defined(__sun)
#include <sys/filio.h>
#endif
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
#ifndef __wasi__
#include <poll.h>
#endif
#endif

// Windows sockets are made non-overlapped, since only those read and write through the C runtime once
// _open_osfhandle() makes them descriptors, which is how every stream holds a socket. Each Winsock call gets
// the SOCKET back from the descriptor, and a Winsock error is turned into the errno the callers read. Reads
// through the C runtime block whatever FIONBIO says, so a non-blocking socket's reads recv() past it.

#if defined(_WIN32)
typedef SOCKET tpl_sock;
#define TPL_NO_SOCK INVALID_SOCKET
#define SOCK_OF(fd) ((SOCKET)_get_osfhandle(fd))
#define TPL_SOCK_ERRNO() (errno = tpl_wsa_errno())

static bool tpl_wsa_start(void)
{
	static bool started = false;
	WSADATA wsa_data;

	if (!started && !WSAStartup(MAKEWORD(2, 2), &wsa_data))
		started = true;

	return started;
}

static int tpl_wsa_errno(void)
{
	switch (WSAGetLastError()) {
	case WSAEADDRINUSE: return EADDRINUSE;
	case WSAEADDRNOTAVAIL: return EADDRNOTAVAIL;
	case WSAEAFNOSUPPORT: return EAFNOSUPPORT;
	case WSAEACCES: return EACCES;
	case WSAECONNREFUSED: return ECONNREFUSED;
	case WSAECONNRESET: return ECONNRESET;
	case WSAECONNABORTED: return ECONNABORTED;
	case WSAEHOSTUNREACH: return EHOSTUNREACH;
	case WSAENETUNREACH: return ENETUNREACH;
	case WSAETIMEDOUT: return ETIMEDOUT;
	case WSAEWOULDBLOCK: return EAGAIN;
	case WSAEINTR: return EINTR;
	case WSAEINVAL: return EINVAL;
	case WSAEMFILE: return EMFILE;
	case WSAEISCONN: return EISCONN;
	case WSAHOST_NOT_FOUND: return ENOENT;
	default: return EIO;
	}
}

static tpl_sock tpl_sock_new(int family, int type, int protocol)
{
	if (!tpl_wsa_start())
		return INVALID_SOCKET;

	return WSASocketW(family, type, protocol, NULL, 0, 0);
}

#define tpl_sock_accept accept
#define tpl_sock_close(s) closesocket(s)
#define TPL_SOCK_START() do { if (!tpl_wsa_start()) { errno = EIO; return -1; } } while (0)

static int tpl_sock_fd(tpl_sock s)
{
	int fd = _open_osfhandle((intptr_t)s, _O_NOINHERIT);

	if (fd < 0)
		closesocket(s);

	return tpl_no_inherit(fd);
}

#if TPL_FEATURE_TLS
#include <wincrypt.h>

int tls_windows_roots(void (*add)(void *arg, const unsigned char *der, size_t len), void *arg)
{
	HCERTSTORE store = CertOpenSystemStoreW(0, L"ROOT");

	if (!store)
		return 0;

	int n = 0;

	for (PCCERT_CONTEXT c = NULL; (c = CertEnumCertificatesInStore(store, c)) != NULL; ) {
		if (c->dwCertEncodingType & X509_ASN_ENCODING) {
			add(arg, c->pbCertEncoded, c->cbCertEncoded);
			n++;
		}
	}

	CertCloseStore(store, 0);
	return n;
}
#endif
#elif !defined(__wasi__)
typedef int tpl_sock;
#define TPL_NO_SOCK (-1)
#define SOCK_OF(fd) (fd)
#define TPL_SOCK_ERRNO() ((void)0)
#define tpl_sock_close close
#define tpl_sock_fd(s) (s)
#define TPL_SOCK_START() do { } while (0)

static int tpl_sock_new(int family, int type, int protocol)
{
#if TPL_OPEN_CLOEXEC
	type |= SOCK_CLOEXEC;
#endif
	return tpl_no_inherit(socket(family, type, protocol));
}

static int tpl_sock_accept(int fd, struct sockaddr *addr, socklen_t *len)
{
#if TPL_OPEN_CLOEXEC
	return tpl_no_inherit(accept4(fd, addr, len, SOCK_CLOEXEC));
#else
	return tpl_no_inherit(accept(fd, addr, len));
#endif
}
#endif


int get_local_port(int clientSock) {
#if !defined(__wasi__)
	// Room for an IPv6 address, which localhost may bind: POSIX truncates a short one, but Winsock refuses it.
	struct sockaddr_storage ss;
	socklen_t addrlen = sizeof(ss);

	if (getsockname(SOCK_OF(clientSock), (struct sockaddr *)&ss, &addrlen) == 0) {
		if (ss.ss_family == AF_INET6)
			return ntohs(((struct sockaddr_in6*)&ss)->sin6_port);

		return ntohs(((struct sockaddr_in*)&ss)->sin_port);
	}
#endif

    return -1;
}

const char *get_local_hostname(char *hostname_buffer, size_t buffer_size) {
#if !defined(_WIN32) && !defined(__wasi__)
    // FIX 10: do not exit() from a library routine; report failure to the caller.
    if (gethostname(hostname_buffer, buffer_size) == -1) {
        perror("gethostname error");
        return NULL;
    }
    hostname_buffer[buffer_size - 1] = '\0';
    return hostname_buffer;
#elif defined(_WIN32)
	if (!tpl_wsa_start() || gethostname(hostname_buffer, (int)buffer_size))
		return NULL;

	hostname_buffer[buffer_size - 1] = '\0';
	return hostname_buffer;
#else
	(void) hostname_buffer;
	(void) buffer_size;
	return NULL;
#endif
}

int tpl_domain_connect(const char *name, bool udp)
{
#if !defined(_WIN32) && !defined(__wasi__)
	NET_CHECK_METAL();
	int fd = tpl_sock_new(AF_UNIX, udp?SOCK_DGRAM:SOCK_STREAM, 0);

	if (fd == -1) {
		perror("socket");
		return -1;
   }

	struct sockaddr_un addr;
	memset(&addr, 0, sizeof(struct sockaddr_un));
	addr.sun_family = AF_UNIX;
    strncpy(addr.sun_path, name, sizeof(addr.sun_path) - 1);

	if (connect(fd, (struct sockaddr *) &addr, sizeof(struct sockaddr_un)) == -1) {
		int save_errno = errno;
		close(fd);
		errno = save_errno;
		return -1;
	}

	return fd;
#else
	return -1;
#endif
}

int tpl_domain_server(const char *name, bool udp)
{
#if !defined(_WIN32) && !defined(__wasi__)
	NET_CHECK_METAL();
    struct sockaddr_un server_sockaddr;
    memset(&server_sockaddr, 0, sizeof(struct sockaddr_un));
    int fd = tpl_sock_new(AF_UNIX, udp?SOCK_DGRAM:SOCK_STREAM, 0);

    if (fd == -1) {
		perror("socket");
		return -1;
	}

    server_sockaddr.sun_family = AF_UNIX;
    strncpy(server_sockaddr.sun_path, name, sizeof(server_sockaddr.sun_path) - 1);
    unlink(name);
    int rc = bind(fd, (struct sockaddr *) &server_sockaddr, sizeof(server_sockaddr));

    if (rc == -1) {
		int save_errno = errno;
		close(fd);
		errno = save_errno;
		return -1;
	}

	if (udp)
		return fd;

	if (listen(fd, SOMAXCONN)) {
		perror("listen");
	}

	return fd;
#else
	return -1;
#endif
}

#if !defined(__wasi__)
static int wait_sock(query *q, tpl_sock sock, bool for_write, stream *str, uint64_t deadline, bool whole);

static void sock_nonblocking(tpl_sock s, bool on)
{
#if defined(_WIN32)
	u_long flag = on;
	ioctlsocket(s, FIONBIO, &flag);
#else
	int flag = on;
	ioctl(s, FIONBIO, &flag);
#endif
}

// A connect begun on a non-blocking socket, seen through: 1 when made, 0 with errno set when refused or failed (the
// next address may do), -1 with errno set when interrupted (as wait_sock() sets it) or ETIMEDOUT once the deadline
// has passed.

static int connect_wait(query *q, tpl_sock s, uint64_t deadline)
{
	int r = wait_sock(q, s, true, NULL, deadline, false);

	if (r <= 0) {
		if (r < 0)
			errno = ETIMEDOUT;

		return -1;
	}

	int err = 0;
	socklen_t len = sizeof(err);

	if (getsockopt(s, SOL_SOCKET, SO_ERROR, (char*)&err, &len) < 0) {
		TPL_SOCK_ERRNO();
		return 0;
	}

	if (err) {
#if defined(_WIN32)
		WSASetLastError(err);
		TPL_SOCK_ERRNO();
#else
		errno = err;
#endif
		return 0;
	}

	return 1;
}
#endif

// Each address in turn, on a non-blocking socket waited for as reads are, so an alarm, an interrupt or
// thread_cancel/1 reaches it and a deadline, if not 0, bounds the whole: a host that never answers can't hold the
// caller for as long as the OS allows. The lookup can't be cut short, but counts against the deadline.

int tpl_connect(query *q, const char *hostname, unsigned port, bool udp, bool nodelay, uint64_t deadline)
{
#if !defined(__wasi__)
	NET_CHECK_METAL();
	TPL_SOCK_START();
	struct addrinfo hints, *result, *rp;
	tpl_sock fd = TPL_NO_SOCK;
	int status, save_errno = ECONNREFUSED;

	memset(&hints, 0, sizeof(struct addrinfo));
	hints.ai_family = AF_UNSPEC;
	hints.ai_socktype = udp ? SOCK_DGRAM : SOCK_STREAM;
	hints.ai_flags = hostname ? 0 : AI_PASSIVE;
	char svc[20];
	snprintf(svc, sizeof(svc), "%u", port);

	if ((status = getaddrinfo(hostname, svc, &hints, &result)) != 0) {
		errno = (status == EAI_NONAME) ? ENOENT : EADDRNOTAVAIL;
		return -1;
	}

	for (rp = result; rp != NULL; rp = rp->ai_next) {
		fd = tpl_sock_new(rp->ai_family, rp->ai_socktype, rp->ai_protocol);

		if (fd == TPL_NO_SOCK) {
			perror("socket");
			continue;
		}

		int flag = 1;
		setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, (char*)&flag, sizeof(flag));
		//setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &flag, sizeof(flag));
		sock_nonblocking(fd, true);
		int r = connect(fd, rp->ai_addr, rp->ai_addrlen) != -1;

		if (!r) {
			TPL_SOCK_ERRNO();

			if ((errno == EINPROGRESS) || (errno == EAGAIN) || (errno == EWOULDBLOCK) || (errno == EINTR))
				r = connect_wait(q, fd, deadline);
		}

		if (r > 0) {
			sock_nonblocking(fd, false);
			break;
		}

		// Saved before the cleanup below, which may clobber it.

		save_errno = errno;
		tpl_sock_close(fd);

		if (r < 0) {
			rp = NULL;		// interrupted or out of time: no more addresses
			break;
		}
	}

	freeaddrinfo(result);

	if (rp == NULL) {
		errno = save_errno;
		return -1;
	}

	struct linger l;
	l.l_onoff = 0;
	l.l_linger = 0;
	setsockopt(fd, SOL_SOCKET, SO_LINGER, (char*)&l, sizeof(l));
	int flag = 1;
	setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, (char*)&flag, sizeof(flag));
	flag = nodelay;
	setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, (char*)&flag, sizeof(flag));
	return tpl_sock_fd(fd);
#else
	return -1;
#endif
}

int tpl_server(const char *hostname, unsigned port, bool udp, const char *keyfile, const char *certfile, const char **reason)
{
#if !defined(__wasi__)
	NET_CHECK_METAL();
	TPL_SOCK_START();
	struct addrinfo hints, *result, *rp;
	tpl_sock fd = TPL_NO_SOCK;
	int status, save_errno = EADDRNOTAVAIL;

	memset(&hints, 0, sizeof(struct addrinfo));
	hints.ai_family = AF_UNSPEC;
	hints.ai_socktype = udp ? SOCK_DGRAM : SOCK_STREAM;
	hints.ai_flags = AI_PASSIVE;
	char svc[20];
	snprintf(svc, sizeof(svc), "%u", port);

	// A NULL or empty hostname means the wildcard address, which is what
	// this always did - it used to discard the argument outright. A real
	// hostname now binds that interface only, so a server can be
	// restricted to loopback. The caller is responsible for passing NULL
	// when the user did not actually name a host: see bif_sys_server_3,
	// where "localhost" is the alias default and must not be mistaken
	// for a bind request.

	const char *bindhost = (hostname && *hostname) ? hostname : NULL;

	if ((status = getaddrinfo(bindhost, svc, &hints, &result)) != 0) {
		errno = (status == EAI_NONAME) ? ENOENT : EADDRNOTAVAIL;
		return -1;
	}

	for (rp = result; rp != NULL; rp = rp->ai_next) {
		fd = tpl_sock_new(rp->ai_family, rp->ai_socktype, rp->ai_protocol);

		if (fd == TPL_NO_SOCK) {
			perror("socket");
			continue;
		}

		int flag = 1;
		setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, (char*)&flag, sizeof(flag));
		//setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &flag, sizeof(flag));

#if defined(IPV6_V6ONLY)
		// An IPv6 socket takes IPv4 peers too, as by default on Linux and macOS; Windows, FreeBSD and NetBSD make it IPv6 only.
		if (rp->ai_family == AF_INET6) {
			flag = 0;
			setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, (char*)&flag, sizeof(flag));
		}
#endif

		if (bind(fd, rp->ai_addr, rp->ai_addrlen) == 0)
			break;

		// Kept so the caller can report *why*. freeaddrinfo and close
		// below are both free to clobber errno, so it is saved here
		// rather than read at the return.

		TPL_SOCK_ERRNO();
		save_errno = errno;
		tpl_sock_close(fd);
	}

	freeaddrinfo(result);

	if (rp == NULL) {
		errno = save_errno;
		return -1;
	}

	if (udp)
		return tpl_sock_fd(fd);

#if TPL_FEATURE_TLS
	if (keyfile && !tls_server_setup(keyfile, certfile, reason)) {
		tpl_sock_close(fd);
		return -2;
	}
#else
	(void) keyfile;
	(void) certfile;
#endif

	if (listen(fd, SOMAXCONN)) {
		perror("listen");
	}

	return tpl_sock_fd(fd);
#else
	return -1;
#endif
}

int tpl_accept(stream *str, char **addr, int *port)
{
#if !defined(__wasi__)
	NET_CHECK_METAL();
	struct sockaddr_storage ss = {0};
	socklen_t len = sizeof(ss);
	tpl_sock fd = tpl_sock_accept(SOCK_OF(fileno(str->fp_in)), (struct sockaddr*)&ss, &len);

	// FIX 9: any accept() failure leaves fd == -1; bail before touching it so
	// setsockopt() is never called on an invalid descriptor.
	if (fd == TPL_NO_SOCK) {
		TPL_SOCK_ERRNO();
		return -1;
	}

	// A dual-stack listener is IPv6: give its IPv4 peers, which arrive as
	// ::ffff:a.b.c.d, in their plain IPv4 form.

	char buf[INET6_ADDRSTRLEN] = "";
	unsigned peer_port = 0;

	if (ss.ss_family == AF_INET6) {
		const struct sockaddr_in6 *sa6 = (const struct sockaddr_in6*)&ss;
		peer_port = ntohs(sa6->sin6_port);

		if (IN6_IS_ADDR_V4MAPPED(&sa6->sin6_addr))
			inet_ntop(AF_INET, &sa6->sin6_addr.s6_addr[12], buf, sizeof(buf));
		else
			inet_ntop(AF_INET6, &sa6->sin6_addr, buf, sizeof(buf));
	} else if (ss.ss_family == AF_INET) {
		const struct sockaddr_in *sa = (const struct sockaddr_in*)&ss;
		peer_port = ntohs(sa->sin_port);
		inet_ntop(AF_INET, &sa->sin_addr, buf, sizeof(buf));
	}

	if (addr)
		*addr = TPL_strdup(buf);

	if (port)
		*port = peer_port;

	struct linger l;
	l.l_onoff = 0;
	l.l_linger = 0;
	setsockopt(fd, SOL_SOCKET, SO_LINGER, (char*)&l, sizeof(l));
	int flag = 1;
	setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, (char*)&flag, sizeof(flag));
	flag = str->nodelay;
	setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, (char*)&flag, sizeof(flag));
	return tpl_sock_fd(fd);
#else
	return -1;
#endif
}


// A non-blocking socket reads with recv() into the stream's own buffer (srcbuf, which tls_read() fills for TLS)
// rather than through stdio, where EAGAIN was a sticky error that looked like end of file, and where Windows'
// CRT blocks whatever FIONBIO says. Writes go by send(), see sock_write().

void tpl_set_nonblocking(stream *str)
{
#if defined(_WIN32)
	u_long flag = 1;
	ioctlsocket(SOCK_OF(fileno(str->fp_in)), FIONBIO, &flag);
	str->sock_nb = true;
#elif !defined(__wasi__)
	int flag = 1;	// an int, as FIONBIO reads: an unsigned long's first bytes are 0 on 64-bit big-endian
	ioctl(fileno(str->fp_in), FIONBIO, &flag);
	str->sock_nb = true;
#endif
}

#if !defined(__wasi__)
// One send(): the bytes sent, or -1 with errno set, EAGAIN when the socket has no room yet. By fp_in's descriptor,
// which on Windows holds the handle Winsock knows.

static int sock_send(stream *str, const char *src, size_t len)
{
	for (;;) {
		int n = send(SOCK_OF(fileno(str->fp_in)), src, len > INT_MAX ? INT_MAX : (int)len, 0);

		if (n >= 0)
			return n;

		TPL_SOCK_ERRNO();

		if (errno == EWOULDBLOCK)
			errno = EAGAIN;

		if (errno != EINTR)
			return -1;
	}
}

#if TPL_FEATURE_TLS
// The same through TLS, of at most a record: one with errno EAGAIN has to be tried again with the very same bytes.

static int ssl_send(stream *str, const char *src, size_t len)
{
	int n = tls_write(str->sslptr, src, (int)len);
	str->want_read = n == TLS_WANT_READ;

	if (n > 0)
		return n;

	errno = n ? EAGAIN : EPIPE;
	return -1;
}
#endif

// Sends what is buffered, keeping what there is no room for: false, with errno set, if any is left.

static bool sock_send_out(stream *str)
{
	size_t done = 0;

	while (done < str->out_len) {
#if TPL_FEATURE_TLS
		int n = (str->ssl ? ssl_send : sock_send)(str, str->out + done, str->out_len - done);
#else
		int n = sock_send(str, str->out + done, str->out_len - done);
#endif

		if (n < 0)
			break;

		done += n;
	}

	str->out_len -= done;

	if (done && str->out_len)
		memmove(str->out, str->out + done, str->out_len);

	return !str->out_len;
}

static bool sock_out_alloc(stream *str, size_t size)
{
	if (str->out_size >= size)
		return true;

	char *out = TPL_realloc(str->out, size);

	if (!out) {
		errno = ENOMEM;
		return false;
	}

	str->out = out;
	str->out_size = size;
	return true;
}

// Plain sockets are written past stdio, whose buffer can't be relied on once a socket has no room: fwrite() on the BSDs
// and macOS then takes some without saying so, which was sent twice, musl's drops what it held, and Windows' blocks.
// Under fp_out's lock, as stdio's buffer is, since threads may share a stream.

#define SOCK_OUTLEN 4096

static size_t sock_write(stream *str, const char *src, size_t len)
{
	size_t done = 0;
	TPL_FLOCK(str->fp_out);

	if (!sock_out_alloc(str, SOCK_OUTLEN)) {
		TPL_FUNLOCK(str->fp_out);
		return 0;
	}

	for (;;) {
		// A lot at once goes straight from src; not a datagram, which has a size limit.

		while (!str->out_len && ((len - done) >= SOCK_OUTLEN) && !str->udp) {
			int n = sock_send(str, src + done, len - done);

			if (n < 0)
				goto done_for_now;

			done += n;
		}

		size_t n = len - done, room = SOCK_OUTLEN - str->out_len;

		if (n > room)
			n = room;

		memcpy(str->out + str->out_len, src + done, n);
		str->out_len += n;
		done += n;

		if ((done == len) || (!sock_send_out(str) && (str->out_len == SOCK_OUTLEN)))
			break;
	}

done_for_now:
	TPL_FUNLOCK(str->fp_out);
	return done;
}

#if TPL_FEATURE_TLS
// TLS a record at a time, from the buffer, which keeps one there was no room for to go again just as it was: whatever is
// written next, by whom, goes after it. So a wait for it can be left, for other tasks to run or for good.

#define SSL_OUTLEN 16384

static size_t ssl_write(stream *str, const char *src, size_t len)
{
	size_t done = 0;
	TPL_FLOCK(str->fp_out);

	if (sock_out_alloc(str, SSL_OUTLEN)) {
		while (sock_send_out(str) && (done < len)) {
			const size_t n = (len - done) < SSL_OUTLEN ? len - done : SSL_OUTLEN;
			memcpy(str->out, src + done, n);
			str->out_len = n;
			done += n;
		}
	}

	TPL_FUNLOCK(str->fp_out);
	return done;
}
#endif

bool tpl_has_room(stream *str)
{
#if defined(_WIN32)
	SOCKET sock = SOCK_OF(fileno(str->fp_in));
	fd_set fds;
	FD_ZERO(&fds);
	FD_SET(sock, &fds);
	struct timeval tv = { 0, 0 };
	return select(0, NULL, &fds, NULL, &tv) != 0;
#else
	struct pollfd pfd = { .fd = fileno(str->fp_in), .events = POLLOUT };
	return poll(&pfd, 1, 0) != 0;
#endif
}
#else
bool tpl_has_room(stream *str) { (void)str; return true; }
#endif

int tpl_flush(stream *str)
{
#if !defined(__wasi__)
	if (str->sock_nb || str->ssl) {
		TPL_FLOCK(str->fp_out);
		bool ok = sock_send_out(str);
		TPL_FUNLOCK(str->fp_out);
		return ok ? 0 : EOF;
	}
#endif

	return str->fp_out ? fflush(str->fp_out) : 0;	// not fp: NetBSD refuses to flush one that only reads
}

// The socket's sending half closed, so the peer reads end of file once it has the rest.
void tpl_shutdown_output(stream *str)
{
#if defined(_WIN32)
	shutdown(SOCK_OF(fileno(str->fp_in)), SD_SEND);
#elif !defined(__wasi__)
	shutdown(fileno(str->fp_out ? str->fp_out : str->fp), SHUT_WR);
#endif
}

// FIONBIO's flag lives on the open file description (the socket, on
// Windows), not the individual fd number, so this also covers a dup()'d
// str->fp_out - see tpl_set_nonblocking()'s own call sites in bif_net.c.
void tpl_set_blocking(stream *str)
{
#if defined(_WIN32)
	u_long flag = 0;
	ioctlsocket(SOCK_OF(fileno(str->fp_in)), FIONBIO, &flag);
#elif !defined(__wasi__)
	int flag = 0;
	ioctl(fileno(str->fp_in), FIONBIO, &flag);
#endif
}

#if TPL_FEATURE_TLS
// A TLS read that has to write first waits for room here. False once another thread has closed the stream.
static bool ssl_wait_room(stream *str)
{
	int fd = fileno(str->fp_in);
#if defined(_WIN32)
	// Polled, as tpl_wait_fd() is, so another thread's send() on the socket isn't held up.
	SOCKET sock = SOCK_OF(fd);

	while (!str->close_pending) {
		fd_set fds;
		FD_ZERO(&fds);
		FD_SET(sock, &fds);
		struct timeval tv = { 0, 0 };

		if (select(0, NULL, &fds, NULL, &tv) != 0)
			return true;

		Sleep(1);
	}
#else
	struct pollfd pfd = { .fd = fd, .events = POLLOUT };

	while (!str->close_pending) {
		int n = poll(&pfd, 1, 250);

		if ((n > 0) || ((n < 0) && (errno != EINTR)))
			return true;
	}
#endif

	return false;
}
#endif

// One recv() (or tls_read()) into dst: the bytes read, 0 at end of file, or -1 with errno set (EAGAIN when
// nothing is waiting yet). End of file and errors but EINTR are marked on the stream, as feof()/ferror() would be.
static int sock_read(stream *str, char *dst, size_t len)
{
	int max = len > INT_MAX ? INT_MAX : (int)len;

	// Closed by another thread while this one waited: end of file, wherever a recv() past a shutdown fails instead.

	if (str->close_pending) {
		str->sock_eof = true;
		return 0;
	}

#if TPL_FEATURE_TLS
	if (str->ssl) {
		for (;;) {
			// One thread at a time in a session: fp_out's lock is the one writes hold. No wait is made with it held.

			TPL_FLOCK(str->fp_out);
			int n = tls_read(str->sslptr, dst, max);
			TPL_FUNLOCK(str->fp_out);

			if (n > 0)
				return n;

			if ((n == TLS_WANT_WRITE) && ssl_wait_room(str))
				continue;

			if (n == TLS_WANT_READ) {
				str->sock_error = true;
				errno = EAGAIN;
				return -1;
			}

			if ((n < 0) && (n != TLS_WANT_WRITE))
				return -1;			// EINTR

			// A close_notify, a peer gone without one, a failure or a close: end of file, as it always read here.
			str->sock_eof = true;
			return 0;
		}
	}
#endif

#if !defined(__wasi__)
	int n = recv(SOCK_OF(fileno(str->fp_in)), dst, max, 0);

	if (n > 0)
		return n;

	if (!n) {
		str->sock_eof = true;
		return 0;
	}

	TPL_SOCK_ERRNO();
	str->sock_error = errno != EINTR;
	return -1;
#else
	(void)dst; (void)max;
	str->sock_eof = true;
	return 0;
#endif
}

// A chunked HTTP/1.1 body (RFC 9112, 7.1), decoded as it is read: the
// reads above hand up its data alone, without the chunk sizes, extensions,
// line ends or trailer, and end of file comes after the last chunk.

enum { CHUNK_SIZE, CHUNK_EXT, CHUNK_DATA, CHUNK_DATA_END, CHUNK_TRAILER, CHUNK_TRAILER_LINE, CHUNK_DONE, CHUNK_BAD };

struct chunk_state_ {
	char raw[MAX_STREAM_BUFLEN];		// read and not yet decoded, from pos to len
	size_t pos, len;
	uint64_t left;						// the chunk's data still to come, or its size so far while that is read
	int state;
	bool digits;						// the size has a digit
};

static int hex_value(unsigned char ch)
{
	return ch <= '9' ? ch - '0' : (ch | 0x20) - 'a' + 10;
}

// Steps through the framing in raw until data is next, the body ends or raw is used up. False if it isn't chunked.
static bool chunk_frame(struct chunk_state_ *c)
{
	while ((c->pos < c->len) && (c->state != CHUNK_DATA) && (c->state != CHUNK_DONE)) {
		unsigned char ch = c->raw[c->pos++];

		switch (c->state) {
		case CHUNK_SIZE:
			if (isxdigit(ch)) {
				if (c->left > (UINT64_MAX >> 4))
					return false;

				c->left = c->left * 16 + hex_value(ch);
				c->digits = true;
				break;
			}

			if (!c->digits)
				return false;

			if (ch != '\n') {
				if ((ch != '\r') && (ch != ';') && (ch != ' ') && (ch != '\t'))
					return false;

				c->state = CHUNK_EXT;
				break;
			}

			// fall through
		case CHUNK_EXT:
			if (ch == '\n')
				c->state = c->left ? CHUNK_DATA : CHUNK_TRAILER;

			break;
		case CHUNK_DATA_END:
			if (ch == '\n') {
				c->state = CHUNK_SIZE;
				c->left = 0;
				c->digits = false;
			} else if (ch != '\r')
				return false;

			break;
		case CHUNK_TRAILER:
			if (ch == '\n')
				c->state = CHUNK_DONE;
			else if (ch != '\r')
				c->state = CHUNK_TRAILER_LINE;

			break;
		case CHUNK_TRAILER_LINE:
			if (ch == '\n')
				c->state = CHUNK_TRAILER;

			break;
		}
	}

	return true;
}

// As sock_read(), for a chunked body. Framing that is not chunked fails every read from then on as interrupted,
// which every reader, a task's too, reports through throw_read_timeout(): chunk_bad makes that io_error(read, S).
static int chunk_read(stream *str, char *dst, size_t len)
{
	struct chunk_state_ *c = str->chunk;

	for (;;) {
		if ((c->state == CHUNK_BAD) || !chunk_frame(c)) {
			c->state = CHUNK_BAD;
			str->chunk_bad = true;
			errno = EINTR;
			return -1;
		}

		if (c->state == CHUNK_DONE) {
			str->sock_eof = true;
			return 0;
		}

		size_t want = len < c->left ? len : (size_t)c->left;

		if ((c->state == CHUNK_DATA) && (c->pos < c->len)) {
			size_t got = c->len - c->pos < want ? c->len - c->pos : want;
			memcpy(dst, c->raw + c->pos, got);
			c->pos += got;

			if (!(c->left -= got))
				c->state = CHUNK_DATA_END;

			return (int)got;
		}

		// Data with nothing held is read straight into dst, anything else into raw. A body cut short ends there.
		if (c->state == CHUNK_DATA) {
			int got = sock_read(str, dst, want);

			if ((got > 0) && !(c->left -= got))
				c->state = CHUNK_DATA_END;

			return got;
		}

		c->pos = c->len = 0;
		int got = sock_read(str, c->raw, sizeof(c->raw));

		if (got <= 0)
			return got;

		c->len = got;
	}
}

static int sock_recv(stream *str, char *dst, size_t len)
{
	return str->chunk ? chunk_read(str, dst, len) : sock_read(str, dst, len);
}

// From here on str reads as a chunked body, from the bytes it has buffered on: those after a reply's head.
bool tpl_set_chunked(stream *str)
{
	if (!str->is_socket || !str->sock_nb || str->chunk || str->has_unget || (str->srclen > MAX_STREAM_BUFLEN))
		return false;

	struct chunk_state_ *c = TPL_calloc(1, sizeof(struct chunk_state_));

	if (!c)
		return false;

	if (str->srclen > 0) {
		memcpy(c->raw, str->src, str->srclen);
		c->len = str->srclen;
	}

	c->state = CHUNK_SIZE;
	str->srclen = 0;
	str->chunk = c;
	return true;
}

static int sock_getc(stream *str)
{
	if (str->srclen <= 0) {
		int n = sock_recv(str, str->srcbuf, MAX_STREAM_BUFLEN);

		if (n <= 0)
			return EOF;

		str->src = str->srcbuf;
		str->srclen = n;
	}

	str->srclen--;
	return (unsigned char)*str->src++;
}

// Appends str's buffered bytes up to and including a newline to *lineptr at *pos: true once the newline is in. With no
// memory none are taken and errno is ENOMEM.

static bool sock_take_line(char **lineptr, size_t *n, size_t *pos, stream *str)
{
	const char *nl = memchr(str->src, '\n', str->srclen);
	size_t take = nl ? (size_t)(nl - str->src) + 1 : (size_t)str->srclen;

	if ((*pos + take + 1) > *n) {
		size_t new_size = *pos + take + 128;
		char *ptr = TPL_realloc(*lineptr, new_size);

		if (!ptr) {
			errno = ENOMEM;
			return false;
		}

		*lineptr = ptr;
		*n = new_size;
	}

	memcpy(*lineptr + *pos, str->src, take);
	*pos += take;
	str->src += take;
	str->srclen -= (int)take;
	return nl != NULL;
}

void *tpl_enable_ssl(int fd, const char *hostname, bool is_server, bool verify, const char *cafile, const char **reason)
{
	*reason = NULL;

#if TPL_FEATURE_TLS
	intptr_t sock = (intptr_t)SOCK_OF(fd);
	return is_server ? tls_accept(sock) : tls_connect(sock, hostname, verify, cafile, reason);
#else
	(void) fd;
	(void) hostname;
	(void) is_server;
	(void) verify;
	(void) cafile;
	*reason = "unavailable";
	return NULL;
#endif
}

const char *tpl_servername(stream *str)
{
#if TPL_FEATURE_TLS
	return str->sslptr ? tls_servername(str->sslptr) : NULL;
#else
	(void) str;
	return NULL;
#endif
}

// What was written goes first, as it may be what the peer is waiting for before it answers.

static void flush_before_read(stream *str)
{
	if (str->is_socket && (str->out_len || !str->sock_nb))
		tpl_flush(str);
}

int tpl_getc(stream *str)
{
#if TPL_FEATURE_TLS
	if (str->filter)
		return hash_stream_getc(str);
#endif

	if (str->is_string)
		return string_getc(str);

	flush_before_read(str);

	errno = 0;	// FIX: reset so a stale EINTR from an earlier call isn't misread as an interrupt
	str->timed_out = false;

	if (str->sock_nb)
		return sock_getc(str);

	int ok = fgetc(str->fp_in);

	if (errno == EINTR) {
		clearerr(str->fp_in);
		ok = EOF;
	}

	return ok;
}

size_t tpl_read(void *ptr, size_t len, stream *str)
{
#if TPL_FEATURE_TLS
	if (str->filter)
		return hash_stream_read(ptr, len, str);
#endif

	if (str->is_string)
		return string_read(ptr, len, str);

	flush_before_read(str);

	errno = 0;	// FIX: reset so a stale EINTR from an earlier call isn't misread as an interrupt
	str->timed_out = false;

	// What the buffer holds, else one recv() straight into ptr: short, as fread() on a non-blocking FILE was.
	if (str->sock_nb) {
		if (str->srclen > 0) {
			size_t got = len < (size_t)str->srclen ? len : (size_t)str->srclen;
			memcpy(ptr, str->src, got);
			str->src += got;
			str->srclen -= (int)got;
			return got;
		}

		int got = sock_recv(str, ptr, len);
		return got > 0 ? (size_t)got : 0;
	}

	size_t ok = fread(ptr, 1, len, str->fp_in);

	if (errno == EINTR) {
		clearerr(str->fp_in);
		ok = 0;
	}

	return ok;
}

int tpl_getline_fp(char **lineptr, size_t *n, FILE *fp)
{
	if (!lineptr || !n || !fp) {
		errno = EINVAL;
		return -1;
	}

	size_t pos = 0;
	int ch;
	TPL_FLOCK(fp);

	while ((ch = TPL_GETC_UNLOCKED(fp)) != EOF) {
		if ((pos + 1) >= *n) {
			size_t new_size = *n ? *n + (*n >> 1) : 128;
			char *new_ptr = TPL_realloc(*lineptr, new_size);

			if (!new_ptr) {
				TPL_FUNLOCK(fp);
				errno = ENOMEM;
				return -1;
			}

			*lineptr = new_ptr;
			*n = new_size;
		}

		(*lineptr)[pos++] = (char)ch;

		if (ch == '\n')
			break;
	}

	TPL_FUNLOCK(fp);

	if (!pos)
		return -1;

	(*lineptr)[pos] = '\0';
	return (int)pos;
}

// Waits for fd in short, alarm-aware poll() slices instead of one
// uninterruptible blocking read/write (real SIGALRM used to do this via
// EINTR - see DESIGN-GUSTTO.md). Sets errno = EINTR and returns false on
// timeout/interrupt; true means the fd is ready for the direction asked.
// A read also gives up once str's timeout(_), if it has one, runs out,
// and marks str->timed_out for throw_read_timeout() to report.

// The next slice, cut short by an alarm or the deadline; false when the deadline has passed.

static bool next_wait_ms(query *q, uint64_t deadline, int *wait_ms)
{
	unsigned ms;
	*wait_ms = next_alarm_delay(q, &ms) ? (int)ms : 250;

	if (*wait_ms > 250)
		*wait_ms = 250;

	if (!deadline)
		return true;

	uint64_t now = monotonic_time_in_usec();

	if (now >= deadline)
		return false;

	uint64_t left_ms = (deadline - now + 999) / 1000;

	if (left_ms < (uint64_t)*wait_ms)
		*wait_ms = (int)left_ms;

	return true;
}

static uint64_t read_deadline(stream *str)
{
	if (!str)
		return 0;

	str->timed_out = false;

	if (str->timeout_ms < 0)
		return 0;

	return monotonic_time_in_usec() + (uint64_t)str->timeout_ms * 1000;
}

#if !defined(__wasi__)
// The wait itself, on the OS's socket (a SOCKET on Windows), until deadline if not 0: 1 when ready, 0 with errno set
// if interrupted (EINTR) or the stream held closed under it (EPIPE), -1 once the deadline has passed. With whole, a
// thread signal waits for it to end, as for the rest of a write half done, which can't be made again.

static int wait_sock(query *q, tpl_sock sock, bool for_write, stream *str, uint64_t deadline, bool whole)
{
	// Held while it waits, so another thread's close leaves the stream be (stream_hold()).

	if (str)
		stream_hold_str(q, str);

	for (;;) {
		if (interrupt_pending(q) || cancel_pending(q) || (!whole && alert_pending(q))) {
			errno = EINTR;
			return 0;
		}

		// A stream this builtin holds closed by another thread: a read of that socket finds end of file, its reading
		// side shut; any other wait fails, so as not to wait on or spin at it.

		if (stream_held_closing(q)) {
			if (str && !for_write && str->close_pending)
				return 1;

			errno = EPIPE;
			return 0;
		}

		int wait_ms;

		if (!next_wait_ms(q, deadline, &wait_ms))
			return -1;

#if defined(_WIN32)
		// select() rather than WSAPoll(). One that waits holds a non-overlapped socket for as long, and a send() from
		// another thread (a linda server answering one client from another's thread) queues behind it: poll, and
		// sleep outside. A connect that failed shows in the exceptions, not as writable.

		fd_set fds, efds;
		FD_ZERO(&fds);
		FD_SET(sock, &fds);
		FD_ZERO(&efds);
		FD_SET(sock, &efds);
		struct timeval tv = { 0, 0 };

		int n = for_write
			? select(0, NULL, &fds, &efds, &tv)	// nfds ignored on Windows
			: select(0, &fds, NULL, NULL, &tv);

		if (n != 0)
			return 1;	// ready, or select() itself errored - let the real call report it

		Sleep(wait_ms < 1 ? 0 : 1);
#else
		struct pollfd pfd = { .fd = sock, .events = for_write ? POLLOUT : POLLIN };
		int n = poll(&pfd, 1, wait_ms);

		if ((n < 0) && (errno == EINTR))
			continue;		// a signal: round again, where an alert or interrupt is seen

		if (n != 0)
			return 1;	// ready, or poll() itself errored - let the real call report it
#endif
	}
}

static bool tpl_wait_fd(query *q, int fd, bool for_write, stream *str, bool whole)
{
	if (fd < 0)
		return true;

	const bool room = for_write && !(str && str->want_read);
	int r = wait_sock(q, SOCK_OF(fd), room, str, for_write ? 0 : read_deadline(str), whole);

	if (for_write && !r && str && (str->close_pending || interrupt_pending(q) || cancel_pending(q)))
		str->write_cut = true;			// not for a signal, after which the wait is made again

	if (r < 0) {
		str->timed_out = true;
		errno = EINTR;
	}

	return r > 0;
}

bool tpl_wait_fd_readable(query *q, int fd, stream *str) { return tpl_wait_fd(q, fd, false, str, false); }
bool tpl_wait_fd_writable(query *q, int fd, stream *str) { return tpl_wait_fd(q, fd, true, str, false); }
bool tpl_wait_fd_rest(query *q, int fd, stream *str) { return tpl_wait_fd(q, fd, true, str, true); }
#else
bool tpl_wait_fd_readable(query *q, int fd, stream *str)
{
	(void) q; (void) fd; (void) str;
	return true;
}

bool tpl_wait_fd_writable(query *q, int fd, stream *str)
{
	(void) q; (void) fd; (void) str;
	return true;
}

bool tpl_wait_fd_rest(query *q, int fd, stream *str)
{
	return tpl_wait_fd_writable(q, fd, str);
}
#endif

size_t tpl_write(const void *ptr, size_t nbytes, stream *str)
{
#if TPL_FEATURE_TLS
	if (str->filter)
		return hash_stream_write(ptr, nbytes, str);
#endif

#if !defined(__wasi__)
#if TPL_FEATURE_TLS
	if (str->ssl)
		return ssl_write(str, ptr, nbytes);
#endif

	if (str->sock_nb)
		return sock_write(str, ptr, nbytes);
#endif

	size_t len = fwrite(ptr, 1, nbytes, str->fp_out?str->fp_out:str->fp);

	if (str->is_pipe)
		fflush(str->fp_out);

	return len;
}

// A server's TLS handshake on str's socket. Given ms, not 0, the socket is made non-blocking and the handshake as a
// whole may take that long, waiting as reads do, so an interrupt or cancel still reaches it: a client that says
// nothing, or too little, can't hold the accepting thread. SO_RCVTIMEO can't do it: Windows ignores it on the
// non-overlapped sockets used here. False if the handshake failed or ran out of time.

bool tpl_accept_ssl(query *q, stream *str, unsigned ms)
{
#if TPL_FEATURE_TLS
	int fd = fileno(str->fp_in);
	intptr_t sock = (intptr_t)SOCK_OF(fd);

#if !defined(__wasi__)
	if (ms) {
		tls_conn *c = tls_accept_start(sock);

		if (!c)
			return false;

		tpl_set_nonblocking(str);
		uint64_t deadline = monotonic_time_in_usec() + (uint64_t)ms * 1000;
		int r;

		while ((r = tls_handshake(c)) < 0) {
			if (wait_sock(q, (tpl_sock)sock, r == TLS_WANT_WRITE, str, deadline, false) <= 0)
				break;
		}

		if (r != 1) {
			tls_close(c);
			return false;
		}

		str->sslptr = c;
		return true;
	}
#else
	(void)q;
	(void)ms;
#endif

	str->sslptr = tls_accept(sock);
	return str->sslptr != NULL;
#else
	(void)q;
	(void)str;
	(void)ms;
	return false;
#endif
}

// A client's TLS handshake on str's socket, made non-blocking and waited for as reads are, so an interrupt or cancel
// reaches it, within deadline if not 0. False if it failed, with reason set, or with reason NULL and errno set if
// interrupted (as wait_sock() sets it) or ETIMEDOUT once the deadline had passed.

bool tpl_connect_ssl(query *q, stream *str, const char *hostname, bool verify, const char *cafile, uint64_t deadline, const char **reason)
{
#if TPL_FEATURE_TLS && !defined(__wasi__)
	int fd = fileno(str->fp_in);
	tls_conn *c = tls_connect_start((intptr_t)SOCK_OF(fd), hostname, verify, cafile, reason);

	if (!c)
		return false;

	tpl_set_nonblocking(str);
	*reason = NULL;
	int r;

	while ((r = tls_handshake(c)) < 0) {
		int w = wait_sock(q, SOCK_OF(fd), r == TLS_WANT_WRITE, str, deadline, false);

		if (w <= 0) {
			if (w < 0)
				errno = ETIMEDOUT;

			break;
		}
	}

	if (r == 0)
		*reason = tls_connect_failed(c);

	if (r != 1) {
		int err = errno;
		tls_close(c);
		errno = err;
		return false;
	}

	str->sslptr = c;
	return true;
#else
	(void)q;
	(void)deadline;
	str->sslptr = tpl_enable_ssl(fileno(str->fp_in), hostname, false, verify, cafile, reason);
	return str->sslptr != NULL;
#endif
}

// A task's line from its socket. Its scheduler, not this, waits for more
// (see do_yield_on_read()), so a line cut short by EAGAIN is kept on the
// stream rather than passed off as whole, and taken up again when the
// task comes back to the read. The stream's error stays set for the
// caller to yield on. An interrupted read reports failure, as ever.

static int tpl_getline_task(char **lineptr, size_t *n, stream *str)
{
	if (!str->sock_nb)
		return tpl_getline_fp(lineptr, n, str->fp_in);

	size_t pos = str->line_part_len;

	if (!*lineptr || (*n < pos + 128)) {
		char *ptr = TPL_realloc(*lineptr, pos + 128);

		if (!ptr) {
			errno = ENOMEM;
			return EOF;
		}

		*lineptr = ptr;
		*n = pos + 128;
	}

	if (pos)
		memcpy(*lineptr, str->line_part, pos);

	TPL_free(str->line_part);
	str->line_part = NULL;
	str->line_part_len = 0;

	for (;;) {
		if (str->srclen <= 0) {
			errno = 0;
			int got = sock_recv(str, str->srcbuf, MAX_STREAM_BUFLEN);

			if (!got)
				break;

			if (got < 0) {
				if (errno == EINTR)
					return EOF;

				if ((errno != EAGAIN) && (errno != EWOULDBLOCK))
					break;

				if (pos) {
					str->line_part = TPL_malloc(pos);

					if (!str->line_part) {
						errno = ENOMEM;
						return EOF;
					}

					memcpy(str->line_part, *lineptr, pos);
					str->line_part_len = pos;
				}

				return EOF;
			}

			str->src = str->srcbuf;
			str->srclen = got;
		}

		errno = 0;

		if (sock_take_line(lineptr, n, &pos, str))
			break;

		if (errno == ENOMEM)
			return EOF;
	}

	if (!pos)
		return EOF;

	(*lineptr)[pos] = '\0';
	return (int)pos;
}

int tpl_getline(char **lineptr, size_t *n, query *q, stream *str)
{
#if TPL_FEATURE_TLS
	if (str->filter)
		return hash_stream_getline(lineptr, n, q, str);
#endif

	if (str->is_string)
		return string_getline(lineptr, n, str);

	stream_hold_str(q, str);

	flush_before_read(str);

	errno = 0;	// FIX: reset so a stale EINTR from an earlier call isn't misread as an interrupt
	str->timed_out = false;

	if (q->is_task && str->is_socket)
		return tpl_getline_task(lineptr, n, str);

	if (!str->is_socket) {
		int ok = tpl_getline_fp(lineptr, n, str->fp_in);

		if (errno == EINTR) {
			clearerr(str->fp_in);
			ok = EOF;
		}

		return ok;
	}

	// A non-task query's socket is non-blocking too, so a line may arrive in pieces:
	// wait for the rest (alarm/interrupt-aware, via tpl_wait_fd_readable()).
	return tpl_getline_nb(lineptr, n, q, str->fp_in, str);
}

// The EAGAIN-aware line read above, for the tokenizer too: once a term
// crosses the end of the first line, every further line of it comes from
// the parser's own getline_interruptible() (parser.c) rather than from
// here, and that path must not take a line that is still arriving for a
// whole one either. fp_flush is the write side to push before each wait,
// as tpl_getc() does, or NULL for none. str is the socket stream, whose
// timeout(_) bounds each wait; a blocking one reads as any file does.

int tpl_getline_nb(char **lineptr, size_t *n, query *q, FILE *fp, stream *str)
{
	if (!str || !str->sock_nb)
		return tpl_getline_fp(lineptr, n, fp);

	if (!*lineptr) {
		*lineptr = TPL_malloc(*n = 128);

		if (!*lineptr) {
			*n = 0;
			errno = ENOMEM;
			return -1;
		}
	}

	size_t pos = 0;

	for (;;) {
		if (str->srclen <= 0) {
			if (str->out_len)
				tpl_flush(str);

			errno = 0;
			int got = sock_recv(str, str->srcbuf, MAX_STREAM_BUFLEN);

			if (!got)
				break;

			if (got < 0) {
				if (errno == EINTR)
					return -1;

				if ((errno != EAGAIN) && (errno != EWOULDBLOCK))
					break;	// the error stays marked for the caller

				str->sock_error = false;

				if (!tpl_wait_fd_readable(q, fileno(str->fp_in), str))
					return -1;	// errno == EINTR, set by tpl_wait_fd_readable()

				continue;
			}

			str->src = str->srcbuf;
			str->srclen = got;
		}

		errno = 0;

		if (sock_take_line(lineptr, n, &pos, str))
			break;

		if (errno == ENOMEM)
			return -1;
	}

	if (!pos)
		return -1;

	(*lineptr)[pos] = '\0';
	return (int)pos;
}

// Ends a wait on the socket from another thread: reads find end of file. The descriptor stays open, so its number
// isn't reused under the waiter.

void tpl_shutdown_read(stream *str)
{
#if defined(_WIN32)
	shutdown(SOCK_OF(fileno(str->fp_in)), SD_RECEIVE);
#elif !defined(__wasi__)
	shutdown(fileno(str->fp_in), SHUT_RD);
#else
	(void)str;
#endif
}

int tpl_close(stream *str)
{
#if TPL_FEATURE_TLS
	if (str->ssl) {
		if (!str->write_cut) {
			tpl_set_blocking(str);
			tpl_flush(str);
		}

		// A connection drops its own hold on the server context, if it has one; a listening socket the hold its setup took.
		if (str->sslptr)
			tls_close(str->sslptr);
		else
			tls_server_release();

		str->sslptr = NULL;
		str->out_len = 0;				// what TLS had no room for can't go any other way
	}
#endif

	int ok = 1;

	if (!str->is_popen && !str->is_string) {
		if (str->is_socket) {
			// Some may still be buffered, as put_char/2 leaves it, with
			// no room for it at this exact moment. This fd is going
			// away regardless, so there is no cost to blocking here
			// instead of dropping the tail of the stream - unless a
			// write already gave up on a peer that isn't reading, when
			// it could block for ever, for what now has a gap in it.
			str->is_closing = true;

			if (!str->write_cut)
				tpl_set_blocking(str);

			tpl_flush(str);
#if defined(_WIN32)
			// Winsock knows the SOCKET only by its first handle, not fp_out's _dup() of it.
			shutdown(SOCK_OF(fileno(str->fp_in)), SD_BOTH);
#elif !defined(__wasi__)
			shutdown(fileno(str->fp_in), SHUT_RD);
			shutdown(fileno(str->fp_out), SHUT_WR);
#endif
		}

		ok = fclose(str->fp_in);

		if (str->fp_out != str->fp_in)
			fclose(str->fp_out);
	}

	TPL_free(str->out);
	str->out = NULL;
	str->out_len = str->out_size = 0;

	if (str->is_popen) {
#if TPL_FEATURE_PROCESS && !defined(_WIN32) && !defined(__wasi__)
		tpl_pclose(str->fp);
#endif
		ok = 0;
	}

#if TPL_FEATURE_TLS
	hash_stream_free(str);
#endif

	if (str->is_string) {
		SB_free(str->sb);
		ok = 0;
	}

	return ok;
}

// --- SWI-compatible socket helpers -----------------------------------
//
// These three exist for library/socket.pl (see docs/socket-swi-design.md).
// They live here rather than in bif_net.c because this file already owns
// the platform guards and the socket headers; bif_net.c calls tpl_*
// helpers and never touches a syscall directly.

// A datagram socket read that reports WHO sent it. The udp(true) option
// on '$client'/'$server' gives a SOCK_DGRAM socket, but reading it with
// the ordinary stream predicates loses the sender - which is the whole
// point of the UDP interface. Returns bytes read, or -1 with errno set:
// EAGAIN if none came within timeout_ms (0 polls, -1 is no limit), EINTR
// if interrupted, EPIPE if another thread closed the socket. It waits as
// other reads do, as a close or shutdown doesn't wake a recvfrom()
// everywhere; the socket itself may be a blocking one, and stays so.

#if defined(_WIN32) && !defined(MSG_DONTWAIT)
#define MSG_DONTWAIT 0			// polled first instead
#endif

ssize_t tpl_udp_recv(query *q, stream *str, void *buf, size_t buflen, char *host, size_t hostlen, int *port, int timeout_ms)
{
#if !defined(__wasi__)
	const tpl_sock fd = SOCK_OF(fileno(str->fp_in));
	const uint64_t deadline = timeout_ms < 0 ? 0 : monotonic_time_in_usec() + (uint64_t)timeout_ms * 1000;
	struct sockaddr_storage from;
	socklen_t fromlen;
	ssize_t len = -1;

	for (;;) {
#if defined(_WIN32)
		fd_set fds;
		FD_ZERO(&fds);
		FD_SET(fd, &fds);
		struct timeval tv = { 0, 0 };
		const bool ready = select(0, &fds, NULL, NULL, &tv) != 0;
#else
		const bool ready = true;
#endif
		errno = EAGAIN;

		if (ready) {
			fromlen = sizeof(from);
			len = recvfrom(fd, (char*)buf, buflen, MSG_DONTWAIT, (struct sockaddr*)&from, &fromlen);

#if defined(_WIN32)
			// Winsock fills the buffer with what fits of a longer datagram and then fails; POSIX just truncates.
			if ((len < 0) && (WSAGetLastError() == WSAEMSGSIZE))
				len = (ssize_t)buflen;
#endif

			if (len < 0)
				TPL_SOCK_ERRNO();
		}

		if (str->close_pending) {		// a shut socket reads as an empty datagram on Linux
			errno = EPIPE;
			return -1;
		}

		if (len >= 0)
			break;

		if ((errno != EAGAIN) && (errno != EWOULDBLOCK) && (errno != EINTR))
			return -1;

		int r = wait_sock(q, fd, false, str, deadline, false);

		if (r < 0)
			errno = EAGAIN;

		if (r <= 0)
			return -1;
	}

	char svc[32];
	host[0] = svc[0] = '\0';

	if (getnameinfo((struct sockaddr*)&from, fromlen, host, hostlen, svc, sizeof(svc),
			NI_NUMERICHOST|NI_NUMERICSERV) != 0) {
		// The datagram is still good even if we cannot name the peer.
		snprintf(host, hostlen, "unknown");
		*port = 0;
		return len;
	}

	*port = atoi(svc);
	return len;
#else
	return -1;
#endif
}

// Addressed datagram write. Resolves per call rather than caching: a UDP
// socket may send to many peers, so there is no one address to cache.

ssize_t tpl_udp_send(stream *str, const void *buf, size_t len, const char *host, int port)
{
#if !defined(__wasi__)
	tpl_sock fd = SOCK_OF(fileno(str->fp_in));	// the same socket as fp_out's, and on Windows the handle Winsock knows

	// Send in the SOCKET's address family. tpl_server() binds the
	// wildcard address, which typically comes back IPv6 first, so an
	// unbound socket is usually AF_INET6, and sendto() rejects an AF_INET
	// destination like 127.0.0.1 there with EINVAL. Such a destination
	// is sent as its v4-mapped ::ffff:a.b.c.d form instead, built here
	// since NetBSD and OpenBSD getaddrinfo() refuse AI_V4MAPPED.

	struct sockaddr_storage me;
	socklen_t melen = sizeof(me);
	int family = AF_UNSPEC;

	if (getsockname(fd, (struct sockaddr*)&me, &melen) == 0)
		family = me.ss_family;

	struct addrinfo hints, *result, *rp;
	memset(&hints, 0, sizeof(hints));
	hints.ai_family = family == AF_INET ? AF_INET : AF_UNSPEC;
	hints.ai_socktype = SOCK_DGRAM;
	char svc[20];
	snprintf(svc, sizeof(svc), "%d", port);
	int status;

	if ((status = getaddrinfo(host, svc, &hints, &result)) != 0) {
		errno = (status == EAI_NONAME) ? ENOENT : EADDRNOTAVAIL;
		return -1;
	}

	ssize_t sent = -1;
	errno = EAFNOSUPPORT;	// should no address be in the socket's family

	for (rp = result; rp != NULL; rp = rp->ai_next) {
		const struct sockaddr *to = rp->ai_addr;
		socklen_t tolen = (socklen_t)rp->ai_addrlen;
		struct sockaddr_in6 mapped;

		if ((family == AF_INET6) && (rp->ai_family == AF_INET)) {
			const struct sockaddr_in *v4 = (const struct sockaddr_in*)rp->ai_addr;
			memset(&mapped, 0, sizeof(mapped));
#ifdef SIN6_LEN
			mapped.sin6_len = sizeof(mapped);
#endif
			mapped.sin6_family = AF_INET6;
			mapped.sin6_port = v4->sin_port;
			mapped.sin6_addr.s6_addr[10] = mapped.sin6_addr.s6_addr[11] = 0xff;
			memcpy(&mapped.sin6_addr.s6_addr[12], &v4->sin_addr, 4);
			to = (const struct sockaddr*)&mapped;
			tolen = sizeof(mapped);
		} else if ((family != AF_UNSPEC) && (rp->ai_family != family))
			continue;

		sent = sendto(fd, (const char*)buf, len, 0, to, tolen);

		if (sent >= 0)
			break;

		TPL_SOCK_ERRNO();

		// '$client' with udp(true) calls connect(), and BSD/macOS reject
		// sendto() with an explicit destination on a connected socket.
		// A connected datagram socket can only reach its peer anyway, so
		// the destination is either that peer or unreachable - send() is
		// the right call and gives the same result.

		if (errno == EISCONN) {
			sent = send(fd, (const char*)buf, len, 0);

			if (sent >= 0)
				break;
		}
	}

	freeaddrinfo(result);
	return sent;
#else
	return -1;
#endif
}

// Name to numeric address, without opening a connection. '$client'
// reports the hostname it was given, not a resolved one, so there was
// previously no way to resolve a name at all.

bool tpl_host_address(const char *hostname, char *ip, size_t iplen)
{
#if !defined(__wasi__)
#if defined(_WIN32)
	if (!tpl_wsa_start())
		return false;
#endif
	struct addrinfo hints, *result;
	memset(&hints, 0, sizeof(hints));
	hints.ai_family = AF_UNSPEC;
	hints.ai_socktype = SOCK_STREAM;

	if (getaddrinfo(hostname, NULL, &hints, &result) != 0)
		return false;

	bool ok = getnameinfo(result->ai_addr, result->ai_addrlen, ip, iplen,
			NULL, 0, NI_NUMERICHOST) == 0;
	freeaddrinfo(result);
	return ok;
#else
	return false;
#endif
}

// Every address the resolver gives for hostname, as numeric strings and each
// once, so a caller can vet them all before connecting to one of them.

unsigned tpl_host_addresses(const char *hostname, char ips[][64], unsigned max)
{
#if !defined(__wasi__)
#if defined(_WIN32)
	if (!tpl_wsa_start())
		return 0;
#endif
	struct addrinfo hints, *result;
	memset(&hints, 0, sizeof(hints));
	hints.ai_family = AF_UNSPEC;
	hints.ai_socktype = SOCK_STREAM;

	if (getaddrinfo(hostname, NULL, &hints, &result) != 0)
		return 0;

	unsigned n = 0;

	for (struct addrinfo *rp = result; rp && (n < max); rp = rp->ai_next) {
		if (getnameinfo(rp->ai_addr, rp->ai_addrlen, ips[n], 64, NULL, 0, NI_NUMERICHOST))
			continue;

		bool seen = false;

		for (unsigned i = 0; (i < n) && !seen; i++)
			seen = !strcmp(ips[i], ips[n]);

		if (!seen)
			n++;
	}

	freeaddrinfo(result);
	return n;
#else
	(void) hostname;
	(void) ips;
	(void) max;
	return 0;
#endif
}

// Maps errno onto the lowercase symbol SWI's socket_error/2 reports, so
// bif_net.c can name a failure without knowing the platform's constants.
// Anything unrecognised comes back as `unknown`.

const char *tpl_socket_errname(int err)
{
	switch (err) {
#if !defined(__wasi__)
	case EADDRINUSE: return "eaddrinuse";
	case EADDRNOTAVAIL: return "eaddrnotavail";
	case EAFNOSUPPORT: return "eafnosupport";
	case EACCES: return "eacces";
	case ECONNREFUSED: return "econnrefused";
	case ECONNRESET: return "econnreset";
	case EHOSTUNREACH: return "ehostunreach";
	case ENETUNREACH: return "enetunreach";
	case ETIMEDOUT: return "etimedout";
	case EPIPE: return "epipe";
	case EAGAIN: return "eagain";
	case EINVAL: return "einval";
	case EMFILE: return "emfile";
	case ENFILE: return "enfile";
	case ENOENT: return "enoent";
	case EISCONN: return "eisconn";
#endif
	default: break;
	}

	return "unknown";
}
