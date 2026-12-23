#pragma once

#include "internal.h"

// -1 with errno set if the socket fails, or -2 with reason set if TLS can't load the key or certificate.
extern int tpl_server(const char *hostname, unsigned port, bool is_udp, const char *keyfile, const char *certfile, const char **reason);
extern int tpl_connect(query *q, const char *hostname, unsigned port, bool is_udp, bool is_nodelay, uint64_t deadline);

extern int tpl_domain_server(const char *name, bool is_udp);
extern int tpl_domain_connect(const char *name, bool is_udp);

extern int tpl_accept(stream *str, char **addr, int *port);
extern void tpl_set_nonblocking(stream *str);
extern bool tpl_set_chunked(stream *str);
extern void tpl_set_blocking(stream *str);
extern void tpl_shutdown_output(stream *str);
extern void *tpl_enable_ssl(int fd, const char *hostname, bool is_server, bool verify, const char *cafile, const char **reason);
extern bool tpl_accept_ssl(query *q, stream *str, unsigned ms);
extern bool tpl_connect_ssl(query *q, stream *str, const char *hostname, bool verify, const char *cafile, uint64_t deadline, const char **reason);
extern const char *tpl_servername(stream *str);
extern size_t tpl_read(void *ptr, size_t len, stream *str);
extern int tpl_getline(char **lineptr, size_t *n, query *q, stream *str);
extern int tpl_getline_fp(char **lineptr, size_t *n, FILE *fp);
extern int tpl_getline_nb(char **lineptr, size_t *n, query *q, FILE *fp, stream *str);
extern int tpl_getc(stream *str);

// getc() takes the stream's lock for every character. Take it once for the line, or
// read_string/3's whole read, and read unlocked inside: a line of a .dot file went from 30-odd lock pairs to one.

#if defined(_WIN32)
#define TPL_FLOCK(fp) _lock_file(fp)
#define TPL_FUNLOCK(fp) _unlock_file(fp)
#define TPL_GETC_UNLOCKED(fp) _getc_nolock(fp)
#elif defined(__wasi__) || TPL_FREESTANDING

// wasi-libc declares flockfile()/funlockfile() without defining them and bare-metal libcs lack them; neither has threads.

#define TPL_FLOCK(fp) ((void)0)
#define TPL_FUNLOCK(fp) ((void)0)
#define TPL_GETC_UNLOCKED(fp) getc(fp)
#else
#define TPL_FLOCK(fp) flockfile(fp)
#define TPL_FUNLOCK(fp) funlockfile(fp)
#define TPL_GETC_UNLOCKED(fp) getc_unlocked(fp)
#endif


// The bytes taken: if not all, errno is EAGAIN when it has to wait for room, or says what failed.
extern size_t tpl_write(const void *ptr, size_t nbytes, stream *str);

// Sends or writes what is buffered: 0, or EOF with errno as above.
extern int tpl_flush(stream *str);

// Whether a socket has room for something short.
extern bool tpl_has_room(stream *str);
extern int tpl_close(stream *str);
extern void tpl_shutdown_read(stream *str);
extern void tpl_pclose(FILE *fp);

extern ssize_t tpl_udp_recv(query *q, stream *str, void *buf, size_t buflen, char *host, size_t hostlen, int *port, int timeout_ms);
extern ssize_t tpl_udp_send(stream *str, const void *buf, size_t len, const char *host, int port);
extern const char *tpl_socket_errname(int err);
extern bool tpl_host_address(const char *hostname, char *ip, size_t iplen);
extern unsigned tpl_host_addresses(const char *hostname, char ips[][64], unsigned max);

extern int get_local_port(int clientSock);
extern const char *get_local_hostname(char *hostname_buffer, size_t buffer_size);

extern bool tpl_wait_fd_readable(query *q, int fd, stream *str);
extern bool tpl_wait_fd_writable(query *q, int fd, stream *str);
extern bool tpl_wait_fd_rest(query *q, int fd, stream *str);

// An open_string/2 stream's reads, served from its sb.

static inline int string_getc(stream *str)
{
	if (str->str_pos < (size_t)SB_strlen(str->sb))
		return (unsigned char)str->sb_buf.buf[str->str_pos++];

	str->str_eof = true;
	return EOF;
}

static inline size_t string_read(void *ptr, size_t len, stream *str)
{
	size_t avail = SB_strlen(str->sb) - str->str_pos;

	if (len > avail) {
		len = avail;
		str->str_eof = true;
	}

	memcpy(ptr, str->sb_buf.buf + str->str_pos, len);
	str->str_pos += len;
	return len;
}

static inline int string_getline(char **lineptr, size_t *n, stream *str)
{
	const char *src = str->sb_buf.buf + str->str_pos;
	size_t avail = SB_strlen(str->sb) - str->str_pos;

	if (!avail) {
		str->str_eof = true;
		return -1;
	}

	const char *nl = memchr(src, '\n', avail);
	size_t len = nl ? (size_t)(nl - src) + 1 : avail;

	if (!*lineptr || (*n < len + 1)) {
		char *tmp = TPL_realloc(*lineptr, len + 1);

		if (!tmp) {
			errno = ENOMEM;
			return -1;
		}

		*lineptr = tmp;
		*n = len + 1;
	}

	memcpy(*lineptr, src, len);
	(*lineptr)[len] = '\0';
	str->str_pos += len;
	return (int)len;
}
