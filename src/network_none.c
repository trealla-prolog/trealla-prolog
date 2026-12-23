#include <errno.h>
#include <stdio.h>

#include "network.h"
#include "tpl_features.h"

#if TPL_FREESTANDING
#include "platform/platform.h"
#endif

static int unavailable(void)
{
	errno = ENOSYS;
	return -1;
}

int tpl_getline_fp(char **lineptr, size_t *n, FILE *fp)
{
	if (!lineptr || !n || !fp) {
		errno = EINVAL;
		return -1;
	}

	size_t pos = 0;
	int ch;

	while ((ch = getc(fp)) != EOF) {
		if ((pos + 1) >= *n) {
			size_t new_size = *n ? *n + (*n >> 1) : 128;
			char *new_ptr = TPL_realloc(*lineptr, new_size);

			if (!new_ptr) {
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

	if (!pos)
		return -1;

	(*lineptr)[pos] = '\0';
	return (int)pos;
}

// Only parser.c needs this here: with no sockets nothing is ever
// non-blocking, so a plain line read is the whole of it.

int tpl_getline_nb(char **lineptr, size_t *n, query *q, FILE *fp, stream *str)
{
	(void) q; (void) str;
	return tpl_getline_fp(lineptr, n, fp);
}

int tpl_server(const char *hostname, unsigned port, bool is_udp, const char *keyfile, const char *certfile, const char **reason)
{
	(void)hostname; (void)port; (void)is_udp; (void)keyfile; (void)certfile;
	return unavailable();
}

int tpl_connect(query *q, const char *hostname, unsigned port, bool is_udp, bool is_nodelay, uint64_t deadline)
{
	(void)hostname; (void)port; (void)is_udp; (void)is_nodelay;
	return unavailable();
}

int tpl_domain_server(const char *name, bool is_udp)
{
	(void)name; (void)is_udp;
	return unavailable();
}

int tpl_domain_connect(const char *name, bool is_udp)
{
	(void)name; (void)is_udp;
	return unavailable();
}

int tpl_accept(stream *str, char **addr, int *port)
{
	(void)str; (void)addr; (void)port;
	return unavailable();
}

void tpl_set_nonblocking(stream *str) { (void)str; }
void tpl_set_blocking(stream *str) { (void)str; }

void *tpl_enable_ssl(int fd, const char *hostname, bool is_server, bool verify, const char *cafile, const char **reason)
{
	(void)fd; (void)hostname; (void)is_server; (void)verify; (void)cafile;
	*reason = "unavailable";
	errno = ENOSYS;
	return NULL;
}

bool tpl_accept_ssl(query *q, stream *str, unsigned ms) { (void)q; (void)str; (void)ms; return false; }
bool tpl_connect_ssl(query *q, stream *str, const char *hostname, bool verify, const char *cafile, uint64_t deadline, const char **reason) { (void)q; (void)str; (void)hostname; (void)verify; (void)cafile; (void)deadline; *reason = "unavailable"; return false; }
const char *tpl_servername(stream *str) { (void)str; return NULL; }

size_t tpl_write(const void *ptr, size_t nbytes, stream *str)
{
#if TPL_FREESTANDING
	FILE *fp = str->fp_out ? str->fp_out : str->fp;

	if ((fp == stdout) || (fp == stderr))
		return tpl_platform_console_write(fp == stderr ? TPL_CONSOLE_ERROR : TPL_CONSOLE_OUTPUT,
			ptr, nbytes);
#endif

	return fwrite(ptr, 1, nbytes, str->fp_out ? str->fp_out : str->fp);
}

bool tpl_has_room(stream *str) { (void)str; return true; }
int tpl_flush(stream *str) { return str->fp_out ? fflush(str->fp_out) : 0; }

int tpl_getc(stream *str)
{
	if (str->is_string)
		return string_getc(str);

#if TPL_FREESTANDING
	if (str->fp_in == stdin) {
		unsigned char ch;
		return tpl_platform_console_read(&ch, 1) == 1 ? ch : EOF;
	}
#endif

	return fgetc(str->fp_in);
}

size_t tpl_read(void *ptr, size_t len, stream *str)
{
	if (str->is_string)
		return string_read(ptr, len, str);

#if TPL_FREESTANDING
	if (str->fp_in == stdin)
		return tpl_platform_console_read(ptr, len);
#endif

	return fread(ptr, 1, len, str->fp_in);
}

int tpl_getline(char **lineptr, size_t *n, query *q, stream *str)
{
	if (str->is_string)
		return string_getline(lineptr, n, str);

	(void) q;	// this build has no sockets, so nothing here is ever non-blocking
#if TPL_FREESTANDING
	if (str->fp_in == stdin) {
		if (!lineptr || !n) {
			errno = EINVAL;
			return -1;
		}

		size_t len = 0;

		for (;;) {
			int ch = tpl_getc(str);

			if ((ch == EOF) && !len)
				return -1;

			if ((len + 1) >= *n) {
				size_t cap = *n ? *n * 2 : 128;
				char *tmp = TPL_realloc(*lineptr, cap);

				if (!tmp) {
					errno = ENOMEM;
					return -1;
				}

				*lineptr = tmp;
				*n = cap;
			}

			if (ch == EOF)
				break;

			(*lineptr)[len++] = (char)ch;

			if (ch == '\n')
				break;
		}

		(*lineptr)[len] = '\0';
		return (int)len;
	}
#endif

	return tpl_getline_fp(lineptr, n, str->fp_in);
}

void tpl_shutdown_read(stream *str)
{
	(void)str;
}

int tpl_close(stream *str)
{
	int ok = 1;

	if (!str->is_popen && !str->is_string) {
		if ((str->fp_in == stdin) || (str->fp_in == stdout) || (str->fp_in == stderr))
			return ok;

		ok = fclose(str->fp_in);

		if (str->fp_out != str->fp_in)
			fclose(str->fp_out);
	}

	if (str->is_popen) {
#if TPL_FEATURE_PROCESS && !defined(_WIN32) && !defined(__wasi__)
		tpl_pclose(str->fp);
#endif
		ok = 0;
	}

	if (str->is_string) {
		SB_free(str->sb);
		ok = 0;
	}

	return ok;
}

ssize_t tpl_udp_recv(query *q, stream *str, void *buf, size_t buflen, char *host, size_t hostlen, int *port, int timeout_ms)
{
	(void)q; (void)str; (void)buf; (void)buflen; (void)host; (void)hostlen; (void)port; (void)timeout_ms;
	return unavailable();
}

ssize_t tpl_udp_send(stream *str, const void *buf, size_t len, const char *host, int port)
{
	(void)str; (void)buf; (void)len; (void)host; (void)port;
	return unavailable();
}

const char *tpl_socket_errname(int err) { (void)err; return "unavailable"; }

bool tpl_host_address(const char *hostname, char *ip, size_t iplen)
{
	(void)hostname; (void)ip; (void)iplen;
	errno = ENOSYS;
	return false;
}

unsigned tpl_host_addresses(const char *hostname, char ips[][64], unsigned max)
{
	(void)hostname; (void)ips; (void)max;
	errno = ENOSYS;
	return 0;
}

int get_local_port(int fd) { (void)fd; return unavailable(); }

const char *get_local_hostname(char *hostname, size_t size)
{
	(void)hostname; (void)size;
	errno = ENOSYS;
	return NULL;
}

bool tpl_wait_fd_readable(query *q, int fd, stream *str)
{
	(void)q; (void)fd; (void)str;
	return true;
}

bool tpl_wait_fd_writable(query *q, int fd, stream *str)
{
	(void)q; (void)fd; (void)str;
	return true;
}

bool tpl_wait_fd_rest(query *q, int fd, stream *str) { return tpl_wait_fd_writable(q, fd, str); }
