#include <stdlib.h>

#include "query.h"

// Small terms cannot be cyclic: a cycle has to come back to a pair already visited, and that
// takes more steps than this. Below the threshold the memo is skipped entirely, which takes a
// hash insert off every predicate call that has an argument. The count is of pairs visited, so
// at most this many go unrecorded however the term is shaped, and a cycle still repeats a pair
// once past it.

#define UNIFY_MEMO_AFTER 32

// Past this depth unify and compare use a heap stack, so term depth is bounded by memory

#define UNIFY_DEEP 1024

// The arguments still to do of a compound pair

typedef struct {
	cell *p1, *p2;
	pl_ctx p1_ctx, p2_ctx;
	uint32_t arity;
} pair_frame;

static bool push_pair_frame(pair_frame **stack, unsigned *cnt, unsigned *max, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx, uint32_t arity)
{
	if (*cnt == *max) {
		unsigned n = *max ? *max * 2 : 64;
		pair_frame *tmp = TPL_realloc(*stack, sizeof(pair_frame) * n);

		if (!tmp)
			return false;

		*stack = tmp;
		*max = n;
	}

	(*stack)[(*cnt)++] = (pair_frame){p1 + 1, p2 + 1, p1_ctx, p2_ctx, arity};
	return true;
}

// The next argument pair; a frame goes before its last, so a chain of last arguments takes no stack

static bool next_pair(query *q, pair_frame *stack, unsigned *cnt, cell **p1, pl_ctx *p1_ctx, cell **p2, pl_ctx *p2_ctx)
{
	if (!*cnt)
		return false;

	pair_frame *f = &stack[*cnt - 1];
	*p1 = deref(q, f->p1, f->p1_ctx);
	*p1_ctx = q->latest_ctx;
	*p2 = deref(q, f->p2, f->p2_ctx);
	*p2_ctx = q->latest_ctx;
	f->p1 += f->p1->num_cells;
	f->p2 += f->p2->num_cells;

	if (!--f->arity)
		(*cnt)--;

	return true;
}

static int compare_internal(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx, unsigned depth);
static bool compound_pair_seen(query *q, cell *c1, pl_ctx ctx1, cell *c2, pl_ctx ctx2);

// Compounds past UNIFY_DEEP, compared left to right as the recursion would; other pairs go to compare_internal()

static int compare_deep(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx)
{
	pair_frame *stack = NULL;
	unsigned cnt = 0, max = 0;
	int val = 0;

	do {
		if (is_compound(p1) && is_compound(p2)) {
			if (get_arity(p1) != get_arity(p2)) {
				val = get_arity(p1) < get_arity(p2) ? -1 : 1;
				break;
			}

			if ((val = CMP_STRING_TO_STRING(q, p1, p2)) != 0)
				break;

			if ((p1 == p2) && (p1_ctx == p2_ctx))
				continue;

			if ((++q->unify_seen_pairs > UNIFY_MEMO_AFTER)
				&& compound_pair_seen(q, p1, p1_ctx, p2, p2_ctx))
				continue;

			if (!push_pair_frame(&stack, &cnt, &max, p1, p1_ctx, p2, p2_ctx, get_arity(p1))) {
				val = compare_internal(q, p1, p1_ctx, p2, p2_ctx, 0);
				break;
			}
		} else if ((val = compare_internal(q, p1, p1_ctx, p2, p2_ctx, 0)) != 0)
			break;
	} while (next_pair(q, stack, &cnt, &p1, &p1_ctx, &p2, &p2_ctx));

	TPL_free(stack);
	return val;
}

static int compare_lists(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx, unsigned depth)
{
	while (is_iso_list(p1) && is_iso_list(p2)) {
		if ((p1 == p2) && (p1_ctx == p2_ctx))
			return 0;

		if ((++q->unify_seen_pairs > UNIFY_MEMO_AFTER)
		&& compound_pair_seen(q, p1, p1_ctx, p2, p2_ctx))
			return 0;

		cell *c1 = p1 + 1, *c2 = p2 + 1;
		pl_ctx c1_ctx = p1_ctx, c2_ctx = p2_ctx;
		c1 = deref(q, c1, c1_ctx);
		c1_ctx = q->latest_ctx;
		c2 = deref(q, c2, c2_ctx);
		c2_ctx = q->latest_ctx;

		int val = compare_internal(q, c1, c1_ctx, c2, c2_ctx, depth+1);
		if (val) return val;

		p1 = p1 + 1; p1 += p1->num_cells;
		p2 = p2 + 1; p2 += p2->num_cells;
		p1 = deref(q, p1, p1_ctx);
		p1_ctx = q->latest_ctx;
		p2 = deref(q, p2, p2_ctx);
		p2_ctx = q->latest_ctx;
	}

	return compare_internal(q, p1, p1_ctx, p2, p2_ctx, depth+1);
}

static int compare_structs(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx, unsigned depth)
{
	int val = CMP_STRING_TO_STRING(q, p1, p2);
	if (val) return val;

	if ((p1 == p2) && (p1_ctx == p2_ctx))
		return 0;

	if ((++q->unify_seen_pairs > UNIFY_MEMO_AFTER)
		&& compound_pair_seen(q, p1, p1_ctx, p2, p2_ctx))
		return 0;

	uint32_t arity = get_arity(p1);
	p1 = p1 + 1;
	p2 = p2 + 1;

	while (arity--) {
		cell *c1 = p1, *c2 = p2;
		pl_ctx c1_ctx = p1_ctx, c2_ctx = p2_ctx;
		c1 = deref(q, c1, c1_ctx);
		c1_ctx = q->latest_ctx;
		c2 = deref(q, c2, c2_ctx);
		c2_ctx = q->latest_ctx;

		int val = compare_internal(q, c1, c1_ctx, c2, c2_ctx, depth+1);
		if (val) return val;

		p1 += p1->num_cells;
		p2 += p2->num_cells;
	}

	return 0;
}

static int compare_internal(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx, unsigned depth)
{
	if (is_var(p1)) {
		if (is_var(p2)) {
			if (p1_ctx < p2_ctx)
				return -1;

			if (p1_ctx > p2_ctx)
				return 1;

			return p1->var_num < p2->var_num ? -1 : p1->var_num > p2->var_num ? 1 : 0;
		}

		return -1;
	}

	if (is_var(p2))
		return 1;

	if (is_bigint(p1) && is_bigint(p2))
		return mp_int_compare(&p1->val_bigint->ival, &p2->val_bigint->ival);

	if (is_bigint(p1) && is_smallint(p2))
		return mp_int_compare_value(&p1->val_bigint->ival, p2->val_int);

	if (is_bigint(p1) && is_rational(p2)) {
		mpq_t tmp;
		mp_int_init_copy(&tmp.num, &p1->val_bigint->ival);
		mp_int_init_value(&tmp.den, 1);
		int ok = mp_rat_compare(&tmp, &p2->val_bigint->irat);
		mp_rat_clear(&tmp);
		return ok;
	}

	// After a float and before anything not a number, where it came after both
	if (is_bigint(p1))
		return is_float(p2) ? 1 : -1;

	if (is_smallint(p1) && is_rational(p2))
		return -mp_rat_compare_value(&p2->val_bigint->irat, p1->val_int, 1);

	if (is_smallint(p1) && is_bigint(p2))
		return -mp_int_compare_value(&p2->val_bigint->ival, p1->val_int);

	if (is_smallint(p1)) {
		if (is_smallint(p2))
			return p1->val_int < p2->val_int ? -1 : p1->val_int > p2->val_int ? 1 : 0;

		if (is_float(p2))
			return 1;

		return -1;
	}

	if (is_rational(p1) && is_rational(p2))
		return mp_rat_compare(&p1->val_bigint->irat, &p2->val_bigint->irat);

	if (is_rational(p1) && is_bigint(p2)) {
		mpq_t tmp;
		mp_int_init_copy(&tmp.num, &p2->val_bigint->ival);
		mp_int_init_value(&tmp.den, 1);
		int ok = mp_rat_compare(&p1->val_bigint->irat, &tmp);
		mp_rat_clear(&tmp);
		return ok;
	}

	if (is_rational(p1) && is_smallint(p2))
		return mp_rat_compare_value(&p1->val_bigint->irat, p2->val_int, 1);

	// After a float and before anything not a number, where it came after both
	if (is_rational(p1))
		return is_float(p2) ? 1 : -1;

	if (is_float(p1)) {
		// A NaN, which a foreign function can return, is before the other floats, as in SWI: equal to all, it was lost by sort/2.

		if (is_float(p2))
			return p1->val_float < p2->val_float ? -1 : p1->val_float > p2->val_float ? 1
				: !!isnan(p2->val_float) - !!isnan(p1->val_float);

		return -1;
	}

	// A blob comes after the atoms, a handle by type name then address: compare_structs() misread it.

	if (is_blob(p1) || is_blob(p2)) {
		if (!is_blob(p2))
			return is_number(p2) || is_iso_atom(p2) ? 1 : -1;

		if (!is_blob(p1))
			return is_iso_atom(p1) ? -1 : 1;

		if (is_foreign(p1) != is_foreign(p2))
			return is_foreign(p1) ? 1 : -1;

		const blob *b1 = p1->val_blob, *b2 = p2->val_blob;

		if (is_foreign(p1) && (b1->type != b2->type))
			return strcmp(GET_POOL(q, b1->type), GET_POOL(q, b2->type)) < 0 ? -1 : 1;

		const void *a1 = is_foreign(p1) ? (const void*)b1->ptr : (const void*)b1;
		const void *a2 = is_foreign(p2) ? (const void*)b2->ptr : (const void*)b2;
		return a1 < a2 ? -1 : a1 > a2 ? 1 : 0;
	}

	if (is_iso_atom(p1) && is_iso_atom(p2))
		return CMP_STRING_TO_STRING(q, p1, p2);

	// Codes before chars, as their first elements are a number and an atom: both ways round said less

	if (is_codes(p1) && is_string(p2) && !is_codes(p2))
		return -1;

	if (is_codes(p2) && is_string(p1) && !is_codes(p1))
		return 1;

	// A byte string and a text string can hold identical bytes and still
	// be different lists, so the backing store may only be compared when
	// both are walked the same way. Otherwise fall through and go
	// element by element.

	if (is_string(p1) && is_string(p2) && (is_bytes(p1) == is_bytes(p2)))
		return CMP_STRING_TO_STRING(q, p1, p2);

	if (is_iso_atom(p1)) {
		if (is_number(p2))
			return 1;

		return -1;
	}

	if (get_arity(p1) < get_arity(p2))
		return -1;

	if (get_arity(p1) > get_arity(p2))
		return 1;

	if ((is_string(p1) && is_list(p2))
		|| (is_string(p2) && is_list(p1))) {
		PROLOG_LIST_HANDLER(p1);
		PROLOG_LIST_HANDLER(p2);

		while (is_list(p1) && is_list(p2)) {
			cell *c1 = PROLOG_LIST_HEAD(p1);
			c1 = deref(q, c1, p1_ctx);
			pl_ctx c1_ctx = q->latest_ctx;
			cell *c2 = PROLOG_LIST_HEAD(p2);
			c2 = deref(q, c2, p2_ctx);
			pl_ctx c2_ctx = q->latest_ctx;

			int val = compare_internal(q, c1, c1_ctx, c2, c2_ctx, depth+1);
			if (val) return val;

			p1 = PROLOG_LIST_TAIL(p1);
			p1 = deref(q, p1, p1_ctx);
			p1_ctx = q->latest_ctx;
			p2 = PROLOG_LIST_TAIL(p2);
			p2 = deref(q, p2, p2_ctx);
			p2_ctx = q->latest_ctx;
		}

		if (is_list(p1))
			return 1;

		if (is_list(p2))
			return -1;

		return compare_internal(q, p1, p1_ctx, p2, p2_ctx, depth+1);
	}

	// A string against a compound of its arity that isn't a list: by name, a string's being '.', not its text

	if (is_string(p1) || is_string(p2)) {
		const char *s1 = is_string(p1) ? "." : C_STR(q, p1), *s2 = is_string(p2) ? "." : C_STR(q, p2);
		size_t l1 = is_string(p1) ? 1 : C_STRLEN(q, p1), l2 = is_string(p2) ? 1 : C_STRLEN(q, p2);
		int val = memcmp(s1, s2, l1 < l2 ? l1 : l2);

		if (val)
			return val < 0 ? -1 : 1;

		return l1 < l2 ? -1 : l1 > l2 ? 1 : 0;
	}

	if (depth > UNIFY_DEEP)
		return compare_deep(q, p1, p1_ctx, p2, p2_ctx);

	if (is_iso_list(p1) && is_iso_list(p2))
		return compare_lists(q, p1, p1_ctx, p2, p2_ctx, depth+1);

	return compare_structs(q, p1, p1_ctx, p2, p2_ctx, depth+1);
}

int compare(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx)
{
	if (++q->vgen == 0) q->vgen = 1;
	q->unify_seen_used = 0;
	q->unify_seen_pairs = 0;
	return compare_internal(q, p1, p1_ctx, p2, p2_ctx, 0);
}

// Something older now refers into this frame's slots: keep them from recovery and from reuse by a tail call.

void pin_frame(query *q, pl_ctx ctx)
{
	frame *f = GET_FRAME(ctx);
	f->no_recov = true;
	f->heap_pinned = true;
	q->no_recov = true;
}

// A copy kept beyond the call, as an attribute value or a blackboard entry, refers into frames by index: keep
// every one from `from` up alive, since nothing else records the reference.

void pin_refs(query *q, const cell *c, pl_idx num_cells, pl_ctx from)
{
	for (pl_idx i = 0; i < num_cells; i++, c++) {
		if (is_ref(c) && (c->val_ctx >= from))
			pin_frame(q, c->val_ctx);
	}
}

// Only a variable older than the newest choicepoint needs its binding undone: backtracking discards any frame made
// since, and any global slot taken since. An attributed variable's binding is trailed regardless, by the caller, as the
// hooks find it there; they undo no other binding (#1189).

static inline bool needs_trail(query *q, pl_ctx c_ctx, unsigned var_num)
{
	if (c_ctx == q->st.fp)
		return false;

	if (!q->st.cp)
		return false;

	const choice *ch = GET_CURR_CHOICE();

	if (is_global_ctx(c_ctx))
		return global_index(c_ctx, var_num) < ch->st.g_used;

	return c_ctx < ch->st.fp;
}

// Escape (docs/DESIGN-global-vars.md). A term bound into an older variable is copied to the global heap. An unbound frame
// variable in it moves to a global slot; a bound one's value is copied into a fresh one, since moving it would outlast a
// choicepoint that bound it. Nothing then refers into a frame, so frames are recovered or reused as usual.

typedef struct { cell *src; pl_ctx src_ctx, g_ctx; unsigned g_num; } escape_item;

#define ESCAPE_SEEN 8

typedef struct {
	query *q;
	struct { pl_ctx ctx; unsigned var_num; pl_idx gi; } few[ESCAPE_SEEN];
	unsigned nfew;
	skiplist *seen;					// a bound frame variable -> the global slot its value went to, past the few
	escape_item *todo;				// terms still to copy, and the global slot each goes in
	unsigned n, cap;
	cell **moved;					// attribute copies of variables moved out, still naming older frames
	unsigned nmoved, cap_moved;
	bool tail;						// copying out of the current frame for a tail call to reuse it
	bool refused;					// and met an attributed variable of that frame, which cannot move
} escape;

// The global slot a bound frame variable's value already went to in this escape. Most escapes meet a few at most.

static bool escape_seen(escape *x, pl_ctx ctx, unsigned var_num, pl_idx *gi)
{
	for (unsigned i = 0; i < x->nfew; i++) {
		if ((x->few[i].ctx == ctx) && (x->few[i].var_num == var_num)) {
			*gi = x->few[i].gi;
			return true;
		}
	}

	uint64_t key;
	const void *v;

	if (!x->seen || !sl_get(x->seen, var_key(&key, ctx, var_num), &v))
		return false;

	*gi = (pl_idx)(size_t)v;
	return true;
}

static bool escape_saw(escape *x, pl_ctx ctx, unsigned var_num, pl_idx gi)
{
	if (x->nfew < ESCAPE_SEEN) {
		x->few[x->nfew].ctx = ctx;
		x->few[x->nfew].var_num = var_num;
		x->few[x->nfew++].gi = gi;
		return true;
	}

	if (!x->seen && !(x->seen = var_map_create()))
		return false;

	uint64_t key;
	return var_map_app(x->seen, var_key(&key, ctx, var_num), (void*)(size_t)gi);
}

static bool escape_later(escape *x, cell *src, pl_ctx src_ctx, pl_ctx g_ctx, unsigned g_num)
{
	if (x->n == x->cap) {
		unsigned cap = x->cap ? x->cap * 2 : 16;
		escape_item *todo = TPL_realloc(x->todo, sizeof(escape_item) * cap);

		if (!todo)
			return false;

		x->todo = todo;
		x->cap = cap;
	}

	x->todo[x->n++] = (escape_item){src, src_ctx, g_ctx, g_num};
	return true;
}

// A global slot for term t, shared as it is when nothing in it can be recovered - a clause term whose variables are
// permanent or absent, or a copy already, paired as one is with the store - and otherwise filled in once copied. A heap
// term's context says nothing: builtins pair what they build with whatever context they had to hand.

static bool escape_value(escape *x, cell *dst, cell *t, pl_ctx t_ctx, pl_idx *gi)
{
	query *q = x->q;
	pl_ctx g_ctx;
	unsigned g_num;

	if (!alloc_global(q, &g_ctx, &g_num))
		return false;

	*gi = q->st.g_used - 1;

	if (!is_on_heap(q, t) && (is_ground(t) || is_permanent_ctx(t_ctx)))
		make_indirect(&get_slot(q, GET_FRAME(g_ctx), g_num)->c, t, t_ctx);
	else if (!escape_later(x, t, t_ctx, g_ctx, g_num))
		return false;

	make_ref(dst, g_num, g_ctx);
	return true;
}

// An attributed variable moves too when its attributes name nothing of its frame or younger ones but itself. Not
// while a residue scan reads its frame's entries.

static bool attrs_can_move(query *q, const cell *attrs, pl_ctx ctx, unsigned n)
{
	if (q->residue_depth || q->residue_sticky)
		return false;

	const cell *c = attrs;

	for (pl_idx i = 0; i < attrs->num_cells; i++, c++) {
		if (is_indirect(c))
			return false;

		if (!is_var(c))
			continue;

		if (!is_ref(c))
			return false;

		if ((c->val_ctx == ctx) && (c->var_num == n))
			continue;

		if ((c->val_ctx >= ctx) && !is_permanent_ctx(c->val_ctx))
			return false;
	}

	return true;
}

// Attributed variable n of frame ctx, slot cell c, to a global slot, c left referring there. Its attributes go in a
// copy of their own, as put_atts/2 keeps them: they may be on the frame's heap, which goes with it. The copy names
// the variable where it went, and the slot is trailed as put_atts/2 trails one, for the toplevel's residue scan.
// Under a choicepoint, as a clause's while its head is matched, the move is trailed too, marked so no hook takes it
// for a binding. Variables of older frames the copy names escape too, in escape_done(): a tail call reusing one of
// those frames would otherwise change what the attributes name.

static bool move_attributed(escape *x, cell *c, pl_ctx ctx, unsigned n, pl_ctx *g_ctx, unsigned *g_num)
{
	query *q = x->q;
	const cell *attrs = c->val_attrs;
	cell *l = TPL_malloc(sizeof(cell)*attrs->num_cells);

	if (!l)
		return false;

	dup_cells(l, attrs, attrs->num_cells);

	if (!undo_on_backtrack(q, l, UNDO_CELLS)) {
		unshare_cells(l, l->num_cells);
		TPL_free(l);
		return false;
	}

	if (!alloc_global(q, g_ctx, g_num))
		return false;

	cell *a = l;
	bool older = false;

	for (pl_idx i = 0; i < l->num_cells; i++, a++) {
		if (is_var(a) && (a->val_ctx == ctx) && (a->var_num == n)) {
			a->val_ctx = *g_ctx;
			a->var_num = *g_num;
		} else if (is_ref(a) && !is_permanent_ctx(a->val_ctx))
			older = true;
	}

	if (older) {
		if (x->nmoved == x->cap_moved) {
			unsigned cap = x->cap_moved ? x->cap_moved * 2 : 8;
			cell **moved = TPL_realloc(x->moved, sizeof(cell*) * cap);

			if (!moved)
				return false;

			x->moved = moved;
			x->cap_moved = cap;
		}

		x->moved[x->nmoved++] = l;
	}

	get_slot(q, GET_FRAME(*g_ctx), *g_num)->c.val_attrs = l;

	if (!add_trail(q, *g_ctx, *g_num, NULL))
		return false;

	if (needs_trail(q, ctx, n) && !add_trail(q, ctx, n, (cell*)((uintptr_t)c->val_attrs | TRAIL_MOVE_BIT)))
		return false;

	make_ref(c, *g_num, *g_ctx);
	return true;
}

// What stands in a copy for variable n of frame ctx: a ref to where it lives for good.

static bool escape_var(escape *x, cell *dst, pl_ctx ctx, unsigned n)
{
	query *q = x->q;

	while (!is_permanent_ctx(ctx)) {
		cell *c = &get_slot(q, GET_FRAME(ctx), n)->c;

		if (is_ref(c)) {
			ctx = c->val_ctx;
			n = c->var_num;
			continue;
		}

		// Otherwise an attributed one stays where it is, its frame pinned as before escapes.

		if (is_empty(c) && c->val_attrs && !attrs_can_move(q, c->val_attrs, ctx, n)) {
			if (x->tail && (ctx == q->st.cur_ctx))
				x->refused = true;

			pin_frame(q, ctx);
			break;
		}

		if (is_empty(c) && c->val_attrs) {
			pl_ctx g_ctx;
			unsigned g_num;

			if (!move_attributed(x, c, ctx, n, &g_ctx, &g_num))
				return false;

			make_ref(dst, g_num, g_ctx);
			return true;
		}

		if (is_empty(c)) {
			pl_ctx g_ctx;
			unsigned g_num;

			if (needs_trail(q, ctx, n) && !add_trail(q, ctx, n, c->val_attrs))
				return false;

			if (!alloc_global(q, &g_ctx, &g_num))
				return false;

			make_ref(c, g_num, g_ctx);
			make_ref(dst, g_num, g_ctx);
			return true;
		}

		if (!is_indirect(c)) {
			*dst = *c;
			share_cell(dst);
			return true;
		}

		pl_idx gi;

		if (escape_seen(x, ctx, n, &gi)) {
			pl_ctx g_ctx;
			unsigned g_num;
			global_slot(gi, &g_ctx, &g_num);
			make_ref(dst, g_num, g_ctx);
			return true;
		}

		if (!escape_value(x, dst, c->val_ptr, c->val_ctx, &gi))
			return false;

		// A frame no choicepoint outlives can refer to the copy itself, so later escapes share it rather than copy
		// again. Under a choicepoint the slot keeps its value: backtracking would take the copy but not the reference.

		if (ctx >= (q->st.cp ? GET_CURR_CHOICE()->st.fp : FIRST_STACK_FRAME)) {
			*c = *dst;
			return true;
		}

		return escape_saw(x, ctx, n, gi);
	}

	make_ref(dst, n, ctx);
	return true;
}

static bool escape_push(query *q, const cell *c)
{
	if (q->esc_len == q->esc_cap) {
		pl_idx cap = q->esc_cap ? q->esc_cap * 2 : 64;
		cell *buf = TPL_realloc(q->esc_buf, sizeof(cell) * cap);

		if (!buf)
			return false;

		q->esc_buf = buf;
		q->esc_cap = cap;
	}

	q->esc_buf[q->esc_len++] = *c;
	return true;
}

// A compound escape_cells() is inside: where its copy starts and what of it is left. A list's run of '.' cells is one.

typedef struct escape_frame_ { const cell *next; pl_idx start; unsigned left; bool list; } escape_frame;

static bool escape_enter(query *q, const cell *next, pl_idx start, unsigned left, bool list)
{
	if (q->esc_depth == q->esc_frames_cap) {
		pl_idx cap = q->esc_frames_cap ? q->esc_frames_cap * 2 : 64;
		escape_frame *frames = TPL_realloc(q->esc_frames, sizeof(escape_frame) * cap);

		if (!frames)
			return false;

		q->esc_frames = frames;
		q->esc_frames_cap = cap;
	}

	q->esc_frames[q->esc_depth++] = (escape_frame){next, start, left, list};
	return true;
}

// Term src into the scratch buffer, each variable in it a ref to global storage. Walked by structure, not copied cell
// by cell: a list in a clause keeps its full size only in its first cell, so a tail taken from one has to be measured.
// The walk keeps its own stack, as a term can nest deeper than the C stack would allow.

static bool escape_cells(escape *x, const cell *src, pl_ctx ctx)
{
	query *q = x->q;
	q->esc_depth = 0;

	for (;;) {
		cell c;

		if (is_var(src)) {
			if (!escape_var(x, &c, is_ref(src) ? src->val_ctx : ctx, src->var_num) || !escape_push(q, &c))
				return false;
		} else if (is_indirect(src)) {
			pl_idx gi;

			if (!escape_value(x, &c, src->val_ptr, src->val_ctx, &gi) || !escape_push(q, &c))
				return false;
		} else if (!is_compound(src)) {
			c = *src;
			share_cell(&c);

			if (!escape_push(q, &c))
				return false;
		} else if (is_iso_list(src)) {
			if (!escape_enter(q, src, q->esc_len, 1, true))
				return false;
		} else if (!escape_enter(q, src + 1, q->esc_len, get_arity(src), false) || !escape_push(q, src))
			return false;

		// Next, the innermost compound's next argument, or its list's next head or final tail. One walked to its end
		// gets its size, every '.' cell of a list its own.

		for (src = NULL; !src;) {
			if (!q->esc_depth)
				return true;

			escape_frame *f = &q->esc_frames[q->esc_depth - 1];

			if (f->left && !f->list) {
				src = f->next;
				f->next += f->next->num_cells;
				f->left--;
			} else if (f->left && is_iso_list(f->next)) {
				const cell *l = f->next;

				if (!escape_push(q, l))
					return false;

				f->next = l + 1 + l[1].num_cells;
				src = l + 1;
			} else if (f->left) {
				src = f->next;
				f->left = 0;
			} else if (!f->list) {
				q->esc_buf[f->start].num_cells = q->esc_len - f->start;
				q->esc_depth--;
			} else {
				cell *l = q->esc_buf + f->start;
				pl_idx left = q->esc_len - f->start;

				while (is_iso_list(l)) {
					l->num_cells = left;
					left -= 1 + l[1].num_cells;
					l += 1 + l[1].num_cells;
				}

				q->esc_depth--;
			}
		}
	}
}

// A copy of term src on the global heap.

static cell *escape_block(escape *x, const cell *src, pl_ctx src_ctx)
{
	query *q = x->q;
	q->esc_len = 0;

	if (!escape_cells(x, src, src_ctx))
		return NULL;

	cell *dst = alloc_gheap(q, q->esc_len);

	if (!dst)
		return NULL;

	memcpy(dst, q->esc_buf, sizeof(cell) * q->esc_len);
	return dst;
}

// Copy the terms escape_value() left to later into their global slots, move out what moved attributes name in older
// frames, and let the escape go.

static bool escape_done(escape *x, bool ok)
{
	query *q = x->q;

	while (ok && (x->n || x->nmoved)) {
		if (x->nmoved) {
			cell *a = x->moved[--x->nmoved];

			for (pl_idx i = 0, num_cells = a->num_cells; ok && (i < num_cells); i++, a++) {
				cell dst;

				if (!is_ref(a) || is_permanent_ctx(a->val_ctx))
					continue;

				if ((ok = escape_var(x, &dst, a->val_ctx, a->var_num)))
					*a = dst;
			}

			continue;
		}

		const escape_item w = x->todo[--x->n];
		cell *blk = escape_block(x, w.src, w.src_ctx);

		if (blk)
			make_indirect(&get_slot(q, GET_FRAME(w.g_ctx), w.g_num)->c, blk, KEPT_CTX);
		else
			ok = false;
	}

	if (x->seen)
		sl_destroy(x->seen);

	TPL_free(x->todo);
	TPL_free(x->moved);
	return ok;
}

cell *globalize(query *q, cell *v, pl_ctx v_ctx)
{
	escape x = {.q = q, .nfew = 0};
	cell *root = escape_block(&x, v, v_ctx);
	return escape_done(&x, root != NULL) ? root : NULL;
}

// Global slot g takes binding v, which a frame variable moved there for the hooks had: what it names in a frame is
// moved or copied out first, as set_var() would for an older variable, or g would name that frame by index.

bool bind_global(query *q, cell *g, const cell *v)
{
	if (is_ref(v) && !is_permanent_ctx(v->val_ctx)) {
		escape x = {.q = q, .nfew = 0};
		cell dst;
		bool ok = escape_var(&x, &dst, v->val_ctx, v->var_num);

		if (!escape_done(&x, ok))
			return false;

		*g = dst;
		return true;
	}

	if (is_indirect(v)) {
		cell *t = v->val_ptr;
		const bool shared = !is_on_heap(q, t) && (is_permanent_ctx(v->val_ctx) || is_ground(t));

		if (!shared) {
			cell *blk = globalize(q, t, v->val_ctx);

			if (!blk)
				return false;

			make_indirect(g, blk, KEPT_CTX);
			return true;
		}
	}

	*g = *v;
	return true;
}

// A tail call is to reuse the current frame, and head unification left the new frame's slots referring into it, which
// vetoed the call: copy out what they refer to there, as the WAM's put_unsafe_value and put_structure would have. The
// copy is an escape like any other, as the frames below this one that no return passes through may be dropped too.

bool globalize_tail_call(query *q, unsigned num_vars)
{
	const pl_ctx cur = q->st.cur_ctx;
	const frame *f_new = GET_NEW_FRAME();
	escape x = {.q = q, .nfew = 0, .tail = true};
	bool ok = true;

	for (unsigned i = 0; ok && (i < num_vars); i++) {
		cell *c = &get_slot(q, f_new, i)->c;

		if (is_ref(c) && (c->val_ctx == cur)) {
			cell dst;

			if ((ok = escape_var(&x, &dst, c->val_ctx, c->var_num)))
				*c = dst;
		} else if (is_indirect(c) && (c->val_ctx == cur)) {
			cell *blk = escape_block(&x, c->val_ptr, c->val_ctx);

			if (blk)
				make_indirect(c, blk, KEPT_CTX);
			else
				ok = false;
		}
	}

	// The copy is finished either way, so every slot it took holds its value; a refusal only keeps the frame.

	return escape_done(&x, ok) && !x.refused;
}

// An attribute value get_atts/2 gave out, off the heap and paired with its variable's frame: it names variables by index,
// where a clause term names them by slot. Either kind has only one kind of variable, so the first one tells.

static bool names_by_index(const cell *t)
{
	if (is_ground(t))
		return false;

	for (pl_idx i = 0, n = t->num_cells; i < n; i++, t++) {
		if (is_var(t))
			return is_ref(t);
	}

	return false;
}

// A cut is to move the current frame down over frames lo and up, which its call ended (collapse_cut_frame()): copy out
// what its slots refer to in them, or on the heap built since lo began, which can name them by index or be wound back,
// and attribute values naming variables by index, which the move would leave naming the frame's old place.

bool globalize_collapse(query *q, pl_ctx lo)
{
	const pl_ctx cur = q->st.cur_ctx;
	const frame *f = GET_CURR_FRAME(), *f_lo = GET_FRAME(lo);
	escape x = {.q = q, .nfew = 0};
	bool ok = true;

	for (unsigned i = 0; ok && (i < f->actual_slots); i++) {
		cell *c = &get_slot(q, f, i)->c;
		const bool below = (is_ref(c) || is_indirect(c)) && (c->val_ctx >= lo) && (c->val_ctx < cur);

		if (is_ref(c) && below) {
			cell dst;

			if ((ok = escape_var(&x, &dst, c->val_ctx, c->var_num)))
				*c = dst;
		} else if (is_indirect(c)
			&& (below || is_heap_since(q, f_lo, c->val_ptr) || ((c->val_ctx == cur) && names_by_index(c->val_ptr)))) {
			cell *blk = escape_block(&x, c->val_ptr, c->val_ctx);

			if (blk)
				make_indirect(c, blk, KEPT_CTX);
			else
				ok = false;
		}
	}

	return escape_done(&x, ok);
}

static bool set_var(query *q, const cell *c, pl_ctx c_ctx, cell *v, pl_ctx v_ctx)
{
	frame *f = GET_FRAME(c_ctx);
	slot *e = get_slot(q, f, c->var_num);

	// A builtin unifying two of its arguments that are the same variable passes the second one already bound: its
	// value is not attributes.

	cell *c_attrs = is_empty(&e->c) || is_var(&e->c) ? e->c.val_attrs : NULL;

	if (is_managed(v) || c_attrs || needs_trail(q, c_ctx, c->var_num)) {
		if (!add_trail(q, c_ctx, c->var_num, c_attrs))
			return false;
	}

	if (c_attrs)
		q->run_hook = true;

	// An attributed variable of a younger frame moves out where it can, as an escaping one does, not pinning it. What
	// its attributes name in older frames moves out once this binding is made, so this very variable names where it went.

	if (is_var(v) && (v_ctx > c_ctx) && !is_permanent_ctx(v_ctx)) {
		cell *vc = &get_slot(q, GET_FRAME(v_ctx), v->var_num)->c;

		if (is_empty(vc) && vc->val_attrs && attrs_can_move(q, vc->val_attrs, v_ctx, v->var_num)) {
			escape x = {.q = q, .nfew = 0};
			pl_ctx g_ctx;
			unsigned g_num;

			if (!move_attributed(&x, vc, v_ctx, v->var_num, &g_ctx, &g_num)) {
				escape_done(&x, false);
				return false;
			}

			make_ref(&e->c, g_num, g_ctx);
			return escape_done(&x, true);
		}
	}

	if (is_var(v)) {
		make_ref(&e->c, v->var_num, v_ctx);

		// A new frame's variable bound to one of the current frame's: a tail call would reuse the current frame.

		if ((c_ctx == q->st.fp)
			&& (c_ctx != v_ctx) && (v_ctx >= q->st.cur_ctx)
			&& !is_temporary(c) && !is_void(c)
			) {
			q->no_tco = true;
			q->total_no_recovs++;
		}

		if (v_ctx > c_ctx)
			pin_frame(q, v_ctx);
	} else if (is_compound(v)) {
		const bool pin_query = (v_ctx >= q->st.cur_ctx) && (c_ctx != v_ctx);
		const bool pin_cur = c_ctx < q->st.cur_ctx;
		const bool pin_v = v_ctx > c_ctx;

		if (!pin_query && !pin_cur && !pin_v) {
			make_indirect(&e->c, v, v_ctx);
			return true;
		}

		// A ground term off the heap refers into no frame and no trim can take it. Only looked for once a pin would follow.

		const bool on_heap = is_on_heap(q, v);

		if (is_ground(v) && !on_heap) {
			make_indirect(&e->c, v, v_ctx);
			return true;
		}

		// A term that would pin a frame is copied out of it instead, bar the frames of attributed variables in it. A
		// clause term of a frame no younger than the variable needs neither: its variables outlive the binding, and
		// whatever they are bound to was copied out when it was bound. A heap term is copied whatever its context says;
		// a copy, paired with the store, never is.

		if ((pin_v || pin_cur) && (on_heap || (pin_v && !is_permanent_ctx(v_ctx)))) {
			cell *blk = globalize(q, v, v_ctx);

			if (!blk)
				return false;

			// The term held this very variable and moved it: bind the global slot it moved to.

			cell *t = &e->c;

			if (is_ref(t))
				t = &get_slot(q, GET_FRAME(t->val_ctx), t->var_num)->c;

			make_indirect(t, blk, KEPT_CTX);
			return true;
		}

		make_indirect(&e->c, v, v_ctx);

		if (pin_query) {
			q->no_tco = true;
			q->total_no_recovs++;
		}
	} else {
		e->c = *v;
		share_cell(v);
		if (is_managed(v)) note_managed_slot(q, f, c_ctx);
	}

	return true;
}

void reset_var(query *q, const cell *c, pl_ctx c_ctx, cell *v, pl_ctx v_ctx)
{
	frame *f = GET_FRAME(c_ctx);
	slot *e = get_slot(q, f, c->var_num);
	share_cell(v);
	unshare_cell(&e->c);
	e->c = *v;
	if (is_managed(v)) note_managed_slot(q, f, c_ctx);
}

static bool unify_internal(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx, unsigned depth);

// p1 is the string and p2 the list. When the list was the caller's p1, the goal's side in a head match, a variable
// of it bound here is one of the goal's, which commit_frame() must hear of through has_vars, as unify_internal() does.

static bool unify_string_to_list(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx, bool list_was_p1)
{
	PROLOG_LIST_HANDLER(p1);
	PROLOG_LIST_HANDLER(p2);

	while (is_list(p1) && is_list(p2)) {
		cell *c1 = PROLOG_LIST_HEAD(p1);
		cell *c2 = PROLOG_LIST_HEAD(p2);

		pl_ctx c1_ctx = p1_ctx;
		c2 = deref(q, c2, p2_ctx);
		pl_ctx c2_ctx = q->latest_ctx;

		if (list_was_p1 && is_var(c2))
			q->has_vars = true;

		if (!unify_internal(q, c1, c1_ctx, c2, c2_ctx, 0))
			return false;

		c1 = PROLOG_LIST_TAIL(p1);
		c2 = PROLOG_LIST_TAIL(p2);

		p1 = c1;
		p2 = deref(q, c2, p2_ctx);
		p2_ctx = q->latest_ctx;
	}

	if (list_was_p1 && is_var(p2))
		q->has_vars = true;

	return unify_internal(q, p1, p1_ctx, p2, p2_ctx, 0);
}

static bool unify_integers(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx, unsigned depth)
{
	if (is_bigint(p1)) {
		if (is_rational(p2)) {
			mpq_t tmp;
			mp_int_init_copy(&tmp.num, &p1->val_bigint->ival);
			mp_int_init_value(&tmp.den, 1);
			bool ok = !mp_rat_compare(&p2->val_bigint->irat, &tmp);
			mp_rat_clear(&tmp);
			return ok;
		}

		if (is_bigint(p2))
			return !mp_int_compare(&p1->val_bigint->ival, &p2->val_bigint->ival);

		if (is_smallint(p2))
			return !mp_int_compare_value(&p1->val_bigint->ival, p2->val_int);

		return false;
	}

	if (is_rational(p2))
		return !mp_rat_compare_value(&p2->val_bigint->irat, p1->val_int, 1);

	if (is_bigint(p2))
		return !mp_int_compare_value(&p2->val_bigint->ival, p1->val_int);

	if (p2->tag == TAG_INT)
		return p1->val_int == p2->val_int;

	return false;
}

static bool unify_rationals(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx, unsigned depth)
{
	if (is_rational(p1) && is_rational(p2))
		return !mp_rat_compare(&p1->val_bigint->irat, &p2->val_bigint->irat);

	if (is_rational(p1) && is_bigint(p2)) {
		mpq_t tmp;
		mp_int_init_copy(&tmp.num, &p2->val_bigint->ival);
		mp_int_init_value(&tmp.den, 1);
		bool ok = !mp_rat_compare(&p1->val_bigint->irat, &tmp);
		mp_rat_clear(&tmp);
		return ok;
	}

	if (is_rational(p1) && is_integer(p2))
		return !mp_rat_compare_value(&p1->val_bigint->irat, p2->val_int, 1);

	return false;
}

static bool unify_floats(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx, unsigned depth)
{
	if (is_float(p2))
		return p1->val_float == p2->val_float;

	return false;
}

static bool unify_cstrings(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx, unsigned depth)
{
	if (is_cstring(p2) && (C_STRLEN(q, p1) == C_STRLEN(q, p2)))
		return !memcmp(C_STR(q, p1), C_STR(q, p2), C_STRLEN(q, p1));

	if (is_interned(p2) && !get_arity(p2) && (C_STRLEN(q, p1) == C_STRLEN(q, p2)))
		return !memcmp(C_STR(q, p1), GET_POOL(q, p2->val_off), C_STRLEN(q, p1));

	return false;
}

// Probe for (c1,ctx1)/(c2,ctx2). Returns the slot to use and sets
// *found. Entries from an earlier compare/unify operation have a stale
// generation and read as empty, which is safe with linear probing: an
// entry inserted this generation can never sit behind a stale slot in
// its own probe chain, because insertion would have stopped there.
//
// Terminates because the caller keeps at least half the table free.

static unsigned unify_seen_slot(const unify_seen_pair *tab, unsigned size,
	cell *c1, pl_ctx ctx1, cell *c2, pl_ctx ctx2, uint32_t gen, bool *found)
{
	uintptr_t h = ((uintptr_t)c1 >> 3) ^ ((uintptr_t)c2 >> 2)
		^ ((uintptr_t)ctx1 << 9) ^ (uintptr_t)ctx2;
	unsigned i = (unsigned)(h & (size - 1));

	while (tab[i].gen == gen) {
		if ((tab[i].c1 == c1) && (tab[i].c2 == c2)
			&& (tab[i].ctx1 == ctx1) && (tab[i].ctx2 == ctx2)) {
			*found = true;
			return i;
		}

		i = (i + 1) & (size - 1);
	}

	*found = false;
	return i;
}

// Allocate, or double and rehash the live entries. False on OOM, where
// the caller skips the memo: slower, never wrong.

static bool unify_seen_grow(query *q)
{
	unsigned newsize = q->unify_seen_size ? q->unify_seen_size * 2 : UNIFY_SEEN_SIZE;
	unify_seen_pair *tab = TPL_calloc(newsize, sizeof(unify_seen_pair));

	if (!tab)
		return false;

	for (unsigned i = 0; i < q->unify_seen_size; i++) {
		unify_seen_pair *p = &q->unify_seen[i];

		if (p->gen != q->vgen)
			continue;

		bool found = false;
		unsigned j = unify_seen_slot(tab, newsize, p->c1, p->ctx1, p->c2, p->ctx2, q->vgen, &found);
		tab[j] = *p;
	}

	TPL_free(q->unify_seen);
	q->unify_seen = tab;
	q->unify_seen_size = newsize;
	return true;
}

// True if this compound pair was already visited by the current
// compare/unify operation; otherwise record it.

static bool compound_pair_seen(query *q, cell *c1, pl_ctx ctx1, cell *c2, pl_ctx ctx2)
{
	if (((q->unify_seen_used + 1) * 2) > q->unify_seen_size) {
		if (!unify_seen_grow(q))
			return false;
	}

	bool found = false;
	unsigned i = unify_seen_slot(q->unify_seen, q->unify_seen_size, c1, ctx1, c2, ctx2, q->vgen, &found);

	if (found)
		return true;

	unify_seen_pair *p = &q->unify_seen[i];
	p->c1 = c1;
	p->c2 = c2;
	p->ctx1 = ctx1;
	p->ctx2 = ctx2;
	p->gen = q->vgen;
	q->unify_seen_used++;
	return false;
}

static bool unify_lists(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx, unsigned depth)
{
	if ((p1 == p2) && (p1_ctx == p2_ctx))
		return true;

	if ((++q->unify_seen_pairs > UNIFY_MEMO_AFTER)
		&& compound_pair_seen(q, p1, p1_ctx, p2, p2_ctx))
		return true;

	// Brent's cycle detection on the walk: two cyclic lists repeat a pair of cells, so compare each pair against a
	// checkpoint moved at every power of two. A repeat means the rest is a lap already unified.

	const cell *save1 = NULL, *save2 = NULL;
	pl_ctx save1_ctx = 0, save2_ctx = 0;
	unsigned lap = 0, power = 1;

	while (is_iso_list(p1) && is_iso_list(p2)) {
		cell *c1 = deref(q, p1 + 1, p1_ctx);
		pl_ctx c1_ctx = q->latest_ctx;
		cell *c2 = deref(q, p2 + 1, p2_ctx);
		pl_ctx c2_ctx = q->latest_ctx;

		if (!unify_internal(q, c1, c1_ctx, c2, c2_ctx, depth+1))
			return false;

		p1 = p1 + 1; p1 += p1->num_cells;
		p2 = p2 + 1; p2 += p2->num_cells;
		p1 = deref(q, p1, p1_ctx);
		p1_ctx = q->latest_ctx;
		p2 = deref(q, p2, p2_ctx);
		p2_ctx = q->latest_ctx;

		if ((p1 == save1) && (p2 == save2) && (p1_ctx == save1_ctx) && (p2_ctx == save2_ctx))
			return true;

		if (++lap == power) {
			save1 = p1; save1_ctx = p1_ctx;
			save2 = p2; save2_ctx = p2_ctx;
			power *= 2;
			lap = 0;
		}
	}

	return unify_internal(q, p1, p1_ctx, p2, p2_ctx, depth+1);
}

// The arguments of two compounds already known to share a functor and an arity.

static bool unify_args(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx, uint32_t arity, unsigned depth)
{
	if ((p1 == p2) && (p1_ctx == p2_ctx))
		return true;

	if ((++q->unify_seen_pairs > UNIFY_MEMO_AFTER)
		&& compound_pair_seen(q, p1, p1_ctx, p2, p2_ctx))
		return true;

	p1++; p2++;

	while (arity--) {
		cell *c1 = deref(q, p1, p1_ctx);
		pl_ctx c1_ctx = q->latest_ctx;
		cell *c2 = deref(q, p2, p2_ctx);
		pl_ctx c2_ctx = q->latest_ctx;

		if (!unify_internal(q, c1, c1_ctx, c2, c2_ctx, depth+1))
			return false;

		p1 += p1->num_cells;
		p2 += p2->num_cells;
	}

	return true;
}

static bool unify_structs(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx, unsigned depth)
{
	const uint32_t arity = get_arity(p1);

	if ((arity != get_arity(p2)) || (p1->val_off != p2->val_off))
		return false;

	return unify_args(q, p1, p1_ctx, p2, p2_ctx, arity, depth);
}

static bool unify_var(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx, unsigned depth)
{
	bool occurs = q->flags.occurs_check != OCCURS_CHECK_FALSE;
	bool check = occurs || (q->sto_watch && !q->sto_seen);
	bool was_cyclic = check && is_cyclic_term(q, p2, p2_ctx);

	if (!set_var(q, p1, p1_ctx, p2, p2_ctx))
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

	if (check && !was_cyclic && is_cyclic_term(q, p2, p2_ctx)) {
		if (q->sto_watch)
			q->sto_seen = true;

		if (occurs) {
			q->cycle_error = 1;
			return false;
		}
	}

	return true;
}

static bool unify_interned(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx, unsigned depth)
{
	if (is_iso_list(p1) && is_iso_list(p2))
		return unify_lists(q, p1, p1_ctx, p2, p2_ctx, depth);

	if (get_arity(p1) || get_arity(p2))
		return unify_structs(q, p1, p1_ctx, p2, p2_ctx, depth+1);

	if (is_interned(p2))
		return p1->val_off == p2->val_off;

	if (is_cstring(p2) && (C_STRLEN(q, p1) == C_STRLEN(q, p2)))
		return !memcmp(C_STR(q, p2), GET_POOL(q, p1->val_off), C_STRLEN(q, p1));

	return false;
}

struct dispatch {
	uint8_t tag;
	bool (*fn)(query*, cell*, pl_ctx, cell*, pl_ctx, unsigned);
};

static bool unify_blobs(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx, unsigned depth)
{
	(void)q; (void)p1_ctx; (void)p2_ctx; (void)depth;

	if (!is_blob(p2))
		return false;

	if (p1->val_blob == p2->val_blob)
		return true;

	// Two foreign handles of one type for one object are the same handle

	return is_foreign(p1) && is_foreign(p2)
		&& (p1->val_blob->type == p2->val_blob->type) && (p1->val_blob->ptr == p2->val_blob->ptr);
}

// deref() resolves indirects, so unify_internal() should never see one.
// Present so the table covers every tag rather than reading past its
// end - see the note on g_disp below.

static bool unify_indirects(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx, unsigned depth)
{
	(void)q; (void)p1; (void)p1_ctx; (void)p2; (void)p2_ctx; (void)depth;
	return false;
}

static const struct dispatch g_disp[] =
{
	{TAG_EMPTY, NULL},
	{TAG_VAR, NULL},
	{TAG_INTERNED, unify_interned},
	{TAG_CSTR, unify_cstrings},
	{TAG_INT, unify_integers},
	{TAG_FLOAT, unify_floats},
	{TAG_RATIONAL, unify_rationals},
	{TAG_INDIRECT, unify_indirects},
	{TAG_BLOB, unify_blobs},
	{0}
};

// Compounds past UNIFY_DEEP, unified left to right as the recursion would; other pairs go to unify_internal()

static bool unify_deep(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx)
{
	pair_frame *stack = NULL;
	unsigned cnt = 0, max = 0;
	bool ok = true;

	do {
		if (is_interned(p1) && is_interned(p2) && (get_arity(p1) || get_arity(p2))) {
			const uint32_t arity = get_arity(p1);

			if ((arity != get_arity(p2)) || (p1->val_off != p2->val_off)) {
				ok = false;
				break;
			}

			if ((p1 == p2) && (p1_ctx == p2_ctx))
				continue;

			if ((++q->unify_seen_pairs > UNIFY_MEMO_AFTER)
				&& compound_pair_seen(q, p1, p1_ctx, p2, p2_ctx))
				continue;

			if (!push_pair_frame(&stack, &cnt, &max, p1, p1_ctx, p2, p2_ctx, arity)) {
				q->cycle_error++;
				q->unify_too_deep = true;
				ok = false;
				break;
			}
		} else if (!unify_internal(q, p1, p1_ctx, p2, p2_ctx, 2)) {
			ok = false;
			break;
		}
	} while (next_pair(q, stack, &cnt, &p1, &p1_ctx, &p2, &p2_ctx));

	TPL_free(stack);
	return ok;
}

static bool unify_internal(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx, unsigned depth)
{
	// Most of what head matching unifies is leaves: two atoms, or two small integers. Both walked
	// every tag test below and then dispatched, to end up comparing one field. Answer them here.

	if (is_interned(p1) && is_interned(p2) && !get_arity(p1) && !get_arity(p2))
		return p1->val_off == p2->val_off;

	if (is_smallint(p1) && is_smallint(p2))
		return get_smallint(p1) == get_smallint(p2);

	// Two interned cells settle it between them: neither can be a variable or a string, so the
	// tests below cannot change the answer, and the functor decides it before any dispatch.
	// Same shape, same work as unify_interned() reaching unify_lists()/unify_structs(), minus
	// asking again what we already know. The depth guard is the one thing that has to stay.

	if (is_interned(p1) && is_interned(p2)) {
		const uint32_t arity = get_arity(p1);

		if ((arity != get_arity(p2)) || (p1->val_off != p2->val_off))
			return false;

		if (depth > UNIFY_DEEP)
			return unify_deep(q, p1, p1_ctx, p2, p2_ctx);

		if ((p1->val_off == g_dot_s) && (arity == 2))
			return unify_lists(q, p1, p1_ctx, p2, p2_ctx, depth);

		return unify_args(q, p1, p1_ctx, p2, p2_ctx, arity, depth+1);
	}

	if (is_var(p1) && is_var(p2)) {
		// Var-var with exactly one side attributed: bind the plain var
		// to the attributed one so the attributes remain visible on the
		// surviving root (SICStus attvar semantics - no hook fires for
		// attvar/plain-var unification). If the attributed var lives in
		// a younger frame, set_var() pins that frame.
		const slot *e1 = get_slot(q, GET_FRAME(p1_ctx), p1->var_num);
		const slot *e2 = get_slot(q, GET_FRAME(p2_ctx), p2->var_num);
		bool a1 = !is_ref(&e1->c) && e1->c.val_attrs != NULL;
		bool a2 = !is_ref(&e2->c) && e2->c.val_attrs != NULL;

		if (a1 && !a2) {
			if (!set_var(q, p2, p2_ctx, p1, p1_ctx))
				return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

			return true;
		}

		if (a2 && !a1) {
			if (!set_var(q, p1, p1_ctx, p2, p2_ctx))
				return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

			return true;
		}

		bool ok;

		if (p2_ctx > p1_ctx)
			ok = set_var(q, p2, p2_ctx, p1, p1_ctx);
		else if (p2_ctx < p1_ctx)
			ok = set_var(q, p1, p1_ctx, p2, p2_ctx);
		else if (p2->var_num > p1->var_num)
			ok = set_var(q, p2, p2_ctx, p1, p1_ctx);
		else if (p2->var_num < p1->var_num)
			ok = set_var(q, p1, p1_ctx, p2, p2_ctx);
		else
			ok = true;

		if (!ok)
			return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

		return true;
	}

	if (is_var(p2)) {
		return unify_var(q, p2, p2_ctx, p1, p1_ctx, depth);
	} else if (is_var(p1)) {
		if (depth > 1)
			q->has_vars = true;

		return unify_var(q, p1, p1_ctx, p2, p2_ctx, depth);
	}

	if (is_codes(p1) && is_string(p2) && !is_codes(p2))
		return false;

	if (is_codes(p2) && is_string(p1) && !is_codes(p1))
		return false;

	if (is_string(p1)) {
		if (is_string(p2)) {
			if (is_bytes(p1) == is_bytes(p2))
				return unify_cstrings(q, p1, p1_ctx, p2, p2_ctx, depth);

			return unify_string_to_list(q, p1, p1_ctx, p2, p2_ctx, false);
		}

		if (is_iso_list(p2))
			return unify_string_to_list(q, p1, p1_ctx, p2, p2_ctx, false);

		return false;
	}

	if (is_string(p2)) {
		if (is_iso_list(p1))
			return unify_string_to_list(q, p2, p2_ctx, p1, p1_ctx, true);

		return false;
	}

	if (depth > UNIFY_DEEP)
		return unify_deep(q, p1, p1_ctx, p2, p2_ctx);

	return g_disp[p1->tag].fn(q, p1, p1_ctx, p2, p2_ctx, depth);
}

static inline void unify_start(query *q)
{
	q->has_vars = q->no_recov = q->no_tco = false;

	// A builtin may unify several times: a hook an earlier unify() flagged stays pending, from where it started, until
	// it runs or undo_me() takes its binding back.

	if (!q->run_hook)
		q->before_hook_tp = q->st.tp;

	if (++q->vgen == 0) q->vgen = 1;

	// The memo is keyed by vgen, so every entry is invalidated by the
	// bump above and the table is reused as-is; only the occupancy
	// count has to reset, and doing it here keeps that branch out of
	// compound_pair_seen()'s per-pair path.

	q->unify_seen_used = 0;
	q->unify_seen_pairs = 0;
}

static inline bool unify_finish(query *q, bool ok, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx)
{
	if (q->cycle_error) {
		if (q->unify_too_deep) {
			q->unify_too_deep = false;
			q->run_hook = false;
			return throw_error(q, p1, p1_ctx, "resource_error", "stack");
		}

		if (q->flags.occurs_check == OCCURS_CHECK_ERROR) {
			q->run_hook = false;
			return throw_error(q, p2, p2_ctx, "representation_error", "term");
		}
	}

	if (!ok)
		return false;

	return true;
}

bool unify(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx)
{
	unify_start(q);
	bool ok;

	if (!is_var(p1) && is_var(p2))
		ok = unify_internal(q, p2, p2_ctx, p1, p1_ctx, 0);
	else
		ok = unify_internal(q, p1, p1_ctx, p2, p2_ctx, 0);

	return unify_finish(q, ok, p1, p1_ctx, p2, p2_ctx);
}

// A variable at its first occurrence, met at its own place in the clause: nothing can hold it yet, so it takes
// what it meets without the occurs check. 1 if taken, 0 if it is bound already or meets a variable, -1 no memory.

static int take_first(query *q, cell *v, pl_ctx v_ctx, cell *p, pl_ctx p_ctx)
{
	const slot *e = get_slot(q, GET_FRAME(v_ctx), v->var_num);

	if (!is_empty(&e->c) || e->c.val_attrs)
		return 0;

	cell *c = deref(q, p, p_ctx);
	pl_ctx c_ctx = q->latest_ctx;

	if (is_var(c))
		return 0;

	return set_var(q, v, v_ctx, c, c_ctx) ? 1 : -1;
}

// Unifies with one side or both a literal of the running clause, walked in place (lit1, lit2): only there does a
// variable flagged as a first occurrence take what it meets unchecked. A cell reached through a binding is not a
// literal, even when the binding leads back into the clause.

static bool unify_lit(query *q, cell *p1, pl_ctx p1_ctx, bool lit1, cell *p2, pl_ctx p2_ctx, bool lit2,
	unsigned depth)
{
	for (;;) {
		int took = 0;

		if (lit2 && is_var(p2) && is_first_occurrence(p2) && !is_ref(p2))
			took = take_first(q, p2, p2_ctx, p1, p1_ctx);

		if (!took && lit1 && is_var(p1) && is_first_occurrence(p1) && !is_ref(p1))
			took = take_first(q, p1, p1_ctx, p2, p2_ctx);

		if (took)
			return took > 0 ? true : throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

		cell *c1 = deref(q, p1, p1_ctx);
		pl_ctx c1_ctx = q->latest_ctx;
		cell *c2 = deref(q, p2, p2_ctx);
		pl_ctx c2_ctx = q->latest_ctx;
		lit1 = lit1 && (c1 == p1);
		lit2 = lit2 && (c2 == p2);

		if ((!lit1 && !lit2) || (depth > UNIFY_DEEP)
			|| !is_interned(c1) || !is_interned(c2) || !get_arity(c1)
			|| (get_arity(c1) != get_arity(c2)) || (c1->val_off != c2->val_off))
			return unify_internal(q, c1, c1_ctx, c2, c2_ctx, depth);

		uint32_t arity = get_arity(c1);
		cell *a1 = c1 + 1, *a2 = c2 + 1;

		while (--arity) {
			if (!unify_lit(q, a1, c1_ctx, lit1, a2, c2_ctx, lit2, depth+1))
				return false;

			a1 += a1->num_cells;
			a2 += a2->num_cells;
		}

		p1 = a1;
		p1_ctx = c1_ctx;
		p2 = a2;
		p2_ctx = c2_ctx;
		depth++;
	}
}

// A compiled =/2 holding first occurrences (FLAG_INTERNED_FIRST_VARS), given its arguments as written.

bool unify_literal(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx)
{
	unify_start(q);
	bool ok = unify_lit(q, p1, p1_ctx, true, p2, p2_ctx, true, 0);
	cell *c1 = deref(q, p1, p1_ctx);
	pl_ctx c1_ctx = q->latest_ctx;
	cell *c2 = deref(q, p2, p2_ctx);
	pl_ctx c2_ctx = q->latest_ctx;
	return unify_finish(q, ok, c1, c1_ctx, c2, c2_ctx);
}

// A goal against a clause head: a void head argument is a singleton at depth 1, so nothing reads it and it is left unbound.

bool unify_head(query *q, cell *goal, pl_ctx goal_ctx, cell *head, pl_ctx head_ctx)
{
	const uint32_t arity = get_arity(goal);

	if (!arity || !is_interned(goal) || ((goal->val_off == g_dot_s) && (arity == 2))
		|| (get_arity(head) != arity) || (head->val_off != goal->val_off))
		return unify(q, goal, goal_ctx, head, head_ctx);

	unify_start(q);
	cell *p1 = goal + 1, *p2 = head + 1;
	const bool plain = (q->flags.occurs_check == OCCURS_CHECK_FALSE) && !q->sto_watch;

	for (uint32_t i = 0; i < arity; i++, p1 += p1->num_cells, p2 += p2->num_cells) {
		if (is_void(p2))
			continue;

		// A head variable still unbound in the new frame cannot occur in the goal, so it just takes the argument.

		if (plain && is_var(p2) && !is_ref(p2)) {
			const slot *e = get_slot(q, GET_FRAME(head_ctx), p2->var_num);

			if (is_empty(&e->c) && !e->c.val_attrs) {
				cell *v = deref(q, p1, goal_ctx);

				if (!set_var(q, p2, head_ctx, v, q->latest_ctx))
					return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

				continue;
			}
		}

		cell *c1 = deref(q, p1, goal_ctx);
		pl_ctx c1_ctx = q->latest_ctx;

		// A '_' just inside a head argument occurs nowhere else: binding it does nothing but pin frames, so match around it.

		if (is_interned(p2) && is_interned(c1) && get_arity(p2)
			&& (get_arity(c1) == get_arity(p2)) && (c1->val_off == p2->val_off)) {
			cell *a1 = c1 + 1, *a2 = p2 + 1;

			for (uint32_t j = get_arity(p2); j--; a1 += a1->num_cells, a2 += a2->num_cells) {
				if (is_var(a2) && is_anon(a2))
					continue;

				cell *d1 = deref(q, a1, c1_ctx);
				pl_ctx d1_ctx = q->latest_ctx;

				if (!plain) {
					if (!unify_lit(q, d1, d1_ctx, false, a2, head_ctx, true, 3))
						return unify_finish(q, false, goal, goal_ctx, head, head_ctx);

					continue;
				}

				// An unbound head variable takes what it meets here too, unless that is a variable no older than this frame,
				// where unify_internal() picks which one to bind.

				if (is_var(a2) && !is_ref(a2) && (!is_var(d1) || (d1_ctx < head_ctx))) {
					const slot *e = get_slot(q, GET_FRAME(head_ctx), a2->var_num);

					if (is_empty(&e->c) && !e->c.val_attrs) {
						if (!set_var(q, a2, head_ctx, d1, d1_ctx))
							return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

						continue;
					}
				}

				cell *d2 = deref(q, a2, head_ctx);
				pl_ctx d2_ctx = q->latest_ctx;

				if (!unify_internal(q, d1, d1_ctx, d2, d2_ctx, 3))
					return unify_finish(q, false, goal, goal_ctx, head, head_ctx);
			}

			continue;
		}

		// With the occurs check on, the head is walked in place, so its first occurrences go unchecked: unify_lit()

		if (!plain) {
			if (!unify_lit(q, c1, c1_ctx, false, p2, head_ctx, true, 2))
				return unify_finish(q, false, goal, goal_ctx, head, head_ctx);

			continue;
		}

		cell *c2 = deref(q, p2, head_ctx);
		pl_ctx c2_ctx = q->latest_ctx;

		if (!unify_internal(q, c1, c1_ctx, c2, c2_ctx, 2))
			return unify_finish(q, false, goal, goal_ctx, head, head_ctx);
	}

	return unify_finish(q, true, goal, goal_ctx, head, head_ctx);
}
