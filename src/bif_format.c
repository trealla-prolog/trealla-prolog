#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#include "module.h"
#include "network.h"
#include "query.h"

// The digits in radix |radix|, letters upper case when it is negative, after a '-' for a negative value. The last
// decimals digits go after a '.', zero-padded to leave one before it, and sep goes every grouping digits left of it.
// dst needs room for the digits, the padding and the separators.

int format_integer(char *dst, cell *c, int grouping, int sep, int decimals, int radix)
{
	char sbuf[80], *digits = sbuf, *heap = NULL;
	bool neg;

	if (is_smallint(c)) {
		pl_int v = get_smallint(c);
		neg = v < 0;
		sprint_uint(sbuf, sizeof(sbuf), neg ? -(pl_uint)v : (pl_uint)v, radix);
	} else {
		size_t len = mp_int_string_len(&c->val_bigint->ival, abs(radix));
		heap = TPL_malloc(len);
		check_error(heap);
		mp_int_to_string(&c->val_bigint->ival, abs(radix), heap, len);
		neg = *heap == '-';
		digits = heap + neg;

		for (char *s = digits; *s; s++)
			*s = radix < 0 ? toupper((unsigned char)*s) : tolower((unsigned char)*s);
	}

	size_t nd = strlen(digits), fd = decimals > 0 ? decimals : 0;
	size_t pad = (fd && (nd <= fd)) ? fd + 1 - nd : 0, intlen = nd + pad - fd;
	char *d = dst;

	if (neg)
		*d++ = '-';

	for (size_t i = 0; i < nd + pad; i++) {
		if (i == intlen)
			*d++ = '.';

		*d++ = i < pad ? '0' : digits[i - pad];
		size_t left = intlen - 1 - i;

		if ((grouping > 0) && (i < intlen) && left && !(left % grouping))
			*d++ = sep;
	}

	*d = '\0';
	TPL_free(heap);
	return d - dst;
}

typedef struct {
	cell *p;
	pl_ctx p_ctx;
	const char *srcbuf;
	const char *src;
	size_t srclen;
	cell h_tmp[2], t_tmp[2];	// a packed string's characters taken out, used in turn
	unsigned h_next;
}
 list_reader_t;

static bool is_more_data(query *q, list_reader_t *fmt);

static int get_next_char(query *q, list_reader_t *fmt)
{
	// At the end 0, as a string's NUL: a '~' ending a code list read the cell past its [], and named that.
	// A string tail is read as bytes from here, where [0'~|"w"] took its cell for a list's.

	if (!is_more_data(q, fmt))
		return 0;

	if (fmt->src) {
		int len = len_char_utf8(fmt->src);
		int ch = get_char_utf8(&fmt->src);
		fmt->srclen -= len;
		return ch;
	}

	fmt->p = fmt->p + 1;
	cell *head = deref(q, fmt->p, fmt->p_ctx);
	int ch;

	if (is_smallint(head))
		ch = get_smallint(head);
	else if (is_atom(head)) {
		const char *s = C_STR(q, head);
		ch = peek_char_utf8(s);
	} else
		return -1;

	fmt->p = fmt->p + fmt->p->num_cells;
	fmt->p = deref(q, fmt->p, fmt->p_ctx);
	fmt->p_ctx = q->latest_ctx;
	return ch;
}

static cell *get_next_cell(query *q, list_reader_t *fmt, bool *is_var, pl_ctx *ctx)
{
	*is_var = false;

	if (fmt->src || !fmt->p)
		return NULL;

	if (!is_list(fmt->p)) {
		if (is_var(fmt->p))
			*is_var = true;

		return NULL;
	}

	// A packed string has no cells to step through: its characters come out into two of the reader's cells in turn, as ~*c's head and the error's rest outlive the next.

	if (is_string(fmt->p)) {
		cell *head = list_head(fmt->p, &fmt->h_tmp[fmt->h_next]);
		fmt->h_next ^= 1;
		fmt->p = list_tail(fmt->p, &fmt->t_tmp[fmt->p == &fmt->t_tmp[0]]);
		*ctx = fmt->p_ctx;
		return head;
	}

	cell *head = fmt->p + 1;
	cell *tail = head + head->num_cells;

	head = deref(q, head, fmt->p_ctx);
	*ctx = q->latest_ctx;

	fmt->p = deref(q, tail, fmt->p_ctx);
	fmt->p_ctx = q->latest_ctx;
	return head;
}

static bool is_more_data(query *q, list_reader_t *fmt)
{
	if (fmt->src)
		return fmt->srclen;

	if (!fmt->p)
		return false;

	// A list can end in a packed string, as [H|T] does when T was taken
	// from one, so read on from that as bytes.

	if (is_string(fmt->p)) {
		fmt->src = C_STR(q, fmt->p);
		fmt->srclen = C_STRLEN(q, fmt->p);
		return fmt->srclen;
	}

	return is_list(fmt->p);
}

#define CHECK_BUF(len) {									\
	unsigned n = ((len) > 0 ? (len) : 1) + 1;	            \
	if (n >= tmpbuf_free) {									\
		size_t save_offset = dst - tmpbuf;					\
		tmpbuf_size += n;									\
		tmpbuf = TPL_realloc(tmpbuf, (tmpbuf_size*=2));			\
		CHECKED(tmpbuf);							\
		dst = tmpbuf + save_offset;							\
		tmpbuf_free = tmpbuf_size - save_offset;			\
	}                                                       \
	tmpbuf_free -= len;										\
}

// eval(q,c) LOOKS like an assignment but the macro body ends in two
// bare return statements - q->did_throw and is_var. Inside do_format
// that returns past every TPL_free(tmpbuf), leaking the 8 KB format buffer on any arithmetic
// error: format("~d", [X]) with X unbound leaked 8192 bytes per call,
// as did ~c ~e ~E ~f ~g ~G ~D ~r ~R with a non-evaluable argument.
//
// This is the same macro with the buffer released on each exit. It has
// to be a macro too, because it declares p1 in the caller's scope and
// because those returns must return from do_format.

#define FMT_EVAL(p1, c)														\
	CLEANUP cell p1 = is_evaluable(c) || is_builtin(c) ? (call_builtin(q,c,c##_ctx), q->accum) : \
		is_callable(c) ? (call_userfun(q, c, c##_ctx), q->accum) : *c;		\
	q->accum.flags = 0;														\
	q->accum.num_cells = 1;													\
	if (q->did_throw) {														\
		TPL_free(tmpbuf);													\
		return true;														\
	}																		\
	if (is_var(c)) {														\
		TPL_free(tmpbuf);													\
		return throw_error(q, c, q->st.cur_ctx, "instantiation_error", "number"); \
	}

// A format/3 sink's text: atom(A), string(S), chars(Cs) and codes(Cs) packed, and chars(Cs, Tail) and codes(Cs, Tail) as SWI's
// difference lists, the text's list with Tail as its tail. A bound argument is compared, as in SWI.

static bool unify_format_sink(query *q, cell *c, pl_ctx c_ctx, cell *tail, pl_ctx tail_ctx, const char *s, size_t len, bool to_atom, bool to_codes)
{
	cell tmp;

	if (!tail) {
		if (to_atom)
			CHECKED(make_cstringn(&tmp, s, len));
		else if (!len)
			make_atom(&tmp, g_nil_s);
		else {
			CHECKED(make_stringn(&tmp, s, len));

			if (to_codes)
				tmp.flags |= FLAG_CSTR_CODES;
		}

		bool ok = unify(q, c, c_ctx, &tmp, q->st.cur_ctx);
		unshare_cell(&tmp);
		return ok;
	}

	tail = deref(q, tail, tail_ctx);
	tail_ctx = q->latest_ctx;

	if (!len)
		return unify(q, c, c_ctx, tail, tail_ctx);

	CHECKED(init_tmp_heap(q));
	const char *end = s + len;

	while (s < end) {
		const char *start = s;
		int ch = get_char_utf8(&s);

		if (s > end)			// a lead byte at the end may promise more
			s = end;

		if (to_codes)
			make_int(&tmp, ch);
		else
			make_smalln(&tmp, start, s - start);

		CHECKED(append_list(q, &tmp));
	}

	// The tail goes in by reference, as end_list() would put [], so its variables stay those of Tail.
	cell *t = alloc_tmp(q, tail->num_cells);
	CHECKED(t);
	copy_cells_by_ref(t, tail, tail_ctx, tail->num_cells);
	pl_idx num_cells = tmp_heap_used(q);
	cell *l = alloc_heap(q, num_cells);
	CHECKED(l);
	dup_cells(l, get_tmp_heap(q, 0), num_cells);
	l->num_cells = num_cells;
	fix_list(l);
	init_tmp_heap(q);
	return unify(q, c, c_ctx, l, q->st.cur_ctx);
}

bool do_format(query *q, cell *str, pl_ctx str_ctx, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx)
{
	list_reader_t fmt1 = {0}, fmt2 = {0};
	list_reader_t save_fmt1 = {0}, save_fmt2 = {0};
	fmt1.p = p1;
	fmt1.p_ctx = p1_ctx;
	fmt1.srcbuf = is_nil(p1) ? "" : is_atom(p1) ? C_STR(q, p1) : NULL;	// "" is [], not the text []
	fmt1.srclen = is_atom(p1) && !is_nil(p1) ? C_STRLEN(q, p1) : 0;
	fmt1.src = fmt1.srcbuf;
	fmt2.p = p2;
	fmt2.p_ctx = p2_ctx;

	size_t tmpbuf_size = 1024*8;
	char *tmpbuf = TPL_malloc(tmpbuf_size);
	CHECKED(tmpbuf);
	char *dst = tmpbuf;
	*dst = '\0';
	size_t tmpbuf_free = tmpbuf_size;
	bool redo = false, start_of_line = true;

	// ~N goes by what was last written to the stream, not just by this call's own output.

	if (!str)
		start_of_line = !stream_mid_line(q, &q->pl->streams[q->pl->current_output]);
	else if (!is_compound(str)) {
		int n = get_output_stream(q, str);

		if (n >= 0)
			start_of_line = !stream_mid_line(q, &q->pl->streams[n]);
	}

	int tab_at = 1, tabs = 0, diff = 0, last_at = 0, tab_char = ' ';
	int remainder = 0, tabs_seen = 0;
	size_t tab_off = 0;
	save_fmt1 = fmt1;
	save_fmt2 = fmt2;

	bool is_partial = false;

	if (p2 && !check_list(q, p2, p2_ctx, &is_partial, NULL) && is_partial) {
		TPL_free(tmpbuf);
		return throw_error(q, p2, p2_ctx, "instantiation_error", "atom");
	}

	while (is_more_data(q, &fmt1)) {
		int argval = 0, noargval = 1, argval_specified = 0;
		bool count_overflow = false, count_huge = false;
		pl_int count_value = 0;				// a literal count in full, for a radix error, unless count_huge
		const char *line_start = strrchr(tmpbuf, '\n');
		line_start = line_start ? line_start + 1 : tmpbuf;
		int pos = strlen_utf8(line_start) + 1;
		list_reader_t tmp_fmt1 = fmt1, tmp_fmt2 = fmt2;
		int ch = get_next_char(q, &fmt1);

		if (ch != '~') {
			CHECK_BUF(MAX_BYTES_PER_CODEPOINT);
			dst += put_char_utf8(dst, ch);
			start_of_line = ch == '\n';

			if (start_of_line)
				last_at = 0;

			continue;
		}

		ch = get_next_char(q, &fmt1);
		pl_ctx c_ctx = p2_ctx;

		if (ch == '*') {
			bool is_var;
			cell *c = get_next_cell(q, &fmt2, &is_var, &c_ctx);

			if (is_var) {
				TPL_free(tmpbuf);
				return throw_error(q, p2, p2_ctx, "instantiation_error", "atom");
			}

			if (!c) {
				TPL_free(tmpbuf);
				return throw_error(q, make_nil(), p2_ctx, "domain_error", "non_empty_list");
			}

			FMT_EVAL(p1, c);
			c = &p1;

			if (is_float(c) || is_rational(c)) {
				TPL_free(tmpbuf);
				return throw_error(q, c, q->st.cur_ctx, "type_error", "integer");
			}

			if (!is_integer(c)) {
				TPL_free(tmpbuf);
				return throw_error(q, c, q->st.cur_ctx, "type_error", "evaluable");
			}

			// Checked once evaluated, so -(1) is caught too
			if (is_negative(c)) {
				TPL_free(tmpbuf);
				return throw_error(q, p2, p2_ctx, "domain_error", "positive");
			}

			noargval = 0;

			if (!c || !is_integer(c)) {
				TPL_free(tmpbuf);
				return throw_error(q, c, q->st.cur_ctx, "type_error", "integer");
			}

			if (is_bigint(c) || (get_smallint(c) > INT_MAX))
				count_overflow = true;
			else
				argval = get_smallint(c);

			argval_specified = 1;
			ch = get_next_char(q, &fmt1);

			if (((ch == 'r') || (ch == 'R')) && (count_overflow || (argval < 2) || (argval > 36))) {
				TPL_free(tmpbuf);
				return throw_error(q, c, q->st.cur_ctx, "domain_error", "radix");
			}
		} else if (ch == '`') {
			ch = get_next_char(q, &fmt1);
			argval = ch;
			ch = get_next_char(q, &fmt1);
		} else {
			while (is_ascii_digit(ch)) {
				argval_specified = 1;
				noargval = 0;

				if (argval > ((INT_MAX - (ch - '0')) / 10))
					count_overflow = true;

				if (!count_overflow) {
					argval *= 10;
					argval += ch - '0';
				}

				if (count_value > ((INT64_MAX - (ch - '0')) / 10))
					count_huge = true;
				else
					count_value = (count_value * 10) + (ch - '0');

				ch = get_next_char(q, &fmt1);
				continue;
			}
		}

		// The fill for ~t is a character code, refused as for ~c, where one no character has dropped the fill
		if ((ch == 't') && (count_overflow || (argval > 0x10FFFF))) {
			TPL_free(tmpbuf);
			return throw_error(q, p1, p1_ctx, "representation_error", "character_code");
		}

		// A count past an int is a bad radix for ~r or ~R and can't be honoured for the rest, as tab/1 refuses one, where it was cut to a wrong small value
		if (count_overflow) {
			TPL_free(tmpbuf);

			if (((ch == 'r') || (ch == 'R')) && count_huge)
				return throw_error(q, p1, p1_ctx, "representation_error", "max_integer");

			if ((ch == 'r') || (ch == 'R')) {
				cell tmp;
				make_int(&tmp, count_value);
				return throw_error(q, &tmp, q->st.cur_ctx, "domain_error", "radix");
			}

			return throw_error(q, p1, p1_ctx, "resource_error", "memory");
		}

		CHECK_BUF(argval);

		if (ch == 'n') {
			while (argval-- > 1)
				*dst++ = '\n';

			*dst++ = '\n';
			*dst = '\0';
			last_at = 0;
			start_of_line = true;
			continue;
		}

		if (ch == 'N') {
			if (!start_of_line) {
				start_of_line = true;
				CHECK_BUF(1);
				*dst++ = '\n';
				*dst = '\0';
				last_at = 0;
			}

			continue;
		}

		if (ch == 't') {
			if (!redo && !tabs) {
				save_fmt1 = tmp_fmt1;
				save_fmt2 = tmp_fmt2;
				tab_at = pos;
				tab_off = dst - tmpbuf;
				tabs++;
			} else if (!redo) {
				tabs++;
			} else if (redo) {
				tab_char = argval ? argval : ' ';
				tabs_seen++;
				int n = diff + (tabs_seen > tabs - remainder ? 1 : 0);

				for (int i = 0; i < n; i++) {
					CHECK_BUF(MAX_BYTES_PER_CODEPOINT);
					dst += put_char_utf8(dst, tab_char);
				}
			}

			continue;
		}

		if (ch == '|') {
			int at = last_at = argval ? argval : pos - 1;

			if (!tabs) {
				for (int i = 0; i < (at+1)-pos; i++) {
					CHECK_BUF(MAX_BYTES_PER_CODEPOINT);
					dst += put_char_utf8(dst, tab_char);
				}

				continue;
			}

			if (!redo) {
				if (!tabs) {
					tab_at = pos;
					dst = tmpbuf + tab_at - 1;
					diff = (at - pos) + 1;

					for (int i = 0; i < diff; i++) {
						CHECK_BUF(MAX_BYTES_PER_CODEPOINT);
						dst += put_char_utf8(dst, tab_char);
					}
				} else {
					fmt1 = save_fmt1;
					fmt2 = save_fmt2;
					dst = tmpbuf + tab_off;
					*dst = '\0';
					int total = (at - pos) + 1;
					diff = total / tabs;
					remainder = total - (diff * tabs);
					tabs_seen = 0;
				}
			} else {
				tabs = 0;
			}

			redo = !redo;
			continue;
		}

		if (ch == '+') {
			if (!redo) {
				int at = last_at = last_at + (noargval ? 8 : argval);

				if (!tabs) {
					diff = (at - pos) + 1;

					for (int i = 0; i < diff; i++) {
						CHECK_BUF(MAX_BYTES_PER_CODEPOINT);
						dst += put_char_utf8(dst, tab_char);
					}

					continue;
				} else {
					fmt1 = save_fmt1;
					fmt2 = save_fmt2;
					dst = tmpbuf + tab_off;
					*dst = '\0';
					int total = (at - pos) + 1;
					diff = total / tabs;
					remainder = total - (diff * tabs);
					tabs_seen = 0;
				}
			} else {
				tabs = 0;
			}

			redo = !redo;
			continue;
		}

		if (ch == '~') {
			CHECK_BUF(1);
			*dst++ = '~';
			*dst = '\0';
			start_of_line = false;
			continue;
		}

		// An unknown directive is named itself, before an argument is taken for it: ~z, not the a after it, nor no argument
		if ((ch > 0) && ((ch > 127) || !strchr("sceEgGfIdDrRpkqwaWi", ch))) {
			TPL_free(tmpbuf);
			char name[MAX_BYTES_PER_CODEPOINT+1];
			cell tmp;
			make_cstringn(&tmp, name, put_char_utf8(name, ch));
			return throw_error(q, &tmp, q->st.cur_ctx, "existence_error", "format_character");
		}

		if (!p2 || !is_list(p2)) {
			TPL_free(tmpbuf);
			return throw_error(q, make_nil(), q->st.cur_ctx, "domain_error", "non_empty_list");
		}

		bool is_var;
		cell *c = get_next_cell(q, &fmt2, &is_var, &c_ctx);

		if (is_var) {
			TPL_free(tmpbuf);
			return throw_error(q, p2, p2_ctx, "instantiation_error", "atom");
		}

		if (!c) {
			TPL_free(tmpbuf);
			return throw_error(q, make_nil(), p2_ctx, "domain_error", "non_empty_list");
		}

		if (ch == 'i')
			continue;

		start_of_line = false;
		size_t len = 0;

		if ((ch == 'a') && !is_atom(c)) {
			TPL_free(tmpbuf);
			return throw_error(q, c, q->st.cur_ctx, "type_error", "atom");
		}

		switch(ch) {
		case 's':
			if (is_iso_list(c) && !check_list(q, c, c_ctx, &is_partial, NULL) && is_partial) {
				TPL_free(tmpbuf);
				return throw_error(q, c, c_ctx, "instantiation_error", "atom");
			}

			if (is_nil(c)) {
			} else if (is_var(c)) {
				TPL_free(tmpbuf);
				return throw_error(q, c, c_ctx, "instantiation_error", "atom");
			} else if (is_number(c)) {
				TPL_free(tmpbuf);
				return throw_error(q, c, c_ctx, "type_error", "atom");
			} else if (is_atom(c)) {
				int len = noargval ? (int)C_STRLEN_UTF8(c) : MIN_OF(argval, (int)C_STRLEN_UTF8(c));
				const char *src = C_STR(q, c);

				while (len--) {
					int ch = get_char_utf8(&src);
					CHECK_BUF(MAX_BYTES_PER_CODEPOINT);
					dst += put_char_utf8(dst, ch);
					argval--;
				}

				argval -= len;
			} else {
				// A list of codes or chars, all of it: a cyclic one ran memory away, and [0'a,foo] printed af

				if (!check_list(q, c, c_ctx, &is_partial, NULL)) {
					TPL_free(tmpbuf);
					return is_partial ? throw_error(q, c, c_ctx, "instantiation_error", "atom") : throw_error(q, c, c_ctx, "type_error", "list");
				}

				cell *l = c;
				pl_ctx l_ctx = c_ctx;
				PROLOG_LIST_HANDLER(l);

				while (!is_string(c) && is_list(l)) {
					cell *h = PROLOG_LIST_HEAD(l);
					h = deref(q, h, l_ctx);
					pl_ctx h_ctx = q->latest_ctx;
					const char *err = "type_error", *expected = NULL;

					if (is_var(h)) {
						err = "instantiation_error";
						expected = "args_not_sufficiently_instantiated";
					} else if (is_integer(h)) {
						if (is_bigint(h) || (get_smallint(h) < 0) || (get_smallint(h) > MAX_CODEPOINT)) {
							err = "representation_error";
							expected = "character_code";
						}
					} else if (is_atom(h) && !is_string(h)) {
						if (C_STRLEN_UTF8(h) != 1)
							expected = "character";
					} else
						expected = "character_code";

					if (expected) {
						TPL_free(tmpbuf);
						return throw_error(q, h, h_ctx, err, expected);
					}

					l = PROLOG_LIST_TAIL(l);
					l = deref(q, l, l_ctx);
					l_ctx = q->latest_ctx;
				}

				list_reader_t fmt3 = {0};
				fmt3.p = c;
				fmt3.p_ctx = c_ctx;
				int len = noargval ? INT_MAX : argval;

				while (is_more_data(q, &fmt3) && len--) {
					int ch = get_next_char(q, &fmt3);
					CHECK_BUF(MAX_BYTES_PER_CODEPOINT);
					dst += put_char_utf8(dst, ch);
					argval--;
				}

				len = 0;
			}

			while (!noargval && argval--) {
				CHECK_BUF(MAX_BYTES_PER_CODEPOINT);
				dst += put_char_utf8(dst, ' ');
			}

			break;

		case 'c': {
			FMT_EVAL(p1, c);
			c = &p1;

			if (is_float(c) || is_rational(c)) {
				TPL_free(tmpbuf);
				return throw_error(q, c, q->st.cur_ctx, "type_error", "integer");
			}

			if (!is_integer(c)) {
				TPL_free(tmpbuf);
				return throw_error(q, c, q->st.cur_ctx, "type_error", "evaluable");
			}

			// A code no character has, a bigint included, is refused as char_code/2 and GNU refuse it, where it printed nothing
			if (is_bigint(c) || (get_smallint(c) < 0) || (get_smallint(c) > 0x10FFFF)) {
				TPL_free(tmpbuf);
				return throw_error(q, c, q->st.cur_ctx, "representation_error", "character_code");
			}

			// ~0c and ~*c with 0 print none, as in SWI

			for (int cnt = argval_specified ? argval : 1; cnt > 0; cnt--) {
				CHECK_BUF(MAX_BYTES_PER_CODEPOINT);
				dst += put_char_utf8(dst, (int)get_smallint(c));
			}

			len = 0;
			break;
		}
		case 'e':
		case 'E':
		case 'g':
		case 'G':
		case 'f': {
			FMT_EVAL(p1, c);
			c = &p1;

			if (!is_number(c)) {
				TPL_free(tmpbuf);
				return throw_error(q, c, q->st.cur_ctx, "type_error", "evaluable");
			}

			const int places = argval || argval_specified ? argval : 6;

			// Any number, as SWI and Scryer take (#100); ~f prints an integer exactly, as SWI does, not through a double
			if ((ch == 'f') && is_integer(c)) {
				char *tmpbuf2 = print_term_to_strbuf(q, c, 0, 0);
				CHECKED(tmpbuf2, TPL_free(tmpbuf));
				len = strlen(tmpbuf2);
				CHECK_BUF(len + places + 2);
				memcpy(dst, tmpbuf2, len);
				TPL_free(tmpbuf2);

				if (places > 0) {
					dst[len++] = '.';
					memset(dst + len, '0', places);
					len += places;
				}

				dst[len] = '\0';
				break;
			}

			pl_flt d;

			if (!num_to_double(c, &d)) {
				TPL_free(tmpbuf);
				return throw_error(q, c, q->st.cur_ctx, "evaluation_error", "float_overflow");
			}

			len = (places > 0 ? places : 0) + 512;		// a double's 309 digits and more, where 4096 let ~4096f of 1.0e300 run past
			CHECK_BUF(len);
			const char *spec =ch == 'e' ? "%.*e" : ch == 'E' ? "%.*E" : ch == 'g' ? "%.*g" : ch == 'G' ? "%.*G" : "%.*f";
			len = snprintf(dst, len, spec, places, d);
			break;
		}
		case 'I': {
			FMT_EVAL(p1, c);
			c = &p1;

			if (is_float(c) || is_rational(c)) {
				TPL_free(tmpbuf);
				return throw_error(q, c, q->st.cur_ctx, "type_error", "integer");
			}

			if (!is_integer(c)) {
				TPL_free(tmpbuf);
				return throw_error(q, c, q->st.cur_ctx, "type_error", "evaluable");
			}

			char *tmpbuf2 = print_term_to_strbuf(q, c, 0, 0);
			CHECKED(tmpbuf2, TPL_free(tmpbuf));
			len = strlen(tmpbuf2);
			TPL_free(tmpbuf2);
			CHECK_BUF(len*2+1);
			len = format_integer(dst, c, noargval?3:argval, '_', 0, 10);
			break;
		}
		case 'd': {
			FMT_EVAL(p1, c);
			c = &p1;

			if (is_float(c) || is_rational(c)) {
				TPL_free(tmpbuf);
				return throw_error(q, c, q->st.cur_ctx, "type_error", "integer");
			}

			if (!is_integer(c)) {
				TPL_free(tmpbuf);
				return throw_error(q, c, q->st.cur_ctx, "type_error", "evaluable");
			}

			char *tmpbuf2 = print_term_to_strbuf(q, c, 0, 0);
			CHECKED(tmpbuf2, TPL_free(tmpbuf));
			len = strlen(tmpbuf2);
			TPL_free(tmpbuf2);
			CHECK_BUF((len+(noargval?0:argval))*2+3);
			len = format_integer(dst, c, 0, ',', noargval?0:argval, 10);
			break;
		}
		case 'D': {
			FMT_EVAL(p1, c);
			c = &p1;

			if (is_float(c) || is_rational(c)) {
				TPL_free(tmpbuf);
				return throw_error(q, c, q->st.cur_ctx, "type_error", "integer");
			}

			if (!is_integer(c)) {
				TPL_free(tmpbuf);
				return throw_error(q, c, q->st.cur_ctx, "type_error", "evaluable");
			}


			char *tmpbuf2 = print_term_to_strbuf(q, c, 0, 0);
			CHECKED(tmpbuf2, TPL_free(tmpbuf));
			len = strlen(tmpbuf2);
			TPL_free(tmpbuf2);
			CHECK_BUF((len+(noargval?0:argval))*2+3);
			len = format_integer(dst, c, 3, ',', noargval?0:argval, 10);
			break;
		}
		case 'r': {
			if (!noargval && ((argval < 2) || (argval > 36))) {
				TPL_free(tmpbuf);
				cell tmp;
				make_int(&tmp, argval);
				return throw_error(q, &tmp, q->st.cur_ctx, "domain_error", "radix");
			}

			FMT_EVAL(p1, c);
			c = &p1;

			if (is_float(c) || is_rational(c)) {
				TPL_free(tmpbuf);
				return throw_error(q, c, q->st.cur_ctx, "type_error", "integer");
			}

			if (!is_integer(c)) {
				TPL_free(tmpbuf);
				return throw_error(q, c, q->st.cur_ctx, "type_error", "evaluable");
			}

			char *tmpbuf2 = print_term_to_strbuf(q, c, 0, 0);
			CHECKED(tmpbuf2, TPL_free(tmpbuf));
			len = strlen(tmpbuf2);
			TPL_free(tmpbuf2);
			CHECK_BUF(len*10);
			len = format_integer(dst, c, 0, ',', 0, !argval?8:argval);
			break;
		}
		case 'R': {
			if (!noargval && ((argval < 2) || (argval > 36))) {
				TPL_free(tmpbuf);
				cell tmp;
				make_int(&tmp, argval);
				return throw_error(q, &tmp, q->st.cur_ctx, "domain_error", "radix");
			}

			FMT_EVAL(p1, c);
			c = &p1;

			if (is_float(c) || is_rational(c)) {
				TPL_free(tmpbuf);
				return throw_error(q, c, q->st.cur_ctx, "type_error", "integer");
			}

			if (!is_integer(c)) {
				TPL_free(tmpbuf);
				return throw_error(q, c, q->st.cur_ctx, "type_error", "evaluable");
			}

			char *tmpbuf2 = print_term_to_strbuf(q, c, 0, 0);
			CHECKED(tmpbuf2, TPL_free(tmpbuf));
			len = strlen(tmpbuf2);
			TPL_free(tmpbuf2);
			CHECK_BUF(len*10);
			len = format_integer(dst, c, 0, ',', 0, !argval?-8:-argval);
			break;
		}
		case 'p':
			q->portrayed = true;	// print/1: as ~q, with each subterm offered to portray/1 first
			// fallthrough

		case 'k':
		case 'q':
		case 'w':
		case 'a':
		{
			int saveq = q->quoted;
			bool canonical = false, quoted = false;
			q->numbervars = ch != 'k';		// ~k is write_canonical/1, which writes '$VAR'(1) as itself, as SWI and GNU do

			if ((ch != 'q') && (ch != 'p'))
				q->double_quotes = true;

			if (ch == 'k') {
				canonical = true;
			} else if ((ch == 'q') ||(ch == 'p')) {
				quoted = true;
			}

			if (quoted)
				q->quoted = 1;

			if (is_string(c) && !q->quoted)
				q->quoted = -1;

			if (argval)
				q->max_depth = argval;

			if (canonical) {
				q->ignore_ops = true;
				q->quoted = 1;
			}

			size_t n2;
			char *tmpbuf2 = print_term_to_strbufn(q, c, c_ctx, 1, &n2);
			q->portrayed = false;		// the error return below leaves the other options as they were
			CHECKED(tmpbuf2, TPL_free(tmpbuf); clear_write_options(q));

			// A cycle is written with ..., as write/1 writes it; only a deep term the writer had to cut is an error

			if (q->print_deep) {
				TPL_free(tmpbuf2);		// the matching block below frees
				TPL_free(tmpbuf);		// both; this one did not
				return throw_error(q, c, q->st.cur_ctx, "resource_error", "stack");
			}

			len = n2;					// not strlen: an atom may hold a NUL
			CHECK_BUF(len);
			memcpy(dst, tmpbuf2, len+1);
			TPL_free(tmpbuf2);
			clear_write_options(q);
			q->quoted = saveq;
			break;
		}

		case 'W':
		{
			int saveq = q->quoted;
			q->numbervars = true;
			q->double_quotes = true;

			if (argval)
				q->max_depth = argval;

			pl_ctx c2_ctx;
			cell *c2 = get_next_cell(q, &fmt2, &is_var, &c2_ctx);

			if (!c2) {
				TPL_free(tmpbuf);
				return throw_error(q, c, c_ctx, "domain_error", "empty_list1");
			}

			q->flags = q->st.m->flags;
			q->numbervars = false;
			cell *vnames = NULL;
			pl_ctx vnames_ctx;
			PROLOG_LIST_HANDLER(c2);

			while (is_iso_list(c2)) {
				cell *h = PROLOG_LIST_HEAD(c2);
				h = deref(q, h, c2_ctx);
				pl_ctx h_ctx = q->latest_ctx;

				if (!parse_write_params(q, h, h_ctx, &vnames, &vnames_ctx)) {
					TPL_free(tmpbuf);
					clear_write_options(q);
					return true;
				}

				c2 = PROLOG_LIST_TAIL(c2);
				c2 = deref(q, c2, c2_ctx);
				c2_ctx = q->latest_ctx;
			}

			if (is_var(c2)) {
				TPL_free(tmpbuf);
				clear_write_options(q);
				return throw_error(q, c2, c2_ctx, "instantiation_error", "write_option");
			}

			if (!is_nil(c2)) {
				TPL_free(tmpbuf);
				clear_write_options(q);
				return throw_error(q, c2, c2_ctx, "type_error", "list");
			}


			size_t n2;
			char *tmpbuf2 = print_term_to_strbufn(q, c, c_ctx, 1, &n2);
			CHECKED(tmpbuf2, TPL_free(tmpbuf); clear_write_options(q));

			if (q->print_deep) {
				TPL_free(tmpbuf2);
				TPL_free(tmpbuf);
				return throw_error(q, c, q->st.cur_ctx, "resource_error", "stack");
			}

			len = n2;					// not strlen: an atom may hold a NUL
			CHECK_BUF(len);
			memcpy(dst, tmpbuf2, len+1);
			TPL_free(tmpbuf2);
			clear_write_options(q);
			q->quoted = saveq;
			break;
		}

		default:
			TPL_free(tmpbuf);
			return throw_error(q, c, q->st.cur_ctx, "existence_error", "format_character");
		}

		dst += len;
	}

	*dst = '\0';
	size_t len = dst - tmpbuf;

	if (fmt2.p) {
		cell *save_l = fmt2.p;
		pl_ctx save_l_ctx = fmt2.p_ctx, c_ctx;
		bool is_var;
		cell *c = get_next_cell(q, &fmt2, &is_var, &c_ctx);

		if (is_var) {
			TPL_free(tmpbuf);
			return throw_error(q, p2, p2_ctx, "instantiation_error", "atom");
		}

		if (c) {
			TPL_free(tmpbuf);
			return throw_error(q, save_l, save_l_ctx, "domain_error", "empty_list");
		}
	}

	if (str == NULL) {
		int n = q->st.m->pl->current_output;
		stream *str = &q->pl->streams[n];
		const char *tmpsrc = tmpbuf;

		while (len) {
			size_t tmpbuf_free = stream_write(q, tmpsrc, len, str);
			FILE *fp_wr = str->fp_out ? str->fp_out : str->fp;

			if (!tmpbuf_free) {
				if (feof(fp_wr) || ferror(fp_wr)) {
					// A non-task socket is non-blocking now (see
					// bif_net.c), so a zero-progress write here is
					// routinely just EAGAIN - the peer's receive window
					// is full, not a real error - and worth waiting out
					// rather than raising. See the matching comment on
					// bif_sys_bwrite_2() in bif_streams.c for why task
					// queries are not covered by this yet, and for why
					// this checks str->fp_out rather than str->fp (the
					// read side - a different FILE* from what tpl_write()
					// above actually writes through, so this was always
					// dead before).
					if (!q->is_task && ((errno == EAGAIN) || (errno == EWOULDBLOCK))) {
						clearerr(fp_wr);

						if (tpl_wait_fd_writable(q, fileno(fp_wr)))
							continue;
					}

					// An output error must raise, not print to stderr
					// and fail silently...
					TPL_free(tmpbuf);
					return throw_stream_gone(q, str);
				}
			}

			clearerr(fp_wr);
			len -= tmpbuf_free;
			tmpsrc += tmpbuf_free;
		}

		// fp_out, not fp: NetBSD refuses to flush a read-only FILE such as a socket's fp.
		if (str->fp_out && !flush_or_throw(q, str)) {
			TPL_free(tmpbuf);
			return false;
		}
	} else if (is_compound(str)) {
		bool to_atom = !CMP_STRING_TO_CSTR(q, str, "atom"), to_string = !CMP_STRING_TO_CSTR(q, str, "string");
		bool to_chars = !CMP_STRING_TO_CSTR(q, str, "chars"), to_codes = !CMP_STRING_TO_CSTR(q, str, "codes");
		unsigned arity = get_arity(str);

		if (!(((arity == 1) && (to_atom || to_string || to_chars || to_codes)) || ((arity == 2) && (to_chars || to_codes)))) {
			TPL_free(tmpbuf);
			return throw_error(q, str, str_ctx, "type_error", "structure");
		}

		cell *c = deref(q, str+1, str_ctx);
		pl_ctx c_ctx = q->latest_ctx;
		cell *tail = arity == 2 ? str+1+str[1].num_cells : NULL;
		bool ok = unify_format_sink(q, c, c_ctx, tail, str_ctx, tmpbuf, len, to_atom, to_codes);
		TPL_free(tmpbuf);
		return ok;
	} else if (is_output_stream_or_alias(str)) {
		int n = get_output_stream(q, str);
		stream *str = &q->pl->streams[n];
		const char *tmpsrc = tmpbuf;

		while (len) {
			size_t tmpbuf_free = stream_write(q, tmpsrc, len, str);
			FILE *fp_wr = str->fp_out ? str->fp_out : str->fp;

			if (!tmpbuf_free) {
				if (feof(fp_wr) || ferror(fp_wr)) {
					// A non-task socket is non-blocking now (see
					// bif_net.c), so a zero-progress write here is
					// routinely just EAGAIN - the peer's receive window
					// is full, not a real error - and worth waiting out
					// rather than raising. See the matching comment on
					// bif_sys_bwrite_2() in bif_streams.c for why task
					// queries are not covered by this yet, and for why
					// this checks str->fp_out rather than str->fp (the
					// read side - a different FILE* from what tpl_write()
					// above actually writes through, so this was always
					// dead before).
					if (!q->is_task && ((errno == EAGAIN) || (errno == EWOULDBLOCK))) {
						clearerr(fp_wr);

						if (tpl_wait_fd_writable(q, fileno(fp_wr)))
							continue;
					}

					// An output error must raise, not print to stderr
					// and fail silently...
					TPL_free(tmpbuf);
					return throw_stream_gone(q, str);
				}
			}

			clearerr(fp_wr);
			len -= tmpbuf_free;
			tmpsrc += tmpbuf_free;
		}

		if (str->fp_out && !flush_or_throw(q, str)) {
			TPL_free(tmpbuf);
			return false;
		}
	} else {
		TPL_free(tmpbuf);
		return throw_error(q, str, str_ctx, "domain_error", "stream_or_alias");
	}

	TPL_free(tmpbuf);
	return true;
}

static bool bif_format_1(query *q)
{
	GET_FIRST_ARG(p1,atom_or_list);
	int n = q->pl->current_output;
	stream *str = &q->pl->streams[n];

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "output,binary_stream");
	}

	return do_format(q, NULL, 0, p1, p1_ctx, NULL, q->st.cur_ctx);
}

static bool bif_format_2(query *q)
{
	GET_FIRST_ARG(p1,atom_or_list);
	GET_NEXT_ARG(p2,list_or_nil);
	int n = q->pl->current_output;
	stream *str = &q->pl->streams[n];

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "output,binary_stream");
	}

	return do_format(q, NULL, 0, p1, p1_ctx, !is_nil(p2)?p2:NULL, p2_ctx);
}

static bool bif_format_3(query *q)
{
	GET_FIRST_ARG(pstr,any);
	GET_NEXT_ARG(p1,atom_or_list);
	GET_NEXT_ARG(p2,list_or_nil);

	if (is_var(pstr))
		return throw_error(q, pstr, pstr_ctx, "instantiation_error", "stream_or_alias");

	if (is_closed_stream(q->pl, pstr))
		return throw_error(q, pstr, pstr_ctx, "existence_error", "stream");

	int n = get_output_stream(q, pstr);

	if ((n < 0) && (is_atom(pstr) || (is_smallint(pstr) && (pstr->flags & FLAG_INT_STREAM)))) {
		return throw_error(q, pstr, pstr_ctx, "existence_error", "stream");
	} else if ((n < 0) && !is_compound(pstr)) {
		return throw_error(q, pstr, pstr_ctx, "domain_error", "stream_or_alias");
	} else if (!is_compound(pstr)) {
		stream *str = &q->pl->streams[n];

		if (!strcmp(str->mode, "read"))
			return throw_error(q, pstr, pstr_ctx, "permission_error", "output,stream");

		if (str->binary) {
			cell tmp;
			make_int(&tmp, n);
			tmp.flags |= FLAG_INT_STREAM;
			return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "output,binary_stream");
		}
	}

	return do_format(q, pstr, pstr_ctx, p1, p1_ctx, !is_nil(p2)?p2:NULL, p2_ctx);
}

builtins g_format_bifs[] =
{
	{"format", 1, bif_format_1, "+string", false, false, BLAH},
	{"format", 2, bif_format_2, "+string,+list", false, false, BLAH},
	{"format", 3, bif_format_3, "+stream,+string,+list", false, false, BLAH},

	{0}
};
