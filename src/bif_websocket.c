// WebSocket framing (RFC 6455) over a stream's own bytes, for library(http/websocket). See docs/websockets-design.md.

#include <errno.h>
#include <limits.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "network.h"
#include "prolog.h"
#include "query.h"

#if TPL_FEATURE_TLS
#include "tls.h"
#endif

bool os_random_bytes(unsigned char *buf, size_t len);

#define WS_CONTINUATION 0x0
#define WS_TEXT 0x1
#define WS_BINARY 0x2
#define WS_CLOSE 0x8
#define WS_PING 0x9
#define WS_PONG 0xA
#define WS_MAX_CONTROL 125
#define WS_KEEP_BUFFER 65536

struct ws_state_ {
	lock frame_lock;					// a writer's, for the whole frame
	lock io_lock;						// around each read or write call, never while waiting
	unsigned refs;						// the stream's, and each call in progress; under prolog_lock()
	const query *reader;				// whose read is under way, perhaps parked
	uint64_t max_size;
	char *subprotocol;
	bool is_server, closed, close_sent, close_received, broken;
	uint8_t pend[8];					// a character held back on the stream before it became a WebSocket
	unsigned pend_len, pend_pos;

	// The frame being read: its header, then its payload.

	uint8_t hdr[14];
	unsigned hdr_len;
	bool in_payload, fin, masked;
	uint8_t opcode, key[4];
	uint64_t len, got;
	uint8_t ctl[WS_MAX_CONTROL];

	// The data message being put together from its frames.

	char *msg;
	size_t msg_len, msg_cap;
	uint8_t msg_opcode;					// 0 while none is under way
};

static void ws_unref(prolog *pl, ws_state *ws)
{
	prolog_lock(pl);
	bool last = !--ws->refs;
	prolog_unlock(pl);

	if (!last)
		return;

	deinit_lock(&ws->frame_lock);
	deinit_lock(&ws->io_lock);
	TPL_free(ws->subprotocol);
	TPL_free(ws->msg);
	TPL_free(ws);
}

// From stream_close(): a call still in progress finds the WebSocket closed at its next read or write.

void ws_detach(prolog *pl, stream *str)
{
	prolog_lock(pl);
	ws_state *ws = str->ws;
	str->ws = NULL;
	prolog_unlock(pl);

	if (!ws)
		return;

	acquire_lock(&ws->io_lock);
	ws->closed = true;
	release_lock(&ws->io_lock);
	ws_unref(pl, ws);
}

// The stream's WebSocket, refused for a direction its mode lacks: a write to a read-only FILE spoils its read buffer on Windows.

static ws_state *ws_get(query *q, cell *pstr, pl_ctx pstr_ctx, stream **pstr_out, bool output)
{
	int n = get_stream(q, pstr);

	if (n < 0) {
		throw_error(q, pstr, pstr_ctx, "existence_error", "stream");
		return NULL;
	}

	stream *str = &q->pl->streams[n];
	prolog_lock(q->pl);
	ws_state *ws = str->ws;

	if (ws)
		ws->refs++;

	prolog_unlock(q->pl);

	if (!ws) {
		throw_error(q, pstr, pstr_ctx, "domain_error", "websocket");
		return NULL;
	}

	const char *mode = str->mode ? str->mode : "";

	if (output ? !strcmp(mode, "read") : (!strcmp(mode, "write") || !strcmp(mode, "append"))) {
		ws_unref(q->pl, ws);
		throw_error(q, pstr, pstr_ctx, "permission_error", output ? "output,stream" : "input,stream");
		return NULL;
	}

	*pstr_out = str;
	return ws;
}

// Valid UTF-8 by RFC 3629: no overlong forms, no surrogates, nothing past U+10FFFF. NUL is valid.

static bool utf8_valid(const uint8_t *s, size_t n)
{
	size_t i = 0;

	while (i < n) {
		uint8_t c = s[i];

		if (c < 0x80) {
			i++;
			continue;
		}

		unsigned need;
		uint32_t cp, min;

		if ((c & 0xE0) == 0xC0) {
			need = 1; cp = c & 0x1F; min = 0x80;
		} else if ((c & 0xF0) == 0xE0) {
			need = 2; cp = c & 0x0F; min = 0x800;
		} else if ((c & 0xF8) == 0xF0) {
			need = 3; cp = c & 0x07; min = 0x10000;
		} else
			return false;

		if ((n - i - 1) < need)
			return false;

		for (unsigned k = 1; k <= need; k++) {
			uint8_t d = s[i+k];

			if ((d & 0xC0) != 0x80)
				return false;

			cp = (cp << 6) | (d & 0x3F);
		}

		if ((cp < min) || (cp > 0x10FFFF) || ((cp >= 0xD800) && (cp <= 0xDFFF)))
			return false;

		i += need + 1;
	}

	return true;
}

// UTF-8 as a string, "" being [] as it reads.

static bool make_text(cell *tmp, const char *src, size_t n)
{
	if (!n) {
		make_atom(tmp, g_nil_s);
		return true;
	}

	return make_stringn(tmp, src, n);
}

// Bytes as a string of the characters 0..255.

static bool make_byte_string(cell *tmp, const uint8_t *src, size_t n)
{
	size_t high = 0;

	for (size_t i = 0; i < n; i++)
		high += src[i] >= 0x80;

	if (!high)
		return make_text(tmp, (const char*)src, n);

	char *buf = TPL_malloc(n + high + 1);

	if (!buf)
		return false;

	char *dst = buf;

	for (size_t i = 0; i < n; i++)
		dst += put_char_utf8(dst, src[i]);

	bool ok = make_stringn(tmp, buf, dst - buf);
	TPL_free(buf);
	return ok;
}

enum { WS_OK, WS_EOF, WS_STOP };		// WS_STOP: an error is thrown, or a task yields

// Some of the len bytes wanted into dst. Waits for input with no lock held; a task yields instead.

static int ws_recv(query *q, stream *str, ws_state *ws, uint8_t *dst, size_t len, size_t *got)
{
	for (;;) {
		acquire_lock(&ws->io_lock);

		if (ws->closed) {
			release_lock(&ws->io_lock);
			throw_stream_gone(q, str);
			return WS_STOP;
		}

		if (ws->pend_pos < ws->pend_len) {
			size_t n = ws->pend_len - ws->pend_pos;

			if (n > len)
				n = len;

			memcpy(dst, ws->pend + ws->pend_pos, n);
			ws->pend_pos += n;
			release_lock(&ws->io_lock);
			*got = n;
			return WS_OK;
		}

		size_t n = tpl_read(dst, len, str);
		int err = errno;
		bool eof = false, again = false;

		if (!n) {
			eof = stream_eof(str);
			again = !eof && stream_error(str) && ((err == EAGAIN) || (err == EWOULDBLOCK));
			stream_clearerr(str);
		}

		release_lock(&ws->io_lock);

		if (n) {
			*got = n;
			return WS_OK;
		}

		if (err == EINTR) {
			throw_read_timeout(q, str);
			return WS_STOP;
		}

		if (!again)
			return WS_EOF;					// end of file, or the connection failed

		if (q->is_task) {
			errno = err;
			do_yield_on_read(q, str);
			return WS_STOP;
		}

		if (!tpl_wait_fd_readable(q, stream_fileno(str), str)) {
			throw_read_timeout(q, str);
			return WS_STOP;
		}
	}
}

static unsigned ws_header_len(const ws_state *ws)
{
	if (ws->hdr_len < 2)
		return 2;

	unsigned len7 = ws->hdr[1] & 0x7F;
	return 2 + (len7 == 126 ? 2 : len7 == 127 ? 8 : 0) + ((ws->hdr[1] & 0x80) ? 4 : 0);
}

// The header in ws->hdr, checked: NULL, or why it is a protocol error.

static const char *ws_parse_header(ws_state *ws)
{
	const uint8_t *h = ws->hdr;
	ws->fin = (h[0] & 0x80) != 0;
	ws->opcode = h[0] & 0x0F;
	ws->masked = (h[1] & 0x80) != 0;
	unsigned len7 = h[1] & 0x7F, i = 2;

	if (h[0] & 0x70)
		return "reserved_bits";

	switch (ws->opcode) {
	case WS_CONTINUATION: case WS_TEXT: case WS_BINARY:
	case WS_CLOSE: case WS_PING: case WS_PONG:
		break;
	default:
		return "opcode";
	}

	if (ws->masked != ws->is_server)
		return "mask";

	if (len7 == 126) {
		ws->len = ((uint64_t)h[2] << 8) | h[3];
		i = 4;
	} else if (len7 == 127) {
		if (h[2] & 0x80)
			return "length";

		ws->len = 0;

		for (i = 2; i < 10; i++)
			ws->len = (ws->len << 8) | h[i];
	} else
		ws->len = len7;

	if (ws->masked)
		memcpy(ws->key, h + i, 4);

	if (ws->opcode & 0x8) {
		if (!ws->fin)
			return "fragmented_control";

		if (ws->len > WS_MAX_CONTROL)
			return "control_too_long";
	} else if ((ws->opcode == WS_CONTINUATION) && !ws->msg_opcode)
		return "continuation";
	else if ((ws->opcode != WS_CONTINUATION) && ws->msg_opcode)
		return "unfinished_message";

	return NULL;
}

static bool close_code_valid(unsigned code)
{
	return ((code >= 1000) && (code <= 1003))
		|| ((code >= 1007) && (code <= 1014))
		|| ((code >= 3000) && (code <= 4999));
}

typedef struct {
	uint8_t opcode;
	unsigned code;						// a close's, 1005 when it had none
	const uint8_t *data;
	size_t len;
	const char *why;					// a protocol error's reason
} ws_result;

// The next control frame or whole data message.

static int ws_next(query *q, stream *str, ws_state *ws, ws_result *res)
{
	if (ws->broken)
		return WS_EOF;

	for (;;) {
		if (!ws->in_payload) {
			unsigned need;

			while (ws->hdr_len < (need = ws_header_len(ws))) {
				size_t got;
				int st = ws_recv(q, str, ws, ws->hdr + ws->hdr_len, need - ws->hdr_len, &got);

				if ((st == WS_EOF) && !ws->hdr_len) {
					ws->msg_len = 0;
					ws->msg_opcode = 0;
					ws->broken = true;
					return WS_EOF;
				}

				if (st == WS_EOF) {
					res->why = "unexpected_eof";
					ws->broken = true;
					return WS_OK;
				}

				if (st != WS_OK)
					return st;

				ws->hdr_len += got;
			}

			if ((res->why = ws_parse_header(ws)) != NULL) {
				ws->broken = true;
				return WS_OK;
			}

			if (!(ws->opcode & 0x8)) {
				uint64_t total = ws->msg_len + ws->len;

				if ((total > ws->max_size) || (total >= SIZE_MAX)) {
					ws->broken = true;
					cell tmp;
					make_uint(&tmp, total);
					throw_error(q, &tmp, q->st.cur_ctx, "resource_error", "max_message_size");
					return WS_STOP;
				}

				if ((total + 1) > ws->msg_cap) {
					char *buf = TPL_realloc(ws->msg, total + 1);

					if (!buf) {
						ws->broken = true;
						throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");
						return WS_STOP;
					}

					ws->msg = buf;
					ws->msg_cap = total + 1;
				}
			}

			ws->in_payload = true;
			ws->got = 0;
		}

		uint8_t *dst = (ws->opcode & 0x8) ? ws->ctl : (uint8_t*)ws->msg + ws->msg_len;

		while (ws->got < ws->len) {
			size_t got;
			int st = ws_recv(q, str, ws, dst + ws->got, ws->len - ws->got, &got);

			if (st == WS_EOF) {
				res->why = "unexpected_eof";
				ws->broken = true;
				return WS_OK;
			}

			if (st != WS_OK)
				return st;

			ws->got += got;
		}

		if (ws->masked) {
			for (uint64_t i = 0; i < ws->len; i++)
				dst[i] ^= ws->key[i & 3];
		}

		ws->in_payload = false;
		ws->hdr_len = 0;

		if (ws->opcode & 0x8) {
			res->opcode = ws->opcode;
			res->data = ws->ctl;
			res->len = ws->len;

			if (ws->opcode != WS_CLOSE)
				return WS_OK;

			acquire_lock(&ws->io_lock);
			ws->close_received = true;
			release_lock(&ws->io_lock);

			if (!ws->len) {
				res->code = 1005;
				return WS_OK;
			}

			res->code = (ws->ctl[0] << 8) | ws->ctl[1];
			res->data += 2;
			res->len -= 2;

			if (ws->len == 1)
				res->why = "close_payload";
			else if (!close_code_valid(res->code))
				res->why = "close_code";
			else if (!utf8_valid(res->data, res->len))
				res->why = "utf8";

			if (res->why)
				ws->broken = true;

			return WS_OK;
		}

		if (ws->opcode != WS_CONTINUATION)
			ws->msg_opcode = ws->opcode;

		ws->msg_len += ws->len;

		if (!ws->fin)
			continue;

		res->opcode = ws->msg_opcode;
		res->data = (const uint8_t*)ws->msg;
		res->len = ws->msg_len;

		if ((res->opcode == WS_TEXT) && !utf8_valid(res->data, res->len)) {
			res->why = "utf8";
			ws->broken = true;
		}

		return WS_OK;
	}
}

static const char *opcode_name(unsigned opcode)
{
	switch (opcode) {
	case WS_TEXT: return "text";
	case WS_BINARY: return "binary";
	case WS_CLOSE: return "close";
	case WS_PING: return "ping";
	case WS_PONG: return "pong";
	default: return "continuation";
	}
}

static void ws_end_read(ws_state *ws)
{
	acquire_lock(&ws->io_lock);
	ws->reader = NULL;
	release_lock(&ws->io_lock);
}

// '$ws_read'(+S, -Opcode, -Code, -Data): the next message. Opcode is text, binary, ping, pong or close (Code
// its code, else 0), eof at the end of input, or error with Data why it broke the protocol.

static bool bif_sys_ws_read_4(query *q)
{
	GET_FIRST_ARG(pstr,stream_or_alias);
	GET_NEXT_ARG(p1,var);
	GET_NEXT_ARG(p2,var);
	GET_NEXT_ARG(p3,var);
	stream *str;
	ws_state *ws = ws_get(q, pstr, pstr_ctx, &str, false);

	if (!ws)
		return false;

	acquire_lock(&ws->io_lock);
	bool busy = ws->reader && (ws->reader != q);

	if (!busy)
		ws->reader = q;

	release_lock(&ws->io_lock);

	if (busy) {
		ws_unref(q->pl, ws);
		return throw_error(q, pstr, pstr_ctx, "permission_error", "input,busy_stream");
	}

	ws_result res = {0};
	int st = ws_next(q, str, ws, &res);

	if ((st == WS_STOP) && !q->did_throw) {
		ws_unref(q->pl, ws);				// a task parked on the read, which it takes up again
		return false;
	}

	ws_end_read(ws);

	if (st == WS_STOP) {
		ws_unref(q->pl, ws);
		return false;
	}

	cell op, code, data;
	make_int(&code, 0);

	if (st == WS_EOF) {
		make_atom(&op, new_atom(q->pl, "eof"));
		make_atom(&data, g_nil_s);
	} else if (res.why) {
		make_atom(&op, new_atom(q->pl, "error"));
		make_atom(&data, new_atom(q->pl, res.why));
	} else {
		make_atom(&op, new_atom(q->pl, opcode_name(res.opcode)));

		if (res.opcode == WS_CLOSE)
			make_int(&code, res.code);

		bool ok = ((res.opcode == WS_TEXT) || (res.opcode == WS_CLOSE))
			? make_text(&data, (const char*)res.data, res.len)
			: make_byte_string(&data, res.data, res.len);

		if (!(res.opcode & 0x8)) {
			ws->msg_len = 0;
			ws->msg_opcode = 0;

			if (ws->msg_cap > WS_KEEP_BUFFER) {
				TPL_free(ws->msg);
				ws->msg = NULL;
				ws->msg_cap = 0;
			}
		}

		if (!ok) {
			ws_unref(q->pl, ws);
			return throw_error(q, pstr, pstr_ctx, "resource_error", "memory");
		}
	}

	ws_unref(q->pl, ws);
	bool ok = unify(q, p1, p1_ctx, &op, q->st.cur_ctx)
		&& unify(q, p2, p2_ctx, &code, q->st.cur_ctx)
		&& unify(q, p3, p3_ctx, &data, q->st.cur_ctx);
	unshare_cell(&data);
	return ok;
}

// The whole of src out, then flushed. Waits for room with no lock held.

static bool ws_send_bytes(query *q, stream *str, ws_state *ws, const char *src, size_t len)
{
	bool flushed = false;

	while (len || !flushed) {
		bool wait = false, wait_read = false, failed = false;
		acquire_lock(&ws->io_lock);

		if (ws->closed) {
			release_lock(&ws->io_lock);
			return throw_stream_gone(q, str);
		}

		FILE *fp = str->fp_out ? str->fp_out : str->fp;
		int fd = (fp && !str->is_string) ? fileno(fp) : -1;
		errno = 0;

#if TPL_FEATURE_TLS
		if (str->ssl) {
			if (!len)
				flushed = true;
			else {
				int n = tls_write(str->sslptr, src, len > INT_MAX ? INT_MAX : (int)len);

				if (n > 0) {
					src += n;
					len -= n;
				} else if (n == TLS_WANT_WRITE)
					wait = true;
				else if (n == TLS_WANT_READ)
					wait = wait_read = true;
				else
					failed = true;
			}
		} else
#endif
		if (str->is_string || !fp)
			failed = true;
		else if (len) {
			size_t n = fwrite(src, 1, len, fp);
			src += n;
			len -= n;

			if (len) {
				if (ferror(fp) && ((errno == EAGAIN) || (errno == EWOULDBLOCK)))
					wait = true;
				else
					failed = true;

				clearerr(fp);
			}
		} else if (fflush(fp) == EOF) {
			if (ferror(fp) && ((errno == EAGAIN) || (errno == EWOULDBLOCK)))
				wait = true;
			else
				failed = true;

			clearerr(fp);
		} else
			flushed = true;

		release_lock(&ws->io_lock);

		if (failed)
			return throw_stream_gone(q, str);

		if (wait) {
			bool ok = wait_read ? tpl_wait_fd_readable(q, fd, NULL) : tpl_wait_fd_writable(q, fd);

			if (!ok)
				return throw_timeout(q);
		}
	}

	return true;
}

// The bytes of a cell's text, in a new buffer.

static char *cell_text(query *q, cell *c, pl_ctx c_ctx, size_t *len)
{
	if (is_nil(c)) {
		*len = 0;
		return TPL_strdup("");
	}

	if (is_atom(c)) {
		*len = C_STRLEN(q, c);
		char *s = TPL_malloc(*len + 1);

		if (s) {
			memcpy(s, C_STR(q, c), *len);
			s[*len] = '\0';
		}

		return s;
	}

	if (scan_is_chars_list(q, c, c_ctx, true) > 0) {
		char *s = chars_list_to_string(q, c, c_ctx);

		if (s)
			*len = strlen(s);

		return s;
	}

	return NULL;
}

// '$ws_write'(+S, +Opcode, +Code, +Data): one frame, FIN set, masked when a client sends it. Data is text; for
// binary, ping and pong its characters are bytes. A close has Code and Data as its payload, or none if Code is 0.

static bool bif_sys_ws_write_4(query *q)
{
	GET_FIRST_ARG(pstr,stream_or_alias);
	GET_NEXT_ARG(p1,atom);
	GET_NEXT_ARG(p2,integer);
	GET_NEXT_ARG(p3,any);
	unsigned opcode;

	if (!CMP_STRING_TO_CSTR(q, p1, "text"))
		opcode = WS_TEXT;
	else if (!CMP_STRING_TO_CSTR(q, p1, "binary"))
		opcode = WS_BINARY;
	else if (!CMP_STRING_TO_CSTR(q, p1, "close"))
		opcode = WS_CLOSE;
	else if (!CMP_STRING_TO_CSTR(q, p1, "ping"))
		opcode = WS_PING;
	else if (!CMP_STRING_TO_CSTR(q, p1, "pong"))
		opcode = WS_PONG;
	else
		return throw_error(q, p1, p1_ctx, "domain_error", "websocket_opcode");

	size_t tlen;
	char *text = cell_text(q, p3, p3_ctx, &tlen);

	if (!text)
		return throw_error(q, p3, p3_ctx, "type_error", "text");

	// The payload, as bytes: room before it for the header.

	char *buf = TPL_malloc(14 + 2 + tlen);

	if (!buf) {
		TPL_free(text);
		return throw_error(q, p3, p3_ctx, "resource_error", "memory");
	}

	uint8_t *payload = (uint8_t*)buf + 14;
	size_t len = 0;

	if (opcode == WS_CLOSE) {
		int64_t code = is_smallint(p2) ? get_smallint(p2) : -1;

		if (code) {
			if ((code < 1000) || (code > 4999)) {
				TPL_free(text);
				TPL_free(buf);
				return throw_error(q, p2, p2_ctx, "domain_error", "websocket_close_code");
			}

			payload[0] = (code >> 8) & 0xFF;
			payload[1] = code & 0xFF;
			memcpy(payload + 2, text, tlen);
			len = 2 + tlen;
		}
	} else if (opcode == WS_TEXT) {
		memcpy(payload, text, tlen);
		len = tlen;
	} else {
		const char *src = text, *end = text + tlen;

		while (src < end) {
			int ch = get_char_utf8(&src);

			if ((ch < 0) || (ch > 255)) {
				TPL_free(text);
				TPL_free(buf);
				cell tmp;
				make_int(&tmp, ch);
				return throw_error(q, &tmp, q->st.cur_ctx, "type_error", "byte");
			}

			payload[len++] = (uint8_t)ch;
		}
	}

	TPL_free(text);

	if ((opcode & 0x8) && (len > WS_MAX_CONTROL)) {
		TPL_free(buf);
		return throw_error(q, p3, p3_ctx, "domain_error", "websocket_control_payload");
	}

	stream *str;
	ws_state *ws = ws_get(q, pstr, pstr_ctx, &str, true);

	if (!ws) {
		TPL_free(buf);
		return false;
	}

	// The header goes just before the payload: 2 bytes, the extended length, then the mask key.

	unsigned ext = len < 126 ? 0 : len < 65536 ? 2 : 8;
	unsigned hlen = 2 + ext + (ws->is_server ? 0 : 4);
	uint8_t *h = payload - hlen;
	h[0] = 0x80 | opcode;
	h[1] = ext == 0 ? (uint8_t)len : ext == 2 ? 126 : 127;

	for (unsigned i = 0; i < ext; i++)
		h[2+i] = (uint8_t)((uint64_t)len >> (8 * (ext - 1 - i)));

	if (!ws->is_server) {
		uint8_t *key = h + 2 + ext;
		h[1] |= 0x80;

		if (!os_random_bytes(key, 4)) {
			TPL_free(buf);
			ws_unref(q->pl, ws);
			return throw_error(q, pstr, pstr_ctx, "resource_error", "random_bytes");
		}

		for (size_t i = 0; i < len; i++)
			payload[i] ^= key[i & 3];
	}

	acquire_lock(&ws->frame_lock);
	bool ok = ws_send_bytes(q, str, ws, (const char*)h, hlen + len);

	release_lock(&ws->frame_lock);

	if (ok && (opcode == WS_CLOSE)) {
		acquire_lock(&ws->io_lock);
		ws->close_sent = true;
		release_lock(&ws->io_lock);
	}

	TPL_free(buf);
	ws_unref(q->pl, ws);
	return ok;
}

// '$ws_open'(+S, +Mode, +MaxSize, +Subprotocol): S becomes a WebSocket, client or server, taking messages of up to
// MaxSize bytes (or infinite).

static bool bif_sys_ws_open_4(query *q)
{
	GET_FIRST_ARG(pstr,stream_or_alias);
	GET_NEXT_ARG(p1,atom);
	GET_NEXT_ARG(p2,atom_or_integer);
	GET_NEXT_ARG(p3,atom);
	int n = get_stream(q, pstr);

	if (n < 0)
		return throw_error(q, pstr, pstr_ctx, "existence_error", "stream");

	stream *str = &q->pl->streams[n];
	bool is_server;

	if (!CMP_STRING_TO_CSTR(q, p1, "server"))
		is_server = true;
	else if (!CMP_STRING_TO_CSTR(q, p1, "client"))
		is_server = false;
	else
		return throw_error(q, p1, p1_ctx, "domain_error", "websocket_mode");

	uint64_t max_size;

	if (is_atom(p2) && !CMP_STRING_TO_CSTR(q, p2, "infinite"))
		max_size = UINT64_MAX;
	else if (is_smallint(p2) && (get_smallint(p2) >= 0))
		max_size = get_smallint(p2);
	else
		return throw_error(q, p2, p2_ctx, "domain_error", "max_message_size");

	ws_state *ws = TPL_calloc(1, sizeof(ws_state));

	if (!ws || !(ws->subprotocol = TPL_strdup(C_STR(q, p3)))) {
		TPL_free(ws);
		return throw_error(q, pstr, pstr_ctx, "resource_error", "memory");
	}

	init_lock(&ws->frame_lock);
	init_lock(&ws->io_lock);
	ws->refs = 1;
	ws->is_server = is_server;
	ws->max_size = max_size;
	prolog_lock(q->pl);
	bool taken = str->ws != NULL;

	if (!taken) {
		str->ws = ws;

		// A character a peek held back is the first of the stream's bytes now.

		if (stream_has_unget(str)) {
			int ch = stream_unget_ch(str);
			ws->pend_len = str->binary ? (ws->pend[0] = (uint8_t)ch, 1) : (unsigned)put_char_utf8((char*)ws->pend, ch);
			stream_clear_unget(str);
		}
	}

	prolog_unlock(q->pl);

	if (taken) {
		ws_unref(q->pl, ws);
		return throw_error(q, pstr, pstr_ctx, "permission_error", "open,websocket");
	}

	return true;
}

// '$ws_state'(+S, -Mode, -Subprotocol, -CloseSent, -CloseReceived): fails unless S is a WebSocket.

static bool bif_sys_ws_state_5(query *q)
{
	GET_FIRST_ARG(pstr,any);
	GET_NEXT_ARG(p1,atom_or_var);
	GET_NEXT_ARG(p2,atom_or_var);
	GET_NEXT_ARG(p3,atom_or_var);
	GET_NEXT_ARG(p4,atom_or_var);
	int n = get_stream(q, pstr);

	if (n < 0)
		return false;

	stream *str = &q->pl->streams[n];
	prolog_lock(q->pl);
	ws_state *ws = str->ws;

	if (ws)
		ws->refs++;

	prolog_unlock(q->pl);

	if (!ws)
		return false;

	acquire_lock(&ws->io_lock);
	bool sent = ws->close_sent, received = ws->close_received;
	release_lock(&ws->io_lock);
	cell mode, sub, c_sent, c_received;
	make_atom(&mode, new_atom(q->pl, ws->is_server ? "server" : "client"));
	make_atom(&sub, new_atom(q->pl, ws->subprotocol));
	make_atom(&c_sent, sent ? g_true_s : g_false_s);
	make_atom(&c_received, received ? g_true_s : g_false_s);
	ws_unref(q->pl, ws);
	return unify(q, p1, p1_ctx, &mode, q->st.cur_ctx)
		&& unify(q, p2, p2_ctx, &sub, q->st.cur_ctx)
		&& unify(q, p3, p3_ctx, &c_sent, q->st.cur_ctx)
		&& unify(q, p4, p4_ctx, &c_received, q->st.cur_ctx);
}

builtins g_websocket_bifs[] =
{
	{"$ws_open", 4, bif_sys_ws_open_4, "+stream,+atom,+integer,+atom", false, false, BLAH},
	{"$ws_read", 4, bif_sys_ws_read_4, "+stream,-atom,-integer,-string", false, false, BLAH},
	{"$ws_write", 4, bif_sys_ws_write_4, "+stream,+atom,+integer,+string", false, false, BLAH},
	{"$ws_state", 5, bif_sys_ws_state_5, "+stream,-atom,-atom,-boolean,-boolean", false, false, BLAH},

	{0}
};
