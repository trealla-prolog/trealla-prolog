#include <stdlib.h>
#include <stdio.h>

#include "prolog.h"
#include "query.h"

#include "sre/re.h"

// The text "" is the atom [], whose name "[]" must not be matched against
static const char *sre_text(query *q, cell *c, size_t *n)
{
	*n = is_nil(c) ? 0 : C_STRLEN(q, c);
	return is_nil(c) ? "" : C_STR(q, c);
}

bool bif_sre_compile_2(query *q)
{
	GET_FIRST_TEXT(p1,atom);
	GET_NEXT_ARG(p2,var);
	const char *pattern = C_STR(q, p1);
	unsigned char *buf;
	re_t reg = re_compile(pattern, &buf);
	if (!reg) return false;
	cell tmp = {0};
	tmp.tag = TAG_BLOB;
	tmp.flags = FLAG_MANAGED | FLAG_BLOB_SREGEX;
	tmp.num_cells = 1;
	tmp.val_blob = TPL_malloc(sizeof(blob));
	CHECKED(tmp.val_blob);
	tmp.val_blob->ptr = (void*)reg;
	tmp.val_blob->ptr2 = (void*)buf;
	tmp.val_blob->refcnt = 1;
	bool ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

// Part of the text, [] when empty, which make_slice() and make_stringn() give as ''

static bool make_piece(query *q, cell *d, const cell *c, size_t off, size_t n)
{
	make_atom(d, g_nil_s);
	return !n || make_slice(q, d, c, off, n);
}

// Unify p3 with the n bytes of the text c at off, and p4 with all from rest, which is past the end when nothing matched

static bool unify_pieces(query *q, const cell *c, size_t textlen, size_t off, size_t n, size_t rest, cell *p3, pl_ctx p3_ctx, cell *p4, pl_ctx p4_ctx)
{
	cell piece, left;
	CHECKED(make_piece(q, &piece, c, off, n));
	CHECKED(make_piece(q, &left, c, rest, rest < textlen ? textlen - rest : 0), unshare_cell(&piece));
	bool ok = unify(q, p3, p3_ctx, &piece, q->st.cur_ctx) && unify(q, p4, p4_ctx, &left, q->st.cur_ctx);
	unshare_cell(&piece);
	unshare_cell(&left);
	return ok;
}

bool bif_sre_matchp_4(query *q)
{
	GET_FIRST_ARG(p1,sregex);
	GET_NEXT_CHARS(p2,atom);
	GET_NEXT_CHARS(p3,atom_or_var);
	GET_NEXT_CHARS(p4,atom_or_var);
	re_t re = (void*)p1->val_blob->ptr;
	size_t textlen;
	const char *text = sre_text(q, p2, &textlen);
	int len = 0;
	int off = re_matchp(re, text, textlen, is_bytes(p2), &len);
	return unify_pieces(q, p2, textlen, off, len, off + len, p3, p3_ctx, p4, p4_ctx);
}

bool bif_sre_match_4(query *q)
{
	GET_FIRST_TEXT(p1,atom);
	GET_NEXT_CHARS(p2,atom);
	GET_NEXT_CHARS(p3,atom_or_var);
	GET_NEXT_CHARS(p4,atom_or_var);
	const char *pattern = C_STR(q, p1);
	size_t textlen;
	const char *text = sre_text(q, p2, &textlen);
	int len = 0;
	int off = re_match(pattern, text, textlen, is_bytes(p2), &len);
	return unify_pieces(q, p2, textlen, off, len, off + len, p3, p3_ctx, p4, p4_ctx);
}

bool bif_sre_substp_4(query *q)
{
	GET_FIRST_ARG(p1,sregex);
	GET_NEXT_CHARS(p2,atom);
	GET_NEXT_CHARS(p3,atom_or_var);
	GET_NEXT_CHARS(p4,atom_or_var);
	re_t re = (void*)p1->val_blob->ptr;
	size_t textlen;
	const char *text = sre_text(q, p2, &textlen);
	int len = 0;
	int off = re_matchp(re, text, textlen, is_bytes(p2), &len);
	return unify_pieces(q, p2, textlen, 0, len ? (size_t)off : textlen, off + len, p3, p3_ctx, p4, p4_ctx);
}

bool bif_sre_subst_4(query *q)
{
	GET_FIRST_TEXT(p1,atom);
	GET_NEXT_CHARS(p2,atom);
	GET_NEXT_CHARS(p3,atom_or_var);
	GET_NEXT_CHARS(p4,atom_or_var);
	const char *pattern = C_STR(q, p1);
	size_t textlen;
	const char *text = sre_text(q, p2, &textlen);
	int len = 0;
	int off = re_match(pattern, text, textlen, is_bytes(p2), &len);
	return unify_pieces(q, p2, textlen, 0, len ? (size_t)off : textlen, off + len, p3, p3_ctx, p4, p4_ctx);
}

builtins g_sregex_bifs[] =
{
	{"sre_compile", 2, bif_sre_compile_2, "+string,-string,", false, false, BLAH},
	{"sre_matchp", 4, bif_sre_matchp_4, "+string,+string,-string,-string,", false, false, BLAH},
	{"sre_match", 4, bif_sre_match_4, "+string,+string,-string,-string,", false, false, BLAH},
	{"sre_substp", 4, bif_sre_substp_4, "+string,+string,-string,-string,", false, false, BLAH},
	{"sre_subst", 4, bif_sre_subst_4, "+string,+string,-string,-string,", false, false, BLAH},

	{0}
};
