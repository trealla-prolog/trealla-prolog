#include <ctype.h>
#include <errno.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>

#include "module.h"
#include "query.h"

// Strip M: from *p1, setting *mp to M, or to NULL when unqualified. False
// means stop and return *status: a throw that found a catcher returns true.
// A module that doesn't exist has no clauses, so as in SWI and Scryer the
// call just gives if_missing.

static void abolish_predicate(query *q, predicate *pr, bool hard);

static bool module_context(query *q, cell **p1, pl_ctx *p1_ctx, module **mp, bool *status, bool if_missing, bool var_ok)
{
	*mp = NULL;

	if (!is_var(*p1)) {
		if (is_named(*p1, g_colon_s) && (get_arity(*p1) == 2)) {
			cell *cm = deref(q, *p1 + 1, *p1_ctx);

			if (is_var(cm)) {
				*status = throw_error(q, cm, q->latest_ctx, "instantiation_error", "module");
				return false;
			}

			if (!is_atom(cm)) {
				*status = throw_error(q, cm, q->latest_ctx, "type_error", "module");
				return false;
			}

			// What follows M: is checked as the term itself would be: retractall(user:_) succeeded. clause/3 takes a
			// variable, with a reference.

			cell *h = *p1 + 1;
			h += h->num_cells;
			cell *t = deref(q, h, *p1_ctx);
			pl_ctx t_ctx = q->latest_ctx;

			if ((is_var(t) && !var_ok) || (!is_var(t) && !is_callable(t))) {
				*status = throw_error(q, t, t_ctx, is_var(t) ? "instantiation_error" : "type_error", is_var(t) ? "args_not_sufficiently_instantiated" : "callable");
				return false;
			}

			module *m = find_module_of(q->pl, cm);

			if (!m) {
				*status = if_missing;
				return false;
			}

			*p1 = t;
			*p1_ctx = t_ctx;
			*mp = m;
		}
	}

	return true;
}

// A tabled predicate's clauses are its worker's, as library(tabling)
// renames them while loading (tbl_worker_of()). Once it is dynamic, as
// in SWI, the database reaches them there.

static predicate *assert_target(query *q, cell *h);
static cell *get_db_head(cell *head);

static void tbl_rename(cell *c, pl_idx worker)
{
	c->val_off = worker;
	c->match = NULL;
	c->flags &= ~(FLAG_INTERNED_BUILTIN | FLAG_INTERNED_EVALUABLE);
	CLR_OP(c);
}

// An assert's own copy of the clause is renamed in place.

static void tbl_worker_head(query *q, cell *head)
{
	if (!q->pl->tbl_dynamic)
		return;

	predicate *pr = assert_target(q, head);

	if (pr)
		pr = thread_local_shadow(pr);

	if (pr && pr->is_tabled && pr->is_dynamic)
		tbl_rename(get_db_head(head), pr->tbl_worker);
}

// For retract, retractall and clause, Head or (Head :- Body), with M:
// stripped, is rebuilt on the heap with the worker's name, its
// variables the caller's. *mp becomes the module the worker is in,
// which an import's isn't found from. clause/2 sees user's from any.

static bool tbl_worker_term(query *q, module **mp, cell **p1, pl_ctx *p1_ctx, bool inherit)
{
	if (!q->pl->tbl_dynamic || !is_interned(*p1))
		return true;

	cell *t = *p1;
	pl_ctx t_ctx = *p1_ctx;
	bool is_rule = (is_named(t, g_neck_s)) && (get_arity(t) == 2);
	cell *h = is_rule ? deref(q, t+1, t_ctx) : t;
	pl_ctx h_ctx = is_rule ? q->latest_ctx : t_ctx;

	if (!is_interned(h))
		return true;

	predicate *pr = *mp && !inherit ? find_predicate(*mp, h) : search_db_predicate(*mp ? *mp : q->st.m, h);

	if (pr)
		pr = db_predicate(pr);

	if (!pr || !pr->is_tabled || !pr->is_dynamic)
		return true;

	cell *b = is_rule ? deref(q, t+1+t[1].num_cells, t_ctx) : NULL;
	pl_ctx b_ctx = q->latest_ctx;
	pl_idx n = (is_rule ? 1 : 0) + h->num_cells + (b ? b->num_cells : 0);
	cell *tmp = alloc_heap(q, n);
	CHECKED(tmp);
	cell *dst = tmp;

	if (is_rule) {
		*dst = *t;
		dst->num_cells = n;
		dst++;
	}

	dup_cells_by_ref(dst, h, h_ctx, h->num_cells);
	tbl_rename(dst, pr->tbl_worker);

	if (b)
		dup_cells_by_ref(dst + h->num_cells, b, b_ctx, b->num_cells);

	*p1 = tmp;
	*p1_ctx = q->st.cur_ctx;
	*mp = pr->m;
	return true;
}

// A clause reference is that clause's creation generation, printed as an opaque hex handle:
// dbgen is a global atomic counter bumped once per assert, so the stamp is unique and monotonic.
// After it comes the clause's predicate, as ":Arity:ModuleLength:" then the module name and the
// predicate name, so a lookup walks that one chain (docs/clause-ref-lookup.md, option B).

MUST_CHECK static bool make_clause_ref(rule *r, cell *c)
{
	const predicate *pr = r->owner;
	const char *mod = pr->m->name, *name = C_STR(pr->m, &pr->key);
	SB(sb);
	SB_sprintf(sb, "%016"PRIx64":%"PRIu32":%zu:%s%s", r->dbgen_created, (uint32_t)get_arity(&pr->key), strlen(mod), mod, name);
	bool ok = !SB_oom(sb) && make_cstring(c, SB_cstr(sb));
	SB_free(sb);
	return ok;
}

// Anything that is not one of these handles matches no clause. When the named predicate does not
// hold it (a module copy, say, or a handle with no suffix), every dynamic clause is searched as before.

static rule *hold_clause_ref(query *q, module *m, const char *s, reader *in)
{
	if (!s || !*s)
		return NULL;

	uint64_t ref = 0;

	for (; *s && (*s != ':'); s++) {
		if (!isxdigit((unsigned char)*s))
			return NULL;

		int d = isdigit((unsigned char)*s) ? *s - '0' : (tolower((unsigned char)*s) - 'a') + 10;
		ref = (ref * 16) + (uint64_t)d;
	}

	unsigned arity;
	size_t mod_len;
	int n = 0;

	if (*s && (sscanf(s, ":%u:%zu:%n", &arity, &mod_len, &n) == 2) && n && (strlen(s+n) >= mod_len)) {
		char *mod = TPL_malloc(mod_len+1);

		if (mod) {
			memcpy(mod, s+n, mod_len);
			mod[mod_len] = '\0';
			module *pm = find_module(m->pl, mod);
			TPL_free(mod);
			predicate *pr = pm ? find_functor(pm, s+n+mod_len, arity) : NULL;

			rule *r = pr && pr->is_dynamic ? hold_clause(q, pr, ref, in) : NULL;

			if (r)
				return r;
		}
	} else if (*s)
		return NULL;

	if (!ref)
		return NULL;

	for (module *tmp_m = list_front(&q->pl->modules); tmp_m; tmp_m = list_next(tmp_m)) {
		for (predicate *pr = list_front(&tmp_m->predicates); pr; pr = list_next(pr)) {
			rule *r = pr->is_dynamic ? hold_clause(q, pr, ref, in) : NULL;

			if (r)
				return r;
		}
	}

	return NULL;
}

static bool bif_clause_3(query *q)
{
	GET_FIRST_ARG(p1,callable_or_var);
	GET_NEXT_ARG(p2,callable_or_var);
	GET_NEXT_ARG(p3,atom_or_var);

	module *m;
	bool status;

	if (!module_context(q, &p1, &p1_ctx, &m, &status, false, true))
		return status;

	CHECKED(tbl_worker_term(q, &m, &p1, &p1_ctx, true));

	if (is_var(p1) && is_var(p2) && is_var(p3))
		return throw_error(q, p3, p3_ctx, "instantiation_error", "args_not_sufficiently_instantiated");

	const frame *f = GET_CURR_FRAME();

	for (;;) {
		cell *body;

		if (!is_var(p3)) {
			CHECKED(end_text(q, &p3));
			reader in;
			rule *r = hold_clause_ref(q, m ? m : q->st.m, C_STR(q, p3), &in);

			if (!r)
				break;

			CHECKED(push_choice(q), leave_reader(q, &in));
			q->st.dbe = r;

			// A renamed copy, as match_clause() makes, so the clause's variables are not the caller's slots.

			cell *tmp = import_term_to_heap(q, r->cl.cells, q->st.cur_ctx);
			leave_reader(q, &in);
			CHECKED(tmp);
			unmark_body(tmp);
			body = get_body(tmp);

			if (!unify(q, p1, p1_ctx, get_head(tmp), q->st.cur_ctx)) {
				drop_choice(q);
				break;
			}

			if (q->did_throw) return true;
		} else {
			if (match_clause(q, m, p1, p1_ctx, &body, DO_CLAUSE, false) != true)
				break;

			if (q->did_throw) return true;	// q->st.dbe and body are unset when unifying the head threw

			// The reference and the body are looked up afresh: matching the head can bind them, as in clause(f(R), true, R).
			cell tmp;
			CHECKED(make_clause_ref(q->st.dbe, &tmp));
			cell *r = deref(q, p3, p3_ctx);
			pl_ctx r_ctx = q->latest_ctx;
			const bool ref_ok = unify(q, r, r_ctx, &tmp, q->st.cur_ctx);
			unshare_cell(&tmp);

			if (q->did_throw) return true;

			if (!ref_ok) {
				q->retry = QUERY_RETRY;
				q->total_backtracks++;
				retry_choice(q);
				continue;
			}
		}

		bool ok;
		cell *b = deref(q, p2, p2_ctx);
		pl_ctx b_ctx = q->latest_ctx;

		if (body)
			ok = unify(q, b, b_ctx, body, q->st.cur_ctx);
		else {
			cell tmp;
			make_instr(&tmp, g_true_s, bif_iso_true_0, 0, 0);
			ok = unify(q, b, b_ctx, &tmp, q->st.cur_ctx);
		}

		if (q->did_throw) return true;

		if (ok) {
			if (!is_var(p3))
				drop_choice(q);		// by reference enters no predicate, so has none to leave
			else if (!has_next_key(q))
				leave_predicate_and_drop(q, q->st.pr, true);

			return true;
		}

		if (!is_var(p3)) {
			drop_choice(q);
			break;
		}

		q->retry = QUERY_RETRY;
		q->total_backtracks++;
		retry_choice(q);
	}

	return false;
}

static bool do_clause_2(query *q, enum clause_type type)
{
	GET_FIRST_ARG(p1,callable);
	GET_NEXT_ARG(p2,callable_or_var);

	module *m;
	bool status;

	if (!module_context(q, &p1, &p1_ctx, &m, &status, false, false))
		return status;

	CHECKED(tbl_worker_term(q, &m, &p1, &p1_ctx, true));
	cell *body;

	while (match_clause(q, m, p1, p1_ctx, &body, type, false)) {
		if (q->did_throw) return true;
		bool ok;

		// Looked up afresh: matching the head can bind it, as in clause(f(B), B).
		cell *b = deref(q, p2, p2_ctx);
		pl_ctx b_ctx = q->latest_ctx;

		if (body) {
			ok = unify(q, b, b_ctx, body, q->st.cur_ctx);
		} else {
			cell tmp;
			make_instr(&tmp, g_true_s, bif_iso_true_0, 0, 0);
			ok = unify(q, b, b_ctx, &tmp, q->st.cur_ctx);
		}

		if (q->did_throw) return true;

		if (ok) {
			bool last_match = !has_next_key(q);

			if (last_match) {
				leave_predicate_and_drop(q, q->st.pr, true);
			}

			return true;
		}

		q->retry = QUERY_RETRY;
		q->total_backtracks++;
		retry_choice(q);
	}

	return false;
}

static bool bif_iso_clause_2(query *q)
{
	return do_clause_2(q, DO_CLAUSE);
}

// '$clause'(:Head, ?Body): clause/2 that reads static predicates too, for
// code analysis such as library(sandbox) does.

static bool bif_sys_clause_2(query *q)
{
	return do_clause_2(q, DO_CLAUSE_STATIC);
}

// Fails for a reference to a clause already gone, erased, retracted or abolished, as in SWI. It is '$retract_erase'/1
// too, retract/1's erase once the hooks its match woke have accepted it, which fails for retract/1 to try the next.

static bool bif_erase_1(query *q)
{
	GET_FIRST_TEXT(p1,atom);
	reader in;
	rule *r = hold_clause_ref(q, q->st.m, C_STR(q, p1), &in);

	if (!r)
		return false;

	const bool ok = (r->owner->is_incremental && tbl_update_refused(q, r->owner)) || retract_from_db(r);
	leave_reader(q, &in);
	return ok;
}

bool do_retract(query *q, module *m, cell *p1, pl_ctx p1_ctx, enum clause_type is_retract)
{
	if (!q->retry) {
		cell *head = deref(q, get_head(p1), p1_ctx);

		if (is_var(head))
			return throw_error(q, head, q->latest_ctx, "instantiation_error", "not_sufficiently_instantiated");

		if (!is_callable(head))
			return throw_error(q, head, q->latest_ctx, "type_error", "callable");
	}

	const bool first = !q->retry;
	rule *r;

	for (;;) {
		bool match;

		cell *body = is_a_rule(p1) ? get_logical_body(p1) : NULL;		// NULL if it is written as true

		if (body && !is_named(deref(q, body, p1_ctx), g_true_s)) {
			match = match_rule(q, m, p1, p1_ctx, is_retract, first);
		} else {
			cell *head = deref(q, get_head(p1), p1_ctx);
			match = match_clause(q, m, head, q->latest_ctx, NULL, is_retract, first);
		}

		if (!match || q->did_throw)
			return match;

		r = q->st.dbe;

		if (r->owner->is_incremental && tbl_update_refused(q, r->owner))
			return true;

		// A clause another thread takes first is passed by. On a retry one found gone may have been taken since by the
		// goals that follow, and still succeeds: it was there when retract/1 was called.

		const bool gone = !first && r->dbgen_retracted;

		if (q->run_hook || retract_from_db(r) || gone)
			break;

		q->retry = QUERY_RETRY;
		q->total_backtracks++;
		retry_choice(q);
	}

	// A hook the match woke may refuse it, so the clause goes only once the hook has run: retract/1 queues its erase
	// after the hook, and retractall/1, seeing q->run_hook still set, hands the rest of its work to retract/1.

	if (q->run_hook && (is_retract == DO_RETRACTALL))
		return true;

	if (q->run_hook) {
		cell goal[2];
		make_instr(goal, new_atom(q->pl, "$retract_erase"), bif_erase_1, 1, 1);
		CHECKED(make_clause_ref(r, goal+1));
		const bool ok = do_post_unify_hook_then(q, true, goal);
		unshare_cell(goal+1);
		CHECKED(ok);
	}

	bool last_match = (is_retract == DO_RETRACT) && !has_next_key(q);

	if (last_match)
		leave_predicate_and_drop(q, q->st.pr, true);

	return true;
}

// For retract((M:H :- B)): rebuild it as (H :- B), setting *mp to M.

static bool rule_head_context(query *q, cell **p1, pl_ctx *p1_ctx, module **mp, bool *status)
{
	if (*mp || !is_named(*p1, g_neck_s) || (get_arity(*p1) != 2))
		return true;

	cell *h = deref(q, *p1 + 1, *p1_ctx);
	pl_ctx h_ctx = q->latest_ctx;

	if (!is_named(h, g_colon_s) || (get_arity(h) != 2))
		return true;

	cell *cm = deref(q, h + 1, h_ctx);

	if (is_var(cm)) {
		*status = throw_error(q, cm, q->latest_ctx, "instantiation_error", "module");
		return false;
	}

	if (!is_atom(cm)) {
		*status = throw_error(q, cm, q->latest_ctx, "type_error", "module");
		return false;
	}

	if (!(*mp = find_module_of(q->pl, cm))) {
		*status = false;
		return false;
	}

	cell *hh = h + 1;
	hh += hh->num_cells;
	hh = deref(q, hh, h_ctx);
	pl_ctx hh_ctx = q->latest_ctx;
	cell *b = *p1 + 1;
	b += b->num_cells;
	pl_idx n = 1 + hh->num_cells + b->num_cells;
	cell *tmp = alloc_heap(q, n);

	if (!tmp) {
		*status = throw_error(q, *p1, *p1_ctx, "resource_error", "memory");
		return false;
	}

	make_instr(tmp, g_neck_s, NULL, 2, n-1);
	SET_OP(tmp, OP_XFX);
	dup_cells_by_ref(tmp+1, hh, hh_ctx, hh->num_cells);
	dup_cells_by_ref(tmp+1+hh->num_cells, b, *p1_ctx, b->num_cells);
	*p1 = tmp;
	*p1_ctx = q->st.cur_ctx;
	return true;
}

static void abolish_predicates(query *q, module *m)
{
	for (predicate *pr = list_front(&m->predicates); pr; pr = list_next(pr)) {
		if (pr->head || pr->cnt)
			abolish_predicate(q, pr, true);
		else {
			pr->is_abolished = true;
			q->pl->pred_gen++;
		}
	}
}

// Its name is free again. Call with prolog_lock() held. It still leads to the next, for a thread that is looking at it

static void unlink_module(prolog *pl, module *m)
{
	list_remove(&pl->modules, m);
	m->is_destroyed = true;
	pl_publish_barrier();				// see named_module_id()
	module_next_id(m);					// code still to return to it finds it gone, whatever is made of it next
}

// module_create() can make another of it: it isn't freed, as others can still point to it

static void bury_module(prolog *pl, module *m)
{
	prolog_lock(pl);
	m->dead_next = pl->dead_modules;
	pl->dead_modules = m;
	prolog_unlock(pl);
}

// Where code goes on that was running in a module when it was destroyed: one with no name to find it by and nothing in
// it, which nothing can be put in (see lock_running_module()). Its database builtins see no other's predicates.

static bool need_gone_module(prolog *pl)
{
	if (pl->gone_m)
		return true;

	acquire_lock(&pl->create_guard);
	module *m = pl->gone_m ? NULL : module_create(pl, "$destroyed");

	if (m) {
		prolog_lock(pl);
		list_remove(&pl->modules, m);
		m->is_destroyed = m->is_sandbox = true;
		pl->mods_gen++;
		pl_publish_barrier();
		pl->gone_m = m;
		prolog_unlock(pl);
	}

	release_lock(&pl->create_guard);
	return pl->gone_m != NULL;
}

// '$destroy_module'(+Name): emptied rather than freed. Code can hold a
// cached pointer to one of its predicates, so their headers stay till
// exit, abolished (see module_empty()). Its clauses, operators,
// blackboard and imports go, and so does its name, for a new module to
// take, and the module itself goes on pl->dead_modules, for
// module_create() to take again.

static bool bif_sys_destroy_module_1(query *q)
{
	GET_FIRST_TEXT(p1,atom);
	module *m = find_module_of(q->pl, p1);

	if (!m)
		return true;

	if ((m == q->pl->user_m) || (m == q->pl->system_m) || m->prebuilt || m->from_file)
		return throw_error(q, p1, p1_ctx, "permission_error", "destroy,module");

	CHECKED(need_gone_module(q->pl));
	prolog_lock_mod(q->pl, m);

	if (m->is_destroyed || strcmp(m->name, C_STR(q, p1))) {		// by another thread, as we waited
		prolog_unlock_mod(q->pl, m);
		return true;
	}

	abolish_predicates(q, m);

	// Its lock is kept till it is off the list, or another thread could assert into it as it is taken apart, and the
	// list's from before its blackboard goes, or one could be put in it that the next to take its place would have

	prolog_lock(q->pl);
	module_empty(m);

	for (module *tmp = list_front(&q->pl->modules); tmp; tmp = list_next(tmp)) {
		unsigned j = 0;

		for (unsigned i = 0; i < tmp->idx_used; i++) {
			if (tmp->used[i] != m)
				tmp->used[j++] = tmp->used[i];
		}

		tmp->idx_used = j;
	}

	unlink_module(q->pl, m);
	q->pl->mods_gen++;
	prolog_unlock(q->pl);

	bury_module(q->pl, m);
	prolog_unlock_mod(q->pl, m);
	tabling_reloaded(q->pl);			// the next to take its place has its slot, and so its tables
	running_module(q);
	return true;
}

// module_create() declares these in every module

static bool is_module_hook(const char *name, unsigned arity)
{
	return (arity == 2) && (!strcmp(name, "term_expansion") || !strcmp(name, "goal_expansion") || !strcmp(name, "$directive"));
}

// '$create_module'(+Name): an empty module, for in_temporary_module/3,
// which destroys it after. One that exists already is only taken if it
// is still empty, as a call to M:G makes one: no predicates, not even
// declared ones, no imports, no operators or flags, and nothing from
// bb_put/2.

static bool bif_sys_create_module_1(query *q)
{
	GET_FIRST_TEXT(p1,atom);
	module *m = lock_module(q->st.m, p1);
	CHECKED(m);

	// Taken but once, as two threads that took it would each destroy it

	bool in_use = m->is_taken || (m == q->pl->user_m) || (m == q->pl->system_m)
		|| m->prebuilt || strcmp(m->name, C_STR(q, p1)) || m->from_file || m->idx_used
		|| m->user_ops || sl_count(m->keyval) || memcmp(&m->flags, &m->made_flags, sizeof(prolog_flags));

	for (predicate *pr = list_front(&m->predicates); pr && !in_use; pr = list_next(pr)) {
		const char *name = C_STR(q, &pr->key);
		in_use = !pr->is_abolished && strcmp(name, "$predicate_property") && (pr->cnt || !is_module_hook(name, get_arity(&pr->key)));
	}

	if (!in_use)
		m->is_taken = true;

	prolog_unlock_mod(q->pl, m);
	return !in_use ? true : throw_error(q, p1, p1_ctx, "permission_error", "create,module");
}

#if TPL_FEATURE_NODES
// '$sandbox_module'(+Name, +Tag): a module of sandbox Tag's, its goals' or a text its peer sent, for
// library(actors/webnodes), made if it doesn't exist. Its database builtins see its own predicates only, never user's,
// so retract/1 and clause/2 there can't reach the node's facts. A module of a file or library, or another sandbox's,
// can't be one.

static bool bif_sys_sandbox_module_2(query *q)
{
	GET_FIRST_ARG(p1,atom);
	GET_NEXT_ARG(p2,integer);

	if (!is_smallint(p2) || (get_smallint(p2) < 1) || (get_smallint(p2) > UINT_MAX))
		return throw_error(q, p2, p2_ctx, "domain_error", "sandbox");

	unsigned tag = (unsigned)get_smallint(p2);
	module *m = find_module_of(q->pl, p1);

	if (!m)
		CHECKED(m = module_need_of(q->pl, p1));

	if ((m == q->pl->user_m) || (m == q->pl->system_m) || m->prebuilt || m->from_file
		|| (m->is_sandbox && (m->sandbox_tag != tag)))
		return throw_error(q, p1, p1_ctx, "permission_error", "modify,module");

	m->sandbox_tag = tag;
	m->is_sandbox = true;
	return true;
}

// '$stateless_library'(+Name): Name was declared by a library's text, embedded or found as library(...), and has no
// dynamic predicate but the expansion hooks, '$directive'/2 and '$predicate_property'/3 each module is made with, as a
// library would keep a process's state in one. For library(actors/webnodes), whose sandboxes may reach such a module
// but not the node's own.

static bool bif_sys_stateless_library_1(query *q)
{
	GET_FIRST_ARG(p1,atom);
	const module *m = find_module_of(q->pl, p1);
	return m && module_keeps_no_state(m);
}
#endif

// thread_local(+Spec), the directive and the predicate: Name/Arity, a list
// or conjunction of them, or M:Spec. Each becomes dynamic, with the clauses
// each thread asserts kept to itself (see thread_local_shadow()).

// mc is the atom naming m, if it had one: another thread can destroy it before we have its lock

static bool do_thread_local(query *q, cell *c, pl_ctx c_ctx, module *m, const cell *mc)
{
	// A list or conjunction's tail is looped rather than recursed, so a long one can't exhaust the C stack

	for (;;) {
		c = deref(q, c, c_ctx);
		c_ctx = q->latest_ctx;

		if (is_var(c))
			return throw_error(q, c, c_ctx, "instantiation_error", "predicate_indicator");

		if (!is_iso_list(c) && !(is_interned(c) && (get_arity(c) == 2) && (c->val_off == g_conjunction_s)))
			break;

		cell *h = c + 1, *t = h + h->num_cells;

		bool ok = do_thread_local(q, h, c_ctx, m, mc);

		if (!ok || q->did_throw)		// a caught error comes back true
			return ok;

		c = t;
	}

	if (is_nil(c))
		return true;

	if (is_interned(c) && (get_arity(c) == 2) && (c->val_off == g_colon_s)) {
		cell *cm = deref(q, c + 1, c_ctx);

		if (!is_atom(cm))
			return throw_error(q, cm, q->latest_ctx, "type_error", "module");

		module *m2 = module_need_of(q->pl, cm);

		if (!m2)
			return throw_error(q, cm, q->latest_ctx, "resource_error", "memory");

		cell *spec = c + 1;
		spec += spec->num_cells;
		return do_thread_local(q, spec, c_ctx, m2, cm);
	}

	if (!is_interned(c) || (get_arity(c) != 2) || CMP_STRING_TO_CSTR(q, c, "/"))
		return throw_error(q, c, c_ctx, "type_error", "predicate_indicator");

	cell *name = deref(q, c + 1, c_ctx);
	pl_ctx name_ctx = q->latest_ctx;
	cell *arity = c + 1;
	arity += arity->num_cells;
	arity = deref(q, arity, c_ctx);
	pl_ctx arity_ctx = q->latest_ctx;

	if (is_var(name) || is_var(arity))
		return throw_error(q, c, c_ctx, "instantiation_error", "predicate_indicator");

	if (!is_atom(name))
		return throw_error(q, name, name_ctx, "type_error", "atom");

	if (!is_integer(arity))
		return throw_error(q, arity, arity_ctx, "type_error", "integer");

	if (is_negative(arity))
		return throw_error(q, arity, arity_ctx, "domain_error", "not_less_than_zero");

	// As dynamic/1 says: a key can't hold the arity, and the lookup ran out as a resource_error(memory)

	if (int_above(arity, MAX_PROCEDURE_ARITY))
		return throw_error(q, c, c_ctx, "representation_error", "max_procedure_arity");

	CHECKED(end_text(q, &name));
	const char *src = C_STR(q, name);
	unsigned n = (unsigned)get_smallint(arity);
	cell key = (cell){0};
	key.tag = TAG_INTERNED;
	key.val_off = new_atom(q->pl, src);
	CHECKED(key.val_off != ERR_IDX);
	set_arity(&key, n);

	if (!(m = mc ? lock_module(m, mc) : lock_running_module(q)))
		return throw_no_module(q);

	predicate *pr = find_predicate(m, &key);

	if (pr && !pr->is_dynamic && pr->head) {
		prolog_unlock_mod(q->pl, m);
		cell pi[3];										// Name/Arity, as abolish/1 reports it
		make_instr(pi, g_slash_s, NULL, 2, 2);
		make_atom(pi+1, key.val_off);
		make_int(pi+2, n);
		return throw_error(q, pi, q->st.cur_ctx, "permission_error", "modify,static_procedure");
	}

	const unsigned failures = alloc_failures();
	set_dynamic_in_db(m, src, n);
	pr = find_predicate(m, &key);

	if (pr && !pr->is_thread_local)
		pr->is_thread_local = push_property(m, src, n, "thread_local");

	prolog_unlock_mod(q->pl, m);
	return pr && (alloc_failures() == failures) ? true : throw_error(q, c, c_ctx, "resource_error", "memory");
}

static bool bif_thread_local_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	return do_thread_local(q, p1, p1_ctx, q->st.m, NULL);
}

static bool bif_iso_retract_1(query *q)
{
	GET_FIRST_ARG(p1,callable);

	module *m;
	bool status;

	if (!module_context(q, &p1, &p1_ctx, &m, &status, false, false)
		|| !rule_head_context(q, &p1, &p1_ctx, &m, &status))
		return status;

	CHECKED(tbl_worker_term(q, &m, &p1, &p1_ctx, false));
	return do_retract(q, m, p1, p1_ctx, DO_RETRACT);
}

static bool bif_iso_retractall_1(query *q)
{
	GET_FIRST_ARG(p1,callable);

	module *m;
	bool status;

	if (!module_context(q, &p1, &p1_ctx, &m, &status, true, false))
		return status;

	cell *orig = p1;									// the head as written, for '$retractall_hooked'/2
	pl_ctx orig_ctx = p1_ctx;
	module *lm = m ? m : q->st.m;
	cell *head = deref(q, get_head(p1), p1_ctx);
	predicate *found_pr = m ? find_predicate(m, head) : search_db_predicate(lm, head);	// see find_db_predicate()
	predicate *pr = found_pr ? db_predicate(found_pr) : NULL;

	// What user imports is another module's, not lm's to clear: lm may be about to assert its first clause of that name

	if (pr && (pr->m != found_pr->m) && (found_pr->m != lm))
		return true;

	CHECKED(tbl_worker_term(q, &m, &p1, &p1_ctx, false));

	if (p1 != orig) {
		head = deref(q, get_head(p1), p1_ctx);
		pr = tbl_worker_of(pr);
		CHECKED(pr);
		pr = db_predicate(pr);
	}

	if (sandbox_db_barred(q, pr))
		return throw_error(q, head, q->latest_ctx, "permission_error", "modify,static_procedure");

	if (!pr) {
		bool found = false, evaluable = false;

		if (get_builtin_term(lm, head, &found, &evaluable), found && !evaluable)
			return throw_error(q, head, q->latest_ctx, "permission_error", "modify,static_procedure");

		return true;
	}

	if (!pr->cnt)
		return true;

	bool hooked = false;

	while (do_retract(q, m, p1, p1_ctx, DO_RETRACTALL)) {
		if (q->did_throw)
			return true;

		hooked = q->run_hook;
		q->retry = QUERY_RETRY;
		q->total_backtracks++;
		retry_choice(q);

		if (hooked) {
			abandon_choice(q, GET_CHOICE(q->st.cp), q->st.cp);		// '$retractall_hooked'/2 starts afresh
			break;
		}
	}

	if (q->did_throw)
		return false;

	prolog_lock_mod(q->pl, pr->m);
	pr->is_processed = false;
	prolog_unlock_mod(q->pl, pr->m);

	if (!hooked)
		return true;

	// A match woke a hook, which may refuse it: '$retractall_hooked'/2 runs retract/1 over this clause and the rest,
	// as SWI does, so each hook decides for its own clause.

	cell *tmp = alloc_heap(q, 3 + orig->num_cells);
	CHECKED(tmp);
	make_instr(tmp, new_atom(q->pl, "$retractall_hooked"), NULL, 2, 1 + orig->num_cells);
	make_atom(tmp+1, new_atom(q->pl, lm->name));
	dup_cells_by_ref(tmp+2, orig, orig_ctx, orig->num_cells);
	make_call(q, tmp+2+orig->num_cells);
	q->noskip = true;
	q->st.instr = tmp;
	return true;
}

// Every clause retracted, as retract/1 would, for the last reader to reclaim; hard also marks pr abolished for stale cached pointers.

static void abolish_predicate(query *q, predicate *pr, bool hard)
{
	prolog_lock_mod(q->pl, pr->m);
	predicate *worker = tbl_worker_of(pr);			// where a tabled one's clauses are

	if (pr->is_dynamic) {
		for (rule *r = pr->head; r; r = r->next)
			retract_from_db(r);
	} else
		detach_clauses(pr);			// static, as destroy_module/1 finds, with no readers counted

	pr->is_processed = pr->is_tabled = pr->tbl_specs = false;

	if (hard) {
		pr->is_abolished = true;
		q->pl->pred_gen++;
	}

	if (pr->is_dynamic && !pr->refcnt)
		reclaim_predicate(q, pr);

	prolog_unlock_mod(q->pl, pr->m);

	if (worker) {
		abolish_predicate(q, worker, hard);
		tabling_reloaded(q->pl);
	}
}

bool do_abolish(query *q, cell *c_orig, cell *c_pi, bool hard)
{
	predicate *pr = search_db_predicate(q->st.m, c_pi);
	if (!pr) return true;

	if (!pr->is_dynamic)
		return throw_error(q, c_orig, q->st.cur_ctx, "permission_error", "modify,static_procedure");

	abolish_predicate(q, pr, hard);
	return true;
}

// Abolish Name/Arity, Name//Arity being Name/Arity+2. With force, as SICStus's
// force(true), a static user predicate goes too; a builtin never does.

static bool abolish_pi(query *q, module *m, cell *pi, pl_ctx pi_ctx, cell *p_name, pl_ctx p_name_ctx, cell *p_arity, pl_ctx p_arity_ctx, bool dcg, bool force)
{
	cell *pn;
	unsigned arity;
	bool ok = check_name_arity(q, p_name, p_name_ctx, p_arity, p_arity_ctx, dcg, &pn, &arity);

	// No procedure can have too large an arity, so there's nothing to abolish

	if (!ok || q->did_throw || !pn)
		return ok;

	// The key is interned, where a builtin's name built at run time got past this check and abolish succeeded

	cell tmp = pi_key(q, pn, arity);
	CHECKED(tmp.val_off != ERR_IDX);
	bool found = false, evaluable = false;

	if (get_builtin_by_atom(q->pl, tmp.val_off, arity, &found, &evaluable), found && !evaluable)
		return throw_error(q, pi, pi_ctx, "permission_error", "modify,static_procedure");

	if (!m)
		return true;		// in a module there isn't

	predicate *pr = search_db_predicate(m, &tmp);

	if (pr && (force ? pr->is_builtin : !pr->is_dynamic))
		return throw_error(q, pi, pi_ctx, "permission_error", "modify,static_procedure");

	if (pr)
		abolish_predicate(q, pr, true);

	return true;
}

// Name/Arity or Name//Arity, after any M:

static bool abolish_indicator(query *q, cell *p1, pl_ctx p1_ctx, bool force)
{
	module *m = running_module(q);

	if (is_cyclic_qualified(q, p1, p1_ctx))
		return throw_error(q, p1, p1_ctx, "type_error", "acyclic_term");

	// M: was skipped, so abolish(m:foo/1) abolished the calling module's foo/1, and abolish(_:foo/1) succeeded

	while (is_interned(p1) && (p1->val_off == g_colon_s) && (get_arity(p1) == 2)) {
		cell *cm = deref(q, p1 + 1, p1_ctx);
		pl_ctx cm_ctx = q->latest_ctx;

		if (is_var(cm))
			return throw_error(q, cm, cm_ctx, "instantiation_error", "args_not_sufficiently_instantiated");

		if (!is_atom(cm))
			return throw_error(q, cm, cm_ctx, "type_error", "module");

		m = find_module_of(q->pl, cm);
		p1 = deref(q, p1 + 1 + p1[1].num_cells, p1_ctx);
		p1_ctx = q->latest_ctx;
	}

	if (is_var(p1))
		return throw_error(q, p1, p1_ctx, "instantiation_error", "args_not_sufficiently_instantiated");

	if (get_arity(p1) != 2)
		return throw_error(q, p1, p1_ctx, "type_error", "predicate_indicator");

	if (CMP_STRING_TO_CSTR(q, p1, "/") && CMP_STRING_TO_CSTR(q, p1, "//"))
		return throw_error(q, p1, p1_ctx, "type_error", "predicate_indicator");

	cell *p_name = deref(q, FIRST_ARG(p1), p1_ctx);
	pl_ctx p_name_ctx = q->latest_ctx;
	cell *p_arity = deref(q, NEXT_ARG(FIRST_ARG(p1)), p1_ctx);
	pl_ctx p_arity_ctx = q->latest_ctx;
	return abolish_pi(q, m, p1, p1_ctx, p_name, p_name_ctx, p_arity, p_arity_ctx, !CMP_STRING_TO_CSTR(q, p1, "//"), force);
}

static bool bif_iso_abolish_1(query *q)
{
	GET_FIRST_ARG(p1,callable);
	return abolish_indicator(q, p1, p1_ctx, false);
}

// The module of a qualified head when it isn't an atom, else NULL.

static cell *bad_db_module(query *q, cell *head, pl_ctx head_ctx)
{
	if (!is_interned(head) || (head->val_off != g_colon_s) || (get_arity(head) != 2))
		return NULL;

	cell *cm = deref(q, FIRST_ARG(head), head_ctx);
	return is_atom(cm) ? NULL : cm;
}

static cell *get_db_head(cell *head)
{
	if (is_interned(head) && (head->val_off == g_colon_s) && (get_arity(head) == 2)) {
		cell *module_name = FIRST_ARG(head);
		return NEXT_ARG(module_name);
	}

	return head;
}

static cell *peel_db_modules(cell *c, bool *peeled)
{
	while (is_interned(c) && (c->val_off == g_colon_s) && (get_arity(c) == 2) && is_atom(FIRST_ARG(c))) {
		c = NEXT_ARG(FIRST_ARG(c));
		*peeled = true;
	}

	return c;
}

// In a module-qualified clause copied flat, the head or body part, under its M: prefixes, that is unbound or not callable, else NULL. The callers check unqualified clauses themselves.

static cell *bad_qualified_clause(cell *c)
{
	bool peeled = false;
	c = peel_db_modules(c, &peeled);
	cell *body = NULL;

	if (is_interned(c) && (c->val_off == g_neck_s) && (get_arity(c) == 2)) {
		body = NEXT_ARG(FIRST_ARG(c));
		c = peel_db_modules(FIRST_ARG(c), &peeled);
	}

	if (!peeled)
		return NULL;

	if (is_var(c) || !is_callable(c))
		return c;

	return body ? check_body_callable(body) : NULL;
}

// The predicate a clause with head h would be added to, if it exists yet.

static predicate *assert_target(query *q, cell *h)
{
	module *m = running_module(q);

	if (is_interned(h) && (h->val_off == g_colon_s) && (get_arity(h) == 2)) {
		cell *cm = FIRST_ARG(h);

		if (!is_atom(cm) || !(m = find_module_of(q->pl, cm)))
			return NULL;

		h = NEXT_ARG(cm);
	}

	return find_predicate(m, h);
}

// Goal expansion failed while compiling the clause: raise rather than store it half-expanded (#1175).

static bool throw_expansion_error(query *q, parser *p, cell *tmp)
{
	const char *desc = p->error_desc;
	parser_destroy(p);

	if (!desc || !strcmp(desc, "memory"))
		return throw_error(q, tmp, q->st.cur_ctx, "resource_error", "memory");

	if (!strcmp(desc, "instantiation_error"))
		return throw_error(q, tmp, q->st.cur_ctx, "instantiation_error", "args_not_sufficiently_instantiated");

	if (!strcmp(desc, "goal_expansion_limit"))
		return throw_error(q, tmp, q->st.cur_ctx, "resource_error", desc);

	if (!strcmp(desc, "body_too_deep"))
		return throw_error(q, tmp, q->st.cur_ctx, "resource_error", "stack");

	return throw_error(q, tmp, q->st.cur_ctx, "syntax_error", desc);
}

// Compiles the clause copied into tmp and stores it first or last. ref, when given, is set to its reference, unless this threw.

static bool assert_clause(query *q, cell *tmp, bool at_front, cell *ref)
{
	pl_idx num_cells = tmp->num_cells;
	parser *p = parser_create_sized(q->st.m, num_cells);
	CHECKED(p);

	p->cl->cidx = dup_cells(p->cl->cells, tmp, num_cells);

	// The clause outlives the mapping any slice in it points into.
	// Unsliced here, not in the tmp heap: this copy owns the reference the
	// new string carries, and a slice had none for dup_cells() to share.

	if (!unslice_cells(p->cl->cells, num_cells)) {
		parser_destroy(p);
		return throw_error(q, tmp, q->st.cur_ctx, "resource_error", "memory");
	}

	assign_vars(p, 0, true);

	if (p->error) {
		const bool too_many = p->vartab.num_vars >= MAX_VARS;
		parser_destroy(p);
		return throw_error(q, tmp, q->st.cur_ctx, "resource_error", too_many ? "max_vars" : "memory");
	}

	term_to_body(p);

	if (p->error)
		return throw_expansion_error(q, p, tmp);

	cell *h = get_head(p->cl->cells);

	// Only once a table is declared incremental can one refuse this.

	if (q->pl->tbl_incremental) {
		predicate *pr = assert_target(q, h);

		if (pr && pr->is_incremental && tbl_update_refused(q, pr)) {
			parser_destroy(p);
			return true;
		}
	}

	module *lm = lock_clause_module(running_module(q), q->st.mid, p->cl->cells);
	rule *r = lm ? clause_to_db(q->st.m, lm, p->cl->num_vars, p->cl->cells, false, at_front) : NULL;

	const bool made = !r || !ref || make_clause_ref(r, ref);

	if (lm)
		prolog_unlock_mod(q->pl, lm);

	p->cl->cidx = 0;

	if (!r) {
		bool refused = !g_assert_oom;

		// The head as the db left it, its module qualifier stripped in place and any further one kept, copied out before parser_destroy() frees it.

		h = copy_term_to_heap(q, get_head(p->cl->cells), q->st.cur_ctx, false);

		// Nothing took the cells, so let go of what they hold. By their own count: a dropped module qualifier leaves stale cells past it
		unshare_cells(p->cl->cells, p->cl->cells->num_cells);
		parser_destroy(p);
		CHECKED(h);

		if (!refused)
			return throw_error(q, h, q->st.cur_ctx, "resource_error", "memory");

		if (!lm)
			return throw_module_gone(q);

		return throw_error(q, h, q->st.cur_ctx, "permission_error", "modify,static_procedure");
	}

	parser_destroy(p);
	CHECKED(made);							// the clause stays, as when its reference doesn't unify
	return true;
}

static bool bif_iso_asserta_1(query *q)
{
	GET_FIRST_ARG(p1,callable);
	CHECKED(init_tmp_heap(q));
	cell *tmp = copy_term_to_tmp(q, p1, p1_ctx, false);
	CHECKED(tmp);

	// A clause is stored flat, with nowhere to keep a cycle, so a copy that cut one is refused, as SWI does.

	if (q->cycle_dropped)
		return throw_error(q, p1, p1_ctx, "representation_error", "cyclic_term");

	cell *head = get_head(tmp);

	if (is_var(head))
		return throw_error(q, head, q->st.cur_ctx, "instantiation_error", "args_not_sufficiently_instantiated");

	if (!is_callable(head))		// a string too: assertz(("abc" :- true)) defined abc/0
		return throw_error(q, head, q->st.cur_ctx, "type_error", "callable");

	cell *bad_m = bad_db_module(q, head, q->st.cur_ctx);

	if (bad_m)
		return throw_error(q, bad_m, q->st.cur_ctx, is_var(bad_m) ? "instantiation_error" : "type_error", "module");

	cell *bad = bad_qualified_clause(tmp);

	if (bad)
		return throw_error(q, bad, q->st.cur_ctx, is_var(bad) ? "instantiation_error" : "type_error", "callable");

	cell *db_head = get_db_head(head);

	if (is_callable(db_head) && (get_arity(db_head) > MAX_PROCEDURE_ARITY))
		return throw_error(q, db_head, q->st.cur_ctx, "representation_error", "max_procedure_arity");

	tbl_worker_head(q, head);

	bool found = false, evaluable = false;

	if (get_builtin_term(q->st.m, head, &found, &evaluable), found && !evaluable) {
		if (!GET_OP(head)) {
			return throw_error(q, head, q->st.cur_ctx, "permission_error", "modify,static_procedure");
		}
	}

	cell *tmp2, *body = get_body(tmp);

	if (body && ((tmp2 = check_body_callable(body)) != NULL)) {
		return throw_error(q, tmp2, q->st.cur_ctx, "type_error", "callable");
	}

	return assert_clause(q, tmp, true, NULL);
}

static bool do_assertz_1(query *q)
{
	GET_FIRST_ARG(p1,callable);
	CHECKED(init_tmp_heap(q));
	cell *tmp = copy_term_to_tmp(q, p1, p1_ctx, false);
	CHECKED(tmp);

	if (q->cycle_dropped)
		return throw_error(q, p1, p1_ctx, "representation_error", "cyclic_term");

	cell *head = get_head(tmp);

	if (is_var(head))
		return throw_error(q, head, q->st.cur_ctx, "instantiation_error", "args_not_sufficiently_instantiated");

	if (!is_callable(head))		// a string too: assertz(("abc" :- true)) defined abc/0
		return throw_error(q, head, q->st.cur_ctx, "type_error", "callable");

	cell *bad_m = bad_db_module(q, head, q->st.cur_ctx);

	if (bad_m)
		return throw_error(q, bad_m, q->st.cur_ctx, is_var(bad_m) ? "instantiation_error" : "type_error", "module");

	cell *bad = bad_qualified_clause(tmp);

	if (bad)
		return throw_error(q, bad, q->st.cur_ctx, is_var(bad) ? "instantiation_error" : "type_error", "callable");

	cell *db_head = get_db_head(head);

	if (is_callable(db_head) && (get_arity(db_head) > MAX_PROCEDURE_ARITY))
		return throw_error(q, db_head, q->st.cur_ctx, "representation_error", "max_procedure_arity");

	tbl_worker_head(q, head);

	bool found = false, evaluable = false;

	if (get_builtin_term(q->st.m, head, &found, &evaluable), found && !evaluable) {
		if (!GET_OP(head)) {
			return throw_error(q, head, q->st.cur_ctx, "permission_error", "modify,static_procedure");
		}
	}

	cell *tmp2, *body = get_body(tmp);

	if (body && ((tmp2 = check_body_callable(body)) != NULL)) {
		return throw_error(q, tmp2, q->st.cur_ctx, "type_error", "callable");
	}

	return assert_clause(q, tmp, false, NULL);
}

static bool bif_iso_assertz_1(query *q)
{
	return do_assertz_1(q);
}

static bool do_asserta_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	cell *head = deref(q, get_head(p1), p1_ctx);

	if (is_var(head))
		return throw_error(q, head, q->latest_ctx, "instantiation_error", "args_not_sufficiently_instantiated");

	if (!is_callable(head))		// assertz(1, R) went into dummy/0
		return throw_error(q, head, q->latest_ctx, "type_error", "callable");

	cell *bad_m = bad_db_module(q, head, q->latest_ctx);

	if (bad_m)
		return throw_error(q, bad_m, q->latest_ctx, is_var(bad_m) ? "instantiation_error" : "type_error", "module");

	cell *db_head = get_db_head(head);

	if (is_callable(db_head) && (get_arity(db_head) > MAX_PROCEDURE_ARITY))
		return throw_error(q, db_head, q->latest_ctx, "representation_error", "max_procedure_arity");

	bool found = false, evaluable = false;

	if (get_builtin_term(q->st.m, head, &found, &evaluable), found && !evaluable) {
		if (!GET_OP(head)) {
			return throw_error(q, head, q->latest_ctx, "permission_error", "modify,static_procedure");
		}
	}

	cell *body = get_body(p1);

	if (body)
		body = deref(q, body, p1_ctx);

	if (body && !is_callable(body)) {
		return throw_error(q, body, q->latest_ctx, "type_error", "callable");
	}

	cell *tmp2;

	if (body && ((tmp2 = check_body_callable(body)) != NULL)) {
		return throw_error(q, tmp2, q->latest_ctx, "type_error", "callable");
	}

	GET_NEXT_ARG(p2,atom_or_var);
	CHECKED(init_tmp_heap(q));
	cell *tmp = copy_term_to_tmp(q, p1, p1_ctx, false);
	CHECKED(tmp);

	if (q->cycle_dropped)
		return throw_error(q, p1, p1_ctx, "representation_error", "cyclic_term");

	cell *bad = bad_qualified_clause(tmp);

	if (bad)
		return throw_error(q, bad, q->st.cur_ctx, is_var(bad) ? "instantiation_error" : "type_error", "callable");

	tbl_worker_head(q, get_head(tmp));

	cell ref = {0};
	bool ok = assert_clause(q, tmp, true, &ref);

	if (is_empty(&ref))
		return ok;

	ok = unify(q, p2, p2_ctx, &ref, q->st.cur_ctx);
	unshare_cell(&ref);
	return ok;
}

static bool bif_asserta_2(query *q)
{
	GET_FIRST_ARG(p1,nonvar);
	GET_NEXT_ARG(p2,var);
	return do_asserta_2(q);
}

static bool do_assertz_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	cell *head = deref(q, get_head(p1), p1_ctx);

	if (is_var(head))
		return throw_error(q, head, q->latest_ctx, "instantiation_error", "args_not_sufficiently_instantiated");

	if (!is_callable(head))		// assertz(1, R) went into dummy/0
		return throw_error(q, head, q->latest_ctx, "type_error", "callable");

	cell *bad_m = bad_db_module(q, head, q->latest_ctx);

	if (bad_m)
		return throw_error(q, bad_m, q->latest_ctx, is_var(bad_m) ? "instantiation_error" : "type_error", "module");

	cell *db_head = get_db_head(head);

	if (is_callable(db_head) && (get_arity(db_head) > MAX_PROCEDURE_ARITY))
		return throw_error(q, db_head, q->latest_ctx, "representation_error", "max_procedure_arity");

	bool found = false, evaluable = false;

	if (get_builtin_term(q->st.m, head, &found, &evaluable), found && !evaluable) {
		if (!GET_OP(head)) {
			return throw_error(q, head, q->latest_ctx, "permission_error", "modify,static_procedure");
		}
	}

	cell *body = get_body(p1);

	if (body)
		body = deref(q, body, p1_ctx);

	if (body && !is_callable(body)) {
		return throw_error(q, body, q->latest_ctx, "type_error", "callable");
	}

	cell *tmp2;

	if (body && ((tmp2 = check_body_callable(body)) != NULL)) {
		return throw_error(q, tmp2, q->latest_ctx, "type_error", "callable");
	}

	GET_NEXT_ARG(p2,atom_or_var);
	CHECKED(init_tmp_heap(q));
	cell *tmp = copy_term_to_tmp(q, p1, p1_ctx, false);
	CHECKED(tmp);

	if (q->cycle_dropped)
		return throw_error(q, p1, p1_ctx, "representation_error", "cyclic_term");

	cell *bad = bad_qualified_clause(tmp);

	if (bad)
		return throw_error(q, bad, q->st.cur_ctx, is_var(bad) ? "instantiation_error" : "type_error", "callable");

	tbl_worker_head(q, get_head(tmp));

	cell ref = {0};
	bool ok = assert_clause(q, tmp, false, &ref);

	if (is_empty(&ref))
		return ok;

	ok = unify(q, p2, p2_ctx, &ref, q->st.cur_ctx);
	unshare_cell(&ref);
	return ok;
}

static bool bif_assertz_2(query *q)
{
	GET_FIRST_ARG(p1,nonvar);
	GET_NEXT_ARG(p2,var);
	return do_assertz_2(q);
}

void save_db(stream *str, query *q)
{
	q->listing = true;
	q->double_quotes = true;

	for (predicate *pr = list_front(&q->st.m->predicates);
		pr; pr = list_next(pr)) {
		if (pr->is_builtin)
			continue;

		const char *src = C_STR(q, &pr->key);

		if (src[0] == '$')
			continue;

		for (rule *r = pr->head; r; r = r->next) {
			if (r->dbgen_retracted)
				continue;

			clear_write_options(q);
			print_term_to_stream(q, str, r->cl.cells, 0, 0);

			if (q->ends_in_symbol)
				stream_write(q, " ", 1, str);

			stream_write(q, ".\n", 2, str);
		}
	}

	q->double_quotes = false;
	q->listing = false;
}

// Both abolish(Name, Arity), as in DEC-10, SWI and XSB, and SICStus's
// abolish(PI, Options): an atom first argument or integer second says which.

static bool bif_abolish_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	cell *p_name = p1;
	pl_ctx p_name_ctx = p1_ctx;

	if (is_interned(p1) && (p1->val_off == g_colon_s) && (get_arity(p1) == 2)) {
		p_name = deref(q, p1 + 1 + p1[1].num_cells, p1_ctx);
		p_name_ctx = q->latest_ctx;
	}

	if (is_var(p_name))
		return throw_error(q, p_name, p_name_ctx, "instantiation_error", "args_not_sufficiently_instantiated");

	if (is_atom(p_name) || is_integer(p2)) {
		if (is_var(p2))
			return throw_error(q, p2, p2_ctx, "instantiation_error", "args_not_sufficiently_instantiated");

		cell pi[3];
		make_instr(pi, g_slash_s, NULL, 2, 2);
		SET_OP(pi, OP_YFX);
		pi[1] = *p_name;

		if (is_smallint(p2))
			pi[2] = *p2;
		else
			make_int(pi+2, 0);				// unused: a bigint arity returns first

		return abolish_pi(q, q->st.m, pi, q->st.cur_ctx, p_name, p_name_ctx, p2, p2_ctx, false, false);
	}

	if (!is_callable(p1))
		return throw_error(q, p1, p1_ctx, "type_error", "callable");

	if (!is_iso_list_or_nil(p2))
		return throw_error(q, p2, p2_ctx, is_var(p2) ? "instantiation_error" : "type_error", "list");

	bool force = false;
	PROLOG_LIST_HANDLER(p2);

	while (is_list(p2)) {
		cell *h = PROLOG_LIST_HEAD(p2);
		cell *c = deref(q, h, p2_ctx);
		pl_ctx c_ctx = q->latest_ctx;

		if (is_var(c))
			return throw_error(q, c, c_ctx, "instantiation_error", "args_not_sufficiently_instantiated");

		cell *v = is_compound(c) && (get_arity(c) == 1) ? deref(q, FIRST_ARG(c), c_ctx) : NULL;

		if (v && !CMP_STRING_TO_CSTR(q, c, "force") && is_atom(v) && !CMP_STRING_TO_CSTR(q, v, "true"))
			force = true;
		else if (v && !CMP_STRING_TO_CSTR(q, c, "force") && is_atom(v) && !CMP_STRING_TO_CSTR(q, v, "false"))
			force = false;
		else
			return throw_error(q, c, c_ctx, "domain_error", "abolish_option");

		p2 = PROLOG_LIST_TAIL(p2);
		p2 = deref(q, p2, p2_ctx);
		p2_ctx = q->latest_ctx;

		if (is_var(p2))
			return throw_error(q, p2, p2_ctx, "instantiation_error", "args_not_sufficiently_instantiated");
	}

	return abolish_indicator(q, p1, p1_ctx, force);
}

static bool do_dump_term(query *q, cell *p1x, pl_ctx p1x_ctx, cell *p1, pl_ctx p1_ctx, bool deref, int depth)
{
	if (!depth) {
		const frame *f = GET_CURR_FRAME();
		out_printf(q, "f=%u, f->initial_slots=%u, f->actual_slots=%u\n", q->st.cur_ctx, f->initial_slots, f->actual_slots);
	}

	cell *tmp = p1;

	if (depth > 1)
		return true;

	for (unsigned i = 0; i < p1->num_cells; i++, tmp++) {
		if (depth) out_printf(q, "  ");

		out_printf(q, "[%02u] tag=%10s, num_cells=%u, arity=%u",
			i,
			(
				(tmp->tag == TAG_VAR && is_ref(tmp))? "var_ref" :
				tmp->tag == TAG_VAR ? "var" :
				tmp->tag == TAG_INTERNED ? "interned" :
				tmp->tag == TAG_CSTR ? "cstr" :
				tmp->tag == TAG_INT ? "integer" :
				tmp->tag == TAG_FLOAT ? "float" :
				tmp->tag == TAG_RATIONAL ? "rational" :
				tmp->tag == TAG_INDIRECT ? "indirect" :
				tmp->tag == TAG_BLOB ? "blob" :
				"other"
			),
			tmp->num_cells, get_arity(tmp));

		if ((tmp->tag == TAG_INT) && !is_managed(tmp))
			out_printf(q, ", %lld", (long long)tmp->val_int);

		if (get_arity(tmp) && (tmp->tag == TAG_INTERNED))
			out_printf(q, ", ground=%u", is_ground(tmp)?1:0);

		if (tmp->tag == TAG_INTERNED)
			out_printf(q, ", '%s'", C_STR(q, tmp));

		if (is_var(tmp))
			out_printf(q, ", global=%d, void=%d, temp=%d, anon=%d",
				is_global(tmp)?1:0, is_void(tmp)?1:0,
				is_temporary(tmp)?1:0, is_anon(tmp)?1:0);

		if (is_ref(tmp))
			out_printf(q, ", slot=%u, ctx=%u", tmp->var_num, tmp->val_ctx);
		else if (is_var(tmp))
			out_printf(q, ", slot=%u, %s", tmp->var_num, C_STR(q, tmp));

		if (is_var(tmp) && deref) {
			const frame *f = GET_FRAME(is_ref(tmp)?tmp->val_ctx:p1_ctx);
			slot *e = get_slot(q, f, tmp->var_num);

			if (e->c.val_attrs && 0) {
				out_printf(q, "\n");
				do_dump_term(q, p1x, p1x_ctx, e->c.val_attrs, q->st.cur_ctx, deref, depth+1);
				continue;
			}
		}

		out_printf(q, "\n");
	}

	if (!depth) out_printf(q, "no_recov=%d\n", q->no_recov?1:0);
	return true;
}

static bool bif_listing_0(query *q)
{
	if (resuming_write(q))
		return write_or_throw(q, NULL, NULL, 0, true);

	int n = q->pl->current_output;
	stream *str = &q->pl->streams[n];
	const bool whole = stream_base(str)->is_socket;		// as in do_listing()

	if (whole && !begin_capture(q, str))
		return false;

	save_db(str, q);
	return whole ? end_capture_to_stream(q) : true;
}

// List from m, as given by M:PI, else the module the call is running in. Not st.dbe's: that is the last clause
// tried, from any module, and may be freed.

static bool save_name(stream *str, query *q, module *m, pl_idx name, pl_int arity, bool alt, bool dump)
{
	if (!m)
		m = q->st.m;

	q->listing = true;
	bool any = false;

	for (predicate *pr = list_front(&m->predicates);
		pr; pr = list_next(pr)) {
		if ((pr->is_builtin && (arity < 0)) || is_dcg_guard(pr))
			continue;

		if (name != pr->key.val_off)
			continue;

		if ((arity >= 0) && ((uint32_t)arity != get_arity(&pr->key)))
			continue;

		any = true;

		for (rule *r = pr->head; r; r = r->next) {
			if (r->dbgen_retracted)
				continue;

			clear_write_options(q);

			if (alt) {
				print_term_to_stream(q, str, get_head(r->cl.cells), 0, 0);
				out_printf(q, ":-\n");

				if (r->cl.alt) {
					cell *c = r->cl.alt;

					while (!is_end(c)) {
						out_printf(q, "  ");
						print_term_to_stream(q, str, c, 0, 0);
						c += c->num_cells;
						out_printf(q, "\n");
					}
				} else
					out_printf(q, "  true\n");
			} else if (dump) {
				do_dump_term(q, r->cl.cells, 0, r->cl.cells, 0, 0, 0);
			} else {
				print_term_to_stream(q, str, r->cl.cells, 0, 0);
				stream_write(q, ".\n", 2, str);
			}
		}
	}

	q->listing = false;
	return any;
}

// listing/1, '$xlisting'/1 and '$dlisting'/1, which differ only in how save_name() writes what they find.

static bool do_listing(query *q, bool alt, bool dump)
{
	if (resuming_write(q))
		return write_or_throw(q, NULL, NULL, 0, true);

	GET_FIRST_ARG(p1,callable);
	pl_idx name = get_atom_idx(q->pl, p1);
	pl_int arity = -1;

	module *m = NULL;

	if (is_named(p1, g_colon_s) && (get_arity(p1) == 2)) {
		p1 = p1 + 1;
		cell *cm = deref(q, p1, p1_ctx);

		if (!is_atom(cm))
			return throw_error(q, cm, p1_ctx, is_var(cm) ? "instantiation_error" : "type_error", "module");

		m = find_module_of(q->pl, cm);

		if (!m)
			return throw_error(q, cm, p1_ctx, "existence_error", "module");

		p1 += p1->num_cells;
		p1 = deref(q, p1, p1_ctx);
		p1_ctx = q->latest_ctx;
		name = get_atom_idx(q->pl, p1);
	}

	if (get_arity(p1)) {
		if (CMP_STRING_TO_CSTR(q, p1, "/") && CMP_STRING_TO_CSTR(q, p1, "//"))
			return throw_error(q, p1, p1_ctx, "type_error", "predicate_indicator");

		// Both parts are deref'd: an indicator built from variables, as in Y = a, Z = 1, listing(Y/Z), holds var cells here.

		cell *p2 = p1 + 1, *p3 = p2 + p2->num_cells;
		p2 = deref(q, p2, p1_ctx);
		pl_ctx p2_ctx = q->latest_ctx;
		p3 = deref(q, p3, p1_ctx);
		pl_ctx p3_ctx = q->latest_ctx;

		if (!is_atom(p2))
			return throw_error(q, p2, p2_ctx, "type_error", "atom");

		if (!is_integer(p3))
			return throw_error(q, p3, p3_ctx, "type_error", "integer");

		// A bigint is no arity, and was read as a small integer; a negative one ran into -1, the any-arity mark.

		GET_INT(n, p3, 0, INT_MAX - 2, "domain_error", "not_less_than_zero", "representation_error", "max_arity");
		name = get_atom_idx(q->pl, p2);
		arity = (int)n;

		if (!CMP_STRING_TO_CSTR(q, p1, "//"))
			arity += 2;
	}

	if (name == ERR_IDX)
		return false;		// a name never interned names no predicate, as an unknown interned one doesn't

	if (arity >= 0) {
		cell tmp;
		make_atom(&tmp, name);
		set_arity(&tmp, arity);
		bool found, evaluable;

		if (get_builtin_term(q->st.m, &tmp, &found, &evaluable), found && !evaluable)
			return throw_error(q, &tmp, p1_ctx, "permission_error", "access,private_procedure");
	}

	int n = q->pl->current_output;
	stream *str = &q->pl->streams[n];

	// To a socket in one piece: a task that has to wait for room comes back to the rest, not to the start.

	const bool whole = stream_base(str)->is_socket;

	if (whole && !begin_capture(q, str))
		return false;

	bool ok = save_name(str, q, m, name, arity, alt, dump);

	if (alt || dump) {
		stream_write(q, "\n", 1, str);
		ok = true;
	}

	if (whole)
		ok = end_capture_to_stream(q) && ok;

	return ok;
}

static bool bif_listing_1(query *q)
{
	return do_listing(q, false, false);
}

static bool bif_sys_xlisting_1(query *q)
{
	return do_listing(q, true, false);
}

static bool bif_sys_dump_term_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,atom);
	GET_FIRST_RAW_ARG(p1x,any);
	bool deref = is_named(p2, g_true_s);
	p1 = deref ? p1 : p1x;
	return do_dump_term(q, p1x, p1x_ctx, p1, p1_ctx, deref, 0);
}

static bool bif_sys_dlisting_1(query *q)
{
	return do_listing(q, false, true);
}

builtins g_database_bifs[] =
{
	{"abolish", 1, bif_iso_abolish_1, "+predicate_indicator", true, false, BLAH},
	{"thread_local", 1, bif_thread_local_1, "+term", false, false, BLAH},
	{"$destroy_module", 1, bif_sys_destroy_module_1, "+atom", false, false, BLAH},
	{"$create_module", 1, bif_sys_create_module_1, "+atom", false, false, BLAH},
#if TPL_FEATURE_NODES
	{"$sandbox_module", 2, bif_sys_sandbox_module_2, "+atom,+integer", false, false, BLAH},
	{"$stateless_library", 1, bif_sys_stateless_library_1, "+atom", false, false, BLAH},
#endif
	{"asserta", 1, bif_iso_asserta_1, "+term", true, false, BLAH},
	{"assertz", 1, bif_iso_assertz_1, "+term", true, false, BLAH},
	{"retract", 1, bif_iso_retract_1, "+term", true, false, BLAH},
	{"retractall", 1, bif_iso_retractall_1, "+term", true, false, BLAH},
	{"clause", 2, bif_iso_clause_2, "+term,?term", true, false, BLAH},
	{"$clause", 2, bif_sys_clause_2, "+term,?term", false, false, BLAH},

	{"asserta", 2, bif_asserta_2, "+term,-string", false, false, BLAH},
	{"assertz", 2, bif_assertz_2, "+term,-string", false, false, BLAH},
	{"erase", 1, bif_erase_1, "+string", false, false, BLAH},
	{"$retract_erase", 1, bif_erase_1, "+string", false, false, BLAH},
	{"clause", 3, bif_clause_3, "?term,?term,-string", false, false, BLAH},
	{"abolish", 2, bif_abolish_2, "+callable,+term", false, false, BLAH},

	{"listing", 0, bif_listing_0, NULL, false, false, BLAH},
	{"listing", 1, bif_listing_1, "+predicate_indicator", false, false, BLAH},

	{"$xlisting", 1, bif_sys_xlisting_1, "+predicate_indicator", false, false, BLAH},
	{"$dlisting", 1, bif_sys_dlisting_1, "+predicate_indicator", false, false, BLAH},
	{"$dump_term", 2, bif_sys_dump_term_2, "+term,+bool", false, false, BLAH},

	{0}
};
