#include <ctype.h>
#include <stdlib.h>
#include <stdio.h>

#include "module.h"
#include "query.h"

bool bif_iso_true_0(query *q)
{
	return true;
}

bool bif_iso_fail_0(query *q)
{
	return false;
}

bool bif_iso_cut_0(query *q)
{
	return cut(q);
}

bool bif_sys_cut_1(query *q)
{
	GET_FIRST_ARG(p1,integer)
	choice *ch = GET_CHOICE(get_smalluint(p1));

	// The same flag as a reset/3 barrier: see is_reset_handler(). One a continuation cut already fails as it is.

	if (!ch->fail_on_retry)
		ch->reset = true;

	return true;
}

// goal , goal

bool bif_iso_conjunction_2(query *q)
{
	q->total_inferences--;
	q->retry = QUERY_NOOP;
	q->st.instr++;
	return true;
}

static bool bif_sys_cleanup_if_det_1(query *q)
{
	q->total_inferences--;
	GET_FIRST_RAW_ARG(p1,integer)
	choice *ch = GET_CURR_CHOICE();

	if ((q->st.cp-1) != get_smalluint(p1))
		return true;

	drop_choice(q);

	// Nothing below it, as for library(actors)' '$call_cleanup'/3 catcher at the bottom of a task.

	if (!q->st.cp)
		return true;

	ch = GET_CURR_CHOICE();

	if (!ch->register_cleanup)
		return true;

	if (ch->fail_on_retry)
		return true;

	drop_choice(q);
	ch->fail_on_retry = true;
	cell *c = deref(q, ch->st.instr, ch->st.cur_ctx);
	pl_ctx c_ctx = q->latest_ctx;
	c = deref(q, FIRST_ARG(c), c_ctx);
	c_ctx = q->latest_ctx;
	return do_cleanup(q, c, c_ctx, ch->st.mid);
}

// Whether a control construct holds a variable where a goal goes, so it has to be run as a body rebuilt with that
// variable dereferenced. One pass over the term's own cells, a construct's goals following it, without following
// bindings, so it ends and uses no C stack however the constructs nest.

bool control_has_var(const cell *c)
{
	if (!is_control_pair(c))
		return false;

	const cell *end = c + c->num_cells;

	while (c < end) {
		if (is_control_pair(c)) {
			c++;
			continue;
		}

		if (is_var(c))
			return true;

		c += c->num_cells;
	}

	return false;
}

// The part of a goal where a variable matters to the rest, or NULL if there is none: one alone, as in call(M:G), doesn't.

static const cell *goal_conjunction(const cell *c)
{
	while (is_goal_construct(c) && !is_control_pair(c))
		c = first_goal(c);

	return is_control_pair(c) ? c : NULL;
}

// Whether a goal has a variable beside others, which call/1 is to replace by what it is bound to then (ISO 7.6.2)

bool body_has_goal_var(const cell *c)
{
	if (!(c = goal_conjunction(c)))
		return false;

	for (const cell *end = c + c->num_cells; c < end;) {
		if (is_var(c))
			return true;

		c = is_goal_construct(c) ? first_goal(c) : c + c->num_cells;
	}

	return false;
}

// Whether a goal has a ! in it or in what its variables are bound to, or with hidden only in those, where an if-then counts
// too: it has its else beside it. The last goal's variable is looped into and the others' recursed, to depth, and with left
// of them followed the answer is yes: it may have no end.

static bool goal_cuts(query *q, const cell *c, pl_ctx c_ctx, bool hidden, unsigned depth, unsigned *left)
{
	for (const cell *end = c + c->num_cells; c < end;) {
		if (is_goal_construct(c)) {
			c = first_goal(c);
			continue;
		}

		if (!is_var(c)) {
			if (!hidden && is_interned(c) && (c->val_off == g_cut_s) && !get_arity(c))
				return true;

			c += c->num_cells;
			continue;
		}

		const cell *v = deref(q, (cell*)c, c_ctx);
		const pl_ctx v_ctx = q->latest_ctx;
		c += c->num_cells;

		if (!is_interned(v) || !(is_goal_construct(v) || ((v->val_off == g_cut_s) && !get_arity(v))))
			continue;

		if (!depth || !*left || is_named(v, g_if_then_s) || is_named(v, g_soft_cut_s))
			return true;

		--*left;

		if (c == end) {
			c = v;
			c_ctx = v_ctx;
			end = c + c->num_cells;
			hidden = false;
		} else if (goal_cuts(q, v, v_ctx, false, depth-1, left))
			return true;
	}

	return false;
}

static bool hides_control(query *q, const cell *p1, pl_ctx p1_ctx)
{
	unsigned left = 1000;
	return (p1 = goal_conjunction(p1)) && goal_cuts(q, p1, p1_ctx, true, 32, &left);
}

// Whether a goal's variables are each bound to a predicate's goal, and no goal in it is a number or the like: nothing to check

static bool has_plain_goals(query *q, const cell *c, pl_ctx c_ctx)
{
	for (const cell *end = c + c->num_cells; c < end;) {
		if (is_goal_construct(c)) {
			c = first_goal(c);
			continue;
		}

		const cell *v = is_var(c) ? deref(q, (cell*)c, c_ctx) : c;

		if (!is_interned(v) || ((v != c) && (is_goal_construct(v) || ((v->val_off == g_cut_s) && !get_arity(v)))))
			return false;

		c += c->num_cells;
	}

	return true;
}

// Makes *p1 the goal with every variable goal in it replaced by what that is bound to. False when the caller returns *status.

bool rebuild_goal(query *q, cell **p1, pl_ctx *p1_ctx, bool *status)
{
	*status = true;
	cell *clone = init_tmp_heap(q) ? clone_term_to_tmp(q, *p1, *p1_ctx) : NULL;

	if (clone && !cyclic_goal_ok(q, *p1, *p1_ctx, status))
		return false;

	if (clone && check_body_callable(clone)) {
		*status = throw_error(q, *p1, *p1_ctx, "type_error", "callable");
		return false;
	}

	cell *body = clone ? prepare_call_body(q, q->noskip, clone, *p1, *p1_ctx, 0) : NULL;

	if (!body) {
		*status = throw_error(q, *p1, *p1_ctx, "resource_error", "memory");
		return false;
	}

	*p1 = body;
	*p1_ctx = q->st.cur_ctx;
	return true;
}

// The same for a goal about to be called, if it matters: a ! in one of them cuts as if it were written there, and an if-then
// left of a ; is an if-then-else, as it is the term it is when called that is converted to a body (ISO 7.8.3, 7.6.2)

bool expand_goal(query *q, cell **p1, pl_ctx *p1_ctx, bool *status)
{
	*status = true;
	return !hides_control(q, *p1, *p1_ctx) || rebuild_goal(q, p1, p1_ctx, status);
}

// Binds p1, a goal's first cell, to what m has for it. Not a cell of a clause, which other modules and threads run.

void bind_goal(query *q, module *m, cell *p1)
{
	// A goal built at run time is looked up on every call, so the lookups that found something are kept

	unsigned gen = q->pl->pred_gen, arity = get_arity(p1);
	lookup_entry *e = is_interned(p1) ? &q->lookup_cache[(p1->val_off + arity) % LOOKUP_CACHE_SIZE] : NULL;
	bool found = false;

	if (e && (e->m == m) && (e->val_off == p1->val_off) && (e->arity == arity) && (e->gen == gen)) {
		if (e->is_builtin) {
			p1->bif_ptr = e->bif_ptr;
			p1->flags |= FLAG_INTERNED_BUILTIN;
		} else {
			p1->match = e->match;
			p1->flags &= ~FLAG_INTERNED_BUILTIN;
		}
	} else if ((p1->match = search_predicate(m, p1)) != NULL) {
		builtins *b = builtin_behind(p1->match);

		if (b) {
			p1->bif_ptr = b;
			p1->flags |= FLAG_INTERNED_BUILTIN;
			if (e) *e = (lookup_entry){ .m = m, .bif_ptr = b, .gen = gen, .arity = arity, .val_off = p1->val_off, .is_builtin = true };
		} else {
			p1->flags &= ~FLAG_INTERNED_BUILTIN;
			if (e) *e = (lookup_entry){ .m = m, .match = p1->match, .gen = gen, .arity = arity, .val_off = p1->val_off };
		}
	} else if ((p1->bif_ptr = get_builtin_term(m, p1, &found, NULL)), found) {
		p1->flags |= FLAG_INTERNED_BUILTIN;
		if (e) *e = (lookup_entry){ .m = m, .bif_ptr = p1->bif_ptr, .gen = gen, .arity = arity, .val_off = p1->val_off, .is_builtin = true };
	} else {
		p1->flags &= ~FLAG_INTERNED_BUILTIN;
	}
}

bool call_check(query *q, cell *p1, bool *status, bool calln)
{
	cell *save_p1 = p1;

	// A goal's name is a predicate's, so intern a text atom: callers pass a tmp clone or a cell they made, holding no reference.

	if (is_cstring(p1) && !is_string(p1) && !convert_to_literal(q->st.m, p1)) {
		*status = throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");
		return false;
	}

	if (calln || !get_arity(p1))
		bind_goal(q, q->st.m, p1);

	if ((get_arity(p1) == 2) && is_builtin(p1)
		&& (is_named(p1, g_conjunction_s)
			|| is_named(p1, g_disjunction_s)
			|| is_named(p1, g_if_then_s)
			|| is_named(p1, g_soft_cut_s)
			)
		&& (p1 = check_body_callable(p1)) != NULL) {
		*status = throw_error(q, save_p1, q->st.cur_ctx, "type_error", "callable");
		return false;
	}

	*status = true;
	return true;
}

// The error for a goal with no end: X = m:X has no goal in it, so that one is a type error, as in SWI. A goal run as a
// variable is named as call/1's, its instruction being the variable.

bool throw_cyclic_goal(query *q, cell *p1, pl_ctx p1_ctx)
{
	cell call;
	make_instr(&call, g_call_s, bif_iso_call_1, 1, 0);
	cell *goal = is_var(q->st.instr) ? &call : q->st.instr;

	if (is_cyclic_qualified(q, p1, p1_ctx))
		return throw_error3(q, p1, p1_ctx, "type_error", "acyclic_term", goal);

	return throw_error3(q, p1, p1_ctx, "representation_error", "cyclic_term", goal);
}

// Goal p1, just cloned: false, having raised, if it has no end, as X = (a,X), whose clone does. Only a clone that cut a
// cycle can come of one, so an ordinary goal costs a test.

bool cyclic_goal_ok(query *q, cell *p1, pl_ctx p1_ctx, bool *status)
{
	if (!q->cycle_dropped || !is_cyclic_goal(q, p1, p1_ctx))
		return true;

	*status = throw_cyclic_goal(q, p1, p1_ctx);
	return false;
}

// A goal argument a builtin runs as a body, checked as call/1 checks one: forall((fail,1), true) succeeded, and
// if/3, time/1, limit/2, offset/2 and reset/3 ran such a goal as far as it got. False when the caller returns *status.

bool goal_arg_ok(query *q, cell *p, pl_ctx p_ctx, bool *status)
{
	*status = true;
	p = deref(q, p, p_ctx);
	p_ctx = q->latest_ctx;

	if (is_cyclic_qualified(q, p, p_ctx)) {
		*status = throw_error(q, p, p_ctx, "type_error", "acyclic_term");
		return false;
	}

	while (is_named(p, g_colon_s) && (get_arity(p) == 2)) {
		p = deref(q, p + 1 + p[1].num_cells, p_ctx);
		p_ctx = q->latest_ctx;
	}

	if (!is_control_pair(p))
		return true;

	cell *clone = init_tmp_heap(q) ? clone_term_to_tmp(q, p, p_ctx) : NULL;

	if (!clone) {
		*status = throw_error(q, p, p_ctx, "resource_error", "memory");
		return false;
	}

	if (!cyclic_goal_ok(q, p, p_ctx, status))
		return false;

	if (check_body_callable(clone)) {
		*status = throw_error(q, p, p_ctx, "type_error", "callable");
		return false;
	}

	return true;
}

// Calls p1 and goes on at next. noskip as in prepare_call().

static bool call_goal(query *q, bool noskip, cell *p1, pl_ctx p1_ctx, cell *next)
{
	if (!is_callable(p1))
		return throw_error(q, p1, p1_ctx, "type_error", "callable");

	bool status;

	if (!expand_goal(q, &p1, &p1_ctx, &status))
		return status;

	// A text atom's characters overlay match; match_head() interns it. What the goal is bound to here goes in the copy
	// run below, as p1 can be in a clause: another module's call of it, or another thread's, would take it for its own.

	cell bound = *p1;
	const bool is_unbound = !is_cstring(p1) && !p1->match;

	if (is_unbound) {
		bind_goal(q, q->st.m, &bound);

		if (is_control_pair(p1) && is_builtin(&bound) && check_body_callable(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "callable");
	}

	// A control construct with a variable in a goal position runs as its
	// body, rebuilt with that dereferenced now (ISO 7.6.2), so a cut nested
	// behind it is not hidden in a call.

	cell *tmp;
	pl_idx num_cells;

	if (control_has_var(p1)) {
		CHECKED(init_tmp_heap(q));
		cell *p1_clone = clone_term_to_tmp(q, p1, p1_ctx);
		CHECKED(p1_clone);

		if (!cyclic_goal_ok(q, p1, p1_ctx, &status))
			return status;

		if (is_unbound && check_body_callable(p1_clone))
			return throw_error(q, p1, p1_ctx, "type_error", "callable");

		tmp = prepare_call_body(q, noskip, p1_clone, p1, p1_ctx, 3);
		CHECKED(tmp);
		num_cells = tmp->num_cells;
	} else {
		tmp = prepare_goal(q, noskip, p1, p1_ctx, 3);
		CHECKED(tmp);
		num_cells = tmp->num_cells;

		if (is_unbound) {
			tmp->match = bound.match;
			tmp->flags = bound.flags;
		}
	}

	// A variable can't carry the tail mark, so ask whether the frame ends after it. The mark's bit is a text cell's
	// blob flag, so only an interned goal's is cleared.

	if (is_interned(tmp))
		tmp->flags &= ~FLAG_INTERNED_TAIL_CALL;

	if (leads_to_frame_end(next, NULL))
		mark_tail_positions(tmp);

	make_instr(tmp+num_cells++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
	make_uint(tmp+num_cells++, q->st.cp);
	make_call(q, tmp+num_cells);
	tmp[num_cells].ret_instr = next;
	CHECKED(push_fail_on_retry_with_barrier(q));
	q->st.instr = tmp;
	return true;
}

bool bif_call_0(query *q, cell *p1, pl_ctx p1_ctx)
{
	return call_goal(q, CALL_SKIP, p1, p1_ctx, q->st.instr + q->st.instr->num_cells);
}

static bool bif_iso_call_n(query *q)
{
	const uint32_t ret_mid = q->st.mid;	// M:Goal switches below; the end returns here
	GET_FIRST_ARG(p1,callable);

	if (is_cyclic_qualified(q, p1, p1_ctx))
		return throw_error(q, p1, p1_ctx, "type_error", "acyclic_term");

	// M1:M2:Goal names the innermost module, as an extra argument can't go on a ':'

	while (is_named(p1, g_colon_s) && (get_arity(p1) == 2)) {
		cell *cm = p1 + 1;
		cm = deref(q, cm, p1_ctx);

		if (!is_atom(cm) && !is_var(cm))
			return throw_error(q, cm, p1_ctx, "type_error", "callable");

		if (!is_var(cm)) {
			module *m = find_module_of(q->pl, cm);
			if (m) enter_named_module(q, m, cm);
		}

		p1 += 2;
		p1 = deref(q, p1, p1_ctx);
		p1_ctx = q->latest_ctx;

		if (!is_callable(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "callable");
	}

	uint32_t arity = get_arity(p1), args = 1, xarity = get_arity(q->st.instr);
	const uint32_t goal_arity = arity + xarity - 1;

	// A control construct's goals, and M:G's, are run as its own cells (see call_check()), so only another goal shares

	const bool share = !is_cstring(p1)
		&& !is_control_functor(p1->val_off, goal_arity)
		&& !((goal_arity == 2) && is_named(p1, g_colon_s));

	CHECKED(init_tmp_heap(q));

	// The closure's own big compound arguments go in as bound variables too, as one built by =../2 can hold a big term

	if (share && get_arity(p1) && (p1->num_cells >= (get_arity(p1) + SHARE_ARG_CELLS))) {
		int var_num = bind_args_to_vars(q, p1, p1_ctx);
		CHECKED(var_num >= 0);
		cell *c = alloc_tmp(q, shared_args_size(p1));
		CHECKED(c);
		copy_cells_by_ref(c, p1, p1_ctx, 1);
		cell *dst = c + 1;

		for (cell *a = p1 + 1, *end = p1 + p1->num_cells; a < end; a += a->num_cells) {
			if (is_shared_arg(a)) {
				make_ref(dst++, var_num++, q->st.cur_ctx);
			} else {
				copy_cells_by_ref(dst, a, p1_ctx, a->num_cells);
				dst += a->num_cells;
			}
		}
	} else
		CHECKED(append_to_tmp(q, p1, p1_ctx));

	while (args++ < xarity) {
		GET_NEXT_ARG(p2,any);

		// A variable bound to a compound goes in as itself, as in a direct call: a copy cost the term's size each call

		if (share && is_compound(p2) && is_var(q->last_arg)) {
			cell *c = alloc_tmp(q, 1);
			CHECKED(c);
			copy_cells_by_ref(c, q->last_arg, q->st.cur_ctx, 1);
		} else
			CHECKED(append_to_tmp(q, p2, p2_ctx));

		arity++;
	}

	cell *tmp2 = get_tmp_heap(q, 0);
	tmp2->num_cells = tmp_heap_used(q);

	if (is_cstring(tmp2))	// a tmp copy holds no reference to the text, so there's none to take or give back
		CHECKED(convert_to_literal(q->st.m, tmp2));

	set_arity(tmp2, arity);

	tmp2->match = NULL;
	bool status;

	if (!call_check(q, tmp2, &status, true))
		return status;

	if (is_control_pair(tmp2) && is_cyclic_goal(q, tmp2, q->st.cur_ctx))
		return throw_cyclic_goal(q, tmp2, q->st.cur_ctx);

	if (hides_control(q, tmp2, q->st.cur_ctx)) {
		pl_ctx tmp2_ctx = q->st.cur_ctx;
		tmp2 = prepare_call(q, CALL_NOSKIP, tmp2, tmp2_ctx, 0);		// off the tmp heap, which this uses
		CHECKED(tmp2);

		if (!expand_goal(q, &tmp2, &tmp2_ctx, &status))
			return status;
	}

	cell *tmp = prepare_call(q, CALL_NOSKIP, tmp2, q->st.cur_ctx, 3);
	CHECKED(tmp);
	tmp->flags &= ~FLAG_INTERNED_TAIL_CALL;
	pl_idx num_cells = tmp2->num_cells;
	make_instr(tmp+num_cells++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
	make_uint(tmp+num_cells++, q->st.cp);
	make_call(q, tmp+num_cells);
	tmp[num_cells].mid = ret_mid;
	CHECKED(push_fail_on_retry_with_barrier(q));

	if (is_tail_call(q->st.instr))
		mark_tail_positions(tmp);

	q->st.instr = tmp;
	return true;
}

// Prepare a goal checked through clone (NULL if it wasn't): a control
// construct runs as its body, built from the clone's structure with the
// original's leaves (see prepare_call_body()), an atom runs the clone that
// call_check() resolved, and anything else, or a goal that is no longer the
// one cloned, as M:G is once unwrapped, runs by reference.

static cell *prepare_checked_call(query *q, cell *clone, cell *p1, pl_ctx p1_ctx, unsigned extras, pl_idx *num_cells)
{
	cell *tmp;

	if (clone && is_control_pair(clone) && is_control_pair(p1) && (clone->val_off == p1->val_off)) {
		tmp = prepare_call_body(q, CALL_NOSKIP, clone, p1, p1_ctx, extras);
		if (tmp) *num_cells = tmp->num_cells;
	} else if (clone && !get_arity(clone) && !get_arity(p1)) {
		tmp = prepare_call(q, CALL_NOSKIP, clone, q->st.cur_ctx, extras);
		*num_cells = clone->num_cells;
	} else {
		tmp = prepare_goal(q, CALL_NOSKIP, p1, p1_ctx, extras);
		if (tmp) *num_cells = tmp->num_cells;
	}

	return tmp;
}

bool bif_iso_call_1(query *q)
{
	const uint32_t ret_mid = q->st.mid;	// M:Goal switches below; the end returns here
	GET_FIRST_ARG(p1,callable);

	if (is_named(p1, g_colon_s) && (get_arity(p1) == 2)) {
		cell *cm = p1 + 1;
		cm = deref(q, cm, p1_ctx);

		if (!is_atom(cm) && !is_var(cm))
			return throw_error(q, cm, p1_ctx, "type_error", "callable");

		if (!is_var(cm)) {
			module *m = find_module_of(q->pl, cm);
			if (m) enter_named_module(q, m, cm);
		}

		p1 += 2;
		p1 = deref(q, p1, p1_ctx);
		p1_ctx = q->latest_ctx;

		if (!is_callable(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "callable");
	}

	// Check a clone, but run the goal through prepare_checked_call(), which
	// takes each leaf goal from the original rather than the clone's copy.

	cell *p1_clone = NULL;
	bool status;

	if (!expand_goal(q, &p1, &p1_ctx, &status))
		return status;

	if ((is_builtin(p1) && (get_arity(p1) == 2)) || is_control_pair(p1) || !get_arity(p1)) {
		CHECKED(init_tmp_heap(q));
		p1_clone = clone_term_to_tmp(q, p1, p1_ctx);
		CHECKED(p1_clone);

		if (!cyclic_goal_ok(q, p1, p1_ctx, &status) || !call_check(q, p1_clone, &status, false))
			return status;
	}

	pl_idx num_cells;
	cell *tmp = prepare_checked_call(q, p1_clone, p1, p1_ctx, 3, &num_cells);
	CHECKED(tmp);
	tmp->flags &= ~FLAG_INTERNED_TAIL_CALL;
	make_instr(tmp+num_cells++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
	make_uint(tmp+num_cells++, q->st.cp);
	make_call(q, tmp+num_cells);
	tmp[num_cells].mid = ret_mid;
	CHECKED(push_fail_on_retry_with_barrier(q));

	// The goal's own tail goals, a control construct's included, end the clause where the call does

	if (is_tail_call(q->st.instr))
		mark_tail_positions(tmp);

	q->st.instr = tmp;
	return true;
}

// goal, !

static bool bif_iso_once_1(query *q)
{
	const uint32_t ret_mid = q->st.mid;	// M:Goal switches below; the end returns here
	GET_FIRST_ARG(p1,callable);

	if (is_named(p1, g_colon_s) && (get_arity(p1) == 2)) {
		cell *cm = p1 + 1;
		cm = deref(q, cm, p1_ctx);

		if (!is_atom(cm) && !is_var(cm))
			return throw_error(q, cm, p1_ctx, "type_error", "callable");

		if (!is_var(cm)) {
			module *m = find_module_of(q->pl, cm);
			if (m) enter_named_module(q, m, cm);
		}

		p1 += 2;
		p1 = deref(q, p1, p1_ctx);
		p1_ctx = q->latest_ctx;

		if (!is_callable(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "callable");
	}

	// Check a clone, but run the goal through prepare_checked_call(), which
	// takes each leaf goal from the original rather than the clone's copy.

	cell *p1_clone = NULL;
	bool status;

	if (!expand_goal(q, &p1, &p1_ctx, &status))
		return status;

	if ((is_builtin(p1) && (get_arity(p1) == 2)) || is_control_pair(p1) || !get_arity(p1)) {
		CHECKED(init_tmp_heap(q));
		p1_clone = clone_term_to_tmp(q, p1, p1_ctx);
		CHECKED(p1_clone);

		if (!cyclic_goal_ok(q, p1, p1_ctx, &status) || !call_check(q, p1_clone, &status, false))
			return status;
	}

	pl_idx num_cells;
	cell *tmp = prepare_checked_call(q, p1_clone, p1, p1_ctx, 4, &num_cells);
	CHECKED(tmp);
	tmp->flags &= ~FLAG_INTERNED_TAIL_CALL;
	make_instr(tmp+num_cells++, g_cut_s, bif_iso_cut_0, 0, 0);
	make_instr(tmp+num_cells++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
	make_uint(tmp+num_cells++, q->st.cp);
	make_call(q, tmp+num_cells);
	tmp[num_cells].mid = ret_mid;
	CHECKED(push_fail_on_retry_with_barrier(q));

	if (is_tail_call(q->st.instr))
		tmp->flags |= FLAG_INTERNED_TAIL_CALL;

	q->st.instr = tmp;
	return true;
}

// if -> ! ; true

static bool bif_ignore_1(query *q)
{
	const uint32_t ret_mid = q->st.mid;	// M:Goal switches below; the end returns here
	GET_FIRST_ARG(p1,callable);

	if (is_named(p1, g_colon_s) && (get_arity(p1) == 2)) {
		cell *cm = p1 + 1;
		cm = deref(q, cm, p1_ctx);

		if (!is_atom(cm) && !is_var(cm))
			return throw_error(q, cm, p1_ctx, "type_error", "callable");

		if (!is_var(cm)) {
			module *m = find_module_of(q->pl, cm);
			if (m) enter_named_module(q, m, cm);
		}

		p1 += 2;
		p1 = deref(q, p1, p1_ctx);
		p1_ctx = q->latest_ctx;

		if (!is_callable(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "callable");
	}

	// As once/1: check a clone of the goal past any M:, run through prepare_checked_call(). Checked before it,
	// ignore(user:(1,true)) ran on to 1 and named it, from dummy/0.

	cell *p1_clone = NULL;
	bool status;

	if (!expand_goal(q, &p1, &p1_ctx, &status))
		return status;

	if ((is_builtin(p1) && (get_arity(p1) == 2)) || is_control_pair(p1) || !get_arity(p1)) {
		CHECKED(init_tmp_heap(q));
		p1_clone = clone_term_to_tmp(q, p1, p1_ctx);
		CHECKED(p1_clone);

		if (!cyclic_goal_ok(q, p1, p1_ctx, &status) || !call_check(q, p1_clone, &status, false))
			return status;
	}

	pl_idx num_cells;
	cell *tmp = prepare_checked_call(q, p1_clone, p1, p1_ctx, 4, &num_cells);
	CHECKED(tmp);
	tmp->flags &= ~FLAG_INTERNED_TAIL_CALL;
	make_instr(tmp+num_cells++, g_cut_s, bif_iso_cut_0, 0, 0);
	make_instr(tmp+num_cells++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
	make_uint(tmp+num_cells++, q->st.cp);
	make_call(q, tmp+num_cells);
	tmp[num_cells].mid = ret_mid;
	CHECKED(push_succeed_on_retry_with_barrier(q, 0));
	q->st.instr = tmp;
	return true;
}

// if -> then

bool bif_iso_if_then_2(query *q)
{
	GET_FIRST_ARG(p1,callable);
	GET_NEXT_ARG(p2,callable);
	cell *tmp = prepare_call(q, CALL_NOSKIP, p1, p1_ctx, 3+p2->num_cells+2);
	CHECKED(tmp);
	pl_idx num_cells = p1->num_cells;
	make_instr(tmp+num_cells++, g_cut_s, bif_iso_cut_0, 0, 0);
	make_instr(tmp+num_cells++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
	make_uint(tmp+num_cells++, q->st.cp);
	num_cells += dup_cells_by_ref(tmp+num_cells, p2, p2_ctx, p2->num_cells);
	make_instr(tmp+num_cells++, g_true_s, bif_iso_true_0, 0, 0); // Why???
	make_call(q, tmp+num_cells);
	CHECKED(push_fail_on_retry_with_barrier(q));
	q->st.instr = tmp;
	return true;
}

// if *-> then

bool bif_soft_if_then_2(query *q)
{
	GET_FIRST_ARG(p1,callable);
	GET_NEXT_ARG(p2,callable);
	cell *tmp = prepare_call(q, CALL_NOSKIP, p1, p1_ctx, 2+p2->num_cells+2);
	CHECKED(tmp);
	pl_idx num_cells = p1->num_cells;
	make_instr(tmp+num_cells++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
	make_uint(tmp+num_cells++, q->st.cp);
	num_cells += dup_cells_by_ref(tmp+num_cells, p2, p2_ctx, p2->num_cells);
	make_instr(tmp+num_cells++, g_true_s, bif_iso_true_0, 0, 0); // Why???
	make_call(q, tmp+num_cells);
	CHECKED(push_fail_on_retry_with_barrier(q));
	q->st.instr = tmp;
	return true;
}

// if -> then ; else

static bool do_if_then_else(query *q, cell *p1, cell *p2, pl_ctx p1_ctx)
{
	cell *tmp = prepare_call(q, CALL_NOSKIP, p1, p1_ctx, 3+p2->num_cells+2);
	CHECKED(tmp);
	pl_idx num_cells = p1->num_cells;
	make_instr(tmp+num_cells++, g_cut_s, bif_iso_cut_0, 0, 0);
	make_instr(tmp+num_cells++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
	make_uint(tmp+num_cells++, q->st.cp);
	num_cells += dup_cells_by_ref(tmp+num_cells, p2, p1_ctx, p2->num_cells);
	make_instr(tmp+num_cells++, g_true_s, bif_iso_true_0, 0, 0); // Why???
	make_call(q, tmp+num_cells);
	CHECKED(push_barrier(q));
	q->st.instr = tmp;
	return true;
}

// if *-> then ; else

static bool do_soft_if_then_else(query *q, cell *p1, cell *p2, pl_ctx p1_ctx)
{
	cell *tmp = prepare_call(q, CALL_NOSKIP, p1, p1_ctx, 4+p2->num_cells+2);
	CHECKED(tmp);
	pl_idx num_cells = p1->num_cells;
	make_instr(tmp+num_cells++, g_sys_cut_s, bif_sys_cut_1, 1, 1);
	make_uint(tmp+num_cells++, q->st.cp);
	make_instr(tmp+num_cells++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
	make_uint(tmp+num_cells++, q->st.cp);
	num_cells += dup_cells_by_ref(tmp+num_cells, p2, p1_ctx, p2->num_cells);
	make_instr(tmp+num_cells++, g_true_s, bif_iso_true_0, 0, 0); // Why???
	make_call(q, tmp+num_cells);
	CHECKED(push_barrier(q));
	q->st.instr = tmp;
	return true;
}

// if(if,then,else)

static bool bif_if_3(query *q)
{
	cell *p1 = q->st.instr + 1;
	cell *p2 = p1 + p1->num_cells;
	cell *p3 = p2 + p2->num_cells;

	if (q->retry) {
		q->st.instr = p3;
		q->retry = QUERY_NOOP;
		return true;
	}

	bool status;

	if (!goal_arg_ok(q, p1, q->st.cur_ctx, &status) || !goal_arg_ok(q, p2, q->st.cur_ctx, &status)
		|| !goal_arg_ok(q, p3, q->st.cur_ctx, &status))
		return status;

	return do_soft_if_then_else(q, p1, p2, q->st.cur_ctx);
}

// goal ; goal

static bool bif_iso_disjunction_2(query *q)
{
	if (q->retry) {
		q->st.instr++;
		return true;
	}

	GET_FIRST_ARG(p1,callable);

	// Deref first: the LHS may be a variable bound to (C -> T) at run time.

	if (is_interned(p1) && (get_arity(p1) == 2)) {
		if (p1->val_off == g_if_then_s)
			return do_if_then_else(q, p1+1, p1+1+p1[1].num_cells, p1_ctx);

		if (p1->val_off == g_soft_cut_s)
			return do_soft_if_then_else(q, p1+1, p1+1+p1[1].num_cells, p1_ctx);
	}

	cell *tmp = prepare_call(q, CALL_NOSKIP, p1, p1_ctx, 2);
	CHECKED(tmp);
	pl_idx num_cells = p1->num_cells;
	make_instr(tmp+num_cells++, g_true_s, bif_iso_true_0, 0, 0); // Why???
	make_call(q, tmp+num_cells);
	CHECKED(push_choice(q));
	q->st.instr = tmp;
	return true;
}

// if -> !, fail ; true

static bool bif_iso_negation_1(query *q)
{
	GET_FIRST_ARG(p1,callable);

	// X = \+ X is never cloned

	if (is_named(p1, g_negation_s) && (get_arity(p1) == 1) && is_cyclic_goal(q, p1, p1_ctx))
		return throw_cyclic_goal(q, p1, p1_ctx);

	cell *p1_clone = NULL;
	bool status;

	if (!expand_goal(q, &p1, &p1_ctx, &status))
		return status;

	if ((is_builtin(p1) && (get_arity(p1) == 2)) || is_control_pair(p1) || !get_arity(p1)) {
		CHECKED(init_tmp_heap(q));
		p1_clone = clone_term_to_tmp(q, p1, p1_ctx);
		CHECKED(p1_clone);

		if (!cyclic_goal_ok(q, p1, p1_ctx, &status) || !call_check(q, p1_clone, &status, false))
			return status;
	}

	pl_idx num_cells;
	cell *tmp = prepare_checked_call(q, p1_clone, p1, p1_ctx, 5, &num_cells);
	CHECKED(tmp);
	make_instr(tmp+num_cells++, g_cut_s, bif_iso_cut_0, 0, 0);
	make_instr(tmp+num_cells++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
	make_uint(tmp+num_cells++, q->st.cp);
	make_instr(tmp+num_cells++, g_fail_s, bif_iso_fail_0, 0, 0);
	make_call(q, tmp+num_cells);
	CHECKED(push_succeed_on_retry_with_barrier(q, 0));
	q->st.instr = tmp;
	return true;
}

// forall(Cond, Action) met as a goal rather than compiled: the same shape compile_term() lays out, as
// \+ (Cond, \+ Action), so a meta-call costs a barrier and not a clause.

static bool bif_forall_2(query *q)
{
	GET_FIRST_ARG(p1,callable);
	GET_NEXT_ARG(p2,callable);
	bool status;

	if (!goal_arg_ok(q, p1, p1_ctx, &status) || !goal_arg_ok(q, p2, p2_ctx, &status)
		|| !expand_goal(q, &p1, &p1_ctx, &status) || !expand_goal(q, &p2, &p2_ctx, &status))
		return status;

	cell *tmp = prepare_call(q, CALL_NOSKIP, p1, p1_ctx, 1 + p2->num_cells + 5);
	CHECKED(tmp);
	pl_idx num_cells = p1->num_cells;
	make_instr(tmp+num_cells++, g_negation_s, bif_iso_negation_1, 1, p2->num_cells);
	num_cells += dup_cells_by_ref(tmp+num_cells, p2, p2_ctx, p2->num_cells);
	make_instr(tmp+num_cells++, g_cut_s, bif_iso_cut_0, 0, 0);
	make_instr(tmp+num_cells++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
	make_uint(tmp+num_cells++, q->st.cp);
	make_instr(tmp+num_cells++, g_fail_s, bif_iso_fail_0, 0, 0);
	make_call(q, tmp+num_cells);
	CHECKED(push_succeed_on_retry_with_barrier(q, 0));
	q->st.instr = tmp;
	return true;
}

// Clears a stale choice index an untrailed binding left in a compiled control var.

static cell *get_control_var(query *q, pl_ctx *p1_ctx)
{
	cell *c = q->st.instr + 1;
	pl_ctx c_ctx = q->st.cur_ctx;

	if (is_ref(c))
		c_ctx = c->val_ctx;
	else if (!is_var(c))
		return NULL;

	slot *e = get_slot(q, GET_FRAME(c_ctx), c->var_num);
	cell *p1 = deref(q, c, c_ctx);
	*p1_ctx = q->latest_ctx;

	if (is_var(p1))
		return p1;

	if (!is_integer(p1))
		return NULL;

	unshare_cell(&e->c);
	memset(e, 0, sizeof(slot));
	*p1_ctx = c_ctx;
	return &e->c;
}

bool bif_sys_block_catcher_1(query *q)
{
	cell *p1 = get_first_raw_arg(q);

	// Compiled catch/3 passes a var bound to the index, catch/3 the index itself.

	if (is_var(p1))
		p1 = get_first_arg(q);

	pl_idx cp = get_smalluint(p1);
	choice *ch = GET_CHOICE(cp);

	if (!ch->catchme_retry)
		return false;

	if (q->retry) {
		ch->block_catcher = false;
		return false;
	}

	const bool is_det = (q->st.cp-1) == cp;
	CHECKED(drop_barrier(q, cp));

	if (is_det)
		return true;

	ch->block_catcher = true;
	CHECKED(push_choice(q));
	return true;
}

static bool bif_sys_abort_0(query *q);

// An abort's Recovery runs over a choice whose retry is $abort, so Recovery failing goes on unwinding too, as in SWI.

static bool push_abort_on_fail(query *q)
{
	cell *tmp = alloc_heap(q, 2);

	if (!tmp)
		return false;

	make_instr(tmp, g_sys_abort_s, bif_sys_abort_0, 0, 0);
	make_call(q, tmp+1);
	cell *save = q->st.instr;
	q->st.instr = tmp;
	bool ok = push_choice(q);
	q->st.instr = save;
	return ok;
}

static bool bif_iso_catch_3(query *q)
{
	GET_FIRST_ARG(p1,any);

	if (q->retry && q->ball) {
		GET_NEXT_ARG(p2,any);

		if (unify(q, p2, p2_ctx, q->ball, q->ball_ctx))
			return true;

		if (is_var(p2) && !q->walk_oom && (q->oom || q->error || q->in_throw)) {
			reset_var(q, p2, p2_ctx, q->ball, q->ball_ctx);
			return true;
		}
		return false;
	}

	// Second time through? Try the recover goal...

	if ((q->retry == QUERY_EXCEPTION) || (q->retry == QUERY_ABORT)) {
		unsigned is_abort = q->retry == QUERY_ABORT;
		GET_NEXT_ARG(p2,any);
		GET_NEXT_ARG(p3,any);
		q->retry = QUERY_OK;
		cell tmp2;
		make_instr(&tmp2, g_call_s, bif_iso_call_1, 1, 0);
		cell *tmp = prepare_call(q, CALL_NOSKIP, &tmp2, p3_ctx, p3->num_cells+3+ is_abort);
		CHECKED(tmp);
		tmp->num_cells += p3->num_cells;
		pl_idx num_cells = 1;
		num_cells += dup_cells_by_ref(tmp+num_cells, p3, p3_ctx, p3->num_cells);
		make_instr(tmp+num_cells++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
		make_uint(tmp+num_cells++, q->st.cp);
		if (is_abort) make_instr(tmp+num_cells++, g_sys_abort_s, bif_sys_abort_0, 0, 0);
		make_call(q, tmp+num_cells);
		CHECKED(push_catcher(q, QUERY_EXCEPTION));
		if (is_abort) CHECKED(push_abort_on_fail(q));

		// NOT q->oom: see throw_error(). An oom still set here was never
		// turned into a ball, so the allocation that failed is still
		// unaccounted for and execution must not continue over it.

		q->error = false;
		q->st.instr = tmp;
		return true;
	}

	if (q->retry)
		return false;

	// First time through? Try the primary goal...

	cell tmp2;
	make_instr(&tmp2, g_call_s, bif_iso_call_1, 1, 0);
	cell *tmp = prepare_call(q, CALL_NOSKIP, &tmp2, p1_ctx, p1->num_cells+3);
	CHECKED(tmp);
	tmp->num_cells += p1->num_cells;
	pl_idx num_cells = 1;
	num_cells += dup_cells_by_ref(tmp+num_cells, p1, p1_ctx, p1->num_cells);
	make_instr(tmp+num_cells++, g_sys_block_catcher_s, bif_sys_block_catcher_1, 1, 1);
	make_uint(tmp+num_cells++, q->st.cp);
	make_call(q, tmp+num_cells);
	CHECKED(push_catcher(q, QUERY_RETRY));
	q->st.instr = tmp;
	return true;
}

// Compiled catch/3: $catch(Var, Catcher, Skip), then Goal, then Skip cells on a landing before Recovery.

bool bif_sys_catch_3(query *q)
{
	if (q->retry && q->ball) {
		GET_FIRST_ARG(p1,any);
		GET_NEXT_ARG(p2,any);

		if (unify(q, p2, p2_ctx, q->ball, q->ball_ctx))
			return true;

		if (is_var(p2) && !q->walk_oom && (q->oom || q->error || q->in_throw)) {
			reset_var(q, p2, p2_ctx, q->ball, q->ball_ctx);
			return true;
		}

		return false;
	}

	if ((q->retry == QUERY_EXCEPTION) || (q->retry == QUERY_ABORT)) {
		GET_FIRST_ARG(p1,any);
		GET_NEXT_ARG(p2,any);
		GET_NEXT_ARG(p3,integer);
		bool is_abort = q->retry == QUERY_ABORT;
		q->retry = QUERY_OK;
		p1 = get_control_var(q, &p1_ctx);
		CHECKED(p1);

		// $catch_exit reads a negative index as an unwind to rethrow.

		cell tmp;
		make_int(&tmp, is_abort ? -(pl_int)q->st.cp-1 : (pl_int)q->st.cp);
		CHECKED(push_catcher(q, QUERY_EXCEPTION));
		if (is_abort) CHECKED(push_abort_on_fail(q));
		CHECKED(unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx));

		// NOT q->oom: see bif_iso_catch_3().

		q->error = false;

		// Not noskip: some callers run the instruction before stepping past it, so Recovery's first goal ran twice.

		q->st.instr += get_smalluint(p3);
		return true;
	}

	if (q->retry)
		return false;

	pl_ctx p1_ctx;
	cell *p1 = get_control_var(q, &p1_ctx);
	CHECKED(p1);
	cell tmp;
	make_uint(&tmp, (pl_uint)q->st.cp);
	CHECKED(push_catcher(q, QUERY_RETRY));
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

bool bif_sys_catch_exit_1(query *q)
{
	GET_FIRST_ARG(p1,integer)
	pl_int v = get_smallint(p1);
	pl_idx cp = v < 0 ? -v-1 : v;
	q->total_inferences--;

	CHECKED(drop_barrier(q, cp));
	return v < 0 ? bif_sys_abort_0(q) : true;
}

bool bif_sys_set_if_var_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);

	if (!is_var(p1))
		return true;

	return unify(q, p1, p1_ctx, p2, p2_ctx);
}

static bool bif_reset_3(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,any);
	bool status;

	if (!goal_arg_ok(q, p1, p1_ctx, &status) || !expand_goal(q, &p1, &p1_ctx, &status))
		return status;

	// A continuation's M:Goal is run in M from here, as ':'/2 would copy it again and look its predicate up each time.

	module *m = NULL;
	const cell *cm = p1 + 1;

	if (is_named(p1, g_colon_s) && (get_arity(p1) == 2) && is_atom(p1+1)
		&& is_interned(p1+2) && (is_control_pair(p1+2) || (get_arity(p1+2) && !is_builtin(p1+2) && p1[2].match))) {
		const bool is_user = is_named(p1+1, q->pl->user_m->name_idx);
		m = is_user ? q->pl->user_m : find_module_of(q->pl, p1+1);
		if (m) p1 += 2;
	}

	cell *tmp = prepare_call(q, CALL_NOSKIP, p1, p1_ctx, 3+p3->num_cells+2);
	CHECKED(tmp);
	pl_idx num_cells = p1->num_cells;
	make_instr(tmp+num_cells++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
	make_uint(tmp+num_cells++, q->st.cp);
	make_instr(tmp+num_cells++, g_sys_set_if_var_s, bif_sys_set_if_var_2, 2, p3->num_cells+1);
	num_cells += dup_cells_by_ref(tmp+num_cells, p3, p3_ctx, p3->num_cells);
	make_atom(tmp+num_cells++, g_none_s);
	make_call(q, tmp+num_cells);
	CHECKED(push_reset_handler(q));
	q->st.instr = tmp;
	if (m) enter_named_module(q, m, cm);
	return true;
}

static bool is_catch(const cell *c)
{
	return is_builtin(c) && c->bif_ptr && ((c->bif_ptr->fn == bif_iso_catch_3) || (c->bif_ptr->fn == bif_sys_catch_3));
}

// A soft-cut's $cut also sets reset, but only reset/3's barrier is fail-on-retry as well.

static bool is_reset_handler(const choice *ch)
{
	return ch->reset && ch->fail_on_retry;
}

// A shift leaves each construct it is inside of, up to the reset/3 at from. If its goal left no choices then a catch/3, or the
// barrier of a call, would only fail if backtracked into, so it goes: a loop of shifts inside one would keep them all.

static pl_idx left_choices(const query *q, pl_idx from)
{
	pl_idx cp = q->st.cp;

	for (; cp-1 > from; cp--) {
		const choice *ch = GET_CHOICE(cp-1);

		if (ch->reset || ch->owns_pr || ch->register_cleanup)
			break;

		if (!ch->fail_on_retry && !((ch->catchme_retry || ch->catchme_exception) && is_catch(ch->st.instr)))
			break;
	}

	return cp;
}

// Those a continuation cut go for good once nothing newer is on top. False if out of memory.

static bool drop_cut_choices(query *q)
{
	while (q->st.cp) {
		choice *ch = GET_CURR_CHOICE();

		if (!ch->is_cut)
			break;

		if (ch->owns_pr)
			leave_predicate(q, ch->st.pr, ch->st.pr_dbgen, false);

		drop_choice(q);

		// Failing into a barrier would put back what its frame had before it, for a choice older than that in the frame's goal

		if (ch->barrier && q->st.cp && (ch->st.cur_ctx < GET_CURR_CHOICE()->st.fp) && !trail_chgen(q, ch->st.cur_ctx, ch->chgen))
			return false;
	}

	return true;
}

// Any catch/3 still there may not take a later ball. Each is blocked as when its goal exits with choices left: backtracking
// into the goal unblocks it.

static bool block_catchers(query *q, pl_idx from)
{
	const pl_idx to = q->st.cp;

	for (pl_idx cp = from+1; cp < to; cp++) {
		choice *ch = GET_CHOICE(cp);

		if (!ch->catchme_retry || ch->block_catcher || !is_catch(ch->st.instr))
			continue;

		cell *tmp = alloc_heap(q, 2);

		if (!tmp)
			return false;

		make_instr(tmp, g_sys_block_catcher_s, bif_sys_block_catcher_1, 1, 1);
		make_uint(tmp+1, cp);
		cell *save = q->st.instr;
		q->st.instr = tmp;
		const bool ok = push_choice(q);
		q->st.instr = save;

		if (!ok)
			return false;

		GET_CHOICE(cp)->block_catcher = true;
	}

	return true;
}

// Return to the reset/3 at cp: if its Ball or Cont doesn't unify, shift/1 fails, as in Scryer.
// The ball is passed in, never left in q->ball, where catch/3 would take a retry for an exception.

static bool return_to_reset(query *q, pl_idx cp, cell *ball, pl_ctx ball_ctx)
{
	const choice *ch = GET_CHOICE(cp);
	q->st.instr = ch->st.instr;
	q->st.cur_ctx = ch->st.cur_ctx;
	enter_module_by_id(q, ch->st.mid);
	GET_FIRST_ARG0(p1, any, ch->st.instr);
	GET_NEXT_ARG(p2, any);
	GET_NEXT_ARG(p3, any);

	if (!unify(q, p2, p2_ctx, ball, ball_ctx) || q->did_throw || !unify(q, p3, p3_ctx, q->cont, q->cont_ctx) || q->did_throw)
		return false;

	// As when reset/3's goal exits: restore the cut generation, and drop the barrier unless the goal left choices.
	// Its reset flag stays set, so backtracking into those choices can shift to it again.

	for (const pl_idx left = left_choices(q, cp); q->st.cp > left;) {
		const choice *top = GET_CURR_CHOICE();
		GET_FRAME(top->st.cur_ctx)->chgen = top->chgen;		// as leaving it would, for what is gone back into in that frame
		drop_choice(q);
	}

	const bool is_det = (q->st.cp-1) == cp;
	CHECKED(drop_barrier(q, cp));

	if (is_det) {
		CHECKED(drop_cut_choices(q));
		return true;
	}

	CHECKED(block_catchers(q, cp));
	return true;
}

// A compiled control construct starts here if its first instruction carries its source term and length: see compile.c.
// The length is negative for forall/2's action, the source then being that of the whole.

static bool is_compiled_block(const cell *c, const cell **src, pl_int *len)
{
	if (!is_builtin(c))
		return false;

	unsigned arity = get_arity(c);

	if (!(is_named(c, g_sys_succeed_on_retry_s) && ((arity == 3) || (arity == 4)))
		&& !(is_named(c, g_sys_fail_on_retry_s) && (arity == 3))
		&& !(is_named(c, g_sys_catch_s) && (arity == 5)))
		return false;

	const cell *tail = c + c->num_cells;
	*src = tail[-2].val_ptr;
	*len = get_smallint(tail-1);
	return true;
}

// A goal of a continuation, or with no c the $module/1 that the next ones run in m. With is_catch it is a catch/3 that all
// the ones before it, inner cells of them, go on in: c is its Catcher, its Recovery comes next, run in m if that is set.
// With is_not it is \+ c. Its ncuts !/0s are a clause's own, or cut the choices from cp up too. With is_else only that goes.

typedef struct {
	const cell *c;
	const module *m;
	pl_ctx ctx;
	pl_idx inner, cp;
	unsigned ncuts;
	bool is_catch:1, is_not:1, is_else:1, is_clause_cut:1;
} cont_goal;

enum { CUT_CELLS = 7, ELSE_CELLS = 4 };			// (!, '$cut_left'/4) and '$cut_else'/3

static bool is_cut_left(const cell *c)
{
	return is_interned(c) && (c->val_off == g_conjunction_s) && (get_arity(c) == 2) && is_interned(c+1) && (c[1].val_off == g_cut_s)
		&& is_interned(c+2) && (c[2].val_off == g_sys_cut_left_s);
}

// How many cells to step into or over to go from goal to goal of a body, M:G's too, without the conditions as a ! there is
// their own

static pl_idx next_goal(const cell *c)
{
	const unsigned arity = is_interned(c) ? get_arity(c) : 0;

	if ((arity == 2) && !is_cut_left(c)) {
		if ((c->val_off == g_conjunction_s) || (c->val_off == g_disjunction_s))
			return 1;

		if ((c->val_off == g_if_then_s) || (c->val_off == g_soft_cut_s) || (c->val_off == g_colon_s))
			return 1 + c[1].num_cells;
	}

	return (arity == 3) && (c->val_off == g_if_s) ? 1 + c[1].num_cells : c->num_cells;
}

// Is it a !/0 that isn't known to be a clause's own?

static bool is_open_cut(const cell *c)
{
	return is_interned(c) && (c->val_off == g_cut_s) && !get_arity(c) && !(c->flags & FLAG_INTERNED_CLAUSE_CUT);
}

static unsigned count_cuts(const cell *c)
{
	unsigned n = 0;

	for (pl_idx i = 0; i < c->num_cells; i += next_goal(c+i))
		n += is_open_cut(c+i);

	return n;
}

// Collect every pending goal from the shift point up to (but excluding)
// the reset barrier. Two passes: without goals it just counts (goals +
// total goal cells), with it fills the array. m is the module the goals
// being scanned run in, first that of the first one taken, and cur the one
// the last leaves (NULL if that isn't known yet). None after a fail/0 is
// taken, unless a catch/3 round it may go on.

typedef struct {
	cont_goal *goals;
	const module *m, *first, *cur;
	unsigned n, ncatch, total;
	unsigned ncuts, open_cuts;				// the !/0s to cut what the shift left, and those since open_from not known to yet
	unsigned open_from;
	pl_idx reset_cp, left_cp;
	bool hit, collector, fails;
} cont_scan;

static void add_cont_goal(query *q, cont_scan *cs, const cell *c, pl_ctx ctx, bool is_not)
{
	if (cs->fails)
		return;

	const bool is_module = is_named(c, g_sys_module_s) && (get_arity(c) == 1) && is_builtin(c);
	const cell *arg = is_module ? deref(q, (cell*)c+1, ctx) : NULL;
	const bool sets = arg && is_atom(arg);

	if (!cs->n)
		cs->first = cs->cur = cs->m;

	if (cs->m && (cs->m != cs->cur) && !sets) {
		if (cs->goals) cs->goals[cs->n] = (cont_goal){ .m = cs->m };
		cs->total += 2;
		cs->n++;
		cs->cur = cs->m;
	}

	const unsigned ncuts = is_not ? 0 : count_cuts(c);
	cs->open_cuts += ncuts;
	cs->fails = is_interned(c) && (c->val_off == g_fail_s) && !get_arity(c) && !is_not;
	if (cs->goals) cs->goals[cs->n] = (cont_goal){ .c = c, .ctx = ctx, .is_not = is_not, .ncuts = ncuts };
	cs->total += (is_not ? 1 : 0) + c->num_cells;
	cs->n++;

	// It goes on in the one a M:Goal is compiled to set, or to go back to

	if (is_module) {
		cs->cur = sets ? find_module_of(q->pl, arg) : NULL;
		cs->m = NULL;
	}
}

// Each !/0 since the last of these is in the goal of the construct that ends here, which the shift is inside of: a
// condition, a \+, a call/N... In the continuation it can't reach the choices that goal left from cp up, so these are cut
// as well. With none they are a clause's own, which cut only what has been left since the clause went on, as in SWI.

static void close_cont_cuts(cont_scan *cs, pl_idx cp, bool is_clause)
{
	for (unsigned i = cs->open_from; cs->goals && cs->open_cuts && (i < cs->n); i++) {
		cs->goals[i].is_clause_cut = is_clause;
		cs->goals[i].cp = cs->goals[i].is_else ? cs->goals[i].cp : cp;
	}

	if (!is_clause) {
		cs->total += cs->open_cuts * (CUT_CELLS - 1);
		cs->ncuts += cs->open_cuts;
	}

	cs->open_cuts = 0;
	cs->open_from = cs->n;
}

// The choice that a construct the shift is inside of began with, or the next one to be pushed if that isn't known

static pl_idx construct_choice(query *q, const cont_scan *cs, const cell *c, pl_ctx ctx)
{
	const cell *arg = get_arity(c) == 1 ? deref(q, (cell*)c+1, ctx) : NULL;
	return arg && is_smallint(arg) && (get_smallint(arg) > (pl_int)cs->reset_cp) ? get_smalluint(arg) : cs->left_cp;
}

// The shift is inside the condition of a soft-cut, which ends here: when it succeeds, the else is still there to be cut

static void add_cont_else(query *q, cont_scan *cs, const cell *c, pl_ctx ctx)
{
	const pl_idx cp = construct_choice(q, cs, c, ctx);

	if (cs->fails || (cp >= cs->left_cp))
		return;

	if (!cs->n)
		cs->first = cs->cur = cs->m;

	if (cs->goals) cs->goals[cs->n] = (cont_goal){ .cp = cp, .is_else = true };
	cs->total += ELSE_CELLS;
	cs->n++;
}

// The shift is inside the goal of the catch/3 that this $block_catcher/1 ends, so what is left of that goal goes on in one.
// What follows is run in the module the catch/3 was called in, and a new one goes back to that the continuation starts in.

static void add_cont_catch(query *q, cont_scan *cs, const cell *c, pl_ctx ctx)
{
	const cell *arg = deref(q, (cell*)c+1, ctx);

	if (!is_smallint(arg) || (get_smallint(arg) < 0) || (get_smallint(arg) >= (pl_int)q->st.cp))
		return;

	const choice *ch = GET_CHOICE(get_smalluint(arg));
	const cell *src = ch->st.instr;
	pl_int len;

	if (!ch->catchme_retry || !is_catch(src))
		return;

	const module *m = module_by_id(q->pl, ch->st.mid);
	cs->m = m;

	if (!cs->n)
		return;

	is_compiled_block(src, &src, &len);
	const cell *catcher = NEXT_ARG(FIRST_ARG(src));
	const cell *recovery = NEXT_ARG(catcher);

	if (m == cs->first)
		m = NULL;

	if (cs->goals) cs->goals[cs->n] = (cont_goal){ .c = catcher, .m = m, .ctx = ch->st.cur_ctx, .is_catch = true };
	cs->total += 1 + catcher->num_cells + (m ? 2 : 0) + recovery->num_cells;
	cs->n++;
	cs->ncatch++;
	cs->cur = cs->first;
	cs->fails = false;
}

// Scan a run of goals starting at c (in ctx cc), appending each until the
// clause end. Stops early (and sets hit) at the reset's $drop_barrier
// instruction, which marks the boundary of the captured continuation.

static void scan_cont_segment(query *q, cont_scan *cs, const cell *c, pl_ctx cc, const module *m)
{
	cs->m = m;
	cs->open_cuts = 0;
	cs->open_from = cs->n;
	bool is_cut = false;

	while (c) {
		const bool is_own_cut = is_cut && !cs->fails;		// the ! just before this
		is_cut = false;

		// A heap-built call (call/1, once/1, a soft-cut, catch/3...) ends by returning to its caller's next goal.

		if (is_end(c)) {
			if (c->ret_instr)
				cs->m = module_by_id(q->pl, c->mid);

			c = c->ret_instr;
			continue;
		}

		// A compiled construct still to come goes in whole, as its source term: its instructions only work in place.

		const cell *src;
		pl_int len;

		if (is_compiled_block(c, &src, &len)) {
			const bool is_action = len < 0;
			add_cont_goal(q, cs, is_action ? NEXT_ARG(FIRST_ARG(src)) : src, cc, is_action);
			c += is_action ? -len : len;
			continue;
		}

		// These close off a construct the shift is inside, and only work in place too.

		if (is_interned(c) && (c->val_off == g_sys_block_catcher_s)) {
			close_cont_cuts(cs, construct_choice(q, cs, c, cc) + 1, false);
			add_cont_catch(q, cs, c, cc);
			c += c->num_cells;
			continue;
		}

		if (is_interned(c) && is_named(c, g_sys_cut_s)) {
			close_cont_cuts(cs, construct_choice(q, cs, c, cc) + 1, false);
			add_cont_else(q, cs, c, cc);
			c += c->num_cells;
			continue;
		}

		if (is_interned(c) && is_named(c, g_sys_catch_exit_s)) {
			close_cont_cuts(cs, construct_choice(q, cs, c, cc) + 1, false);
			c += c->num_cells;
			continue;
		}

		// A call's goal is run as its own cells, but a cut already made to reach further back stays as it is

		if (is_interned(c) && (c->val_off == g_conjunction_s) && (get_arity(c) == 2) && is_builtin(c)) {
			if (is_cut_left(c)) {
				add_cont_goal(q, cs, c, cc, false);
				c += c->num_cells;
			} else
				c++;

			continue;
		}

		// findall/3's $queue: the shift is inside a collector, whose solutions are kept in C.

		if (is_interned(c) && (c->val_off == g_sys_queue_s))
			cs->collector = true;

		// $drop_barrier ends the captured continuation ONLY when it is
		// the barrier planted by our own reset/3: its operand is the
		// choice-point index of that reset. Barriers from call/1,
		// catch/3, findall/3 etc. sit BETWEEN the shift and the reset
		// (eg. a tabled call under call/1, as Logtalk's debug wrapper
		// does) and must be skipped, not treated as the delimiter -
		// otherwise the continuation is truncated and answers come back
		// with unbound variables.

		if (is_interned(c) && (c->val_off == g_sys_drop_barrier_s)) {
			if ((get_arity(c) == 1) && is_smallint(c+1)
				&& (get_smallint(c+1) == (pl_int)cs->reset_cp)) {
				close_cont_cuts(cs, cs->reset_cp + 1, false);
				cs->hit = true;
				return;
			}

			// The ! that ends a condition takes the barrier, and so the else, with it. One in it leaves them.

			const pl_idx cp = construct_choice(q, cs, c, cc);

			if (is_own_cut) {
				cs->open_cuts--;
				close_cont_cuts(cs, cp + 1, false);
				cs->open_cuts = 1;
				cs->open_from = cs->n - 1;
				close_cont_cuts(cs, cp, false);
			} else
				close_cont_cuts(cs, cp + 1, false);

			c += c->num_cells;
			continue;
		}

		// Compiled if-then-else: a suspension inside a then-branch sees
		// the jump-over-the-else in its pending goals. Follow the jump
		// (its operand is the cell distance from the jump cell itself
		// to the landing cell) instead of capturing it as a goal.

		if (is_interned(c) && (c->val_off == g_sys_jump_s) && (get_arity(c) == 1)) {
			c += get_smallint(c+1);
			continue;
		}

		// The landing cell of an if-then-else is a bare true/0: harmless
		// to capture, skip it to keep continuations tidy.

		if (is_interned(c) && (c->val_off == g_true_s) && !get_arity(c) && c->bif_ptr) {
			c += c->num_cells;
			continue;
		}

		is_cut = is_open_cut(c);
		add_cont_goal(q, cs, c, cc, false);
		c += c->num_cells;
	}

	close_cont_cuts(cs, 0, true);
}

// The barrier is recognised by the $drop_barrier instruction that
// reset/3 installs after its goal.

static void collect_cont_goals(query *q, cont_scan *cs, pl_idx reset_cp, cont_goal *goals)
{
	*cs = (cont_scan){ .goals = goals, .reset_cp = reset_cp, .left_cp = left_choices(q, reset_cp) };

	// Segment 0: the rest of the shift's own clause body.
	scan_cont_segment(q, cs, q->st.instr + q->st.instr->num_cells, q->st.cur_ctx, q->st.m);

	// Walk up the frame chain; each frame contributes its caller's goals
	// *after* the call that entered it (f->instr points at the call site).
	pl_ctx f_ctx = q->st.cur_ctx;

	while (!cs->hit) {
		const frame *f = GET_FRAME(f_ctx);

		if (f->prev == (pl_ctx)CTX_NUL)
			break;

		if (f->instr)
			scan_cont_segment(q, cs, f->instr + f->instr->num_cells, f->prev, module_by_id(q->pl, f->mid));

		if (f->prev == f_ctx)
			break;

		f_ctx = f->prev;
	}
}

static pl_idx cont_goal_cells(const cont_goal *g)
{
	if (g->is_catch)
		return 1 + g->inner + g->c->num_cells + (g->m ? 2 : 0) + NEXT_ARG(g->c)->num_cells;

	if (g->is_else)
		return ELSE_CELLS;

	return g->c ? (g->is_not ? 1 : 0) + g->c->num_cells + (g->is_clause_cut ? 0 : g->ncuts * (CUT_CELLS - 1)) : 2;
}

// What is there to go on working for whatever opened it, and fails or takes the else if come to, unlike a choice of answers

static bool is_construct(const choice *ch)
{
	return ch->barrier || ch->catchme_retry || ch->catchme_exception || ch->register_cleanup || ch->reset || ch->rerun_on_retry;
}

// Only those at the top can go at once: until then a cut one fails if retried. Not a cleanup's, to be run when come to.

static void cut_choice(choice *ch)
{
	if (ch->register_cleanup)
		return;

	if (!ch->reset)								// with both it would be a reset/3's, see is_reset_handler()
		ch->fail_on_retry = true;

	ch->is_cut = true;
}

// Is this the choice that was pushed as this query's nth?

static bool is_same_choice(const query *q, const cell *qid, const cell *cp, const cell *pushed)
{
	return is_smallint(qid) && is_smallint(cp) && is_smallint(pushed) && ((uint64_t)get_smalluint(qid) == q->qid)
		&& (get_smalluint(cp) < q->st.cp) && (GET_CHOICE(get_smalluint(cp))->pushgen == (uint64_t)get_smalluint(pushed));
}

// The shifts there are on the way to here, each as what the push clock was: going back to a choice older than one takes it
// off, so a copy of its continuation can tell. Those with no choice left between them are one run, or a loop would add
// each, unless another has come off since.

static bool mark_shift(query *q, pl_idx top)
{
	const uint64_t now = q->push_clock;
	shift_mark *last = q->num_marks ? q->marks + (q->num_marks - 1) : NULL;

	if (last && !last->is_closed && (!top || (GET_CHOICE(top-1)->pushgen <= last->from))) {
		last->to = now;
		return true;
	}

	if (q->num_marks == q->max_marks) {
		const unsigned max = q->max_marks ? q->max_marks * 2 : 16;
		shift_mark *marks = TPL_realloc(q->marks, sizeof(shift_mark) * max);

		if (!marks)
			return false;

		q->marks = marks;
		q->max_marks = max;
	}

	q->marks[q->num_marks++] = (shift_mark){ .from = now, .to = now };
	return true;
}

void unmark_shifts(query *q, uint64_t pushed)
{
	const unsigned was = q->num_marks;

	while (q->num_marks && (q->marks[q->num_marks-1].to >= pushed))
		q->num_marks--;

	if (q->num_marks && (q->num_marks < was))
		q->marks[q->num_marks-1].is_closed = true;
}

static bool is_shift_marked(const query *q, uint64_t at)
{
	unsigned lo = 0, hi = q->num_marks;

	while (lo < hi) {
		const unsigned mid = lo + (hi - lo) / 2;

		if (q->marks[mid].to < at)
			lo = mid + 1;
		else
			hi = mid;
	}

	return (lo < q->num_marks) && (q->marks[lo].from <= at);
}

// '$cut_left'(Query, Choice, Pushed, Newest), after a ! whose construct a shift/1 left. The choices its goal made before
// the shift go, those from Choice, pushed as Pushed (or 0 if there were none), up to the one pushed as Newest. So do the
// choices of answers made since, in the handler or before another shift, as in SWI, but not what is open round us: its
// barriers, catchers and cleanups. If this query has gone back to before the shift, they are nothing to do with it.

static bool bif_sys_cut_left_4(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_ARG(p2,integer);
	GET_NEXT_ARG(p3,integer);
	GET_NEXT_ARG(p4,integer);
	q->total_inferences--;

	if (!is_smallint(p1) || !is_smallint(p4) || ((uint64_t)get_smalluint(p1) != q->qid))
		return true;

	const uint64_t newest = get_smalluint(p4);
	const bool is_there = is_same_choice(q, p1, p2, p3);

	if (!is_there && !is_shift_marked(q, newest))
		return true;

	pl_idx from = is_there ? (pl_idx)get_smalluint(p2) : q->st.cp;

	while (!is_there && from && (GET_CHOICE(from-1)->pushgen > newest))
		from--;

	for (pl_idx cp = from; cp < q->st.cp; cp++) {
		choice *ch = GET_CHOICE(cp);

		if (ch->pushgen > newest) {
			if (is_construct(ch))
				continue;

			// What unblocks a catch/3 when its goal is gone back into is done with only if the catch/3 is

			const cell *c = ch->st.instr;

			if (is_interned(c) && (c->val_off == g_sys_block_catcher_s)) {
				c = deref(q, (cell*)FIRST_ARG(c), ch->st.cur_ctx);

				if (!is_smallint(c) || (get_smalluint(c) >= cp) || !GET_CHOICE(get_smalluint(c))->is_cut)
					continue;
			}
		}

		cut_choice(ch);
	}

	CHECKED(drop_cut_choices(q));
	return true;
}

// '$cut_else'(Query, Choice, Pushed), after a soft-cut's condition that a shift/1 left: that choice has the else

static bool bif_sys_cut_else_3(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_ARG(p2,integer);
	GET_NEXT_ARG(p3,integer);
	q->total_inferences--;

	if (is_same_choice(q, p1, p2, p3)) {
		cut_choice(GET_CHOICE(get_smalluint(p2)));
		CHECKED(drop_cut_choices(q));
	}

	return true;
}

// The cells of the conjunction that goes in each catch/3

static void set_cont_inner(cont_goal *goals, unsigned n)
{
	pl_idx cells = 0;

	for (unsigned i = 0; i < n; i++) {
		if (goals[i].is_catch) {
			goals[i].inner = cells;
			cells = cont_goal_cells(goals+i);
		} else
			cells += (cells ? 1 : 0) + cont_goal_cells(goals+i);
	}
}

// Writes a goal with the !/0s in it that cut the choices from g->cp up too, or marks them as the clause's own. Those from the
// shift or before are known by what the push clock was, and if there were none there is no first one.

static cell *write_cuts(const query *q, const cont_scan *cs, cell *dst, const cont_goal *g)
{
	const bool is_left = g->cp < cs->left_cp;
	cell *start = dst;

	for (pl_idx i = 0, n; i < g->c->num_cells; i += n) {
		const cell *c = g->c + i;
		n = next_goal(c);

		if (!is_open_cut(c) || g->is_clause_cut) {
			dup_cells_by_ref(dst, c, g->ctx, n);

			if (is_open_cut(c) || (n < c->num_cells))
				dst->flags |= FLAG_INTERNED_CLAUSE_CUT;		// on one gone into, to fix its size below

			dst += n;
			continue;
		}

		make_instr(dst, g_conjunction_s, bif_iso_conjunction_2, 2, CUT_CELLS-1);
		SET_OP(dst, OP_XFY);
		dst++;
		make_instr(dst++, g_cut_s, bif_iso_cut_0, 0, 0);
		make_instr(dst++, g_sys_cut_left_s, bif_sys_cut_left_4, 4, 4);
		make_uint(dst++, q->qid);
		make_uint(dst++, is_left ? g->cp : 0);
		make_uint(dst++, is_left ? GET_CHOICE(g->cp)->pushgen : 0);
		make_uint(dst++, q->push_clock);
	}

	for (cell *c = dst; c-- > start;) {
		if (!get_arity(c) || !is_interned(c) || !(c->flags & FLAG_INTERNED_CLAUSE_CUT))
			continue;

		c->flags &= ~FLAG_INTERNED_CLAUSE_CUT;
		pl_idx n = 1;

		for (unsigned arity = get_arity(c); arity--;)
			n += c[n].num_cells;

		c->num_cells = n;
	}

	return dst;
}

// Writes the goals as a conjunction of that many cells, from the outermost catch/3 in, as a loop for there can be many. The
// heap releases what it trims, so take a reference to each cell, as everything else that writes the heap does.

static void write_cont_goals(const query *q, const cont_scan *cs, cell *dst, const cont_goal *goals, unsigned n, pl_idx cells)
{
	while (n) {
		unsigned from = n - 1;

		while (from && !goals[from].is_catch)
			from--;

		cell *inner = NULL;

		for (unsigned i = from; i < n; i++) {
			const cont_goal *g = goals + i;

			if (i < n - 1) {
				make_instr(dst, g_conjunction_s, bif_iso_conjunction_2, 2, cells-1);
				SET_OP(dst, OP_XFY);
				dst++;
				cells -= 1 + cont_goal_cells(g);
			}

			if (g->is_catch) {
				make_instr(dst, g_catch_s, bif_iso_catch_3, 3, cont_goal_cells(g)-1);
				inner = ++dst;
				dst += g->inner;
				dst += dup_cells_by_ref(dst, g->c, g->ctx, g->c->num_cells);
				const cell *recovery = NEXT_ARG(g->c);

				if (g->m) {
					make_instr(dst, g_colon_s, bif_iso_qualify_2, 2, 1 + recovery->num_cells);
					SET_OP(dst, OP_XFY);
					dst++;
					make_atom(dst++, g->m->name_idx);
				}

				dst += dup_cells_by_ref(dst, recovery, g->ctx, recovery->num_cells);
			} else if (g->is_else) {
				make_instr(dst++, g_sys_cut_else_s, bif_sys_cut_else_3, 3, 3);
				make_uint(dst++, q->qid);
				make_uint(dst++, g->cp);
				make_uint(dst++, GET_CHOICE(g->cp)->pushgen);
			} else if (!g->c) {
				make_instr(dst, g_sys_module_s, bif_sys_module_1, 1, 1);
				make_atom(dst+1, g->m->name_idx);
				dst += 2;
			} else {
				if (g->is_not)
					make_instr(dst++, g_negation_s, bif_iso_negation_1, 1, g->c->num_cells);

				if (g->ncuts)
					dst = write_cuts(q, cs, dst, g);
				else
					dst += dup_cells_by_ref(dst, g->c, g->ctx, g->c->num_cells);
			}
		}

		if (!inner)
			break;

		dst = inner;
		cells = goals[from].inner;
		n = from;
	}
}

static bool bif_shift_1(query *q)
{
	GET_FIRST_ARG(p1,nonvar);

	// The nearest reset/3 choice point that still encloses this shift, ie. whose
	// $drop_barrier lies ahead. One whose goal has exited but left choices is passed over.

	pl_idx reset_cp = 0;
	cont_scan cs = {0};

	for (pl_idx cp = q->st.cp; (cp > 0) && !cs.hit; ) {
		const choice *ch = GET_CHOICE(--cp);

		if (!is_reset_handler(ch))
			continue;

		reset_cp = cp;
		collect_cont_goals(q, &cs, reset_cp, NULL);
	}

	// No reset/3 to return to: fail, as in Scryer.

	if (!cs.hit)
		return false;

	// A continuation can't take findall/3's collected solutions, or a with_output_to/2 capture, with it: raise, as SWI does.

	const unsigned n = cs.n, total_cells = cs.total;

	if (cs.collector || (open_captures(q) > GET_CHOICE(reset_cp)->capture_depth))
		return throw_error(q, p1, p1_ctx, "existence_error", "reset");

	if (n == 0) {
		// Empty continuation. NB. must be an executable true/0
		// instruction (with its builtin resolved), not a bare atom:
		// fabricated cells bypass the compiler's builtin lookup.
		cell *tmp2 = alloc_heap(q, 2);
		CHECKED(tmp2);
		make_instr(tmp2, g_cont_s, NULL, 1, 1);
		make_instr(tmp2+1, g_true_s, bif_iso_true_0, 0, 0);
		q->cont = tmp2;
		q->cont_ctx = q->st.cur_ctx;
		return return_to_reset(q, reset_cp, p1, p1_ctx);
	}

	cont_goal *goals = TPL_malloc(sizeof(cont_goal) * n);

	if (!goals)
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

	collect_cont_goals(q, &cs, reset_cp, goals);

	// Right-nested conjunctions, one in each catch/3 and the outermost: a comma cell for each goal but one + total goal
	// cells, wrapped in cont(...). If there is one goal there are no commas.
	// It is First:(...) unless all of user and for user, to go on in the
	// modules its goals are of and then come back to the one it was called in.
	const unsigned conj_cells = total_cells + (n - cs.ncatch - 1);
	const module *user_m = q->pl->user_m;
	const bool qualify = (cs.first != user_m) || (cs.cur != user_m) || (GET_CHOICE(reset_cp)->st.m != user_m);
	cell *tmp2 = alloc_heap(q, 1 + (qualify ? 2 : 0) + conj_cells);

	CHECKED(tmp2, TPL_free(goals));

	if (cs.ncuts) {
		const pl_idx top = cs.left_cp-1 > reset_cp ? cs.left_cp : reset_cp;		// the reset's goes too if nothing is left
		CHECKED(mark_shift(q, top), TPL_free(goals));
	}

	make_instr(tmp2, g_cont_s, NULL, 1, (qualify ? 2 : 0) + conj_cells);
	cell *dst = tmp2 + 1;

	if (qualify) {
		make_instr(dst, g_colon_s, bif_iso_qualify_2, 2, 1 + conj_cells);
		SET_OP(dst, OP_XFY);
		dst++;
		make_atom(dst++, cs.first->name_idx);
	}

	set_cont_inner(goals, n);
	write_cont_goals(q, &cs, dst, goals, n, conj_cells);
	TPL_free(goals);
	q->cont = tmp2;
	q->cont_ctx = q->st.cur_ctx;
	return return_to_reset(q, reset_cp, p1, p1_ctx);
}

#if TPL_FEATURE_NODES
// A handler that starts with '$task_death_path', as an actor's own catcher's does: what it caught ends the actor, so a
// sandbox's limit, past, throws no more at it, from its call on.

static bool begins_death_path(query *q, cell *h, pl_ctx h_ctx)
{
	if (is_compound(h) && (get_arity(h) == 2) && is_named(h, g_conjunction_s))
		h = deref(q, FIRST_ARG(h), h_ctx);

	return is_atom(h) && !strcmp(C_STR(q, h), "$task_death_path");
}
#endif

bool bif_sys_call_cleanup_3(query *q)
{
	GET_FIRST_ARG(p1,any);

	if (q->retry && q->ball) {
		GET_NEXT_ARG(p2,any);
		cell *tmp = clone_term_to_heap(q, q->ball, q->ball_ctx);
		if (!tmp) {
			if (is_var(p2)) {
				reset_var(q, p2, p2_ctx, q->ball, q->ball_ctx);
				return true;
			}
			return false;
		}
		if (unify(q, p2, p2_ctx, tmp, q->st.cur_ctx))
			return true;
		if (is_var(p2) && (q->oom || q->error || q->in_throw)) {
			reset_var(q, p2, p2_ctx, q->ball, q->ball_ctx);
			return true;
		}
		return false;
	}

	// Second time through? Try the recover goal, which rethrows, so an abort runs the cleanup too...

	if ((q->retry == QUERY_EXCEPTION) || (q->retry == QUERY_ABORT)) {
		GET_NEXT_ARG(p2,any);
		GET_NEXT_ARG(p3,callable);
		q->retry = QUERY_OK;

#if TPL_FEATURE_NODES
		// A limit passed that no goal has thrown for yet, memory past the stack's or its account's, is past here too.

		if (!q->limit_out && q->budget && (q->stack_over || (q->account && alloc_account_over(q->account))))
			q->limit_out = LIMIT_STACK;

		if (q->limit_out && begins_death_path(q, p3, p3_ctx))
			q->death_path = true;
#endif

		cell tmp2;
		make_instr(&tmp2, g_call_s, bif_iso_call_1, 1, 0);
		const bool oom = q->oom, error = q->error;
		cell *tmp = prepare_call(q, CALL_NOSKIP, &tmp2, p3_ctx, p3->num_cells+3);

		if (!tmp && release_oom_reserve(q)) {			// as do_cleanup()
			q->oom = oom;
			q->error = error;
			tmp = prepare_call(q, CALL_NOSKIP, &tmp2, p3_ctx, p3->num_cells+3);
		}

		CHECKED(tmp);
		tmp->num_cells += p3->num_cells;
		pl_idx num_cells = 1;
		num_cells += dup_cells_by_ref(tmp+num_cells, p3, p3_ctx, p3->num_cells);
		make_instr(tmp+num_cells++, g_sys_cleanup_if_det_s, bif_sys_cleanup_if_det_1, 1, 1);
		make_uint(tmp+num_cells++, q->st.cp);
		make_call(q, tmp+num_cells);
		CHECKED(push_catcher(q, QUERY_EXCEPTION));

		// NOT q->oom: see throw_error(). An oom still set here was never
		// turned into a ball, so the allocation that failed is still
		// unaccounted for and execution must not continue over it.

		q->error = false;
		q->st.instr = tmp;
		return true;
	}

	if (q->retry)
		return false;

	// First time through? Try the primary goal...

	bool status;

	if (!expand_goal(q, &p1, &p1_ctx, &status))
		return status;

	cell *tmp = prepare_call(q, CALL_NOSKIP, p1, p1_ctx, 3);
	CHECKED(tmp);
	pl_idx num_cells = p1->num_cells;
	make_instr(tmp+num_cells++, g_sys_cleanup_if_det_s, bif_sys_cleanup_if_det_1, 1, 1);
	make_uint(tmp+num_cells++, q->st.cp);
	make_call(q, tmp+num_cells);
	CHECKED(push_catcher(q, QUERY_RETRY));
	q->st.instr = tmp;
	return true;
}

bool bif_sys_call_check_1(query *q)
{
	GET_FIRST_ARG(p1,callable);

	if ((is_builtin(p1) && !is_evaluable(p1)
		&& (is_named(p1, g_conjunction_s) || is_named(p1, g_disjunction_s)
			|| is_named(p1, g_if_then_s) || is_named(p1, g_soft_cut_s))
		) || !get_arity(p1)) {
		CHECKED(init_tmp_heap(q));
		p1 = clone_term_to_tmp(q, p1, p1_ctx);
		CHECKED(p1);
		bool status;
		return call_check(q, p1, &status, false) ? true : status;
	}

	return true;
}

// '$call_check'(Goal, Len), where Goal is compiled in place from here on, Len cells in all. Each variable in it then runs as
// a call of its own, which is wrong for one that hides a ! or an if-then now: see expand_goal(). That goal is called as it is,
// and its cells skipped.

bool bif_sys_call_check_2(query *q)
{
	GET_FIRST_ARG(p1,callable);

	if (has_plain_goals(q, p1, p1_ctx))
		return true;

	if (!hides_control(q, p1, p1_ctx))
		return bif_sys_call_check_1(q);

	return call_goal(q, CALL_NOSKIP, p1, p1_ctx, q->st.instr + get_smalluint(q->st.instr + q->st.instr->num_cells - 1));
}

static bool bif_sys_register_cleanup_1(query *q)
{
	if (q->retry) {
		GET_FIRST_ARG(p1,callable);
		bool status;

		if (!expand_goal(q, &p1, &p1_ctx, &status))
			return status;

		cell *tmp = prepare_call(q, CALL_NOSKIP, p1, p1_ctx, 3);
		CHECKED(tmp);									// out of memory it was written through
		pl_idx num_cells = p1->num_cells;
		make_instr(tmp+num_cells++, g_cut_s, bif_iso_cut_0, 0, 0);
		make_instr(tmp+num_cells++, g_fail_s, bif_iso_fail_0, 0, 0);
		make_call(q, tmp+num_cells);
		q->st.instr = tmp;
		return true;
	}

	CHECKED(push_choice(q));
	choice *ch = GET_CURR_CHOICE();
	ch->register_cleanup = true;
	return true;
}

// setup_call_cleanup/3 holds thread signals and time limits from before its
// Setup until its cleanup is registered, so neither can throw in between, as in SWI.
// Its callers make no predicate call before it, so call_mid is the module that
// called them: unless that is user's, a sandbox's or, in a sandbox's task, a
// library's keeping no state, the block holds off a sandbox's limits and kill.

static bool bif_sys_sig_block_1(query *q)
{
	GET_FIRST_ARG(p1,var);

#if TPL_FEATURE_NODES
	if (!q->block_held) {
		const module *m = module_by_id(q->pl, q->call_mid);

		if (!m || ((m != q->pl->user_m) && !m->is_sandbox && (!q->sandbox || !module_keeps_no_state(m))))
			q->block_held = q->sig_block + 1;
	}
#endif

	cell tmp;
	make_int(&tmp, q->sig_block);
	q->sig_block++;
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

// Back to level B: a block opened at B or above is closed. Raising the level, as an actor's own code does, holds.

static bool bif_sys_sig_unblock_1(query *q)
{
	GET_FIRST_ARG(p1,integer);
	unsigned b = get_smallint(p1);

#if TPL_FEATURE_NODES
	if (q->block_held > b)
		q->block_held = 0;
	else if ((b > q->sig_block) && !q->block_held)
		q->block_held = q->sig_block + 1;
#endif

	q->sig_block = b;
	return true;
}

bool bif_sys_get_level_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	cell tmp;
	make_int(&tmp, q->st.cp);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

bool bif_sys_drop_barrier_1(query *q)
{
	GET_FIRST_ARG(p1,integer)
	q->total_inferences--;
	CHECKED(drop_barrier(q, get_smalluint(p1)));
	return true;
}

bool bif_sys_fail_on_retry_1(query *q)
{
	cell *c = q->st.instr + 1;
	pl_ctx c_ctx = q->st.cur_ctx;
	unsigned var_num;

	if (is_ref(c)) {
		c_ctx = c->val_ctx;
		var_num = c->var_num;
	} else if (is_var(c)) {
		var_num = c->var_num;
	} else {
		return throw_error(q, c, c_ctx, "type_error", "var");
	}

	slot *e = get_slot(q, GET_FRAME(c_ctx), var_num);
	cell *p1 = deref(q, c, c_ctx);
	pl_ctx p1_ctx = q->latest_ctx;

	if (!is_var(p1)) {
		if (!is_integer(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "var");
		unshare_cell(&e->c);
		memset(e, 0, sizeof(slot));
		p1 = &e->c;
		p1_ctx = c_ctx;
	}

	cell tmp;
	make_uint(&tmp, (pl_uint)q->st.cp);
	CHECKED(push_fail_on_retry_with_barrier(q));
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

bool bif_sys_succeed_on_retry_1(query *q)
{
	GET_FIRST_ARG(p1,integer);
	CHECKED(push_succeed_on_retry(q, get_smalluint(p1)));
	return true;
}

bool bif_sys_succeed_on_retry_2(query *q)
{
	GET_FIRST_ARG(p1,var);
	GET_NEXT_ARG(p2,integer);
	cell tmp;
	make_uint(&tmp, (pl_uint)q->st.cp);
	CHECKED(push_succeed_on_retry_with_barrier(q, get_smalluint(p2)));
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

bool bif_sys_jump_1(query *q)
{
	GET_FIRST_ARG(p1,integer);
	q->st.instr += get_smallint(p1);
	return true;
}

// member/2 as compile.c emits it, '$member'(X, L, V). V is a hidden variable whose slot holds the rest of the
// list between retries: it is written without trailing, so backtracking to this choicepoint leaves it be. A list
// cell is kept by pointer, being on the heap or in a clause, and a string's tail, made in a temporary, by value.

static void member_save(query *q, frame *f, pl_ctx f_ctx, slot *e, cell *t, pl_ctx t_ctx)
{
	unshare_cell(&e->c);

	if (is_var(t)) {
		make_ref(&e->c, t->var_num, t_ctx);
	} else if (is_string(t) || !is_compound(t)) {
		e->c = *t;
		share_cell(t);
		if (is_managed(t)) note_managed_slot(q, f, f_ctx);
	} else
		make_indirect(&e->c, t, t_ctx);
}

// An unbound tail is the Prolog definition's to extend: call member(X, Tail) in the rest's place.

static bool member_rest(query *q, cell *p1, pl_ctx p1_ctx, cell *t, pl_ctx t_ctx)
{
	cell goal;
	make_instr(&goal, g_member_s, NULL, 2, 0);
	cell *tmp = prepare_call(q, CALL_NOSKIP, &goal, q->st.cur_ctx, p1->num_cells + t->num_cells + 2);
	CHECKED(tmp);
	pl_idx num_cells = 1;
	num_cells += dup_cells_by_ref(tmp+num_cells, p1, p1_ctx, p1->num_cells);
	num_cells += dup_cells_by_ref(tmp+num_cells, t, t_ctx, t->num_cells);
	tmp->num_cells = num_cells;
	make_call(q, tmp+num_cells);
	q->st.instr = tmp;
	return true;
}

bool bif_sys_member_3(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_RAW_ARG(p3,var);
	const pl_ctx fv_ctx = is_ref(p3) ? p3->val_ctx : p3_ctx;
	frame *fv = GET_FRAME(fv_ctx);
	slot *e = get_slot(q, fv, p3->var_num);
	cell *l = p2;
	pl_ctx l_ctx = p2_ctx;

	if (q->retry) {
		if (is_indirect(&e->c)) {
			l = e->c.val_ptr;
			l_ctx = e->c.val_ctx;
		} else {
			l = deref(q, &e->c, q->st.cur_ctx);
			l_ctx = q->latest_ctx;
		}
	}

	if (is_var(l))
		return member_rest(q, p1, p1_ctx, l, l_ctx);

	if (!is_list(l))
		return false;

	PROLOG_LIST_HANDLER(l);
	cell *h = PROLOG_LIST_HEAD(l);
	h = deref(q, h, l_ctx);
	pl_ctx h_ctx = q->latest_ctx;
	cell *t = PROLOG_LIST_TAIL(l);
	t = deref(q, t, l_ctx);
	pl_ctx t_ctx = q->latest_ctx;

	// No choicepoint when nothing can follow, so member(X, [a]) stays deterministic as first-argument indexing has it

	if (is_list(t) || is_var(t)) {
		member_save(q, fv, fv_ctx, e, t, t_ctx);
		CHECKED(push_choice(q));
	} else {
		// The last: nothing retries, and backtracking over the frame never unshares its slots, so the saved tail goes now
		unshare_cell(&e->c);
		memset(e, 0, sizeof(slot));
	}

	return unify(q, p1, p1_ctx, h, h_ctx);
}

bool bif_sys_jump_if_nil_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,integer);

	if (is_nil(p1))
		q->st.instr += get_smallint(p2);

	return true;
}


static pl_idx restore_streams_walk(query *q, const cell *src, cell *dst)
{
	// Engine handles print as '$engine'(N) rather than '$stream'(N), and come back just the same.

	if (is_compound(src) && (get_arity(src) == 1)) {
		const bool is_engine = !strcmp(C_STR(q, src), "$engine");
		const cell *arg = src + 1;

		if ((is_engine || !strcmp(C_STR(q, src), "$stream")) && is_smallint(arg)) {
			make_int(dst, get_smallint(arg));
			dst->flags |= FLAG_INT_STREAM | (is_engine ? FLAG_INT_ENGINE : 0);
			return 1;
		}
	}

	if (is_compound(src)) {
		*dst = *src;
		pl_idx cnt = 1;
		const cell *p = src + 1;

		for (unsigned i = 0; i < get_arity(src); i++) {
			cnt += restore_streams_walk(q, p, dst + cnt);
			p += p->num_cells;
		}

		dst->num_cells = cnt;
		return cnt;
	}

	pl_idx nc = src->num_cells;

	for (pl_idx i = 0; i < nc; i++)
		dst[i] = src[i];

	return nc;
}

static void restore_streams(query *q, cell *ball)
{
	if (!ball || !is_compound(ball))
		return;

	cell *buf = TPL_malloc(sizeof(cell) * ball->num_cells);
	if (!buf) return;
	pl_idx n = restore_streams_walk(q, ball, buf);
	memcpy(ball, buf, sizeof(cell) * n);
	TPL_free(buf);
}

static cell *parse_to_heap_(query *q, const char *src, int *vars_at)
{
	SB(s);
	SB_sprintf(s, "%s.", src);
	parser *p2 = parser_create(q->st.m);
	check_error(p2, SB_free(s));
	frame *f = GET_CURR_FRAME();
	p2->read_term_slots = *vars_at >= 0 ? (unsigned)*vars_at : f->actual_slots;
	p2->skip = true;
	p2->flags.double_quote_chars = true;				// as print_ball_to_strbuf() wrote its strings
	p2->flags.double_quote_codes = p2->flags.double_quote_atom = false;
	p2->srcptr = SB_cstr(s);
	tokenize(p2, false, false);
	process_clause(p2->m, p2->cl);
	p2->read_term_slots = 0;
	SB_free(s);

	if (p2->num_vars && (*vars_at < 0)) {
		int at = create_vars(q, p2->num_vars);

		if (at < 0) {
			parser_destroy(p2);
			return NULL;
		}

		*vars_at = at;
	}

	cell *tmp = alloc_heap(q, p2->cl->cells->num_cells);
	check_error(tmp, parser_destroy(p2));
	dup_cells(tmp, p2->cl->cells, p2->cl->cells->num_cells);
	parser_destroy(p2);
	restore_streams(q, tmp);
	return tmp;
}

// The throw may be a memory error, so a ball that can't be read back spends a block of the reserve and tries again,
// clearing the flags the failed try set and reusing any variables it made.

static cell *parse_to_heap(query *q, const char *src)
{
	bool oom = q->oom, error = q->error;
	int vars_at = -1;
	cell *c = parse_to_heap_(q, src, &vars_at);

	if (!c && release_oom_reserve(q)) {
		q->oom = oom;
		q->error = error;
		c = parse_to_heap_(q, src, &vars_at);
	}

	return c;
}

// '$cut_cycles'(T, T1): T1 is T, each cycle cut at '...' as writeq/1 writes it, for a library to keep a caught ball as a
// fact, which can't be cyclic.

static bool bif_sys_cut_cycles_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);

	if (!is_cyclic_term(q, p1, p1_ctx))
		return unify(q, p2, p2_ctx, p1, p1_ctx);

	char *text = print_ball_to_strbuf(q, p1, p1_ctx);
	cell *tmp = text ? parse_to_heap(q, text) : NULL;
	TPL_free(text);
	CHECKED(tmp);
	return unify(q, p2, p2_ctx, tmp, q->st.cur_ctx);
}

// '$cycles'(V0,T0,...), the first goal of a cyclic one from another query: see image_to_goal()

bool bif_sys_cycles_2(query *q)
{
	CHECKED(join_cycles(q, q->st.instr));
	return true;
}

// A ball as a detached image of cells, outliving the unwind for each catcher to copy: vars numbered from 0, refcounted
// cells shared, slices owned. Built at the tmp heap's end, which is left as it was. Write options are cleared, as
// printing the ball used to: a write a throw cut short leaves its max_depth and the rest set, and the next write would
// take them.

cell *make_ball_image(query *q, cell *c, pl_ctx c_ctx)
{
	clear_write_options(q);

	if (!q->tmp_heap && !init_tmp_heap(q))
		return NULL;

	pl_idx save = q->tmphp;
	cell *tmp = clone_whole_to_tmp(q, c, c_ctx);
	cell *img = NULL;

	if (tmp && (rebase_detached(tmp) != UINT_MAX)) {
		img = TPL_malloc(sizeof(cell) * tmp->num_cells);

		if (img) {
			dup_cells(img, tmp, tmp->num_cells);

			if (!unslice_cells(img, img->num_cells)) {
				free_ball_image(img);
				img = NULL;
			}
		}
	}

	q->tmphp = save;
	return img;
}

cell *copy_ball_image(const cell *img)
{
	cell *dst = TPL_malloc(sizeof(cell) * img->num_cells);
	if (dst) dup_cells(dst, img, img->num_cells);
	return dst;
}

void free_ball_image(cell *img)
{
	if (!img) return;
	unshare_cells(img, img->num_cells);
	TPL_free(img);
}

// A catcher's copy of the ball, its vars fresh slots in the current frame, which rebase_term() makes one by one.

static cell *ball_to_heap_(query *q, const cell *img)
{
	cell *tmp = alloc_heap(q, img->num_cells);
	if (!tmp) return NULL;
	dup_cells_by_ref(tmp, img, q->st.cur_ctx, img->num_cells);
	unsigned end = rebase_term(q, tmp, GET_CURR_FRAME()->actual_slots, false);
	return GET_CURR_FRAME()->actual_slots >= end ? join_cycles(q, tmp) : NULL;
}

// As parse_to_heap(): the throw may be a memory error, so a copy that fails spends a block of the reserve and tries again.

static cell *ball_to_heap(query *q, const cell *img)
{
	bool oom = q->oom, error = q->error;
	cell *c = ball_to_heap_(q, img);

	if (!c && release_oom_reserve(q)) {
		q->oom = oom;
		q->error = error;
		c = ball_to_heap_(q, img);
	}

	return c;
}

// Non-static so a bif can raise a ball it built itself, rather than one
// throw_error3() composes from a type/expected pair. bif_dcgs.c needs
// this to reproduce library/dcgs.pl's [culprit-Term] error context,
// which is not a Name/Arity context and so cannot come from
// throw_error3(). Ownership of `ball` stays with the caller.

// Sentinel control-throws ($abort, unwind/1) are always shaped by
// throw_error3() as error(Sentinel, Context) - never bare. A ball from
// plain throw/1 (e.g. throw(bar)) has no such guarantee: peeking at
// ball+1 without first confirming that shape reads whatever heap cell
// happens to follow a 1-cell ball, which is how issue #1152 turned a
// deeply nested throw into a bogus "$abort"/"unwind" match. Its formal must be an atom or compound too: a string's
// text, as in error("$abort", _), is no sentinel's name.

static bool is_sentinel_control(query *q, cell *ball, const char *name)
{
	return is_compound(ball) && (get_arity(ball) == 2)
		&& !CMP_STRING_TO_CSTR(q, ball, "error")
		&& is_callable(ball+1)
		&& !strcmp(C_STR(q, ball+1), name);
}

// The calls a ball went through, printed as comments under one that nothing catches. They are read as the stack
// unwinds, up to one catcher at a time, so a frame is read once at most and only when it goes.

#define MAX_TRACE_CALLS 10

typedef struct call_trace_ call_trace;

struct call_trace_ {
	call_trace *next;					// in q->traces
	pl_ctx ctx;							// the next frame to read, CTX_NUL when none is left
	pl_ctx at;							// in q->traces, the frame whose cleanup is running
	unsigned num_calls;
	bool more;							// than MAX_TRACE_CALLS

	struct {
		const rule *r;					// only to compare: it may go before this is printed
		const char *filename;
		pl_idx name, times;
		unsigned mid, arity, line_num;
	} calls[MAX_TRACE_CALLS];
};

// The clause c is in, if in one, is the call to add: a call built on the heap returns to its caller's next goal.

static void trace_call(call_trace *t, const cell *c)
{
	if (!c)
		return;

	while (!is_end(c) || c->ret_instr)
		c = is_end(c) ? c->ret_instr : c + c->num_cells;

	const rule *r = c->owner;

	if (!r)
		return;

	if (t->num_calls && (t->calls[t->num_calls-1].r == r)) {
		t->calls[t->num_calls-1].times++;
		return;
	}

	const predicate *pr = r->owner;

	if (pr->is_builtin || (GET_POOL(pr->m, pr->key.val_off)[0] == '$'))
		return;

	if (t->num_calls == MAX_TRACE_CALLS) {
		t->more = true;
		return;
	}

	unsigned i = t->num_calls++;
	t->calls[i].r = r;
	t->calls[i].mid = pr->mid;
	t->calls[i].filename = r->filename;
	t->calls[i].name = pr->key.val_off;
	t->calls[i].arity = get_arity(&pr->key);
	t->calls[i].line_num = r->line_num_start ? r->line_num_start : r->line_num_end;
	t->calls[i].times = 1;
}

// Down to the frames the next catcher keeps, or to the first

static void trace_to_catcher(query *q, call_trace *t)
{
	if (t->ctx == CTX_NUL)
		return;

	pl_ctx from = 0;

	for (pl_idx i = q->st.cp; i > 0; i--) {
		const choice *ch = GET_CHOICE(i-1);

		if (ch->catchme_retry && !ch->block_catcher) {
			from = ch->st.fp;
			break;
		}
	}

	while ((t->ctx != CTX_NUL) && (t->ctx >= from) && !t->more) {
		const frame *f = GET_FRAME(t->ctx);
		trace_call(t, f->instr);
		t->ctx = f->prev;
	}

	if (t->more)
		t->ctx = CTX_NUL;
}

// Whether the catcher at q->st.instr is one of the library's that runs a cleanup and then rethrows what it took

static bool is_rethrown(query *q, bool (*fn)(query *))
{
	if (fn == bif_sys_call_cleanup_3)
		return true;

	if ((fn != bif_sys_catch_3) && (fn != bif_iso_catch_3))
		return false;

	const cell *arg = FIRST_ARG(q->st.instr);
	arg += arg->num_cells;
	arg += arg->num_cells;

	if (fn != bif_sys_catch_3) {
		const cell *c = deref(q, (cell*)arg, q->st.cur_ctx);

		while (is_named(c, g_conjunction_s) && (get_arity(c) == 2))
			c = FIRST_ARG(c) + FIRST_ARG(c)->num_cells;

		return is_named(c, g_sys_rethrow_s);
	}

	for (const cell *c = q->st.instr + get_smalluint(arg); !is_named(c, g_sys_catch_exit_s); c += c->num_cells) {
		if (is_named(c, g_sys_rethrow_s))
			return true;
	}

	return false;
}

static void free_traces_from(query *q, pl_ctx at)
{
	while (q->traces && (q->traces->at >= at)) {
		call_trace *save = q->traces;
		q->traces = save->next;
		TPL_free(save);
	}
}

void free_traces(query *q)
{
	free_traces_from(q, 0);
}

// Between a ball's catch and its rethrow a cleanup runs: t waits there. Any left by a cleanup within, cut short, go.

static void keep_trace(query *q, const call_trace *t)
{
	free_traces_from(q, q->st.cur_ctx);
	call_trace *tmp = TPL_malloc(sizeof(call_trace));

	if (!tmp)
		return;

	*tmp = *t;
	tmp->at = q->st.cur_ctx;
	tmp->next = q->traces;
	q->traces = tmp;
}

// Escaped if need be, for a newline would end the comment

static void print_trace_text(const char *src, bool quote)
{
	if (!quote && !strpbrk(src, "\r\n")) {
		fprintf(stderr, "%s", src);
		return;
	}

	char *text = formatted(src, strlen(src));
	fprintf(stderr, "'%s'", text ? text : "?");
	TPL_free(text);
}

static void print_trace(const query *q, const call_trace *t)
{
	for (unsigned i = 0; i < t->num_calls; i++) {
		const char *name = GET_POOL(q, t->calls[i].name);
		const module *m = module_by_id(q->pl, t->calls[i].mid);		// a cleanup may have seen it go
		fprintf(stderr, "   %% ");
		print_trace_text(name, needs_quoting(name, strlen(name)));
		fprintf(stderr, "/%u", t->calls[i].arity);

		if (m && t->calls[i].filename && t->calls[i].line_num) {
			fprintf(stderr, " at ");
			print_trace_text(get_loaded(m, t->calls[i].filename), false);
			fprintf(stderr, ":%u", t->calls[i].line_num);
		}

		if (t->calls[i].times > 1)
			fprintf(stderr, " (%u times)", (unsigned)t->calls[i].times);

		fprintf(stderr, "\n");
	}

	if (t->more)
		fprintf(stderr, "   %% ...\n");
}

// A created thread's goal leaves its uncaught ball to its status. Main's queries print it, even once thread_self/1 set
// thread_ptr, and so do the directives of a file that a thread loads.

static bool prints_ball(const query *q)
{
	return !q->thread_ptr || (q->thread_ptr == q->pl->main_thread) || (!q->is_thread && !q->parent);
}

static bool throw_no_room(query *q, cell *instr, cell *goal, bool is_memory_error);

// Called through find_exception_handler() in query.c, which holds back the frees an unwind would make

bool find_exception_handler_(query *q, cell *ball)
{
	errno = 0;

	// No image of the ball means no memory to make it, reported as below
	if (!ball) {
		q->oom = q->error = true;
		return false;
	}

	// Only a ball that would be printed is traced, and not one out of a leftover cleanup, whose callers are gone.

	const bool tracing = !q->is_engine && !q->is_callback && !q->noretry && prints_ball(q);
	call_trace trace;
	trace.num_calls = 0;
	trace.more = false;
	trace.ctx = CTX_NUL;

	if (tracing) {
		if (q->is_rethrow)
			free_traces_from(q, q->st.cur_ctx+1);

		if (q->is_rethrow && q->traces && (q->traces->at == q->st.cur_ctx)) {
			call_trace *save = q->traces;
			trace = *save;
			q->traces = save->next;
			TPL_free(save);
		} else if (!q->eval || q->eval_goal) {
			trace_call(&trace, q->eval ? q->eval_goal : q->st.instr);
			trace.ctx = q->eval ? q->eval_goal_ctx : q->st.cur_ctx;
		}

		trace_to_catcher(q, &trace);
	}

	q->eval_goal = NULL;				// about to go
	q->is_rethrow = false;
	q->cleanup_due = false;

	while (retry_choice(q)) {
		choice *ch = GET_CHOICE(q->st.cp);

		abandon_choice(q, ch, q->st.cp);

		// Unwinding to a cleanup noretry is to run: the ball, a cleanup's, waits for the older ones, as in SWI.

		if (q->cleanup_due) {
			if (!q->cleanup_ball)
				q->cleanup_ball = copy_ball_image(ball);

			q->cleanup_due = q->error = false;
			q->retry = QUERY_RETRY;
			bool ok = bif_sys_register_cleanup_1(q);
			q->retry = QUERY_OK;
			return ok;
		}

		if (ch->block_catcher)
			continue;

		if (!ch->catchme_retry)
			continue;

		q->ball = ball_to_heap(q, ball);

		// Copying the ball needs memory, and the throw that got us
		// here may itself be the memory error. Failing silently would
		// turn the exception into a quiet failure, so flag it and let
		// the toplevel report a memory error, re issue #801.

		if (!q->ball) {
			q->oom = q->error = true;
			return false;
		}

		q->ball_ctx = q->st.cur_ctx;

		// Use the catcher's own builtin (catch/3 or $call_cleanup/3).
		// Hardcoding bif_iso_catch_3 breaks $call_cleanup's rethrow path.

		builtins *bif = q->st.instr->bif_ptr;
		bool (*fn)(query *) = (bif && bif->fn) ? bif->fn : bif_iso_catch_3;

		// An abort already caught once skips catch/3 but still runs cleanups, as in SWI.

		if (is_sentinel_control(q, q->ball, "$abort")) {
			if (fn != bif_sys_call_cleanup_3) {
				q->ball = NULL;
				trace_to_catcher(q, &trace);
				continue;
			}

			q->retry = QUERY_ABORT;
		} else if (is_sentinel_control(q, q->ball, "unwind")) {
			q->retry = QUERY_ABORT;
		} else {
			q->retry = QUERY_EXCEPTION;
		}

		if (!fn(q)) {
			const bool no_room = q->walk_oom;
			q->ball = NULL;
			trace_to_catcher(q, &trace);

			// With no memory to match the ball this catcher is passed by, and it is a memory error that goes on

			if (no_room)
				return throw_no_room(q, q->st.instr, q->st.instr, false);

			continue;
		}

		if (tracing && is_rethrown(q, fn))
			keep_trace(q, &trace);

		cell *hook_ball = q->ball;
		pl_ctx hook_ball_ctx = q->ball_ctx;
		q->ball = NULL;

		// Phase 2: arm the recover goal. A nested throw during phase 1
		// may already have done this (retry cleared to QUERY_OK).

		if ((q->retry == QUERY_EXCEPTION) || (q->retry == QUERY_ABORT)) {
			if (!fn(q))
				continue;
		}

		// The catcher's match woke a hook, which decides before Recovery whether this catcher takes the ball.

		if (q->run_hook && !do_catch_hook(q, hook_ball, hook_ball_ctx)) {
			q->oom = q->error = true;
			return false;
		}

		return true;
	}

	// The first of several cleanups' exceptions is the one that ends the query.

	if (q->cleanup_ball)
		ball = q->cleanup_ball;

	cell *e = ball_to_heap(q, ball);
	pl_ctx e_ctx = q->st.cur_ctx;
	q->did_unhandled_exception = true;

	if (!e) {
		q->oom = q->error = true;
		return false;
	}

	if (is_sentinel_control(q, e, "unwind") || is_sentinel_control(q, e, "$abort")) {
		if (!q->is_thread && !q->is_task && !q->is_callback)
			fprintf(stdout, "%% Execution aborted\n");

		q->pl->did_dump_vars = true;
		q->ball = NULL;
		q->abort = true;
		return false;
	} else {
		q->ball = alloc_heap(q, ball->num_cells);		// still an image, for a thread's status
		if (!q->ball)
			return false;
		dup_cells(q->ball, ball, ball->num_cells);
		q->ball_ctx = q->st.cur_ctx;
	}

	// An engine keeps the ball for engine_next/2 to rethrow in its caller, printing it only if it can't, and a
	// foreign callback for its foreign call to.

	free_ball_image(q->engine_ball);
	q->engine_ball = q->is_engine || q->is_callback ? copy_ball_image(ball) : NULL;

	if (prints_ball(q) && !q->engine_ball) {
		prolog_lock(q->pl);

		if (!q->is_redo)
			fprintf(stdout, "   ");
		else
			fprintf(stdout, "  ");

		if (q->run_init && !q->error)
			fprintf(stdout, "\rWarning: Initialization goal exception: ");

		if (!q->run_init/*!is_interned(e)*/ && strcmp(C_STR(q, e), "error"))
			fprintf(stdout, "throw(");

		q->quoted = 1;
		print_term(q, stdout, e, e_ctx, 1);

		if (!q->run_init/*!is_interned(e)*/ && strcmp(C_STR(q, e), "error"))
			fprintf(stdout, ")");

		if (!is_empty(e)) fprintf(stdout, ".\n");
		fflush(stdout);					// print_term() flushed the rest, and a task's parent may wait for ever
		q->quoted = 0;
		print_trace(q, &trace);
		prolog_unlock(q->pl);
	}

	q->pl->did_dump_vars = true;
	q->error = true;
	q->abort = true;
	return false;
}

// For a ball that starts as text: read once onto the heap, then raised as any other.

bool find_exception_handler_text(query *q, const char *text)
{
	cell *c = text ? parse_to_heap(q, text) : NULL;
	cell *ball = c ? make_ball_image(q, c, q->st.cur_ctx) : NULL;
	bool ok = find_exception_handler(q, ball);
	free_ball_image(ball);
	return ok;
}

static bool is_memory_error_ball(query *q, cell *c, pl_ctx c_ctx)
{
	if (!is_compound(c) || (get_arity(c) != 2) || CMP_STRING_TO_CSTR(q, c, "error"))
		return false;

	cell *e = deref(q, c+1, c_ctx);

	if (!is_compound(e) || (get_arity(e) != 1) || CMP_STRING_TO_CSTR(q, e, "resource_error"))
		return false;

	cell *what = deref(q, e+1, q->latest_ctx);
	return is_atom(what) && !CMP_STRING_TO_CSTR(q, what, "memory");
}

static bool bif_iso_throw_1(query *q)
{
	GET_FIRST_ARG(p1,any);

	if (is_var(p1))
		return throw_error(q, p1, p1_ctx, "instantiation_error", "var");

	// A memory error, as call_cleanup/2 rethrows one, spends a block of the reserve before its ball is copied;
	// any other ball spends one only if copying it fails.

	if (is_memory_error_ball(q, p1, p1_ctx))
		release_oom_reserve(q);

	bool oom = q->oom, error = q->error;
	cell *ball = make_ball_image(q, p1, p1_ctx);

	if (!ball && release_oom_reserve(q)) {
		q->oom = oom;
		q->error = error;
		ball = make_ball_image(q, p1, p1_ctx);
	}

	CHECKED(ball);
	bool ok = find_exception_handler(q, ball);
	free_ball_image(ball);
	return ok;
}

// A cleanup done, its ball goes on from where it was caught

static bool bif_sys_rethrow_1(query *q)
{
	q->is_rethrow = true;
	return bif_iso_throw_1(q);
}

// Whether instruction c lies in clause cl, as written or as compiled.

static bool in_clause(const clause *cl, const cell *c)
{
	if (!c)
		return false;

	if ((c >= cl->cells) && (c < cl->cells + cl->cidx))
		return true;

	if (!cl->alt)
		return false;

	const cell *end = cl->alt;

	while (!is_end(end))
		end += end->num_cells;

	return (c >= cl->alt) && (c < end);
}

// The static library predicate one of whose clauses holds instruction c. Only q->st.pr, the last predicate entered, is
// tried, as clauses can be freed under a stale q->st.dbe but predicates live until their module goes.

static const predicate *library_caller(query *q, const cell *c)
{
	const predicate *pr = q->st.pr;

	if (!pr || pr->is_dynamic || (C_STR(q, &pr->key)[0] == '$'))
		return NULL;

	if (!pr->is_builtin && !(pr->head && pr->head->filename && !strncmp(pr->head->filename, "library/", 8)))
		return NULL;

	for (const rule *r = pr->head; r; r = r->next) {
		if (in_clause(&r->cl, c))
			return pr;
	}

	return NULL;
}

// One string cell per comma-separated part of expected; the caller sized the term by counting the commas

static pl_idx make_expected(cell *tmp, const char *expected, bool *made)
{
	pl_idx n = 0;
	const char *ptr;

	while ((ptr = strchr(expected, ',')) != NULL) {
		*made &= make_cstringn(tmp+n++, expected, ptr - expected);
		expected = ptr + 1;
	}

	*made &= make_cstring(tmp+n++, expected);
	return n;
}

static bool throw_error3_(query *q, cell *c, pl_ctx c_ctx, const char *err_type, const char *expected, cell *goal);

// A memory error is about to be raised instead, and that the query was to end for want of room to walk or bind goes with it

static void clear_oom(query *q)
{
	if (q->walk_oom)
		q->error = false;

	q->oom = q->walk_oom = false;
}

// With no memory to make an error, that is the error, which the reserve has room for; the query ends if it has not

static bool throw_no_room(query *q, cell *instr, cell *goal, bool is_memory_error)
{
	q->in_throw = false;

	if (is_memory_error)
		return find_exception_handler(q, NULL);

	release_oom_reserve(q);
	clear_oom(q);
	return throw_error3_(q, instr, q->st.cur_ctx, "resource_error", "memory", goal);
}

// The name of part of an error, hardly ever a new one. Short of memory for it, it spends a block of the reserve.

static pl_idx error_atom(query *q, const char *name)
{
	pl_idx off = new_atom(q->pl, name);

	if ((off == ERR_IDX) && release_oom_reserve(q))
		off = new_atom(q->pl, name);

	return off != ERR_IDX ? off : g_error_s;
}

static bool throw_error3_(query *q, cell *c, pl_ctx c_ctx, const char *err_type, const char *expected, cell *goal)
{
	const bool is_memory_error = !strcmp(err_type, "resource_error") && expected && !strcmp(expected, "memory");

	if (/*g_tpl_interrupt ||*/ q->halt || q->pl->halt)
		return false;

	if (q->in_throw) {
		q->oom = q->error = true;
		return false;
	}

	q->in_throw = true;
	q->did_throw = true;
	q->quoted = 0;

	if (!strncmp(expected, "iso_", 4))
		expected += 4;
	else if (!strncmp(expected, "input_", 6))			// input_stream_or_alias, which takes user too
		expected += 6;
	else if (!strncmp(expected, "output_", 7))
		expected += 7;

	char tmpbuf[1024];
	snprintf(tmpbuf, sizeof(tmpbuf), "%s", expected);
	tmpbuf[sizeof(tmpbuf)-1] = '\0';
	char *ptr;

	if (!strcmp(err_type, "type_error")
		&& ((ptr = strstr(tmpbuf, "_or")) != NULL))
		*ptr = '\0';

	if (!strcmp(err_type, "type_error") && (!strcmp(expected, "stream") || !strcmp(expected, "stream_or_alias"))) {
		if (is_atom(c)) {
			err_type = "existence_error";
			expected = tmpbuf;
		} else if (is_smallint(c) && (c->flags & FLAG_INT_STREAM)) {
			err_type = "existence_error";
			expected = tmpbuf;
		} else
			err_type = "domain_error";
	} else
		expected = tmpbuf;

	char functor[1024];
	functor[0] = '\0';

	if (!strcmp(expected, "smallint"))
		expected = "integer";

	cell tmpc = {0}, *instr = q->st.instr ? q->st.instr : &tmpc;
	if (!c) c = &tmpc;
	if (!goal) goal = &tmpc;

	// A '$' helper's error names the library predicate it was called from, length/2 for '$skip_max_list'/4, until that
	// clause calls another predicate, which q->st.pr then names.

	if (!is_end(goal) && !is_empty(goal) && (C_STR(q, goal)[0] == '$')) {
		const predicate *pr = library_caller(q, q->st.instr);

		if (pr)
			goal = (cell*)&pr->key;
	}

	// A goal naming nothing took its name from atom index zero, printing dummy/0, re issue #801.

	const bool no_context = is_end(goal) || is_empty(goal);

	const size_t functor_len = MIN_OF(C_STRLEN(q, goal), sizeof(functor) - 1);
	snprintf(functor, sizeof(functor), "%.*s", (int)functor_len, C_STR(q, goal));

	int extra = 0;
	const char *eptr = expected;

	while ((eptr = strchr(eptr, ',')) != NULL) {
		extra += 1;
		eptr++;
	}

	bool is_abolish = false;

	// These take Name/Arity, which their errors report as it is.

	if (!strcmp(C_STR(q, instr), "abolish") || !strcmp(C_STR(q, instr), "thread_local") || !strcmp(C_STR(q, instr), "multifile")
		|| !strcmp(C_STR(q, instr), "dynamic") || !strcmp(C_STR(q, instr), "discontiguous"))
		is_abolish = true;

	if (!strcmp(C_STR(q, instr), "$call_check"))
		strcpy(functor, "call");

	bool is_builtin = false, evaluable = false, is_op = false;

	// Only an atom, compound or string culprit has a name: a number's or variable's val_off is not an atom offset

	if (is_interned(c) || is_cstring(c)) {
		get_builtin_term(q->st.m, c, &is_builtin, &evaluable);
		is_op = search_op(q->st.m, C_STR(q, c), NULL, true) > 0;
	}

	// A clause a static predicate won't take or give up names it as Name/Arity, as ISO, Scryer and GNU do; a culprit
	// that already is one is kept.

	bool is_pi = is_compound(c) && (get_arity(c) == 2) && !CMP_STRING_TO_CSTR(q, c, "/")
		&& is_atom(FIRST_ARG(c)) && is_integer(NEXT_ARG(FIRST_ARG(c)));
	bool want_pi = !strcmp(err_type, "permission_error") && !strcmp(expected, "modify,static_procedure")
		&& (is_compound(c) || is_atom(c)) && !is_pi;

	cell *tmp;
	bool made = true;

	// An unbound culprit is an instantiation error whatever was expected, and names the predicate as in SWI and Scryer. A
	// resource has no culprit, and a goal that ran out of memory can be a variable.

	if (is_var(c) && !q->cycle_error && strcmp(err_type, "resource_error"))
		err_type = "instantiation_error";

	if (!strcmp(err_type, "unwind")) {
		//printf("error(%s(%s),(%s)/%u).\n", err_type, C_STR(q, c), functor, get_arity(goal));
		tmp = alloc_heap(q, 6+(c->num_cells-1));

		if (!tmp)
			return throw_no_room(q, instr, goal, is_memory_error);

		pl_idx num_cells = 0;
		make_instr(tmp+num_cells++, g_error_s, NULL, 2, 5+(c->num_cells-1));
		make_instr(tmp+num_cells++, error_atom(q, err_type), NULL, 1, 1+(c->num_cells-1));
		dup_cells_by_ref(tmp+num_cells, c, c_ctx, c->num_cells);
		num_cells += c->num_cells;
		make_instr(tmp+num_cells, g_slash_s, NULL, 2, 2);
		SET_OP(tmp+num_cells, OP_YFX); num_cells++;
		make_atom(tmp+num_cells++, error_atom(q, functor));
		make_int(tmp+num_cells, !is_string(goal)?get_arity(goal):0);
	} else if (!strcmp(err_type, "type_error") && !strcmp(expected, "var")) {
		err_type = "uninstantiation_error";
		//printf("error(%s(%s),(%s)/%u).\n", err_type, C_STR(q, c), functor, get_arity(goal));
		tmp = alloc_heap(q, 6+(c->num_cells-1));

		if (!tmp)
			return throw_no_room(q, instr, goal, is_memory_error);

		pl_idx num_cells = 0;
		make_instr(tmp+num_cells++, g_error_s, NULL, 2, 5+(c->num_cells-1));
		make_instr(tmp+num_cells++, error_atom(q, err_type), NULL, 1, 1+(c->num_cells-1));
		dup_cells_by_ref(tmp+num_cells, c, c_ctx, c->num_cells);
		num_cells += c->num_cells;
		make_instr(tmp+num_cells, g_slash_s, NULL, 2, 2);
		SET_OP(tmp+num_cells, OP_YFX); num_cells++;
		make_atom(tmp+num_cells++, error_atom(q, functor));
		make_int(tmp+num_cells, !is_string(goal)?get_arity(goal):0);
	} else if (!strcmp(err_type, "type_error") && !strcmp(expected, "evaluable")) {
		//printf("error(%s(%s,(%s)/%u),(%s)/%u).\n", err_type, expected, C_STR(q, c), get_arity(c), functor, get_arity(goal));
		tmp = alloc_heap(q, 9);

		if (!tmp)
			return throw_no_room(q, instr, goal, is_memory_error);

		pl_idx num_cells = 0;
		make_instr(tmp+num_cells++, g_error_s, NULL, 2, 8);
		make_instr(tmp+num_cells++, error_atom(q, err_type), NULL, 2, 4);
		made &= make_cstring(tmp+num_cells++, expected);
		make_instr(tmp+num_cells, g_slash_s, NULL, 2, 2);
		SET_OP(tmp+num_cells, OP_YFX); num_cells++;
		tmp[num_cells] = *c;
		share_cell(c);
		if (is_callable(c)) { tmp[num_cells].num_cells = 1; CLR_OP(tmp+num_cells); set_arity(&tmp[num_cells], 0); }
		num_cells++;
		make_int(tmp+num_cells++, get_arity(c));
		make_instr(tmp+num_cells, g_slash_s, NULL, 2, 2);
		SET_OP(tmp+num_cells, OP_YFX); num_cells++;
		make_atom(tmp+num_cells++, error_atom(q, functor));
		make_int(tmp+num_cells, !is_string(goal)?get_arity(goal):0);
	} else if (!strcmp(err_type, "permission_error") && is_compound(c) && CMP_STRING_TO_CSTR(q, c, "/") && (c->num_cells > 1) && is_var(FIRST_ARG(c))) {
		//printf("error(%s(%s,(%s)/%u),(%s)/%u).\n", err_type, expected, tmpbuf, get_arity(c), functor, get_arity(goal));
		tmp = alloc_heap(q, 9+extra);

		if (!tmp)
			return throw_no_room(q, instr, goal, is_memory_error);

		pl_idx num_cells = 0;
		make_instr(tmp+num_cells++, g_error_s, NULL, 2, 8+extra);
		make_instr(tmp+num_cells++, error_atom(q, err_type), NULL, 2+extra, 4+extra);

		num_cells += make_expected(tmp+num_cells, expected, &made);

		make_instr(tmp+num_cells, g_slash_s, NULL, 2, 2);
		SET_OP(tmp+num_cells, OP_YFX); num_cells++;
		tmp[num_cells] = *c;
		share_cell(c);
		if (is_callable(c)) { tmp[num_cells].num_cells = 1; CLR_OP(tmp+num_cells); set_arity(&tmp[num_cells], 0); }
		num_cells++;
		make_int(tmp+num_cells++, get_arity(c));
		make_instr(tmp+num_cells, g_slash_s, NULL, 2, 2);
		SET_OP(tmp+num_cells, OP_YFX); num_cells++;
		make_atom(tmp+num_cells++, error_atom(q, functor));
		make_int(tmp+num_cells, !is_string(goal)?get_arity(goal):0);
	} else if (!strcmp(err_type, "permission_error") && (is_builtin || (is_op && get_arity(c)) || want_pi) && !is_abolish) {
		//printf("error(%s(%s,(%s)/%u),(%s)/%u).\n", err_type, expected, tmpbuf, get_arity(c), functor, get_arity(goal));
		tmp = alloc_heap(q, 9+extra);

		if (!tmp)
			return throw_no_room(q, instr, goal, is_memory_error);

		pl_idx num_cells = 0;
		make_instr(tmp+num_cells++, g_error_s, NULL, 2, 8+extra);
		make_instr(tmp+num_cells++, error_atom(q, err_type), NULL, 2+extra, 4+extra);

		num_cells += make_expected(tmp+num_cells, expected, &made);

		make_instr(tmp+num_cells, g_slash_s, NULL, 2, 2);
		SET_OP(tmp+num_cells, OP_YFX); num_cells++;
		tmp[num_cells] = *c;
		share_cell(c);
		if (is_callable(c)) { tmp[num_cells].num_cells = 1; CLR_OP(tmp+num_cells); set_arity(&tmp[num_cells], 0); }
		num_cells++;
		make_int(tmp+num_cells++, get_arity(c));
		make_instr(tmp+num_cells, g_slash_s, NULL, 2, 2);
		SET_OP(tmp+num_cells, OP_YFX); num_cells++;
		make_atom(tmp+num_cells++, error_atom(q, functor));
		make_int(tmp+num_cells, !is_string(goal)?get_arity(goal):0);
	} else if (!strcmp(err_type, "instantiation_error")) {
		//printf("error(%s,(%s)/%u).\n", err_type, functor, get_arity(goal));
		tmp = alloc_heap(q, 5);

		if (!tmp)
			return throw_no_room(q, instr, goal, is_memory_error);

		pl_idx num_cells = 0;
		make_instr(tmp+num_cells++, g_error_s, NULL, 2, 4);
		made &= make_cstring(tmp+num_cells++, err_type);
		make_instr(tmp+num_cells, g_slash_s, NULL, 2, 2);
		SET_OP(tmp+num_cells, OP_YFX); num_cells++;
		make_atom(tmp+num_cells++, error_atom(q, functor));
		make_int(tmp+num_cells, !is_string(goal)?get_arity(goal):0);
	} else if (!strcmp(err_type, "existence_error") && !strcmp(expected, "procedure") && is_callable(c)) {
		//printf("error(%s(%s,(%s)/%u),(%s)/%u).\n", err_type, expected, tmpbuf, get_arity(c), functor, get_arity(goal));
		tmp = alloc_heap(q, 9);

		if (!tmp)
			return throw_no_room(q, instr, goal, is_memory_error);

		pl_idx num_cells = 0;
		make_instr(tmp+num_cells++, g_error_s, NULL, 2, 8);
		make_instr(tmp+num_cells++, error_atom(q, err_type), NULL, 2, 4);
		made &= make_cstring(tmp+num_cells++, expected);
		make_instr(tmp+num_cells, g_slash_s, NULL, 2, 2);
		SET_OP(tmp+num_cells, OP_YFX); num_cells++;
		const pl_idx name = intern_text(q->pl, c);
		made &= name != ERR_IDX;
		make_atom(tmp+num_cells++, name);
		make_int(tmp+num_cells++, get_arity(c));
		make_instr(tmp+num_cells, g_slash_s, NULL, 2, 2);
		SET_OP(tmp+num_cells, OP_YFX); num_cells++;
		make_atom(tmp+num_cells++, error_atom(q, functor));
		make_int(tmp+num_cells, !is_string(goal)?get_arity(goal):0);
	} else if (!strcmp(err_type, "representation_error")
		|| !strcmp(err_type, "evaluation_error")
		|| !strcmp(err_type, "syntax_error")
		|| !strcmp(err_type, "resource_error")) {
		//printf("error(%s(%s),(%s)/%u).\n", err_type, expected, functor, get_arity(goal));
		tmp = alloc_heap(q, 6);

		if (!tmp)
			return throw_no_room(q, instr, goal, is_memory_error);

		pl_idx num_cells = 0;
		make_instr(tmp+num_cells++, g_error_s, NULL, 2, 5);
		make_instr(tmp+num_cells++, error_atom(q, err_type), NULL, 1, 1);
		made &= make_cstring(tmp+num_cells++, expected);
		make_instr(tmp+num_cells, g_slash_s, NULL, 2, 2);
		SET_OP(tmp+num_cells, OP_YFX); num_cells++;
		make_atom(tmp+num_cells++, error_atom(q, functor));
		make_int(tmp+num_cells, !is_string(goal)?get_arity(goal):0);
	} else {
		//printf("error(%s(%s,(%s)),(%s)/%u).\n", err_type, expected, C_STR(q, c), functor, get_arity(goal));
		tmp = alloc_heap(q, 7+(c->num_cells-1)+extra);

		if (!tmp)
			return throw_no_room(q, instr, goal, is_memory_error);

		pl_idx num_cells = 0;
		make_instr(tmp+num_cells++, g_error_s, NULL, 2, 6+(c->num_cells-1)+extra);
		make_instr(tmp+num_cells++, error_atom(q, err_type), NULL, 2+extra, 2+(c->num_cells-1)+extra);

		num_cells += make_expected(tmp+num_cells, expected, &made);

		num_cells += dup_cells_by_ref(tmp+num_cells, c, c_ctx, c->num_cells);
		make_instr(tmp+num_cells, g_slash_s, NULL, 2, 2);
		SET_OP(tmp+num_cells, OP_YFX); num_cells++;
		make_atom(tmp+num_cells++, error_atom(q, functor));
		make_int(tmp+num_cells, !is_string(goal)?get_arity(goal):0);
	}

	if (!made)
		return throw_no_room(q, instr, goal, is_memory_error);

	// Every branch that names a culprit ends with the '/' instr and its two args; swap them for a var.

	if (no_context && (tmp->num_cells > 2)) {
		cell *culprit = tmp + tmp->num_cells - 3;

		if (is_compound(culprit) && is_named(culprit, g_slash_s)
			&& (get_arity(culprit) == 2)) {
			// A fresh slot: var zero would print the frame's first binding, and failing must not corrupt the term.

			int var_num = create_vars(q, 1);

			if (var_num >= 0) {
				make_ref(culprit, var_num, q->st.cur_ctx);
				tmp->num_cells -= 2;
			}
		}
	}

	cell *ball = make_ball_image(q, tmp, c_ctx);

	if (!ball)
		return throw_no_room(q, instr, goal, is_memory_error);

	bool ok = find_exception_handler(q, ball);
	free_ball_image(ball);
	q->in_throw = false;
	return ok;
}

// A big number fresh from arithmetic has refcnt 0, owned by the evaluator's cell: hold it while the error term
// shares it, where unwinding unshared it back to 0 and freed it under that cell

bool throw_error3(query *q, cell *c, pl_ctx c_ctx, const char *err_type, const char *expected, cell *goal)
{
	bigint *held = c && (is_bigint(c) || is_rational(c)) && is_managed(c) && c->val_bigint && !c->val_bigint->refcnt ? c->val_bigint : NULL;
	if (held) held->refcnt++;
	bool ok = throw_error3_(q, c, c_ctx, err_type, expected, goal);
	if (held) held->refcnt--;
	return ok;
}

bool throw_error2(query *q, cell *c, pl_ctx c_ctx, const char *err_type, const char *expected, cell *goal)
{
	cell tmp;
	tmp = goal[1];
	set_arity(&tmp, get_smallint(&goal[2]));
	return throw_error3(q, c, c_ctx, err_type, expected, &tmp);
}

bool throw_error(query *q, cell *c, pl_ctx c_ctx, const char *err_type, const char *expected)
{
	if ((q->st.m->flags.syntax_error == UNK_FAIL) && !strcmp(err_type, "syntax_error"))
		return false;

	bool is_memory_error = !strcmp(err_type, "resource_error")
		&& expected && !strcmp(expected, "memory");

	// Exception handling copies the ball, and again for each catcher it
	// unwinds to. Spend a block of the reserve before doing any of that
	// work; push_catcher() rearms it after recovery is ready.

	// A sandbox's bigint work stopped (charge_work() in query.c): a kill pending is thrown as the engine throws it, and
	// past its budget its limit, so a catch/3 can't take either for a memory error and go on.

#if TPL_FEATURE_NODES
	if (is_memory_error && q->budget && mp_work_get()->aborted) {
		mp_work_get()->aborted = false;
		q->did_throw = true;

		if (q->cancel_requested && q->is_task) {
			q->cancel_taken = true;
			q->cancel_due = false;
			return find_exception_handler_text(q, q->actor_task ? "error('$abort'(abort),task_cancel/1)" : "error(unwind(abort),task_cancel/1)");
		}

		return throw_budget(q);
	}
#endif

	if (is_memory_error)
		release_oom_reserve(q);

	// An allocation failure becomes a catchable ball HERE, and from here
	// on the ordinary exception machinery owns it - so drop q->oom now.
	//
	// The catchers used to clear it instead, unconditionally. That let
	// catch/3 recover (issue #1094) but it also cleared an oom that had
	// NOT been turned into a ball: the failed alloc_grow() returned 0, so
	// the array never grew, and execution simply carried on over an
	// undersized stack. Clearing at the throw keeps #1094 working while
	// leaving a genuinely unhandled OOM set, so the query loop still
	// hard-stops on it.
	//
	// If throw_error3()'s own allocations fail below, oom is set again -
	// which is right: that one really is unrecoverable.

	if (is_memory_error)
		clear_oom(q);

	return throw_error3(q, c, c_ctx, err_type, expected, q->st.instr);
}

// Whether foreign handle c can be used where type (0 for any) is wanted: of that type, and its object not freed.

bool foreign_usable(const cell *c, pl_idx type)
{
	const blob *b = c->val_blob;
	return (!type || (b->type == type)) && !b->dead;
}

// The error for a handle foreign_usable() refused, returned as a throw is; the name is copied, as throwing can grow the pool.

bool throw_foreign_error(query *q, cell *c, pl_ctx c_ctx, pl_idx type)
{
	const blob *b = c->val_blob;
	const bool wrong = type && (b->type != type);
	char name[256];
	snprintf(name, sizeof(name), "%s", GET_POOL(q, wrong ? type : b->type));
	return throw_error(q, c, c_ctx, wrong ? "type_error" : "existence_error", name);
}

static bool bif_abort_0(query *q)
{
	return throw_error(q, q->st.instr, q->st.cur_ctx, "unwind", "abort");
}

static bool bif_sys_abort_0(query *q)
{
	return throw_error(q, q->st.instr, q->st.cur_ctx, "$abort", "abort");
}

builtins g_control_bifs[] =
{
	{"true", 0, bif_iso_true_0, NULL, true, false, BLAH},
	{"fail", 0, bif_iso_fail_0, NULL, true, false, BLAH},
	{"false", 0, bif_iso_fail_0, NULL, true, false, BLAH},
	{"!", 0, bif_iso_cut_0, NULL, true, false, BLAH},
	{",", 2, bif_iso_conjunction_2, ":callable,:callable", true, false, BLAH},
	{";", 2, bif_iso_disjunction_2, ":callable,:callable", true, false, BLAH},
	{"\\+", 1, bif_iso_negation_1, ":callable", true, false, BLAH},
	{"->", 2, bif_iso_if_then_2, ":callable,:callable", true, false, BLAH},
	{"call", 1, bif_iso_call_1, ":callable", true, false, BLAH},
	{"call", 2, bif_iso_call_n, ":callable,?term", true, false, BLAH},
	{"call", 3, bif_iso_call_n, ":callable,?term,term", true, false, BLAH},
	{"call", 4, bif_iso_call_n, ":callable,?term,?term,?term", true, false, BLAH},
	{"call", 5, bif_iso_call_n, ":callable,?term,?term,?term,?term", true, false, BLAH},
	{"call", 6, bif_iso_call_n, ":callable,?term,?term,?term,?term,?term", true, false, BLAH},
	{"call", 7, bif_iso_call_n, ":callable,?term,?term,?term,?term,?term,?term", true, false, BLAH},
	{"call", 8, bif_iso_call_n, ":callable,?term,?term,?term,?term,?term,?term,?term", true, false, BLAH},
	{"once", 1, bif_iso_once_1, ":callable", true, false, BLAH},
	{"throw", 1, bif_iso_throw_1, "+term", true, false, BLAH},
	{"catch", 3, bif_iso_catch_3, ":callable,?term,:callable", true, false, BLAH},

	{"*->", 2, bif_soft_if_then_2, ":callable,:callable", false, false, BLAH},
	{"if", 3, bif_if_3, ":callable,:callable,:callable", false, false, BLAH},
	{"ignore", 1, bif_ignore_1, ":callable", false, false, BLAH},
	{"forall", 2, bif_forall_2, ":callable,:callable", false, false, BLAH},
	{"reset", 3, bif_reset_3, ":callable,?term,-term", false, false, BLAH},
	{"shift", 1, bif_shift_1, "+term", false, false, BLAH},
	{"abort", 0, bif_abort_0, NULL, false, false, BLAH},

	{"$cut", 1, bif_sys_cut_1, "+integer", false, false, BLAH},
	{"$block_catcher", 1, bif_sys_block_catcher_1, NULL, false, false, BLAH},
	{"$catch", 5, bif_sys_catch_3, NULL, false, false, BLAH},
	{"$catch_exit", 1, bif_sys_catch_exit_1, NULL, false, false, BLAH},
	{"$cut_left", 4, bif_sys_cut_left_4, NULL, false, false, BLAH},
	{"$cut_else", 3, bif_sys_cut_else_3, NULL, false, false, BLAH},
	{"$set_if_var", 2, bif_sys_set_if_var_2, "?term,+term", false, false, BLAH},
	{"$cleanup_if_det", 1, bif_sys_cleanup_if_det_1, NULL, false, false, BLAH},
	{"$call_check", 1, bif_sys_call_check_1, "+callable", false, false, BLAH},
	{"$call_check", 2, bif_sys_call_check_2, "+callable,+integer", false, false, BLAH},
	{"$drop_barrier", 1, bif_sys_drop_barrier_1, "+integer", false, false, BLAH},
	{"$get_level", 1, bif_sys_get_level_1, "?integer", false, false, BLAH},
	{"$sig_block", 1, bif_sys_sig_block_1, "-integer", false, false, BLAH},
	{"$sig_unblock", 1, bif_sys_sig_unblock_1, "+integer", false, false, BLAH},
	{"$register_cleanup", 1, bif_sys_register_cleanup_1, NULL, false, false, BLAH},
	{"$call_cleanup", 3, bif_sys_call_cleanup_3, NULL, false, false, BLAH},
	{"$rethrow", 1, bif_sys_rethrow_1, "+term", false, false, BLAH},
	{"$fail_on_retry", 1, bif_sys_fail_on_retry_1, "-integer", false, false, BLAH},
	{"$succeed_on_retry", 1, bif_sys_succeed_on_retry_1, "+integer", false, false, BLAH},
	{"$succeed_on_retry", 2, bif_sys_succeed_on_retry_2, "-integer,+integer", false, false, BLAH},
	{"$fail_on_retry", 3, bif_sys_fail_on_retry_1, NULL, false, false, BLAH},
	{"$succeed_on_retry", 3, bif_sys_succeed_on_retry_1, NULL, false, false, BLAH},
	{"$succeed_on_retry", 4, bif_sys_succeed_on_retry_2, NULL, false, false, BLAH},
	{"$jump", 1, bif_sys_jump_1, NULL, false, false, BLAH},
	{"$cycles", 2, bif_sys_cycles_2, "-term,+term", false, false, BLAH},
	{"$cut_cycles", 2, bif_sys_cut_cycles_2, "+term,-term", false, false, BLAH},
	{"$jump_if_nil", 2, bif_sys_jump_if_nil_2, "+term,+integer", false, false, BLAH},
	{"$member", 3, bif_sys_member_3, "?term,?term,-var", false, false, BLAH},
	{"$abort", 0, bif_sys_abort_0, NULL, false, false, BLAH},

	{0}
};
