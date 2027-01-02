#include <ctype.h>
#include <fenv.h>
#include <float.h>
#include <math.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

#include "module.h"
#include "network.h"
#include "parser.h"
#include "prolog.h"
#include "query.h"

static const unsigned INITIAL_NBR_CELLS = 1000;
const char *g_solo = "!(){}[]|,;`'\"";

bool is_graphic(int ch)
{
	return (ch == '#') || (ch == '$') || (ch == '&')
		|| (ch == '*') || (ch == '+') || (ch == '-')
		|| (ch == '.') || (ch == '/') || (ch == ':')
		|| (ch == '<') || (ch == '=') || (ch == '>')
		|| (ch == '?') || (ch == '@') || (ch == '^')
		|| (ch == '~');
}

// Reports no memory for text being read, for which a term read by a goal throws: false

static bool parser_oom(parser *p, const char *doing)
{
	if (!p->do_read_term)
		fprintf(stderr, "Error: no memory, %s, %s:%d\n", doing, get_loaded(p->m, load_filename(p->m)), p->line_num);

	p->error_desc = "memory";
	p->error_type = "resource_error";
	p->error = true;
	return false;
}

// Whether memory has run out in the load p is for, which ends it

static bool load_ran_out(parser *p)
{
	if (!p->load || !load_oom(p->load))
		return false;

	if (!p->error_type)						// else it has been said
		parser_oom(p, "loading file");

	p->error = true;
	return true;
}

char *slicedup(const char *s, size_t n)
{
	char *ptr = TPL_malloc(n+1);

	if (!ptr)
		return NULL;

	memcpy(ptr, s, n);
	ptr[n] = '\0';
	return ptr;
}

int slicecmp(const char *s1, size_t len1, const char *s2, size_t len2)
{
	size_t min_len = len1 < len2 ? len1 : len2;
	int val = memcmp(s1, s2, min_len);
	if (val) return val > 0 ? 1 : -1;
	return len1 < len2 ? -1 : len1 > len2 ? 1 : 0;
}

// The next character of a string. A slice has no NUL after it, so its last can be cut short by its end.

static size_t string_char(const cell *l, const char *src, int *ch)
{
	const char *s = src;
	*ch = is_slice(l) ? get_char_utf8_to(&s, src + l->str_len) : get_char_utf8(&s);
	return s - src;
}

cell *list_head(cell *l, cell *tmp)
{
	if (!is_string(l))
		return l + 1;

	const char *src = is_slice(l) ? l->val_str : is_strbuf(l) ? (char*)l->val_strb->cstr + l->strb_off : (char*)l->val_chr + l->val_off;
	int ch;
	tmp->num_cells = 1;
	tmp->flags = 0;

	// A byte string is not UTF-8, so each byte is its own code point.

	if (is_codes(l)) {
		tmp->tag = TAG_INT;

		if (is_bytes(l))
			ch = (unsigned char)*src;
		else
			string_char(l, src, &ch);

		tmp->val_int = ch;
	} else {
		size_t char_len = is_bytes(l)
			? (size_t)put_char_utf8(tmp->val_chr, (unsigned char)*src)
			: string_char(l, src, &ch);

		if (char_len <= MAX_SMALL_STRING) {
			tmp->tag = TAG_CSTR;

			if (!is_bytes(l))
				memcpy(tmp->val_chr, src, char_len);

			tmp->val_chr[char_len] = '\0';
			tmp->chr_len = char_len;
		} else {
			tmp->tag = TAG_INTERNED;
			tmp->val_off = g_nil_s;
		}
	}

	set_arity(tmp, 0);

	return tmp;
}

cell *list_tail(cell *l, cell *tmp)
{
	if (!is_string(l)) {
		cell *h = l + 1;
		return h + h->num_cells;
	}

	const char *src = is_slice(l) ? l->val_str : is_strbuf(l) ? (char*)l->val_strb->cstr + l->strb_off : (char*)l->val_chr;
	int ch;
	size_t char_len = is_bytes(l) ? 1 : string_char(l, src, &ch);
	size_t str_len = is_slice(l) ? (size_t)l->str_len : is_strbuf(l) ? (size_t)l->val_strb->len - l->strb_off : (unsigned)l->chr_len;

	if (str_len == char_len) {
		tmp->tag = TAG_INTERNED;
		tmp->num_cells = 1;
		tmp->flags = 0;
		set_arity(tmp, 0);
		tmp->val_off = g_nil_s;
		return tmp;
	}

	if (is_slice(l)) {
		*tmp = *l;
		tmp->val_str = l->val_str + char_len;
		tmp->str_len = l->str_len - char_len;
		return tmp;
	}

	if (is_strbuf(l)) {
		*tmp = *l;
		tmp->strb_off = l->strb_off + char_len;
		tmp->strb_len = l->strb_len - char_len;
		return tmp;
	}

	*tmp = *l;
	memcpy(tmp->val_chr, l->val_chr + char_len, l->chr_len - char_len);
	tmp->val_chr[l->chr_len - char_len] = '\0';
	tmp->chr_len = l->chr_len - char_len;
	return tmp;
}

cell *get_logical_body(cell *c)
{
	cell *body = get_body(c);

	if (!body)
		return NULL;

	// A body of just 'true' is equivalent to no body at all,

	if (!get_arity(body) && is_interned(body) && (body->val_off == g_true_s))
		return NULL;

	return body;
}

size_t slicecpy(char *dst, size_t dstlen, const char *src, size_t len)
{
	char *save = dst;

	while ((dstlen-1) && len) {
		*dst++ = *src++;
		dstlen--;
		len--;
	}

	*dst = '\0';
	return dst - save;
}

static void *make_string_internal(cell *c, const char *s, size_t n, size_t off)
{
	strbuf *strb = TPL_malloc(sizeof(strbuf) + n + 1);
	if (!strb) return NULL;
	memcpy(strb->cstr, s, n);
	strb->cstr[n] = 0;
	strb->len = n;
	strb->refcnt = 1;
	c->val_strb = strb;
	c->strb_off = off;
	c->strb_len = n;
	c->flags |= (FLAG_MANAGED | FLAG_CSTR_BLOB);
	return strb;
}

// With no memory for the text these are false, and d is an atom with nothing to release

bool make_cstring(cell *d, const char *s)
{
	return make_cstringn(d, s, strlen(s));
}

bool make_string(cell *d, const char *s)
{
	return make_stringn(d, s, strlen(s));
}

bool make_cstringn(cell *d, const char *s, size_t n)
{
	if (!n) {
		make_atom(d, g_empty_s);
		return true;
	}

	if (n < MAX_SMALL_STRING) {
		make_smalln(d, s, n);
		return true;
	}

	*d = (cell){0};
	d->tag = TAG_CSTR;
	d->num_cells = 1;

	if (make_string_internal(d, s, n, 0))
		return true;

	make_atom(d, g_empty_s);
	return false;
}

bool make_stringn(cell *d, const char *s, size_t n)
{
	if (!n) {
		make_atom(d, g_empty_s);
		return true;
	}

	*d = (cell){0};
	d->tag = TAG_CSTR;
	d->flags = FLAG_CSTR_STRING;
	d->num_cells = 1;
	set_arity(d, 2);

	if (make_string_internal(d, s, n, 0))
		return true;

	make_atom(d, g_empty_s);
	return false;
}

void make_atom(cell *tmp, pl_idx offset)
{
	*tmp = (cell){0};
	tmp->tag = TAG_INTERNED;
	tmp->num_cells = 1;
	tmp->val_off = offset;
}

cell *make_nil(void)
{
	static cell tmp = {
		.tag = TAG_INTERNED,
		.num_cells = 1,
		.flags = 0,
		.small_arity = 0,
		.arity = 0,
		.val_off = 0
	};

	if (!tmp.val_off)
		tmp.val_off = g_nil_s;

	return &tmp;
}

void make_smalln(cell *tmp, const char *s, size_t n)
{
	*tmp = (cell){0};
	tmp->tag = TAG_CSTR;
	tmp->num_cells = 1;
	memcpy(tmp->val_chr, s, n);
	tmp->val_chr[n] = '\0';
	tmp->chr_len = n;
}

void make_var(cell *tmp, pl_idx off, unsigned var_num)
{
	*tmp = (cell){0};
	tmp->tag = TAG_VAR;
	tmp->num_cells = 1;
	tmp->var_num = var_num;
	tmp->val_off = off;

	if (off == g_anon_s)
		tmp->flags |= FLAG_VAR_ANON;
}

void make_float(cell *tmp, pl_flt v)
{
	*tmp = (cell){0};
	tmp->tag = TAG_FLOAT;
	tmp->num_cells = 1;
	tmp->val_float = v;
}

void make_int(cell *tmp, pl_int v)
{
	*tmp = (cell){0};
	tmp->tag = TAG_INT;
	tmp->num_cells = 1;
	set_smallint(tmp, v);
}

void make_uint(cell *tmp, pl_uint v)
{
	*tmp = (cell){0};
	tmp->tag = TAG_INT;
	tmp->num_cells = 1;
	set_smalluint(tmp, v);
}

void make_ptr(cell *tmp, void *v)
{
	*tmp = (cell){0};
	tmp->tag = TAG_INT;
	tmp->num_cells = 1;
	tmp->val_ptr = v;
}

void make_struct(cell *tmp, pl_idx offset, unsigned arity, pl_idx extra_cells)
{
	*tmp = (cell){0};
	tmp->tag = TAG_INTERNED;
	tmp->num_cells = 1 + extra_cells;
	tmp->arity = arity;
	tmp->val_off = offset;
}

void make_end(cell *tmp)
{
	*tmp = (cell){0};
	tmp->tag = TAG_END;
	tmp->num_cells = 1;
}

void make_blob(cell *tmp, void *ptr)
{
	*tmp = (cell){0};
	tmp->tag = TAG_BLOB;
	tmp->flags = FLAG_MANAGED;
	tmp->num_cells = 1;
	tmp->val_blob = ptr;
	tmp->val_blob->refcnt = 0;
}

// A foreign handle for v, of the type named by atom type, made in tmp for the caller to unshare: false for no memory.

bool make_foreign(cell *tmp, void *v, pl_idx type)
{
	blob *b = TPL_calloc(1, sizeof(blob));

	if (!b)
		return false;

	b->refcnt = 1;
	b->ptr = v;
	b->type = type;
	*tmp = (cell){0};
	tmp->tag = TAG_BLOB;
	tmp->flags = FLAG_MANAGED | FLAG_BLOB_FOREIGN;
	tmp->num_cells = 1;
	tmp->val_blob = b;
	return true;
}

void share_cells(cell *src, pl_idx num_cells)
{
	for (pl_idx i = 0; i < num_cells; i++, src++)
		share_cell(src);
}

void unshare_cells(cell *src, pl_idx num_cells)
{
	for (pl_idx i = 0; i < num_cells; i++, src++)
		unshare_cell(src);
}

void clear_clause(clause *cl)
{
	unshare_cells(cl->cells, cl->cidx);
	TPL_free(cl->alt);
	cl->alt = NULL;
	cl->num_vars = 0;
	cl->cidx = 0;
}

static bool make_room(parser *p, unsigned num)
{
	if ((p->cl->cidx+num) >= p->cl->num_allocated_cells) {
		pl_idx num_cells = (p->cl->num_allocated_cells + num) * 3 / 2;

		clause *cl = TPL_realloc(p->cl, sizeof(clause)+(sizeof(cell)*num_cells));

		// Sticky, so a caller that cannot report the failure itself still
		// stops the parse rather than writing past the clause.

		if (!cl)
			return parser_oom(p, "parsing term");

		p->cl = cl;
		p->cl->num_allocated_cells = num_cells;
	}

	return true;
}

static cell *make_a_cell(parser *p)
{
	if (!make_room(p, 1))
		return NULL;

	cell *ret = p->cl->cells + p->cl->cidx++;
	*ret = (cell){0};
	return ret;
}

// A number token's bigint or rational that no cell took: an error came first, or recovery skipped the token

void release_token_value(parser *p)
{
	if (!p->v_owned)
		return;

	unshare_cell(&p->v);
	p->v.flags = 0;
	p->v_owned = false;
}

void parser_reset(parser *p)
{
	release_token_value(p);
	p->was_consing = p->was_string = p->was_partial = p->did_getline = false;
	p->already_loaded_error = p->do_read_term = p->internal = p->one_shot = false;
	p->start_term = p->end_of_term = p->end_of_file = p->is_directive  = false;
	p->is_command = p->is_comment = p->is_consulting = p->is_symbol = false;
	p->is_string = p->is_quoted = p->is_var = p->is_op = p->skip = p->last_close = false;
	p->last_neg = p->no_fp = p->reuse= p->in_body = false;
	p->is_number_chars = p->expand_dcg = false;

	SB_free(p->token);
	p->nesting_parens = p->nesting_brackets = p->nesting_braces = 0;
	p->num_vars = 0;
	p->start_term = true;
	p->error = false;
	p->error_desc = NULL;
	p->error_type = NULL;
	p->cl->cidx = 0;
	p->flags = p->m->flags;
}

static void vartab_free(parser *p);

void parser_destroy(parser *p)
{
	if (!p) return;
	release_token_value(p);
	SB_free(p->token);
	TPL_free(p->save_line);

	if (p->cl) {
		clear_clause(p->cl);
		TPL_free(p->cl);
	}

	p->save_line = NULL;
	p->cl = NULL;
	vartab_free(p);
	TPL_free(p->frames);
	TPL_free(p->reduce_items);
	TPL_free(p->reduce_stack);
	TPL_free(p->reduce_cells);
	TPL_free(p);
}

// Returns NULL when out of memory rather than aborting. A ball that
// starts as text (engines, callbacks, limits) is read through
// parse_to_heap(), which needs a parser, so aborting here turned a catchable resource_error(memory)
// into a crash -- the tail of issue #801. Every caller checks.

// search_op() for the tokenizer, which asks about the same few names over and over: a short name's answer is
// kept until an op table changes anywhere, as ops_gen counts, or the parser's module does

static unsigned parser_search_op(parser *p, const char *name, unsigned *specifier, bool prefer_unifix)
{
	size_t len = strlen(name);

	if (!len || (len >= sizeof(p->op_lookups[0].name)))
		return search_op(p->m, name, specifier, prefer_unifix);

	unsigned gen = p->pl->ops_gen;
	unsigned h = ((unsigned char)name[0] + (unsigned char)name[len-1] + (unsigned)len * 7 + prefer_unifix) % (sizeof(p->op_lookups) / sizeof(p->op_lookups[0]));
	op_lookup *e = &p->op_lookups[h];

	if ((e->m != p->m) || (e->gen != gen) || (e->prefer_unifix != prefer_unifix) || strcmp(e->name, name)) {
		e->m = p->m;
		e->gen = gen;
		e->prefer_unifix = prefer_unifix;
		memcpy(e->name, name, len+1);
		e->specifier = 0;
		e->priority = search_op(p->m, name, &e->specifier, prefer_unifix);
	}

	if (specifier) *specifier = e->specifier;
	return e->priority;
}

// new_atom() for the tokenizer, or find_atom() if add is false: an atom's offset never changes, so a short name's is
// kept, and the global symtab's lock and search skipped for the few names a big term repeats

static pl_idx parser_atom(parser *p, const char *name, bool add)
{
	size_t len = strlen(name);

	if (!len || (len >= sizeof(p->atom_lookups[0].name)))
		return add ? new_atom(p->pl, name) : find_atom(p->pl, name);

	atom_lookup *e = &p->atom_lookups[((unsigned char)name[0] + (unsigned char)name[len-1] + (unsigned)len * 7) % (sizeof(p->atom_lookups) / sizeof(p->atom_lookups[0]))];

	if (e->off && !strcmp(e->name, name))
		return e->off;

	pl_idx off = add ? new_atom(p->pl, name) : find_atom(p->pl, name);

	if (off != ERR_IDX) {
		memcpy(e->name, name, len+1);
		e->off = off;
	}

	return off;
}

parser *parser_create(module *m)
{
	return parser_create_sized(m, INITIAL_NBR_CELLS);
}

// Room for a term of num_cells and the end assign_vars() adds, which make_room() wants a spare cell past.

parser *parser_create_sized(module *m, pl_idx num_cells)
{
	parser *p = TPL_calloc(1, sizeof(parser));

	if (!p)
		return NULL;

	p->pl = m->pl;
	p->m = m;
	p->mid = m->id;
	num_cells += 2;
	p->cl = TPL_calloc(1, sizeof(clause)+(sizeof(cell)*num_cells));

	if (!p->cl) {
		TPL_free(p);
		return NULL;
	}

	p->cl->num_allocated_cells = num_cells;
	p->start_term = true;
	p->flags = m->flags;
	p->line_num = 1;
	return p;
}

static void consultall(parser *p, cell *l)
{
	PROLOG_LIST_HANDLER(l);

	while (is_list(l)) {
		cell *h = PROLOG_LIST_HEAD(l);

		if (is_iso_list(h))
			consultall(p, h);
		else {
			char *s = C_STR(p, h);

			if (!load_file(p->m, s, false, true) && !load_ran_out(p))
				fprintf(stderr, "Error: file not found: '%s'\n", s);
		}

		l = PROLOG_LIST_TAIL(l);
	}
}

static bool is_dir_sep(int ch)
{
#ifdef _WIN32
	// Backslash only counts on Windows: on POSIX it is an ordinary
	// character and a file may legitimately be named with one.

	return (ch == '/') || (ch == '\\');
#else
	return ch == '/';
#endif
}

const char *last_dir_sep(const char *s)
{
	const char *last = NULL;

	for (const char *p = s; *p; p++) {
		if (is_dir_sep(*p))
			last = p;
	}

	return last;
}

bool is_absolute_path(const char *s)
{
#ifdef _WIN32
	if (isalpha((unsigned char)s[0]) && (s[1] == ':'))
		return true;
#endif

	return is_dir_sep(*s) || (*s == '~');
}

// A relative name - bare, ./, ../ or with directories - is taken
// relative to the file doing the consulting, as SWI and Scryer do. Like
// SWI, a name found only relative to the working directory still loads.
// Either separator ends the directory on Windows, since a name given there may still use '\'.

char *relative_to(const char *basefile, const char *relfile)
{
	const char *sep = basefile ? last_dir_sep(basefile) : NULL;
	char *tmpbuf = TPL_malloc((sep ? strlen(basefile) : 0) + strlen(relfile) + 1);

	if (!tmpbuf)
		return NULL;

	char *ptr = tmpbuf;

	if (sep && !is_absolute_path(relfile)) {
		// Keep the separator the base was written with, so a Windows
		// path stays a Windows path.

		size_t dirlen = (sep - basefile) + 1;
		memcpy(tmpbuf, basefile, dirlen);
		ptr = tmpbuf + dirlen;
	}

	size_t rellen = strlen(relfile) + 1;
	memcpy(ptr, relfile, rellen);

	if ((ptr != tmpbuf) && !source_exists(tmpbuf) && source_exists(relfile))
		memcpy(tmpbuf, relfile, rellen);

	return tmpbuf;
}

// The arity a directive gives, two more for a DCG's. False, with the load in error, if no predicate can have it: one cut
// to fit named another predicate, and one too large ended the load with nothing said.

static bool directive_arity(parser *p, const cell *c, bool dcg, unsigned *arity)
{
	const unsigned extra = dcg ? 2 : 0;

	if (is_int_in(c, 0, MAX_PROCEDURE_ARITY - extra)) {
		*arity = (unsigned)get_smallint(c) + extra;
		return true;
	}

	if (!p->do_read_term)
		fprintf(stderr, "Error: %s, %s:%d\n", !is_integer(c) ? "type error integer"
			: is_negative(c) ? "domain error not_less_than_zero" : "representation error max_procedure_arity",
			get_loaded(p->m, load_filename(p->m)), p->line_num);

	p->error = true;
	return false;
}

static void do_op(parser *p, cell *c, bool make_public, bool exported)
{
	cell *p1 = c + 1, *p2 = c + 2, *p3 = c + 3;

	if (!is_integer(p1) || !is_interned(p2) || (!is_atom(p3) && !is_list(p3))) {
		if (!p->do_read_term)
			fprintf(stderr, "Error: unknown op, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

		p->error = true;
		return;
	}

	if (!is_int_in(p1, 0, 1200)) {
		if (!p->do_read_term)
			fprintf(stderr, "Error: domain error operator_priority, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

		return;
	}

	unsigned specifier;
	char *spec = DUP_STRING(p, p2);

	if (!spec) {
		parser_oom(p, "setting op");
		return;
	}

	if (!strcmp(spec, "fx"))
		specifier = OP_FX;
	else if (!strcmp(spec, "fy"))
		specifier = OP_FY;
	else if (!strcmp(spec, "xf"))
		specifier = OP_XF;
	else if (!strcmp(spec, "yf"))
		specifier = OP_YF;
	else if (!strcmp(spec, "xfx"))
		specifier = OP_XFX;
	else if (!strcmp(spec, "xfy"))
		specifier = OP_XFY;
	else if (!strcmp(spec, "yfx"))
		specifier = OP_YFX;
	else {
		if (!p->do_read_term)
			fprintf(stderr, "Error: unknown op spec tag, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

		TPL_free(spec);
		return;
	}

	TPL_free(spec);
	PROLOG_LIST_HANDLER(p3);

	while (is_list(p3)) {
		cell *h = PROLOG_LIST_HEAD(p3);

		if (is_atom(h)) {
			char *name = DUP_STRING(p, h);

			if (!name) {
				parser_oom(p, "setting op");
				return;
			}

			unsigned tmp_optype = 0;
			unsigned tmp_pri = parser_search_op(p, name, &tmp_optype, get_arity(p3));

			if (IS_INFIX(specifier) && IS_POSTFIX(tmp_optype) && (true || p->m->flags.strict_iso)) {
				if (!p->do_read_term)
					fprintf(stderr, "Error: permission error set op, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

				TPL_free(name);
				return;
			}

			if (IS_POSTFIX(specifier) && IS_INFIX(tmp_optype) && (true || p->m->flags.strict_iso)) {
				if (!p->do_read_term)
					fprintf(stderr, "Error: permission error set op, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

				TPL_free(name);
				return;
			}

			if (!set_op(p->m, name, specifier, get_smallint(p1))) {
				if (!p->do_read_term)
					fprintf(stderr, "Error: could not set op, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

				TPL_free(name);
				continue;
			}

			if (exported)
				export_op(p->m, name, specifier);

			if (make_public) {
				if (!set_op(p->pl->user_m, name, specifier, get_smallint(p1))) {
					if (!p->do_read_term)
						fprintf(stderr, "Error: could not set op, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

					TPL_free(name);
					continue;
				}
			}

			TPL_free(name);
		}

		p3 = PROLOG_LIST_TAIL(p3);
	}

	if (is_atom(p3) && !is_nil(p3)) {
		char *name = DUP_STRING(p, p3);

		if (!name) {
			parser_oom(p, "setting op");
			return;
		}

		unsigned tmp_optype = 0;
		unsigned tmp_pri = parser_search_op(p, name, &tmp_optype, get_arity(p3));

		if (IS_INFIX(specifier) && IS_POSTFIX(tmp_optype) && (true || p->m->flags.strict_iso)) {
			if (!p->do_read_term)
				fprintf(stderr, "Error: permission error set op, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

			TPL_free(name);
			return;
		}

		if (IS_POSTFIX(specifier) && IS_INFIX(tmp_optype) && (true || p->m->flags.strict_iso)) {
			if (!p->do_read_term)
				fprintf(stderr, "Error: permission error set op, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

			TPL_free(name);
			return;
		}

		if (!set_op(p->m, name, specifier, get_smallint(p1))) {
			if (!p->do_read_term)
				fprintf(stderr, "Error: could not set op, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

			TPL_free(name);
			return;
		}

		if (exported)
			export_op(p->m, name, specifier);

		if (make_public) {
			if (!set_op(p->pl->user_m, name, specifier, get_smallint(p1))) {
				if (!p->do_read_term)
					fprintf(stderr, "Error: could not set op, %s:%u\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

				TPL_free(name);
				return;
			}
		}

		TPL_free(name);
	}
}

// One place to report a directive the loader could not make sense of.
// The wording is kept as it was: some callers treat it as an error and
// stop the load, others merely warn and carry on.

static void report_unknown_directive(parser *p, const char *severity, const char *dirname, unsigned arity)
{
	if (p->do_read_term || p->pl->quiet)
		return;

	fflush(stdout);
	fprintf(stderr, "%s: unknown directive: %s/%u\n", severity, dirname, arity);
}

// The test create_predicate() refuses by: an ISO builtin, which nothing may define, declare or export.

static bool is_iso_builtin_pi(parser *p, cell *key)
{
	bool found = false, evaluable = false;
	builtins *b = get_builtin_term(p->m, key, &found, &evaluable);
	return found && !evaluable && b && b->iso;
}

// dynamic, discontiguous or multifile for an ISO builtin is refused as SWI does, and the load goes on. It used to
// set the error the loader takes as the end of the file, so everything after it was dropped without a word.

static bool declares_iso_builtin(parser *p, cell *c_name, unsigned arity)
{
	cell tmp = *c_name;
	set_arity(&tmp, arity);

	if (!is_iso_builtin_pi(p, &tmp))
		return false;

	if (!p->do_read_term) {
		fflush(stdout);
		fprintf(stderr, "Error: no permission to modify static procedure %s/%u, %s:%d\n", C_STR(p, c_name), arity, get_loaded(p->m, load_filename(p->m)), p->line_num);
	}

	return true;
}

// For a directive or an expansion hook: prolog_load_context/2 gives p's module, whichever module asks. Memory that runs
// out in it is its own affair, not the load's, unless an exception ends a hook, as what it was to expand is lost.

static void execute_loading(const parser *p, query *q, cell *goal, unsigned num_vars, bool is_directive)
{
	const module *save = g_load_module;
	const unsigned failures = alloc_failures();
	g_load_module = p->m;
	execute(q, goal, num_vars);
	g_load_module = save;

	if (is_directive || (!q->did_throw && !q->error))
		alloc_failures_forget(failures);
}

// Runs a directive's goal, distinguishing a goal that raised from one
// that merely failed so the two can be reported differently...

static bool goal_run_reporting(parser *p, cell *goal, bool *raised)
{
	*raised = false;

	if (p->error || p->internal || !is_interned(goal))
		return false;

	query *q = query_create(p->m);

	if (!q) {
		p->error = true;
		return false;
	}

	execute_loading(p, q, goal, p->cl->num_vars, true);
	bool ok = (q->retry == QUERY_OK);

	if (!ok)
		*raised = q->did_throw || q->error;

	query_destroy(q);
	return ok;
}

static bool goal_run(parser *p, cell *goal)
{
	if (p->error || p->internal || !is_interned(goal))
		return false;

	if ((goal->val_off == g_goal_expansion_s) && (get_arity(goal) == 2))
		return false;

	if (goal->val_off == g_cut_s)
		return false;

	query *q = query_create(p->m);

	if (!q) {
		p->error = true;
		return false;
	}

	execute_loading(p, q, goal, p->cl->num_vars, false);

	if (q->retry != QUERY_OK) {
		query_destroy(q);
		return false;
	}

	query_destroy(q);
	return true;
}

static bool conditionals(parser *p, cell *d)
{
	load *l = p->load;
	p->skip = false;

	if (!l || !is_interned(d))
		return false;

	if (strcmp(C_STR(p, d), ":-"))
		return false;

	cell *c = d + 1;

	if (!is_interned(c))
		return false;

	const char *dirname = C_STR(p, c);

	bool is_if = !strcmp(dirname, "if") && (get_arity(c) == 1);
	bool is_elif = !strcmp(dirname, "elif") && (get_arity(c) == 1);
	bool is_else = !strcmp(dirname, "else") && (get_arity(c) == 0);
	bool is_endif = !strcmp(dirname, "endif") && (get_arity(c) == 0);

	// A stray elif, else or endif took the depth below zero, or blocked everything after it, and too many ifs ran
	// past the arrays: as in SWI, reported and ignored

	if (is_if && (l->if_depth >= (MAX_IF_DEPTH - 1))) {
		fprintf(stderr, "Error: conditional compilation nested too deeply, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);
		return true;
	}

	if ((is_elif || is_else || is_endif) && (l->if_depth <= 0)) {
		fprintf(stderr, "Error: :- %s without :- if, %s:%d\n", dirname, get_loaded(p->m, load_filename(p->m)), p->line_num);
		return true;
	}

	if (!strcmp(dirname, "if") && (get_arity(c) == 1) && !l->ifs_blocked[l->if_depth]) {
		bool ok = goal_run(p, FIRST_ARG(c));
		l->ifs_blocked[++l->if_depth] = !ok;
		l->ifs_done[l->if_depth] = ok;
		return true;
	}

	if (!strcmp(dirname, "if") && (get_arity(c) == 1)) {
		bool save1 = l->ifs_blocked[l->if_depth];
		l->ifs_blocked[++l->if_depth] = save1;
		l->ifs_done[l->if_depth] = true;
		return true;
	}

	if (!strcmp(dirname, "elif") && (get_arity(c) == 1) && !l->ifs_done[l->if_depth] && l->ifs_blocked[l->if_depth]) {
		bool ok = goal_run(p, FIRST_ARG(c));
		l->ifs_blocked[l->if_depth] = !ok;
		l->ifs_done[l->if_depth] = ok;
		return true;
	}

	if (!strcmp(dirname, "elif") && (get_arity(c) == 1)) {
		l->ifs_blocked[l->if_depth] = true;
		return true;
	}

	if (!strcmp(dirname, "else") && (get_arity(c) == 0) && !l->ifs_done[l->if_depth] && l->ifs_blocked[l->if_depth]) {
		l->ifs_blocked[l->if_depth] = false;
		l->ifs_done[l->if_depth] = true;
		return true;
	}

	if (!strcmp(dirname, "else") && (get_arity(c) == 0)) {
		l->ifs_blocked[l->if_depth] = true;
		return true;
	}

	if (!strcmp(dirname, "endif") && (get_arity(c) == 0)) {
		--l->if_depth;
		return true;
	}

	return false;
}

// Quads are queries using answer descriptions: a '?- Query.' term
// followed by terms describing the expected toplevel answers. See
// github.com/trealla-prolog/trealla issue #1063. Each quad is recorded
// as a '$quad'(Query, VarNames, AnswerDescription, File, Line) fact
// so that library(quads) can interpret them as tests at run time.
// Nothing is executed at load time.

void quad_reset(load *l)
{
	if (l->quad_query) {
		cell *c = l->quad_query;
		pl_idx num_cells = c->num_cells;

		for (pl_idx i = 0; i < num_cells; i++, c++)
			unshare_cell(c);

		TPL_free(l->quad_query);
		l->quad_query = NULL;
	}

	if (l->quad_name) {
		cell *c = l->quad_name;
		pl_idx num_cells = c->num_cells;

		for (pl_idx i = 0; i < num_cells; i++, c++)
			unshare_cell(c);

		TPL_free(l->quad_name);
		l->quad_name = NULL;
	}

	l->quad_recorded = false;

	l->quad_num_vars = 0;
	l->in_quad = false;
}

// A quad may be labelled: 'Name ?- Query.' names the query with a
// ground term, so a report can say which quad it is (issue #1071).
// The label carries no variables to share with the answer.

static bool is_ground_term(const cell *c)
{
	pl_idx num_cells = c->num_cells;

	for (pl_idx i = 0; i < num_cells; i++, c++) {
		if (is_var(c))
			return false;
	}

	return true;
}

// The shape of a toplevel answer, per the grammar in issue #1063
// plus the annotations used by existing quad suites (Flowlog), and
// outputs/1 for captured current-output (issue #1082).
//
// A toplevel answer reports an answer *substitution*, so every equation
// in it binds a variable: it has a variable on the left, and no variable
// is bound twice within one answer. '1 = X' and 'X = 1, X = 2' are
// therefore not answer descriptions (issue #1074).
//
// A substitution is also idempotent: no variable it binds occurs in what
// another equation binds. 'X = f(Y), Y = 1' is therefore not one either,
// the answer being 'X = f(1), Y = 1' (issue #1081). An answer annotated
// 'sto' is exempt, a cyclic term being what such a description states.
//
// Such a term is told apart from an ordinary clause that merely follows
// a quad, because nothing else could be meant by an equation directly
// after a query. ANSWER_BAD says so, and the caller reports it instead
// of quietly loading it (which would surface as a permission error on
// (=)/2, or, worse, as a quad that passes).
//
// The same applies once the principal functor is already one that marks
// an answer description — ','/2, ';'/2, '|'/2 (issue #1087). An unknown
// conjunct such as 'Y = 2, some_unknown_stuff' is still an answer
// description (malformed), not "not an answer description": returning
// ANSWER_NO would warn that the query has no description and fall
// through to a permission error on (',')/2.

enum answer_kind { ANSWER_NO = 0, ANSWER_OK, ANSWER_BAD };

// Inside a known answer-description constructor, a subterm that is not
// itself a description is a malformation of this one, not evidence that
// the outer term is an ordinary clause.

static enum answer_kind answer_as_part(enum answer_kind k)
{
	return (k == ANSWER_NO) ? ANSWER_BAD : k;
}

// The variables already bound by the answer being checked. A new one
// starts at each alternative, since ';' and '|' separate answers.

typedef struct {
	unsigned num_vars;
	unsigned var_num[MAX_VARS];
	bool sto;
} answer_vars;

static bool answer_vars_add(answer_vars *seen, unsigned var_num)
{
	for (unsigned i = 0; i < seen->num_vars; i++) {
		if (seen->var_num[i] == var_num)
			return false;
	}

	if (seen->num_vars < MAX_VARS)
		seen->var_num[seen->num_vars++] = var_num;

	return true;
}

static enum answer_kind answer_one(parser *p, const cell *c, answer_vars *seen);

static enum answer_kind answer_description(parser *p, const cell *c, answer_vars *seen)
{
	if (!is_interned(c))
		return ANSWER_NO;

	const char *name = C_STR(p, c);

	if (get_arity(c) == 0) {
		if (!strcmp(name, "sto"))
			seen->sto = true;

		return (!strcmp(name, "true") || !strcmp(name, "false")
			|| !strcmp(name, "...") || !strcmp(name, "loops")
			|| !strcmp(name, "instantiation_error")
			|| !strcmp(name, "system_error")
			|| !strcmp(name, "ad_infinitum")
			|| !strcmp(name, "sto")
			|| !strcmp(name, "unexpected")
			|| !strcmp(name, "inattendue")
			|| !strcmp(name, "other_answer_sequence")
			|| !strcmp(name, "maybe")
			|| !strcmp(name, "waits"))
			? ANSWER_OK : ANSWER_NO;
	}

	if (get_arity(c) == 2) {
		const cell *lhs = c + 1;
		const cell *rhs = lhs + lhs->num_cells;

		// 'V ~~ Spec' binds V to a float only approximately, to the
		// precision Spec is written to (issue #1145). It binds like an
		// equation does, so it is one for every check made here. The
		// operator is exported by library(quads), not global, so this
		// is only ever reached in a file that imported it.

		// A non-variable left of ~~ binds nothing, it is only tested against Spec (issue #1157).
		if (!strcmp(name, "~~") && !is_var(lhs))
			return ANSWER_OK;

		if (!strcmp(name, "=") || !strcmp(name, "~~")) {
			if (!is_var(lhs))
				return ANSWER_BAD;

			return answer_vars_add(seen, lhs->var_num) ? ANSWER_OK : ANSWER_BAD;
		}

		if (!strcmp(name, ",")) {
			enum answer_kind k = answer_as_part(answer_description(p, lhs, seen));

			if (k != ANSWER_OK)
				return k;

			return answer_as_part(answer_description(p, rhs, seen));
		}

		if (!strcmp(name, ";") || !strcmp(name, "|")) {
			answer_vars lhs_seen = {0}, rhs_seen = {0};
			enum answer_kind k = answer_as_part(answer_one(p, lhs, &lhs_seen));

			if (k != ANSWER_OK)
				return k;

			return answer_as_part(answer_one(p, rhs, &rhs_seen));
		}

		if (!strcmp(name, "error")
			|| !strcmp(name, "type_error")
			|| !strcmp(name, "domain_error")
			|| !strcmp(name, "existence_error"))
			return ANSWER_OK;
	}

	if (get_arity(c) == 1)
		return (!strcmp(name, "throw")
			|| !strcmp(name, "syntax_error")
			|| !strcmp(name, "representation_error")
			|| !strcmp(name, "resource_error")
			|| !strcmp(name, "evaluation_error")
			|| !strcmp(name, "uninstantiation_error")
			|| !strcmp(name, "outputs")
			|| !strcmp(name, "inputs")
			|| !strcmp(name, "peeks"))
			? ANSWER_OK : ANSWER_NO;

	if (get_arity(c) == 3)
		return !strcmp(name, "permission_error") ? ANSWER_OK : ANSWER_NO;

	return ANSWER_NO;
}

// Walk the equations of one answer again, now that every variable it
// binds is known, and check that none of them occurs on a right-hand
// side. Alternatives are not entered: each is an answer of its own and
// has been checked against its own set.

static bool answer_is_substitution(parser *p, const cell *c, const answer_vars *seen)
{
	if (!is_interned(c) || (get_arity(c) != 2))
		return true;

	const char *name = C_STR(p, c);
	const cell *lhs = c + 1;
	const cell *rhs = lhs + lhs->num_cells;

	if (!strcmp(name, ","))
		return answer_is_substitution(p, lhs, seen)
			&& answer_is_substitution(p, rhs, seen);

	if (strcmp(name, "=") && strcmp(name, "~~"))
		return true;

	pl_idx num_cells = rhs->num_cells;

	for (pl_idx i = 0; i < num_cells; i++, rhs++) {
		if (!is_var(rhs))
			continue;

		for (unsigned j = 0; j < seen->num_vars; j++) {
			if (seen->var_num[j] == rhs->var_num)
				return false;
		}
	}

	return true;
}

// One answer: its shape, then the substitution property over the whole
// of it, which is only decidable once all its equations have been seen.

static enum answer_kind answer_one(parser *p, const cell *c, answer_vars *seen)
{
	enum answer_kind k = answer_description(p, c, seen);

	if ((k != ANSWER_OK) || seen->sto)
		return k;

	return answer_is_substitution(p, c, seen) ? ANSWER_OK : ANSWER_BAD;
}

// Build and assert
// '$quad'(Id, Query, VarNames, AnswerDescription, File, Line).
// The query was read as one term and the answer description as another,
// so their variables can only be related by name: VarNames is a list of
// Name=Var pairs covering the named variables of both terms, and
// library(quads) unifies same-named entries.
//
// Id is the label of 'Name ?- Query.' and an unbound variable when the
// quad is written with the prefix operator, so 'this quad has no name'
// needs no reserved atom.

static void quad_record(parser *p, cell *ad)
{
	module *m = p->m;
	load *l = p->load;
	cell *q = l->quad_query;
	cell *id = l->quad_name;
	pl_idx q_num_cells = q->num_cells;
	pl_idx ad_num_cells = ad->num_cells;
	pl_idx id_num_cells = id ? id->num_cells : 1;
	unsigned q_num_vars = l->quad_num_vars;
	unsigned ad_num_vars = p->cl->num_vars;
	unsigned total_vars = q_num_vars + ad_num_vars;
	unsigned id_var_num = total_vars;
	if (!id) total_vars++;

	// Collect the named variables of both terms (first occurrence
	// each). Answer-description vars are renumbered +q_num_vars.

	struct { unsigned var_num; pl_idx off; uint16_t flags; } *vt;
	vt = TPL_malloc(sizeof(*vt) * (total_vars ? total_vars : 1));
	if (!vt) { p->error = true; return; }
	bool *seen = TPL_calloc(total_vars ? total_vars : 1, sizeof(bool));
	if (!seen) { TPL_free(vt); p->error = true; return; }
	unsigned num_named = 0;

	for (int pass = 0; pass < 2; pass++) {
		const cell *c = pass ? ad : q;
		pl_idx num_cells = pass ? ad_num_cells : q_num_cells;
		unsigned offset = pass ? q_num_vars : 0;

		for (pl_idx i = 0; i < num_cells; i++, c++) {
			if (!is_var(c))
				continue;

			unsigned var_num = c->var_num + offset;

			if (seen[var_num] || is_anon(c) || !strcmp(C_STR(p, c), "_"))
				continue;

			seen[var_num] = true;
			vt[num_named].var_num = var_num;
			vt[num_named].off = c->val_off;
			vt[num_named].flags = c->flags;
			num_named++;
		}
	}

	// '$quad'/5 + Query + VarNames list + AnswerDescription + File + Line

	pl_idx vn_num_cells = (4 * num_named) + 1;
	pl_idx total = 1 + id_num_cells + q_num_cells + vn_num_cells + ad_num_cells + 1 + 1;
	cell *tmp = TPL_calloc(total, sizeof(cell));

	if (!tmp) {
		TPL_free(vt);
		TPL_free(seen);
		p->error = true;
		return;
	}

	cell *dst = tmp;
	dst->tag = TAG_INTERNED;
	dst->val_off = g_sys_quad_s;
	dst->flags = 0;
	set_arity(dst, 6);
	dst->num_cells = total;
	dst++;

	if (id) {
		dup_cells(dst, id, id_num_cells);
	} else {
		dst->tag = TAG_VAR;
		dst->var_num = id_var_num;
		dst->val_off = g_anon_s;
		dst->flags = FLAG_VAR_ANON;
		dst->num_cells = 1;
	}

	dst += id_num_cells;

	dup_cells(dst, q, q_num_cells);
	dst += q_num_cells;

	for (unsigned i = 0; i < num_named; i++) {
		dst->tag = TAG_INTERNED;			// list cell
		dst->val_off = g_dot_s;
		dst->flags = 0;
		set_arity(dst, 2);
		dst->num_cells = (4 * (num_named - i)) + 1;
		dst++;
		dst->tag = TAG_INTERNED;			// Name = Var
		dst->val_off = g_eq_s;
		dst->flags = 0;
		set_arity(dst, 2);
		dst->num_cells = 3;
		dst++;
		dst->tag = TAG_INTERNED;			// Name
		dst->val_off = vt[i].off;
		dst->num_cells = 1;
		dst++;
		dst->tag = TAG_VAR;					// Var
		dst->var_num = vt[i].var_num;
		dst->val_off = vt[i].off;
		dst->flags = vt[i].flags;
		dst->num_cells = 1;
		dst++;
	}

	dst->tag = TAG_INTERNED;
	dst->val_off = g_nil_s;
	dst->num_cells = 1;
	dst++;

	dup_cells(dst, ad, ad_num_cells);

	for (pl_idx i = 0; i < ad_num_cells; i++) {
		if (is_var(dst+i))
			(dst+i)->var_num += q_num_vars;
	}

	dst += ad_num_cells;

	dst->tag = TAG_INTERNED;
	dst->val_off = new_atom(p->pl, get_loaded(m, load_filename(m)));

	if (dst->val_off == ERR_IDX)
		make_atom(dst, g_nil_s);			// the load fails

	dst->num_cells = 1;
	dst++;

	dst->tag = TAG_INT;
	set_smallint(dst, l->quad_line_num);
	dst->num_cells = 1;

	TPL_free(vt);
	TPL_free(seen);

	// Quads are recorded as data, so a program can add or retract them
	// the way it can any other data. Without this the first recorded
	// quad would make '$quad'/5 static and a later assertz/1 would raise
	// a permission error.

	set_dynamic_in_db(m, "$quad", 6);

	if (!assertz_to_db(m, m->id, total_vars, tmp, true)) {
		fprintf(stderr, "Warning: could not record quad, %s:%d\n", get_loaded(m, load_filename(m)), l->quad_line_num);
		cell *c = tmp;

		for (pl_idx i = 0; i < total; i++, c++)
			unshare_cell(c);
	}

	// On success the asserted copy takes over the cell references

	TPL_free(tmp);
}

static bool quads(parser *p, cell *d)
{
	module *m = p->m;
	load *l = p->load;

	if (!l || p->internal || p->error)
		return false;

	if (!is_interned(d))
		return false;

	// '?- Query.' or, labelled with a ground term, 'Name ?- Query.'

	if (is_named(d, g_quad_s) && ((get_arity(d) == 1) || (get_arity(d) == 2))) {
		cell *id = (get_arity(d) == 2) ? d + 1 : NULL;
		cell *q = id ? id + id->num_cells : d + 1;

		// A non-ground label is recorded like a malformed answer
		// description (issue #1078): do not set p->error, or the rest
		// of the file is abandoned and later quads never run. The
		// following answer terms must still be consumed, and
		// library(quads) reports the bad identifier as failed.

		if (l->quad_query && !l->quad_recorded)
			fprintf(stderr, "Warning: quad query without answer description, %s:%d\n", get_loaded(m, load_filename(m)), l->quad_line_num);

		quad_reset(l);
		l->quad_query = TPL_malloc(sizeof(cell) * q->num_cells);

		if (!l->quad_query) {
			p->error = true;
			return true;
		}

		dup_cells(l->quad_query, q, q->num_cells);

		if (id) {
			// A non-ground label cannot be stored as-is: a variable
			// label is indistinguishable from an unlabelled quad once
			// retrieved. Record a ground sentinel so the load can
			// continue (issue #1078) and library(quads) reports it.
			if (!is_ground_term(id)) {
				l->quad_name = TPL_malloc(sizeof(cell));

				if (!l->quad_name) {
					p->error = true;
					return true;
				}

				make_atom(l->quad_name, new_atom(p->pl, "$bad_quad_identifier"));
			} else {
				l->quad_name = TPL_malloc(sizeof(cell) * id->num_cells);

				if (!l->quad_name) {
					p->error = true;
					return true;
				}

				dup_cells(l->quad_name, id, id->num_cells);
			}
		}

		l->quad_num_vars = p->cl->num_vars;
		l->quad_line_num = p->line_num_start ? p->line_num_start : p->line_num;
		l->in_quad = true;
		p->line_num_start = 0;

		// Release the parser's own reference on the consumed term.
		// Ordinary clause loading hands these cells to assertz_to_db(),
		// which takes the reference over - which is why the caller can
		// reset cl->cidx without unsharing. A quad instead dup_cells()
		// its own copy, so the parser's reference is still outstanding
		// and nothing else will ever drop it.

		unshare_cells(d, d->num_cells);
		return true;
	}

	if (!l->in_quad)
		return false;

	answer_vars seen = {0};
	enum answer_kind kind = answer_one(p, d, &seen);

	if (kind == ANSWER_NO) {
		if (l->quad_query && !l->quad_recorded)
			fprintf(stderr, "Warning: quad query without answer description, %s:%d\n", get_loaded(m, load_filename(m)), l->quad_line_num);

		quad_reset(l);
		return false;
	}

	// A quad may carry more than one answer description, and all of
	// them have to hold. Keep the query so each following description
	// is recorded against it, rather than discarding all but the first.
	//
	// A malformed one (ANSWER_BAD) is recorded too, so the load carries
	// on and run_quads reports it as failed, rather than each such case
	// needing a file of its own (issue #1078). It must still be consumed
	// here: left to ordinary clause loading, an equation would surface
	// as a permission error on (=)/2. library(quads) repeats the shape
	// check, so nothing is lost by not reporting it now.

	if (l->quad_query) {
		quad_record(p, d);
		l->quad_recorded = true;
		l->in_quad = true;		// keep consuming answer-shaped terms
	}

	p->line_num_start = 0;

	// As above: quad_record() dup_cells() into the '$quad'/6 it asserts,
	// so the answer description's own cells are still held by the parser
	// here. Every string literal in an answer description leaked one
	// strbuf without this.

	unshare_cells(d, d->num_cells);
	return true;
}

// A directive is a *declaration* if it tells the loader something about
// how to read or organise the remaining terms. Anything else is, per ISO
// 7.4.2, simply a goal to be executed at this point in the load.

static bool is_declaration_name(const char *name)
{
	static const char *s_names[] = {
		"attribute", "autoload", "create_prolog_flag", "discontiguous",
		"dynamic", "elif", "else", "encoding", "endif", "ensure_loaded",
		"export", "foreign_struct", "help", "if", "include", "info",
		"initialization", "meta_predicate", "module", "multifile", "op",
		"public", "reexport", "set_prolog_flag",
		"use_foreign_module", "use_module",
		NULL
	};

	for (const char **n = s_names; *n; n++) {
		if (!strcmp(*n, name))
			return true;
	}

	return false;
}

// Note: a conjunction counts as a declaration only if every conjunct is
// one, so that ':- dynamic(a/1), dynamic(b/1).' is still handled by the
// loader while ':- write(hello), nl.' is run as an ordinary goal...

static bool is_declaration(parser *p, cell *c)
{
	while (is_interned(c) && (c->val_off == g_conjunction_s) && (get_arity(c) == 2)) {
		cell *lhs = c + 1;

		if (!is_declaration(p, lhs))
			return false;

		c = lhs + lhs->num_cells;
	}

	return is_interned(c) && is_declaration_name(C_STR(p, c));
}

// Does this directive (or any conjunct of it) declare an
// initialization goal? Those are recorded whole for the end-of-load
// runner, so they are not split apart.

static bool has_initialization(parser *p, cell *c)
{
	while (is_interned(c) && (c->val_off == g_conjunction_s) && (get_arity(c) == 2)) {
		cell *lhs = c + 1;

		if (has_initialization(p, lhs))
			return true;

		c = lhs + lhs->num_cells;
	}

	return is_interned(c) && !strcmp(C_STR(p, c), "initialization") && (get_arity(c) == 1);
}

static bool directive_term(parser *p, cell *c);


static bool directives(parser *p, cell *d)
{
	p->skip = false;

	if (!is_interned(d))
		return false;

	if (is_list(d) && p->is_command) {
		consultall(p, d);
		p->skip = true;
		return false;
	}

	if (strcmp(C_STR(p, d), ":-"))
		return false;

	if (get_arity(d) != 1)
		return false;

	cell *c = d + 1;

	if (!is_interned(c))
		return false;

	if (is_module_gone(p->m, p->mid)) {
		p->error = true;
		return true;
	}

	// A :- [File] directive is a goal like any other, so it loads relative to this file, as in SWI

	// Its cells hold '$directive'(Id, Goal) as well, which initialization/1 makes of them

	d->val_off = new_atom(p->pl, "$directive");
	CLR_OP(d);

	return directive_term(p, c);
}

// SWI's ':- dynamic Spec as Opts', where any conjunct may carry its own
// `as`, and ':- dynamic(Specs, OptList)'. The options can only say
// whether the predicates are incremental; others are refused, not ignored.

static bool has_as(parser *p, cell *c)
{
	while (is_interned(c) && (c->val_off == g_conjunction_s) && (get_arity(c) == 2)) {
		cell *lhs = c + 1;

		if (has_as(p, lhs))
			return true;

		c = lhs + lhs->num_cells;
	}

	return is_interned(c) && (get_arity(c) == 2) && !strcmp(C_STR(p, c), "as");
}

static bool dynamic_option(parser *p, cell *o, bool *incremental)
{
	const char *name = is_interned(o) ? C_STR(p, o) : "";
	cell *arg = o + 1;

	if (is_atom(o) && (!strcmp(name, "incremental") || !strcmp(name, "opaque")))
		*incremental = !strcmp(name, "incremental");
	else if (is_compound(o) && (get_arity(o) == 1) && !strcmp(name, "incremental")
		&& is_atom(arg) && (!strcmp(C_STR(p, arg), "true") || !strcmp(C_STR(p, arg), "false")))
		*incremental = !strcmp(C_STR(p, arg), "true");
	else if (!(is_compound(o) && (get_arity(o) == 1) && !strcmp(name, "abstract")
		&& is_smallint(arg) && !get_smallint(arg))) {
		if (!p->do_read_term && !p->pl->quiet)
			fprintf(stderr, "Error: dynamic option %s, %s:%d\n", *name ? name : "?", get_loaded(p->m, load_filename(p->m)), p->line_num);

		p->error = true;
		return false;
	}

	return true;
}

static bool dynamic_specs(parser *p, cell *c, cell *spec, bool incremental)
{
	while (is_interned(spec) && (spec->val_off == g_conjunction_s) && (get_arity(spec) == 2)) {
		cell *lhs = spec + 1;

		if (!dynamic_specs(p, c, lhs, incremental))
			return false;

		spec = lhs + lhs->num_cells;
	}

	if (is_interned(spec) && (get_arity(spec) == 2) && !strcmp(C_STR(p, spec), "as")) {
		cell *o = spec + 1 + spec[1].num_cells;

		while (is_interned(o) && (o->val_off == g_conjunction_s) && (get_arity(o) == 2)) {
			if (!dynamic_option(p, o + 1, &incremental))
				return false;

			o = o + 1 + o[1].num_cells;
		}

		if (!dynamic_option(p, o, &incremental))
			return false;

		return dynamic_specs(p, c, spec + 1, incremental);
	}

	// Anything else goes through the ordinary dynamic/1, as dynamic(Spec)

	cell *tmp = TPL_malloc(sizeof(cell) * (1 + spec->num_cells));

	if (!tmp) {
		p->error = true;
		return false;
	}

	tmp[0] = *c;
	set_arity(tmp, 1);
	tmp->num_cells = 1 + spec->num_cells;
	memcpy(tmp + 1, spec, sizeof(cell) * spec->num_cells);
	p->dyn_incremental = incremental;
	directive_term(p, tmp);
	p->dyn_incremental = false;
	TPL_free(tmp);
	return !p->error;
}

static bool dynamic_with_options(parser *p, cell *c)
{
	cell *p1 = c + 1;
	bool incremental = false;

	if (get_arity(c) == 2) {
		cell *l = p1 + p1->num_cells;
		PROLOG_LIST_HANDLER(l);

		while (is_iso_list(l)) {
			if (!dynamic_option(p, PROLOG_LIST_HEAD(l), &incremental))
				return true;

			l = PROLOG_LIST_TAIL(l);
		}

		if (!is_nil(l)) {
			if (!p->do_read_term && !p->pl->quiet)
				fprintf(stderr, "Error: dynamic options not a list, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

			p->error = true;
			return true;
		}
	}

	dynamic_specs(p, c, p1, incremental);
	return true;
}

// Handles one directive. A conjunction of declarations is the same as
// giving them separately, so ':- dynamic(a/1), dynamic(b/1).' recurses
// into each conjunct rather than trying to read ',' as a declaration.
// initialization/1 is excluded: its goal is recorded as a whole
// '$directive'(Id, G) fact for the end-of-load runner to
// retract, which a conjunction would not match.

static bool directive_term(parser *p, cell *c)
{
	module *m = p->m;
	const char *dirname = C_STR(p, c);

	// Every conjunct is then a declaration, so the chain is walked in a loop, checked once

	if (is_named(c, g_conjunction_s) && (get_arity(c) == 2)
		&& is_declaration(p, c) && !has_initialization(p, c)) {
		while (is_named(c, g_conjunction_s) && (get_arity(c) == 2)) {
			cell *lhs = c + 1;

			if (!directive_term(p, lhs) || p->error)
				return false;

			c = lhs + lhs->num_cells;
		}

		return directive_term(p, c);
	}

	// include/1 and ensure_loaded/1 hand theirs up, since they load
	// with init false and leave their goals for the load still going on
	// to run. A module file's are its own.

	if (!strcmp(dirname, "initialization") && (get_arity(c) == 1)) {
		load *l = p->load && p->load->module ? p->load : p->load ? p->load->init_by : NULL;

		if (l) {
			l->saw_initialization = true;
			set_arity(c-1, 2);
			make_int(c, l->id);
		}

		return false;
	}

	// Not a declaration? Then it's a goal: run it here, at its position
	// in the load, rather than silently discarding it...

	if (!is_declaration(p, c)) {
		bool raised = false;

		if (!goal_run_reporting(p, c, &raised)
			&& !p->internal && !p->do_read_term && !p->pl->quiet) {
			fflush(stdout);
			fprintf(stderr, "Warning: directive %s: %s/%u, %s:%d\n",
				raised ? "raised an exception" : "failed",
				dirname, (unsigned)get_arity(c),
				get_loaded(p->m, load_filename(p->m)), p->line_num);
		}

		return true;
	}

	if (!strcmp(dirname, "info") && (get_arity(c) == 1)) {
		printf("INFO: %s\n", C_STR(p, FIRST_ARG(c)));
		return true;
	}

	cell *p1 = c + 1;

	if (!strcmp(dirname, "help") && (get_arity(c) == 2)) {
		// An atom here is a zero-arity predicate. This used to bail out,
		// so ':- help(foo, [...])' was accepted and silently did nothing
		// - which is why nothing in library/ documents a 0-arity
		// predicate.
		if (!is_compound(p1) && !is_atom(p1)) return true;
		cell *p2 = p1 + p1->num_cells;
		if (!is_iso_list_or_nil(p2)) return true;
		PROLOG_LIST_HANDLER(p2);
		char *desc = NULL;
		bool iso = false;

		while (is_iso_list(p2)) {
			cell *h = PROLOG_LIST_HEAD(p2);

			if (is_compound(h) && is_atom(h+1) && !strcmp(C_STR(p, h), "iso")) {
				cell *arg = h + 1;
				iso = !strcmp(C_STR(p, arg), "true");

				if (iso) {
					predicate *pr = find_predicate(p->m, p1);

					if (pr)
						pr->is_iso = true;
				}
			}

			if (is_compound(h) && is_atom(h+1) && !strcmp(C_STR(p, h), "desc")) {
				cell *arg = h + 1;
				TPL_free(desc);
				desc = DUP_STRING(p, arg);
			}

			p2 = PROLOG_LIST_TAIL(p2);
		}

		pl_ctx p1_ctx = 0;
		query q = (query){0};
		q.pl = p->pl;
		enter_module(&q, p->m);
		q.depth_limit = g_max_depth;
		char *dst;

		// Argument by argument, so an operator name doesn't print infix.

		if (get_arity(p1)) {
			SB_alloc(sb, 256);
			SB_strcat(sb, C_STR(p, p1));
			SB_strcat(sb, "(");
			cell *arg = p1 + 1;

			for (unsigned i = 0; i < get_arity(p1); i++, arg += arg->num_cells) {
				char *s = print_term_to_strbuf(&q, arg, p1_ctx, 0);
				if (i) SB_strcat(sb, ",");
				SB_strcat(sb, s ? s : "");
				TPL_free(s);
			}

			SB_strcat(sb, ")");
			dst = SB_detach(sb);
		} else
			dst = print_term_to_strbuf(&q, p1, p1_ctx, 0);

		builtins *ptr = TPL_calloc(1, sizeof(builtins));
		char *help_name = TPL_strdup(C_STR(p, p1));

		if (!dst || !ptr || !help_name) {
			TPL_free(desc);
			TPL_free(dst);
			TPL_free(ptr);
			TPL_free(help_name);
			parser_oom(p, "loading file");
			return true;
		}

		ptr->name = help_name;
		ptr->arity = get_arity(p1);
		ptr->m = p->m;
		ptr->desc = desc;
		char *src = dst;

		while (*src && (*src != '('))
			src++;

		if (*src == '(')
			src++;

		// Strip the closing paren of the argument list. With no arguments
		// there is no paren, and chopping the last character would eat a
		// letter off the name.

		if (get_arity(p1)) {
			char *end = dst + strlen(dst) - 1;
			*end = '\0';
		}

		ptr->help = *src ? src : dst;
		ptr->help2 = dst;
		ptr->iso = iso;
		ptr->via_directive = true;

		if (!sl_app(p->pl->help, ptr->name, ptr)) {
			ptrfree(NULL, ptr, NULL);
			parser_oom(p, "loading file");
			return true;
		}

		if (ptr->iso)
			push_property(p->m, ptr->name, ptr->arity, "iso");

		push_template(p->m, ptr->name, ptr->arity, ptr);
		return true;
	}

	if (!strcmp(dirname, "include") && (get_arity(c) == 1)) {
		if (!is_atom(p1)) return true;
		unsigned save_line_nbr = p->line_num;
		const char *name = C_STR(p, p1);
		char *filename = relative_to(loading_base(p->m), name);

		if (!filename) {
			parser_oom(p, "loading file");
			return true;
		}

		if (!load_file(p->m, filename, true, false)) {
			if (!load_ran_out(p) && !p->do_read_term)
				fprintf(stderr, "Error: not found: %s:%d\n", filename, p->line_num);

			TPL_free(filename);
			p->line_num = save_line_nbr;
			p->error = true;
			return true;
		}

		TPL_free(filename);
		p->line_num = save_line_nbr;
		return true;
	}

	if (!strcmp(dirname, "ensure_loaded") && (get_arity(c) == 1)) {
		if (!is_atom(p1)) return true;
		unsigned save_line_nbr = p->line_num;
		const char *name = C_STR(p, p1);
		char *filename = relative_to(loading_base(p->m), name);

		if (!filename) {
			parser_oom(p, "loading file");
			return true;
		}

		module *loaded_m = load_file(p->m, filename, false, false);

		if (!loaded_m) {
			if (!load_ran_out(p) && !p->do_read_term)
				fprintf(stderr, "Error: not found: %s:%d\n", filename, p->line_num);

			TPL_free(filename);
			p->line_num = save_line_nbr;
			p->error = true;
			return true;
		}

		import_module_file(p->m, p->mid, loaded_m);
		TPL_free(filename);
		p->line_num = save_line_nbr;
		return true;
	}

	if (!strcmp(dirname, "attribute") && (get_arity(c) == 1)) {
		for (cell *arg = c + 1;; arg += 4) {
			const bool more = is_named(arg, g_conjunction_s);
			cell *f = more ? arg + 1 : arg;
			unsigned arity;

			if (!is_compound(f) || !is_named(f, g_slash_s) || !is_atom(f+1)) {
				if (!p->do_read_term)
					fprintf(stderr, "Error: type error predicate_indicator, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

				p->error = true;
				return true;
			}

			if (!directive_arity(p, f+2, false, &arity))
				return true;

			prolog_lock_mod(p->pl, p->m);
			const bool ok = module_declare_attribute(p->m, C_STR(p->m, f+1), arity);
			prolog_unlock_mod(p->pl, p->m);

			if (!ok)
				p->error = true;

			if (!ok || !more)
				return true;
		}
	}

	if (!strcmp(dirname, "module") && (get_arity(c) >= 1)) {
		module *save_m = p->m;
		const char *name = "";
		char tmpbuf[1024];

		if (is_var(p1)) {
			snprintf(tmpbuf, sizeof(tmpbuf), "%s", load_filename(p->m));
			char *ptr = tmpbuf + strlen(tmpbuf) - 1;

			while (*ptr && (*ptr != '.') && (ptr != tmpbuf))
				ptr--;

			if (*ptr == '.')
				*ptr = '\0';

			name = tmpbuf;
		} else if (!is_atom(p1)) {
			if (!p->do_read_term)
				fprintf(stderr, "Error: module name not an atom, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

			p->error = true;
			return true;
		} else
			name = C_STR(p, p1);

		bool is_loaded, reload;
		module *tmp_m = p->load ? load_module(p, name, &is_loaded, &reload) : NULL;

		if (!tmp_m) {
			if (!load_ran_out(p) && !p->do_read_term)
				fprintf(stderr, "Error: module creation failed: %s, %s:%d\n", name, get_loaded(p->m, load_filename(p->m)), p->line_num);

			p->error = true;
			return true;
		}

		if (is_loaded) {
			p->already_loaded_error = true;
			p->m = tmp_m;
			p->mid = tmp_m->id;
			return true;
		}

		if (!reload && (tmp_m != p->m))
			module_add_use(p->m, tmp_m);

		p->m = tmp_m;
		p->mid = tmp_m->id;

		if (get_arity(c) == 1)
			return true;

		cell *p2 = c + 2;
		PROLOG_LIST_HANDLER(p2);

		while (is_iso_list(p2)) {
			cell *head = PROLOG_LIST_HEAD(p2);

			if (is_compound(head)) {
				if (!strcmp(C_STR(p, head), "/")
					|| !strcmp(C_STR(p, head), "//")) {
					cell *f = head+1, *a = f+1;
					if (!is_interned(f)) return true;
					if (!is_integer(a)) return true;
					cell tmp = *f;
					unsigned arity;

					if (!directive_arity(p, a, !strcmp(C_STR(p, head), "//"), &arity))
						return true;

					set_arity(&tmp, arity);
					predicate *pr = find_predicate(p->m, &tmp);

					// Exporting an ISO builtin is let be, as SWI does: there is nothing to make, and callers
					// reach the builtin anyway. Making it failed, which destroyed the module and then read the
					// destroyed module for the message, so use_module/1 of such a file crashed.

					if (!pr && is_iso_builtin_pi(p, &tmp)) {
						p2 = PROLOG_LIST_TAIL(p2);
						continue;
					}

					if (!pr) pr = need_predicate(p->m, &tmp);

					if (!pr) {
						if (!p->do_read_term)
							fprintf(stderr, "Error: predicate creation failed, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

						p->error = true;		// the module is kept: destroyed, it was read by the error's own way out
						return true;
					}

					pr->is_public = true;
				} else if (!strcmp(C_STR(p, head), "op") && (get_arity(head) == 3)) {
					// Kept in the declaring module, marked so that importers see it.
					do_op(p, head, false, true);
				} else {
					if (!p->do_read_term)
						fprintf(stderr, "Error: predicate export failed, '%s' in %s:%d\n", C_STR(p, head), get_loaded(p->m, load_filename(p->m)), p->line_num);

					p->error = true;
					return true;
				}
			}

			p2 = PROLOG_LIST_TAIL(p2);
		}

		if (reload && (save_m != tmp_m))
			module_import_new_exports(save_m, save_m->id, tmp_m);

		return true;
	}

	if ((!strcmp(dirname, "use_module") || !strcmp(dirname, "autoload") || !strcmp(dirname, "reexport")) && (get_arity(c) >= 1)) {
		if (!is_callable(p1))
			return true;

		get_arity(c) == 1 ? do_use_module_1(p->m, p->mid, c) : do_use_module_2(p->m, p->mid, c);
		return true;
	}

#if USE_FFI
	if (!strcmp(dirname, "foreign_struct") && (get_arity(c) == 2)) {
		if (!is_iso_atom(p1)) {
			p->error = true;
			return true;
		}

		do_foreign_struct(p->m, c);
		return true;
	}

	if (!strcmp(dirname, "use_foreign_module") && (get_arity(c) == 2)) {
		if (!is_atom(p1)) {
			p->error = true;
			return true;
		}

		if (!do_use_foreign_module(p->m, c, true)) {
			p->error = true;
			return true;
		}

		return true;
	}
#endif

	if (!strcmp(dirname, "meta_predicate") && (get_arity(c) == 1)) {
		if (!is_compound(p1))
			return true;
	}

	if (!strcmp(dirname, "set_prolog_flag") && (get_arity(c) == 2)) {
		cell *p2 = c + 2;

		// The five flags below affect parsing itself (eg. double_quotes
		// changes how the REST of this file reads), so they need to
		// take effect right here rather than waiting for the directive
		// to run as a goal. Their values are always atoms. Anything
		// else - an unrecognized flag name, or a non-atom value like
		// the tabling restraint flags' integers - has no parse-time
		// meaning and falls through to the generic goal path below.

		if (is_interned(p2) && !strcmp(C_STR(p, p1), "double_quotes")) {
			if (!strcmp(C_STR(p, p2), "atom")) {
				p->m->flags.double_quote_chars = p->m->flags.double_quote_codes = false;
				p->m->flags.double_quote_atom = true;
			} else if (!strcmp(C_STR(p, p2), "codes")) {
				p->m->flags.double_quote_chars = p->m->flags.double_quote_atom = false;
				p->m->flags.double_quote_codes = true;
			} else if (!strcmp(C_STR(p, p2), "chars")) {
				p->m->flags.double_quote_atom = p->m->flags.double_quote_codes = false;
				p->m->flags.double_quote_chars = true;
			} else {
				if (!p->do_read_term)
					fprintf(stderr, "Error: unknown value, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

				p->error = true;
				return true;
			}
		} else if (is_interned(p2) && !strcmp(C_STR(p, p1), "character_escapes")) {
			if (!strcmp(C_STR(p, p2), "true") || !strcmp(C_STR(p, p2), "on"))
				p->m->flags.character_escapes = true;
			else if (!strcmp(C_STR(p, p2), "false") || !strcmp(C_STR(p, p2), "off"))
				p->m->flags.character_escapes = false;
		} else if (is_interned(p2) && !strcmp(C_STR(p, p1), "occurs_check")) {
			if (!strcmp(C_STR(p, p2), "true") || !strcmp(C_STR(p, p2), "on"))
				p->m->flags.occurs_check = true;
			else if (!strcmp(C_STR(p, p2), "false") || !strcmp(C_STR(p, p2), "off"))
				p->m->flags.occurs_check = false;
		} else if (is_interned(p2) && !strcmp(C_STR(p, p1), "strict_iso")) {
			if (!strcmp(C_STR(p, p2), "true") || !strcmp(C_STR(p, p2), "on"))
				p->m->flags.strict_iso = true;
			else if (!strcmp(C_STR(p, p2), "false") || !strcmp(C_STR(p, p2), "off"))
				p->m->flags.strict_iso = false;
		} else if (is_interned(p2) && !strcmp(C_STR(p, p1), "empty_args")) {
			if (!strcmp(C_STR(p, p2), "true") || !strcmp(C_STR(p, p2), "on"))
				p->m->flags.empty_args = true;
			else if (!strcmp(C_STR(p, p2), "false") || !strcmp(C_STR(p, p2), "off"))
				p->m->flags.empty_args = false;
		} else {
			// Anything else - tabling, global_bb, the tabling restraint
			// flags (integer-valued, so is_interned(p2) alone routes
			// them here) - has no parse-time meaning. Run the directive
			// as an ordinary goal instead of discarding it: without
			// this a directive-form set_prolog_flag/2 for any flag not
			// in the list above was a silent no-op, never forwarded to
			// the runtime set_prolog_flag/2 that actually implements it.

			bool raised = false;

			if (!goal_run_reporting(p, c, &raised)
				&& !p->internal && !p->do_read_term && !p->pl->quiet) {
				fflush(stdout);
				fprintf(stderr, "Warning: directive %s: %s/%u, %s:%d\n",
					raised ? "raised an exception" : "failed",
					dirname, (unsigned)get_arity(c),
					get_loaded(p->m, load_filename(p->m)), p->line_num);
			}
		}

		p->flags = p->m->flags;
		return true;
	}

	if (!strcmp(dirname, "op") && (get_arity(c) == 3)) {
		do_op(p, c, false, false);
		return true;
	}

	// A second argument that is not a list is left to warn, as it did

	if (!strcmp(dirname, "dynamic")
		&& (((get_arity(c) == 2) && is_iso_list_or_nil(p1 + p1->num_cells)) || has_as(p, p1)))
		return dynamic_with_options(p, c);

	if (is_iso_list(p1)) {
		PROLOG_LIST_HANDLER(p1);

		while (is_list(p1)) {
			cell *h = PROLOG_LIST_HEAD(p1);

			if (is_interned(h) && (!strcmp(C_STR(p, h), "/") || !strcmp(C_STR(p, h), "//")) && (get_arity(h) == 2)) {
				cell *c_name = h + 1;

				if (is_var(c_name)) {
					if (((!p->do_read_term)) && !p->pl->quiet)
						fprintf(stderr, "Error: uninstantiated: %s/%d\n", dirname, get_arity(c));

					p->error = true;
					return true;
				}

				if (!is_atom(c_name)) {
					fprintf(stderr, "Error: predicate-indicator %s, %s:%d\n", p->m->name, get_loaded(p->m, load_filename(p->m)), p->line_num);
					p->error = true;
					return true;
				}

				cell *c_arity = h + 2;

				if (!is_integer(c_arity)) {
					fprintf(stderr, "Error: predicate-indicator %s, %s:%d\n", p->m->name, get_loaded(p->m, load_filename(p->m)), p->line_num);
					p->error = true;
					return true;
				}

				unsigned arity;

				if (!directive_arity(p, c_arity, !strcmp(C_STR(p, h), "//"), &arity))
					return true;

				cell tmp = *c_name;
				set_arity(&tmp, arity);

				if ((!strcmp(dirname, "dynamic") || !strcmp(dirname, "discontiguous") || !strcmp(dirname, "multifile"))
					&& declares_iso_builtin(p, c_name, arity)) {
					p1 = PROLOG_LIST_TAIL(p1);
					continue;
				}

				if (!strcmp(dirname, "dynamic")) {
					predicate * pr = find_predicate(p->m, &tmp);

					// A tabled one's clause is its wrapper; its own are its worker's

					if (pr && !pr->is_dynamic && pr->head && !pr->is_tabled) {
						if (!p->do_read_term)
							fprintf(stderr, "Error: no permission to modify static predicate %s:%s/%u, %s:%d\n", p->m->name, C_STR(p->m, c_name), arity, get_loaded(p->m, load_filename(p->m)), p->line_num);

						p->error = true;
						return true;
					}

					pr = set_dynamic_in_db(p->m, C_STR(p, c_name), arity);
					if (pr && p->dyn_incremental) set_incremental_in_db(pr);
					p->error = p->m->error;
				} else if (!strcmp(dirname, "encoding")) {
				} else if (!strcmp(dirname, "public")) {
				} else if (!strcmp(dirname, "export")) {
				} else if (!strcmp(dirname, "discontiguous")) {
					set_discontiguous_in_db(p->m, C_STR(p, c_name), arity);
					p->error = p->m->error;
				} else if (!strcmp(dirname, "multifile")) {
					const char *src = C_STR(p, c_name);

					if (strcmp(src, ":")) {
						set_multifile_in_db(p->m, src, arity);
						p->error = p->m->error;
					} else {
						// multifile(:(mod,/(name,arity)))
						cell *c_mod = c_name + 1;				// FIXME: verify
						cell *c_slash = c_name + 2;				// FIXME: verify
						cell *c_functor = c_slash + 1;			// FIXME: verify
						cell *c_arity = c_slash + 2;			// FIXME: verify
						const char *mod = C_STR(p, c_mod);
						const char *name = C_STR(p, c_functor);

						if (!directive_arity(p, c_arity, !strcmp(C_STR(p, c_slash), "//"), &arity))
							return true;

						if (!is_multifile_in_db(p->pl, mod, name, arity)) {
							if (!p->do_read_term)
								fprintf(stderr, "Error: not multifile %s:%s/%u\n", mod, name, arity);

							p->error = true;
							return true;
						}
					}
				} else {
					report_unknown_directive(p, "Error", dirname, get_arity(c));
					p->error = true;
					return true;
				}
			}

			p1 = PROLOG_LIST_TAIL(p1);
		}
	}

#if 0
	if (is_nil(p1))
		return true;
#endif

	if (is_var(p1)) {
		if (((!p->do_read_term)) && !p->pl->quiet)
			fprintf(stderr, "Error: uninstantiated: %s/%d\n", dirname, get_arity(c));

		p->error = true;
		return true;
	}

	// Bound the walk by the extent of this directive. Without it the
	// loop runs on into whatever cells happen to follow, which is how
	// a conjunct came to be read as a predicate indicator of the
	// conjunct before it...

	const cell *c_end = c + c->num_cells;

	while ((p1 < c_end) && is_interned(p1) && !is_nil(p1) && (p1->val_off != g_dot_s)) {
		module *m = p->m;
		cell *c_id = p1;

		if (!strcmp(C_STR(p, p1), ":") && (get_arity(p1) == 2)) {
			cell *c_mod = p1 + 1;

			if (!is_atom(c_mod))
				return true;

			m = module_need_of(p->pl, c_mod);

			if (!m) {
				p->error = true;
				return true;
			}

			c_id = p1 + 2;
		}

		if ((!strcmp(C_STR(p, c_id), "/") || !strcmp(C_STR(p, c_id), "//"))
			&& (get_arity(p1) == 2)) {
			cell *c_name = c_id + 1;

			if (is_var(c_name)) {
				if (((!p->do_read_term)) && !p->pl->quiet)
					fprintf(stderr, "Error: uninstantiated: %s/%d\n", dirname, get_arity(c));

				p->error = true;
				return true;
			}

			if (!is_atom(c_name)) {
				fprintf(stderr, "Error: predicate-indicator %s, %s:%d\n", p->m->name, get_loaded(p->m, load_filename(p->m)), p->line_num);
				p->error = true;
				return true;
			}

			cell *c_arity = c_id + 2;

			if (!is_integer(c_arity)) {
				fprintf(stderr, "Error: predicate-indicator %s, %s:%d\n", p->m->name, get_loaded(p->m, load_filename(p->m)), p->line_num);
				p->error = true;
				return true;
			}

			unsigned arity;

			if (!directive_arity(p, c_arity, !strcmp(C_STR(p, c_id), "//"), &arity))
				return true;

			cell tmp = *c_name;
			set_arity(&tmp, arity);

			if ((!strcmp(dirname, "dynamic") || !strcmp(dirname, "discontiguous") || !strcmp(dirname, "multifile"))
				&& declares_iso_builtin(p, c_name, arity)) {
				p1 += p1->num_cells;
				continue;
			}

			if (!strcmp(dirname, "multifile")) {
				set_multifile_in_db(m, C_STR(p, c_name), arity);
				p->error = m->error;
			} else if (!strcmp(dirname, "discontiguous")) {
				set_discontiguous_in_db(m, C_STR(p, c_name), arity);
				p->error = m->error;
			} else if (!strcmp(dirname, "public"))
				;
			else if (!strcmp(dirname, "export"))
				;
			else if (!strcmp(dirname, "dynamic")) {
				predicate * pr = find_predicate(p->m, &tmp);

				if (pr && !pr->is_dynamic && pr->head && !pr->is_tabled) {
					if (!p->do_read_term)
						fprintf(stderr, "Error: no permission to modify static predicate %s:%s/%u, %s:%d\n", m->name, C_STR(p->m, c_name), arity, get_loaded(p->m, load_filename(p->m)), p->line_num);

					p->error = true;
					return true;
				}

				pr = set_dynamic_in_db(m, C_STR(p, c_name), arity);
				if (pr && p->dyn_incremental) set_incremental_in_db(pr);
				p->error = m->error;
			} else {
				report_unknown_directive(p, "Error", dirname, get_arity(c));
				p->error = true;
				return true;
			}

			p1 += p1->num_cells;
		} else if (!strcmp(dirname, "create_prolog_flag")) {
			p1 += 1;
		} else if (!strcmp(dirname, "encoding")) {
			p1 += 1;
		} else if (!strcmp(dirname, "meta_predicate")) {
			if (is_named(p1, g_conjunction_s))
				p1 += 1;

			for (cell *a = p1 + 1, *end = p1 + p1->num_cells; a < end; a += a->num_cells) {
				const char *type;

				if (meta_spec_error(m, a, &type)) {
					if (!p->do_read_term)
						fprintf(stderr, "Error: meta_predicate argument specifier, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

					p->error = true;
					return true;
				}
			}

			set_meta_predicate_in_db(m, p1);
			p->error = m->error;
			p1 += p1->num_cells;
		} else if (!strcmp(C_STR(p, p1), ",") && (get_arity(p1) == 2))
			p1 += 1;
		else {
			report_unknown_directive(p, "Warning", dirname, get_arity(c));
			return true;
		}
	}

	if (!strcmp(dirname, "meta_predicate") && (get_arity(c) == 1))
		return true;

	if (!strcmp(dirname, "dynamic") && (get_arity(c) == 1))
		return true;

	if (!strcmp(dirname, "discontiguous") && (get_arity(c) == 1))
		return true;

	if (!strcmp(dirname, "multifile") && (get_arity(c) == 1))
		return true;

	report_unknown_directive(p, "Warning", dirname, get_arity(c));
	return true;
}

// The mark a cut gives a clause: a body that starts with one. Set as it enters the database, by assert_begin(),
// whether consulted or asserted.

void mark_clause_cuts(clause *cl)
{
	cell *c = get_body(cl->cells);

	if (!c)
		return;

	if (is_interned(c) && !get_arity(c) && (c->val_off == g_cut_s)) {
		cl->is_first_cut = true;
		return;
	}

	if (is_interned(c) && (get_arity(c) == 2) && (c->val_off == g_conjunction_s)) {
		c += 1;

		if (is_interned(c) && !get_arity(c) && (c->val_off == g_cut_s)) {
			cl->is_first_cut = true;
			return;
		}
	}
}

// Room for entry i, and for `need` bytes of name pool. Both double from
// small and stop at the limits the errors below already enforce, so a clause
// with four variables carries four entries rather than a thousand.

static bool vartab_entry_room(parser *p, unsigned i)
{
	if (i < p->vartab.alloc)
		return true;

	if (i >= MAX_VARS)
		return false;

	unsigned wanted = p->vartab.alloc ? p->vartab.alloc : 16;

	while (wanted <= i)
		wanted *= 2;

	if (wanted > MAX_VARS)
		wanted = MAX_VARS;

	var_entry *v = TPL_realloc(p->vartab.v, wanted * sizeof(var_entry));

	if (!v)
		return false;

	memset(v + p->vartab.alloc, 0,
		(wanted - p->vartab.alloc) * sizeof(var_entry));
	p->vartab.v = v;
	p->vartab.alloc = wanted;
	return true;
}

// The pool is scanned until a NUL, so anything new has to arrive zeroed.

static bool vartab_pool_room(parser *p, size_t need)
{
	if (need <= p->vartab.pool_size)
		return true;

	if (need > MAX_VAR_POOL_SIZE)
		return false;

	size_t wanted = p->vartab.pool_size ? p->vartab.pool_size : 256;

	while (wanted < need)
		wanted *= 2;

	if (wanted > MAX_VAR_POOL_SIZE)
		wanted = MAX_VAR_POOL_SIZE;

	char *pool = TPL_realloc(p->vartab.pool, wanted);

	if (!pool)
		return false;

	memset(pool + p->vartab.pool_size, 0, wanted - p->vartab.pool_size);
	p->vartab.pool = pool;
	p->vartab.pool_size = wanted;
	return true;
}

// Records a name offset for a variable, growing to fit. Silently does
// nothing past MAX_VARS: the caller that matters has already raised
// "too many vars", and the rest only ever clear an entry.

static void vartab_set_off(parser *p, unsigned i, pl_idx off)
{
	if (vartab_entry_room(p, i))
		p->vartab.v[i].off = off;
}

// Reset empties the table without giving the memory back: a consult runs
// thousands of clauses through one parser, and freeing per clause would
// trade a fixed cost for a churning one.

static void vartab_reset(parser *p)
{
	if (p->vartab.pool)
		memset(p->vartab.pool, 0, p->vartab.pool_size);

	if (p->vartab.v)
		memset(p->vartab.v, 0, p->vartab.alloc * sizeof(var_entry));

	p->vartab.num_vars = 0;
}

static void vartab_free(parser *p)
{
	TPL_free(p->vartab.pool);
	TPL_free(p->vartab.v);
	memset(&p->vartab, 0, sizeof(p->vartab));
}

// Goal expansion hands the table to a sub-parser and takes it back, which
// was a struct assignment when the table was inline. It has to be a real
// copy: the two parsers go on to be destroyed independently, and one error
// path destroys the sub-parser without ever copying back.

static bool vartab_copy(parser *dst, const parser *src)
{
	vartab_free(dst);

	if (src->vartab.pool_size) {
		dst->vartab.pool = TPL_malloc(src->vartab.pool_size);

		if (!dst->vartab.pool)
			return false;

		memcpy(dst->vartab.pool, src->vartab.pool, src->vartab.pool_size);
		dst->vartab.pool_size = src->vartab.pool_size;
	}

	if (src->vartab.alloc) {
		dst->vartab.v = TPL_malloc(src->vartab.alloc * sizeof(var_entry));

		if (!dst->vartab.v)
			return false;

		memcpy(dst->vartab.v, src->vartab.v,
			src->vartab.alloc * sizeof(var_entry));
		dst->vartab.alloc = src->vartab.alloc;
	}

	dst->vartab.num_vars = src->vartab.num_vars;
	return true;
}

static pl_idx get_varno(parser *p, const char *src, bool in_body, unsigned depth)
{
	int anon = !strcmp(src, "_");
	size_t offset = 0;
	unsigned i = 0, nesting_offset = p->is_consulting ? 0 : 1;

	// The walk is bounded by both the pool AND MAX_VARS. The pool holds
	// MAX_VAR_POOL_SIZE bytes, so with short names it can describe far
	// more variables than the parallel arrays have room for - 16000
	// bytes of "_G1\0" is about 4000 against MAX_VARS of 1024 - and
	// every one of in_head[i], in_body[i], depth[i], off[i], vars[i]
	// was being written at that unbounded i.

	while ((offset < p->vartab.pool_size) && (i < MAX_VARS)
		&& p->vartab.pool[offset]) {
		if (!strcmp(p->vartab.pool+offset, src) && !anon) {
			if (in_body)
				p->vartab.v[i].in_body++;
			else
				p->vartab.v[i].in_head++;

			if (depth > p->vartab.v[i].depth)
				p->vartab.v[i].depth = depth - nesting_offset;

			return i;
		}

		offset += strlen(p->vartab.pool+offset) + 1;
		i++;
	}

	if (i >= MAX_VARS) {
		fprintf(stderr, "Error: too many vars, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);
		p->error = true;
		return 0;
	}

	size_t len = strlen(src);

	if ((offset+len+1) >= MAX_VAR_POOL_SIZE) {
		fprintf(stderr, "Error: var pool exhausted, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);
		p->error = true;
		return 0;
	}

	// One past the name's own NUL, so the scan still finds a terminator.
	if (!vartab_pool_room(p, offset+len+2) || !vartab_entry_room(p, i)) {
		fprintf(stderr, "Error: out of memory, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);
		p->error = true;
		return 0;
	}

	memcpy(p->vartab.pool+offset, src, len+1);

	if (in_body)
		p->vartab.v[i].in_body++;
	else
		p->vartab.v[i].in_head++;

	if (depth > p->vartab.v[i].depth)
		p->vartab.v[i].depth = depth - nesting_offset;

	p->vartab.num_vars++;
	return i;
}

static unsigned get_in_head(parser *p, const char *name)
{
	bool anon = !strcmp(name, "_");
	size_t offset = 0;
	unsigned i = 0;

	while ((offset < p->vartab.pool_size) && (i < MAX_VARS)
		&& p->vartab.pool[offset]) {
		if (!strcmp(p->vartab.pool+offset, name) && !anon) {
			return p->vartab.v[i].in_head;
		}

		offset += strlen(p->vartab.pool+offset) + 1;
		i++;
	}

	return 0;
}

static unsigned get_in_body(parser *p, const char *name)
{
	bool anon = !strcmp(name, "_");
	size_t offset = 0;
	unsigned i = 0;

	while ((offset < p->vartab.pool_size) && (i < MAX_VARS)
		&& p->vartab.pool[offset]) {
		if (!strcmp(p->vartab.pool+offset, name) && !anon) {
			return p->vartab.v[i].in_body;
		}

		offset += strlen(p->vartab.pool+offset) + 1;
		i++;
	}

	return 0;
}

// A ref's val_off is its context, not a name, so give it a real one: goal_expansion_() prints and reparses the var by name (#1175).
// The atoms are cached per instance, as new_atom() takes the global symtab lock and assert is hot.

static bool rebase_var(parser *p, cell *c, bool in_body)
{
	char tmpbuf[20];
	snprintf(tmpbuf, sizeof(tmpbuf), "___V%u", c->var_num);
	pl_idx *cache = c->var_num < MAX_VARS ? &p->pl->rebase_names[c->var_num] : NULL;
	pl_idx off = cache ? __atomic_load_n(cache, __ATOMIC_ACQUIRE) : 0;

	if (!off && ((off = new_atom(p->pl, tmpbuf)) != ERR_IDX) && cache)
		__atomic_store_n(cache, off, __ATOMIC_RELEASE);

	if (off == ERR_IDX) {
		p->error = true;
		return false;
	}

	c->var_num = get_varno(p, tmpbuf, in_body, c->var_num);
	c->val_off = off;
	return true;
}

void assign_vars(parser *p, unsigned start, bool rebase)
{
	if (!p || p->error)
		return;

	clause *cl = p->cl;
	cl->is_first_cut = false;
	p->start_term = true;

	if (!p->reuse) {
		vartab_reset(p);
		cl->num_vars = 0;
		p->num_vars = 0;
	}

	// Assign body variables first (why?)...

	const cell *body = get_body(cl->cells);
	bool in_body = p->in_body;

	for (unsigned i = 0; i < cl->cidx; i++) {
		cell *c = cl->cells + i;

		if (c == body)
			in_body = true;

		if (!in_body)
			continue;

		if (!is_var(c))
			continue;

		if (rebase) {
			if (!rebase_var(p, c, in_body))
				return;
		} else
			c->var_num = get_varno(p, C_STR(p, c), in_body, c->var_num);

		c->var_num += start;

		if (c->var_num == MAX_VARS) {
			fprintf(stderr, "Error: max vars reached, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);
			p->error = true;
			return;
		}

		vartab_set_off(p, c->var_num, c->val_off);
		if (vartab_entry_room(p, c->var_num))
			p->vartab.v[c->var_num].used++;
	}

	// ... then the head...

	in_body = p->in_body;

	for (unsigned i = 0; i < cl->cidx; i++) {
		cell *c = cl->cells + i;

		if (c == body)
			in_body = true;

		if (in_body)
			break;

		if (!is_var(c))
			continue;

		if (rebase) {
			if (!rebase_var(p, c, in_body))
				return;
		} else
			c->var_num = get_varno(p, C_STR(p, c), in_body, c->var_num);

		c->var_num += start;

		if (c->var_num == MAX_VARS) {
			fprintf(stderr, "Error: max vars reached, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);
			p->error = true;
			return;
		}

		vartab_set_off(p, c->var_num, c->val_off);
		if (vartab_entry_room(p, c->var_num))
			p->vartab.v[c->var_num].used++;
	}

	cl->num_vars = p->vartab.num_vars;
	p->num_vars = p->vartab.num_vars;

	// Now set flags...

	for (unsigned i = 0; i < cl->cidx; i++) {
		cell *c = cl->cells + i;

		if (!is_var(c))
			continue;

		// A ref is a runtime variable: val_off is NOT an offset into
		// the global atom table, so C_STR() on it reads wherever that
		// happens to land. ASan on a Logtalk load: 16 bytes past a
		// 144000-byte atom table, faulting in get_in_head()'s first
		// strcmp. The flag is the only thing distinguishing a ref from
		// a named var, and it was being cleared one line before the
		// name was used.
		//
		// A ref carries no source name, so there is nothing to count
		// occurrences of. Classify it global - the conservative answer,
		// costing an optimisation rather than risking a wrong one.

		bool was_ref = is_ref(c);
		c->flags &= ~FLAG_VAR_REF;

		if (was_ref) {
			// It may carry an anonymous mark from functor/3 and the like, which only holds while it occurs once.

			if (!rebase || (c->var_num >= p->vartab.alloc) || (p->vartab.v[c->var_num].used != 1))
				c->flags &= ~(FLAG_VAR_ANON | FLAG_VAR_VOID);

			c->flags |= FLAG_VAR_GLOBAL;
			continue;
		}

		if (is_named(c, g_anon_s))
			c->flags |= FLAG_VAR_ANON;

		unsigned var_in_head = get_in_head(p, C_STR(p, c));
		unsigned var_in_body = get_in_body(p, C_STR(p, c));
		unsigned occurrances = var_in_head + var_in_body;
		bool var_is_global = is_global(c);

		if (var_in_head && (p->vartab.v[c->var_num].depth > 1)) {
			var_is_global = true;
		} else if (var_in_body && (p->vartab.v[c->var_num].depth > 1)) {
			var_is_global = true;
		}

		if (!occurrances)		// Anonymous vars weren't
			occurrances = 1;	// counted it seems

		if (var_is_global) {
			c->flags |= FLAG_VAR_GLOBAL;
		} else {
			if (occurrances == 1)
				c->flags |= FLAG_VAR_VOID;
			else if (!var_in_body)
				c->flags |= FLAG_VAR_TEMPORARY;
		}
	}

	for (unsigned i = 0; i < cl->num_vars; i++) {
		if (p->is_consulting && !p->do_read_term && ((i < p->vartab.alloc) && (p->vartab.v[i].used == 1))
			// && (p->vartab.name[i][strlen(p->vartab.name[i])-1] != '_')
			&& (GET_POOL(p, vartab_off(p, i))[0] != '_')) {
			if (!p->pl->quiet
				&& !(is_named(cl->cells, g_neck_s) && get_arity(cl->cells) == 1)
				&& !(is_named(cl->cells, g_quad_s) && ((get_arity(cl->cells) == 1) || (get_arity(cl->cells) == 2)))
				&& !(p->load && p->load->in_quad))
				fprintf(stderr, "Warning: singleton: %s, near %s:%d\n", GET_POOL(p, vartab_off(p, i)), get_loaded(p->m, load_filename(p->m)), p->line_num);
		}
	}

	cell *c = make_a_cell(p);

	if (!c)
		return;

	c->tag = TAG_END;
	c->num_cells = 1;
}

// We have 'lhs || rhs', so:
// Build lhs (a string) into a new list
// append rhs as the new list tail
// replace 'lhs || rhs' with new list

static void replace_double_bar(parser *p, pl_idx i, pl_idx last_idx)
{
	cell *c = p->cl->cells + i;
	cell *lhs = p->cl->cells + last_idx;
	cell *rhs = c + 1;

	// Build lhs into a list and append rhs + nil

	if (is_nil(lhs)) {
		memmove(lhs, rhs, (p->cl->cidx-(rhs-p->cl->cells))*sizeof(cell));
		p->cl->cidx -= 2;  // lhs + ||
	} else {
		query *q = query_create(p->m);

		if (!q) {
			parser_oom(p, "parsing term");
			return;
		}

		cell *l = string_to_chars_list(q, lhs);
		unsigned spine_cells = l ? l->num_cells - 1 : 0;		// all but the closing []
		unsigned new_cells = spine_cells + rhs->num_cells;
		cell *tmp = l ? TPL_calloc(new_cells, sizeof(cell)) : NULL;

		if (!tmp) {
			query_destroy(q);
			parser_oom(p, "parsing term");
			return;
		}

		copy_cells(tmp, l, spine_cells);
		copy_cells(tmp + spine_cells, rhs, rhs->num_cells);		// moved, not shared: the memmove below overwrites rhs

		// Each cons cell now runs to the end of rhs, not of a stray [] after it (a list tail checks that)
		for (cell *s = tmp; (s < tmp + spine_cells) && is_iso_list(s); s += 1 + (s+1)->num_cells)
			s->num_cells = new_cells - (s - tmp);

		// Make room then copy. Until then the clause still owns lhs and rhs, so a failure frees only tmp and q.

		unsigned tot_cells = lhs->num_cells+c->num_cells+rhs->num_cells;
		unsigned extra_cells = new_cells - tot_cells;

		if (!make_room(p, extra_cells)) {
			TPL_free(tmp);
			query_destroy(q);
			return;
		}

		c = p->cl->cells + i;
		lhs = p->cl->cells + last_idx;
		rhs = c + 1;

		unshare_cells(lhs, lhs->num_cells);
		cell *end = rhs + rhs->num_cells;
		memmove(end+extra_cells, end, (p->cl->cidx - (end - p->cl->cells))*sizeof(cell));
		memmove(lhs, tmp, new_cells*sizeof(cell));

		p->cl->cidx += extra_cells;
		TPL_free(tmp);
		query_destroy(q);
	}
}

// Reduce the items from start_idx to the end of the clause, in token order, to one parse tree in prefix order:
// 'arg1 op arg2' becomes 'op arg1 arg2'. One pass with an operator stack, so linear.

typedef struct reduce_item_ {
	pl_idx idx, cells;					// where the item starts in the region, and the cells its subtree takes
	unsigned kid[2];					// children in output order
	uint16_t pri;						// its term's priority: its operator's, or 0 for an operand
	uint8_t nkids;
	bool leaf;
} reduce_item;

static bool reduce_error(parser *p, char *desc, const char *what)
{
	if (!p->do_read_term)
		fprintf(stderr, "Error: syntax error, %s, %s:%d\n", what, get_loaded(p->m, load_filename(p->m)), p->line_num);

	p->error_desc = desc;
	p->error = true;
	return false;
}

// Whether operator t, left of operator o, takes the operand between them: the lower priority, or the left one
// of equal priorities unless it is xfy or fy

inline static bool binds_first(const cell *t, const cell *o)
{
	return (t->priority < o->priority) || ((t->priority == o->priority) && !is_xfy(t) && !is_fy(t));
}

// The highest priority an argument of c may have: c's own for a y argument, one less for an x argument

#define max_arg(c, is_y) ((c)->priority - !(is_y))

// Reduce operator item t over the operands on the stack

static bool reduce_op(parser *p, reduce_item *items, unsigned *opnd, unsigned *nopnd, unsigned t)
{
	const cell *cells = p->cl->cells, *c = cells + items[t].idx;
	reduce_item *it = items + t;

	if (is_prefix(c)) {
		unsigned x = opnd[*nopnd-1];
		const cell *rhs = cells + items[x].idx;

		if (items[x].leaf) {
			if (is_fx(c) && is_fx(rhs) && !get_arity(rhs) && (rhs->priority == c->priority))
				return reduce_error(p, "operator_clash", "operator clash");

			if ((is_infix(rhs) || is_prefix(rhs)) && !get_arity(rhs) && (rhs->priority > c->priority))
				return reduce_error(p, "operator_clash", "operator clash");
		}

		if (items[x].pri > max_arg(c, is_fy(c)))
			return reduce_error(p, "operator_clash", "operator clash");

		it->kid[0] = x;
		it->pri = c->priority;
		it->nkids = 1;
		it->cells = 1 + items[x].cells;
		opnd[*nopnd-1] = t;
		return true;
	}

	unsigned x = opnd[*nopnd-2], y = opnd[*nopnd-1];
	const cell *lhs = cells + items[x].idx, *rhs = cells + items[y].idx;

	if ((items[x].pri > max_arg(c, is_yfx(c))) || (items[y].pri > max_arg(c, is_xfy(c))))
		return reduce_error(p, "operator_clash", "operator clash");

	if (items[y].leaf && is_prefix(rhs) && !get_arity(rhs) && (rhs->priority > c->priority))
		return reduce_error(p, "operator_clash", "operator clash");

	if ((items[y].leaf && is_infix(rhs) && !get_arity(rhs)) || (items[x].leaf && is_infix(lhs) && !get_arity(lhs)))
		return reduce_error(p, "operator_clash", "operator clash");

	it->kid[0] = x;
	it->kid[1] = y;
	it->pri = c->priority;
	it->nkids = 2;
	it->cells = 1 + items[x].cells + items[y].cells;
	*nopnd -= 1;
	opnd[*nopnd-1] = t;
	return true;
}

// Grow the heap buffers to items and cells, for a region too big for reduce()'s stack ones

static bool reduce_buffers(parser *p, unsigned items, pl_idx cells)
{
	if (items > p->reduce_max) {
		reduce_item *tmp = TPL_realloc(p->reduce_items, sizeof(reduce_item) * items);

		if (!tmp)
			return parser_oom(p, "parsing term");

		p->reduce_items = tmp;
		unsigned *stack = TPL_realloc(p->reduce_stack, sizeof(unsigned) * 2 * items);

		if (!stack)
			return parser_oom(p, "parsing term");

		p->reduce_stack = stack;
		p->reduce_max = items;
	}

	if (cells > p->reduce_cells_max) {
		cell *tmp = TPL_realloc(p->reduce_cells, sizeof(cell) * cells);

		if (!tmp)
			return parser_oom(p, "parsing term");

		p->reduce_cells = tmp;
		p->reduce_cells_max = cells;
	}

	return true;
}

#define REDUCE_SMALL_ITEMS 33			// regions up to this many items and cells use buffers on the C stack
#define REDUCE_SMALL_CELLS 128
#define REDUCE_INLINE_COPY 16			// cells copied by a loop rather than a memcpy() call

// The region has nops unreduced operators, none of them '||'. Kept out of analyze(), so that regions with no
// operators don't pay for its stack buffers.

__attribute__((noinline)) static bool reduce(parser *p, pl_idx start_idx, unsigned nops)
{
	unsigned cap = 2 * nops + 1;		// a chain of nops operators has at most nops+1 operands
	pl_idx total = p->cl->cidx - start_idx;

	// A small region, as most are, works on the C stack

	reduce_item small_items[REDUCE_SMALL_ITEMS];
	unsigned small_stack[2 * REDUCE_SMALL_ITEMS];
	cell small_cells[REDUCE_SMALL_CELLS];
	reduce_item *items = small_items;
	unsigned *opnd = small_stack;
	cell *out = small_cells;

	if (cap > REDUCE_SMALL_ITEMS) {
		if (!reduce_buffers(p, cap, 0))
			return false;

		items = p->reduce_items;
		opnd = p->reduce_stack;
	}

	if (total > REDUCE_SMALL_CELLS) {
		if (!reduce_buffers(p, 0, total))
			return false;

		out = p->reduce_cells;
	}

	const cell *cells = p->cl->cells;
	pl_idx end = p->cl->cidx;
	unsigned *oper = opnd + cap;
	unsigned m = 0, nopnd = 0, noper = 0;
	bool want_operand = true;

	for (pl_idx i = start_idx; i < end;) {
		const cell *c = cells + i;

		if (m == cap)
			return reduce_error(p, "operator_expected", "operator expected");

		reduce_item *it = items + m;
		it->idx = i;
		it->nkids = 0;

		if ((c->num_cells > 1) || !is_interned(c) || !c->priority) {
			if (!want_operand)
				return reduce_error(p, "operator_expected", "operator expected");

			it->cells = c->num_cells;
			it->pri = 0;
			it->leaf = true;
			opnd[nopnd++] = m++;
			want_operand = false;
			i += c->num_cells;
			continue;
		}

		it->cells = 1;
		it->leaf = false;

		if (is_prefix(c)) {
			if (!want_operand)
				return reduce_error(p, "operator_expected", "operator expected");

			oper[noper++] = m++;
			i++;
			continue;
		}

		if (!is_infix(c) && !is_postfix(c))
			return reduce_error(p, "operator_expected", "operator expected");

		if (want_operand)
			return reduce_error(p, "operand_missing", "missing operand");

		while (noper && binds_first(cells + items[oper[noper-1]].idx, c)) {
			if (!reduce_op(p, items, opnd, &nopnd, oper[--noper]))
				return false;
		}

		if (is_infix(c)) {
			oper[noper++] = m++;
			want_operand = true;
			i++;
			continue;
		}

		// A postfix operator reduces at once

		if (items[opnd[nopnd-1]].pri > max_arg(c, is_yf(c)))
			return reduce_error(p, "operator_clash", "operator clash");

		it->kid[0] = opnd[nopnd-1];
		it->nkids = 1;
		it->cells = 1 + items[it->kid[0]].cells;
		it->pri = c->priority;
		opnd[nopnd-1] = m++;
		i++;
	}

	if (want_operand)
		return reduce_error(p, "operand_missing", "missing operand");

	while (noper) {
		if (!reduce_op(p, items, opnd, &nopnd, oper[--noper]))
			return false;
	}

	// Write the tree out in prefix order, then over the region. The low bit of a stack entry marks the right side
	// of Var = ..., whose variables are flagged global.

	cell *dst = out;
	unsigned *stack = opnd, sp = 0;
	stack[sp++] = opnd[0] << 1;

	while (sp) {
		unsigned e = stack[--sp], global = e & 1;
		const reduce_item *it = items + (e >> 1);
		const cell *src = cells + it->idx;

		if (it->leaf) {
			if (global) {
				for (pl_idx j = 0; j < it->cells; j++, dst++) {
					*dst = src[j];

					if (is_var(dst))
						dst->flags |= FLAG_VAR_GLOBAL;
				}
			} else if (it->cells <= REDUCE_INLINE_COPY) {
				for (pl_idx j = it->cells; j--;)
					dst[j] = src[j];

				dst += it->cells;
			} else {
				memcpy(dst, src, sizeof(cell) * it->cells);
				dst += it->cells;
			}

			continue;
		}

		*dst = *src;
		set_arity(dst, it->nkids);
		dst->num_cells = it->cells;

		if (it->nkids == 2) {
			const reduce_item *lhs = items + it->kid[0];
			unsigned eq = (is_named(dst, g_eq_s)) && lhs->leaf && is_var(cells + lhs->idx);
			stack[sp++] = (it->kid[1] << 1) | global | eq;
		}

		stack[sp++] = (it->kid[0] << 1) | global;
		dst++;
	}

	dst = p->cl->cells + start_idx;

	if (total <= REDUCE_INLINE_COPY) {
		for (pl_idx j = total; j--;)
			dst[j] = out[j];
	} else
		memcpy(dst, out, sizeof(cell) * total);

	return true;
}

// '||' binds before any operator (issue #1161): each, leftmost first, joins the string before it to the term after it

static bool reduce_double_bars(parser *p, pl_idx start_idx)
{
	for (;;) {
		pl_idx i = start_idx, last_idx = IDX_MAX;

		while (i < p->cl->cidx) {
			const cell *c = p->cl->cells + i;

			if ((c->num_cells == 1) && is_interned(c) && c->priority && (c->val_off == g_double_bar_s))
				break;

			last_idx = i;
			i += c->num_cells;
		}

		if (i >= p->cl->cidx)
			return true;

		if ((last_idx == IDX_MAX) || ((i + 1) >= p->cl->cidx))
			return reduce_error(p, "operand_missing", "missing operand");

		const cell *rhs = p->cl->cells + i + 1;

		if (is_interned(rhs) && (rhs->num_cells == 1) && rhs->priority)
			return reduce_error(p, "operator_clash", "operator clash");

		replace_double_bar(p, i, last_idx);

		if (p->error)
			return false;
	}
}

// Reduce the items from start_idx: an operator on its own is an atom, and '||' goes before the rest

static bool analyze(parser *p, pl_idx start_idx)
{
	unsigned nops = 0;
	bool double_bar = false;

	for (pl_idx i = start_idx; i < p->cl->cidx; i += p->cl->cells[i].num_cells) {
		const cell *c = p->cl->cells + i;

		if ((c->num_cells == 1) && is_interned(c) && c->priority) {
			nops++;
			double_bar |= (c->val_off == g_double_bar_s);
		}
	}

	if (!nops)
		return !p->error;

	// An operator on its own is an atom

	if ((start_idx + 1) == p->cl->cidx) {
		p->cl->cells[start_idx].priority = 0;
		return !p->error;
	}

	if (double_bar && !reduce_double_bars(p, start_idx))
		return false;

	reduce(p, start_idx, nops);
	return !p->error;
}

// An argument, element or bracketed term has to reduce to one term, as a whole clause does

static bool analyze_one(parser *p, pl_idx start_idx)
{
	if (!analyze(p, start_idx))
		return false;

	if ((start_idx < p->cl->cidx) && (p->cl->cells[start_idx].num_cells < (p->cl->cidx - start_idx))) {
		if (!p->do_read_term)
			fprintf(stderr, "Error: syntax error, operator expected, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

		p->error_desc = "operator_expected";
		p->error = true;
		return false;
	}

	return true;
}

// One step of m's term_expansion/2 on p's clause: true if the hook applied and its result replaced the clause, with
// *fixpoint set when that result reads the same as the input, both printed after the call, so any bindings agree.

static bool term_expansion_once(parser *p, module *m, bool *fixpoint)
{
	if (p->error || p->internal || !is_interned(p->cl->cells))
		return false;

	cell *c = p->cl->cells;
	predicate *pr = find_functor(m, "term_expansion", 2);

	if (!pr || !pr->head)
		return false;

	cell *h = get_head(c);

	//if (is_named(h, g_term_expansion_s))
	//	return false;

	// Module-qualified heads: skip expansion for hook installations
	// (M:term_expansion/M:goal_expansion clauses would otherwise feed
	// back into the expander), but let ordinary M:Head clauses through -
	// eg. clauses of tabled predicates need the rename expansion.

	if (is_interned(h) && (get_arity(h) == 2) && (h->val_off == g_colon_s)) {
		cell *qh = h + 1;
		qh = qh + qh->num_cells;

		if (is_interned(qh) && ((qh->val_off == g_term_expansion_s)
			|| !CMP_STRING_TO_CSTR(p, qh, "goal_expansion")))
			return false;
	}

	query *q = query_create(m);
	check_error(q);
	q->trace = false;
	cell *tmp = alloc_heap(q, 1+c->num_cells+2);

	if (!tmp) {
		query_destroy(q);
		return parser_oom(p, "expanding term");
	}

	unsigned num_cells = 0;
	make_instr(tmp+num_cells++, g_term_expansion_s, NULL, 2, c->num_cells+1);
	dup_cells(tmp+num_cells, c, c->num_cells);
	num_cells += c->num_cells;
	make_ref(tmp+num_cells++, p->cl->num_vars, 0);
	make_end(tmp+num_cells);
	execute_loading(p, q, tmp, p->cl->num_vars+1, false);

	// A builtin's error leaves retry at QUERY_OK, so it was taken as an expansion to an unbound term, and the load
	// stopped with an instantiation error

	if ((q->retry != QUERY_OK) || q->did_throw || q->error) {
		if (q->did_throw || q->error)
			p->expansion_raised = true;

		query_destroy(q);
		return false;
	}

	cell *arg1 = tmp + 1;
	cell *arg2 = arg1 + arg1->num_cells;
	c = deref(q, arg2, 0);
	q->max_depth = -1;
	char *src = print_canonical_to_strbuf(q, c, q->latest_ctx, 1);

	if (!src) {
		query_destroy(q);
		p->error = true;
		return false;
	}

	char *in = print_canonical_to_strbuf(q, arg1, 0, 1);
	*fixpoint = in && !strcmp(in, src);
	TPL_free(in);

	//fprintf(stderr, "+++ term_expansion %s/%u ==> ", C_STR(p, h), get_arity(h));

	strcat(src, "\n.");				// not glued on: the expansion may end in a symbol char, as the atom - does
	parser *p2 = parser_create(p->m);

	if (!p2) {
		query_destroy(q);
		TPL_free(src);
		return parser_oom(p, "expanding term");
	}

	p2->srcptr = src;
	p2->expand_dcg = true;		// a --> result gets translated (issue #1142)
	tokenize(p2, false, false);

	if (p2->error) {
		parser_destroy(p2);
		query_destroy(q);
		TPL_free(src);	// FIX: free leaked src
		p->error = true;
		return false;
	}

	process_clause(p2->m, p2->cl);
	TPL_free(src);

	clear_clause(p->cl);
	TPL_free(p->cl);
	p->cl = p2->cl;					// Take the completed clause
	p->num_vars = p2->num_vars;
	p2->cl = NULL;

	parser_destroy(p2);
	//DUMP_TERM("old", get_head(p->cl->cells), 0, 1);
	query_destroy(q);
	return true;
}

// As in Scryer, a result is expanded again until the hook stops applying or returns its input unchanged; one that
// never settles fails the load like goal_expansion/2's limit. Repeating is a loop, so its bound only caps the time;
// a list result's members are expanded by recursion that keeps each level's sub-parser (about 28KB) and C frame, so
// that bound is lower. tests/issues/test1009.pl runs a busy beaver about 110 levels deep through it.

#define MAX_TERM_EXPANSIONS 100000
#define MAX_TERM_EXPANSION_DEPTH 1000

static bool term_expansion_limit(parser *p)
{
	p->error_desc = "term_expansion_limit";
	p->error = true;
	return false;
}

// The module's own hook, then user's on what that made of it, as in SWI.

static bool term_expansion(parser *p)
{
	unsigned n = 0;

	for (module *m = p->m; m; m = m != p->pl->user_m ? p->pl->user_m : NULL) {
		bool fixpoint = false;

		while (!fixpoint && !p->expansion_raised && term_expansion_once(p, m, &fixpoint)) {
			if (++n >= MAX_TERM_EXPANSIONS)
				return term_expansion_limit(p);
		}
	}

	return !p->error;
}

static void fixup_expansion_var_collisions(cell *goal, unsigned num_vars_before, parser *p2)
{
	bool in_goal[MAX_VARS] = {0};

	for (cell *c = goal, *end = goal + goal->num_cells; c < end; c++) {
		if (is_var(c) && (c->var_num < MAX_VARS))
			in_goal[c->var_num] = true;
	}

	pl_idx remap_from[MAX_VARS], remap_to[MAX_VARS];
	unsigned nremaps = 0;

	// A renamed variable is new to the whole clause, so it numbers past every one the clause had: the sub-parser can count fewer.

	if (p2->cl->num_vars < num_vars_before)
		p2->cl->num_vars = num_vars_before;

	for (pl_idx i = 0; i < p2->cl->cidx; i++) {
		cell *c = p2->cl->cells + i;

		if (!is_var(c))
			continue;

		if (c->var_num >= num_vars_before)
			continue;

		if ((c->var_num < MAX_VARS) && in_goal[c->var_num])
			continue;

		unsigned found = nremaps;

		for (unsigned j = 0; j < nremaps; j++) {
			if (remap_from[j] == c->var_num) {
				found = j;
				break;
			}
		}

		if (found == nremaps) {
			if (nremaps >= MAX_VARS)
				continue;

			remap_from[nremaps] = c->var_num;
			remap_to[nremaps] = (pl_idx)p2->cl->num_vars++;
			nremaps++;
		}

		c->var_num = remap_to[found];

		if (c->var_num < MAX_VARS)
			vartab_set_off(p2, c->var_num, 0);
	}
}


static cell *goal_expansion_(parser *p, cell *goal);

// goal_expansion() and term_to_body_conversion() call each other: an
// expansion's output is re-walked as a body, and any goal in it is
// expanded again. A goal that reintroduces itself therefore recurses
// through BOTH functions, so the guard has to be nesting depth held
// outside the parser - each expansion runs in a NEW parser, so a counter
// on the parser resets every round too. It is per thread: expansion
// nests only on the C stack, and one thread's depth is no limit on another's.
//
// Issue #900: goal_expansion(p(B), B) :- b((m,p(_))). The expansion
// changes the goal every time, so a fixpoint check alone never fires;
// the C stack gave out at ~5500 levels.

// Each level allocates a parser AND a query, so the C stack gives out
// somewhere past 750 levels. Real chains are two or three deep - dcgs,
// clpz and atts all expand once - so this leaves ample headroom while
// staying an order of magnitude below the stack limit.

#define MAX_GOAL_EXPANSIONS 64

static pl_thread_local unsigned s_goal_expansions;
static pl_thread_local bool s_in_goal_expansion;	// running a goal_expansion/2 hook, whose own clauses are not expanded

static cell *goal_expansion(parser *p, cell *goal)
{
	if (s_goal_expansions >= MAX_GOAL_EXPANSIONS) {
		if (!p->error) {
			p->error_desc = "goal_expansion_limit";
			p->error = true;
		}

		return goal;
	}

	s_goal_expansions++;
	cell *ret = goal_expansion_(p, goal);
	s_goal_expansions--;
	return ret;
}

// Reported once, by the parser that consulted or read the clause: an expansion's own sub-parsers stay quiet, and assert raises it instead.

static void report_expansion_error(parser *p)
{
	if (p->reuse || p->do_read_term)
		return;

	const char *desc = p->error_desc;
	const char *filename = get_loaded(p->m, load_filename(p->m));

	if (desc && !strcmp(desc, "goal_expansion_limit"))
		fprintf(stderr, "Error: goal_expansion/2 did not terminate, %s:%d\n", filename, p->line_num);
	else if (desc && !strcmp(desc, "term_expansion_limit"))
		fprintf(stderr, "Error: term_expansion/2 did not terminate, %s:%d\n", filename, p->line_num);
	else if (desc && !strcmp(desc, "instantiation_error"))
		fprintf(stderr, "Error: instantiation error, goal_expansion/2, %s:%d\n", filename, p->line_num);
	else if (desc && !strcmp(desc, "body_too_deep"))
		fprintf(stderr, "Error: clause body nested too deeply, %s:%d\n", filename, p->line_num);
	else if (!desc || !strcmp(desc, "memory"))
		fprintf(stderr, "Error: out of memory, goal_expansion/2, %s:%d\n", filename, p->line_num);

	// Anything else is a syntax error the sub-parser has already reported.
}

// An expansion's text atoms are new copies, so they match the old goal's by name, not by pointer

static bool same_expansion(const cell *a, const cell *b, unsigned num_cells)
{
	for (unsigned i = 0; i < num_cells; i++, a++, b++) {
		if (!memcmp(a, b, sizeof(cell)))
			continue;

		if (!is_cstring(a) || !is_cstring(b) || (is_string(a) != is_string(b))
			|| (_CSTRING_LEN(a) != _CSTRING_LEN(b)) || memcmp(_CSTRING_STR(a), _CSTRING_STR(b), _CSTRING_LEN(a)))
			return false;
	}

	return true;
}

static cell *goal_expansion_(parser *p, cell *goal)
{
	if (p->error || p->internal || !is_callable(goal))		// a text atom too: a general hook may expand it
		return goal;

	if (is_named(goal, g_goal_expansion_s) && (get_arity(goal) == 2))
		return goal;

	if (is_named(goal, g_cut_s))
		return goal;

	// Builtins are not expanded, unlike SWI and Scryer: library(format)'s format/2,3 rules and the get_attr/put_attr ones in clpz, clpb and atts must stay dormant.

	if (get_builtin_term(p->m, goal, NULL, NULL) /*|| is_op(goal)*/)
		return goal;

	if (!search_goal_expansion(p->m, goal))
		return goal;

	if (!CMP_STRING_TO_CSTR(p, goal, "phrase") && !p->is_consulting)
		return goal;

	//if (search_predicate(p->m, goal))
	//	return goal;

	if (s_in_goal_expansion) {
		//printf("??? goal_expansion %s/%u\n", C_STR(p, goal), get_arity(goal));
		return goal;
	}

	//printf("*** [%s] goal_expansion %s/%u, p->is_command=%d\n", p->m->name, C_STR(p, goal), get_arity(goal), p->is_command);

	// Scryer-compatible: user:goal_expansion/2 is registered in `user`, but
	// each module has its own (empty) goal_expansion/2 that shadows it. When
	// the hook lives only in `user`, run the expansion query in user_m so the
	// unqualified call resolves it (no need to export goal_expansion/2).
	module *exp_m = p->m;
	if (!find_goal_expansion(p->m, goal) && p->pl->user_m && find_goal_expansion_specific(p->pl->user_m, goal))
		exp_m = p->pl->user_m;

	query *q = query_create(exp_m);

	// Not check_error(): goal_expansion() feeds its result straight into
	// term_to_body_conversion(), so a null here would crash there.

	if (!q) {
		p->error = true;
		return goal;
	}

	q->trace = false;
	q->varnames = true;
	q->max_depth = -1;
	char *dst = print_canonical_to_strbuf(q, goal, 0, 0);
	q->varnames = false;

	if (!dst) {
		query_destroy(q);
		p->error = true;
		return goal;
	}

	SB(s);
	SB_sprintf(s, "goal_expansion((%s),_TermOut), !.", dst);
	TPL_free(dst);

	if (SB_oom(s)) {
		SB_free(s);
		query_destroy(q);
		parser_oom(p, "expanding goal");
		return goal;
	}

	//DUMP_TERM("old", p->cl->cells, 0, 0);

	// Note: since only parsing goals we need to preserve
	// the varnames so they get reused. Only genuinely new
	// variables should create anew. Hence we pull the
	// vartab from the main parser... IS THIS TRUE?

	//printf("+++ goal_expansion %s/%u\n", C_STR(p, goal), get_arity(goal));
	const unsigned num_vars_before = p->cl->num_vars;
	parser *p2 = parser_create(exp_m);

	if (!p2 || !vartab_copy(p2, p)) {
		parser_destroy(p2);
		query_destroy(q);
		p->error = true;
		SB_free(s);
		return goal;
	}

	q->top = p2;
	p2->cl->num_vars = p->cl->num_vars;
	p2->reuse = true;
	p2->line_num = p->line_num;
	p2->skip = true;
	p2->srcptr = SB_cstr(s);
	s_in_goal_expansion = true;
	tokenize(p2, false, false);

	if (p2->error) {
		s_in_goal_expansion = false;
		p->error_desc = p2->error_desc;
		parser_destroy(p2);
		query_destroy(q);
		p->error = true;
		SB_free(s);
		return goal;
	}

	process_clause(p2->m, p2->cl);
	execute_loading(p, q, p2->cl->cells, p2->cl->num_vars, false);
	SB_free(s);
	s_in_goal_expansion = false;

	if (q->retry != QUERY_OK) {
		parser_destroy(p2);
		query_destroy(q);
		return goal;
	}

	//printf("-- goal_expansion %s/%u\n", C_STR(p, goal), get_arity(goal));

	clear_write_options(q);

	for (unsigned i = 0; i < p->cl->num_vars; i++)
		ignore_name(q, i);

	// Never let the variable count go backwards: the sub-parser may
	// have fewer variables than the clause already has, and lowering
	// the count makes the next expansion hand out a slot that is
	// still in use, silently merging two distinct variables...

	if (p2->cl->num_vars > p->cl->num_vars)
		p->cl->num_vars = p2->cl->num_vars;
	frame *f = GET_FRAME(0);
	char *src = NULL;

	for (unsigned i = 0; i < p2->cl->num_vars; i++) {
		if (!vartab_off(p2, i))
			continue;

		if (strcmp(GET_POOL(p, vartab_off(p2, i)), "_TermOut"))
			continue;

		slot *e = get_slot(q, f, i);

		if (is_empty(&e->c)) {
			p->error_desc = "instantiation_error";	// the hook left its output unbound
			continue;
		}

		cell *c = deref(q, &e->c, e->c.val_ctx);

		// Copy into orig query?

		q->varnames = true;
		q->max_depth = -1;
		src = print_canonical_to_strbuf(q, c, q->latest_ctx, 1);
		q->varnames = false;
		if (src) strcat(src, "\n.");		// see the term_expansion above
		break;
	}

	if (!src) {
		parser_destroy(p2);
		query_destroy(q);
		p->error = true;
		TPL_free(src);
		return goal;
	}

	clear_clause(p2->cl);		// parser_reset() drops the hook query's cells without releasing a text atom's buffer
	parser_reset(p2);
	p2->cl->num_vars = p->cl->num_vars;
	if (!vartab_copy(p2, p)) { p->error = true; }
	p2->reuse = true;
	p2->srcptr = src;
	tokenize(p2, false, false);

	if (is_var(p2->cl->cells)) {
		p2->error_desc = "instantiation_error";
		p2->error = true;
	}

	if (p2->error) {
		p->error_desc = p2->error_desc;
		parser_destroy(p2);
		query_destroy(q);
		p->error = true;
		TPL_free(src);
		return goal;
	}

	process_clause(p2->m, p2->cl);
	TPL_free(src);
	fixup_expansion_var_collisions(goal, num_vars_before, p2);

	// Push the updated vartab back...

	if (p2->cl->num_vars > p->cl->num_vars)
		p->cl->num_vars = p2->cl->num_vars;

	if (!vartab_copy(p, p2)) { p->error = true; }

	// snip the old goal...

	const unsigned goal_idx = goal - p->cl->cells;
	const unsigned save_num_cells = goal->num_cells;
	cell *save_cells = TPL_malloc(sizeof(cell) * save_num_cells);
	if (!save_cells) return goal;
	memcpy(save_cells, goal, sizeof(cell) * save_num_cells);
	share_cells(save_cells, save_num_cells);	// compared below, after the goal's own are released
	unsigned trailing = p->cl->cidx - (goal_idx + goal->num_cells);
	p->cl->cidx -= goal->num_cells;
	unshare_cells(goal, goal->num_cells);
	memmove(goal, goal + goal->num_cells, sizeof(cell)*trailing);

	// make room for new goal...

	const unsigned new_cells = p2->cl->cidx-1;		// skip TAG_END
	trailing = p->cl->cidx - goal_idx;
	// Like every other early-out here, hand back the goal unexpanded;
	// p->error is already set, so the clause is discarded regardless.

	if (!make_room(p, new_cells)) {
		unshare_cells(save_cells, save_num_cells);
		TPL_free(save_cells);
		return p->cl->cells + goal_idx;
	}

	goal = p->cl->cells + goal_idx;

	// shift up...

	memmove(goal+new_cells, goal, sizeof(cell)*trailing);

	// paste the new goal...

	memcpy(goal, p2->cl->cells, sizeof(cell)*new_cells);
	share_cells(goal, new_cells);		// p2's are released with it: a text atom's buffer was freed under the clause
	p->cl->cidx += new_cells;

	//DUMP_TERM("new", p->cl->cells, 0, 0);

	// done

	parser_destroy(p2);
	query_destroy(q);

	const bool unchanged = (new_cells == save_num_cells)
		&& same_expansion(goal, save_cells, new_cells);

	unshare_cells(save_cells, save_num_cells);
	TPL_free(save_cells);

	if (unchanged)
		return goal;

	return goal_expansion(p, goal);
}

static void expand_meta_predicate(parser *p, predicate *pr, cell *goal)
{
	uint32_t arity = get_arity(goal);

	// Both `goal` and `k` point into p->cl->cells, which make_room()
	// below can grow and hence move. Their indices survive the realloc
	// where the pointers do not.

	const unsigned goal_idx = goal - p->cl->cells;

	for (cell *k = goal+1, *m = pr->meta_args+1; arity--; k += k->num_cells, m += m->num_cells) {
		cell tmpbuf[2];

		if ((get_arity(k) == 2) && is_named(k, g_colon_s))
			continue;		// already qualified, whatever M is, as in SWI and Scryer
		else if (!is_interned(k) || is_iso_list(k))
			continue;
		else if (is_interned(m) && (m->val_off == g_colon_s)) {
			make_instr(tmpbuf+0, g_colon_s, bif_iso_qualify_2, 2, 1+k->num_cells);
			SET_OP(tmpbuf+0, OP_XFY);;
			make_atom(tmpbuf+1, p->m->name_idx);
		} else if (is_smallint(m) && is_positive(m) && (get_smallint(m) <= 9)) {
			make_instr(tmpbuf+0, g_colon_s, bif_iso_qualify_2, 2, 1+k->num_cells);
			SET_OP(tmpbuf+0, OP_XFY);
			make_atom(tmpbuf+1, p->m->name_idx);
		} else
			continue;

		// get some space...

		unsigned new_cells = 2, k_idx = k - p->cl->cells;
		unsigned trailing = (p->cl->cidx - k_idx) + 1;

		if (!make_room(p, new_cells))
			return;

		// ... and re-derive, because that may have moved the clause.
		// k_idx was already being computed for the trailing count; the
		// pointers were simply never refreshed from it. A parsed clause
		// usually arrives with enough slack that make_room() returns
		// without reallocating, which is why this stayed latent.

		k = p->cl->cells + k_idx;
		goal = p->cl->cells + goal_idx;

		// shift up...

		memmove(k+new_cells, k, sizeof(cell)*trailing);

		// paste the new goal...

		memcpy(k, tmpbuf, sizeof(cell)*new_cells);
		p->cl->cidx += new_cells;
		goal->num_cells += new_cells;
	}
}

static bool is_meta_arg(predicate *pr, cell *c, unsigned arg, int *extra)
{
	if (!pr->meta_args)
		return false;

	if (arg >= get_arity(&pr->key))
		return false;

	unsigned i = 0;

	for (cell *m = pr->meta_args+1; m && (i < get_arity(&pr->key)); m += m->num_cells, i++) {
		if (!is_integer(m) || (i != arg))
			continue;

		if (extra)
			*extra = get_smallint(m);

		return true;
	}

	return false;
}

static cell *insert_call_here(parser *p, cell *c, cell *p1)
{
	pl_idx c_idx = c - p->cl->cells, p1_idx = p1 - p->cl->cells;

	if (!make_room(p, 1))
		return p->cl->cells + c_idx;

	cell *last = p->cl->cells + (p->cl->cidx - 1);
	int cells_to_move = p->cl->cidx - p1_idx;
	cell *dst = last + 1;

	while (cells_to_move--)
		*dst-- = *last--;

	p1 = p->cl->cells + p1_idx;
	make_instr(p1, g_call_s, bif_iso_call_1, 1, 1);
	p->cl->cidx++;
	return p->cl->cells + c_idx;
}

// Where the outermost term_to_body() began on this thread's stack
static pl_thread_local char *g_body_base;

// A clause's own variable goals become call/1 (ISO 7.6.2). One in an argument is left: what runs that body converts it, by
// when a ! the variable is bound to is part of it.

static cell *term_to_body_conversion(parser *p, cell *c, bool is_arg)
{
	//printf("*** term_to_body_conversion %s/%u, p->is_command=%d\n", C_STR(p, c), get_arity(c), p->is_command);

	// A left operand or meta argument is recursed into: past half the stack, as for print, the body is too deep

	uintptr_t here = (uintptr_t)__builtin_frame_address(0), base = (uintptr_t)g_body_base;

	if ((here < base) && (((base - here) / 512) > g_max_depth)) {
		if (!p->error) {
			p->error_desc = "body_too_deep";
			p->error = true;
		}

		return c;
	}

	// The right-hand chain of control constructs is walked in a loop, so a long conjunction can't exhaust the C stack

	pl_idx top_idx = c - p->cl->cells;
	unsigned chain = 0;

next:;
	pl_idx c_idx = c - p->cl->cells;
	bool is_head = c_idx == 0;

	if (is_xfx(c) || is_xfy(c)) {
		if (is_named(c, g_conjunction_s)
			|| is_named(c, g_disjunction_s)
			|| is_named(c, g_if_then_s)
			|| is_named(c, g_soft_cut_s)
			|| is_named(c, g_neck_s)) {
			cell *lhs = c + 1;
			int extra = 0;

			if (is_var(lhs)) {
				if (!is_arg)
					c = insert_call_here(p, c, lhs);

				lhs = c + 1;
			} else {
				set_arity(lhs, get_arity(lhs) + extra);

				if (!is_named(c, g_neck_s))
					lhs = goal_expansion(p, lhs);

				if (!is_head)
					lhs = term_to_body_conversion(p, lhs, is_arg);

				set_arity(lhs, get_arity(lhs) - extra);
			}

			cell *rhs = lhs + lhs->num_cells;
			extra = 0;
			c = p->cl->cells + c_idx;

			if (is_var(rhs)) {
				// insert_call_here() grows the clause, so lhs and rhs
				// go stale here just as they do in the else branch -
				// and both are dereferenced below to size c. Only c was
				// being refreshed.

				const pl_idx lhs_idx = lhs - p->cl->cells;
				const pl_idx rhs_idx = rhs - p->cl->cells;
				if (!is_arg) c = insert_call_here(p, c, rhs);
				lhs = p->cl->cells + lhs_idx;
				rhs = p->cl->cells + rhs_idx;
			} else {
				c = goal_expansion(p, rhs);
				chain++;
				goto next;
			}

			c->num_cells = 1 + lhs->num_cells + rhs->num_cells;
		}
	} else if (is_prefix(c)) {
		if (is_named(c, g_neck_s)) {
			cell *rhs = c + 1;

			if (is_var(rhs)) {
				c = insert_call_here(p, c, rhs);
				rhs = c + 1;
			} else {
				rhs = goal_expansion(p, rhs);
				rhs = term_to_body_conversion(p, rhs, is_arg);
				c = p->cl->cells + c_idx;	// may have moved
			}

			c->num_cells = 1 + rhs->num_cells;
		} else if (is_named(c, g_negation_s)) {
			cell *rhs = c + 1;

			if (!is_var(rhs)) {
				rhs = goal_expansion(p, rhs);
				c = p->cl->cells + c_idx;	// may have moved
				c->num_cells = 1 + rhs->num_cells;
			}
		}
	} else if (!is_head && get_arity(c)) {
		bool is_goal_expansion = find_goal_expansion(p->m, c);
		predicate *pr = find_predicate(p->m, c);
		bool meta = !pr || pr->is_meta_predicate || is_goal_expansion || p->m->wild_goal_expansion;
		bool control = false;

		if (is_named(c, g_throw_s) && (get_arity(c) == 1))
			control = true;
		else if (is_named(c, g_catch_s) && (get_arity(c) == 3))
			control = true;

		if (pr) {
			if (pr->alias)
				pr = pr->alias;

			if (pr->is_meta_predicate) {
				expand_meta_predicate(p, pr, c);

				// It inserts cells, so the clause may have moved.

				c = p->cl->cells + c_idx;
			}
		}

		if (meta) {
			pl_idx old_off = get_atom_idx(p->pl, c);	// by name: the expansion may give a text one
			unsigned old_arity = get_arity(c);
			c = goal_expansion(p, c);
			c_idx = c - p->cl->cells;

			if ((get_atom_idx(p->pl, c) != old_off) || (get_arity(c) != old_arity)) {
				pr = find_predicate(p->m, c);

				if (pr) {
					if (pr->alias)
						pr = pr->alias;

					if (pr->is_meta_predicate) {
						expand_meta_predicate(p, pr, c);
						c = p->cl->cells + c_idx;
					}
				}

				control = false;

				if (is_named(c, g_throw_s) && (get_arity(c) == 1))
					control = true;
				else if (is_named(c, g_catch_s) && (get_arity(c) == 3))
					control = true;
			}
		}

		cell *arg = c + 1;
		uint32_t arity = get_arity(c), i = 0;

		while (arity--) {
			int extra = 0;
			bool meta = pr ? is_meta_arg(pr, c, i, &extra) : false;
			int save_num_cells = arg->num_cells;
			set_arity(arg, get_arity(arg) + extra);

			if (meta)
				arg = goal_expansion(p, arg);

			if (control || meta)
				arg = term_to_body_conversion(p, arg, true);

			set_arity(arg, get_arity(arg) - extra);
			c = p->cl->cells + c_idx;	// may have moved
			c->num_cells += arg->num_cells - save_num_cells;
			arg += arg->num_cells;
			i++;
		}
	}

	c_idx = c - p->cl->cells;

	// Everything on the chain ends where its last right-hand side does

	if (chain) {
		pl_idx end = c_idx + c->num_cells;
		c = p->cl->cells + top_idx;

		while (chain--) {
			c->num_cells = end - (c - p->cl->cells);
			cell *lhs = c + 1;
			c = lhs + lhs->num_cells;
		}

		return p->cl->cells + top_idx;
	}

	return p->cl->cells + c_idx;
}

void term_to_body(parser *p)
{
	char *save_base = g_body_base;
	if (!save_base) g_body_base = __builtin_frame_address(0);
	term_to_body_conversion(p, p->cl->cells, false);
	g_body_base = save_base;
	p->cl->cells->num_cells = p->cl->cidx - 1;	// Drops TAG_END
}

// One pass over the body's cells: a control construct's two arguments follow it, each a goal, and any other goal is
// passed over whole. Recursing into each left argument ran out of C stack on a long left-nested chain. A control
// construct is one by its name, with or without operator flags: call(',', fail, 1) builds one without, and failed.

cell *check_body_callable(cell *c)
{
	const cell *end = c + c->num_cells;

	while ((c < end) && !is_end(c)) {	// a clause read in still counts its end cell
		if ((get_arity(c) == 2) && is_interned(c)
			&& (is_named(c, g_conjunction_s) || is_named(c, g_disjunction_s) || is_named(c, g_if_then_s)
				|| is_named(c, g_soft_cut_s) || is_named(c, g_neck_s))) {
			c++;
			continue;
		}

		if (!is_callable(c) && !is_var(c))
			return c;

		c += c->num_cells;
	}

	return NULL;
}

bool virtual_term(parser *p, const char *src)
{
	parser *p2 = parser_create(p->m);
	check_error(p2);
	p2->load = p->load;
	p2->is_consulting = true;
	p2->srcptr = (char*)src;
	tokenize(p2, false, false);

	if (p2->error) {
		parser_destroy(p2);
		p->error = true;
		return false;
	}

	parser_destroy(p2);
	return true;
}

cell *make_interned(parser *p, pl_idx offset)
{
	cell *c = make_a_cell(p);

	if (!c)
		return NULL;

	c->tag = TAG_INTERNED;
	c->num_cells = 1;
	c->val_off = offset;
	return c;
}

static int get_octal(const char **srcptr)
{
	const char *src = *srcptr;
	int v = 0;

	while (*src == '0')
		src++;

	// Past the largest code stop adding, so a long escape can't wrap back into range

	while ((*src >= '0') && (*src <= '7')) {
		char ch = *src++;

		if (v <= 0x10FFFF)
			v = (v * 8) + (ch - '0');
	}

	*srcptr = src;
	return v;
}

static int get_hex(const char **srcptr, unsigned n, bool *error)
{
	const char *src = *srcptr;

	if (*src == '\\') {
		*error = true;
		return 0;
	}

	unsigned orig_n = n;
	int v = 0;

	// No further than n digits, zeros included, where n ran past 0 and \u0000 took the hex digit after it

	while ((*src == '0') && n) {
		src++; n--;
	}

	// Past the largest code stop adding, so a long escape can't wrap back into range

	while (n && (((*src >= '0') && (*src <= '9')) ||
		((*src >= 'a') && (*src <= 'f')) ||
		((*src >= 'A') && (*src <= 'F')))) {
		char ch = *src++;
		n--;
		int d;

		if ((ch >= 'a') && (ch <= 'f'))
			d = 10 + (ch - 'a');
		else if ((ch >= 'A') && (ch <= 'F'))
			d = 10 + (ch - 'A');
		else
			d = ch - '0';

		if (v <= 0x10FFFF)
			v = (v * 16) + d;
	}

	if (n && ((orig_n == 4) || (orig_n == 8))) {
		*error = true;
		return 0;
	}

	*srcptr = src;
	return v;
}

const char *g_escapes = "\e\a\f\b\t\v\r\n\x20\x7F\'\\\"`";
const char *g_anti_escapes = "eafbtvrnsd'\\\"`";

static int get_escape(parser *p, const char **_src, bool *error, bool number)
{
	const char *src = *_src;
	int ch = (unsigned char)*src++;
	const char *ptr = strchr(g_anti_escapes, ch);

	// \s, \e and \d are extensions, so strict ISO refuses them

	if (ptr && (!p->flags.strict_iso || ((ch != 's') && (ch != 'e') && (ch != 'd'))))
		ch = g_escapes[ptr-g_anti_escapes];
	else if ((isdigit(ch) || (ch == 'x')
		|| (((ch == 'u') || (ch == 'U')) && (p->flags.json || !p->flags.strict_iso))
		)
		&& !number) {
		bool unicode = false;

		if (ch == 'x') {
			ch = get_hex(&src, UINT_MAX, error);
		} else if (ch == 'U') {
			ch = get_hex(&src, 8, error);
			unicode = true;
		} else if (ch == 'u') {
			ch = get_hex(&src, 4, error);
			unicode = true;

#if 0
			if (((unsigned)ch > 0xd800) && (src[0] == '\\') && (src[1] == 'u')) {
				src += 2;
				int ch2 = get_hex(&src, 4, error);
				ch = (((unsigned)ch - 0xd800) * 0x400) + ((unsigned)ch2 - 0xdc00) + 0x10000;
			}
#endif
		} else {
			src--;
			ch = get_octal(&src);
		}

		if (!p->error && (*src != '\\') && unicode && p->flags.json)
			src--;
		else if (!unicode && (*src++ != '\\')) {
			//if (!p->do_read_term)
			//	fprintf(stderr, "Error: syntax error, closing \\ missing\n");
			*_src = src;
			*error = true;
			return 0;
		}

		if ((unsigned)ch > 0x10FFFF) {
			//if (!p->do_read_term)
			//	fprintf(stderr, "Error: syntax error, illegal character code\n");
			*_src = src;
			*error = true;
			return 0;
		}
	} else if ((((ch != '\\') && (ch != '"') && (ch != '\'') && (ch != '\r') && (ch != '\n'))
		|| number) && !isdigit(ch)) {
		*_src = --src;
		*error = true;
		return 0;
	}

	*_src = src;
	return ch;
}

#define isbdigit(ch) (((ch) >= '0') && ((ch) <= '1'))
#define isodigit(ch) (((ch) >= '0') && ((ch) <= '7'))

// False is out of memory; for a syntax error it sets p->error

bool read_integer(parser *p, mp_int v2, int base, const char **srcptr)
{
	const char *src = *srcptr;
	int spacers = 0;

	while (*src) {
		if ((base == 2) && !isbdigit(*src))
			break;

		if ((base == 8) && !isodigit(*src))
			break;

		if ((base == 10) && !isdigit((unsigned char)*src))
			break;

		if ((base == 16) && !isxdigit((unsigned char)*src))
			break;

		if (spacers > 1) {
			if (!p->do_read_term)
				fprintf(stderr, "Error: syntax error, illegal character, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

			*srcptr = src;
			p->error = true;
			return true;
		}

		spacers = 0;

		if (!SB_try_putchar(p->token, *src)) {
			SB_free(p->token);
			*srcptr = src;
			return false;
		}

		src++;

		int last_ch = *src;

		while (*src == '_') {
			spacers++;
			src++;
		}

		if (last_ch == '_') {
			p->srcptr = (char*)src;
			src = eat_space(p);

			// At the end of the text src may be a "" of eat_space()'s own, with no getline
			if (p->did_getline || p->error || !*src) {
				p->num_getline = true;
				p->num_line = p->srcptr;
			}
		}
	}

	if (spacers) {
		if (!p->do_read_term)
			fprintf(stderr, "Error: syntax error, illegal character, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

		*srcptr = src;
		p->error = true;
		return true;
	}

	// Not back past the start of a new line: src[-1] was outside it, and in WASM '1_\n' read as incomplete

	if (src == p->num_line)
		;
	else if ((base != 16) && !isdigit((unsigned char)src[-1]))
		src--;
	else if ((base == 16) && !isxdigit((unsigned char)src[-1]))
		src--;

	// Up to 18 decimal digits fit an mp_small, set without the bignum parse and its allocation

	const char *digits = SB_cstr(p->token);
	size_t len = SB_strlen(p->token);
	mp_result res;

	if ((base == 10) && (len <= 18)) {
		mp_small val = 0;

		for (size_t i = 0; i < len; i++)
			val = (val * 10) + (digits[i] - '0');

		res = mp_int_set_value(v2, val);
	} else
		res = mp_int_read_cstring(v2, base, (char*)digits, NULL);

	SB_free(p->token);
	*srcptr = src;
	return res != MP_MEMORY;
}

// p->v as the integer v2, negated if neg. Takes v2's digits and clears it. False is out of memory.

static bool set_integer(parser *p, mp_int v2, bool neg)
{
	mp_small val;
	bigint *b = NULL;
	const bool big = mp_int_to_int(v2, &val) == MP_RANGE;
	p->v.tag = TAG_INT;

	if (!big)
		set_smallint(&p->v, neg ? -val : val);
	else if ((b = TPL_malloc(sizeof(bigint))) != NULL) {
		b->refcnt = 1;
		mp_int_init(&b->ival);
		mp_int_swap(&b->ival, v2);
		if (neg) b->ival.sign = MP_NEG;
		p->v.val_bigint = b;
		p->v.flags |= FLAG_INT_BIG | FLAG_MANAGED;
		p->v_owned = true;
	}

	mp_int_clear(v2);
	return !big || b;
}

// s is where reading goes on, to find the end of the term

static bool number_oom(parser *p, const char **srcptr, const char *s)
{
	*srcptr = s;
	return parser_oom(p, "parsing number");
}

// strtod() for a float whose integer part has digit groups, from the digits read (the text may be in an earlier line)

static bool strtod_grouped(mp_int v2, const char *s, pl_flt *v, const char **end)
{
	size_t n = strspn(s, "0123456789.eE+-");
	int len = mp_int_string_len(v2, 10);
	char *buf = malloc(len + n + 1);

	if (!buf)
		return false;

	if (mp_int_to_string(v2, 10, buf, len) != MP_OK) {
		free(buf);
		return false;
	}

	size_t dlen = strlen(buf);
	memcpy(buf + dlen, s, n);
	buf[dlen + n] = '\0';
	char *e;
	errno = 0;
	*v = strtod(buf, &e);
	int save_errno = errno;
	*end = s + ((e - buf) - dlen);
	free(buf);
	errno = save_errno;
	return true;
}

static bool parse_number(parser *p, const char **srcptr, bool neg)
{
	set_smallint(&p->v, 0);
	p->v.flags = 0;
	p->num_getline = false;
	p->num_line = NULL;
	const char *s = *srcptr;

	if (*s == '.')
		return false;

	PARSE_LOOP:

	if ((*s == '.') && isdigit((unsigned char)s[1])) {
		if (!p->do_read_term)
			fprintf(stderr, "Error: syntax error, parsing number, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

		p->error_desc = "number";
		p->error = true;
		return false;
	}

	// These index a ctype table with a char, which is signed: any byte
	// over 0x7f arrives negative, and the lookup is then undefined. A
	// 4-byte codepoint after 0' starts at 0xf0, i.e. -16.
	if (!isdigit((unsigned char)*s))
		return false;

	if ((s[0] == '0') && (s[1] == '\'') && iscntrl((unsigned char)s[2])) {
		if (!p->do_read_term)
			fprintf(stderr, "Error: syntax error, parsing number, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

		p->error_desc = "number";
		p->error = true;
		return false;
	}

	// Unless '' is an operator, when 0'' is 0 and then ''

	if ((s[0] == '0') && (s[1] == '\'') && (s[2] == '\'')
		&& (isspace((unsigned char)s[3]) || (s[3] == '.') || (s[3] == ',') || (s[3] == ';') || !s[3])
		&& !parser_search_op(p, "", NULL, false)) {
		if (!p->do_read_term)
			fprintf(stderr, "Error: syntax error, parsing number, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

		p->error_desc = "number";
		p->error = true;
		return false;
	}

	if ((s[0] == '0') && (s[1] == '\'') && (s[2] == '\\') && !s[3]) {
		if (!p->do_read_term)
			fprintf(stderr, "Error: syntax error, parsing octal, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

		p->error_desc = "number";
		p->error = true;
		return false;
	}

	if ((s[0] == '0') && (s[1] == '\'') && (s[2] == '\\') && isdigit((unsigned char)s[3])) {
		char *s2 = (char*)s+3;
		long long v = strtoll(s2, &s2, 8);

		if ((*s2 != '\\') || (v > 0x10FFFF)) {
			if (!p->do_read_term)
				fprintf(stderr, "Error: syntax error, parsing octal, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

			p->error_desc = "number";
			p->error = true;
			return false;
		}

		s2++;
		p->v.tag = TAG_INT;
		set_smallint(&p->v, neg ? -v : v);
		*srcptr = s2;
		return true;
	}

	if ((s[0] == '0') && (s[1] == '\'') && (s[2] == '\\') && ((s[3] == '+') || (s[3] == '-'))) {
		if (!p->do_read_term)
			fprintf(stderr, "Error: syntax error, parsing octal, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

		p->error_desc = "number";
		p->error = true;
		return false;
	}

	if ((s[0] == '0') && (s[1] == '\'') && !((s[2] == '\\') && (s[3] == '\n'))
		&& (!parser_search_op(p, "", NULL, false) || ((s[2] == '\'') && (s[3] == '\'')))) {
		if (!s[2] || (s[2] == '\n')) {
			if (!p->do_read_term)
				fprintf(stderr, "Error: syntax error, parsing number, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

			p->error_desc = "number";
			p->error = true;
			return false;
		}

		s += 2;
		int v;

		if (*s == '\\') {
			s++;

			if ((*s == '+') || (*s == '-')) {
				if (*s == '-')
					neg = true;

				s++;

				if (*s != '\'') {
					if (!p->do_read_term)
						fprintf(stderr, "Error: syntax error, parsing number, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

					p->error_desc = "number";
					p->error = true;
					return false;
				}

				s++;
				goto PARSE_LOOP;
			}

			int save_ch = s[0];
			v = get_escape(p, &s, &p->error, false);

			// v is a codepoint, so the wide form here.
			if ((((save_ch == '0')) && !iswcntrl(v)) || p->error) {
				//printf("*** *s=%d, iscntrl=%d, save_ch=%d, v=%d\n", *s, iscntrl(*s), save_ch, v);

				if (!p->do_read_term)
					fprintf(stderr, "Error: syntax error, parsing number, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

				p->error_desc = "number";
				p->error = true;
				return false;
			}

		} else if ((*s == '\'') && s[1] == '\'') {
			s++;
			v = *s++;
		} else if (*s == '\'') {	// 0'' before anything but a quote is no character literal (#766, #798)
			if (!p->do_read_term)
				fprintf(stderr, "Error: syntax error, parsing number, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

			p->error_desc = "number";
			p->error = true;
			return false;
		} else if (((unsigned char)*s >= 0x80) && (peek_char_utf8_strict(s) == UTF8_INVALID)) {
			// No character, as elsewhere in a read (issue #1099): decoded leniently, it was a syntax error
			if (!p->do_read_term)
				fprintf(stderr, "Error: not a character, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

			p->error_desc = "character";
			p->error_type = "representation_error";
			p->error = true;
			*srcptr = (char*)s + 1;		// past the byte, or every later read stops on it again
			return false;
		} else
			v = get_char_utf8(&s);

		if (p->error) {
			if (!p->do_read_term)
				fprintf(stderr, "Error: syntax error, parsing number, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

			p->error_desc = "number";
			p->error = true;
			return false;
		}

		p->v.tag = TAG_INT;
		set_smallint(&p->v, neg ? -v : v);
		*srcptr = s;
		return true;
	}

	mpz_t v2;
	mp_int_init(&v2);
	char *tmpptr = (char*)s;
	const int base = *s != '0' ? 10 : s[1] == 'b' ? 2 : s[1] == 'o' ? 8 : s[1] == 'x' ? 16 : 10;

	if (base != 10) {
		s += 2;
		const bool ok = read_integer(p, &v2, base, &s);

		if (!set_integer(p, &v2, neg) || !ok)
			return number_oom(p, srcptr, s);

		*srcptr = s;
		return true;
	}

	if (!read_integer(p, &v2, 10, &s)) {
		mp_int_clear(&v2);
		return number_oom(p, srcptr, s);
	}

	// An overflowing float is syntactically fine, it just exceeds an
	// implementation defined limit, so 8.12.2 f applies and not
	// 8.16.7.3 e (issue #1140). Which limit depends on the sign, as
	// with min_integer/max_integer: strtod only ever sees the digits
	// here, the sign is carried in neg.

	// strtod() can't start again from tmpptr when digit groups broke up the integer part, perhaps across lines

	bool grouped = p->num_getline || (s && memchr(tmpptr, '_', s - tmpptr));

	if (p->flags.json && s && ((*s == 'e') || (*s == 'E')) && isdigit((unsigned char)s[1])) {
		p->v.tag = TAG_FLOAT;
		errno = 0;
		pl_flt v;

		if (!grouped)
			v = strtod(tmpptr, &tmpptr);
		else if (!strtod_grouped(&v2, s, &v, (const char**)&tmpptr)) {
			mp_int_clear(&v2);
			return number_oom(p, srcptr, s);
		}

		if (isinf(v) && (errno == ERANGE)) {
			if (!p->do_read_term)
				fprintf(stderr, "Error: float overflow, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

			p->error_desc = neg ? "min_float" : "max_float";
			p->error_type = "representation_error";
			p->error = true;
			mp_int_clear(&v2);
			return false;
		}

		set_float(&p->v, neg?-v:v);
#ifdef FE_INVALID
		feclearexcept(FE_INVALID | FE_DIVBYZERO | FE_OVERFLOW | FE_UNDERFLOW);
#endif
		*srcptr = tmpptr;
		mp_int_clear(&v2);
		return true;
	}

	if (s && (*s == '.') && isdigit((unsigned char)s[1])) {
		p->v.tag = TAG_FLOAT;
		errno = 0;
		pl_flt v;

		if (!grouped)
			v = strtod(tmpptr, &tmpptr);
		else if (!strtod_grouped(&v2, s, &v, (const char**)&tmpptr)) {
			mp_int_clear(&v2);
			return number_oom(p, srcptr, s);
		}

		if (isinf(v) && (errno == ERANGE)) {
			if (!p->do_read_term)
				fprintf(stderr, "Error: float overflow, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

			p->error_desc = neg ? "min_float" : "max_float";
			p->error_type = "representation_error";
			p->error = true;
			mp_int_clear(&v2);
			return false;
		}

		set_float(&p->v, neg?-v:v);
#ifdef FE_INVALID
		feclearexcept(FE_INVALID | FE_DIVBYZERO | FE_OVERFLOW | FE_UNDERFLOW);
#endif
		*srcptr = tmpptr;
		mp_int_clear(&v2);
		return true;
	}

	// SWI's 1r3 rational syntax, read reduced, so 4r2 is the integer 2

	bigint *rat = NULL;

	if (!p->flags.strict_iso && (*s == 'r') && isdigit((unsigned char)s[1])) {
		s++;
		rat = TPL_malloc(sizeof(bigint));

		if (!rat) {
			mp_int_clear(&v2);
			return number_oom(p, srcptr, s);
		}

		mp_rat_init(&rat->irat);
		mp_int_swap(&v2, &rat->irat.num);
		const bool ok = read_integer(p, &rat->irat.den, 10, &s), bad = ok && (p->error || !mp_int_compare_zero(&rat->irat.den));

		if (!ok || bad || (mp_rat_reduce(&rat->irat) != MP_OK)) {
			mp_rat_clear(&rat->irat);
			TPL_free(rat);
			mp_int_clear(&v2);

			if (!bad)
				return number_oom(p, srcptr, s);

			if (!p->error && !p->do_read_term)
				fprintf(stderr, "Error: syntax error, parsing number, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

			p->error_desc = "number";
			p->error = true;
			return false;
		}

		if (!mp_int_compare_value(&rat->irat.den, 1)) {
			mp_int_swap(&rat->irat.num, &v2);
			mp_rat_clear(&rat->irat);
			TPL_free(rat);
			rat = NULL;
		}
	}

	if (rat) {
		mp_int_clear(&v2);
		rat->refcnt = 1;
		if (neg) rat->irat.num.sign = MP_NEG;
		p->v.val_bigint = rat;
		p->v.flags |= FLAG_INT_BIG | FLAG_MANAGED;
		p->v_owned = true;
	} else if (!set_integer(p, &v2, neg))
		return number_oom(p, srcptr, s);

	int ch;
	p->v.tag = rat ? TAG_RATIONAL : TAG_INT;

	if ((s != p->num_line) && ((s[-1] == '.') || isspace((unsigned char)s[-1])))
		s--;

	*srcptr = s;
	ch = peek_char_utf8(s);

	while (is_space_utf8(ch)) {
		s++;
		ch = peek_char_utf8(s);
	}

	if (ch == '(') {
		if (!p->do_read_term)
			fprintf(stderr, "Error: syntax error, parsing number, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

		release_token_value(p);			// no cell will take the bigint now
		p->error_desc = "unexpected_char";
		p->error = true;
		return false;
	}

	return true;
}

inline static bool is_matching_pair(int ch, int next_ch, int lh, int rh)
{
	return (ch == lh) && (next_ch == rh);
}

// Same as getline(), but for a socket-backed parser reads the line with
// tpl_getline_nb() rather than tpl_getline_fp(): a socket is non-blocking,
// so a line can arrive in pieces, and a plain read would return a
// half-arrived line as though it were whole. Everything past a term's
// first line is read here, so a term whose closing ".\n" lands in a
// later packet than its body used to be truncated into a syntax error -
// see the linda library's tests. tpl_getline_nb() waits only on EAGAIN,
// in alarm-aware poll() slices - see tpl_wait_fd_readable(); polling the
// fd before reading would miss a line already in the stream's buffer.

static ssize_t getline_interruptible(parser *p)
{
	ssize_t got;
	errno = 0;

	if (p->strm)
		got = tpl_getline(&p->save_line, &p->n_line, p->q, p->strm);
	else if (p->is_socket && p->q)
		got = tpl_getline_nb(&p->save_line, &p->n_line, p->q, p->fp, p->sock);
	else
		got = tpl_getline_fp(&p->save_line, &p->n_line, p->fp);

	p->line_len = got > 0 ? (size_t)got : 0;

	if ((got == -1) && (errno == ENOMEM))
		parser_oom(p, "reading line");

	return got;
}

// Only a byte of 0x80 or above can start an ill-formed sequence, so ASCII skips the decode.

static inline bool not_a_character(const char *src)
{
	return ((unsigned char)*src >= 0x80) && (peek_char_utf8_strict(src) == UTF8_INVALID);
}

// Past the closing quote of a quoted item, so recovery from an error inside one resumes after it, not within it.

static const char *past_quoted(const char *src, char quote)
{
	while (*src) {
		if ((*src == '\\') && src[1])
			src += 2;
		else if (*src != quote)
			src++;
		else if (src[1] == quote)
			src += 2;				// a doubled quote is one quote character
		else
			return src + 1;
	}

	return src;
}

// Skip a line comment to its newline, or to an ill-formed byte for
// get_token() to report as not a character (issue #1099).

static const char *skip_line_comment(const char *src)
{
	while (*src && (*src != '\n')) {
		if ((unsigned char)*src < 0x80) {
			src++;
			continue;
		}

		const char *next = src;

		if (get_char_utf8_strict(&next) == UTF8_INVALID)
			break;

		src = next;
	}

	return src;
}

// At the end of the text, in an open comment too, "" and p->error set: NULL was dereferenced by some callers

char *eat_space(parser *p)
{
	if (!*p->srcptr)
		return p->srcptr;

	p->did_getline = false;
	const char *src = p->srcptr;
	bool done;

	do {
		if (!src) {
			if (p->no_fp || getline_interruptible(p) == -1) {
				if (!p->do_read_term)
					fprintf(stderr, "Error: syntax error, parsing number, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

				p->error = true;
				return p->srcptr = "";
			}

			p->did_getline = true;
			src = p->srcptr = p->save_line;
		}

		done = true;

		// The lax decoder gives an ill-formed byte its own code, which can be
		// a space's, such as 0xA0, and would skip it (issue #1099).

		if (not_a_character(src))
			return (char*)src;

		int ch = peek_char_utf8(src);

		while (is_space_utf8(ch)) {
			if (ch == '\n')
				p->line_num++;

			get_char_utf8(&src);

			if (not_a_character(src))
				return (char*)src;

			ch = peek_char_utf8(src);
		}

		if ((*src == '%') && !p->fp && !p->strm) {
			src = skip_line_comment(src);

			if (*src && (*src != '\n'))
				return (char*)src;

			done = false;				// the newline is counted as the space it is
			continue;
		}

		if ((!*src || (*src == '%')) && (p->fp || p->strm)) {
			src = skip_line_comment(src);

			if (*src && (*src != '\n'))
				return (char*)src;

			if (*src == '\n')
				p->line_num++;

			if (*src) {
				src++;
				done = false;
				continue;
			}

			if (p->no_fp || getline_interruptible(p) == -1) {
				if (errno == EINTR) {
					if (p->fp)
						clearerr(p->fp);

					p->error = true;
				}

				return p->srcptr = "";
			}

			p->did_getline = true;
			src = p->srcptr = p->save_line;
			done = false;
			continue;
		}

		do {
			if (!p->is_comment && (src[0] == '/') && (src[1] == '*')) {
				p->is_comment = true;
				p->comment_line = p->line_num;
				src += 2;

				if (*src)					// if not it may be the end of the file, as seen below
					continue;
			}

			if (p->is_comment && (src[0] == '*') && (src[1] == '/')) {
				p->is_comment = false;
				src += 2;

				if (!is_number(&p->v))	// For number_chars
					p->srcptr = (char*)src;

				done = false;
				continue;
			}

			if (*src == '\n')
				p->line_num++;

			if (p->is_comment && not_a_character(src))
				return (char*)src;	// for get_token() to report (issue #1099)

			if (p->is_comment && *src)
				src += ((unsigned char)*src >= 0x80) ? len_char_utf8(src) : 1;

			if ((!src || !*src) && p->is_comment && (p->fp || p->strm)) {
				if (p->no_fp || getline_interruptible(p) == -1) {
					if (!p->do_read_term)
						fprintf(stderr, "Error: syntax error, unterminated comment, %s:%u\n", get_loaded(p->m, load_filename(p->m)), p->comment_line);

					p->error = true;
					return p->srcptr = "";
				}

				p->did_getline = true;
				src = p->srcptr = p->save_line;
			}
		}
		 while (*src && p->is_comment);
	}
	 while (!done);

	return (char*)src;
}

// Where eat_space() would stop, for a look ahead: it is to pass the lines from p->srcptr on again, so they aren't counted yet

static char *peek_space(parser *p)
{
	char *src = eat_space(p);

	for (const char *s = p->srcptr; s < src; s++)
		p->line_num -= *s == '\n';

	return src;
}

static bool check_space_before_function(parser *p, int ch, const char *src)
{
	if (is_space_utf8(ch) && (SB_strcmp(p->token, ".") || p->is_quoted)) {
		p->srcptr = (char*)src;
		//src = eat_space(p);
		bool nl = false;

		while (is_blank_utf8(peek_char_utf8(src)))
			src += len_char_utf8(src);

		while (*src == '\n') {
			nl = true;
			src++;
		}

		while (is_blank_utf8(peek_char_utf8(src)))
			src += len_char_utf8(src);

		if ((!src || !*src) && !nl) {
			if (!p->do_read_term)
				fprintf(stderr, "Error: syntax error, incomplete statement, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

			p->error_desc = "incomplete_statement";
			p->error = true;
			return false;
		}

		if (!p->is_op && (*src == '(')) {
			if (!p->do_read_term)
				fprintf(stderr, "Error: syntax error, operator expected before parens, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

			p->error_desc = "operator_expected";
			p->error = true;
			return false;
		}
	}

	return true;
}

static bool contains_null(const char *src, size_t len)
{
	for (size_t i = 0; i < len; i++) {
		if (!*src++)
			return true;
	}

	return false;
}

const char *eat_continuation(const char* src)
{
	while ((src[0] == '\\') && (src[1] == '\n'))
		src += 2;

	return src;
}

static bool get_token_(parser *p, bool last_op, bool was_postfix)
{
	if (p->error || !p->srcptr || !*p->srcptr)
		return false;

	const char *src = p->srcptr;

	SB_free(p->token);		// not SB_init: that drops a buffer a long previous token grew
	release_token_value(p);
	p->v.tag = TAG_INTERNED;
	p->v.flags = 0;
	p->v.num_cells = 1;
	p->quote_char = 0;
	p->was_string = p->is_string = p->is_quoted = p->is_var = p->is_op = p->is_symbol = false;
	src = eat_space(p);

	if (!src || !*src) {
		p->srcptr = (char*)src;
		return false;
	}

	// Where a token would start there may be no character at all: an
	// ill-formed UTF-8 sequence is not text, so there is nothing here
	// for a syntax to be wrong about. It is reported as the same
	// representation error a character-level read of it gives (ISO
	// 13211-1 8.12.1.3 i), which is what lets read/1 meet a stream's
	// 0xff sentinel and say so (issue #1099).

	if (peek_char_utf8_strict(src) == UTF8_INVALID) {
		if (!p->do_read_term)
			fprintf(stderr, "Error: not a character, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

		p->error_desc = "character";
		p->error_type = "representation_error";
		p->error = true;
		p->srcptr = (char*)src + 1;	// past the byte, or every later read stops on it again
		return false;
	}

	// A - negates a numeral that is the next token, not one past a bar held back: `-`|1

	const bool neg = p->last_neg;
	p->last_neg = false;

	if (p->double_bar) {
		p->double_bar = false;
		p->is_op = true;
		SB_strcpy(p->token, DOUBLE_BAR);
		return true;
	}

	// A closing quote's lookahead for '||' (below) found a single '|'
	// instead. It cannot just leave that '|' unconsumed in the source
	// for this call to re-scan, because finding out took an eat_space()
	// that may have crossed a line - and with it, getline()'d over the
	// buffer the '|' lived in (issue #1134). So it is handed back as
	// its own token here instead, the way a genuine '||' already is
	// above, rather than by rewinding a pointer that may be stale.

	if (p->pending_bar) {
		p->pending_bar = false;
		p->is_op = true;
		SB_strcpy(p->token, "|");
		return true;
	}

	// Numbers...

	const char *tmpptr = src;

	if ((*src != '-') && parse_number(p, &src, neg)) {
		if (neg) p->cl->cidx--;

		// The number's text is gone when a digit group crossed a line: src is then in another buffer than tmpptr,
		// and src-tmpptr was any size. The value is in p->v; the token's text is only for messages.

		if (p->num_getline) {
			SB_strcpy(p->token, "0");
		} else if (p->q && !SB_try_strcatn(p->token, tmpptr, src-tmpptr)) {
			SB_free(p->token);
			(void)throw_error(p->q, p->q->st.instr, p->q->st.cur_ctx,
				"resource_error", "memory");
			return false;
		} else if (!p->q)
			SB_strcatn(p->token, tmpptr, src-tmpptr);

		p->srcptr = (char*)src;
		int ch = peek_char_utf8(src);

		if (!check_space_before_function(p, ch, src))
			return false;

		src = p->srcptr;
		ch = peek_char_utf8(src);

		if (ch == '(') {
			if (!p->do_read_term)
				fprintf(stderr, "Error: syntax error, parsing number, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

			p->error_desc = "number";
			p->error = true;
			return false;
		}

		return true;
	}

	// 0'<bad byte> said why already: read on, a ')' after it named it start_expected. So did running out of memory.
	// Other number errors read on.

	if (p->error && p->error_desc && (!strcmp(p->error_desc, "character") || !strcmp(p->error_desc, "memory"))) {
		p->srcptr = (char*)src;
		return false;
	}

	// Quoted...

	// A back quoted string is no term in ISO, so strict ISO refuses it

	if ((*src == '`') && p->flags.strict_iso) {
		if (!p->do_read_term)
			fprintf(stderr, "Error: syntax error, back quoted string, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

		p->error_desc = "back_quoted_string";
		p->error = true;
		p->srcptr = (char*)src + 1;
		return false;
	}

	if ((*src == '"') || (*src == '`') || (*src == '\'')) {
		p->quote_char = *src++;
		p->is_quoted = true;

		if ((p->quote_char == '"') && !p->flags.double_quote_atom) {
			p->is_string = true;
		}

		for (;;) {
			int ch = 0;

			for (; *src;) {
				// Quoted or not, an ill-formed byte is no character (issue #1099).

				if (not_a_character(src)) {
					if (!p->do_read_term)
						fprintf(stderr, "Error: not a character, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

					p->error_desc = "character";
					p->error_type = "representation_error";
					p->error = true;
					p->srcptr = (char*)past_quoted(src + 1, p->quote_char);
					return false;
				}

				if (!(ch = get_char_utf8(&src)))
					break;

				if (ch == '\n') {
					if (!p->do_read_term)
						fprintf(stderr, "Error: syntax error, unterminated quoted atom, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

					p->error_desc = "unterminated_quoted_atom";
					p->error = true;
					p->srcptr = (char*)src;
					return false;
				}

				if ((ch == p->quote_char) && (*src == ch)) {
					ch = *src++;
				} else if ((ch == p->quote_char) && (ch == '\'')) {
					p->quote_char = 0;
					break;
				} else if (ch == p->quote_char) {
					if (p->flags.double_quote_atom) {
						p->quote_char = 0;
						break;
					}

					// Check for double bar

					p->srcptr = (char*)src;
					src = eat_space(p);

					if (*src != '|') {
						p->quote_char = 0;
						break;
					}

					src++;
					p->srcptr = (char*)src;
					src = eat_space(p);

					if (*src != '|') {
						// Only a single '|', not '||': it belongs to
						// whatever follows the string, not to it. Both
						// eat_space() calls above may have crossed a
						// line and getline()'d a new one into the same
						// buffer, so the position before them can no
						// longer be trusted as a rewind target (issue
						// #1134) - hand the '|' back as its own token
						// on the next call instead (see p->pending_bar
						// at the top of this function).
						p->pending_bar = true;
						p->quote_char = 0;
						break;
					}

					src++;

					// Double bar

					p->srcptr = (char*)src;
					src = eat_space(p);

					if (*src != '"') {
						if ((src[0] == '[') && (src[1] == ']') && (src[2] != '(')) {
							p->quote_char = 0;
							p->is_string = true;
							src += 2;
							break;
						}

						p->double_bar = true;
						p->quote_char = 0;
						p->srcptr = (char*)src;
						break;
					}

					src++;
					continue;
				}

				if (ch < ' ') {
					if (!p->do_read_term)
						fprintf(stderr, "Error: syntax error, invalid quoted character, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

					p->error_desc = "invalid_quoted_character";
					p->error = true;
					p->srcptr = (char*)src;
					return false;
				}

				if ((ch == '\\') && p->flags.character_escapes) {
					int ch2 = *src;
					ch = get_escape(p, &src, &p->error, false);

					if (!p->error) {
						if (ch2 == '\n') {
							p->line_num++;
							continue;
						}
					} else {
						if (!p->do_read_term)
							fprintf(stderr, "Error: syntax error, illegal character escape <<%s>>, %s:%d\n", p->srcptr, get_loaded(p->m, load_filename(p->m)), p->line_num);

						p->error_desc = "illegal_character_escape";
						p->error = true;
						p->srcptr = (char*)src;
						return false;
					}
				}

				SB_putchar(p->token, ch);
			}

			bool closed = !p->quote_char;

			if (p->quote_char && (p->fp || p->strm)) {
				if (p->no_fp || getline_interruptible(p) == -1) {
					p->srcptr = "";

					if (!p->do_read_term)
						fprintf(stderr, "Error: syntax error, unterminated quoted atom, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

					p->error_desc = "unterminated_quoted_atom";
					p->error = true;
					return false;
				}

				src = p->srcptr = p->save_line;
				continue;
			}

			if (p->is_string && !p->flags.json && !SB_strlen(p->token)) {
				SB_strcpy(p->token, "[]");
				p->was_string = true;
				p->is_string = false;
				p->srcptr = (char*)src;
				return true;
			}

			if (!p->is_string
				&& SB_strcmp(p->token, "[")
				&& SB_strcmp(p->token, "(")
				&& SB_strcmp(p->token, "{")
				&& SB_strcmp(p->token, "]")
				&& SB_strcmp(p->token, ")")
				&& SB_strcmp(p->token, "}"))
			{
				if (SB_strlen(p->token) && contains_null(SB_cstr(p->token), SB_strlen(p->token))) {
					p->quote_char = -1;
				} else if (parser_search_op(p, SB_cstr(p->token), NULL, false)) {
					p->is_op = true;

					if (!SB_strcmp(p->token, ","))
						p->quote_char = -1;
				} else
					p->quote_char = -1;
			} else
				p->quote_char = -1;

			// The text ends at the closing quote, incomplete as an unquoted name there is, or with none. The text was not
			// passed over, so every later read found it again and the stream never reached its end.

			if (!src || !*src || !ch) {
				if (!p->do_read_term)
					fprintf(stderr, "Error: syntax error, %s, %s:%d\n", closed ? "incomplete" : "unterminated quoted atom", get_loaded(p->m, load_filename(p->m)), p->line_num);

				p->error_desc = closed ? "incomplete" : "unterminated_quoted_atom";
				p->error = true;
				p->srcptr = "";
				return false;
			}

			if (*src) {
				p->srcptr = (char*)src;
				ch = peek_char_utf8(src);

				if (!check_space_before_function(p, ch, src))
					return false;

				if (!p->is_string && !strcmp(SB_cstr(p->token), "-") && last_op && !was_postfix)
					p->last_neg = true;
			} else
				src = NULL;

			p->srcptr = (char*)src;
			return true;
		}
	}

	// Atoms (including variables)...

	int ch = peek_char_utf8(src);

	if (uni_isalpha(ch) || (ch == '_')) {
		while (uni_isidcont(ch) && !not_a_character(src)) {
			get_char_utf8(&src);
			SB_putchar(p->token, ch);
			ch = peek_char_utf8(src);
		}

		int ch_start = peek_char_utf8(SB_cstr(p->token));

		if ((!p->flags.var_prefix && !p->flags.json && uni_isupper(ch_start)) || (ch_start == '_')) {
			if (!p->is_number_chars) p->is_var = true;
		} else if (parser_search_op(p, SB_cstr(p->token), NULL, false)) {
			if (!p->is_number_chars) p->is_op = true;
		}

		p->srcptr = (char*)src;
		int ch = peek_char_utf8(src);

		if (!check_space_before_function(p, ch, src))
			return false;

		src = p->srcptr;
		return true;
	}

	// A digit other than 0-9, or a combining mark, can't start a name, as in SWI and Scryer: '١a' needs quotes

	if ((ch >= 0x80) && ((uni_class(ch) == UNI_DIGIT) || (uni_class(ch) == UNI_MARK))) {
		if (!p->do_read_term)
			fprintf(stderr, "Error: syntax error, unexpected character, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

		p->error_desc = "unexpected_char";
		p->error = true;
		p->srcptr = (char*)src;
		return false;
	}

	ch = get_char_utf8(&src);
	int next_ch = peek_char_utf8(src);
	p->srcptr = (char*)src;

	if ((ch == '(') || (ch == '[') || (ch == '{') || (ch == ',')
		|| (ch == '}') || (ch == ']') || (ch == ')')) {
		src = eat_space(p);

		if (!src || !*src) {
			SB_putchar(p->token, ch);
			p->is_op = parser_search_op(p, SB_cstr(p->token), NULL, false);
			p->srcptr = (char*)src;
			return true;
		}

		next_ch = peek_char_utf8(src);

		if (is_matching_pair(ch, next_ch, '[',']')) {
			SB_strcpy(p->token, "[]");
			get_char_utf8(&src);
			p->srcptr = (char*)src;
			int ch = peek_char_utf8(src);

			if (!check_space_before_function(p, ch, src))
				return false;

			src = p->srcptr;
			return true;
		}

		if (is_matching_pair(ch, next_ch, '{','}')) {
			SB_strcpy(p->token, "{}");
			get_char_utf8(&src);
			p->srcptr = (char*)src;
			return true;
		}
	} else
		next_ch = peek_char_utf8(src);

	// Symbols...

	if (is_matching_pair(ch, next_ch, ')','(') ||
		is_matching_pair(ch, next_ch, ']','(') ||
		is_matching_pair(ch, next_ch, '}','(') ||
		is_matching_pair(ch, next_ch, '}','(')) {
		if (!p->do_read_term)
			fprintf(stderr, "Error: syntax error, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

		p->error_desc = "operator_expected";
		p->error = true;
		p->srcptr = (char*)src;
		return false;
	}

	p->is_symbol = true;

	do {
		SB_putchar(p->token, ch);

		if (((ch < 256) && strchr(g_solo, ch)) || is_space_utf8(ch))
			break;

		int ch_next = peek_char_utf8(src);

		if (ch_next == '%')
			break;

		// An ill-formed byte is no character, so it cannot extend a
		// symbol token: leave it for the checks that report it (#1099).

		if (peek_char_utf8_strict(src) == UTF8_INVALID)
			break;

		if (p->flags.json && (ch_next == '-'))
			break;

		ch = ch_next;

		if (((ch < 256) && strchr(g_solo, ch)) || is_space_utf8(ch) || uni_isalnum(ch) || (ch == '_'))
			break;

		ch = get_char_utf8(&src);
	}
	 while (ch);

	p->is_op = parser_search_op(p, SB_cstr(p->token), NULL, false);
	p->srcptr = (char*)src;
	ch = peek_char_utf8(src);

	if (!p->is_op && !check_space_before_function(p, ch, p->srcptr))
		return false;

	if (*src) {
		while (is_space_utf8(peek_char_utf8(src)))
			src += len_char_utf8(src);
	}

	ch = peek_char_utf8(src);

	if (SB_strcmp(p->token, "(") && !check_space_before_function(p, ch, p->srcptr))
		return false;

	if (!SB_strcmp(p->token, ".") && ch == '|')
		p->quote_char = '\'';

	if (!strcmp(SB_cstr(p->token), "-") && last_op && !was_postfix)
		p->last_neg = true;

	return true;
}

bool get_token(parser *p, bool last_op, bool was_postfix)
{
	bool ok = get_token_(p, last_op, was_postfix);

	if (!SB_oom(p->token))
		return ok;

	SB_free(p->token);
	return p->error ? ok : parser_oom(p, "parsing token");
}

static bool process_term(parser *p, cell *p1)
{
	if (conditionals(p, p1))
		return true;

	if (p->load && p->load->ifs_blocked[p->load->if_depth])
		return true;

	if (quads(p, p1))
		return true;

	// A directive that the loader has fully handled needs no clause in
	// the database. The exception is initialization/1, which returns
	// false here so that it is stored as '$directive'(Id, G)
	// for the end-of-load runner to retract and call; plain clauses
	// return false too, and are stored as themselves.

	directives(p, p1);

	if (p->error)
		return false;

	bool consulting = true;

	cell *h = get_head(p1);

	if (is_var(h)) {
		if (!p->do_read_term)
			printf("Error: instantiation error, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

		p->error_desc = "instantiation_error";
		p->error = true;
		return false;
	} else if (is_number(h)) {
		if (!p->do_read_term)
			printf("Error: type error, callable, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

		p->error_desc = "type_error";
		p->error = true;
		return false;
	}

	if (is_cstring(h)) {
		pl_idx off = intern_text(p->pl, h);
		if (off == ERR_IDX) {
			p->error = true;
			return false;
		}

		unshare_cell(h);
		h->tag = TAG_INTERNED;
		h->val_off = off;
		h->flags = 0;
		set_arity(h, 0);
	}

	module *lm = lock_clause_module(p->m, p->mid, p1);
	rule *r = lm ? clause_to_db(p->m, lm, p->cl->num_vars, p1, consulting, false) : NULL;

	if (r) {
		r->line_num_start = p->line_num_start;
		r->line_num_end = p->line_num;
	}

	if (lm)
		prolog_unlock_mod(p->pl, lm);

	if (!r) {
		if ((!p->do_read_term) && 0)
			printf("Error: assertion failed '%s', %s:%d\n", SB_cstr(p->token), get_loaded(p->m, load_filename(p->m)), p->line_num);

		p->error = true;
		return false;
	}

	p->line_num_start = 0;
	return true;
}

// depth: how many list results this one is nested in (see term_expansion())

static bool expand_term(parser *p, cell *c, unsigned depth)
{
	PROLOG_LIST_HANDLER(c);
	bool tail = false;

	while (is_iso_list(c)) {
		cell *h = PROLOG_LIST_HEAD(c);
		parser *p2 = parser_create(p->m);
		check_error(p2);
		p2->load = p->load;
		TPL_free(p2->cl);
		p2->cl = TPL_calloc(1, sizeof(clause) + (sizeof(cell)*h->num_cells+1));
		check_error(p2->cl, parser_destroy(p2));
		dup_cells(p2->cl->cells, h, h->num_cells);
		p2->cl->num_allocated_cells = h->num_cells;
		p2->cl->cidx = h->num_cells;
		p2->cl->num_vars = p->cl->num_vars;

		bool ok = term_expansion(p2);

		if (ok && is_iso_list(p2->cl->cells) && (depth + 1 >= MAX_TERM_EXPANSION_DEPTH))
			ok = term_expansion_limit(p2);

		if (!ok) {
			p->error_desc = p2->error_desc;
			p->error = true;
			parser_destroy(p2);
			return false;
		}

		if (is_iso_list(p2->cl->cells)) {
			if (!expand_term(p2, p2->cl->cells, depth + 1)) {
				p->error_desc = p2->error_desc;
				p->error = p2->error;
				parser_destroy(p2);
				return false;
			}
		} else {
			cell *c2 = p2->cl->cells;

			// A --> among the terms the hook returned, which never
			// met tokenize()'s translation branch (issue #1142).
			// dcg_expand_clause() emits fresh vars named but unnumbered
			// and zeroes num_vars, so the assign_vars() after it is not
			// optional (see new_var() in bif_dcgs.c); the other two
			// finish a clause built here rather than tokenized.

			if (is_interned(c2) && (c2->val_off == g_dcg_s)
				&& (get_arity(c2) == 2)) {
				if (!dcg_expand_clause(p2)) {
					parser_destroy(p2);
					return false;
				}

				assign_vars(p2, 0, false);

				if (p2->error) {
					parser_destroy(p2);
					return false;
				}

				process_clause(p2->m, p2->cl);
				term_to_body(p2);

				if (p2->error) {
					report_expansion_error(p2);
					p->error = true;
					parser_destroy(p2);
					return false;
				}

				c2 = p2->cl->cells;
			}

			if (!process_term(p2, c2)) {
				parser_destroy(p2);
				return false;
			}

			if (p2->already_loaded_error) {
				parser_destroy(p2);
				return false;
			}
		}

		parser_destroy(p2);
		c = PROLOG_LIST_TAIL(c);

		if (is_nil(c) || is_var(c))
			tail = true;
	}

	if (!tail && !process_term(p, c)) {
		p->error = true;
		return false;
	}

	return true;
}

// What tokenize_() carries from token to token, stacked while a nested term is read

typedef struct {
	pl_idx arg_idx, save_idx;
	unsigned arity;
	int entered;
	bool is_arg_processing, is_consing, last_prefix, last_postfix, prev_operator, this_operator;
} tok_state;

typedef struct tok_frame_ tok_frame;

struct tok_frame_ {
	tok_state st;
	char kind;							// '(' grouping, 'f' arguments, '[' list, '{' braces
	bool was_consing;
};

static tok_state tok_start(parser *p, int entered, bool is_arg_processing, bool is_consing)
{
	return (tok_state){.arg_idx = p->cl->cidx, .arity = 1, .entered = entered,
		.is_arg_processing = is_arg_processing, .is_consing = is_consing};
}

static bool push_parse_frame(parser *p, const tok_frame *f)
{
	if (p->frames_cnt == p->frames_max) {
		unsigned max = p->frames_max ? p->frames_max * 2 : 16;
		tok_frame *frames = TPL_realloc(p->frames, sizeof(tok_frame) * max);

		if (!frames)
			return parser_oom(p, "parsing term");

		p->frames = frames;
		p->frames_max = max;
	}

	p->frames[p->frames_cnt++] = *f;
	return true;
}

// Set a functor's arity and size once its args are read

static bool finish_functor(parser *p, pl_idx save_idx, unsigned tmp_arity)
{
	// Under empty_args, f() reads as '()'(f), as SWI and XSB spell a zero-argument call

	if ((tmp_arity == 1) && p->flags.empty_args && p->last_empty_arglist) {
		cell *arg = make_a_cell(p);

		if (!arg)
			return false;

		cell *c = p->cl->cells + save_idx;	// may have moved
		*arg = *c;
		arg->num_cells = 1;
		arg->priority = 0;
		SET_OP(arg, 0);
		set_arity(arg, 0);
		c->tag = TAG_INTERNED;
		c->flags = 0;
		c->priority = 0;
		SET_OP(c, 0);
		c->val_off = new_atom(p->pl, "()");
		tmp_arity = 1;
	}

	cell *c = p->cl->cells + save_idx;

	if (is_cstring(c)) {
		pl_idx off = intern_text(p->pl, c);

		if (off == ERR_IDX) {
			p->error = true;
			return false;
		}

		unshare_cell(c);
		c->tag = TAG_INTERNED;
		c->flags = 0;
		c->match = NULL;
		c->val_off = off;
	}

	set_arity(c, tmp_arity);
	c->num_cells = p->cl->cidx - save_idx;
	return true;
}

// What a list does on closing whether or not there was an error

static void close_frame(parser *p, const tok_frame *f)
{
	if (f->kind != '[')
		return;

	if (!p->was_consing)
		make_interned(p, g_nil_s);

	p->start_term = p->last_close = false;
	p->was_consing = f->was_consing;
}

static bool finish_frame(parser *p, const tok_frame *f, unsigned tmp_arity)
{
	if (f->kind == 'f')
		return finish_functor(p, f->st.save_idx, tmp_arity);

	if (f->kind == '(')
		return true;

	cell *c = p->cl->cells + f->st.save_idx;
	c->num_cells = p->cl->cidx - f->st.save_idx;

	if (f->kind == '{')
		return true;

	fix_list(c);

	// Each element has to reduce to one term, or what is left over is taken for the tail

	const cell *tail = c;

	while (is_iso_list(tail))
		tail = tail + 1 + (tail + 1)->num_cells;

	if ((tail + tail->num_cells) != (p->cl->cells + p->cl->cidx)) {
		if (!p->do_read_term)
			fprintf(stderr, "Error: syntax error, operator expected, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

		p->error_desc = "operator_expected";
		p->error = true;
		return false;
	}

	return true;
}

static unsigned tokenize_(parser *p, bool is_arg_processing, bool is_consing, unsigned base)
{
	tok_state st = tok_start(p, p->entered, is_arg_processing, is_consing);
	bool last_op = true, is_func = false, last_num = false, last_bar = false;
	bool closed = false;

next_token:
	while (get_token(p, last_op, st.last_postfix)) {
		st.prev_operator = st.this_operator;
		st.this_operator = false;

		// Functional notation needs the ( straight after the name, so look before any layout or comment is skipped

		const bool paren_next = p->srcptr && (*p->srcptr == '(') && !p->pending_bar && !p->double_bar;	// a bar held back comes first

		if (p->error && !p->do_read_term)
			break;

		if (p->was_partial) {
			p->was_partial = false;
			last_op = false;
			continue;
		}

#if 0
		int ch = peek_char_utf8(SB_cstr(p->token));
		fprintf(stderr,
			"Debug: '%s' (%d) line_num=%d, symbol=%d, quoted=%d, tag=%u, op=%d, lastop=%d, string=%d\n",
			SB_cstr(p->token), ch, p->line_num, p->is_symbol, p->quote_char, p->v.tag, p->is_op, last_op, p->is_string);
#endif

		if (!p->quote_char && !p->is_quoted	// a quoted '.' is never the end token, operator or not
			&& !SB_strcmp(p->token, ".")
			&& (*p->srcptr != ',')
			&& (*p->srcptr != '(')
			&& (*p->srcptr != ')')
			&& (*p->srcptr != ']')
			&& (*p->srcptr != '}')
			&& !is_ascii_alnum(*p->srcptr)
			&& (((unsigned char)*p->srcptr < 0x80) || not_a_character(p->srcptr) || is_space_utf8(peek_char_utf8(p->srcptr)))
			&& (*p->srcptr != '_')
			) {

			// The character after the end token has to be looked at to
			// confirm it (6.4.8), and there may be no character there
			// at all: an ill-formed byte is the representation error a
			// character-level read of it gives, not a syntax error
			// (issue #1099).

			if (peek_char_utf8_strict(p->srcptr) == UTF8_INVALID) {
				if (!p->do_read_term)
					fprintf(stderr, "Error: not a character, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

				p->error_desc = "character";
				p->error_type = "representation_error";
				p->error = true;
				return 0;
			}

			if (p->nesting_parens || p->nesting_brackets || p->nesting_braces) {
				if (!p->do_read_term)
					printf("Error: syntax error, mismatched parens/brackets/braces, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

				p->error_desc = "mismatched_parens_or_brackets_or_braces";
				p->error = true;
				p->nesting_parens = p->nesting_brackets = p->nesting_braces = 0;
			}

			if (!p->cl->cidx) {
				if (!p->do_read_term)
					fprintf(stderr, "Error: syntax error, incomplete statement, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

				p->error_desc = "incomplete_statement";
				p->error = true;
				return 0;
			}

			if (analyze(p, 0)) {
				if (p->cl->cells->num_cells < p->cl->cidx) {
					if (!p->do_read_term)
						printf("Error: syntax error, operator expected unfinished input '%s', %s:%d\n", SB_cstr(p->token), get_loaded(p->m, load_filename(p->m)), p->line_num);

					p->error_desc = "operator_expected";
					p->error = true;
					return 0;
				}

				// DCG translation happens HERE, ahead of assign_vars(),
				// so the translated clause goes through the ENTIRE
				// pipeline exactly as a hand-written one would.
				//
				// This is not a free choice. goal_expansion() prints a
				// goal and re-parses it, carrying variable identity
				// across that boundary by NAME through the inherited
				// vartab (p2->vartab = p->vartab, reuse = true). Fresh
				// variables invented after assign_vars() have no vartab
				// entry, so that re-parse hands them new slots and the
				// S0/S threading is silently lost. Letting assign_vars()
				// see them is what registers the names.

				if ((p->is_consulting || p->expand_dcg) && !p->skip && !p->internal
					&& is_interned(p->cl->cells)
					&& (p->cl->cells->val_off == g_dcg_s)
					&& (get_arity(p->cl->cells) == 2)) {
					// expand_dcg is the re-parse of a term_expansion/2
					// result (issue #1142). A --> the hook emitted has
					// already sailed past this branch as whatever the
					// hook was given, so it is translated on the way
					// back in - still ahead of assign_vars(), the order
					// dcg_expand_clause() requires. We used to assert
					// it raw as a fact for '-->'/2.
					//
					// Still true, and the reason the hook cannot simply
					// move ahead of translation: term_expansion()
					// produces a fully processed clause via its own
					// print-and-reparse, so it cannot move ahead of
					// assign_vars(), and translation cannot move after
					// it without losing the variable registration that
					// goal_expansion depends on (see §10 of
					// docs/native-dcg-design.md). So a --> term written
					// in the source still never reaches the hook.
					//
					// Note also that tabled DCG rules work *because*
					// the rename in library/tabling.pl's
					// user:term_expansion runs after translation.

					dcg_expand_clause(p);

					if (p->error) return 0;
				}

				assign_vars(p, p->read_term_slots, false);

				if (p->error) return 0;

				if (p->is_consulting && !p->skip && check_body_callable(p->cl->cells)) {
					if (!p->do_read_term)
						printf("Error: type error, not callable, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

					p->error_desc = "callable";
					p->error = true;
					return 0;
				}


				process_clause(p->m, p->cl);

				if (!p->one_shot /*|| p->is_command*/)
					term_to_body(p);

				if (p->error) {
					report_expansion_error(p);
					return 0;
				}

				if (p->is_consulting && !p->skip) {
					if (!term_expansion(p)) {
						if (!strcmp(p->error_desc ? p->error_desc : "", "term_expansion_limit"))
							report_expansion_error(p);

						return 0;
					}

					// A hook that raised has had its error reported, and as in SWI the term is dropped. It was
					// loaded as it was, so a bad ':- table Spec' then ran as an undefined table/1 goal as well.

					if (p->expansion_raised) {
						p->expansion_raised = false;

						if (load_ran_out(p))
							return 0;

						p->end_of_term = true;
						last_op = true;
						last_num = false;
						p->cl->cidx = 0;
						continue;
					}

					cell *p1 = p->cl->cells;

					if (!get_arity(p1) && !strcmp(C_STR(p, p1), "begin_of_file")) {
						p->end_of_term = true;
						last_op = true;
						last_num = false;
						p->cl->cidx = 0;
						continue;
					}

					if (!get_arity(p1) && !strcmp(C_STR(p, p1), "end_of_file")) {
						p->end_of_term = true;
						p->end_of_file = true;

						if (p->load) {
							if (p->load->quad_query && !p->load->quad_recorded)
								fprintf(stderr, "Warning: quad query without answer description, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->load->quad_line_num);

							quad_reset(p->load);
						}

						process_module(p->m);
						return 0;
					}
				}

				if (p->is_consulting && !p->skip) {
					cell *c = p->cl->cells;

					if (!expand_term(p, c, 0)) {
						if (!strcmp(p->error_desc ? p->error_desc : "", "term_expansion_limit"))
							report_expansion_error(p);

						return 0;
					}

					if (p->already_loaded_error)
						return 0;

					p->cl->cidx = 0;
				}

				if (load_ran_out(p))
					return 0;
			}

			p->end_of_term = true;
			last_op = true;

			if (p->interactive)
				p->fp = NULL;

			if (p->one_shot)
				break;

			last_num = false;
			continue;
		}

		if (!p->line_num_start)
			p->line_num_start = p->line_num;

		p->end_of_term = false;

		if (!p->quote_char && !last_op &&
			(!SB_strcmp(p->token, "[") || !SB_strcmp(p->token, "{"))) {
			if (!p->do_read_term)
				fprintf(stderr, "Error: syntax error, needs operator '%s', %s:%d\n", SB_cstr(p->token), get_loaded(p->m, load_filename(p->m)), p->line_num);

			p->error_desc = "needs_operator";
			p->error = true;
			break;
		}

		if (!p->quote_char && p->last_close && !SB_strcmp(p->token, "(")) {
			if (!p->do_read_term)
				fprintf(stderr, "Error: syntax error, needs operator '%s', %s:%d\n", SB_cstr(p->token), get_loaded(p->m, load_filename(p->m)), p->line_num);

			p->error_desc = "needs_operator";
			p->error = true;
			break;
		}

		// Stack the enclosing state rather than recurse, so nesting depth is bounded by memory

		char kind = 0;

		if (!p->quote_char && !SB_strcmp(p->token, "[")) {
			st.save_idx = p->cl->cidx;
			cell *c = make_interned(p, g_dot_s);

			if (!c)
				break;

			set_arity(c, 2);
			p->nesting_brackets++;
			kind = '[';
		} else if (!p->quote_char && !SB_strcmp(p->token, "{")) {
			st.save_idx = p->cl->cidx;
			cell *c = make_interned(p, g_braces_s);

			if (!c)
				break;

			set_arity(c, 1);
			p->nesting_braces++;
			kind = '{';
		} else if (!p->quote_char && !SB_strcmp(p->token, "(")) {
			p->nesting_parens++;
			kind = is_func ? 'f' : '(';
		}

		if (kind) {
			if (!push_parse_frame(p, &(tok_frame){.st = st, .kind = kind, .was_consing = p->was_consing}))
				break;

			if (kind == '[')
				p->was_consing = false;

			p->start_term = true;
			p->entered = (kind == 'f') ? '(' : kind;
			st = tok_start(p, p->entered, (kind == 'f') || (kind == '['), kind == '[');
			last_op = true;
			is_func = last_num = last_bar = false;
			continue;
		}

		if (!p->quote_char && !st.is_arg_processing && !st.is_consing && last_op && !st.last_postfix && !SB_strcmp(p->token, ",")) {
			if (!p->do_read_term)
				fprintf(stderr, "Error: syntax error, quotes needed around operator '%s', %s:%d\n", SB_cstr(p->token), get_loaded(p->m, load_filename(p->m)), p->line_num);

			p->error_desc = "quotes_needed";
			p->error = true;
			break;
		}

		if (!p->quote_char && st.is_arg_processing && !st.is_consing && p->is_op /*&& last_op*/
			&& SB_strcmp(p->token, "|")
 			&& SB_strcmp(p->token, ",")
 			) {
			unsigned priority = parser_search_op(p, SB_cstr(p->token), NULL, false);

			if (!last_op && (priority > 999)) {
				if (!p->do_read_term)
					fprintf(stderr, "Error: syntax error, parens needed around operator '%s', %s:%d\n", SB_cstr(p->token), get_loaded(p->m, load_filename(p->m)), p->line_num);

				p->error_desc = "parens_needed";
				p->error = true;
				break;
			}
		}

		if (!p->quote_char && st.is_consing && !SB_strcmp(p->token, ",")) {
			if ((st.arg_idx == p->cl->cidx) || !p->cl->cidx) {
				if (!p->do_read_term)
					fprintf(stderr, "Error: syntax error, missing arg '%s', %s:%d\n", p->save_line?p->save_line:"", get_loaded(p->m, load_filename(p->m)), p->line_num);

				p->error_desc = "args";
				p->error = true;
				break;
			}

			if ((*p->srcptr == ',') && !p->flags.double_quote_codes) {
				if (!p->do_read_term)
					fprintf(stderr, "Error: syntax error, missing element '%s', %s:%d\n", p->save_line?p->save_line:"", get_loaded(p->m, load_filename(p->m)), p->line_num);

				p->error_desc = "missing_element";
				p->error = true;
				break;
			}

			// A postfix operator completes its operand, so a comma may follow it

			if (p->was_consing || (last_op && !st.last_postfix)) {
				if (!p->do_read_term)
					fprintf(stderr, "Error: syntax error, parsing list '%s', %s:%d\n", p->save_line?p->save_line:"", get_loaded(p->m, load_filename(p->m)), p->line_num);

				p->error_desc = "list";
				p->error = true;
				break;
			}

			// Reduce each element as it ends, or reduce() rescans the whole list per operator

			if (!analyze(p, st.arg_idx))
				break;

			cell *c = make_interned(p, g_dot_s);

			if (!c)
				break;

			set_arity(c, 2);
			st.arg_idx = p->cl->cidx;
			p->start_term = last_op = true;
			st.last_postfix = false;	// a - starting the next element is prefix: [a xf,-b]
			st.last_prefix = false;		// nor did the last element's prefix op come just before: [-, :-]
			last_num = false;
			p->last_close = false;
			continue;
		}

		// A quoted bar is an atom, [1+'|'(2)], and only a bare one ends the elements

		if (!p->quote_char &&
			((st.is_arg_processing && !SB_strcmp(p->token, ",")) ||
			(st.is_consing && !p->was_consing && !p->start_term
				&& (!SB_strcmp(p->token, ",") || (!p->is_quoted && !SB_strcmp(p->token, "|"))))
			)) {
			if ((st.arg_idx == p->cl->cidx) || !p->cl->cidx) {
				if (!p->do_read_term)
					fprintf(stderr, "Error: syntax error, missing arg '%s', %s:%d\n", p->save_line?p->save_line:"", get_loaded(p->m, load_filename(p->m)), p->line_num);

				p->error_desc = "args";
				p->error = true;
				break;
			}

			if (!(st.is_consing ? analyze(p, st.arg_idx) : analyze_one(p, st.arg_idx)))
				break;

			st.arg_idx = p->cl->cidx;

			if (*p->srcptr == ',') {
				if (!p->do_read_term)
					fprintf(stderr, "Error: syntax error, missing arg '%s', %s:%d\n", p->save_line?p->save_line:"", get_loaded(p->m, load_filename(p->m)), p->line_num);

				p->error_desc = "args";
				p->error = true;
				break;
			}

			if (st.is_arg_processing)
				st.arity++;

			if (st.is_consing && !SB_strcmp(p->token, "|")) {
				p->was_consing = last_bar = true;
				//st.is_consing = false;
			}

			p->last_close = false;
			last_op = true;
			st.last_postfix = false;	// as above: f(a xf,-b), [a xf|-1]
			st.last_prefix = false;		// as above: f(-, :-) read :- as an operand of the -
			last_num = false;
			continue;
		}

		if (!p->is_quoted /*&& st.is_consing*/ && (p->start_term || (last_op && !st.last_postfix)) && !SB_strcmp(p->token, "|")) {
			if (!p->do_read_term)
				fprintf(stderr, "Error: syntax error, parsing '%s', %s:%d\n", p->save_line?p->save_line:"", get_loaded(p->m, load_filename(p->m)), p->line_num);

			p->error_desc = "list";
			p->error = true;
			break;
		}

		if (!p->is_quoted && p->was_consing && st.is_consing && !SB_strcmp(p->token, "|")) {
			if (!p->do_read_term)
				fprintf(stderr, "Error: syntax error, parsing list '%s', %s:%d\n", p->save_line?p->save_line:"", get_loaded(p->m, load_filename(p->m)), p->line_num);

			p->error_desc = "list";
			p->error = true;
			break;
		}

		if (!p->is_quoted && p->was_consing && last_bar && !SB_strcmp(p->token, "]")) {
			if (!p->do_read_term)
				fprintf(stderr, "Error: syntax error, parsing list '%s', %s:%d\n", p->save_line?p->save_line:"", get_loaded(p->m, load_filename(p->m)), p->line_num);

			p->error_desc = "list";
			p->error = true;
			break;
		}

		// f() under the empty_args flag: an empty argument list is
		// allowed for a functor, and only for a functor. Bare () stays a
		// syntax error, as do [] spelled this way and {}.

		bool empty_arglist = st.is_arg_processing && p->flags.empty_args
			&& !p->quote_char && !SB_strcmp(p->token, ")");

		if (!p->quote_char && p->start_term && !empty_arglist &&
			(!SB_strcmp(p->token, "]") || !SB_strcmp(p->token, ")") || !SB_strcmp(p->token, "}"))) {
			if (!p->do_read_term)
				fprintf(stderr, "Error: syntax error, start of rule expected, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

			p->error_desc = "start_expected";
			p->error = true;
			break;
		}

		if (!p->quote_char && !SB_strcmp(p->token, ")")) {
			if ((st.arg_idx == p->cl->cidx) && !empty_arglist) {
				if (!p->do_read_term)
					fprintf(stderr, "Error: syntax error, missing arg '%s', %s:%d\n", p->save_line?p->save_line:"", get_loaded(p->m, load_filename(p->m)), p->line_num);

				p->error_desc = "args";
				p->error = true;
				break;
			}

			if (st.entered != '(') {
				if (!p->do_read_term)
					printf("Error: syntax error, mismatched parens/brackets/braces, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

				p->error_desc = "mismatched_parens_or_brackets_or_braces";
				p->error = true;
				p->nesting_parens = p->nesting_brackets = p->nesting_braces = 0;
			}

			p->last_close = true;
			p->last_empty_arglist = (st.arg_idx == p->cl->cidx);
			p->nesting_parens--;
			last_op = false;
			analyze_one(p, st.arg_idx);
			closed = true;
			break;
		}

		if (!p->quote_char && !SB_strcmp(p->token, "]")) {
			if (st.arg_idx == p->cl->cidx) {
				if (!p->do_read_term)
					fprintf(stderr, "Error: syntax error, missing arg '%s', %s:%d\n", p->save_line?p->save_line:"", get_loaded(p->m, load_filename(p->m)), p->line_num);

				p->error_desc = "args";
				p->error = true;
				break;
			}

			if (st.entered != '[') {
				if (!p->do_read_term)
					printf("Error: syntax error, mismatched parens/brackets/braces, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

				p->error_desc = "mismatched_parens_or_brackets_or_braces";
				p->error = true;
				p->nesting_parens = p->nesting_brackets = p->nesting_braces = 0;
			}

			p->last_close = true;
			p->nesting_brackets--;
			last_op = false;
			analyze(p, st.arg_idx);
			closed = true;
			break;
		}

		if (!p->quote_char && !SB_strcmp(p->token, "}")) {
			if (st.arg_idx == p->cl->cidx) {
				if (!p->do_read_term)
					fprintf(stderr, "Error: syntax error, missing arg '%s', %s:%d\n", p->save_line?p->save_line:"", get_loaded(p->m, load_filename(p->m)), p->line_num);

				p->error_desc = "args";
				p->error = true;
				break;
			}

			if (st.entered != '{') {
				if (!p->do_read_term)
					fprintf(stderr, "Error: syntax error, mismatched parens/brackets/braces, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

				p->error_desc = "mismatched_parens_or_brackets_or_braces";
				p->error = true;
				p->nesting_parens = p->nesting_brackets = p->nesting_braces = 0;
			}

			p->last_close = true;
			p->nesting_braces--;
			last_op = false;
			analyze_one(p, st.arg_idx);
			closed = true;
			break;
		}

		p->last_close = false;

		if (p->is_var && paren_next) {
			if (!p->do_read_term)
				fprintf(stderr, "Error: syntax error, var as functor, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

			p->error_desc = "variable_cannot_be_functor";
			p->error = true;
			break;
		}

		unsigned specifier = 0;
		int priority = 0;

		if (is_interned(&p->v)) {
			char *s = peek_space(p);

			if (!s || !*s) {
				if (!p->do_read_term)
					fprintf(stderr, "Error: syntax error, incomplete, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

				p->error_desc = "incomplete";
				p->error = true;
				break;
			}

#if 0
			int nextch = *s;
			bool noneg = (!SB_strcmp(p->token, "-") || !SB_strcmp(p->token, "+")) && (nextch == '='); // Hack

			if (noneg && !p->is_string) {
				if (!p->do_read_term)
					fprintf(stderr, "Error: syntax error, incomplete, needs parenthesis, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

				p->error_desc = "incomplete";
				p->error = true;
				break;
			}
#endif

			// A postfix operator completes an operand, so what follows it is read as infix where it can be

			priority = parser_search_op(p, SB_cstr(p->token), &specifier, last_op && !st.last_postfix);
		}

		const int op_priority = priority;

		// A - before a numeral negates it, whether or not - is a prefix operator

		bool neg_numeral = false;

		if (p->last_neg && !p->is_string && !SB_strcmp(p->token, "-")) {
			char *s = peek_space(p);
			neg_numeral = s && isdigit((unsigned char)*s);
		}

		if (!SB_strcmp(p->token, "!") &&
			((*p->srcptr == ')') || (*p->srcptr == ';') || (*p->srcptr == ',') || (*p->srcptr == '.')))
			p->quote_char = 1;

		if (p->quote_char && last_op) {
			specifier = 0;
			priority = 0;
		}

		if (priority && (last_op || last_bar)
			&& !IS_POSTFIX(specifier)) {
			char *s = peek_space(p);

			if (!s || !*s) {
				if (!p->do_read_term)
					fprintf(stderr, "Error: syntax error, incomplete, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);

				p->error_desc = "error_incomplete";
				p->error = true;
				break;
			}

			int nextch = *s;

			if (IS_PREFIX(specifier) && p->is_symbol && st.last_prefix)
				;
			else if ((nextch == ',')
				|| ((nextch == ';') && (s[1] != '('))	// ;( is a functor: \+ ;(a,b) read as ;(\+, (a,b))
				|| (nextch == ')')
				|| (nextch == '|')
				|| (nextch == ']')
				|| (nextch == '}')
			) {
				if ((SB_strcmp(p->token, "-") && SB_strcmp(p->token, "+")) || st.is_consing) {
					specifier = 0;
					priority = 0;
				}
			}
		}

		if (priority && IS_POSTFIX(specifier) && st.is_arg_processing && last_op && !st.last_postfix) {
			specifier = 0;
			priority = 0;
		}

		if (priority && IS_INFIX(specifier) && last_op && !st.last_postfix) {
			specifier = 0;
			priority = 0;
		}

		// An operator before '(' is a functor, unless it follows a postfix operator, which completed an operand

		if (last_op && !st.last_postfix && priority && paren_next) {
			p->v.tag = TAG_INTERNED;
			specifier = 0;
			priority = 0;
			p->quote_char = 0;
		}

		is_func = last_op && is_interned(&p->v) && !specifier && !last_num && paren_next;

		// Under strict_iso an operator taken as an atom, quoted or not, must stand alone, as an argument or between brackets

		if (p->flags.strict_iso && op_priority && !priority && !is_func && !p->is_string && !neg_numeral) {
			char *s = peek_space(p);
			int nextch = s ? *s : 0;

			if (st.prev_operator || ((nextch != ',') && (nextch != ')') && (nextch != ']') && (nextch != '|') && (nextch != '}'))) {
				if (!p->do_read_term)
					fprintf(stderr, "Error: syntax error, parens needed around operator '%s', %s:%d\n", SB_cstr(p->token), get_loaded(p->m, load_filename(p->m)), p->line_num);

				p->error_desc = "parens_needed";
				p->error = true;
				break;
			}
		}

		if (!is_func && last_op && (st.is_arg_processing && priority >= 1200) && !p->is_quoted) {
			if (!p->do_read_term)
				fprintf(stderr, "Error: syntax error, parens needed around operator '%s', %s:%d\n", SB_cstr(p->token), get_loaded(p->m, load_filename(p->m)), p->line_num);

			p->error_desc = "parens_needed";
			p->error = true;
			break;
		}

		if ((p->was_string || p->is_string) && is_func) {
			if (!p->do_read_term)
				fprintf(stderr, "Error: syntax error, near \"%s\", expected atom, %s:%d\n", SB_cstr(p->token), get_loaded(p->m, load_filename(p->m)), p->line_num);

			p->error_desc = "expected_atom";
			p->error = true;
			break;
		}

		if (is_func) {
			p->is_op = false;
			specifier = 0;
			st.save_idx = p->cl->cidx;
		}

		if (!p->is_op && !is_func && last_op && st.last_postfix && 0) {
			if (!p->do_read_term)
				fprintf(stderr, "Error: syntax error, near '%s', operator expected postfix '%s', %s:%d\n", SB_cstr(p->token), p->save_line?p->save_line:"", get_loaded(p->m, load_filename(p->m)), p->line_num);

			p->error_desc = "operator_expected";
			p->error = true;
			break;
		}

		if (st.is_consing && IS_INFIX(specifier) && (priority >= 1000)) {
			if (!p->do_read_term)
				fprintf(stderr, "Error: syntax error, near '%s', expected, %s:%d\n", SB_cstr(p->token), get_loaded(p->m, load_filename(p->m)), p->line_num);

			p->error_desc = "operator_expected";
			p->error = true;
			break;
		}

		if ((!p->is_op || IS_PREFIX(specifier)) && !is_func && !last_op) {
			if (!p->do_read_term)
				fprintf(stderr, "Error: syntax error, near '%s', operator expected, %s:%d\n", SB_cstr(p->token), get_loaded(p->m, load_filename(p->m)), p->line_num);

			p->error_desc = "operator_expected";
			p->error = true;
			break;
		}

		last_op = (SB_strcmp(p->token, ")") && priority) || neg_numeral;
		st.last_postfix = IS_POSTFIX(specifier);
		st.last_prefix = last_op && IS_PREFIX(specifier);
		st.this_operator = priority;

		p->start_term = false;
		cell *c = make_a_cell(p);

		if (!c)
			break;

		c->num_cells = 1;
		c->tag = p->v.tag;
		c->flags = p->v.flags;
		SET_OP(c,specifier);
		c->priority = priority;
		pl_idx known = ERR_IDX;
		last_num = is_number(c);

		if (is_bigint(&p->v) || is_rational(&p->v)) {
			c->val_bigint = p->v.val_bigint;
			p->v_owned = false;				// the cell has it now: v is only a view of it
		} else if (is_smallint(&p->v)) {
			set_smallint(c, get_smallint(&p->v));
		} else if (p->v.tag == TAG_FLOAT) {
			set_float(c, get_float(&p->v));
#ifdef FE_INVALID
			feclearexcept(FE_INVALID | FE_DIVBYZERO | FE_OVERFLOW | FE_UNDERFLOW);
#endif
		} else if (!p->is_string
			&& (is_func || p->is_op || p->is_var
			|| (p->is_consulting && !contains_null(SB_cstr(p->token), SB_strlen(p->token))) // interning stops at a NUL
			|| !SB_strcmp(p->token, "[]")
			// Read at run time, a plain atom adds nothing to the atom table, but one already there is used as it is
			|| (!p->is_number_chars && !contains_null(SB_cstr(p->token), SB_strlen(p->token))
				&& ((known = parser_atom(p, SB_cstr(p->token), false)) != ERR_IDX)))
			) {
			if (is_func && !SB_strcmp(p->token, "."))
				c->priority = 0;

			// We temporarily make use of 'var_num' to hold the nesting info
			// on the var, used for determining later if it's a global or not.

			if (p->is_var) {
				c->tag = TAG_VAR;
				c->var_num = (2*p->nesting_braces) + (2*p->nesting_brackets) + p->nesting_parens;
			}

			if (!p->is_number_chars) {
				c->val_off = known != ERR_IDX ? known : parser_atom(p, SB_cstr(p->token), true);

				if (c->val_off == ERR_IDX) {
					c->val_off = g_empty_s;
					parser_oom(p, "parsing term");
					break;
				}
			}
		} else {
			c->tag = TAG_CSTR;
			size_t toklen = SB_strlen(p->token);

			if ((toklen < MAX_SMALL_STRING) && !p->is_string) {
				memcpy(c->val_chr, SB_cstr(p->token), toklen);
				c->val_chr[toklen] = '\0';
				c->chr_len = toklen;
			} else {
				if (p->is_string && p->flags.double_quote_codes)
					c->flags |= FLAG_CSTR_CODES;

				if (p->is_string) {
					c->flags |= FLAG_CSTR_STRING;
					set_arity(c, 2);
				}

				if (!p->is_number_chars && !make_string_internal(c, SB_cstr(p->token), toklen, 0)) {
					make_atom(c, g_empty_s);
					parser_oom(p, "parsing term");
					break;
				}
			}
		}

		last_bar = false;
	}

	// Pop back to the enclosing term, or on an error unwind them all

	while (p->frames_cnt > base) {
		const tok_frame f = p->frames[--p->frames_cnt];
		unsigned tmp_arity = closed ? st.arity : !p->error;
		st = f.st;
		is_func = last_op = last_num = last_bar = closed = false;
		close_frame(p, &f);

		if (!p->error && finish_frame(p, &f, tmp_arity)) {
			p->start_term = p->last_close = false;
			goto next_token;
		}
	}

	if (closed)
		return st.arity;

	return !p->error ? 1 : 0;
}

unsigned tokenize(parser *p, bool is_arg_processing, bool is_consing)
{
	unsigned base = p->frames_cnt;
	unsigned arity = tokenize_(p, is_arg_processing, is_consing, base);

	// An early return leaves frames behind, only ever on an error

	while (p->frames_cnt > base) {
		close_frame(p, &p->frames[--p->frames_cnt]);
		arity = 0;
	}

	return arity;
}

bool run(parser *p, const char *prolog_src, bool dump, query **subq, unsigned int yield_time_in_ms)
{
	if ((*prolog_src == '.') && !prolog_src[1]) {
		fprintf(stderr, "Error: syntax error, incomplete statement, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);
		return false;
	}

	SB(pr);
	SB_sprintf(pr, "%s", prolog_src);
	SB_trim_ws(pr);
	SB_trim(pr, '.');
	SB_strcat(pr, ".");

	p->in_body = true;
	p->srcptr = SB_cstr(pr);
	bool ok = true, ran = false;	// ok was read unset when nothing ran: -g '% x' failed or not by chance
	const bool is_main = !created_thread();	// else it's for a file a thread loads: pl's halt, status and error are for its host

	while (p->srcptr && *p->srcptr) {
		parser_reset(p);
		p->line_num_start = 0;
		p->line_num = 1;
		p->one_shot = true;
		p->is_command = true;
		p->is_consulting = false;
		tokenize(p, false, false);

		if (p->error) {
			if (is_main)
				p->pl->error = p->error;

			ok = false;
			break;
		}

		// Only a comment, as /* c */ is: SWI and Scryer have it a syntax error too

		if (!p->cl->cidx) {
			if (!ran) {
				fprintf(stderr, "Error: syntax error, incomplete statement, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);
				ok = false;

				if (is_main)
					p->pl->error = true;
			}

			break;
		}

		if (!p->error && !p->end_of_term && !p->run_init) {
			fprintf(stderr, "Error: syntax error, missing operand or operator, %s:%d\n", get_loaded(p->m, load_filename(p->m)), p->line_num);
			p->error = true;
		}

		if (p->error) {
			p->pl->did_dump_vars = true;
			p->srcptr = NULL;
			if (is_main)
				p->pl->error = p->error;

			SB_free(pr);
			return false;
		}

		if (p->skip) {
			if (is_main)
				p->pl->status = true;

			p->srcptr = NULL;
			SB_free(pr);
			return true;
		}

		query *q = query_create(p->m);

		// Spelt out rather than CHECKED(): that macro keeps only its
		// first vararg as the error action and drops the return, so the
		// extra cleanup here would fall through to a null q.

		if (!q) {
			p->srcptr = NULL;
			SB_free(pr);
			return false;
		}


		// A returned query outlives this call, and its goal's cells -
		// a string literal among them - live in this parser's clause.
		// So the parser goes with the query rather than being destroyed
		// underneath it.

		if (subq) {
			*subq = q;
			q->owns_top = true;
			q->out_of = NULL;			// it outlives whatever is running now
		}

		if (yield_time_in_ms > 0)
			do_yield_at(q, yield_time_in_ms);

		q->top = p;
		q->do_dump_vars = dump;
		q->run_init = p->run_init;
		execute(q, p->cl->cells, p->cl->num_vars);
		ran = true;

		if (q->halt && is_main) {
			p->pl->halt = q->halt;
			p->pl->halt_code = q->halt_code;
		}

		if (is_main) {
			p->pl->status = q->status;
			p->pl->error = q->error;
			p->pl->is_redo = q->is_redo;
		}

		p->halted = q->halt;
		ok = !q->error;

		// p->m is not taken from q->st.m: a goal ending in another module
		// (any library predicate does) would move the toplevel there, so
		// later consults and asserts would land in it (issue #1079).

		if (!subq)
			query_destroy(q);

		if (p->pl->is_query)
			break;

		if (!ok)
			break;
	}

	// No fflush() here: streams[0] is stdin, and flushing an input stream
	// is undefined. glibc and the BSDs ignore it, but musl, MSVCRT and
	// Solaris libc discard the buffered input - which is the rest of a
	// piped query stream, so only the first query ever ran there.

	if (is_main) {
		stream *str = &p->pl->streams[0];
		TPL_free(str->data);
		str->data = NULL;
		str->data_len = 0;
		str->srclen = 0;
	}

	p->srcptr = NULL;
	SB_free(pr);
	return ok;
}
