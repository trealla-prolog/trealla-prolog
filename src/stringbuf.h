#pragma once

#include <stdio.h>
#include <string.h>

#include "tpl_features.h"

// A dynamically allocating string buffer.
//
// tmpbuf is a small-buffer optimisation: nothing shorter than this ever
// allocates. It is embedded in a stream, a query and a parser, and 32 more
// live on the stack behind SB(), so the size is a straight trade of memory
// against malloc traffic - and a freestanding build wants that trade the
// other way round, on a board where a fixed stack has no guard page.

#if TPL_FREESTANDING
#define SB_LEN 256			// Initial size
#else
#define SB_LEN 1024			// Initial size
#endif

typedef struct {
	char tmpbuf[SB_LEN];	// No allocs if less than this
	char *buf, *dst;
	size_t buf_size;
	bool oom;				// A try-append hit a failed allocation
} stringbuf;

static inline void sb_init(stringbuf *sb)
{
	sb->buf_size = sizeof(sb->tmpbuf);
	sb->buf = sb->dst = sb->tmpbuf;
	sb->oom = false;
	sb->tmpbuf[0] = '\0';
}

static inline void sb_free(stringbuf *sb)
{
	if (sb->buf != sb->tmpbuf)
		TPL_free(sb->buf);

	sb_init(sb);
}

static inline bool sb_try_grow(stringbuf *sb, size_t len)
{
	size_t offset = sb->dst - sb->buf;

	if (len < (sb->buf_size - offset))
		return true;

	if (len > ((size_t)-1 - sb->buf_size - 1024)) {
		sb->oom = true;
		return false;
	}

	size_t new_size = sb->buf_size + len + 1024;
	char *buf = sb->buf == sb->tmpbuf
		? TPL_malloc(new_size)
		: TPL_realloc(sb->buf, new_size);

	if (!buf) {
		sb->oom = true;
		return false;
	}

	if (sb->buf == sb->tmpbuf)
		memcpy(buf, sb->tmpbuf, offset+1);

	sb->buf = buf;
	sb->dst = buf + offset;
	sb->buf_size = new_size;
	return true;
}

static inline bool sb_try_strcatn(stringbuf *sb, const char *src, size_t len)
{
	if (!sb_try_grow(sb, len))
		return false;

	memcpy(sb->dst, src, len);
	sb->dst += len;
	*sb->dst = '\0';
	return true;
}

static inline bool sb_try_strcat(stringbuf *sb, const char *src)
{
	return sb_try_strcatn(sb, src, strlen(src));
}

// Step back over the last byte written. Never grows, so never fails.

static inline void sb_unget(stringbuf *sb)
{
	if (sb->dst != sb->buf)
		*--sb->dst = '\0';
}

static inline bool sb_try_putchar(stringbuf *sb, int ch)
{
	if (!sb_try_grow(sb, MAX_BYTES_PER_CODEPOINT+1))
		return false;

	sb->dst += put_char_utf8(sb->dst, ch);
	*sb->dst = '\0';
	return true;
}

// A copy of its text, to be freed, in place of the buffer: NULL if there was no memory for either

static inline char *sb_detach(stringbuf *sb)
{
	const size_t len = sb->dst - sb->buf;
	char *dst = sb->oom ? NULL : TPL_malloc(len + 1);

	if (dst) {
		memcpy(dst, sb->buf, len);
		dst[len] = '\0';
	}

	sb_free(sb);
	return dst;
}

#define SB_detach(pr) sb_detach(&pr##_buf)

#define SB(pr) stringbuf pr##_buf; SB_init(pr);

#define SB_alloc(pr,len) SB(pr) sb_try_grow(&pr##_buf, len);

#define SB_strlen(pr) (pr##_buf.dst - pr##_buf.buf)
#define SB_strlen_utf8(pr) strlen_utf8(pr##_buf.buf)

#define SB_truncate(pr,len) {									\
	const char *src = pr##_buf.buf;								\
	for (unsigned i = 0; i < len; i++) {						\
		int ch = get_char_utf8(&src);							\
		if (!ch) break;											\
	}															\
}

#define SB_trim(pr,ch) {										\
	if (SB_strlen(pr)) {										\
		if (pr##_buf.dst[-1] == (ch)) 							\
			*--pr##_buf.dst = '\0';								\
	}															\
}

#define SB_trim_all(pr,ch) {									\
	while (SB_strlen(pr)) {										\
		if (pr##_buf.dst[-1] != (ch)) 							\
			break;												\
		*--pr##_buf.dst = '\0';									\
	}															\
}

// ASCII white space only: no byte of a UTF-8 sequence is a space

#define SB_trim_ws(pr) {										\
	while (SB_strlen(pr)) {										\
		const unsigned char ch_ = pr##_buf.dst[-1];				\
		if ((ch_ >= 0x80) || !isspace(ch_))					\
			break;												\
		*--pr##_buf.dst = '\0';									\
	}															\
}

// An append with no room for it is dropped and SB_oom() is then true, so look there before the text is used

#define SB_strcpy(pr,s) {										\
	pr##_buf.dst = pr##_buf.buf;								\
	SB_strcat(pr, s);											\
}

#define SB_strcat(pr,s) (void)sb_try_strcat(&pr##_buf, s)
#define SB_strcatn(pr,s,len) (void)sb_try_strcatn(&pr##_buf, s, len)
#define SB_fwrite(pr,s,len) (void)sb_try_strcatn(&pr##_buf, s, len)
#define SB_putchar(pr,ch) (void)sb_try_putchar(&pr##_buf, ch)

// NULL is a text there was no memory for

#define SB_strcat_and_free(pr,s) {								\
	char *s2_ = (s);											\
	if (s2_) {													\
		SB_strcat(pr, s2_);										\
		TPL_free(s2_);											\
	} else														\
		pr##_buf.oom = true;									\
}

#define SB_sprintf(pr,fmt,...) {								\
	size_t len = snprintf(NULL, 0, fmt, __VA_ARGS__);			\
	if (sb_try_grow(&pr##_buf, len)) {							\
		snprintf(pr##_buf.dst, len+1, fmt, __VA_ARGS__);		\
		pr##_buf.dst += len;									\
	}															\
}

// Drop everything past an offset taken earlier with SB_strlen()...

#define SB_setlen(pr,n) {										\
	pr##_buf.dst = pr##_buf.buf + (n);							\
	*pr##_buf.dst = '\0';										\
}

#define SB_try_strcatn(pr,s,len) sb_try_strcatn(&pr##_buf, s, len)
#define SB_try_strcat(pr,s) sb_try_strcat(&pr##_buf, s)
#define SB_unget(pr) sb_unget(&pr##_buf)
#define SB_oom(pr) (pr##_buf.oom)
#define SB_try_putchar(pr,ch) sb_try_putchar(&pr##_buf, ch)

#define SB_cstr(pr) (const char*) pr##_buf.buf ? pr##_buf.buf : ""
#define SB_strcmp(pr,s) strcmp(pr##_buf.buf?pr##_buf.buf:"", s)

#define SB_init(pr) sb_init(&pr##_buf)
#define SB_free(pr) sb_free(&pr##_buf)
