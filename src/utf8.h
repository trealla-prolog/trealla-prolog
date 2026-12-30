#pragma once

#include <stdint.h>
#include <stdbool.h>
#include <stdio.h>
#include <ctype.h>
#include <wctype.h>

#define BOM_UTF8 0xFEFF
#define MAX_CODEPOINT 1114111
#define MAX_BYTES_PER_CODEPOINT 6 // Unicode says 4, but max possible is 6
#define REPLACEMENT_CHAR 0xFFFD

// Returned by xgetc_utf8() when the octets read are not a valid UTF-8
// encoding of a character. Distinct from EOF so callers can tell an
// ill-formed sequence from a genuine end of file...

#define UTF8_INVALID (-2)

/*
 * This allows supplying a getter function...
 */

extern int xgetc_utf8(void*, void*);

// As above but never fails: ill-formed input yields U+FFFD. For readers
// that are not required to enforce the encoding...

static inline int xgetc_utf8_lax(void *p0, void *p1)
{
	int ch = xgetc_utf8(p0, p1);
	return ch == UTF8_INVALID ? REPLACEMENT_CHAR : ch;
}

/*
 *  These relate to similar stdc functions...
 */

static inline int getc_utf8(FILE *fp) { return xgetc_utf8_lax(fgetc, fp); }
static inline int fgetc_utf8(FILE *fp) { return xgetc_utf8_lax(fgetc, fp); }

extern size_t strlen_utf8(const char *s);						// returns #chars
extern size_t substrlen_utf8(const char *s, size_t n);			// returns #chars
extern const char *strchr_utf8(const char *s, int ch);
extern const char *strrchr_utf8(const char *s, int ch);

/*
 *  These just get/put a memory buffer...
 */

extern int get_char_utf8(const char **src);
extern int get_char_utf8_to(const char **src, const char *end);	// reads nothing at or past end
extern int peek_char_utf8(const char *src);

// The next character of a string's text, each byte of a byte string's being one

static inline int get_text_char(const char **src, const char *end, bool bytes)
{
	return bytes ? *(const unsigned char*)(*src)++ : get_char_utf8_to(src, end);
}

// ...and the strict forms, which return UTF8_INVALID where
// xgetc_utf8() would. For buffers holding data read from a stream,
// where an ill-formed sequence must be rejected rather than decoded...

extern int get_char_utf8_strict(const char **src);
extern int peek_char_utf8_strict(const char *src);
extern bool char_in_set(const char *set, size_t setlen, int ch);
extern int put_char_utf8(char *dst, int ch);					// returns #bytes
extern int put_len_utf8(int ch);								// returns #bytes
extern bool is_char_utf8(const char *src);
extern size_t len_char_utf8(const char *src);					// returns #bytes

// Character classes from Unicode itself rather than the C library's isw*(), whose tables differ between macOS,
// WASI and Windows and with the locale, so the reader and writer agree everywhere. Layout is Unicode's
// White_Space; the rest come from the table util/gen_unicode.py writes into utf8.c.

enum { UNI_OTHER, UNI_UPPER, UNI_LOWER, UNI_LETTER, UNI_DIGIT, UNI_MARK };	// Lu Lt, Ll, Lm Lo, Nd, Mn Mc

extern int uni_class(int ch);

static inline bool is_space_utf8(int ch)
{
	if (ch < 0x80)
		return (ch == ' ') || ((ch >= '\t') && (ch <= '\r'));

	return (ch == 0x85) || (ch == 0xA0) || (ch == 0x1680) || ((ch >= 0x2000) && (ch <= 0x200A))
		|| (ch == 0x2028) || (ch == 0x2029) || (ch == 0x202F) || (ch == 0x205F) || (ch == 0x3000);
}

// The horizontal ones, for the places the tokenizer counts line breaks separately

static inline bool is_blank_utf8(int ch)
{
	return is_space_utf8(ch) && ((ch < '\n') || (ch > '\r')) && (ch != 0x85) && (ch != 0x2028) && (ch != 0x2029);
}

static inline bool uni_isupper(int ch)
{
	return (ch < 0x80) ? (ch >= 'A') && (ch <= 'Z') : uni_class(ch) == UNI_UPPER;
}

static inline bool uni_islower(int ch)
{
	return (ch < 0x80) ? (ch >= 'a') && (ch <= 'z') : uni_class(ch) == UNI_LOWER;
}

static inline bool uni_isdigit(int ch)
{
	return (ch < 0x80) ? (ch >= '0') && (ch <= '9') : uni_class(ch) == UNI_DIGIT;
}

static inline bool uni_isalpha(int ch)
{
	if (ch < 0x80)
		return ((ch >= 'a') && (ch <= 'z')) || ((ch >= 'A') && (ch <= 'Z'));

	int k = uni_class(ch);
	return (k >= UNI_UPPER) && (k <= UNI_LETTER);
}

static inline bool uni_isalnum(int ch)
{
	return uni_isalpha(ch) || uni_isdigit(ch);
}

static inline bool is_ascii_graph(int ch)
{
	return (ch > ' ') && (ch < 0x7F);
}

// Not iswdigit(), which FreeBSD's and Windows' C libraries make true for other decimal digits such as ١

static inline bool is_ascii_digit(int ch)
{
	return (ch >= '0') && (ch <= '9');
}

// Not isalnum(), isspace() and tolower(), which take a byte of a UTF-8 sequence for a Latin-1 character in macOS's UTF-8 locales

static inline bool is_ascii_alnum(int ch)
{
	return (ch >= 0) && (ch < 0x80) && uni_isalnum(ch);
}

static inline bool is_ascii_space(int ch)
{
	return (ch == ' ') || ((ch >= '\t') && (ch <= '\r'));
}

static inline int ascii_tolower(int ch)
{
	return (ch >= 'A') && (ch <= 'Z') ? ch + ('a' - 'A') : ch;
}

// What may follow an identifier's first letter: letters, digits, marks (a decomposed à is a then U+0300) and _

static inline bool uni_isidcont(int ch)
{
	if (ch < 0x80)
		return uni_isalnum(ch) || (ch == '_');

	return uni_class(ch) != UNI_OTHER;
}

/*
 *  Get indexed char
 */

extern int character_at_pos(const char *src, size_t srclen, size_t i);
extern size_t offset_at_pos(const char *src, size_t srclen, size_t i);
extern size_t pos_at_offset(const char *src, size_t srclen, size_t i);
