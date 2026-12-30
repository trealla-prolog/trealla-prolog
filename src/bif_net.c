#define _XOPEN_SOURCE 700
#include <ctype.h>
#include <errno.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#include "files.h"
#include "network.h"
#include "prolog.h"
#include "query.h"

static void copy_host(char hostname[1024], const char *src, size_t len)
{
	if (len > 1023)
		len = 1023;

	memcpy(hostname, src, len);
	hostname[len] = '\0';
}

// Host:Port as text that reads back, an IPv6 host bracketed: a socket stream's name.

static void host_port_name(char *buf, size_t size, const char *hostname, unsigned port)
{
	snprintf(buf, size, strchr(hostname, ':') ? "[%s]:%u" : "%s:%u", hostname, port);
}

// The Host:Port term the socket libraries pass: an atom host, and an integer port or a variable for a server to bind.
// Leaves the port in *c, or what is wrong in *c and *err, *type for the caller to raise.

typedef struct { cell *c; pl_ctx c_ctx; const char *err, *type; } host_port;

static bool get_host_port(query *q, cell *p1, pl_ctx p1_ctx, char hostname[1024], host_port *hp)
{
	cell *h = deref(q, p1+1, p1_ctx);
	pl_ctx h_ctx = q->latest_ctx;
	hp->c = deref(q, p1+2, p1_ctx);
	hp->c_ctx = q->latest_ctx;
	hp->err = NULL;

	if (!is_atom(h)) {
		hp->c = h;
		hp->c_ctx = h_ctx;
		hp->err = "type_error";
		hp->type = "atom";
	} else if (!is_var(hp->c) && !is_smallint(hp->c)) {
		hp->err = "type_error";
		hp->type = "integer";
	} else if (is_smallint(hp->c) && ((get_smallint(hp->c) < 0) || (get_smallint(hp->c) > 65535))) {
		hp->err = "domain_error";
		hp->type = "port";
	} else
		copy_host(hostname, C_STR(q, h), C_STRLEN(q, h));

	return !hp->err;
}

// A source's text, a chars list's included: copied as an atom, a list's was its functor's, so a socket was named '.'

static char *source_text(query *q, cell *c, pl_ctx c_ctx)
{
	return is_iso_list(c) ? chars_list_to_string(q, c, c_ctx) : DUP_STRING(q, c);
}

static bool is_host_port(query *q, cell *c)
{
	return is_compound(c) && (get_arity(c) == 2) && !CMP_STRING_TO_CSTR(q, c, ":");
}

static void parse_host(const char *src, char hostname[1024], char path[4096], unsigned *port, int *ssl, int *domain)
{
	if (!strncmp(src, "https://", 8)) {
		src += 8;
		*ssl = 1;
		*port = 443;
	} else if (!strncmp(src, "http://", 7)) {
		src += 7;
		*ssl = 0;
		*port = 80;
	} else if (!strncmp(src, "unix://", 7)) {
		src += 7;
		*domain = 1;

		// The remainder is a filesystem path, not host/port/path. Take it
		// verbatim - the parsing below would split it at the first slash
		// and then strip the leading one, silently turning an absolute
		// path into a relative one.

		snprintf(path, 4096, "%s", src);
		hostname[0] = '\0';
		*port = 0;
		return;
	}

	// One colon parts host and port, and a leading one gives the port alone. An IPv6 literal has two or more, so it
	// takes a port only bracketed, as in a URL ([::1]:8080), and is otherwise all host. No sscanf scansets: Cosmopolitan's fail.

	size_t span = strcspn(src, "/");
	const char *colon = memchr(src, ':', span);
	const char *rbracket = (*src == '[') ? memchr(src, ']', span) : NULL;
	const char *rest;

	if (rbracket) {
		copy_host(hostname, src + 1, rbracket - src - 1);
		rest = rbracket + 1;
	} else if (colon && memchr(colon + 1, ':', span - (colon + 1 - src))) {
		copy_host(hostname, src, span);
		rest = src + span;
	} else {
		size_t len = colon ? (size_t)(colon - src) : span;

		if (len)
			copy_host(hostname, src, len);

		rest = src + len;
	}

	if (*rest == ':')
		sscanf(rest, ":%u%4095s", port, path);
	else
		sscanf(rest, "%4095s", path);

	hostname[1023] = '\0';
	path[4095] = '\0';

	if (path[0] == '/')
		memmove(path, path+1, strlen(path+1)+1);
}

// A build without TLS refuses it before any socket exists, rather than
// open a plain one or fail obscurely later.

static bool ssl_unavailable(query *q)
{
	cell tmp;
	make_atom(&tmp, new_atom(q->pl, "ssl"));
	return throw_error(q, &tmp, q->st.cur_ctx, "existence_error", "feature");
}

static bool bif_sys_server_3(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,var);
	GET_NEXT_ARG(p3,list_or_nil);
	char hostname[1024], path[4096];
	char *keyfile = "privkey.pem", *certfile = "fullchain.pem";
	int udp = 0, nodelay = 1, ssl = 0, domain = 0, level = 0;
	unsigned port = 80;
	// Left EMPTY rather than defaulting to "localhost", so that
	// tpl_server() can tell "no host given" (bind the wildcard, the
	// historical behaviour) from "host is localhost" (bind loopback
	// only). The alias default below restores "localhost" afterwards.

	hostname[0] = '\0';
	path[0] = '\0';
	char *filename = NULL;

	// A variable or Host:Port is taken as it is, not parsed as text, so an IPv6 host keeps its colons; a variable port
	// is bound to the one the system picks.

	char given[1024] = {0};
	unsigned given_port = 0;
	bool named = false;
	cell *port_var = NULL;
	pl_ctx port_var_ctx = 0;

	if (is_var(p1)) {
		port_var = p1;
		port_var_ctx = p1_ctx;
		named = true;
	} else if (is_host_port(q, p1)) {
		host_port hp;

		if (!get_host_port(q, p1, p1_ctx, given, &hp))
			return throw_error(q, hp.c, hp.c_ctx, hp.err, hp.type);

		if (is_var(hp.c)) {
			port_var = hp.c;
			port_var_ctx = hp.c_ctx;
		} else
			given_port = get_smallint(hp.c);

		named = true;
	} else if (is_atom(p1))
		filename = DUP_STRING(q, p1);
	else if (!is_iso_list(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "source_sink");
	else {
		size_t len = scan_is_chars_list(q, p1, p1_ctx, true);

		if (!len)
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		filename = chars_list_to_string(q, p1, p1_ctx);
	}

	PROLOG_LIST_HANDLER(p3);

	while (is_list(p3)) {
		cell *h = PROLOG_LIST_HEAD(p3);
		cell *c = deref(q, h, p3_ctx);
		pl_ctx c_ctx = q->latest_ctx;

		if (is_compound(c) && (get_arity(c) == 1)) {
			if (!CMP_STRING_TO_CSTR(q, c, "udp")) {
				c = deref(q, c + 1, c_ctx);

				if (is_atom(c))
					udp = !CMP_STRING_TO_CSTR(q, c, "true") ? 1 : 0;
			} else if (!CMP_STRING_TO_CSTR(q, c, "nodelay")) {
				c = deref(q, c + 1, c_ctx);

				if (is_atom(c))
					nodelay = !CMP_STRING_TO_CSTR(q, c, "true") ? 1 : 0;
			} else if (!CMP_STRING_TO_CSTR(q, c, "ssl")) {
				c = deref(q, c + 1, c_ctx);

				if (is_atom(c))
					ssl = !CMP_STRING_TO_CSTR(q, c, "true") ? 1 : 0;
			} else if (!CMP_STRING_TO_CSTR(q, c, "keyfile")) {
				c = deref(q, c + 1, c_ctx);

				CHECKED(end_text(q, &c));

				if (is_atom(c))
					keyfile = C_STR(q, c);
			} else if (!CMP_STRING_TO_CSTR(q, c, "certfile")) {
				c = deref(q, c + 1, c_ctx);

				CHECKED(end_text(q, &c));

				if (is_atom(c))
					certfile = C_STR(q, c);
			} else if (!CMP_STRING_TO_CSTR(q, c, "hostname")) {
				c = deref(q, c + 1, c_ctx);

				if (is_atom(c))
					slicecpy(hostname, sizeof(hostname), C_STR(q, c), C_STRLEN(q, c));
			} else if (!CMP_STRING_TO_CSTR(q, c, "scheme")) {
				c = deref(q, c + 1, c_ctx);

				if (is_atom(c)) {
					ssl = !CMP_STRING_TO_CSTR(q, c, "https") ? 1 : 0;
					port = 443;
				}
			} else if (!CMP_STRING_TO_CSTR(q, c, "port")) {
				c = deref(q, c + 1, c_ctx);

				if (is_integer(c) && !is_int_in(c, 0, 65535)) {
					TPL_free(filename);
					return throw_error(q, c, q->latest_ctx, "domain_error", "port");
				}

				if (is_integer(c))
					port = get_smallint(c);
			} else if (!CMP_STRING_TO_CSTR(q, c, "level")) {
				c = deref(q, c + 1, c_ctx);

				if (is_integer(c))
					level = (int)clamp_int(c, 0, INT_MAX);
			}
		}

		p3 = PROLOG_LIST_TAIL(p3);
		p3 = deref(q, p3, p3_ctx);
		p3_ctx = q->latest_ctx;
	}

	if (named) {
		if (given[0])
			memcpy(hostname, given, sizeof(given));

		port = given_port;
	} else {
		const char *url = filename;
		parse_host(url, hostname, path, &port, &ssl, &domain);
		TPL_free(filename);
	}

	if (ssl && !TPL_FEATURE_TLS)
		return ssl_unavailable(q);

	const char *reason = NULL;
	int fd = domain
		? tpl_domain_server(path, udp)
		: tpl_server(hostname, port, udp, ssl?keyfile:NULL, ssl?certfile:NULL, &reason);

	// The stream alias has always been "localhost" when unspecified.

	if (!hostname[0])
		snprintf(hostname, sizeof(hostname), "localhost");

	// The file that wouldn't load is the culprit, not the address.

	if (fd == -2) {
		cell tmp;
		make_atom(&tmp, new_atom(q->pl, strcmp(reason, "key_load_failed") ? certfile : keyfile));
		return throw_error(q, &tmp, q->st.cur_ctx, "ssl_error", reason);
	}

	if (fd == -1)
		return throw_error(q, p1, p1_ctx, "socket_error", tpl_socket_errname(errno));

	int n = new_stream(q->pl);

	if (n < 0) {
		close(fd);
		return throw_error(q, p1, p1_ctx, "resource_error", "too_many_streams");
	}

	if (port == 0) {
		port = get_local_port(fd);
		cell tmp;
		make_int(&tmp, port);

		if (port_var)
			unify(q, port_var, port_var_ctx, &tmp, q->st.cur_ctx);
		else
			unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}

	char name[1100];

	if (named && given[0])
		host_port_name(name, sizeof(name), given, port);
	else if (named)
		snprintf(name, sizeof(name), ":%u", port);

	stream *str = &q->pl->streams[n];
	CHECKED(str->alias = sl_create((void*)fake_strcmp, (void*)keyfree, NULL));
	sl_app(str->alias, TPL_strdup(hostname), NULL);
	CHECKED(str->filename = named ? TPL_strdup(name) : source_text(q, p1, p1_ctx));
	CHECKED(str->mode = TPL_strdup("update"));
	str->is_socket = true;
	str->nodelay = nodelay;
	str->udp = udp;
	str->ssl = ssl;
	str->level = level;
	str->fp = str->fp_in = fdopen(fd, "r");	// FIX 11: also set fp so $server_tls's fileno(str->fp) works
	str->fp_out = str->fp_in;

	if (str->fp_in == NULL) {
		str->is_active = false;
		close(fd);
		return throw_error(q, p1, p1_ctx, "existence_error", "cannot_open_stream");
	}

	if (!str->ssl && q->is_task)
		tpl_set_nonblocking(str);

	stream_ready(str);
	cell tmp;
	make_int(&tmp, n);
	tmp.flags |= FLAG_INT_STREAM;
	unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	return true;
}

// handshake_ms, unless 0, bounds a TLS handshake as a whole, so a client that connects and says nothing, or too
// little, can't hold the accepting thread for ever: the handshake fails, as one the client gave up on does.

// An accepted connection given up on before it became a stream, as when no descriptor is left for its other half.

static void drop_accepted(stream *str2)
{
	sl_destroy(str2->alias);
	str2->alias = NULL;
	TPL_free(str2->filename);
	str2->filename = NULL;
	TPL_free(str2->mode);
	str2->mode = NULL;
	TPL_free(str2->addr);
	str2->addr = NULL;
	str2->fp = str2->fp_in = str2->fp_out = NULL;
	str2->is_active = false;
}

static bool do_accept(query *q, cell *pstr, pl_ctx pstr_ctx, cell *p1, pl_ctx p1_ctx, unsigned handshake_ms, bool handshake)
{
	int n = get_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	char *peer_addr = NULL;
	int peer_port = 0;
	int fd;

	// Wait in the interruptible slices reads use, so an alarm, an
	// interrupt or thread_cancel/1 reaches a thread blocked here. A
	// listener closed by another thread wakes this with an error, which
	// must be reported, not waited on or turned into a silent failure. A
	// client that gave up before being accepted (ECONNABORTED, or EAGAIN
	// after the wait said ready) is waited past.

	for (;;) {
		if (str->is_closing || str->close_pending || !str->is_active || !str->fp_in) {
			fd = -1;
			break;
		}

		if (!q->is_task && !tpl_wait_fd_readable(q, fileno(str->fp_in), NULL)) {
			if (!str->close_pending)
				return throw_timeout(q);

			fd = -1;
			break;
		}

		if (str->is_closing || str->close_pending || !str->is_active || !str->fp_in) {
			fd = -1;
			break;
		}

		fd = tpl_accept(str, &peer_addr, &peer_port);

		if ((fd != -1) || str->is_closing)
			break;

		if ((errno == EINTR) || (errno == ECONNABORTED))
			continue;

		if (!q->is_task && ((errno == EAGAIN) || (errno == EWOULDBLOCK)))
			continue;

		break;
	}

	if (fd == -1) {
		if (str->is_closing || str->close_pending || !str->is_active)
			return throw_error(q, pstr, pstr_ctx, "existence_error", "stream");

		if (q->is_task && ((errno == EAGAIN) || (errno == EWOULDBLOCK)))
			return do_yield_on_stream(q, str, false);

		return throw_error(q, pstr, pstr_ctx, "socket_error", tpl_socket_errname(errno));
	}

	n = new_stream(q->pl);

	if (n < 0) {
		close(fd);
		TPL_free(peer_addr);
		return throw_error(q, pstr, pstr_ctx, "resource_error", "too_many_streams");
	}

	stream *str2 = &q->pl->streams[n];
	// FIX 13: new_stream() does not allocate the alias skiplist; create it before
	// sl_app() (matching bif_sys_server_3 / bif_sys_client_5).
	CHECKED(str2->alias = sl_create((void*)fake_strcmp, (void*)keyfree, NULL));
	sl_app(str2->alias, TPL_strdup(str->filename), NULL);
	CHECKED(str2->filename = TPL_strdup(str->filename));
	CHECKED(str2->mode = TPL_strdup("update"));
	str2->addr = peer_addr;
	str2->port = peer_port;
	str2->is_socket = true;
	str2->nodelay = str->nodelay;
	str2->udp = str->udp;
	str2->ssl = str->ssl;
	str2->fp = str2->fp_in = fdopen(fd, "r");	// FIX 11: set fp as well

	if (str2->fp_in == NULL) {
		int e = errno;
		close(fd);
		drop_accepted(str2);
		return throw_error(q, pstr, pstr_ctx, "socket_error", tpl_socket_errname(e));
	}

#ifndef __wasi__
	int fd2 = tpl_dup(fd);
	str2->fp_out = fd2 == -1 ? NULL : fdopen(fd2, "w");

	if (str2->fp_out == NULL) {
		int e = errno;
		if (fd2 != -1) close(fd2);
		fclose(str2->fp_in);
		drop_accepted(str2);
		return throw_error(q, pstr, pstr_ctx, "socket_error", tpl_socket_errname(e));
	}
#else
	str2->fp_out = str2->fp_in;
#endif

	if (str->ssl && !handshake) {
		str2->ssl = false;					// a plain socket till '$accept_tls'/2
	} else if (str->ssl) {
		// Closed as a plain socket, which frees what the stream holds: dropping the slot leaked it.
		if (!tpl_accept_ssl(q, str2, handshake_ms)) {
			str2->ssl = false;
			stream_close(q, n);
			return false;
		}
	}

	// Always non-blocking now, TLS too once its handshake is done, not just
	// for a task: a blocking read on this fd cannot be broken out of by a
	// time limit or Ctrl-C (see DESIGN-GUSTTO.md), so a plain synchronous
	// reader needs the same EAGAIN-and-retry path a task already gets. The
	// choice point stays task-only: it exists for do_yield_on_stream()'s
	// retry, which a non-task read handles inline instead (see
	// tpl_getline()/retry_getc() in network.c/bif_streams.c).
	tpl_set_nonblocking(str2);
	stream_ready(str2);

	if (!str->ssl && q->is_task) {
		CHECKED(push_choice(q));
	}

	cell tmp;
	make_int(&tmp, n);
	tmp.flags |= FLAG_INT_STREAM;
	unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	return true;
}

static bool bif_sys_accept_2(query *q)
{
	GET_FIRST_ARG(pstr,stream);
	GET_NEXT_ARG(p1,var);
	return do_accept(q, pstr, pstr_ctx, p1, p1_ctx, 0, true);
}

// '$accept'(+S, -C, +Ms): Ms milliseconds, 0 for none, for a TLS handshake as a whole.

static bool bif_sys_accept_3(query *q)
{
	GET_FIRST_ARG(pstr,stream);
	GET_NEXT_ARG(p1,var);
	GET_NEXT_ARG(p3,integer);
	pl_int v = is_smallint(p3) ? get_smallint(p3) : 0;
	unsigned ms = (v <= 0) ? 0 : (v > 0x7fffffff) ? 0x7fffffff : (unsigned)v;
	return do_accept(q, pstr, pstr_ctx, p1, p1_ctx, ms, true);
}

// '$accept_tcp'(+S, -C): an accept that leaves a TLS server's handshake to '$accept_tls'/2, so a thread of the
// connection's own can wait on a client that says nothing, and the accepting thread doesn't.

static bool bif_sys_accept_tcp_2(query *q)
{
	GET_FIRST_ARG(pstr,stream);
	GET_NEXT_ARG(p1,var);
	return do_accept(q, pstr, pstr_ctx, p1, p1_ctx, 0, false);
}

// '$accept_tls'(+C, +Ms): the server's TLS handshake on a connection '$accept_tcp'/2 took, within Ms milliseconds as
// a whole, 0 for none; fails, leaving C a plain socket to close, if the handshake fails or runs out of time.

static bool bif_sys_accept_tls_2(query *q)
{
	GET_FIRST_ARG(pstr,stream);
	GET_NEXT_ARG(p2,integer);
	int n = get_stream(q, pstr);
	stream *str = &q->pl->streams[n];

	if (!TPL_FEATURE_TLS || !str->is_socket || str->ssl || str->udp)
		return throw_error(q, pstr, pstr_ctx, "permission_error", "accept_tls,stream");

	pl_int v = is_smallint(p2) ? get_smallint(p2) : 0;
	unsigned ms = ((v <= 0) || (v > 0x7fffffff)) ? 0x7fffffff : (unsigned)v;	// the socket is non-blocking, so never 0
	str->ssl = true;

	if (!tpl_accept_ssl(q, str, ms)) {
		str->ssl = false;
		return false;
	}

	return true;
}

static bool bif_sys_client_5(query *q)
{
	GET_FIRST_ARG(p1,source_sink);
	GET_NEXT_ARG(p2,var);
	GET_NEXT_ARG(p3,var);
	GET_NEXT_ARG(p4,var);
	GET_NEXT_ARG(p5,list_or_nil);
	char hostname[1024], path[1024*4];
	char *cafile = NULL, *server_name = NULL;
	int udp = 0, nodelay = 1, ssl = 0, domain = 0, level = 0, verify = 1;
	hostname[0] = path[0] = '\0';
	unsigned port = 80;
	uint64_t timeout_us = 0;
	char *filename = NULL;

	// Host:Port is taken as it is, not parsed as text, so an IPv6 host keeps its colons.

	char given[1024] = {0};
	unsigned given_port = 0;
	bool named = false;

	if (is_atom(p1))
		filename = DUP_STRING(q, p1);
	else if (is_host_port(q, p1)) {
		host_port hp;

		if (!get_host_port(q, p1, p1_ctx, given, &hp))
			return throw_error(q, hp.c, hp.c_ctx, hp.err, hp.type);

		if (is_var(hp.c))
			return throw_error(q, hp.c, hp.c_ctx, "instantiation_error", "args_not_sufficiently_instantiated");

		given_port = get_smallint(hp.c);
		named = true;
	} else if (is_iso_list(p1)) {
		size_t len = scan_is_chars_list(q, p1, p1_ctx, true);

		if (!len)
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		filename = chars_list_to_string(q, p1, p1_ctx);
	} else
		return throw_error(q, p1, p1_ctx, "domain_error", "source_sink");

	PROLOG_LIST_HANDLER(p5);

	while (is_iso_list(p5)) {
		cell *h = PROLOG_LIST_HEAD(p5);
		cell *c = deref(q, h, p5_ctx);
		pl_ctx c_ctx = q->latest_ctx;

		if (is_compound(c) && (get_arity(c) == 1)) {
			if (!CMP_STRING_TO_CSTR(q, c, "udp")) {
				c = deref(q, c + 1, c_ctx);

				if (is_atom(c))
					udp = !CMP_STRING_TO_CSTR(q, c, "true") ? 1 : 0;
			} else if (!CMP_STRING_TO_CSTR(q, c, "nodelay")) {
				c = deref(q, c + 1, c_ctx);

				if (is_atom(c))
					nodelay = !CMP_STRING_TO_CSTR(q, c, "true") ? 1 : 0;
			} else if (!CMP_STRING_TO_CSTR(q, c, "ssl")) {
				c = deref(q, c + 1, c_ctx);

				if (is_atom(c))
					ssl = !CMP_STRING_TO_CSTR(q, c, "true") ? 1 : 0;
			} else if (!CMP_STRING_TO_CSTR(q, c, "cacert")) {
				c = deref(q, c + 1, c_ctx);

				CHECKED(end_text(q, &c));

				if (is_atom(c))
					cafile = C_STR(q, c);
			} else if (!CMP_STRING_TO_CSTR(q, c, "server_name")) {
				c = deref(q, c + 1, c_ctx);

				CHECKED(end_text(q, &c));

				if (is_atom(c))
					server_name = C_STR(q, c);
			} else if (!CMP_STRING_TO_CSTR(q, c, "verify")) {
				c = deref(q, c + 1, c_ctx);

				if (is_atom(c))
					verify = !CMP_STRING_TO_CSTR(q, c, "false") ? 0 : 1;
			} else if (!CMP_STRING_TO_CSTR(q, c, "scheme")) {
				c = deref(q, c + 1, c_ctx);

				if (is_atom(c)) {
					ssl = !CMP_STRING_TO_CSTR(q, c, "https") ? 1 : 0;
					if (ssl) port = 443;
				}
			} else if (!CMP_STRING_TO_CSTR(q, c, "port")) {
				c = deref(q, c + 1, c_ctx);

				if (is_integer(c) && !is_int_in(c, 0, 65535)) {
					TPL_free(filename);
					return throw_error(q, c, q->latest_ctx, "domain_error", "port");
				}

				if (is_integer(c))
					port = (int)get_smallint(c);
			} else if (!CMP_STRING_TO_CSTR(q, c, "level")) {
				c = deref(q, c + 1, c_ctx);

				if (is_integer(c))
					level = (int)clamp_int(c, 0, INT_MAX);
			} else if (!CMP_STRING_TO_CSTR(q, c, "timeout")) {
				c = deref(q, c + 1, c_ctx);
				double secs = is_smallint(c) ? (double)get_smallint(c) : is_float(c) ? get_float(c) : 0.0;

				// Bounds the connect and a TLS handshake; library(sockets) makes it the stream's read timeout too.
				timeout_us = secs <= 0.0 ? 0 : secs >= 1e9 ? UINT64_C(1000000000000000) : (uint64_t)(secs * 1e6);
			}
		}

		p5 = PROLOG_LIST_TAIL(p5);
		p5 = deref(q, p5, p5_ctx);
		p5_ctx = q->latest_ctx;
	}

	char name[1100];

	if (named) {
		memcpy(hostname, given, sizeof(given));
		port = given_port;
		host_port_name(name, sizeof(name), hostname, port);
	} else {
		const char *url = filename;
		parse_host(url, hostname, path, &port, &ssl, &domain);
		TPL_free(filename);
	}

	if (ssl && !TPL_FEATURE_TLS)
		return ssl_unavailable(q);

	// One deadline for the connect, over every address the name has, and the handshake, both waited for as reads
	// are: an interrupt, a time limit, a signal or thread_cancel/1 reaches them.

	uint64_t deadline = timeout_us ? monotonic_time_in_usec() + timeout_us : 0;
	int fd = domain
		? tpl_domain_connect(path, udp)
		: tpl_connect(q, hostname, port, udp, nodelay, deadline);

	if (fd == -1) {
		if (!domain && (errno == EINTR))
			return throw_timeout(q);

		return throw_error(q, p1, p1_ctx, "socket_error", tpl_socket_errname(errno));
	}

	int n = new_stream(q->pl);

	if (n < 0) {
		close(fd);
		return throw_error(q, p1, p1_ctx, "resource_error", "too_many_streams");
	}

	stream *str = &q->pl->streams[n];
	CHECKED(str->alias = sl_create((void*)fake_strcmp, (void*)keyfree, NULL));
	sl_app(str->alias, named ? TPL_strdup(name) : source_text(q, p1, p1_ctx), NULL);
	CHECKED(str->filename = named ? TPL_strdup(name) : source_text(q, p1, p1_ctx));
	CHECKED(str->mode = TPL_strdup("update"));
	str->is_socket = true;
	str->nodelay = nodelay;
	str->udp = udp;
	str->ssl = ssl;
	str->level = level;
	str->fp = str->fp_in = fdopen(fd, "r");
	str->port = port;
	str->addr = TPL_strdup(hostname);

	if (!str->filename || !str->mode) {
		sl_destroy(str->alias);
		TPL_free(str->filename);
		TPL_free(str->mode);
		str->is_active = false;
		return false;
	}

	if (str->fp_in == NULL) {
		str->is_active = false;
		close(fd);
		return throw_error(q, p1, p1_ctx, "existence_error", "cannot_open_stream");
	}

#ifndef __wasi__
	int fd2 = tpl_dup(fd);
	str->fp_out = fdopen(fd2, "w");

	if (str->fp_out == NULL) {
		close(fd2);
		fclose(str->fp_in);
		str->is_active = false;
		return throw_error(q, p1, p1_ctx, "existence_error", "cannot_open_stream");
	}
#else
	str->fp_out = str->fp_in;
#endif

	if (str->ssl) {
		const char *reason;
		// TLS checks and names (SNI) the server as server_name(Host) says, if
		// given, not by the address connected to: a caller can resolve and
		// vet an address itself, connect to just that, and still verify the name.

		if (!tpl_connect_ssl(q, str, server_name ? server_name : hostname, verify, cafile, deadline, &reason)) {
			int err = errno;
			str->ssl = false;
			stream_close(q, n);

			if (!reason && (err == EINTR))
				return throw_timeout(q);

			if (!reason)
				return throw_error(q, p1, p1_ctx, "socket_error", tpl_socket_errname(err));

			return throw_error(q, p1, p1_ctx, "ssl_error", reason);
		}
	}

	// Always non-blocking now, TLS too, not just for a task - see the
	// matching comment in bif_sys_accept_2() above.
	tpl_set_nonblocking(str);
	stream_ready(str);

	cell tmp;
	make_string(&tmp, hostname);
	unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	make_string(&tmp, path);
	unify(q, p3, p3_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	cell tmp2;
	make_int(&tmp2, n);
	tmp2.flags |= FLAG_INT_STREAM;
	unify(q, p4, p4_ctx, &tmp2, q->st.cur_ctx);
	return true;
}

// TLS on an open socket, which is non-blocking: the handshake blocks, as on a new one, then it's put back.

static void *tls_upgrade(stream *str, int fd, const char *hostname, bool is_server, bool verify, const char *cafile, const char **reason)
{
	bool nb = str->sock_nb;

	if (nb)
		tpl_set_blocking(str);

	tpl_flush(str);						// what was written before it goes as it is
	void *ssl = tpl_enable_ssl(fd, hostname, is_server, verify, cafile, reason);

	if (nb)
		tpl_set_nonblocking(str);

	return ssl;
}

static bool bif_sys_server_tls_2(query *q)
{
	GET_FIRST_ARG(pstr,stream);
	GET_NEXT_ARG(p1,atom_or_var);

	if (!TPL_FEATURE_TLS)
		return ssl_unavailable(q);
	int n = get_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	int fd = fileno(str->fp_in);
	const char *reason;
	str->sslptr = tls_upgrade(str, fd, NULL, true, false, NULL, &reason);

	if (!str->sslptr)
		return false;						// FIX 1: bool, not NULL

	str->ssl = true;						// so reads and writes go through TLS, and close shuts it down

	const char *hostname = tpl_servername(str);	// FIX 1: pass the stream, not the SSL*

	if (!hostname)
		return true;

	cell tmp;
	make_cstring(&tmp, hostname);
	// FIX 1: succeed iff the unify succeeds (was inverted).
	bool ok = unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

static bool bif_sys_client_tls_4(query *q)
{
	GET_FIRST_ARG(pstr,stream);
	GET_NEXT_TEXT(p1,atom);
	GET_NEXT_ARG(p2,atom);				// verify: true or false
	GET_NEXT_TEXT(p3,atom_or_var);		// cacert file, else the system store

	if (!TPL_FEATURE_TLS)
		return ssl_unavailable(q);
	int n = get_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	const char *hostname = C_STR(q, p1);
	bool verify = CMP_STRING_TO_CSTR(q, p2, "false") != 0;
	const char *cafile = is_atom(p3) ? C_STR(q, p3) : NULL;
	const char *reason;

	// Stepped on the socket made non-blocking, as '$client'/5's is, so a time limit or thread_cancel/1 reaches it.

	bool nb = str->sock_nb;
	int r = write_out(q, str, NULL, 0, true);		// what was written before it goes as it is

	if (r <= 0)
		return r < 0 ? throw_stream_gone(q, str) : false;

	bool ok = tpl_connect_ssl(q, str, hostname, verify, cafile, 0, &reason);
	int err = errno;

	if (!nb) {
		tpl_set_blocking(str);
		str->sock_nb = false;
	}

	if (!ok && !reason && (err == EINTR))
		return throw_timeout(q);

	if (!ok && !reason)
		return throw_error(q, p1, p1_ctx, "socket_error", tpl_socket_errname(err));

	if (!ok)
		return throw_error(q, p1, p1_ctx, "ssl_error", reason);

	str->ssl = true;						// as $server_tls/2
	return true;
}

static bool bif_sys_current_host_1(query *q)
{
	GET_FIRST_ARG(p1,var);
	char buffer[256];
	const char *host = get_local_hostname(buffer, sizeof(buffer));

	// FIX 12: host is NULL on non-POSIX or on gethostname() failure.
	if (!host)
		return throw_error(q, p1, p1_ctx, "resource_error", "hostname_unavailable");

	cell tmp;
	make_cstring(&tmp, host);
	bool ok = unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

// '$udp_recv'(+Stream, -Data, -Host, -Port, +Options)
//
// Options: max_message_size(+Bytes), default 4096 as SWI has it, and
// encoding(octet).
//
// Data normally comes back as a length-counted string, so an embedded NUL
// survives and library/socket.pl converts per udp_receive/4's as(Type).
// That path is UTF-8 text, though, so it cannot carry arbitrary bytes -
// under encoding(octet) the datagram is returned as a list of raw byte
// values instead, which is what a binary protocol needs.

static bool bif_sys_udp_recv_5(query *q)
{
	GET_FIRST_ARG(pstr,stream);
	GET_NEXT_ARG(p1,var);
	GET_NEXT_ARG(p2,var);
	GET_NEXT_ARG(p3,var);
	GET_NEXT_ARG(p4,list_or_nil);
	int n = get_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	size_t maxlen = 4096;
	bool octet = false;
	int timeout_ms = -1;			// no timeout(_): block as before

	PROLOG_LIST_HANDLER(p4);

	while (is_list(p4)) {
		cell *h = PROLOG_LIST_HEAD(p4);
		cell *c = deref(q, h, p4_ctx);
		pl_ctx c_ctx = q->latest_ctx;

		if (is_compound(c) && (get_arity(c) == 1)
			&& !CMP_STRING_TO_CSTR(q, c, "max_message_size")) {
			cell *arg = deref(q, c+1, c_ctx);

			if (is_smallint(arg) && (get_smallint(arg) > 0))
				maxlen = (size_t)get_smallint(arg);
		}

		if (is_compound(c) && (get_arity(c) == 1)
			&& !CMP_STRING_TO_CSTR(q, c, "encoding")) {
			cell *arg = deref(q, c+1, c_ctx);

			if (is_atom(arg) && !CMP_STRING_TO_CSTR(q, arg, "octet"))
				octet = true;
		}

		if (is_compound(c) && (get_arity(c) == 1)
			&& !CMP_STRING_TO_CSTR(q, c, "timeout")) {
			cell *arg = deref(q, c+1, c_ctx);

			if (is_integer(arg) && !is_negative(arg))
				timeout_ms = (int)clamp_int(arg, 0, INT_MAX);
		}

		p4 = PROLOG_LIST_TAIL(p4);
		p4 = deref(q, p4, p4_ctx);
		p4_ctx = q->latest_ctx;
	}

	// timeout(0) polls and returns at once, which is the non-blocking case;
	// a positive value waits until then. Timing out is reported as
	// socket_error(timeout), which library(socket) turns into a clean
	// failure rather than an exception.

	char *buf = TPL_malloc(maxlen);
	CHECKED(buf);
	char host[256];
	int port = 0;
	ssize_t len = tpl_udp_recv(q, str, buf, maxlen, host, sizeof(host), &port, timeout_ms);

	if (len < 0) {
		int save_errno = errno;
		TPL_free(buf);

		if (str->close_pending)
			return throw_stream_gone(q, str);

		if (save_errno == EINTR)
			return throw_timeout(q);

		return throw_error(q, pstr, pstr_ctx, "socket_error", save_errno == EAGAIN ? "timeout" : tpl_socket_errname(save_errno));
	}

	if (octet) {
		if (!init_tmp_heap(q)) {
			TPL_free(buf);
			return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");
		}

		for (ssize_t i = 0; i < len; i++) {
			cell tmp;
			make_int(&tmp, (unsigned char)buf[i]);
			append_list(q, &tmp);
		}

		TPL_free(buf);
		cell *l = len ? end_list(q) : make_nil();
		CHECKED(l);

		if (!unify(q, p1, p1_ctx, l, q->st.cur_ctx))
			return false;
	} else {
		cell tmp;
		bool ok = make_stringn(&tmp, buf, (size_t)len);
		TPL_free(buf);

		if (!ok)
			return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

		ok = unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
		unshare_cell(&tmp);

		if (!ok)
			return false;
	}

	cell tmp2;
	make_cstring(&tmp2, host);
	bool ok = unify(q, p2, p2_ctx, &tmp2, q->st.cur_ctx);
	unshare_cell(&tmp2);

	if (!ok)
		return false;

	cell tmp3;
	make_int(&tmp3, port);
	return unify(q, p3, p3_ctx, &tmp3, q->st.cur_ctx);
}

// '$udp_send'(+Stream, +Data, +Host, +Port, +Options)
//
// Data may be an atom, a string, or a list of chars/codes, which go out
// as UTF-8. Under encoding(octet) it must instead be a list of byte
// values, sent verbatim - the UTF-8 path would turn byte 255 into two
// bytes on the wire. as(Type) is handled in library/socket.pl, which
// knows the term shapes.

static bool bif_sys_udp_send_5(query *q)
{
	GET_FIRST_ARG(pstr,stream);
	GET_NEXT_ARG(p1,any);
	GET_NEXT_TEXT(p2,atom);
	GET_NEXT_ARG(p3,integer);
	GET_NEXT_ARG(p4,list_or_nil);
	GET_INT(port, p3, 0, 65535, "domain_error", "port", "domain_error", "port");
	int n = get_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	bool octet = false;

	PROLOG_LIST_HANDLER(p4);

	while (is_list(p4)) {
		cell *h = PROLOG_LIST_HEAD(p4);
		cell *c = deref(q, h, p4_ctx);
		pl_ctx c_ctx = q->latest_ctx;

		if (is_compound(c) && (get_arity(c) == 1)
			&& !CMP_STRING_TO_CSTR(q, c, "encoding")) {
			cell *arg = deref(q, c+1, c_ctx);

			if (is_atom(arg) && !CMP_STRING_TO_CSTR(q, arg, "octet"))
				octet = true;
		}

		p4 = PROLOG_LIST_TAIL(p4);
		p4 = deref(q, p4, p4_ctx);
		p4_ctx = q->latest_ctx;
	}

	const char *src;
	size_t len;
	char *tofree = NULL;

	if (octet) {
		size_t cnt = 0, cap = 256;
		char *bytes = TPL_malloc(cap);
		CHECKED(bytes);
		cell *l = p1;
		pl_ctx l_ctx = p1_ctx;
		PROLOG_LIST_HANDLER(l);

		while (is_list(l)) {
			cell *h = deref(q, PROLOG_LIST_HEAD(l), l_ctx);

			if (!is_smallint(h) || (get_smallint(h) < 0) || (get_smallint(h) > 255)) {
				TPL_free(bytes);
				return throw_error(q, h, l_ctx, "type_error", "byte");
			}

			if (cnt == cap) {
				cap *= 2;
				char *tmp = TPL_realloc(bytes, cap);

				if (!tmp) {
					TPL_free(bytes);
					return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");
				}

				bytes = tmp;
			}

			bytes[cnt++] = (char)get_smallint(h);
			l = deref(q, PROLOG_LIST_TAIL(l), l_ctx);
			l_ctx = q->latest_ctx;
		}

		if (!is_nil(l)) {
			TPL_free(bytes);
			return throw_error(q, p1, p1_ctx, "type_error", "list");
		}

		tofree = bytes;
		src = bytes;
		len = cnt;
	} else if (is_atom(p1) || is_string(p1)) {
		src = C_STR(q, p1);
		len = C_STRLEN(q, p1);
	} else if (is_iso_list(p1)) {
		if (!scan_is_chars_list(q, p1, p1_ctx, true))
			return throw_error(q, p1, p1_ctx, "type_error", "text");

		tofree = chars_list_to_string(q, p1, p1_ctx);
		CHECKED(tofree);
		src = tofree;
		len = strlen(tofree);
	} else if (is_nil(p1)) {
		src = "";
		len = 0;
	} else
		return throw_error(q, p1, p1_ctx, "type_error", "text");

	ssize_t sent = tpl_udp_send(str, src, len, C_STR(q, p2), (int)port);
	int save_errno = errno;

	if (tofree)
		TPL_free(tofree);

	if (sent < 0)
		return throw_error(q, pstr, pstr_ctx, "socket_error", tpl_socket_errname(save_errno));

	return true;
}

// '$host_address'(+Host, -Address)
//
// Resolve without connecting. '$client' reports back the hostname it was
// handed, not a resolved address, so there was no way to do this before.

static bool bif_sys_host_address_2(query *q)
{
	GET_FIRST_TEXT(p1,atom);
	GET_NEXT_ARG(p2,var);
	char ip[256];

	if (!tpl_host_address(C_STR(q, p1), ip, sizeof(ip)))
		return false;

	cell tmp;
	make_cstring(&tmp, ip);
	bool ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

// '$host_addresses'(+Host, -Addresses): all of them, for host_address/3.

static bool bif_sys_host_addresses_2(query *q)
{
	GET_FIRST_TEXT(p1,atom);
	GET_NEXT_ARG(p2,var);
	char ips[32][64];
	unsigned n = tpl_host_addresses(C_STR(q, p1), ips, 32);
	CHECKED(init_tmp_heap(q));

	for (unsigned i = 0; i < n; i++) {
		cell tmp;
		make_cstring(&tmp, ips[i]);
		append_list(q, &tmp);
	}

	cell *l = n ? end_list_made(q) : make_nil();
	CHECKED(l);
	return unify(q, p2, p2_ctx, l, q->st.cur_ctx);
}

static bool bif_sys_peer_addr_3(query *q)
{
	GET_FIRST_ARG(pstr,stream);
	GET_NEXT_ARG(p1,var);
	GET_NEXT_ARG(p2,var);
	int n = get_stream(q, pstr);
	stream *str = &q->pl->streams[n];

	// FIX 12: addr is NULL for a listening/server stream.
	if (!str->addr)
		return false;

	cell tmp;
	make_cstring(&tmp, str->addr);
	unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	make_int(&tmp, str->port);
	unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	return true;
}

// '$http_chunked'(+Stream): Stream's reads from here on decode a chunked HTTP body, for library(http/http_open).
static bool bif_sys_http_chunked_1(query *q)
{
	GET_FIRST_ARG(pstr,stream);
	int n = get_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	return tpl_set_chunked(str);
}

builtins g_net_bifs[] =
{
	{"$server", 3, bif_sys_server_3, "+source_sink,--stream,+list", false, false, BLAH},
	{"$accept", 2, bif_sys_accept_2, "+stream,--stream", false, false, BLAH},
	{"$accept", 3, bif_sys_accept_3, "+stream,--stream,+integer", false, false, BLAH},
	{"$accept_tcp", 2, bif_sys_accept_tcp_2, "+stream,--stream", false, false, BLAH},
	{"$accept_tls", 2, bif_sys_accept_tls_2, "+stream,+integer", false, false, BLAH},
	{"$client", 5, bif_sys_client_5, "+source_sink,-atom,-atom,--stream,+list", false, false, BLAH},
	{"$server_tls", 2, bif_sys_server_tls_2, "+stream,-atom", false, false, BLAH},
	{"$client_tls", 4, bif_sys_client_tls_4, "+stream,+atom,+atom,+source_sink", false, false, BLAH},
	{"$current_host", 1, bif_sys_current_host_1, "-atom", false, false, BLAH},
	{"$peer_addr", 3, bif_sys_peer_addr_3, "+stream,-atom,-integer", false, false, BLAH},
	{"$http_chunked", 1, bif_sys_http_chunked_1, "+stream", false, false, BLAH},
	{"$udp_recv", 5, bif_sys_udp_recv_5, "+stream,-string,-atom,-integer,+list", false, false, BLAH},
	{"$udp_send", 5, bif_sys_udp_send_5, "+stream,+term,+atom,+integer,+list", false, false, BLAH},
	{"$host_address", 2, bif_sys_host_address_2, "+atom,-atom", false, false, BLAH},
	{"$host_addresses", 2, bif_sys_host_addresses_2, "+atom,-list", false, false, BLAH},

	{0}
};
