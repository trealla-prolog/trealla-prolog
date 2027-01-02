#include <ctype.h>
#include <stdlib.h>
#include <string.h>

#include "module.h"
#include "parser.h"
#include "prolog.h"
#include "query.h"

static void copy_term(cell **dst, cell **src)
{
	unsigned n = copy_cells(*dst, *src, (*src)->num_cells);
	*dst += n;
	*src += n;
}

// call(M:G, A...) is compiled only if G, inside any M1:M2:..., is a cell to take the arguments: not a variable, nor
// an atom held as text, as one asserted from data built at run time may be.

static bool qualified_goal_callable(cell *c)
{
	while (is_interned(c) && (c->val_off == g_colon_s) && (get_arity(c) == 2))
		c = c + 1 + (c+1)->num_cells;

	return is_callable(c) && is_interned(c);
}

static void calln_check(module *m, cell *p1)
{
	bool found = false;

	if ((p1->match = search_predicate(m, p1)) != NULL) {
		p1->flags &= ~FLAG_INTERNED_BUILTIN;
	} else if ((p1->bif_ptr = get_builtin_term(m, p1, &found, NULL)), found) {
		p1->flags |= FLAG_INTERNED_BUILTIN;

		if (get_arity(p1) <= 2) {
			const char *functor = C_STR(m, p1);
			unsigned specifier;

			if (match_op(m, functor, &specifier, false))
				SET_OP(p1, specifier);
		}
	} else {
		p1->flags &= ~FLAG_INTERNED_BUILTIN;
	}
}

// A construct's first instruction ends with its source term and compiled length, so that
// shift/1 can capture a construct still to come whole: see scan_cont_segment().

static void make_block_info(cell **dst, cell *src)
{
	make_ptr((*dst)++, src);
	make_uint((*dst)++, 0);											// Dummy length
}

static void set_block_length(cell *start, const cell *end)
{
	make_uint(start + start->num_cells - 1, end - start);			// Real length
}

// That of the \+ Action inside forall(Cond, Action), which is no term of the source's: it is known by being negative

static void set_action_length(cell *start, const cell *end)
{
	make_int(start + start->num_cells - 1, start - end);
}

static void compile_term(predicate *pr, clause *cl, cell **dst, cell **src);

// Whether a goal's predicate is lists:member/2, itself or through the alias an import makes

static bool is_lists_member(const predicate *pr)
{
	if (pr && pr->alias)
		pr = pr->alias;

	return pr && pr->m && !strcmp(pr->m->name, "lists")
		&& (pr->key.val_off == g_member_s) && (get_arity(&pr->key) == 2);
}

// The eager callability check of issue #1110 clones the body at run time to keep a cyclic term safe, so
// emit it only where the body could fail the check: a variable leaf, or one that is not callable at all.
// One pass over the cells, a control construct's goals following it, so it recurses on no nesting.

static bool body_needs_call_check(const cell *c)
{
	const cell *end = c + c->num_cells;

	while (c < end) {
		if (is_control_pair(c)) {
			c++;
			continue;
		}

		if (is_var(c) || !is_interned(c))
			return true;

		c += c->num_cells;
	}

	return false;
}

// A builtin, or a control construct by its functor: one asserted from data built by functor/3, say, has no flag.

static bool is_builtin_goal(const cell *c)
{
	return is_builtin(c) || is_control_pair(c);
}

// A var, call(Var) or non-callable: a goal only known at run time.

static bool is_runtime_goal(const cell *c)
{
	return is_var(c) || !is_callable(c)
		|| (is_named(c, g_call_s) && (get_arity(c) == 1) && is_var(c+1));
}

// A Recovery only known at run time still goes through call/1, as catch/3 did.

static void compile_catch_goal(predicate *pr, clause *cl, cell **dst, cell **src)
{
	cell *c = *src;

	if (is_runtime_goal(c)) {
		if (is_callable(c))
			c++;

		make_instr((*dst)++, g_call_s, bif_iso_call_1, 1, c->num_cells);
		*dst += copy_cells(*dst, c, c->num_cells);
		*src += (*src)->num_cells;
		return;
	}

	if (is_builtin_goal(c)) {
		make_instr((*dst)++, g_sys_call_check_s, bif_sys_call_check_1, 1, c->num_cells);
		*dst += copy_cells(*dst, c, c->num_cells);
	}

	compile_term(pr, cl, dst, src);
}

// What a branching construct still has to emit once its last branch is compiled

typedef struct {
	cell *save_dst1, *save_dst2;
} open_branch;

static bool push_open_branch(open_branch **open, unsigned *cnt, unsigned *max, cell *save_dst1, cell *save_dst2)
{
	if (*cnt == *max) {
		unsigned n = *max ? *max * 2 : 16;
		open_branch *tmp = TPL_realloc(*open, sizeof(open_branch) * n);

		if (!tmp)
			return false;

		*open = tmp;
		*max = n;
	}

	(*open)[(*cnt)++] = (open_branch){save_dst1, save_dst2};
	return true;
}

static void close_branch(cell **dst, cell *save_dst1, cell *save_dst2)
{
	make_uint(save_dst2+1, *dst - save_dst2);					// Real value2
	make_instr((*dst)++, g_true_s, bif_iso_true_0, 0, 0);		// Landing
	set_block_length(save_dst1, *dst);
}

static void compile_goal(predicate *pr, clause *cl, cell **dst, cell **src);

// Chains of ',' and of ';', if-then-else and if/3 are looped down their last argument, so a long one can't exhaust the C stack

static void compile_term(predicate *pr, clause *cl, cell **dst, cell **src)
{
	open_branch *open = NULL;
	unsigned open_cnt = 0, open_max = 0;

	for (;;) {
		// T1 , T2

		while (is_named(*src, g_conjunction_s) && (get_arity((*src)) == 2)) {
			*src += 1;
			compile_term(pr, cl, dst, src);							// LHS
		}

		cell *c = (*src) + 1;

		// T1 -> T2 ; T3

		if (is_named(*src, g_disjunction_s) && (get_arity((*src)) == 2)
			&& is_interned(c) && (c->val_off == g_if_then_s) && (get_arity(c) == 2)) {
			cell *src0 = *src;
			*src += 2;
			unsigned var_num = cl->num_vars++;
			cell *save_dst1 = *dst;
			make_instr((*dst)++, g_sys_succeed_on_retry_s, bif_sys_succeed_on_retry_2, 4, 4);
			make_var((*dst)++, g_anon_s, var_num);
			make_uint((*dst)++, 0);										// Dummy value1
			make_block_info(dst, src0);
			compile_term(pr, cl, dst, src);								// Arg1
			make_instr((*dst)++, g_cut_s, bif_iso_cut_0, 0, 0);
			make_instr((*dst)++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
			make_var((*dst)++, g_anon_s, var_num);
			compile_term(pr, cl, dst, src);								// Arg2
			cell *save_dst2 = *dst;
			make_instr((*dst)++, g_sys_jump_s, bif_sys_jump_1, 1, 1);
			make_uint((*dst)++, 0);										// Dummy value2
			make_uint(save_dst1+2, *dst - save_dst1);					// Real value1
			if (push_open_branch(&open, &open_cnt, &open_max, save_dst1, save_dst2))
				continue;

			compile_term(pr, cl, dst, src);								// Arg3, recursed when it can't be stacked
			close_branch(dst, save_dst1, save_dst2);
			break;
		}

		// T1 *-> T2 ; T3

		if (is_named(*src, g_disjunction_s) && (get_arity((*src)) == 2)
			&& is_interned(c) && (c->val_off == g_soft_cut_s) && (get_arity(c) == 2)) {
			cell *src0 = *src;
			*src += 2;
			unsigned var_num = cl->num_vars++;
			cell *save_dst1 = *dst;
			make_instr((*dst)++, g_sys_succeed_on_retry_s, bif_sys_succeed_on_retry_2, 4, 4);
			make_var((*dst)++, g_anon_s, var_num);
			make_uint((*dst)++, 0);										// Dummy value1
			make_block_info(dst, src0);
			compile_term(pr, cl, dst, src);								// Arg1
			make_instr((*dst)++, g_sys_cut_s, bif_sys_cut_1, 1, 1);
			make_var((*dst)++, g_anon_s, var_num);
			make_instr((*dst)++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
			make_var((*dst)++, g_anon_s, var_num);
			compile_term(pr, cl, dst, src);								// Arg2
			cell *save_dst2 = *dst;
			make_instr((*dst)++, g_sys_jump_s, bif_sys_jump_1, 1, 1);
			make_uint((*dst)++, 0);										// Dummy value2
			make_uint(save_dst1+2, *dst - save_dst1);					// Real value1
			if (push_open_branch(&open, &open_cnt, &open_max, save_dst1, save_dst2))
				continue;

			compile_term(pr, cl, dst, src);								// Arg3, recursed when it can't be stacked
			close_branch(dst, save_dst1, save_dst2);
			break;
		}

		// T1 ; T2

		if (is_named(*src, g_disjunction_s) && (get_arity((*src)) == 2)) {
			cell *src0 = *src;
			*src += 1;
			cell *save_dst1 = *dst;
			make_instr((*dst)++, g_sys_succeed_on_retry_s, bif_sys_succeed_on_retry_1, 3, 3);
			make_uint((*dst)++, 0);										// Dummy value1
			make_block_info(dst, src0);
			compile_term(pr, cl, dst, src);								// LHS
			cell *save_dst2 = *dst;
			make_instr((*dst)++, g_sys_jump_s, bif_sys_jump_1, 1, 1);
			make_uint((*dst)++, 0);										// Dummy value1
			make_uint(save_dst1+1, *dst - save_dst1);					// Real value1
			if (push_open_branch(&open, &open_cnt, &open_max, save_dst1, save_dst2))
				continue;

			compile_term(pr, cl, dst, src);								// RHS, recursed when it can't be stacked
			close_branch(dst, save_dst1, save_dst2);
			break;
		}

		if (is_named(*src, g_if_s) && (get_arity((*src)) == 3)) {
			cell *src0 = *src;
			*src += 1;
			unsigned var_num = cl->num_vars++;
			cell *save_dst1 = *dst;
			make_instr((*dst)++, g_sys_succeed_on_retry_s, bif_sys_succeed_on_retry_2, 4, 4);
			make_var((*dst)++, g_anon_s, var_num);
			make_uint((*dst)++, 0);										// Dummy value1
			make_block_info(dst, src0);
			compile_term(pr, cl, dst, src);								// Arg1
			make_instr((*dst)++, g_sys_cut_s, bif_sys_cut_1, 1, 1);
			make_var((*dst)++, g_anon_s, var_num);
			make_instr((*dst)++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
			make_var((*dst)++, g_anon_s, var_num);
			compile_term(pr, cl, dst, src);								// Arg2
			cell *save_dst2 = *dst;
			make_instr((*dst)++, g_sys_jump_s, bif_sys_jump_1, 1, 1);
			make_uint((*dst)++, 0);										// Dummy value2
			make_uint(save_dst1+2, *dst - save_dst1);					// Real value1
			if (push_open_branch(&open, &open_cnt, &open_max, save_dst1, save_dst2))
				continue;

			compile_term(pr, cl, dst, src);								// Arg3, recursed when it can't be stacked
			close_branch(dst, save_dst1, save_dst2);
			break;
		}

		compile_goal(pr, cl, dst, src);
		break;
	}

	while (open_cnt--)
		close_branch(dst, open[open_cnt].save_dst1, open[open_cnt].save_dst2);

	TPL_free(open);
}

static void compile_goal(predicate *pr, clause *cl, cell **dst, cell **src)
{
	cell *c = (*src) + 1;

	// T1 -> T2

	if (is_named(*src, g_if_then_s) && (get_arity((*src)) == 2)) {
		cell *src0 = *src;
		unsigned var_num = cl->num_vars++;
		*src += 1;
		cell *save_dst1 = *dst;
		make_instr((*dst)++, g_sys_fail_on_retry_s, bif_sys_fail_on_retry_1, 3, 3);
		make_var((*dst)++, g_anon_s, var_num);
		make_block_info(dst, src0);
		compile_term(pr, cl, dst, src);								// Arg1
		make_instr((*dst)++, g_cut_s, bif_iso_cut_0, 0, 0);
		make_instr((*dst)++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
		make_var((*dst)++, g_anon_s, var_num);
		compile_term(pr, cl, dst, src);								// Arg2
		set_block_length(save_dst1, *dst);
		return;
	}

	// T1 *-> T2

	if (is_named(*src, g_soft_cut_s) && (get_arity((*src)) == 2)) {
		cell *src0 = *src;
		unsigned var_num = cl->num_vars++;
		*src += 1;
		cell *save_dst1 = *dst;
		make_instr((*dst)++, g_sys_fail_on_retry_s, bif_sys_fail_on_retry_1, 3, 3);
		make_var((*dst)++, g_anon_s, var_num);
		make_block_info(dst, src0);
		compile_term(pr, cl, dst, src);								// Arg1
		make_instr((*dst)++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
		make_var((*dst)++, g_anon_s, var_num);
		compile_term(pr, cl, dst, src);								// Arg2
		set_block_length(save_dst1, *dst);
		return;
	}

	if (is_named(*src, g_call_s) && (get_arity((*src)) > 1) && is_callable(c) && qualified_goal_callable(c)) {
		cell *src0 = *src;
		unsigned var_num = cl->num_vars++;
		uint32_t arity = get_arity((*src)) - 1;
		unsigned save_num_cells = (*src)->num_cells;
		*src += 1;
		cell *save_dst1 = *dst;
		make_instr((*dst)++, g_sys_fail_on_retry_s, bif_sys_fail_on_retry_1, 3, 3);
		make_var((*dst)++, g_anon_s, var_num);
		make_block_info(dst, src0);
		make_instr((*dst)++, g_sys_call_check_s, bif_sys_call_check_1, 1, save_num_cells-1);
		cell *save_dst = *dst;
		copy_term(dst, src);										// Functor
		cell *target = save_dst;

		// call(M:Goal, A...) must append to GOAL, not to the ':'
		// wrapper. Bumping the wrapper yields ':'/N with N>2 - a shape
		// only bif_iso_qualify_n() understands, and one that took the
		// runtime through a different module-resolution path than a
		// plain M:Goal(A...) body goal. Appending to the inner goal
		// keeps ':'/2, which bif_iso_qualify_2() already resolves in
		// the module it names.

		while (is_interned(target) && (target->val_off == g_colon_s)
			&& (get_arity(target) == 2)) {
			cell *mod = target + 1;
			target = mod + mod->num_cells;
		}

		set_arity(target, get_arity(target) + arity);

		while (arity--)
			copy_term(dst, src);									// Args

		// Each ':' around the goal, and the goal, now ends where the last argument does

		for (cell *t = save_dst; t != target; t = t + 1 + (t+1)->num_cells)
			t->num_cells = *dst - t;

		target->num_cells = *dst - target;

		if (target == save_dst)
			calln_check(pr->m, save_dst);
		cell *goal = *dst + (target - save_dst);
		*dst += copy_cells(*dst, save_dst, save_dst->num_cells);
		if (is_interned(goal)) {
			goal->flags &= ~FLAG_INTERNED_TAIL_CALL;
			goal->flags |= src0->flags & FLAG_INTERNED_TAIL_CALL;	// built from the closure: the call's own mark
		}
		make_instr((*dst)++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
		make_var((*dst)++, g_anon_s, var_num);
		set_block_length(save_dst1, *dst);
		return;
	}

	if (is_named(*src, g_call_s) && (get_arity((*src)) == 1)) {
		cell *src0 = *src;
		unsigned var_num = cl->num_vars++;
		*src += 1;
		cell *save_dst1 = *dst;
		make_instr((*dst)++, g_sys_fail_on_retry_s, bif_sys_fail_on_retry_1, 3, 3);
		make_var((*dst)++, g_anon_s, var_num);
		make_block_info(dst, src0);

		if (is_var(*src) || (is_builtin_goal(*src) && body_needs_call_check(*src))) {
			make_instr((*dst)++, g_sys_call_check_s, bif_sys_call_check_1, 1, (*src)->num_cells);
			*dst += copy_cells(*dst, *src, (*src)->num_cells);		// Arg2
		}

		compile_term(pr, cl, dst, src);								// Arg1
		make_instr((*dst)++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
		make_var((*dst)++, g_anon_s, var_num);
		set_block_length(save_dst1, *dst);
		return;
	}

	if (is_named(*src, g_once_s) && (get_arity((*src)) == 1)) {
		cell *src0 = *src;
		unsigned var_num = cl->num_vars++;
		*src += 1;
		cell *save_dst1 = *dst;
		make_instr((*dst)++, g_sys_fail_on_retry_s, bif_sys_fail_on_retry_1, 3, 3);
		make_var((*dst)++, g_anon_s, var_num);
		make_block_info(dst, src0);

		if (is_var(*src) || (is_builtin_goal(*src) && body_needs_call_check(*src))) {
			make_instr((*dst)++, g_sys_call_check_s, bif_sys_call_check_1, 1, (*src)->num_cells);
			*dst += copy_cells(*dst, *src, (*src)->num_cells);		// Arg2
		}

		compile_term(pr, cl, dst, src);								// Arg1
		make_instr((*dst)++, g_cut_s, bif_iso_cut_0, 0, 0);
		make_instr((*dst)++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
		make_var((*dst)++, g_anon_s, var_num);
		set_block_length(save_dst1, *dst);
		return;
	}

	// catch(Goal, Catcher, Recovery), left to catch/3 itself when Goal is only known at run time

	if (is_named(*src, g_catch_s) && (get_arity((*src)) == 3) && !is_runtime_goal(c)) {
		cell *src0 = *src;
		unsigned var_num = cl->num_vars++;
		*src += 1;
		cell *catcher = *src + (*src)->num_cells;
		cell *save_dst1 = *dst;
		make_instr((*dst)++, g_sys_catch_s, bif_sys_catch_3, 5, 4+catcher->num_cells);
		make_var((*dst)++, g_anon_s, var_num);
		*dst += copy_cells(*dst, catcher, catcher->num_cells);		// Catcher
		cell *save_skip = *dst;
		make_uint((*dst)++, 0);										// Dummy value1
		make_block_info(dst, src0);
		compile_catch_goal(pr, cl, dst, src);						// Goal
		make_instr((*dst)++, g_sys_block_catcher_s, bif_sys_block_catcher_1, 1, 1);
		make_var((*dst)++, g_anon_s, var_num);
		cell *save_dst2 = *dst;
		make_instr((*dst)++, g_sys_jump_s, bif_sys_jump_1, 1, 1);
		make_uint((*dst)++, 0);										// Dummy value2
		make_uint(save_skip, *dst - save_dst1);						// Real value1
		make_instr((*dst)++, g_true_s, bif_iso_true_0, 0, 0);		// Landing
		*src += (*src)->num_cells;									// Catcher
		compile_catch_goal(pr, cl, dst, src);						// Recovery
		make_instr((*dst)++, g_sys_catch_exit_s, bif_sys_catch_exit_1, 1, 1);
		make_var((*dst)++, g_anon_s, var_num);
		make_uint(save_dst2+1, *dst - save_dst2);					// Real value2
		make_instr((*dst)++, g_true_s, bif_iso_true_0, 0, 0);		// Landing
		set_block_length(save_dst1, *dst);
		return;
	}

	if (is_named(*src, g_ignore_s) && (get_arity((*src)) == 1)) {
		cell *src0 = *src;
		unsigned var_num = cl->num_vars++;
		*src += 1;
		cell *save_dst = *dst;
		make_instr((*dst)++, g_sys_succeed_on_retry_s, bif_sys_succeed_on_retry_2, 4, 4);
		make_var((*dst)++, g_anon_s, var_num);
		make_uint((*dst)++, 0);										// Dummy value
		make_block_info(dst, src0);

		if (is_var(*src) || (is_builtin_goal(*src) && body_needs_call_check(*src))) {
			make_instr((*dst)++, g_sys_call_check_s, bif_sys_call_check_1, 1, (*src)->num_cells);
			*dst += copy_cells(*dst, *src, (*src)->num_cells);		// Arg2
		}

		compile_term(pr, cl, dst, src);								// Arg1
		make_instr((*dst)++, g_cut_s, bif_iso_cut_0, 0, 0);
		make_instr((*dst)++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
		make_var((*dst)++, g_anon_s, var_num);
		make_uint(save_dst+2, *dst - save_dst);						// Real value
		make_instr((*dst)++, g_true_s, bif_iso_true_0, 0, 0);		// Landing
		set_block_length(save_dst, *dst);
		return;
	}

	if (is_named(*src, g_negation_s) && (get_arity((*src)) == 1)) {
		cell *src0 = *src;
		unsigned var_num = cl->num_vars++;
		*src += 1;
		cell *save_dst = *dst;
		make_instr((*dst)++, g_sys_succeed_on_retry_s, bif_sys_succeed_on_retry_2, 4, 4);
		make_var((*dst)++, g_anon_s, var_num);
		make_uint((*dst)++, 0);										// Dummy value
		make_block_info(dst, src0);

		if (is_var(*src) || body_needs_call_check(*src)) {
			make_instr((*dst)++, g_sys_call_check_s, bif_sys_call_check_1, 1, (*src)->num_cells);
			*dst += copy_cells(*dst, *src, (*src)->num_cells);		// Arg2
		}

		compile_term(pr, cl, dst, src);
		make_instr((*dst)++, g_cut_s, bif_iso_cut_0, 0, 0);
		make_instr((*dst)++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
		make_var((*dst)++, g_anon_s, var_num);
		make_instr((*dst)++, g_fail_s, bif_iso_fail_0, 0, 0);
		make_uint(save_dst+2, *dst - save_dst);						// Real value
		make_instr((*dst)++, g_true_s, bif_iso_true_0, 0, 0);		// Landing
		set_block_length(save_dst, *dst);
		return;
	}

	if (is_named(*src, g_forall_s) && (get_arity((*src)) == 2)) {
		cell *src0 = *src;
		unsigned var_num = cl->num_vars++;
		unsigned var_num2 = cl->num_vars++;
		*src += 1;
		cell *save_dst = *dst;
		make_instr((*dst)++, g_sys_succeed_on_retry_s, bif_sys_succeed_on_retry_2, 4, 4);
		make_var((*dst)++, g_anon_s, var_num);
		make_uint((*dst)++, 0);										// Dummy value
		make_block_info(dst, src0);

		if (is_var(*src) || (is_builtin_goal(*src) && body_needs_call_check(*src))) {
			make_instr((*dst)++, g_sys_call_check_s, bif_sys_call_check_1, 1, (*src)->num_cells);
			*dst += copy_cells(*dst, *src, (*src)->num_cells);		// Arg2
		}

		compile_term(pr, cl, dst, src);								// Cond

		cell *save_dst2 = *dst;
		make_instr((*dst)++, g_sys_succeed_on_retry_s, bif_sys_succeed_on_retry_2, 4, 4);
		make_var((*dst)++, g_anon_s, var_num2);
		make_uint((*dst)++, 0);										// Dummy value
		make_block_info(dst, src0);

		if (is_var(*src) || (is_builtin_goal(*src) && body_needs_call_check(*src))) {
			make_instr((*dst)++, g_sys_call_check_s, bif_sys_call_check_1, 1, (*src)->num_cells);
			*dst += copy_cells(*dst, *src, (*src)->num_cells);		// Arg2
		}

		compile_term(pr, cl, dst, src);								// Action

		// Action held, so this solution of Cond is no counterexample: fail back into Cond for the next.

		make_instr((*dst)++, g_cut_s, bif_iso_cut_0, 0, 0);
		make_instr((*dst)++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
		make_var((*dst)++, g_anon_s, var_num2);
		make_instr((*dst)++, g_fail_s, bif_iso_fail_0, 0, 0);
		make_uint(save_dst2+2, *dst - save_dst2);					// Real value
		make_instr((*dst)++, g_true_s, bif_iso_true_0, 0, 0);		// Landing: Action failed
		set_action_length(save_dst2, *dst);

		// Which makes it a counterexample, so the whole thing fails.

		make_instr((*dst)++, g_cut_s, bif_iso_cut_0, 0, 0);
		make_instr((*dst)++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
		make_var((*dst)++, g_anon_s, var_num);
		make_instr((*dst)++, g_fail_s, bif_iso_fail_0, 0, 0);
		make_uint(save_dst+2, *dst - save_dst);						// Real value
		make_instr((*dst)++, g_true_s, bif_iso_true_0, 0, 0);		// Landing: Cond ran out
		set_block_length(save_dst, *dst);
		return;
	}

	if (is_named(*src, g_notunify_s) && (get_arity((*src)) == 2)) {
		cell *src0 = *src;
		unsigned var_num = cl->num_vars++;
		*src += 1;
		cell *save_dst = *dst;
		make_instr((*dst)++, g_sys_succeed_on_retry_s, bif_sys_succeed_on_retry_2, 4, 4);
		make_var((*dst)++, g_anon_s, var_num);
		make_uint((*dst)++, 0);										// Dummy value
		make_block_info(dst, src0);
		cell *save_dst1 = *dst;
		make_instr((*dst), g_unify_s, bif_iso_unify_2, 2, 0);
		SET_OP(*dst, OP_XFX); (*dst)++;
		copy_term(dst, src);										// Arg1
		copy_term(dst, src);										// Arg2
		save_dst1->num_cells = *dst - save_dst1;					// Real value
		make_instr((*dst)++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
		make_var((*dst)++, g_anon_s, var_num);
		make_instr((*dst)++, g_fail_s, bif_iso_fail_0, 0, 0);
		make_uint(save_dst+2, *dst - save_dst);						// Real value
		make_instr((*dst)++, g_true_s, bif_iso_true_0, 0, 0);		// Landing
		set_block_length(save_dst, *dst);
		return;
	}

	if (is_named(*src, g_colon_s) && (get_arity((*src)) == 2) && is_callable((c))) {
		unsigned var_num1 = cl->num_vars++;
		*src += 1;
		make_instr((*dst)++, g_sys_module_s, bif_sys_module_1, 1, 1);
		make_var((*dst)++, g_anon_s, var_num1);
		make_instr((*dst)++, g_sys_module_s, bif_sys_module_1, 1, (*src)->num_cells);
		copy_term(dst, src);										// Arg1

		if ((is_builtin(*src) && is_op(*src)) || is_control_pair(*src)) {
			make_instr((*dst)++, g_sys_call_check_s, bif_sys_call_check_1, 1, (*src)->num_cells);
			*dst += copy_cells(*dst, *src, (*src)->num_cells);		// Arg2
		}

		copy_term(dst, src);										// Arg2
		make_instr((*dst)++, g_sys_module_s, bif_sys_module_1, 1, 1);
		make_var((*dst)++, g_anon_s, var_num1);
		return;
	}

	// member(X, L) that resolves to lists:member/2 runs as '$member'(X, L, V), V a hidden variable for its place in L


	if (is_named(*src, g_member_s) && (get_arity(*src) == 2) && is_lists_member((*src)->match)) {
		unsigned var_num = cl->num_vars++;
		*src += 1;
		cell *save_dst = *dst;
		make_instr((*dst)++, g_sys_member_s, bif_sys_member_3, 3, 0);
		copy_term(dst, src);										// X
		copy_term(dst, src);										// L
		make_var((*dst)++, g_anon_s, var_num);
		save_dst->num_cells = *dst - save_dst;
		return;
	}

#if 0
	if (!is_builtin(*src)) {
		predicate *pr2 = search_predicate(pr->m,  *src);

		if (pr2 && !pr2->is_dynamic) {
		}
	}
#endif

	copy_term(dst, src);
}

// Counts each variable's cells in [c, end) into cnt, which has room for n.

static void count_vars(const cell *c, const cell *end, unsigned *cnt, unsigned n)
{
	for (; c < end; c++) {
		if (is_var(c) && !is_ref(c) && (c->var_num < n))
			cnt[c->var_num]++;
	}
}

// A clause's marks hold for its own cells in their places, and one asserted from data brings those of wherever its
// cells were (a fact's argument, another clause's body), so they are cleared as it enters the database. Then the
// head's are set: a variable met once there cannot be in the goal argument it meets, so unify_head() binds it
// unchecked.

void reset_clause_marks(clause *cl)
{
	for (cell *c = cl->cells; !is_end(c); c++) {
		if (is_var(c))
			c->flags &= ~FLAG_VAR_FIRST;
		else if (is_interned(c))
			c->flags &= ~(FLAG_INTERNED_FIRST_VARS | FLAG_INTERNED_TAIL_CALL);
	}

	const unsigned n = cl->num_vars;
	unsigned local[64], *cnt = n <= 64 ? local : TPL_calloc(n, sizeof(unsigned));

	if (!cnt)
		return;

	memset(cnt, 0, sizeof(unsigned) * n);
	cell *h = get_head(cl->cells), *end = h + h->num_cells;
	count_vars(h, end, cnt, n);

	for (cell *c = h; c < end; c++) {
		if (is_var(c) && !is_ref(c) && (c->var_num < n) && (cnt[c->var_num] == 1))
			c->flags |= FLAG_VAR_FIRST;
	}

	if (cnt != local)
		TPL_free(cnt);
}

// The same for a compiled =/2: a variable at its first occurrence in the clause, met once in the goal, cannot be in
// what that goal unifies it with. The compiled goals are laid out in the order they run, after the head.

static void mark_first_unifies(clause *cl, cell *alt)
{
	const unsigned n = cl->num_vars;
	uint8_t *seen = TPL_calloc(n ? n : 1, 1);
	unsigned *cnt = TPL_calloc(n ? n : 1, sizeof(unsigned));

	if (!seen || !cnt) {
		TPL_free(seen);
		TPL_free(cnt);
		return;
	}

	const cell *h = get_head(cl->cells);

	for (const cell *c = h; c < h + h->num_cells; c++) {
		if (is_var(c) && !is_ref(c) && (c->var_num < n))
			seen[c->var_num] = 1;
	}

	for (cell *instr = alt; !is_end(instr); instr += instr->num_cells) {
		cell *end = instr + instr->num_cells;
		const bool unify = is_builtin(instr) && instr->bif_ptr && (instr->bif_ptr->fn == bif_iso_unify_2)
			&& (get_arity(instr) == 2);

		if (unify)
			count_vars(instr + 1, end, cnt, n);

		for (cell *c = instr + 1; c < end; c++) {
			if (!is_var(c) || is_ref(c) || (c->var_num >= n))
				continue;

			c->flags &= ~FLAG_VAR_FIRST;

			if (unify && !seen[c->var_num] && (cnt[c->var_num] == 1)) {
				c->flags |= FLAG_VAR_FIRST;
				instr->flags |= FLAG_INTERNED_FIRST_VARS;
			}
		}

		for (cell *c = instr + 1; c < end; c++) {
			if (is_var(c) && !is_ref(c) && (c->var_num < n)) {
				seen[c->var_num] = 1;
				cnt[c->var_num] = 0;
			}
		}
	}

	TPL_free(seen);
	TPL_free(cnt);
}

// The goals compile_term() runs into constructs of which it compiles each by a call of its own, or copies whole for
// '$call_check' or as call/N and M:G do. Nested copies copy the next, so the compiled body can grow by the square of
// their depth: the cells of those constructs are summed into *copying. And false if the calls would nest past max,
// the C stack's measure. One pass over the cells, the intervals of the goals compiled by a call on a stack max deep.

static bool compile_bounds(const cell *c, unsigned max, size_t *copying)
{
	const cell *ends_local[64], **ends = ends_local;
	const cell *end = c + c->num_cells;
	unsigned depth = 0, max_depth = 64;
	size_t n = 0;
	bool ok = true;

	while (c < end) {
		while (depth && (c >= ends[depth-1]))
			depth--;

		unsigned arity = is_interned(c) ? get_arity(c) : 0;

		if (!arity) {
			c += c->num_cells;
			continue;
		}

		const cell *last = c + 1;

		for (unsigned i = 1; i < arity; i++)
			last += last->num_cells;

		const cell *upto = NULL;		// the goals compiled by calls of their own run to here

		if (((arity == 2) && ((c->val_off == g_conjunction_s) || (c->val_off == g_disjunction_s)))
			|| ((arity == 3) && (c->val_off == g_if_s)))
			upto = last;				// all but the last, which is looped
		else if (((arity == 2) && ((c->val_off == g_if_then_s) || (c->val_off == g_soft_cut_s)
				|| (c->val_off == g_forall_s)))
			|| ((arity == 1) && ((c->val_off == g_call_s) || (c->val_off == g_once_s)
				|| (c->val_off == g_ignore_s) || (c->val_off == g_negation_s)))
			|| ((arity == 3) && (c->val_off == g_catch_s))) {
			upto = c + c->num_cells;

			if ((c->val_off != g_if_then_s) && (c->val_off != g_soft_cut_s))
				n += c->num_cells;
		} else {
			if (((arity > 1) && (c->val_off == g_call_s)) || ((arity == 2) && (c->val_off == g_colon_s)))
				n += c->num_cells;

			c += c->num_cells;			// a goal, copied: its arguments are data
			continue;
		}

		if (depth == max_depth) {
			const cell **tmp = (depth < max) ? TPL_malloc(sizeof(cell*) * max) : NULL;

			if (!tmp) {
				ok = false;
				break;
			}

			memcpy(tmp, ends, sizeof(cell*) * depth);
			ends = tmp;
			max_depth = max;
		}

		ends[depth++] = upto;
		c++;
	}

	if (ends != ends_local)
		TPL_free(ends);

	*copying = n;
	return ok;
}

void compile_clause(predicate *pr, clause *cl, cell *body)
{
	if (cl->alt)
		return;

	pl_idx num_cells = cl->cidx - (body - cl->cells);
	size_t copying;

	// Deeper than the recursion limit, compile_term()'s calls could run out of C stack: the clause runs from its own cells

	if (!compile_bounds(body, g_max_depth, &copying))
		return;

	size_t max_cells = (size_t)num_cells * 100 + 2 * copying;
	cell *alt = TPL_malloc(sizeof(cell) * max_cells + 1024);

	// The compiled body is an optimisation: query.c falls back to the
	// clause itself when alt is null, so a failure here just leaves the
	// predicate uncompiled.

	if (!alt)
		return;

	cell *dst = alt, *src = body;
	compile_term(pr, cl, &dst, &src);
	assert(src->tag == TAG_END);
	dst += copy_cells(dst, src, 1);
	cell *tmp = TPL_realloc(alt, sizeof(cell)*(dst-alt));

	// Shrinking, so a failure is unlikely - but keep the larger buffer
	// rather than losing it.

	if (tmp)
		alt = tmp;

	mark_first_unifies(cl, alt);

	cl->alt = alt;				// only when complete, and after num_vars, see match_head()
}
