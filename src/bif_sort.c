#include <ctype.h>
#include <stdlib.h>
#include <string.h>

#include "prolog.h"
#include "query.h"

// Each element's key, the element itself or the argument sorted on, is found once, before sorting.

typedef struct {
	query *q;
	cell *c, *key;
	pl_ctx c_ctx, key_ctx;
	size_t order;
	bool ascending:1;
} basepair;

static int nodecmp_term(const void *ptr1, const void *ptr2)
{
	const basepair *cp1 = (const basepair*)ptr1;
	const basepair *cp2 = (const basepair*)ptr2;
	bool ascending = cp1->ascending;
	int ok = compare(cp1->q, cp1->key, cp1->key_ctx, cp2->key, cp2->key_ctx);

	if (ascending)
		return ok < 0 ? -1 : ok > 0 ? 1 : 0;
	else
		return ok < 0 ? 1 : ok > 0 ? -1 : 0;
}

static int nodecmp(const void *ptr1, const void *ptr2)
{
	const basepair *cp1 = (const basepair*)ptr1;
	const basepair *cp2 = (const basepair*)ptr2;
	int ok = nodecmp_term(ptr1, ptr2);

	if (ok)
		return ok;

	return cp1->order < cp2->order ? -1 : cp1->order > cp2->order ? 1 : 0;
}

#if (defined __APPLE__ || defined __MACH__ || defined __DARWIN__	\
	|| defined __FreeBSD__ || defined __DragonFly__ 				\
	|| defined __NetBSD__  || defined __OpenBSD__ 					\
	)
static int nodecmp_(const void *ptr1, const void *ptr2, const void *data)
{
	return nodecmp(ptr1, ptr2);
}
#endif

static cell *nodesort(query *q, cell *p1, pl_ctx p1_ctx, bool dedup, bool keysort, bool *status)
{
	pl_int max = PL_INT_MAX, skip = 0;
	pl_ctx tmp_ctx = p1_ctx;
	cell tmp = {0};

	skip_max_list(q, p1, &tmp_ctx, max, &skip, &tmp);
	unshare_cell(&tmp);
	size_t cnt = skip;
	basepair *base = TPL_malloc(sizeof(basepair)*cnt);

	if (!base) {
		*status = throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");
		return NULL;
	}

	PROLOG_LIST_HANDLER(p1);
	size_t idx = 0, vars = 0;

	while (is_list(p1)) {
		cell *h = PROLOG_LIST_HEAD(p1);
		h = deref(q, h, p1_ctx);
		pl_ctx h_ctx = q->latest_ctx;
		base[idx].c = h;
		base[idx].c_ctx = h_ctx;
		base[idx].q = q;
		base[idx].order = idx;
		base[idx].ascending = true;
		base[idx].key = h;
		base[idx].key_ctx = h_ctx;

		if (is_compound(h))
			vars++;

		if (keysort) {
			if (!is_compound(h) || (get_arity(h) != 2) || strcmp(C_STR(q, h), "-")) {
				*status = throw_error(q, h, h_ctx, "type_error", "pair");
				TPL_free(base);
				return NULL;
			}

			base[idx].key = deref(q, h+1, h_ctx);
			base[idx].key_ctx = q->latest_ctx;
		}

		p1 = PROLOG_LIST_TAIL(p1);
		p1 = deref(q, p1, p1_ctx);
		p1_ctx = q->latest_ctx;
		idx++;
	}

#if (defined __APPLE__ || defined __MACH__ || defined __DARWIN__	\
	|| defined __FreeBSD__ || defined __DragonFly__ 				\
	|| defined __NetBSD__  || defined __OpenBSD__ 					\
	)
	mergesort(base, cnt, sizeof(basepair), (void*)nodecmp_);
#else
	qsort(base, cnt, sizeof(basepair), (void*)nodecmp);
#endif

	int vnbr = create_vars(q, vars);

	if (vnbr < 0) {
		TPL_free(base);
		*status = throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");
		return NULL;
	}

	for (size_t i = 0; i < cnt; i++) {
		if (i > 0) {
			if (dedup && !nodecmp_term(&base[i], &base[i-1]))
				continue;
		}

		cell *c = base[i].c;
		pl_ctx c_ctx = base[i].c_ctx;
		cell tmp;

		if (is_compound(c)) {
			make_ref(&tmp, vnbr++, q->st.cur_ctx);
			unify(q, c, c_ctx, &tmp, q->st.cur_ctx);
			c = &tmp;
		}

		if (i == 0)
			allocate_list(q, c);
		else
			append_list(q, c);
	}

	cell *l = end_list(q);
	TPL_free(base);

	if (!l)
		*status = throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

	return l;
}

static bool bif_iso_sort_2(query *q)
{
	GET_FIRST_ARG(p1,list_or_nil);
	GET_NEXT_ARG(p2,list_or_nil_or_var);
	bool is_partial = false;
	pl_int skip1 = 0, skip2 = 0;

	if (is_iso_list(p1) && !check_list(q, p1, p1_ctx, &is_partial, &skip1) && !is_partial)
		return throw_error(q, p1, p1_ctx, "type_error", "list");

	if (is_partial)
		return throw_error(q, p1, p1_ctx, "instantiation_error", "list");

	if (is_iso_list(p2) && !check_list(q, p2, p2_ctx, &is_partial, &skip2) && !is_partial)
		return throw_error(q, p2, p2_ctx, "type_error", "list");

	if (is_nil(p1))
		return unify(q, p2, p2_ctx, make_nil(), q->st.cur_ctx);

	if (!is_list_or_nil(p1))
		return throw_error(q, p1, p1_ctx, "type_error", "list");

	if (!is_list_or_nil_or_var(p2))
		return throw_error(q, p2, p2_ctx, "type_error", "list");

	if (skip1 && skip2 && (skip2 > skip1))
		return false;

	if (is_string(p1))
		CHECKED(p1 = string_to_chars_list(q, p1));

	if (is_string(p2))
		CHECKED(p2 = string_to_chars_list(q, p2));

	bool status = false;
	cell *l = nodesort(q, p1, p1_ctx, true, false, &status);
	if (!l) return status;
	GET_FIRST_ARG(p1x,list_or_nil);
	GET_NEXT_ARG(p2x,list_or_nil_or_var);
	return unify(q, p2x, p2x_ctx, l, p1x_ctx);
}

static bool bif_iso_msort_2(query *q)
{
	GET_FIRST_ARG(p1,list_or_nil);
	GET_NEXT_ARG(p2,list_or_nil_or_var);
	bool is_partial = false;
	pl_int skip1 = 0, skip2 = 0;

	if (is_iso_list(p1) && !check_list(q, p1, p1_ctx, &is_partial, &skip1) && !is_partial)
		return throw_error(q, p1, p1_ctx, "type_error", "list");

	if (is_partial)
		return throw_error(q, p1, p1_ctx, "instantiation_error", "list");

	if (is_iso_list(p2) && !check_list(q, p2, p2_ctx, &is_partial, &skip2) && !is_partial)
		return throw_error(q, p2, p2_ctx, "type_error", "list");

	if (is_nil(p1))
		return unify(q, p2, p2_ctx, make_nil(), q->st.cur_ctx);

	if (!is_list_or_nil(p1))
		return throw_error(q, p1, p1_ctx, "type_error", "list");

	if (!is_list_or_nil_or_var(p2))
		return throw_error(q, p2, p2_ctx, "type_error", "list");

	if (skip1 && skip2 && (skip2 > skip1))
		return false;

	if (is_string(p1))
		CHECKED(p1 = string_to_chars_list(q, p1));

	if (is_string(p2))
		CHECKED(p2 = string_to_chars_list(q, p2));

	bool status = false;
	cell *l = nodesort(q, p1, p1_ctx, false, false, &status);
	if (!l) return status;
	GET_FIRST_ARG(p1x,list_or_nil);
	GET_NEXT_ARG(p2x,list_or_nil_or_var);
	return unify(q, p2x, p2x_ctx, l, p1x_ctx);
}

static bool bif_iso_keysort_2(query *q)
{
	GET_FIRST_ARG(p1,list_or_nil);
	GET_NEXT_ARG(p2,list_or_nil_or_var);
	bool is_partial = false;
	pl_int skip1 = 0, skip2 = 0;

	if (is_iso_list(p1) && !check_list(q, p1, p1_ctx, &is_partial, &skip1) && !is_partial)
		return throw_error(q, p1, p1_ctx, "type_error", "list");

	if (is_partial)
		return throw_error(q, p1, p1_ctx, "instantiation_error", "list");

	if (is_iso_list(p2) && !check_list(q, p2, p2_ctx, &is_partial, &skip2) && !is_partial)
		return throw_error(q, p2, p2_ctx, "type_error", "list");

	// As ISO and GNU: every element of a bound Sorted is a variable or a -/2 pair, not just the first.

	cell *s = p2;
	pl_ctx s_ctx = p2_ctx;
	PROLOG_LIST_HANDLER(s);

	while (is_iso_list(s)) {
		cell *h = PROLOG_LIST_HEAD(s);
		h = deref(q, h, s_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		if (!is_var(h) && (!is_compound(h) || (get_arity(h) != 2) || strcmp(C_STR(q, h), "-")))
			return throw_error(q, h, h_ctx, "type_error", "pair");

		s = PROLOG_LIST_TAIL(s);
		s = deref(q, s, s_ctx);
		s_ctx = q->latest_ctx;
	}

	if (is_nil(p1))
		return unify(q, p2, p2_ctx, make_nil(), q->st.cur_ctx);

	if (skip1 && skip2 && (skip2 > skip1))
		return false;

	bool status = false;
	cell *l = nodesort(q, p1, p1_ctx, false, true, &status);
	if (!l) return status;
	GET_FIRST_ARG(p1x,list_or_nil);
	GET_NEXT_ARG(p2x,list_or_nil_or_var);
	return unify(q, p2x, p2x_ctx, l, p1x_ctx);
}

// SWI's error for an element without the Key'th argument, existence_error(argument, Key, Element): throw_error()
// can't make it, as it makes atoms of the arguments after the first.

static bool throw_no_key_arg(query *q, cell *k, cell *c, pl_ctx c_ctx)
{
	cell *tmp = alloc_heap(q, 7+c->num_cells);

	if (!tmp)
		return throw_error(q, c, c_ctx, "resource_error", "memory");

	pl_idx n = 0;
	make_instr(tmp+n++, g_error_s, NULL, 2, 6+c->num_cells);
	make_instr(tmp+n++, new_atom(q->pl, "existence_error"), NULL, 3, 2+c->num_cells);
	make_atom(tmp+n++, new_atom(q->pl, "argument"));
	tmp[n++] = *k;
	share_cell(k);
	n += dup_cells_by_ref(tmp+n, c, c_ctx, c->num_cells);
	make_instr(tmp+n, g_slash_s, NULL, 2, 2);
	SET_OP(tmp+n, OP_YFX);
	n++;
	make_atom(tmp+n++, new_atom(q->pl, "sort"));
	make_int(tmp+n, 4);
	cell *img = make_ball_image(q, tmp, c_ctx);

	if (!img)
		return throw_error(q, c, c_ctx, "resource_error", "memory");

	q->did_throw = true;
	bool ok = find_exception_handler(q, img);
	free_ball_image(img);
	return ok;
}

static cell *nodesort4(query *q, cell *p1, pl_ctx p1_ctx, bool dedup, bool ascending, cell *k, bool *status)
{
	const pl_uint key = is_bigint(k) ? (pl_uint)-1 : (pl_uint)get_smallint(k);

	pl_int max = PL_INT_MAX, skip = 0;
	pl_ctx tmp_ctx = p1_ctx;
	cell tmp = {0};

	skip_max_list(q, p1, &tmp_ctx, max, &skip, &tmp);
	unshare_cell(&tmp);
	size_t cnt = skip;
	basepair *base = TPL_malloc(sizeof(basepair)*cnt);

	if (!base) {
		*status = throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");
		return NULL;
	}

	PROLOG_LIST_HANDLER(p1);
	size_t idx = 0, vars = 0;

	while (is_list(p1)) {
		cell *h = deref(q, PROLOG_LIST_HEAD(p1), p1_ctx);
		pl_ctx h_ctx = q->latest_ctx;
		base[idx].key = h;
		base[idx].key_ctx = h_ctx;

		// As SWI: every element has the Key'th argument, even one alone, checked in order before sorting. A string
		// is the list it stands for.

		if (key && is_string(h)) {
			h = string_to_chars_list(q, h);
			h_ctx = q->st.cur_ctx;

			if (!h) {
				TPL_free(base);
				*status = throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");
				return NULL;
			}
		}

		if (key && (is_var(h) || !is_compound(h) || (get_arity(h) < key))) {
			*status = is_var(h) ? throw_error(q, h, h_ctx, "instantiation_error", "not_sufficiently_instantiated")
				: !is_compound(h) ? throw_error(q, h, h_ctx, "type_error", "compound")
				: throw_no_key_arg(q, k, h, h_ctx);
			TPL_free(base);
			return NULL;
		}

		if (key) {
			cell *a = h + 1;

			for (pl_uint i = 1; i < key; i++)
				a += a->num_cells;

			base[idx].key = deref(q, a, h_ctx);
			base[idx].key_ctx = q->latest_ctx;
		}

		base[idx].c = h;
		base[idx].c_ctx = h_ctx;
		base[idx].q = q;
		base[idx].order = idx;
		base[idx].ascending = ascending;

		if (is_compound(h))
			vars++;

		p1 = PROLOG_LIST_TAIL(p1);
		p1 = deref(q, p1, p1_ctx);
		p1_ctx = q->latest_ctx;
		idx++;
	}

#if (defined __APPLE__ || defined __MACH__ || defined __DARWIN__	\
	|| defined __FreeBSD__ || defined __DragonFly__ 				\
	|| defined __NetBSD__  || defined __OpenBSD__ 					\
	)
	mergesort(base, cnt, sizeof(basepair), (void*)nodecmp_);
#else
	qsort(base, cnt, sizeof(basepair), (void*)nodecmp);
#endif

	int vnbr = create_vars(q, vars);

	if (vnbr < 0) {
		TPL_free(base);
		*status = throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");
		return NULL;
	}

	for (size_t i = 0; i < cnt; i++) {
		if (i > 0) {
			if (dedup && !nodecmp_term(&base[i], &base[i-1]))
				continue;
		}

		cell *c = base[i].c;
		pl_ctx c_ctx = base[i].c_ctx;
		cell tmp;

		if (is_compound(c)) {
			make_ref(&tmp, vnbr++, q->st.cur_ctx);
			unify(q, c, c_ctx, &tmp, q->st.cur_ctx);
			c = &tmp;
		}

		if (i == 0)
			allocate_list(q, c);
		else
			append_list(q, c);
	}

	cell *l = end_list(q);
	TPL_free(base);

	if (!l)
		*status = throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

	return l;
}

static bool bif_sort_4(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_TEXT(p2,atom);
	GET_NEXT_ARG(p3,list_or_nil);
	GET_NEXT_ARG(p4,list_or_nil_or_var);
	bool is_partial = false, dedup = false, ascending = true;
	pl_int skip1 = 0, skip2 = 0;

	if (is_integer(p1) && is_negative(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "not_less_than_zero");

	const char *src = C_STR(q, p2);

	if (!strcmp(src, "@<")) {
		ascending = true;
		dedup = true;
	} else if (!strcmp(src, "@=<")) {
		ascending = true;
		dedup = false;
	} else if (!strcmp(src, "@>")) {
		ascending = false;
		dedup = true;
	} else if (!strcmp(src, "@>=")) {
		ascending = false;
		dedup = false;
	} else
		return throw_error(q, p2, p2_ctx, "domain_error", "order");

	if (is_iso_list(p3) && !check_list(q, p3, p3_ctx, &is_partial, &skip1) && !is_partial)
		return throw_error(q, p3, p3_ctx, "type_error", "list");

	if (is_partial)
		return throw_error(q, p3, p3_ctx, "instantiation_error", "list");

	// Unlike keysort/2's, the elements of a bound Sorted are not checked: a wrong one fails the unify, as in SWI

	if (is_iso_list(p4) && !check_list(q, p4, p4_ctx, &is_partial, &skip2) && !is_partial)
		return throw_error(q, p4, p4_ctx, "type_error", "list");

	if (is_nil(p3))
		return unify(q, p4, p4_ctx, make_nil(), q->st.cur_ctx);

	if (skip1 && skip2 && (skip2 > skip1))
		return false;

	if (is_string(p3))
		CHECKED(p3 = string_to_chars_list(q, p3));

	bool status = false;
	cell *l = nodesort4(q, p3, p3_ctx, dedup, ascending, p1, &status);
	if (!l) return status;
	GET_FIRST_ARG(p1x,integer);
	GET_NEXT_ARG(p2x,atom);
	GET_NEXT_ARG(p3x,list_or_nil);
	GET_NEXT_ARG(p4x,list_or_nil_or_var);
	return unify(q, p4x, p4x_ctx, l, q->st.cur_ctx);
}

builtins g_sort_bifs[] =
{
	{"sort", 2, bif_iso_sort_2, "+list,?list", true, false, BLAH},
	{"msort", 2, bif_iso_msort_2, "+list,?list", false, false, BLAH},
	{"keysort", 2, bif_iso_keysort_2, "+list,?list", true, false, BLAH},
	{"sort", 4, bif_sort_4, "+integer,+atom,+list,?list", false, false, BLAH},

	{0}
};
