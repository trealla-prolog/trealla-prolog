/*
 * The term writer (ISO/IEC 13211-1 Cor.3 7.10.4-7.10.5): write/1, writeq/1, print/1, write_canonical/1, write_term/2,
 * format/2's ~w ~q ~k ~p, listing/1 and the toplevel's answers.
 *
 * Text is built in q->sb and then handed over or written out. A writer carries what one call needs, and three rules
 * decide everything about the layout:
 *
 * Spaces.   w->end says what was written last, and a token puts a space before itself only if it would run into that:
 *           a+b, a= \b, $ =b, a,-1. An operator that is a word, or quoted, is spaced off its operands: a mod b.
 * Brackets. form_of() gives an operator term's priority and the most its operands may have, looked up once, and
 *           write_operand() compares the two.
 * Cuts.     Where a parent comes to a subterm cut_short() decides if ... or a name stands for it: past max_depth,
 *           or where a cyclic term comes back to one it is in.
 *
 * In order: output, atoms, numbers, variables, cycles, operators, compounds, lists, terms, entry points.
 */

#include <ctype.h>
#include <float.h>
#include <limits.h>
#include <math.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>

#include "module.h"
#include "network.h"
#include "parser.h"
#include "query.h"

typedef struct {
	cell *c;
	pl_ctx ctx;
} term;

typedef struct ancestor_ ancestor;

struct ancestor_ {
	const ancestor *up;
	term t;
};

// What the text ends in, for the token that comes next

typedef enum {
	END_OTHER,				// nothing that a token could run into
	END_BRACKET,			// an operand in brackets, which a postfix operator goes straight after: (fy 1)yf (UWN #150)
	END_SYMBOL,				// a symbol character, which another would join
	END_PREFIX				// a prefix operator: with a ( straight after it, -(a) would be functional notation
} ending;

typedef struct {
	query *q;
	const ancestor *path;	// the terms being written, innermost first
	unsigned level;			// how many operators, compounds and lists deep
	ending end;
	bool deref;				// variables have bindings to follow, as a clause's own cells don't
	bool quote;				// what needs quotes to read back gets them
	bool strings;			// lists of chars are written "..."
	bool answer;			// for the toplevel, which names variables and cycles
	bool cyclic;			// the term is
	bool cut_cycles;		// and stops where it comes back to itself, not at max_depth
	bool cut;				// it was too deep for the stack
} writer;

// An operator term's priority, 0 for a term not written as one, and the most each operand may have

typedef struct {
	unsigned pri, spec, left, right;
} op_form;

// What a look along a list finds before any of it is written

typedef struct {
	term loop;				// the cell a cyclic one comes back to
	term chars;				// the cell from which on every element is a char
	bool ends;				// in [], not a variable or another term
} spine;

// The functions marked noinline have buffers, kept out of the stack frames that a deep term repeats

static void write_term(writer *w, term t, unsigned max_pri, unsigned depth);

static bool same(term a, term b)
{
	return (a.c == b.c) && (a.ctx == b.ctx);
}

static term resolve(const writer *w, term t)
{
	if (!w->deref)
		return t;

	t.c = deref(w->q, t.c, t.ctx);
	t.ctx = w->q->latest_ctx;
	return t;
}

// OUTPUT. An append that finds no memory flags the buffer, which the entry points turn into resource_error(memory) (#801).

static void put_n(writer *w, const char *src, size_t len)
{
	sb_try_strcatn(&w->q->sb_buf, src, len);
	w->end = END_OTHER;
}

static void put(writer *w, const char *src)
{
	put_n(w, src, strlen(src));
}

// Before a token that starts with a symbol character: - -1, a= \b

static void put_gap(writer *w)
{
	if (w->end >= END_SYMBOL)
		put(w, " ");
}

static void put_open(writer *w)
{
	if (w->end == END_PREFIX)
		put(w, " ");

	put(w, "(");
}

static void put_ellipsis(writer *w)
{
	put_gap(w);
	put(w, "...");
	w->end = END_SYMBOL;
}

// ATOMS

#define SYMBOL_CHARS "#$&*+-./:<=>?@^~\\"

typedef enum {
	ATOM_NAME,				// a letter other than a capital, then letters, digits and _
	ATOM_SYMBOL,			// symbol characters only
	ATOM_SOLO,				// [] {} ! ;
	ATOM_QUOTED				// anything else, which has to be quoted
} atom_kind;

static bool is_symbol_char(int ch)
{
	return (ch > 0) && (ch < 0x80) && strchr(SYMBOL_CHARS, ch);
}

static bool is_text(const char *src, size_t len, const char *text)
{
	return (len == strlen(text)) && !memcmp(src, text, len);
}

static atom_kind kind_of(const char *src, size_t len)
{
	const char *s = src, *end = src + len;

	if (!len)
		return ATOM_QUOTED;

	int ch = get_char_utf8_to(&s, end);

	if (is_symbol_char(ch)) {
		while ((s < end) && is_symbol_char((unsigned char)*s))
			s++;

		// . alone could end the clause, and /* would open a comment

		return (s < end) || is_text(src, len, ".") || ((len > 1) && !memcmp(src, "/*", 2)) ? ATOM_QUOTED : ATOM_SYMBOL;
	}

	if (is_text(src, len, "[]") || is_text(src, len, "{}") || is_text(src, len, "!") || is_text(src, len, ";"))
		return ATOM_SOLO;

	// As the reader has it, a name can't start with a capital, a digit (١ too) or a combining mark

	if (!uni_isalpha(ch) || uni_isupper(ch))
		return ATOM_QUOTED;

	while (s < end) {
		if (!uni_isidcont(get_char_utf8_to(&s, end)))
			return ATOM_QUOTED;
	}

	return ATOM_NAME;
}

bool needs_quoting(const char *src, size_t len)
{
	return kind_of(src, len) == ATOM_QUOTED;
}

// What stands for ch between quotes, false if it does itself. White space and control characters show as \x..\, as in
// SWI and Scryer. JSON has escapes of its own.

static bool escape(char dst[16], int ch, char quote, bool json)
{
	static const char chars[] = "\b\f\n\r\t\a\v\x7F", names[] = "bfnrtavd";
	const char *s;

	if ((ch >= ' ') && (ch < 0x7F) && (ch != quote) && (ch != '\\'))
		return false;

	if ((ch == quote) || (ch == '\\'))
		snprintf(dst, 16, "\\%c", ch);
	else if (ch && (ch < 0x80) && (s = memchr(chars, ch, json ? 5 : 8)))
		snprintf(dst, 16, "\\%c", names[s-chars]);
	else if (json && (ch < ' '))
		snprintf(dst, 16, "\\u%04X", ch);
	else if (json && (ch > 0xFFFF))
		snprintf(dst, 16, "\\u%04X\\u%04X", 0xD800 + ((ch - 0x10000) >> 10), 0xDC00 + ((ch - 0x10000) & 0x3FF));
	else if (!json && ((ch < ' ') || ((ch >= 0x80) && (ch <= 0xA0)) || (ch == 0x2007) || (ch == 0x202F) || is_space_utf8(ch)))
		snprintf(dst, 16, "\\x%x\\", ch);
	else
		return false;

	return true;
}

static bool append_escaped(stringbuf *sb, const char *src, size_t len, char quote, bool json)
{
	const char *end = src + len, *plain = src;		// nothing since plain has needed an escape

	while (src < end) {
		const char *at = src;
		char esc[16];

		if (!escape(esc, get_char_utf8_to(&src, end), quote, json))
			continue;

		if (!sb_try_strcatn(sb, plain, at - plain) || !sb_try_strcat(sb, esc))
			return false;

		plain = src;
	}

	return (plain >= end) || sb_try_strcatn(sb, plain, end - plain);
}

// An atom's text as it goes between single quotes, to be freed, or NULL when out of memory

char *formatted(const char *src, size_t len)
{
	SB(sb);
	char *dst = append_escaped(&sb_buf, src, len, '\'', false) ? TPL_strdup(SB_cstr(sb)) : NULL;
	SB_free(sb);
	return dst;
}

static void put_escaped(writer *w, const cell *c, char quote)
{
	size_t len = C_STRLEN(w->q, c);
	char *text = is_bytes(c) ? dup_text(w->q->pl, c, &len) : NULL;

	if (text || !is_bytes(c))
		append_escaped(&w->q->sb_buf, text ? text : C_STR(w->q, c), len, quote, w->q->json);

	TPL_free(text);
}

static void put_quoted(writer *w, const cell *c)
{
	put(w, "'");
	put_escaped(w, c, '\'');
	put(w, "'");
}

static void put_atom(writer *w, const cell *c)
{
	const char *src = C_STR(w->q, c);
	const size_t len = C_STRLEN(w->q, c);
	const atom_kind kind = kind_of(src, len);

	if (kind == ATOM_SYMBOL)
		put_gap(w);

	if ((kind == ATOM_QUOTED) && w->quote)
		put_quoted(w, c);
	else
		put_n(w, src, len);

	if (kind == ATOM_SYMBOL)
		w->end = END_SYMBOL;
}

// The chars of l, a list of them that ends in [], as they go in "..."

static void put_chars(writer *w, term l)
{
	while (is_iso_list(l.c)) {
		put_escaped(w, resolve(w, (term){get_list_head(l.c), l.ctx}).c, '"');
		l = resolve(w, (term){get_list_tail(l.c), l.ctx});
	}

	if (is_string(l.c))
		put_escaped(w, l.c, '"');
}

// Lists of chars and packed strings, one as the other

cell *string_to_chars_list(query *q, cell *p)
{
	PROLOG_LIST_HANDLER(p);
	init_tmp_heap(q);

	while (is_list(p)) {
		append_list(q, PROLOG_LIST_HEAD(p));
		p = PROLOG_LIST_TAIL(p);
	}

	return end_list(q);
}

char *chars_list_to_string(query *q, cell *p, pl_ctx p_ctx)
{
	PROLOG_LIST_HANDLER(p);
	SB(pr);

	while (is_list(p)) {
		const cell *h = deref(q, PROLOG_LIST_HEAD(p), p_ctx);
		SB_putchar(pr, is_integer(h) ? (int)get_smallint(h) : peek_char_utf8(C_STR(q, h)));
		p = deref(q, PROLOG_LIST_TAIL(p), p_ctx);
		p_ctx = q->latest_ctx;
	}

	const size_t len = SB_strlen(pr);
	char *dst = SB_oom(pr) ? NULL : TPL_malloc(len+2+1);	// room for the "\n." a reparse appends
	check_error(dst, SB_free(pr));
	memcpy(dst, SB_cstr(pr), len);
	dst[len] = '\0';
	SB_free(pr);
	return dst;
}

// NUMBERS

// n in the base given, with capitals for digits past 9 when it is negative

size_t sprint_uint(char *dst, size_t size, pl_uint n, int base)
{
	const char *digits = base < 0 ? "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ" : "0123456789abcdefghijklmnopqrstuvwxyz";
	const unsigned radix = abs(base);
	char tmp[sizeof(n)*CHAR_BIT];
	size_t len = 0;

	do
		tmp[len++] = digits[n % radix];
	while (n /= radix);

	if (size) {
		char *s = dst;

		for (size_t i = len; i && (s < (dst + size - 1)); )
			*s++ = tmp[--i];

		*s = '\0';
	}

	return len;
}

// The digits of a double being rounded to fewer, the first of them before the point

typedef struct {
	char d[24];
	int n, exp10;
} decimal;

static void round_up(decimal *x)
{
	int i = x->n - 1;

	while ((i >= 0) && (x->d[i] == '9'))
		x->d[i--] = '0';

	if (i >= 0)
		x->d[i]++;
	else {
		x->d[0] = '1';
		x->exp10++;
	}
}

// Write x as %g does in exponent form, with num's sign: true if it reads back as num

static bool decimal_reads_as(const decimal *x, double num, char *res, size_t reslen)
{
	int n = x->n;

	while ((n > 1) && (x->d[n-1] == '0'))
		n--;

	snprintf(res, reslen, "%s%c%s%.*se%c%02d", num < 0 ? "-" : "", x->d[0], n > 1 ? "." : "", n-1, x->d+1,
		x->exp10 < 0 ? '-' : '+', abs(x->exp10));
	return strtod(res, NULL) == num;
}

// For a C library that misprints a double outright, as mingw-w64's printf on aarch64 does subnormals: the same
// search over the exact value's digits, rounded here, and always in exponent form as %g gives a subnormal.

static void format_double_exact(double num, char *res, size_t reslen)
{
	int e, n = 0;
	uint64_t v = ldexp(frexp(fabs(num), &e), DBL_MANT_DIG);
	e -= DBL_MANT_DIG;

	// num is v*2^e, so v*5^-e*10^e for a negative e: nine digits to a part, lowest first, with nothing to allocate

	const unsigned base = e < 0 ? 5 : 2;
	uint32_t part[96];							// at most 803 digits: 2^53*5^1126

	for (; v; v /= 1000000000)
		part[n++] = v % 1000000000;

	for (int left = abs(e); left > 0;) {
		uint64_t mul = 1, carry = 0;

		for (; (left > 0) && (mul < 1000000000); left--)
			mul *= base;

		for (int i = 0; (i < n) || carry; i++, carry /= 1000000000) {
			if (i == n)
				part[n++] = 0;

			carry += part[i] * mul;
			part[i] = carry % 1000000000;
		}
	}

	if (e > 0)
		e = 0;

	char digits[sizeof(part)/sizeof(part[0])*9+1], *dst = digits;

	for (int i = n; i--;)
		dst += sprintf(dst, i == n-1 ? "%u" : "%09u", (unsigned)part[i]);

	const int len = strlen(digits);

	for (int prec = 1; prec <= 17; prec++) {
		decimal x = {.n = prec, .exp10 = e + len - 1};

		for (int i = 0; i < prec; i++)
			x.d[i] = i < len ? digits[i] : '0';

		// To nearest, ties to even: a 5 followed by anything but zeros is past halfway.

		if ((prec < len) && (digits[prec] >= '5')
			&& ((digits[prec] > '5') || ((int)strspn(digits+prec+1, "0") < (len-prec-1)) || ((x.d[prec-1] - '0') & 1)))
			round_up(&x);

		if (decimal_reads_as(&x, num, res, reslen))
			return;
	}
}

// Below a power of two the doubles are twice as close as above it, so the nearest prec digits can fall short while
// the next ones up read back: 7.120236347223045e-307 for 2^-1017, as SWI-Prolog, Scryer and ECMAScript write it.

static bool format_double_up(double num, int prec, char *res, size_t reslen)
{
	char tmp[64];
	snprintf(tmp, sizeof(tmp), "%.*e", prec-1, fabs(num));
	const char *e = strchr(tmp, 'e');

	if (!e)
		return false;

	decimal x = {.exp10 = atoi(e+1)};

	for (const char *s = tmp; (s < e) && (x.n < (int)sizeof(x.d)); s++) {
		if (isdigit((unsigned char)*s))
			x.d[x.n++] = *s;
	}

	round_up(&x);
	return decimal_reads_as(&x, num, res, reslen);
}

// The fewest significant digits that read back as the same double: 1.0e-20, not 9.999999999999999e-21.
// A normal double's shortest form of up to 15 digits is exactly what %.15g gives (DBL_DIG), so the
// search starts there; a subnormal has fewer bits of precision, so it starts at one. Finite numbers only.

void format_double(double num, char *res, size_t reslen)
{
	int e2;
	bool normal = fpclassify(num) == FP_NORMAL;
	bool pow2 = normal && (fabs(frexp(num, &e2)) == 0.5);

	for (int prec = normal ? 15 : 1; prec <= 17; prec++) {
		snprintf(res, reslen, "%.*g", prec, num);

		if (strtod(res, NULL) == num)
			return;

		if (pow2 && format_double_up(num, prec, res, reslen))
			return;
	}

	format_double_exact(num, res, reslen);
}

// With a point, and with an exponent as Scryer writes it, 1.0e15 and 1.0e-5, or in full as C does, 1.0e+15 and 1.0e-05

static void put_float(writer *w, double num)
{
	char tmp[256];

	if (w->q->json || isnan(num) || isinf(num)) {
		snprintf(tmp, sizeof(tmp), "%.17g", num);
		put(w, tmp);
		return;
	}

	format_double(num, tmp, sizeof(tmp));
	const char *s = tmp + strspn(tmp, "-0123456789");
	put_n(w, tmp, s - tmp);

	if ((*s == '.') || (*s == ',')) {				// a comma in some locales
		const size_t len = strcspn(s, "e");
		put(w, ".");
		put_n(w, s+1, len-1);
		s += len;
	} else
		put(w, ".0");

	if ((*s == 'e') && w->q->pl->float_concise) {
		put(w, s[1] == '-' ? "e-" : "e");
		s += 1 + strspn(s+1, "+-");
		s += strspn(s, "0");
	}

	put(w, s);
}

static void put_bigint(writer *w, mp_int n)
{
	const size_t size = mp_int_string_len(n, 10);
	char *tmp = TPL_malloc(size);

	if (tmp && (mp_int_to_string(n, 10, tmp, size) == MP_OK))
		put(w, tmp);
	else
		w->q->sb_buf.oom = true;

	TPL_free(tmp);
}

static void put_smallint(writer *w, pl_int n)
{
	char tmp[80] = "-";
	sprint_uint(tmp+1, sizeof(tmp)-1, n < 0 ? -(pl_uint)n : (pl_uint)n, 10);
	put(w, n < 0 ? tmp : tmp+1);
}

// is_negative() leaves out rationals

static bool is_signed(const cell *c)
{
	return is_rational(c) ? c->val_bigint->irat.num.sign == MP_NEG : is_negative(c);
}

__attribute__((noinline)) static void put_number(writer *w, const cell *c)
{
	if (is_signed(c))
		put_gap(w);

	if (is_rational(c)) {
		put_bigint(w, &c->val_bigint->irat.num);
		put(w, w->q->st.m->flags.strict_iso ? " rdiv " : "r");
		put_bigint(w, &c->val_bigint->irat.den);
	} else if (is_float(c))
		put_float(w, c->val_float == 0.0 ? 0.0 : c->val_float);	// -0.0 is written 0.0
	else if (is_bigint(c))
		put_bigint(w, &c->val_bigint->ival);
	else
		put_smallint(w, get_smallint(c));
}

// Streams, threads and such, which are integers to the program, and blobs

static bool is_handle(const cell *c)
{
	return is_blob(c) || (is_integer(c) && (c->flags & (FLAG_INT_THREAD | FLAG_INT_ENGINE | FLAG_INT_STREAM)));
}

__attribute__((noinline)) static void put_handle(writer *w, const cell *c)
{
	query *q = w->q;
	const char *kind = "stream";
	char tmp[160];

	if (is_blob(c)) {
		snprintf(tmp, sizeof(tmp), "'$%s'(%p)", is_foreign(c) ? GET_POOL(q, c->val_blob->type) : "blob",
			is_foreign(c) ? (void*)c->val_blob->ptr : (void*)c->val_ptr);
	} else {
		if (c->flags & FLAG_INT_THREAD) {
			const thread *t = find_thread_by_id(q->pl, (int)get_smallint(c));	// none once it is gone
			kind = t && t->is_queue_only ? "queue" : t && t->is_mutex_only ? "mutex" : "thread";
		} else if (c->flags & FLAG_INT_ENGINE)
			kind = "engine";

		snprintf(tmp, sizeof(tmp), "'$%s'(%d)", kind, (int)get_smallint(c));
	}

	put(w, tmp);
}

// VARIABLES. A name made up for one is a number: _A is 0, _Z 25 and _A1 26. In a listing it goes without the _.

static void name_text(const query *q, char *dst, size_t size, unsigned long long n)
{
	const int len = snprintf(dst, size, "%s%c", q->listing || q->portray_vars ? "" : "_", 'A' + (int)(n % 26));

	if (n >= 26)
		snprintf(dst+len, size-len, "%llu", n / 26);
}

// q->ignores[] marks the numbers of names the user wrote, as _A and _B1, for ones made up to pass over. It grows to fit,
// up to MAX_IGNORES: varunformat() gives no number past that, so there is nothing to mark there.

void ignore_name(query *q, unsigned n)
{
	if (n >= MAX_IGNORES)
		return;

	if (n >= q->ignores_alloc) {
		unsigned wanted = q->ignores_alloc ? q->ignores_alloc : 64;

		while (wanted <= n)
			wanted *= 2;

		bool *ignores = TPL_realloc(q->ignores, wanted * sizeof(bool));

		if (!ignores)
			return;

		memset(ignores + q->ignores_alloc, 0, (wanted - q->ignores_alloc) * sizeof(bool));
		q->ignores = ignores;
		q->ignores_alloc = wanted;
	}

	q->ignores[n] = true;
}

// A residual goal's hook can move an answer's variable to a global slot: the slot named in the answer leads to it.

static const named_var *named_before_move(query *q, pl_ctx ctx, unsigned var_num)
{
	if (!q->in_attvar_print || (ctx == NO_NAME_CTX))
		return NULL;

	const slot *target = get_slot(q, GET_FRAME(ctx), var_num);

	for (const named_var *v = q->names; v < (q->names + q->print_idx); v++) {
		pl_ctx at = v->ctx;
		unsigned num = v->var_num;

		for (unsigned hops = 0; hops <= 64; hops++) {
			if ((at == NO_NAME_CTX) || (at >= q->st.fp) || (num >= GET_FRAME(at)->actual_slots))
				break;

			const slot *e = get_slot(q, GET_FRAME(at), num);

			if (e == target)
				return v;

			if (!is_ref(&e->c))
				break;

			at = e->c.val_ctx;
			num = e->c.var_num;
		}
	}

	return NULL;
}

static bool room_for_name(query *q)
{
	if (q->print_idx < q->names_alloc)
		return true;

	if (q->names_alloc >= MAX_TABS)
		return false;

	const unsigned wanted = q->names_alloc ? MIN_OF(q->names_alloc * 2, MAX_TABS) : 64;
	named_var *names = TPL_realloc(q->names, wanted * sizeof(named_var));

	if (!names)
		return false;

	q->names = names;
	q->names_alloc = wanted;
	return true;
}

// The name made up for the variable in a slot, a new one at first sight. With no room to keep it the name comes from the
// slot itself, past every other (#1108).

static void made_up_name(query *q, char *dst, size_t size, pl_idx slot_num, pl_ctx ctx, unsigned var_num)
{
	for (unsigned i = 0; i < q->print_idx; i++) {
		if (q->names[i].slot_num == slot_num) {
			name_text(q, dst, size, q->names[i].name);
			return;
		}
	}

	if (!room_for_name(q)) {
		name_text(q, dst, size, (unsigned long long)MAX_IGNORES + MAX_TABS + slot_num);
		return;
	}

	const named_var *moved = named_before_move(q, ctx, var_num);
	unsigned name;

	if (moved)
		name = moved->name;
	else {
		while ((q->name_idx < q->ignores_alloc) && q->ignores[q->name_idx])
			q->name_idx++;

		name = q->name_idx++;
	}

	q->names[q->print_idx++] = (named_var){.slot_num = slot_num, .ctx = ctx, .var_num = var_num, .name = name};
	name_text(q, dst, size, name);
}

// The variable that t, a variable, leads to by way of others. Not deref(), which would go on into what that is bound to.

static bool root_var(query *q, term t, unsigned *var_num, pl_ctx *ctx)
{
	if (!is_var(t.c))
		return false;

	*var_num = t.c->var_num;
	*ctx = is_ref(t.c) ? t.c->val_ctx : t.ctx;

	for (;;) {
		const cell *c = &get_slot(q, GET_FRAME(*ctx), *var_num)->c;

		if (!is_var(c) || ((c->var_num == *var_num) && (c->val_ctx == *ctx)))
			return true;

		*var_num = c->var_num;
		*ctx = c->val_ctx;
	}
}

// What variable n is called in the text of the query, NULL if nothing or _

static const char *source_name(const query *q, unsigned n)
{
	if (!q->top || (n >= q->top->num_vars) || !vartab_off(q->top, n))
		return NULL;

	const char *name = GET_POOL(q, vartab_off(q->top, n));
	return *name && strcmp(name, "_") && strcmp(name, "__G_") ? name : NULL;
}

// What variable_names(Vs) calls t, a Name = Var there naming whatever its Var has been aliased to. An answer's own list
// comes second to the name t has as a variable of the query.

static const char *given_name(const writer *w, term t)
{
	query *q = w->q;
	unsigned num, v_num;
	pl_ctx ctx, v_ctx;

	if (!q->variable_names || !w->deref || !root_var(q, t, &num, &ctx))
		return NULL;

	const char *own = w->answer && !ctx ? source_name(q, num) : NULL;

	if (own)
		return own;

	for (term l = {q->variable_names, q->variable_names_ctx}; is_iso_list(l.c); l = resolve(w, (term){get_list_tail(l.c), l.ctx})) {
		const term eq = resolve(w, (term){get_list_head(l.c), l.ctx});

		if (!is_anon(eq.c+2) && root_var(q, (term){eq.c+2, eq.ctx}, &v_num, &v_ctx) && (v_num == num) && (v_ctx == ctx)) {
			const cell *n = resolve(w, (term){eq.c+1, eq.ctx}).c;

			if (!is_slice(n) && !is_bytes(n))
				return C_STR(q, n);

			const pl_idx off = intern_text(q->pl, n);	// has no NUL after it, or isn't UTF-8
			return off != ERR_IDX ? GET_POOL(q, off) : NULL;
		}
	}

	return NULL;
}

// What an answer calls a variable

const char *answer_name(query *q, cell *c, pl_ctx c_ctx)
{
	const writer w = {.q = q, .deref = true, .answer = true};
	return given_name(&w, (term){c, c_ctx});
}

__attribute__((noinline)) static void put_var(writer *w, term t)
{
	query *q = w->q;
	const cell *c = t.c;
	const char *name = given_name(w, t);
	const bool own = !t.ctx && !is_anon(c) && ((q->varnames && w->deref) || (w->answer && !q->portray_vars));

	if (!name && own)
		name = source_name(q, c->var_num);

	if (!name && q->listing && is_anon(c))
		name = "_";

	if (!name && !own && !w->answer && !q->portray_vars && !q->listing && !w->deref && !is_ref(c))
		name = C_STR(q, c);

	if (name) {
		put(w, name);
		return;
	}

	char tmp[80];
	const pl_idx n = !w->deref ? c->var_num
		: !t.ctx && (c->var_num < q->num_copy_names) ? q->copy_names[c->var_num]
		: get_actual_slot_num(q, GET_FRAME(t.ctx), c->var_num);

	if (own || w->answer || q->portray_vars || q->listing)
		made_up_name(q, tmp, sizeof(tmp), n, w->deref ? t.ctx : NO_NAME_CTX, c->var_num);
	else if (n >= GLOBAL_NAME_BASE)
		snprintf(tmp, sizeof(tmp), "_G%u", (unsigned)(n - GLOBAL_NAME_BASE));
	else
		snprintf(tmp, sizeof(tmp), "_%u", (unsigned)n);

	put(w, tmp);
}

// The N of a '$VAR'(N) to be written as a variable's name

static const cell *var_number(const writer *w, term t)
{
	if (!w->q->numbervars || !w->deref || (t.c->val_off != g_sys_var_s) || (get_arity(t.c) != 1))
		return NULL;

	const cell *n = resolve(w, (term){t.c+1, t.ctx}).c;
	return is_integer(n) && !is_negative(n) ? n : NULL;
}

// A letter, then N//26 unless that is 0

static void put_numbered_var(writer *w, const cell *n)
{
	mpz_t rest;
	mp_small letter = 0;

	if (is_smallint(n)) {
		put_n(w, (char[]){'A' + (char)(get_smallint(n) % 26)}, 1);

		if (get_smallint(n) >= 26)
			put_smallint(w, get_smallint(n) / 26);

		return;
	}

	mp_int_init(&rest);

	if (mp_int_div_value(&n->val_bigint->ival, 26, &rest, &letter) == MP_OK) {
		put_n(w, (char[]){'A' + (char)letter}, 1);
		put_bigint(w, &rest);
	} else
		w->q->sb_buf.oom = true;

	mp_int_clear(&rest);
}

// CYCLES. An answer says X = f(X), and gives a cycle no variable of the query stands for a name and an equation of its
// own: S = "z"||_A, _A = "abc"||_A (#1138). Elsewhere ... stands where the term comes back to one it is in.

static bool on_path(const writer *w, term t)
{
	// The rest of a packed string, and the [] it ends in, is a cell on the stack, used again for the next

	if (!w->cut_cycles || !is_compound(t.c) || is_string(t.c))
		return false;

	for (const ancestor *a = w->path; a; a = a->up) {
		if (same(a->t, t))
			return true;
	}

	return false;
}

// A name for the n'th cycle of an answer, from 1

const char *cycle_slot_name(query *q, unsigned n, char tmpbuf[256])
{
	const unsigned var_num = q->cycle_vars[n-1].var_num;
	const pl_ctx ctx = q->cycle_vars[n-1].ctx;
	made_up_name(q, tmpbuf, 256, get_actual_slot_num(q, GET_FRAME(ctx), var_num), ctx, var_num);
	return tmpbuf;
}

static unsigned find_cycle(const query *q, unsigned var_num, pl_ctx ctx)
{
	for (unsigned i = 0; i < q->num_cycle_vars; i++) {
		if ((q->cycle_vars[i].var_num == var_num) && (q->cycle_vars[i].ctx == ctx))
			return i + 1;
	}

	return 0;
}

// Variable n's name if the answer says what it is bound to

static const char *reported_name(const query *q, unsigned n)
{
	const char *name = source_name(q, n);
	return name && !(q->pl->quiet && (*name == '_')) ? name : NULL;
}

// A name in an answer for what from is bound to: its own if reported, else that of any variable bound to the same

static const char *cycle_name(const writer *w, term from, term to, char tmpbuf[256])
{
	query *q = w->q;
	unsigned var_num;
	pl_ctx ctx;
	const bool is_bound = root_var(q, from, &var_num, &ctx);

	if (is_bound && !ctx && reported_name(q, var_num))
		return reported_name(q, var_num);

	for (unsigned i = 0; q->top && (i < q->top->num_vars); i++) {
		cell *c = &get_slot(q, GET_FRAME(0), i)->c;

		if (!is_empty(c) && same(resolve(w, (term){c, 0}), to) && reported_name(q, i))
			return reported_name(q, i);
	}

	if (!is_bound)
		return NULL;

	unsigned n = find_cycle(q, var_num, ctx);

	if (!n) {
		if (q->num_cycle_vars == MAX_CYCLE_VARS)
			return NULL;

		q->cycle_vars[q->num_cycle_vars].var_num = var_num;
		q->cycle_vars[q->num_cycle_vars].ctx = ctx;
		n = ++q->num_cycle_vars;
	}

	return cycle_slot_name(q, n, tmpbuf);
}

__attribute__((noinline)) static void put_cycle(writer *w, term from, term to)
{
	char tmpbuf[256];
	const char *name = w->answer ? cycle_name(w, from, to, tmpbuf) : NULL;

	if (name)
		put(w, name);
	else
		put_ellipsis(w);
}

// Whether ... or a name is all there is to write for the subterm from, which is bound to to

static bool cut_short(writer *w, term from, term to, bool past_limit)
{
	if (on_path(w, to))
		put_cycle(w, from, to);
	else if (past_limit)
		put_ellipsis(w);
	else
		return false;

	return true;
}

static bool at_limit(const writer *w, unsigned depth)
{
	return w->q->max_depth && (depth >= w->q->max_depth);
}

// OPERATORS

static op_form form_of(const writer *w, term t)
{
	op_form f = {0};
	const unsigned arity = is_compound(t.c) ? get_arity(t.c) : 0;

	if (!arity || (arity > 2) || w->q->ignore_ops || is_iso_list(t.c) || var_number(w, t))
		return f;

	f.pri = match_op(w->q->st.m, C_STR(w->q, t.c), &f.spec, arity);

	if (f.pri) {
		f.left = f.pri - ((f.spec != OP_YFX) && (f.spec != OP_YF));
		f.right = IS_POSTFIX(f.spec) ? 0 : f.pri - ((f.spec != OP_XFY) && (f.spec != OP_FY));
	}

	return f;
}

static bool is_op_atom(const writer *w, const cell *c)
{
	return is_iso_atom(c) && match_op(w->q->st.m, C_STR(w->q, c), NULL, 0);
}

// Whether t is written starting with a number, which a - before it would negate. A term whose left operands come back
// to where they were has no start: second follows t at half the speed.

static bool starts_with_number(const writer *w, term t)
{
	term second = t;

	for (bool follow = false; !is_number(t.c); follow = !follow) {
		const op_form f = form_of(w, t);

		if (!f.pri || IS_PREFIX(f.spec))
			return false;

		t = resolve(w, (term){t.c+1, t.ctx});

		if (follow)
			second = resolve(w, (term){second.c+1, second.ctx});

		if (same(t, second))
			return false;
	}

	return !is_signed(t.c);
}

static void write_nonvar(writer *w, term t, const op_form *f, bool brackets, unsigned depth);

// The operand of op, of form f, left or right of it. As well as one that binds looser, it is bracketed if it
// - is itself an operator, - (-)
// - could take op into its right side: (fy 1)yfx 2, as fy 1 yfx 2 reads as fy(yfx(1,2))
// - would turn a - before it into a sign, - (1), or is an infix term of that -'s priority, - (a^2) (UWN #183, #260)

static void write_operand(writer *w, term from, const cell *op, const op_form *f, bool left, unsigned depth)
{
	const term t = resolve(w, from);

	if (cut_short(w, from, t, at_limit(w, depth) && !is_var(t.c)))
		return;

	if (is_var(t.c)) {
		put_var(w, t);
		return;
	}

	const op_form g = form_of(w, t);
	bool brackets = is_op_atom(w, t.c) || (left ? (g.pri > f->left) || (g.right >= f->pri) : g.pri > f->right);

	if (!brackets && IS_PREFIX(f->spec) && is_named(op, g_minus_s))
		brackets = ((g.pri == f->pri) && IS_INFIX(g.spec)) || starts_with_number(w, t);

	write_nonvar(w, t, &g, brackets, depth);
}

static void put_operator(writer *w, const cell *c, const op_form *f)
{
	const char *src = C_STR(w->q, c);
	const size_t len = C_STRLEN(w->q, c);
	const bool prefix = IS_PREFIX(f->spec), infix = IS_INFIX(f->spec);
	const bool attached = IS_POSTFIX(f->spec) && (w->end == END_BRACKET);
	const bool bare = infix && (is_text(src, len, ",") || is_text(src, len, "|"));
	const atom_kind kind = bare ? ATOM_SOLO : kind_of(src, len);
	const bool word = (kind == ATOM_NAME) || (kind == ATOM_QUOTED);

	if (infix && w->q->listing && (w->level == 1) && is_named(c, g_neck_s)) {
		put(w, " :-\n   ");
		return;
	}

	if (word && !prefix && !attached)
		put(w, " ");
	else if (kind == ATOM_SYMBOL)
		put_gap(w);

	if ((kind == ATOM_QUOTED) && w->quote)
		put_quoted(w, c);
	else
		put_n(w, src, len);

	if (prefix ? word || is_text(src, len, ":-") || is_text(src, len, "?-") : infix && word)
		put(w, " ");
	else if (prefix)
		w->end = END_PREFIX;
	else if (kind == ATOM_SYMBOL)
		w->end = END_SYMBOL;
}

static void write_operator(writer *w, term t, const op_form *f, unsigned depth)
{
	cell *arg = t.c + 1;

	if (!IS_PREFIX(f->spec)) {
		write_operand(w, (term){arg, t.ctx}, t.c, f, true, depth+1);
		arg += arg->num_cells;
	}

	put_operator(w, t.c, f);

	if (!IS_POSTFIX(f->spec))
		write_operand(w, (term){arg, t.ctx}, t.c, f, false, depth+1);
}

// COMPOUNDS

// '()'(foo) is foo() to a reader with the empty_args flag, and only to one

static bool write_empty_args(writer *w, term t)
{
	if (!w->q->st.m->flags.empty_args || (get_arity(t.c) != 1) || strcmp(C_STR(w->q, t.c), "()"))
		return false;

	const cell *name = resolve(w, (term){t.c+1, t.ctx}).c;

	if (!is_interned(name) || get_arity(name))
		return false;

	put_atom(w, name);
	put(w, "()");
	return true;
}

static void write_compound(writer *w, term t, unsigned depth)
{
	const cell *n = var_number(w, t);
	unsigned arity = get_arity(t.c);

	if (n) {
		put_numbered_var(w, n);
		return;
	}

	if (write_empty_args(w, t))
		return;

	// The argument of {} is no deeper than that is

	if ((arity == 1) && (t.c->val_off == g_braces_s) && !w->q->ignore_ops) {
		const term from = {t.c+1, t.ctx}, arg = resolve(w, from);
		put(w, "{");

		if (!cut_short(w, from, arg, at_limit(w, depth)))
			write_term(w, arg, 1200, depth+1);

		put(w, "}");
		return;
	}

	put_atom(w, t.c);
	put(w, "(");

	for (cell *c = t.c + 1; arity--; c += c->num_cells) {
		const term from = {c, t.ctx}, arg = resolve(w, from);

		if (!cut_short(w, from, arg, at_limit(w, depth+1)))
			write_term(w, arg, 999, depth+1);

		if (arity)
			put(w, ",");
	}

	put(w, ")");
}

// LISTS. An element is as deep as the '.'/2 it is the head of.

static term next_cell(const writer *w, term l)
{
	return is_iso_list(l.c) ? resolve(w, (term){get_list_tail(l.c), l.ctx}) : l;
}

// The cell that a list's spine comes back to, by Floyd's algorithm, or none

static term loop_start(const writer *w, term l)
{
	term slow = l, fast = l;

	do {
		slow = next_cell(w, slow);
		fast = next_cell(w, next_cell(w, fast));

		if (!is_iso_list(fast.c))
			return (term){0};
	} while (!same(slow, fast));

	for (slow = l; !same(slow, fast); slow = next_cell(w, slow))
		fast = next_cell(w, fast);

	return slow;
}

static bool is_char(const query *q, const cell *c)
{
	const size_t len = is_iso_atom(c) ? C_STRLEN(q, c) : 0;
	return len && (len_char_utf8(C_STR(q, c)) == len);
}

static spine look_along(const writer *w, term l)
{
	spine s = {0};
	bool looped = false;
	term t = l;

	if (w->cyclic)
		s.loop = loop_start(w, l);

	if (!w->strings)
		return s;

	for (; is_iso_list(t.c); t = next_cell(w, t)) {
		if (same(t, s.loop)) {
			if (looped)
				return s;

			looped = true;
		}

		if (!is_char(w->q, resolve(w, (term){get_list_head(t.c), t.ctx}).c))
			s.chars = (term){0};
		else if (!s.chars.c)
			s.chars = t;
	}

	s.ends = is_nil(t.c) || (is_string(t.c) && !is_codes(t.c));

	if (is_string(t.c) && (!s.ends || !s.chars.c))
		s.chars = s.ends ? t : (term){0};

	return s;
}

static void write_element(writer *w, term from, unsigned depth)
{
	const term t = resolve(w, from);

	if (!cut_short(w, from, t, at_limit(w, depth) && is_structure(t.c)))
		write_term(w, t, 999, depth);
}

static void write_list(writer *w, term l, const spine *s, unsigned depth)
{
	query *q = w->q;
	ancestor here = {w->path, l};					// the cell got to, with the first already on the path
	bool looped = false;
	cell head, tail;

	if (at_limit(w, depth)) {
		put_ellipsis(w);
		return;
	}

	w->path = &here;
	put(w, "[");

	for (;;) {
		CHECK_INTERRUPT();
		here.t = l;
		looped |= same(l, s->loop);
		write_element(w, (term){list_head(l.c, &head), l.ctx}, ++depth);
		const term from = {list_tail(l.c, &tail), l.ctx}, next = resolve(w, from);

		if (is_nil(next.c))
			break;

		if (on_path(w, next) || (w->cut_cycles && looped && same(next, s->loop))) {
			put(w, "|");
			put_cycle(w, from, next);
			break;
		}

		if (!is_list(next.c)) {
			put(w, "|");
			write_element(w, from, depth);
			break;
		}

		if (at_limit(w, depth)) {
			put(w, "|...");
			break;
		}

		// The rest as a string, unless it is only one char

		if (s->ends && same(next, s->chars) && !is_nil(resolve(w, (term){list_tail(next.c, &head), next.ctx}).c)) {
			put(w, "|\"");
			put_chars(w, next);
			put(w, "\"");
			break;
		}

		put(w, ",");
		l = next;
	}

	put(w, "]");
	w->path = here.up;
}

// '.'(a,'.'(b,[])), a loop as it can be long

static void write_list_canonical(writer *w, term l, unsigned depth)
{
	query *q = w->q;
	const term loop = w->cut_cycles ? loop_start(w, l) : (term){0};
	ancestor here = {w->path, l};
	bool looped = false;
	unsigned open = 0;
	cell head, tail;

	w->path = &here;

	for (;;) {
		CHECK_INTERRUPT();
		here.t = l;
		put(w, w->quote ? "'.'(" : ".(");
		open++;

		if (at_limit(w, ++depth)) {
			put(w, "...,...");
			break;
		}

		looped |= same(l, loop);
		write_element(w, (term){list_head(l.c, &head), l.ctx}, depth);
		put(w, ",");
		const term from = {list_tail(l.c, &tail), l.ctx}, next = resolve(w, from);

		if (looped && same(next, loop)) {
			put_cycle(w, from, next);
			break;
		}

		if (!is_list(next.c) || on_path(w, next)) {
			write_element(w, from, depth);
			break;
		}

		l = next;
	}

	while (open--)
		put(w, ")");

	w->path = here.up;
}

// Where a string stops in an answer, at a variable that has the rest of it: L = "ab"||I, I = "cd"||L (#890). One that
// is _ in the query is written so if there is nothing more to say of it, or no end to it.

static const char *rest_name(const writer *w, term from, term rest, char tmpbuf[256])
{
	unsigned var_num, n;
	pl_ctx ctx;

	if (!w->answer || !root_var(w->q, from, &var_num, &ctx))
		return NULL;

	if ((n = find_cycle(w->q, var_num, ctx)))
		return cycle_slot_name(w->q, n, tmpbuf);

	if (is_ref(from.c) ? from.c->val_ctx : from.ctx)
		return NULL;

	return is_anon(from.c) && (w->cyclic || is_var(rest.c)) ? "_" : reported_name(w->q, from.c->var_num);
}

// "abc", or "abc"||T with a tail of another kind

__attribute__((noinline)) static void write_string(writer *w, term l, const spine *s, unsigned depth)
{
	query *q = w->q;
	term from = l, next = l;
	bool looped = false, cycle = false;
	const char *name = NULL;
	char tmpbuf[256];
	cell head, tail;

	if (at_limit(w, depth)) {
		put_ellipsis(w);
		return;
	}

	put(w, "\"");

	if (is_string(l.c) && !q->max_depth) {
		put_chars(w, l);
		put(w, "\"");
		return;
	}

	while (is_list(next.c) && !name && !cycle) {
		if ((next.c != l.c) && at_limit(w, depth)) {
			put(w, "\"||...");
			w->end = END_SYMBOL;
			return;
		}

		if (interrupt_pending(q) && check_interrupt(q))
			return;

		looped |= same(next, s->loop);
		put_escaped(w, resolve(w, (term){list_head(next.c, &head), next.ctx}).c, '"');
		from = (term){list_tail(next.c, &tail), next.ctx};
		next = resolve(w, from);
		name = rest_name(w, from, next, tmpbuf);
		cycle = on_path(w, next) || (looped && same(next, s->loop));
		depth++;
	}

	put(w, "\"");

	if (name) {
		put(w, "||");
		put(w, name);
	} else if (cycle) {
		put(w, "||");
		put_cycle(w, from, next);
	} else if (is_var(next.c)) {
		put(w, "||");
		put_var(w, next);
	} else if (!is_nil(next.c)) {
		const op_form f = form_of(w, next);
		put(w, "||");

		if (!cut_short(w, from, next, at_limit(w, depth) && is_compound(next.c)))
			write_nonvar(w, next, &f, f.pri || is_op_atom(w, next.c), depth);
	}
}

// TERMS

// Where the outermost write on this thread's stack began: one can come inside another, from portray/1

static pl_thread_local char *g_print_base;

// Past the depth limit, or half the stack, which -O0 and ASan frames reach far sooner

static bool too_deep(const writer *w)
{
	const uintptr_t base = (uintptr_t)g_print_base, here = (uintptr_t)__builtin_frame_address(0);
	const size_t limit = w->q->depth_limit;
	return (w->level > limit) || ((here < base) && ((base - here) / 512 > limit));
}

// Offer t to portray/1, and if it takes that write what it wrote. The hook may make atoms, so the pool is pinned under
// C_STR()s held up the stack, and other threads aren't kept waiting on the lock while it runs.

static bool portrayed(writer *w, term t)
{
	query *q = w->q;
	const ancestor *root = w->path;
	const pl_ctx save_ctx = q->latest_ctx;
	char *text;
	size_t len;

	while (root->up)
		root = root->up;

	g_atom_pins++;
	prolog_unlock(q->pl);
	const bool ok = portray_hook(q, t.c, t.ctx, root->t.c, root->t.ctx, &text, &len);
	prolog_lock(q->pl);
	g_atom_pins--;
	q->latest_ctx = save_ctx;

	if (!ok)
		return false;

	if (len) {
		put_n(w, text, len);
		w->end = is_symbol_char((unsigned char)text[len-1]) ? END_SYMBOL : END_OTHER;
	}

	TPL_free(text);
	return true;
}

static void write_any_list(writer *w, term t, unsigned depth)
{
	if (w->q->ignore_ops) {
		write_list_canonical(w, t, depth);
		return;
	}

	const spine s = is_string(t.c) ? (spine){0} : look_along(w, t);

	// A string that loops would read back as one with a variable for its tail, so only an answer has those

	if (is_string(t.c) ? w->strings && !is_codes(t.c) : s.chars.c && same(s.chars, t) && (w->answer || !s.loop.c))
		write_string(w, t, &s, depth);
	else
		write_list(w, t, &s, depth);
}

static void write_nonvar(writer *w, term t, const op_form *f, bool brackets, unsigned depth)
{
	const ancestor me = {w->path, t};
	const cell *c = t.c;

	if (brackets)
		put_open(w);

	w->path = &me;
	w->level++;

	if (too_deep(w)) {
		put_ellipsis(w);
		w->cut = true;
	} else if (w->q->portrayed && portrayed(w, t))
		;
	else if (is_handle(c))
		put_handle(w, c);
	else if (is_number(c))
		put_number(w, c);
	else if (is_list(c))
		write_any_list(w, t, depth);
	else if (!is_compound(c))
		put_atom(w, c);
	else if (f->pri)
		write_operator(w, t, f, depth);
	else
		write_compound(w, t, depth);

	w->level--;
	w->path = me.up;

	if (brackets) {
		put(w, ")");
		w->end = END_BRACKET;
	}
}

// Bracketed if it is an operator term that binds looser than max_pri

static void write_term(writer *w, term t, unsigned max_pri, unsigned depth)
{
	if (is_var(t.c)) {
		put_var(w, t);
		return;
	}

	const op_form f = form_of(w, t);
	write_nonvar(w, t, &f, f.pri > max_pri, depth);
}

// ENTRY POINTS

static bool has_portray(query *q)
{
	cell tmp = (cell){0};
	make_atom(&tmp, new_atom(q->pl, "portray"));
	set_arity(&tmp, 1);
	predicate *pr = find_predicate(q->pl->user_m, &tmp);
	return pr && pr->cnt;
}

// c as text in q->sb: running is 0 for a clause's own cells, -1 for the tracer. False when it ran out of memory.

static bool print_to_sb(query *q, cell *c, pl_ctx c_ctx, int running, bool canonical)
{
	if (canonical) {
		q->ignore_ops = true;
		q->quoted = 1;
	}

	writer w = {
		.q = q,
		.deref = running,
		.quote = (q->quoted > 0) || (!q->quoted && (running <= 0)),
		.strings = q->double_quotes && (q->st.m->flags.double_quote_chars || q->ball_strings),
		.answer = q->is_dump_vars,
		.cyclic = running && is_compound(c) && is_cyclic_term(q, c, c_ctx)
	};

	w.cut_cycles = w.cyclic && (w.answer || !q->max_depth);		// SWI and Scryer unroll a cycle down to a max_depth given too
	SB_init(q->sb);
	const bool save_portrayed = q->portrayed;
	q->portrayed = q->portrayed && running && has_portray(q);		// a copy for the hook needs real contexts
	char *save_base = g_print_base;

	if (!save_base)
		g_print_base = __builtin_frame_address(0);

	prolog_lock(q->pl);
	write_term(&w, (term){c, c_ctx}, q->has_priority ? q->write_priority : 1200, 0);
	prolog_unlock(q->pl);
	g_print_base = save_base;
	q->portrayed = save_portrayed;
	stringbuf *sb = &q->sb_buf;
	const int last = sb->dst > sb->buf ? (unsigned char)sb->dst[-1] : 0;
	q->ends_in_symbol = is_symbol_char(last);
	q->ends_in_quote = last == '\'';

	// Only a cycle or an answer may be cut off with ... and nothing said

	q->print_deep = w.cut && !w.answer && !w.cyclic;

	if (w.cut || w.cyclic)
		q->cycle_error = true;

	// A full stop needs layout after it, or a.b. follows, and before it if +. would be another atom

	if (q->fullstop)
		sb_try_strcat(sb, q->ends_in_symbol ? " ." : ".");

	if (q->nl || q->fullstop)
		sb_try_putchar(sb, q->nl ? '\n' : ' ');

	if (canonical) {
		q->ignore_ops = false;
		q->quoted = 0;
	}

	return !sb->oom;
}

// Hand q->sb over as a fresh allocation, or NULL when out of memory for the caller to report. By length, as an atom
// printed can hold a NUL.

static char *sb_take(query *q, bool ok, size_t *len)
{
	const size_t n = SB_strlen(q->sb);
	char *buf = ok ? TPL_malloc(n+2+1) : NULL;		// room for the "\n." a reparse appends

	if (buf) {
		memcpy(buf, SB_cstr(q->sb), n);
		buf[n] = '\0';
	}

	if (len)
		*len = buf ? n : 0;

	SB_free(q->sb);
	return buf;
}

// Write q->sb out and release it, through str when given one, else straight to fp. The two report a write error
// differently, a stream being closed and named in the error term.

static bool sb_flush(query *q, stream *str, FILE *fp, bool ok)
{
	if (!ok) {
		SB_free(q->sb);
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");
	}

	const char *src = SB_cstr(q->sb);
	const size_t len = SB_strlen(q->sb);

	if (!str) {
		ok = fwrite(src, 1, len, fp) == len;
		SB_free(q->sb);

		if (!ok)
			return throw_error(q, q->st.instr, q->st.cur_ctx, "existence_error", "stream");

		fflush(fp);
		return true;
	}

	const stream *base = stream_base(str);
	const int r = write_out(q, str, src, len, base->is_socket);
	SB_free(q->sb);

	if (!r)
		return false;

	if ((r < 0) || ferror(fp)) {
		cell tmp;
		make_int(&tmp, str->idx);
		tmp.flags |= FLAG_INT_STREAM;
		stream_close(q, str->idx);
		return throw_error(q, &tmp, q->st.cur_ctx, "existence_error", "stream");
	}

	// A regular file flushes as its buffer fills and on close, as in SWI; flushing every term was 17% of LPTP's time

	if (!base->is_file && !base->is_socket && (fflush(fp) == EOF) && ((errno == EAGAIN) || (errno == EWOULDBLOCK)))
		clearerr(fp);			// no room for the last of it yet: it stays buffered, and is no error for the next write

	return true;
}

static bool to_stream(query *q, stream *str, cell *c, pl_ctx c_ctx, int running, bool canonical)
{
	if (resuming_write(q))
		return write_or_throw(q, str, NULL, 0, stream_base(str)->is_socket);

	const bool ok = print_to_sb(q, c, c_ctx, running, canonical);

	if (q->print_deep) {
		SB_free(q->sb);
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "stack");
	}

	return sb_flush(q, str, stream_base(str)->fp_out, ok);
}

bool print_term_to_stream(query *q, stream *str, cell *c, pl_ctx c_ctx, int running)
{
	return to_stream(q, str, c, c_ctx, running, false);
}

bool print_canonical_to_stream(query *q, stream *str, cell *c, pl_ctx c_ctx, int running)
{
	return to_stream(q, str, c, c_ctx, running, true);
}

bool print_term(query *q, FILE *fp, cell *c, pl_ctx c_ctx, int running)
{
	return sb_flush(q, NULL, fp, print_to_sb(q, c, c_ctx, running, false));
}

bool print_canonical(query *q, FILE *fp, cell *c, pl_ctx c_ctx, int running)
{
	return sb_flush(q, NULL, fp, print_to_sb(q, c, c_ctx, running, true));
}

// With its length in bytes, for a caller that keeps a NUL the text may hold

char *print_term_to_strbufn(query *q, cell *c, pl_ctx c_ctx, int running, size_t *len)
{
	return sb_take(q, print_to_sb(q, c, c_ctx, running, false), len);
}

char *print_term_to_strbuf(query *q, cell *c, pl_ctx c_ctx, int running)
{
	return print_term_to_strbufn(q, c, c_ctx, running, NULL);
}

char *print_canonical_to_strbuf(query *q, cell *c, pl_ctx c_ctx, int running)
{
	return sb_take(q, print_to_sb(q, c, c_ctx, running, true), NULL);
}

// A ball as text, for an engine or callback to hand on, which parse_to_heap() reads back: quoted, and its strings in
// double quotes whatever the module's double_quotes flag, or a string came back a list. Without fullstop and nl,
// which a portray_clause can leave set, or the ball isn't one term (#948).

char *print_ball_to_strbuf(query *q, cell *c, pl_ctx c_ctx)
{
	q->fullstop = q->nl = false;
	q->numbervars = true;
	q->quoted = 1;
	q->double_quotes = q->ball_strings = true;
	char *s = print_term_to_strbuf(q, c, c_ctx, 1);
	clear_write_options(q);
	return s;
}

void partial_clear_write_options(query *q)
{
	q->max_depth = q->pl->def_max_depth;
	q->quoted = 0;
	q->nl = q->fullstop = q->varnames = q->ignore_ops = q->has_priority = false;
	q->numbervars = q->json = q->double_quotes = q->ball_strings = q->portrayed = false;
	q->variable_names = NULL;
	q->cycle_error = false;
}

void clear_write_options(query *q)
{
	partial_clear_write_options(q);
	q->print_idx = q->name_idx = 0;

	if (q->ignores)
		memset(q->ignores, 0, q->ignores_alloc * sizeof(bool));
}
