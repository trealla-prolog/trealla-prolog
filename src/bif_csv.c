#include <ctype.h>
#include <errno.h>
#include <stdlib.h>
#include <stdio.h>

#include "files.h"
#include "module.h"
#include "network.h"
#include "query.h"

// An integer field past 64 bits, which strtoll() clamps; held by a fresh variable, as the strings are

static bool make_csv_bigint(query *q, cell *tmpc, const char *src)
{
	mpz_t v;
	mp_int_init(&v);

	if (mp_int_read_cstring(&v, 10, (char*)src, NULL) != MP_OK) {
		mp_int_clear(&v);
		return false;
	}

	*tmpc = (cell){0};
	tmpc->tag = TAG_INT;
	tmpc->num_cells = 1;

	if (!(tmpc->val_bigint = TPL_malloc(sizeof(bigint)))) {
		mp_int_clear(&v);
		return false;
	}

	tmpc->val_bigint->refcnt = 1;

	if (mp_int_init_copy(&tmpc->val_bigint->ival, &v) != MP_OK) {
		TPL_free(tmpc->val_bigint);
		mp_int_clear(&v);
		return false;
	}

	mp_int_clear(&v);
	tmpc->flags = FLAG_INT_BIG | FLAG_MANAGED;
	int vnbr = create_vars(q, 1);

	if (vnbr == -1) {
		unshare_cell(tmpc);
		return false;
	}

	cell tmp;
	make_ref(&tmp, vnbr, q->st.cur_ctx);
	unify(q, tmpc, q->st.cur_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(tmpc);
	return true;
}

bool do_parse_csv_line(query *q, parser *p, csv *params, const char *src, cell *p2, pl_ctx p2_ctx)
{
	bool quoted = false, was_quoted = false, first = true, was_sep = false, unterminated = false;
	unsigned chars = 0, args = 0;
	SB(pr);

	if (params->trim) {
		while (is_space_utf8(peek_char_utf8(src)))
			get_char_utf8(&src);
	}

	while ((*src && (*src != '\r') && (*src != '\n')) || (quoted && p->fp)) {
		// A quoted field goes on past the line's end, which is part of it: the line break was dropped, and a quote
		// ending a line ended the field. At the end of the file the field is what there was; the row was dropped.

		if (!*src || (*src == '\r') || (*src == '\n')) {
			while (*src) {
				SB_putchar(pr, *src++);
				chars++;
			}

			if (tpl_getline_fp(&p->save_line, &p->n_line, p->fp) == -1) {
				unterminated = true;
				break;
			}

			src = p->save_line;
			continue;
		}

		int ch = get_char_utf8(&src);

		if (params->trim) {
			while (!quoted && !chars && is_space_utf8(ch))
				ch = get_char_utf8(&src);
		}

		if (!quoted && (ch == params->quote)) {
			was_quoted = quoted = 1;
			continue;
		}

		if (quoted && (ch == params->sep)) {
			SB_putchar(pr, ch);
			continue;
		}

		if (quoted && (ch == params->quote)) {
			// RFC 4180: a doubled quote inside a quoted field is a
			// literal quote and the field STAYS quoted. This used to
			// fall through to the close-quote case below, so after
			// "a""b" the parser was no longer in quoted state and the
			// next separator was taken literally - `"a""b",c` came
			// back as the single field `a"b,c` instead of two.

			if (peek_char_utf8(src) == params->quote) {
				get_char_utf8(&src);
				SB_putchar(pr, params->quote);
				chars++;
				continue;
			}

			ch = get_char_utf8(&src);
			quoted = 0;
		}

		was_sep = ch == params->sep;

		if ((ch != params->sep) && ch && (ch != '\r') && (ch != '\n')) {
			SB_putchar(pr, ch);
			chars++;

			if ((*src && (*src != '\r') && (*src != '\n')) || (quoted && p->fp))
				continue;
		}

		if (!ch || (ch == '\r') || (ch == '\n'))
			src--;

		if (params->trim)
			SB_trim_ws(pr);

		cell tmpc = {0};
		int dots = 0, bad = 0, digits = 0;
		bool num = params->numbers && !was_quoted;

		if (num && !was_quoted) {
			const char *tmp_src = SB_cstr(pr);

			if (*tmp_src == '-')
				tmp_src++;

			while (*tmp_src) {
				if (*tmp_src == '.')
					dots++;
				else if (isdigit((unsigned char)*tmp_src))
					digits++;
				else
					bad++;

				tmp_src++;
			}

			if (was_quoted || bad || !digits || (dots > 1))
				num = false;
		}

		if (num) {
			errno = 0;
			long long v = dots ? 0 : strtoll(SB_cstr(pr), NULL, 10);

			if (dots)
				make_float(&tmpc,strtod(SB_cstr(pr), NULL));
			else if (errno != ERANGE)
				make_int(&tmpc, v);
			else
				CHECKED(make_csv_bigint(q, &tmpc, SB_cstr(pr)));
		} else if (params->use_strings) {
			if (SB_strlen(pr)) {
				cell tmp;
				int vnbr = create_vars(q, 1);
				CHECKED(vnbr != -1);
				make_ref(&tmp, vnbr, q->st.cur_ctx);
				CHECKED(make_stringn(&tmpc, SB_cstr(pr), SB_strlen(pr)));
				unify(q, &tmpc, q->st.cur_ctx, &tmp, q->st.cur_ctx);
				unshare_cell(&tmpc);
			} else
				make_atom(&tmpc, g_nil_s);
		} else {
			cell tmp;
			int vnbr = create_vars(q, 1);
			CHECKED(vnbr != -1);
			make_ref(&tmp, vnbr, q->st.cur_ctx);
			CHECKED(make_cstringn(&tmpc, SB_cstr(pr), SB_strlen(pr)));
			unify(q, &tmpc, q->st.cur_ctx, &tmp, q->st.cur_ctx);
			unshare_cell(&tmpc);
		}

		chars = 0;

		if (first) {
			if (params->functor)
				allocate_structure(q, params->functor, &tmpc);
			else
				allocate_list(q, &tmpc);

			first = false;
		} else {
			if (params->functor)
				append_structure(q, &tmpc);
			else
				append_list(q, &tmpc);
		}

		args++;
		quoted = was_quoted = false;
		SB_init(pr);

		if (params->trim) {
			while (is_space_utf8(peek_char_utf8(src)))
				get_char_utf8(&src);
		}
	}

	if ((was_sep && !params->trim) || unterminated) {
		cell tmpc;

		if (params->use_strings) {
			if (SB_strlen(pr)) {
				cell tmp;
				int vnbr = create_vars(q, 1);
				CHECKED(vnbr != -1);
				make_ref(&tmp, vnbr, q->st.cur_ctx);
				CHECKED(make_stringn(&tmpc, SB_cstr(pr), SB_strlen(pr)));
				unify(q, &tmpc, q->st.cur_ctx, &tmp, q->st.cur_ctx);
				unshare_cell(&tmpc);
			} else
				make_atom(&tmpc, g_nil_s);
		} else {
			cell tmp;
			int vnbr = create_vars(q, 1);
			CHECKED(vnbr != -1);
			make_ref(&tmp, vnbr, q->st.cur_ctx);
			CHECKED(make_cstringn(&tmpc, SB_cstr(pr), SB_strlen(pr)));
			unify(q, &tmpc, q->st.cur_ctx, &tmp, q->st.cur_ctx);
			unshare_cell(&tmpc);
		}

		if (first) {
			if (params->functor)
				allocate_structure(q, params->functor, &tmpc);
			else
				allocate_list(q, &tmpc);

			first = false;
		} else {
			if (params->functor)
				append_structure(q, &tmpc);
			else
				append_list(q, &tmpc);
		}

		args++;
	}

	SB_free(pr);

	// No fields, as in a blank line trimmed: nothing was put on the heap, and ending it gave what was there before

	if (first && !p2)
		return true;

	if ((params->arity > 0) && (args != params->arity)) {
		cell tmp;
		make_int(&tmp, params->arity);
		return throw_error(q, &tmp, q->st.cur_ctx, "domain_error", "row_arity");
	}

	if (first) {
		cell tmp;

		if (params->functor)
			CHECKED(make_cstring(&tmp, params->functor));
		else
			make_atom(&tmp, g_nil_s);

		bool ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
		unshare_cell(&tmp);
		return ok;
	}

	cell *l = params->functor ? end_structure_heap(q) : end_list(q);
	CHECKED(l);

	if (p2)
		return unify(q, p2, p2_ctx, l, q->st.cur_ctx);

	bool found = false, evaluable = false;

	if (get_builtin_term(q->st.m, l, &found, &evaluable), found && !evaluable) {
		if (!GET_OP(l))
			return throw_error(q, l, q->st.cur_ctx, "permission_error", "modify,static_procedure");
	}

	pl_idx num_cells = l->num_cells;

	if (!assertz_to_db(running_module(q), q->st.mid, 0, l, false))
		return throw_error(q, l, q->st.cur_ctx, "permission_error", "modify_static_procedure");

	// assertz_to_db() moved the row into the clause, counts and all: the copy left on the heap owns nothing now
	memset(l, 0, sizeof(cell) * num_cells);
	return true;
}

// A slice only to the end of its line, or taking a mapped file line by line would copy all the rest of it for each. With
// trim(true) all of it, as that passes over line ends too.

static bool csv_line(query *q, cell **pp, bool trim)
{
	if (!is_slice(*pp) || trim)
		return end_text(q, pp);

	cell line = **pp, *l = &line;
	line.str_len = 0;

	while ((line.str_len < (*pp)->str_len) && (line.val_str[line.str_len] != '\r') && (line.val_str[line.str_len] != '\n'))
		line.str_len++;

	bool ok = end_text(q, &l);
	*pp = l;
	return ok;
}

bool bif_parse_csv_line_2(query *q)
{
	GET_FIRST_ARG(p1,atom);
	GET_NEXT_ARG(p2,var);
	CHECKED(csv_line(q, &p1, false));
	csv params = {.sep=',', .quote='"', .arity=0, .trim=false, .numbers=false, .use_strings=is_string(p1), .functor=NULL};
	parser *p = parser_create(q->st.m);
	CHECKED(p);
	bool ok = do_parse_csv_line(q, p, &params, C_STR(q,p1), p2, p2_ctx);
	parser_destroy(p);
	return ok;
}

bool bif_parse_csv_line_3(query *q)
{
	GET_FIRST_ARG(p1,atom);
	GET_NEXT_ARG(p2,var);
	GET_NEXT_ARG(p3,list_or_nil);
	bool trim = false, numbers = false, use_strings = is_string(p1), do_assert = false;
	const char *functor = NULL;
	int sep = ',', quote = '"';
	int arity = 0;
	PROLOG_LIST_HANDLER(p3);

	while (is_list(p3)) {
		cell *h = PROLOG_LIST_HEAD(p3);
		h = deref(q,h,p3_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		if (is_compound(h) && (get_arity(h) == 1)) {
			// The argument is deref'd, since an option like trim(T) with T bound elsewhere holds a var cell here.

			cell *c = deref(q, h + 1, h_ctx);

			if (!strcmp("trim", C_STR(q, h)) && is_atom(c) && is_named(c, g_true_s))
				trim = true;
			else if (!strcmp("numbers", C_STR(q, h)) && is_atom(c) && is_named(c, g_true_s))
				numbers = true;
			else if (!strcmp("strings", C_STR(q, h)) && is_atom(c) && is_named(c, g_true_s))
				use_strings = true;
			else if (!strcmp("strings", C_STR(q, h)) && is_atom(c) && is_named(c, g_false_s))
				use_strings = false;
			else if (!strcmp("arity", C_STR(q, h)) && is_integer(c) && !is_int_in(c, 0, INT_MAX))
				return throw_error(q, c, q->latest_ctx, "domain_error", "row_arity");
			else if (!strcmp("arity", C_STR(q, h)) && is_integer(c))
				arity = (int)get_smallint(c);
			else if (!strcmp("functor", C_STR(q, h)) && is_atom(c) && end_text(q, &c))
				functor = C_STR(q, c);
			else if (!strcmp("assert", C_STR(q, h)) && is_atom(c) && is_named(c, g_true_s))
				do_assert = true;
			else if (!strcmp("sep", C_STR(q, h)) && is_atom(c) && (C_STRLEN_UTF8(c) == 1))
				sep = peek_char_utf8(C_STR(q, c));
			else if (!strcmp("quote", C_STR(q, h)) && is_atom(c) && (C_STRLEN_UTF8(c) == 1))
				quote = peek_char_utf8(C_STR(q, c));
		}

		p3 = PROLOG_LIST_TAIL(p3);
		p3 = deref(q,p3,p3_ctx);
		p3_ctx = q->latest_ctx;
	}

	CHECKED(csv_line(q, &p1, trim));
	csv params = {.sep=sep, .quote=quote, .arity=arity, .trim=trim, .numbers=numbers, .use_strings=use_strings, .functor=functor};
	parser *p = parser_create(q->st.m);
	CHECKED(p);
	bool ok = do_parse_csv_line(q, p, &params, C_STR(q,p1), !do_assert||!functor ? p2 : NULL, p2_ctx);
	parser_destroy(p);
	return ok;
}

bool bif_parse_csv_file_2(query *q)
{
	GET_FIRST_TEXT(p1,atom);
	GET_NEXT_ARG(p3,list_or_nil);
	bool trim = false, numbers = false, use_strings = false;
	bool header = false, comments = false;
	const char *functor = NULL;
	int sep = ',', quote = '"', comment = '#';
	int arity = 0;
	PROLOG_LIST_HANDLER(p3);
	const char *ext = strrchr(C_STR(q, p1), '.');
	parser *p = parser_create(q->st.m);
	CHECKED(p);

	if (ext && !strcmp(ext, ".tsv"))
		sep = '\t';

	while (is_list(p3)) {
		cell *h = PROLOG_LIST_HEAD(p3);
		h = deref(q,h,p3_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		if (is_compound(h) && (get_arity(h) == 1)) {
			// The argument is deref'd, since an option like trim(T) with T bound elsewhere holds a var cell here.

			cell *c = deref(q, h + 1, h_ctx);

			if (!strcmp("trim", C_STR(q, h)) && is_atom(c) && is_named(c, g_true_s))
				trim = true;
			else if (!strcmp("numbers", C_STR(q, h)) && is_atom(c) && is_named(c, g_true_s))
				numbers = true;
			else if (!strcmp("comments", C_STR(q, h)) && is_atom(c) && is_named(c, g_true_s))
				comments = true;
			else if (!strcmp("header", C_STR(q, h)) && is_atom(c) && is_named(c, g_true_s))
				header = true;
			else if (!strcmp("strings", C_STR(q, h)) && is_atom(c) && is_named(c, g_true_s))
				use_strings = true;
			else if (!strcmp("strings", C_STR(q, h)) && is_atom(c) && is_named(c, g_false_s))
				use_strings = false;
			else if (!strcmp("arity", C_STR(q, h)) && is_integer(c) && !is_int_in(c, 0, INT_MAX)) {
				parser_destroy(p);
				return throw_error(q, c, q->latest_ctx, "domain_error", "row_arity");
			} else if (!strcmp("arity", C_STR(q, h)) && is_integer(c))
				arity = (int)get_smallint(c);
			else if (!strcmp("functor", C_STR(q, h)) && is_atom(c) && end_text(q, &c))
				functor = C_STR(q, c);
			else if (!strcmp("comment", C_STR(q, h)) && is_atom(c) && (C_STRLEN_UTF8(c) == 1))
				comment = peek_char_utf8(C_STR(q, c));
			else if (!strcmp("sep", C_STR(q, h)) && is_atom(c) && (C_STRLEN_UTF8(c) == 1))
				sep = peek_char_utf8(C_STR(q, c));
			else if (!strcmp("quote", C_STR(q, h)) && is_atom(c) && (C_STRLEN_UTF8(c) == 1))
				quote = peek_char_utf8(C_STR(q, c));
		}

		p3 = PROLOG_LIST_TAIL(p3);
		p3 = deref(q,p3,p3_ctx);
		p3_ctx = q->latest_ctx;
	}

	if (!functor)
		return throw_error(q, p3, p3_ctx, "domain_error", "missing_functor");

	p->fp = tpl_fopen(C_STR(q, p1), "r");
	if (!p->fp) { parser_destroy(p); return throw_error(q, p1, p1_ctx, "existence_error", "source_sink"); }
	unsigned line_num = 0;

	// Each line's fields, its row on the heap and the trail entries binding them are done with once the row is asserted
	// (copied): back to here after every line, releasing them, or a long file holds every line's until the query ends.

	pl_idx save_hp = q->st.hp, save_hp_num = q->st.hp_num, save_tp = q->st.tp;
	slot *save_sp = q->st.sp;
	slot_page *save_sp_page = q->st.sp_page;
	frame *f = GET_CURR_FRAME();
	frame save_f = *f;
	ssize_t len;
	csv params = {.sep=sep, .quote=quote, .arity=arity, .trim=trim, .numbers=numbers, .use_strings=use_strings, .functor=functor};

	while ((len = tpl_getline_fp(&p->save_line, &p->n_line, p->fp)) != -1) {
		CHECK_INTERRUPT();
		char *line = p->save_line;
		line_num++;

		if (header) {
			header = false;
			continue;
		}

		if ((comments && (line[0] == comment)) || !line[0] || (line[0] == '\r') || (line[0] == '\n'))
			continue;

		// A throw that found its catch returns true: what throw_error() said is the answer, and the file is done with

		bool ok = do_parse_csv_line(q, p, &params, line, NULL, 0);

		if (!ok || q->did_throw) {
			TPL_free(p->save_line);
			p->save_line = NULL;
			fclose(p->fp);
			p->fp = NULL;
			parser_destroy(p);
			return ok;
		}

		for (unsigned i = save_f.actual_slots; i < f->actual_slots; i++) {
			slot *e = get_slot(q, f, i);
			unshare_cell(&e->c);
			memset(e, 0, sizeof(slot));
		}

		*f = save_f;
		q->st.sp = save_sp;
		q->st.sp_page = save_sp_page;

		while (q->st.tp > save_tp)
			pop_trail(q);

		q->st.hp = save_hp;
		q->st.hp_num = save_hp_num;
		trim_heap(q);
	}

	TPL_free(p->save_line);
	p->save_line = NULL;			// parser_destroy() frees it too
	fclose(p->fp);
	p->fp = NULL;
	parser_destroy(p);

#if 0
	printf("%% Parsed %u lines\n", line_num);
#endif

	return true;
}

// RFC 4180: a field containing the separator, the quote character, CR
// or LF must be written quoted, with any embedded quote doubled.
//
// Without this, write_csv_file(F, [[a,'b,c']], []) emitted
//
//     a,b,c
//
// which reads back as THREE fields - a silent round-trip corruption,
// and the reader in this same file already handles the quoted form.

static bool write_csv_field(FILE *fp, const char *src, size_t len, csv *params)
{
	bool quoted = false;

	for (size_t i = 0; i < len; i++) {
		if ((src[i] == params->sep) || (src[i] == params->quote)
			|| (src[i] == '\n') || (src[i] == '\r')) {
			quoted = true;
			break;
		}
	}

	if (!quoted)
		return fwrite(src, 1, len, fp) == len;

	if (fputc(params->quote, fp) == EOF)
		return false;

	for (size_t i = 0; i < len; i++) {
		if (src[i] == params->quote) {
			if (fputc(params->quote, fp) == EOF)
				return false;
		}

		if (fputc(src[i], fp) == EOF)
			return false;
	}

	return fputc(params->quote, fp) != EOF;
}

static bool do_write_csv_line(query *q, parser* p, csv *params, cell *l, pl_ctx l_ctx)
{
	PROLOG_LIST_HANDLER(l);

	while (is_list(l)) {
		cell *h = PROLOG_LIST_HEAD(l);
		h = deref(q,h,l_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		char *dst = print_term_to_strbuf(q, h, h_ctx, 1);
		CHECKED(dst);
		size_t len = strlen(dst);

		if (!write_csv_field(p->fp, dst, len, params)) {
			printf("Error: write_csv_file\n");
			TPL_free(dst);		// print_term_to_strbuf() returns a
			return false;		// TPL_malloc'd buffer we own
		}

		TPL_free(dst);

		l = PROLOG_LIST_TAIL(l);
		l = deref(q,l,l_ctx);
		l_ctx = q->latest_ctx;

		if (!is_nil(l))
			fputc(params->sep, p->fp);
	}

	fputc('\n', p->fp);
	return true;
}

bool bif_write_csv_file_3(query *q)
{
	GET_FIRST_TEXT(p1,atom);
	GET_NEXT_ARG(p2,list_or_nil);
	GET_NEXT_ARG(p3,list_or_nil);
	bool trim = false, numbers = false, use_strings = false;
	bool header = false, comments = false, append = false;
	const char *functor = NULL;
	int sep = ',', quote = '"', comment = '#';
	int arity = 0;
	PROLOG_LIST_HANDLER(p3);
	const char *ext = strrchr(C_STR(q, p1), '.');
	parser *p = parser_create(q->st.m);
	CHECKED(p);

	if (ext && !strcmp(ext, ".tsv"))
		sep = '\t';

	while (is_list(p3)) {
		cell *h = PROLOG_LIST_HEAD(p3);
		h = deref(q,h,p3_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		if (is_compound(h) && (get_arity(h) == 1)) {
			// The argument is deref'd, since an option like trim(T) with T bound elsewhere holds a var cell here.

			cell *c = deref(q, h + 1, h_ctx);

			if (!strcmp("trim", C_STR(q, h)) && is_atom(c) && is_named(c, g_true_s))
				trim = true;
			else if (!strcmp("numbers", C_STR(q, h)) && is_atom(c) && is_named(c, g_true_s))
				numbers = true;
			else if (!strcmp("comments", C_STR(q, h)) && is_atom(c) && is_named(c, g_true_s))
				comments = true;
			else if (!strcmp("append", C_STR(q, h)) && is_atom(c) && is_named(c, g_true_s))
				append = true;
			else if (!strcmp("header", C_STR(q, h)) && is_atom(c) && is_named(c, g_true_s))
				header = true;
			else if (!strcmp("strings", C_STR(q, h)) && is_atom(c) && is_named(c, g_true_s))
				use_strings = true;
			else if (!strcmp("strings", C_STR(q, h)) && is_atom(c) && is_named(c, g_false_s))
				use_strings = false;
			else if (!strcmp("arity", C_STR(q, h)) && is_integer(c) && !is_int_in(c, 0, INT_MAX)) {
				parser_destroy(p);
				return throw_error(q, c, q->latest_ctx, "domain_error", "row_arity");
			} else if (!strcmp("arity", C_STR(q, h)) && is_integer(c))
				arity = (int)get_smallint(c);
			else if (!strcmp("functor", C_STR(q, h)) && is_atom(c) && end_text(q, &c))
				functor = C_STR(q, c);
			else if (!strcmp("comment", C_STR(q, h)) && is_atom(c) && (C_STRLEN_UTF8(c) == 1))
				comment = peek_char_utf8(C_STR(q, c));
			else if (!strcmp("sep", C_STR(q, h)) && is_atom(c) && (C_STRLEN_UTF8(c) == 1))
				sep = peek_char_utf8(C_STR(q, c));
			else if (!strcmp("quote", C_STR(q, h)) && is_atom(c) && (C_STRLEN_UTF8(c) == 1))
				quote = peek_char_utf8(C_STR(q, c));
		}

		p3 = PROLOG_LIST_TAIL(p3);
		p3 = deref(q,p3,p3_ctx);
		p3_ctx = q->latest_ctx;
	}

	csv params = {.sep=sep, .quote=quote, .arity=arity, .trim=trim, .numbers=numbers, .use_strings=use_strings, .functor=functor};
	p->fp = tpl_fopen(C_STR(q, p1), append?"a":"w");
	if (!p->fp) { parser_destroy(p); return throw_error(q, p1, p1_ctx, "existence_error", "source_sink"); }
	q->double_quotes = true;
	PROLOG_LIST_HANDLER(p2);

	while (is_list(p2)) {
		cell *h = PROLOG_LIST_HEAD(p2);
		h = deref(q,h,p2_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		// Both of these exits used to leak the parser (and the first
		// leaked the open FILE* too). The fopen-failure path a few
		// lines above has always done parser_destroy(p) - the three
		// exits had simply drifted apart.

		if (!is_list_or_nil(h)) {
			fclose(p->fp);
			p->fp = NULL;
			parser_destroy(p);
			return throw_error(q, h, h_ctx, "type_error", "list");
		}

		if (!do_write_csv_line(q, p, &params, h, h_ctx)) {
			fclose(p->fp);
			p->fp = NULL;
			parser_destroy(p);
			return false;
		}

		p2 = PROLOG_LIST_TAIL(p2);
		p2 = deref(q,p2,p2_ctx);
		p2_ctx = q->latest_ctx;
	}

	fclose(p->fp);
	parser_destroy(p);
	clear_write_options(q);
	return true;
}

builtins g_csv_bifs[] =
{
	{"parse_csv_line", 2, bif_parse_csv_line_2, "+atom,-list", false, false, BLAH},
	{"parse_csv_line", 3, bif_parse_csv_line_3, "+atom,-compound,+options", false, false, BLAH},
	{"parse_csv_file", 2, bif_parse_csv_file_2, "+atom,+list", false, false, BLAH},
	{"write_csv_file", 3, bif_write_csv_file_3, "+atom,+list,+options", false, false, BLAH},

	{0}
};
