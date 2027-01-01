#include <ctype.h>
#include <stdlib.h>

#include "module.h"
#include "query.h"

// An attribute is its module's own: a variable has a list of M(Attr), M being the module that Attr was put for. The list
// is flat, so an entry is followed by the next.

#define FOR_ATTRS(l, attrs) for (cell *l = (attrs); l && is_iso_list(l); l += 1 + l[1].num_cells)
#define OWNER(l) ((l)[1].val_off)
#define ATTR(l) ((l) + 2)

static bool same_attribute(const query *q, const cell *l, pl_idx owner, const cell *attr)
{
	return (OWNER(l) == owner) && (get_arity(ATTR(l)) == get_arity(attr)) && !CMP_STRING_TO_STRING(q, ATTR(l), attr);
}

// The entry in attrs of owner's attribute of that name and arity, if any

static cell *find_entry(const query *q, cell *attrs, pl_idx owner, const cell *attr)
{
	FOR_ATTRS(l, attrs) {
		if (same_attribute(q, l, owner, attr))
			return l;
	}

	return NULL;
}

static pl_idx search_owner(query *q, const cell *attr, unsigned arity, cell *attrs)
{
	pl_idx first = ERR_IDX, with_value = ERR_IDX;

	for (module *m = list_front(&q->pl->modules); m; m = list_next(m)) {
		if (!module_declares(m, attr, arity))
			continue;

		if (is_named(attr, m->name_idx))
			return m->name_idx;

		if (first == ERR_IDX)
			first = m->name_idx;

		if ((with_value == ERR_IDX) && find_entry(q, attrs, m->name_idx, attr))
			with_value = m->name_idx;
	}

	return with_value != ERR_IDX ? with_value : first;
}

// The module whose attribute attr is, where it is met: the one that is running, if it declares it, as in Scryer. If not,
// as in library(atts) or at the toplevel, one of the attribute's own name, as in SWI, or else one whose value the
// variable has, or else the first to declare it. ERR_IDX if none does.

static pl_idx find_owner(query *q, const cell *attr, unsigned arity, cell *attrs)
{
	if (module_declares(q->st.m, attr, arity))
		return q->st.m->name_idx;

	const unsigned gen = q->pl->mods_gen;
	pl_idx owner = search_owner(q, attr, arity, attrs);

	if (q->pl->mods_gen != gen) {			// as in find_module()
		prolog_lock(q->pl);
		owner = search_owner(q, attr, arity, attrs);
		prolog_unlock(q->pl);
	}

	return owner;
}

static bool bif_attribute_3(query *q)
{
	GET_FIRST_ARG(p1,atom_or_var);
	GET_NEXT_ARG(p2,atom);
	GET_NEXT_ARG(p3,integer);

	if (!is_int_in(p3, 0, MAX_PROCEDURE_ARITY))
		return false;

	const unsigned arity = get_smalluint(p3);

	if (!is_var(p1)) {
		const module *m = find_module_of(q->pl, p1);
		return m && module_declares(m, p2, arity);
	}

	const pl_idx owner = find_owner(q, p2, arity, NULL);
	if (owner == ERR_IDX) return false;
	cell tmp;
	make_atom(&tmp, owner);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

// Past the + or - an attribute can have, which can be of a variable: -Access. True if it was -.

static bool strip_sign(query *q, cell **attr, pl_ctx *attr_ctx)
{
	const bool is_minus = is_named(*attr, g_minus_s);

	if ((!is_minus && !is_named(*attr, g_plus_s)) || (get_arity(*attr) != 1))
		return false;

	*attr = deref(q, *attr + 1, *attr_ctx);
	*attr_ctx = q->latest_ctx;
	return is_minus;
}

static bool do_put_atts(query *q, cell *attr, pl_ctx attr_ctx)
{
	GET_FIRST_ARG(p1,var);
	const frame *f = GET_FRAME(p1_ctx);
	slot *e = get_slot(q, f, p1->var_num);
	cell *c = deref(q, &e->c, e->c.val_ctx);
	const bool is_minus = strip_sign(q, &attr, &attr_ctx);

	if (!is_callable(attr))
		return false;

	if (!c->val_attrs && is_minus)
		return true;

	const pl_idx owner = find_owner(q, attr, get_arity(attr), c->val_attrs);
	if (owner == ERR_IDX) return false;
	CHECKED(add_trail(q, p1_ctx, p1->var_num, c->val_attrs));
	CHECKED(init_tmp_heap(q));

	// Add this attribute value...

	if (!is_minus) {
		cell *tmp = alloc_tmp(q, 1+1);
		CHECKED(tmp);
		make_atom(tmp, g_dot_s);
		set_arity(tmp, 2);
		tmp->num_cells += 1;
		make_atom(tmp+1, owner);
		set_arity(&tmp[1], 1);
		cell *tmp2 = clone_term_to_tmp(q, attr, attr_ctx);
		CHECKED(tmp2);
		cell *tmp3 = get_tmp_heap(q, 1);
		tmp3->num_cells += tmp2->num_cells;
		tmp = get_tmp_heap(q, 0);
		tmp->num_cells += tmp2->num_cells;
	}

	// And the others there are, but for its old one

	FOR_ATTRS(l, c->val_attrs) {
		if (!same_attribute(q, l, owner, attr))
			CHECKED(append_list(q, l+1));
	}

	pl_idx hp = q->st.hp, hp_num = q->st.hp_num;
	cell *l = end_list(q);
	CHECKED(l);

	if (is_nil(l)) {
		memset(e, 0, sizeof(slot));
		return true;
	}

	cell *tmp = TPL_malloc(sizeof(cell)*l->num_cells);
	CHECKED(tmp);
	dup_cells(tmp, l, l->num_cells);
	l = tmp;
	q->st.hp = hp;
	q->st.hp_num = hp_num;
	trim_heap(q);
	CHECKED(undo_on_backtrack(q, l, UNDO_CELLS), unshare_cells(l, l->num_cells), TPL_free(l));
	e->c.val_attrs = l;
	pin_refs(q, l, l->num_cells, p1_ctx+1);
	q->attrs_used = true;
	return true;
}

static bool bif_put_atts_2(query *q)
{
	GET_FIRST_ARG(p1,var);
	GET_NEXT_ARG(p2,callable);

	if (is_nil(p2))
		return true;

	if (is_iso_list(p2)) {
		PROLOG_LIST_HANDLER(p2);

		while (is_iso_list(p2)) {
			cell *attr = PROLOG_LIST_HEAD(p2);
			attr = deref(q, attr, p2_ctx);
			pl_ctx attr_ctx = q->latest_ctx;

			if (!do_put_atts(q, attr, attr_ctx))
				return false;

			p2 = PROLOG_LIST_TAIL(p2);
			p2 = deref(q, p2, p2_ctx);
			p2_ctx = q->latest_ctx;
		}

		if (!is_nil(p2))
			return throw_error(q, p2, p2_ctx, "type_error", "list");

		return true;
	}

	return do_put_atts(q, p2, p2_ctx);
}

static bool bif_get_atts_2(query *q)
{
	GET_FIRST_ARG(p1,var);
	GET_NEXT_ARG(p2,callable_or_var);
	const frame *f = GET_FRAME(p1_ctx);
	slot *e = get_slot(q, f, p1->var_num);
	cell *c = deref(q, &e->c, e->c.val_ctx);
	const pl_ctx c_ctx = p1_ctx;			// not the empty slot's leftover, which an escape takes for permanent

	// Those the module has put, as in Scryer, or if it declares none, all there are

	if (is_var(p2)) {
		if (!c->val_attrs)
			return false;

		const bool own = module_has_attributes(q->st.m);
		CHECKED(init_tmp_heap(q));

		FOR_ATTRS(l, c->val_attrs) {
			if (!own || (OWNER(l) == q->st.m->name_idx))
				CHECKED(append_list(q, ATTR(l)));
		}

		cell *l = end_list(q);
		CHECKED(l);
		return unify(q, p2, p2_ctx, l, q->st.cur_ctx);
	}

	const bool is_minus = strip_sign(q, &p2, &p2_ctx);

	if (!c->val_attrs)
		return is_minus;

	if (!is_callable(p2))
		return false;

	const pl_idx owner = find_owner(q, p2, get_arity(p2), c->val_attrs);
	if (owner == ERR_IDX) return false;

	cell *l = find_entry(q, c->val_attrs, owner, p2);

	if (!l || is_minus)
		return !l == is_minus;

	return unify(q, p2, p2_ctx, ATTR(l), c_ctx);
}

// '$attributes'(+Var, -List): as M:Attr, the newest first, but for those of a module destroyed since

static bool bif_sys_attributes_2(query *q)
{
	GET_FIRST_ARG(p1,var);
	GET_NEXT_ARG(p2,var);
	const frame *f = GET_FRAME(p1_ctx);
	slot *e = get_slot(q, f, p1->var_num);
	cell *c = deref(q, &e->c, e->c.val_ctx);
	CHECKED(init_tmp_heap(q));

	FOR_ATTRS(l, c->val_attrs) {
		const pl_idx n = ATTR(l)->num_cells;
		const module *m = find_module(q->pl, GET_POOL(q, OWNER(l)));

		if (!m || !module_declares(m, ATTR(l), get_arity(ATTR(l))))
			continue;

		cell *tmp = alloc_tmp(q, 3+n);
		CHECKED(tmp);
		make_atom(tmp, g_dot_s);
		set_arity(tmp, 2);
		tmp->num_cells = 3+n;
		make_instr(tmp+1, g_colon_s, NULL, 2, 2+n-1);
		SET_OP(tmp+1, OP_XFY);
		make_atom(tmp+2, OWNER(l));
		copy_cells(tmp+3, ATTR(l), n);
	}

	cell *l = end_list(q);
	CHECKED(l);
	return unify(q, p2, p2_ctx, l, q->st.cur_ctx);
}

static bool attributed_slot(query *q, slot *e)
{
	cell *c = deref(q, &e->c, e->c.val_ctx);

	if (!is_empty(c) || !c->val_attrs)
		return false;

	for (cell *v = c->val_attrs; is_iso_list(v); v += (v+1)->num_cells + 1) {
		//  Ignore \== created by dif/2, but what are they?

		if (!is_op(v + 1))
			return true;
	}

	return false;
}

// Frame 0 and the stack, as the collector's roots, then the global store below g_used: a global slot past it was
// taken back by backtracking, and may still point into a global heap page trim_gheap() has freed (issue #1201).

bool any_attributed(query *q)
{
	for (pl_ctx j = 0; j < q->st.fp; j = j ? j + 1 : FIRST_STACK_FRAME) {
		const frame *f = GET_FRAME(j);

		for (unsigned i = 0; i < f->actual_slots; i++) {
			if (attributed_slot(q, get_slot(q, f, i)))
				return true;
		}
	}

	for (pl_idx k = 1, base = 0, size = GLOBAL_CHUNK_SLOTS; (k <= MAX_GLOBAL_CHUNKS) && (base < q->st.g_used); k++, base += size, size *= 2) {
		if (!q->g_chunks[k])
			continue;

		pl_idx n = q->st.g_used - base < size ? q->st.g_used - base : size;

		for (pl_idx i = 0; i < n; i++) {
			if (attributed_slot(q, &q->g_chunks[k][i]))
				return true;
		}
	}

	return false;
}

// As in undo_me(), a frame given up since, or reused smaller, has no such slot: get_slot() would read another's.

static bool slot_gone(query *q, pl_ctx ctx, unsigned var_num)
{
	return (ctx >= q->st.fp) || (var_num >= GET_FRAME(ctx)->actual_slots);
}

static bool bif_sys_list_attributed_2(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_ARG(p2,var);
	CHECKED(init_tmp_heap(q));
	pl_idx mark = get_smalluint(p1);

	// This mark's entries are read now; later ones are undone before a retry reads them again, and that retry restores the depth.

	if (q->residue_depth)
		q->residue_depth--;

	for (unsigned j = mark; j < q->st.tp; j++) {
		const trail *tr = get_trail(q, j);

		if (is_frame_layout(tr))
			continue;

		if (slot_gone(q, tr->val_ctx, tr->var_num))
			continue;

		const frame *f = GET_FRAME(tr->val_ctx);
		slot *e = get_slot(q, f, tr->var_num);
		cell *c = deref(q, &e->c, e->c.val_ctx);
		pl_ctx c_ctx = q->latest_ctx;

		if (!is_empty(c) || !c->val_attrs)
			continue;

		//if (!c_ctx)
		//	continue;

		cell tmp;
		make_ref(&tmp, tr->var_num, tr->val_ctx);
		append_list(q, &tmp);

		if (!is_compound(c->val_attrs))
			continue;

		CHECKED(collect_vars(q, c->val_attrs, c_ctx));

		for (unsigned k = 0; k < q->tab_idx; k++) {
			if (slot_gone(q, q->tabs[k].ctx, q->tabs[k].var_num))
				continue;

			const frame *f = GET_FRAME(q->tabs[k].ctx);
			slot *e = get_slot(q, f, q->tabs[k].var_num);
			cell *c = deref(q, &e->c, e->c.val_ctx);

			if (!is_empty(c) || !c->val_attrs)
				continue;

			//if (!q->tabs[k].ctx)
			//	continue;

			cell tmp;
			make_ref(&tmp, q->tabs[k].var_num, q->tabs[k].ctx);
			append_list(q, &tmp);
		}
	}

	cell *l = end_list(q);
	CHECKED(l);
	return unify(q, p2, p2_ctx, l, q->st.cur_ctx);
}

static bool bif_sys_attributed_var_1(query *q)
{
	GET_FIRST_ARG(p1,var);
	const frame *f = GET_FRAME(p1_ctx);
	slot *e = get_slot(q, f, p1->var_num);
	cell *c = deref(q, &e->c, e->c.val_ctx);
	pl_ctx c_ctx = q->latest_ctx;

	if (!c->val_attrs)
		return false;

	cell *l = c->val_attrs;
	pl_ctx l_ctx = c_ctx;
	bool any = false;
	PROLOG_LIST_HANDLER(l);

	while (is_iso_list(l)) {
		cell *h = PROLOG_LIST_HEAD(l);
		h = deref(q, h, l_ctx);
		cell *h1 = deref(q, h+1, l_ctx);

		if (!is_nil(h1)) {
			any = true;
			break;
		}

		l = PROLOG_LIST_TAIL(l);
		l = deref(q, l, l_ctx);
		l_ctx = q->latest_ctx;
	}

	return any;
}

static bool bif_sys_unattributed_var_1(query *q)
{
	return !bif_sys_attributed_var_1(q);
}

// e[] holds each undone binding, then for each the global slot a frame variable moved to while its hooks run.

typedef struct {
	blob b;
	pl_idx lo_tp, hi_tp, prev_hook_tp;
	slot e[];
} bind_state;

// Mark a cyclically-bound variable's occurrences inside its own value,
// so term_variables/2 in verify_attributes/3 skips the variable being
// bound. The mark holds only for the hook: left on the heap cells it
// hides that variable from every later term_variables/2, and a dif/2
// that cannot see it posts no constraint at all (issue #1127).

static void mark_occurs(unsigned var_num, pl_ctx val_ctx, cell *c, pl_ctx c_ctx, bool set)
{
	for (int num_cells = c->num_cells; num_cells--; c++) {
		if (!is_var(c))
			continue;

		pl_ctx ctx = c_ctx;

		if (is_ref(c))
			ctx = c->val_ctx;

		if (var_num != c->var_num)
			continue;

		if (val_ctx != ctx)
			continue;

		if (set)
			c->flags |= FLAG_VAR_CYCLIC;
		else
			c->flags &= ~FLAG_VAR_CYCLIC;
	}
}

// Only attributed variables are unbound for the hooks, as in SICStus and Scryer: a plain one undone too loses any attribute a hook gives it when its binding is redone (#1189).

static bool is_hooked_binding(const trail *tr)
{
	return !is_frame_layout(tr) && tr->attrs && !is_move_trail(tr);
}

static bool bif_sys_undo_trail_2(query *q)
{
	GET_FIRST_ARG(p1,var);
	GET_NEXT_ARG(p2,var);

	assert(q->undo_hi_tp > q->undo_lo_tp);
	pl_idx slots = q->undo_hi_tp - q->undo_lo_tp;
	bind_state *save = TPL_calloc(1, sizeof(bind_state)+(sizeof(slot)*slots*2));
	CHECKED(save);
	save->b.ptr = save->b.ptr2 = NULL;
	save->lo_tp = q->undo_lo_tp;
	save->hi_tp = q->undo_hi_tp;
	save->prev_hook_tp = q->hook_prev_tp;
	CHECKED(init_tmp_heap(q), TPL_free(save));

	for (pl_idx i = q->undo_lo_tp, j = 0; i < q->undo_hi_tp; i++, j++) {
		const trail *tr = get_trail(q, i);

		if (!is_hooked_binding(tr))
			continue;

		const frame *f = GET_FRAME(tr->val_ctx);
		slot *e = get_slot(q, f, tr->var_num);
		save->e[j].c = e->c;
		cell *c = deref(q, &e->c, e->c.val_ctx);
		pl_ctx c_ctx = q->latest_ctx;
		mark_occurs(tr->var_num, tr->val_ctx, c, c_ctx, true);
		cell lhs, rhs;
		make_ref(&lhs, tr->var_num, tr->val_ctx);

		if (is_compound(c))
			make_indirect(&rhs, c, c_ctx);
		else
			rhs = *c;

		memset(e, 0, sizeof(slot));
		e->c.val_attrs = tr->attrs;

		// A frame's variable is unbound in a global slot, its own slot bound to that: a term the hooks copy out
		// holding it then names no frame, where an attributed one would pin it, and the clause's frame is reused.

		if (!is_permanent_ctx(tr->val_ctx)) {
			pl_ctx g_ctx;
			unsigned g_num;
			CHECKED(alloc_global(q, &g_ctx, &g_num), TPL_free(save));
			get_slot(q, GET_FRAME(g_ctx), g_num)->c.val_attrs = tr->attrs;
			make_ref(&e->c, g_num, g_ctx);
			make_ref(&save->e[slots+j].c, g_num, g_ctx);
			make_ref(&lhs, g_num, g_ctx);
		}

		cell tmp[3];
		make_instr(tmp, g_minus_s, NULL, 2, 2);
		SET_OP(tmp, OP_YFX);
		tmp[1] = lhs;
		tmp[2] = rhs;
		append_list(q, tmp);
	}

	cell *tmp = end_list(q);
	CHECKED(tmp, TPL_free(save));
	unify(q, p1, p1_ctx, tmp, q->st.cur_ctx);
	cell tmp2;
	make_blob(&tmp2, &save->b);
	unify(q, p2, p2_ctx, &tmp2, q->st.cur_ctx);
	return true;
}

static bool bif_sys_redo_trail_1(query * q)
{
	GET_FIRST_ARG(p1,blob);
	const bind_state *save = (bind_state*)p1->val_blob;

	const pl_idx slots = save->hi_tp - save->lo_tp;

	for (pl_idx i = save->lo_tp, j = 0; i < save->hi_tp; i++, j++) {
		const trail *tr = get_trail(q, i);

		if (!is_hooked_binding(tr))
			continue;

		// A variable moved for the hooks is bound where it went: its frame's slot refers there.

		const cell *moved = &save->e[slots+j].c;
		pl_ctx e_ctx = is_ref(moved) ? moved->val_ctx : tr->val_ctx;
		frame *f = GET_FRAME(e_ctx);
		slot *e = get_slot(q, f, is_ref(moved) ? moved->var_num : tr->var_num);
		cell v = save->e[j].c;

		// Close the bracket '$undo_trail'/2 opened: the binding is back,
		// so the occurs marks it set have done their job (issue #1127).

		cell *c = deref(q, &v, v.val_ctx);
		mark_occurs(tr->var_num, tr->val_ctx, c, q->latest_ctx, false);

		if (is_ref(moved))
			CHECKED(bind_global(q, &e->c, &v));
		else
			e->c = v;

		if (is_managed(&e->c)) note_managed_slot(q, f, e_ctx);
	}

	q->hook_tp = save->prev_hook_tp;
	return true;
}

static bool bif_sys_mark_start_1(query * q)
{
	GET_FIRST_ARG(p1,var);
	cell mark;
	make_uint(&mark, q->st.tp);

	if (q->residue_depth == UINT8_MAX)
		q->residue_sticky = true;
	else
		q->residue_depth++;

	unify(q, p1, p1_ctx, &mark, q->st.cur_ctx);
	return true;
}

// The hooks for the bindings since before_hook_tp, then 'after' if given: retract/1 erases its clause there, so a hook
// that refuses the match leaves the clause in place for backtracking.

static void arm_post_unify_hook(query *q)
{
	q->run_hook = false;
	q->undo_lo_tp = q->before_hook_tp;
	q->undo_hi_tp = q->st.tp;

	// Until '$redo_trail'/1 has put these bindings back, trimming must leave their entries where they are.

	q->hook_prev_tp = q->hook_tp;
	q->hook_tp = q->st.tp;
}

static bool post_unify_hook_then(query *q, bool is_builtin, pl_idx hook, const cell *after)
{
	arm_post_unify_hook(q);
	//printf("*** post_unify_hook lo=%u, hi=%u\n", q->undo_lo_tp, q->undo_hi_tp);
	const pl_idx n = after ? after->num_cells : 0;
	cell *tmp = alloc_heap(q, 3 + n);
	CHECKED(tmp);
	make_instr(tmp+0, g_true_s, bif_iso_true_0, 0, 0);
	make_instr(tmp+1, hook, NULL, 0, 0);
	if (n) dup_cells(tmp+2, after, n);
	is_builtin ? make_call(q, tmp+2+n) : make_call_redo(q, tmp+2+n);
	q->st.instr = tmp;
	return true;
}

bool do_post_unify_hook_then(query *q, bool is_builtin, const cell *after)
{
	return post_unify_hook_then(q, is_builtin, g_post_unify_hook_s, after);
}

// As do_post_unify_hook_then(), but the hooks run as once/1, as SWI's thread_get_message/2 runs them.

bool do_post_unify_hook_once_then(query *q, const cell *after)
{
	return post_unify_hook_then(q, true, new_atom(q->pl, "$post_unify_hook_once"), after);
}

bool do_post_unify_hook(query *q, bool is_builtin)
{
	return do_post_unify_hook_then(q, is_builtin, NULL);
}

// The hooks a catcher's match with the ball woke, run before Recovery by '$catch_hook'(Ball), which throws the ball
// on to the next catcher out if they refuse it, as SWI and Scryer do.

bool do_catch_hook(query *q, cell *ball, pl_ctx ball_ctx)
{
	arm_post_unify_hook(q);
	cell *tmp = alloc_heap(q, 3);
	if (!tmp) return false;
	make_instr(tmp, new_atom(q->pl, "$catch_hook"), NULL, 1, 1);

	if (is_compound(ball))
		make_indirect(tmp+1, ball, ball_ctx);
	else {
		tmp[1] = *ball;
		share_cell(ball);
	}

	// Back to Recovery as the engine would have gone on: running the instruction armed, or stepping past it.

	q->noskip ? make_call_redo(q, tmp+2) : make_call(q, tmp+2);
	q->st.instr = tmp;
	q->noskip = true;
	return true;
}

builtins g_atts_bifs[] =
{
	{"attribute", 3, bif_attribute_3, "?atom,+atom,+integer", false, false, BLAH},
	{"put_atts", 2, bif_put_atts_2, "@variable,+term", false, false, BLAH},
	{"get_atts", 2, bif_get_atts_2, "@variable,-term", false, false, BLAH},

	{"$attributes", 2, bif_sys_attributes_2, "@variable,-list", false, false, BLAH},
	{"$list_attributed", 2, bif_sys_list_attributed_2, "+integer,-list", false, false, BLAH},
	{"$unattributed_var", 1, bif_sys_unattributed_var_1, "@variable", false, false, BLAH},
	{"$attributed_var", 1, bif_sys_attributed_var_1, "@variable", false, false, BLAH},
	{"$undo_trail", 2, bif_sys_undo_trail_2, "-list,-blob", false, false, BLAH},
	{"$redo_trail", 1, bif_sys_redo_trail_1, "+blob", false, false, BLAH},
	{"$mark_start", 1, bif_sys_mark_start_1, "-integer", false, false, BLAH},

	{0}
};
