#if defined(_WIN32)
#define _CRT_RAND_S				// declares rand_s() in stdlib.h
#endif

#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#if defined(__APPLE__)
#include <sys/random.h>
#endif

#include "base64.h"
#include "module.h"
#include "network.h"
#include "parser.h"
#include "query.h"
#include "sha1.h"
#include "tls.h"

// The host operating system, for current_prolog_flag(os, OS). Every
// build knows its own at compile time except a Cosmopolitan one, whose
// single binary runs on several systems and so has to ask.

#if defined(__COSMOPOLITAN__)
#include <sys/utsname.h>

static const char *host_os(void)
{
	// Cosmopolitan builds are NOTHREADS, and the answer never changes
	// within a run, so the buffer is written once and idempotently.

	static char name[32];

	if (!*name) {
		struct utsname u;

		if (uname(&u) != 0)
			return "unknown";

		if (!strcmp(u.sysname, "Darwin"))
			return strcpy(name, "macos");

		// Otherwise the system's own name in lower case: linux,
		// freebsd, netbsd, openbsd, windows...

		size_t i = 0;

		for (; u.sysname[i] && (i < sizeof(name)-1); i++)
			name[i] = tolower((unsigned char)u.sysname[i]);

		name[i] = '\0';
	}

	return name;
}
#else
static const char *host_os(void)
{
#if defined(_WIN32)
	return "windows";
#elif defined(__ANDROID__)		// tested first: it defines __linux__ too
	return "android";
#elif defined(__APPLE__)
	return "macos";
#elif defined(__linux__)
	return "linux";
#elif defined(__FreeBSD__)
	return "freebsd";
#elif defined(__OpenBSD__)
	return "openbsd";
#elif defined(__NetBSD__)
	return "netbsd";
#elif defined(__DragonFly__)
	return "dragonfly";
#elif defined(__wasi__)
	return "wasi";
#elif defined(__EMSCRIPTEN__)
	return "emscripten";
#elif defined(__sun)
	return "solaris";
#elif defined(__HAIKU__)
	return "haiku";
#elif defined(__riscos__)
	return "riscos";
#elif defined(__CYGWIN__)
	return "cygwin";
#else
	return "unknown";
#endif
}
#endif

// Whether this build has rational numbers, for
// current_prolog_flag(rationals, B). imath's imrat is compiled in
// unconditionally today, so this is true everywhere; it is a flag
// rather than a constant so that a build without it has somewhere to
// say so, and so that library code can ask instead of assuming.

#define HAS_RATIONALS true

// The unix flag was the atom true whatever the host, Windows included.
// Deriving it from the same answer keeps the two from disagreeing.

static bool host_is_unix(void)
{
	const char *os = host_os();

	return strcmp(os, "windows")
		&& strcmp(os, "wasi")
		&& strcmp(os, "riscos")
		&& strcmp(os, "unknown");
}

static bool bif_sys_list_1(query *q);

static bool bif_findnsols_ge_2(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_ARG(p2,any);

	if (is_bigint(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "small_integer_range");

	if (is_bigint(p2))
		return throw_error(q, p2, p2_ctx, "domain_error", "small_integer_range");

	pl_int num = get_smallint(p1), count = get_smallint(p2);

	if (num < count) {
		set_smallint(p1, num+1);
		return false;
	}

	set_smallint(p1, 1);
	return true;
}

// The queue's solutions as a list, each copied with fresh variables, and the queue dropped. The copy follows no ref
// (q->noderef): see deep_copy() in heap.c. NULL if out of memory.

static cell *queue_to_list(query *q)
{
	pl_idx num_cells = queuen_used(q);
	const pl_idx solns_cells = num_cells;
	cell *solns = take_queuen(q);
	drop_queuen(q);

	if (!solns_cells) {
		free_solns(solns, 0);
		return make_nil();
	}

	bool ok = init_tmp_heap(q) != NULL;

	for (cell *c = solns; ok && num_cells; num_cells -= c->num_cells, c += c->num_cells) {
		cell *tmp = alloc_tmp(q, 1);

		if (!(ok = tmp != NULL))
			break;

		make_instr(tmp, g_dot_s, NULL, 2, 0);

		// A cyclic one is a variable here, bound to its copy on the heap

		if (is_image(c)) {
			cell *t = import_term_to_heap(q, c, q->st.cur_ctx), *v = t ? alloc_tmp(q, 1) : NULL;

			if ((ok = v != NULL))
				make_ref(v, t[-1].var_num, q->st.cur_ctx);

			continue;
		}

		q->noderef = true;
		ok = copy_term_to_tmp(q, c, q->st.cur_ctx, false) != NULL;
		q->noderef = false;
	}

	cell *l = ok ? end_list(q) : NULL;
	free_solns(solns, solns_cells);
	return l;
}

static bool bif_findnsols_4(query *q)
{
	GET_FIRST_ARG(p0,any);
	GET_NEXT_ARG(p1,any);
	GET_NEXT_ARG(p2,callable);
	GET_NEXT_ARG(p3,list_or_nil_or_var);
	pl_int nsols = 0;

	if (!q->retry) {
		if (!is_integer(p0))
			return throw_error(q, p0, p0_ctx, "type_error", "integer");

		if (is_negative(p0))
			return throw_error(q, p0, p0_ctx, "domain_error", "not_less_than_zero");

		nsols = is_bigint(p0) ? PL_INT_MAX : get_smallint(p0);		// a bigint as good as no limit

		bool is_partial = false;

		// This checks for a valid list (it allows for partial but acyclic lists)...

		if (is_iso_list(p3) && !check_list(q, p3, p3_ctx, &is_partial, NULL) && !is_partial)
			return throw_error(q, p3, p3_ctx, "type_error", "list");

		// Checked before the copy, which would unroll it

		if (is_cyclic_goal(q, p2, p2_ctx))
			return throw_cyclic_goal(q, p2, p2_ctx);

		// Rename template and goal together so the goal's bindings don't show between chunks.
		// A variable bound to a ground compound is shared instead: the copy keeps an indirect as it is.

		cell *pair = alloc_heap(q, 1+p1->num_cells+p2->num_cells);
		CHECKED(pair);
		make_instr(pair, g_minus_s, NULL, 2, p1->num_cells+p2->num_cells);
		dup_cells_by_ref(pair+1, p1, p1_ctx, p1->num_cells);
		dup_cells_by_ref(pair+1+p1->num_cells, p2, p2_ctx, p2->num_cells);

		for (cell *c = pair+1, *end = pair+pair->num_cells; c < end; c++) {
			if (!is_var(c))
				continue;

			cell *v = deref(q, c, q->st.cur_ctx);
			pl_ctx v_ctx = q->latest_ctx;

			if (is_compound(v) && !has_vars(q, v, v_ctx) && !is_cyclic_term(q, v, v_ctx))
				make_indirect(c, v, v_ctx);
		}

		cell *copy = copy_term_to_heap(q, pair, q->st.cur_ctx, false);
		CHECKED(copy);
		p1 = copy + 1;
		p1_ctx = q->st.cur_ctx;
		p2 = p1 + p1->num_cells;
		p2_ctx = q->st.cur_ctx;

		CHECKED(init_tmp_heap(q));
		cell *tmp2 = clone_term_to_tmp(q, p2, p2_ctx);
		CHECKED(tmp2);

		if (check_body_callable(tmp2))
			return throw_error(q, p2, p2_ctx, "type_error", "callable");

		// No solutions are wanted, so Goal isn't called: one empty chunk, as in SWI

		if (!nsols)
			return unify(q, p3, p3_ctx, make_nil(), q->st.cur_ctx);

		if (!grab_queuen(q))
			return throw_error(q, p2, p2_ctx, "resource_error", "max_queues");

		cell *tmp;
		pl_idx num_cells;

		tmp = prepare_call(q, CALL_NOSKIP, tmp2, p2_ctx, 1+p1->num_cells+3+1+p3->num_cells+2+1);
		CHECKED(tmp, drop_queuen(q));
		num_cells = tmp2->num_cells;
		make_instr(tmp+num_cells++, g_sys_queue_s, bif_sys_queue_1, 1, p1->num_cells);
		num_cells += dup_cells_by_ref(tmp+num_cells, p1, p1_ctx, p1->num_cells);
		make_instr(tmp+num_cells++, g_ge_s, bif_findnsols_ge_2, 2, 2);
		make_int(tmp+num_cells++, 1);
		make_int(tmp+num_cells++, nsols);

		make_instr(tmp+num_cells++, g_sys_list_s, bif_sys_list_1, 1, p3->num_cells);
		num_cells += dup_cells_by_ref(tmp+num_cells, p3, p3_ctx, p3->num_cells);

		// A full chunk that leaves Goal no choices is the last: the barrier goes, and with it the retry below

		make_instr(tmp+num_cells++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
		make_uint(tmp+num_cells++, q->st.cp);
		make_call(q, tmp+num_cells);
		CHECKED(push_barrier(q), drop_queuen(q));
		q->st.instr = tmp;
		return true;
	}

	// Goal has no more solutions: what is queued is the last chunk, empty if there were none or a chunk took them

	cell *l = queue_to_list(q);
	CHECKED(l);
	return unify(q, p3, p3_ctx, l, q->st.cur_ctx);
}

static bool bif_iso_findall_3(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,callable);
	GET_NEXT_ARG(p3,list_or_nil_or_var);

	if (!q->retry) {
		bool is_partial = false;

		// This checks for a valid list (it allows for partial but acyclic lists)...

		if (is_iso_list(p3) && !check_list(q, p3, p3_ctx, &is_partial, NULL) && !is_partial)
			return throw_error(q, p3, p3_ctx, "type_error", "list");

		// Check a clone, then run the goal as a body built from it, its
		// leaves taken from the original: see prepare_call_body().

		CHECKED(init_tmp_heap(q));
		cell *tmp2 = clone_term_to_tmp(q, p2, p2_ctx);
		CHECKED(tmp2);

		bool status;

		if (!cyclic_goal_ok(q, p2, p2_ctx, &status))
			return status;

		if (check_body_callable(tmp2))
			return throw_error(q, p2, p2_ctx, "type_error", "callable");

		if (!grab_queuen(q))
			return throw_error(q, p2, p2_ctx, "resource_error", "max_queues");

		cell *tmp = prepare_call_body(q, CALL_NOSKIP, tmp2, p2, p2_ctx, 1+p1->num_cells+2);
		CHECKED(tmp, drop_queuen(q));
		pl_idx num_cells = tmp->num_cells;
		make_instr(tmp+num_cells++, g_sys_queue_s, bif_sys_queue_1, 1, p1->num_cells);
		num_cells += dup_cells_by_ref(tmp+num_cells, p1, p1_ctx, p1->num_cells);
		make_instr(tmp+num_cells++, g_fail_s, bif_iso_fail_0, 0, 0);
		make_call(q, tmp+num_cells);
		CHECKED(push_barrier(q), drop_queuen(q));
		q->st.instr = tmp;
		return true;
	}

	if (!queuen_used(q)) {
		drop_queuen(q);
		return unify(q, p3, p3_ctx, make_nil(), q->st.cur_ctx);
	}

	// Retry takes the queue

	cell *l = queue_to_list(q);
	CHECKED(l);
	return unify(q, p3, p3_ctx, l, q->st.cur_ctx);
}

static bool bif_iso_unify_with_occurs_check_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	enum occurs save = q->flags.occurs_check;
	bool save_watch = q->sto_watch;
	q->flags.occurs_check = OCCURS_CHECK_TRUE;
	q->sto_watch = false;					// defined for any two terms, so never subject to occurs check
	bool ok = unify(q, p1, p1_ctx, p2, p2_ctx);
	q->flags.occurs_check = save;
	q->sto_watch = save_watch;
	return ok;
}

// Between these two, sto_seen records whether any binding closed a cycle (library(quads), issue #1154).

static bool bif_sys_sto_begin_0(query *q)
{
	q->sto_seen = false;
	q->sto_watch = true;
	return true;
}

static bool bif_sys_sto_end_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	q->sto_watch = false;
	cell tmp;
	make_atom(&tmp, q->sto_seen ? g_true_s : g_false_s);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

// '$sto_watch'(Old, New): library(dif) pauses watching around its own trial unifications.

static bool bif_sys_sto_watch_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,atom);
	cell tmp;
	make_atom(&tmp, q->sto_watch ? g_true_s : g_false_s);

	if (!unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx))
		return false;

	q->sto_watch = is_named(p2, g_true_s);
	return true;
}

// Unify and undo; a unification that binds an attributed variable stays undecided, as its hooks may refuse it.

enum trial { TRIAL_APART, TRIAL_UNIFIES, TRIAL_HOOKED, TRIAL_THREW };

static enum trial trial_unify(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx)
{
	if (is_iso_atomic(p1) && is_iso_atomic(p2))		// binds nothing, so there is nothing to undo
		return unify(q, p1, p1_ctx, p2, p2_ctx) ? TRIAL_UNIFIES : TRIAL_APART;

	if (!push_choice(q) || q->did_throw)
		return TRIAL_THREW;

	const bool was_hooked = q->run_hook;			// pending from an earlier unify(), whose binding stays
	const pl_idx was_tp = q->before_hook_tp;
	q->run_hook = false;
	const bool ok = unify(q, p1, p1_ctx, p2, p2_ctx);
	const bool hooked = q->run_hook;

	if (q->did_throw)								// unwinding to the catcher took the bindings and this choice
		return TRIAL_THREW;

	undo_me(q);
	drop_choice(q);
	q->run_hook = was_hooked;
	q->before_hook_tp = was_tp;
	return hooked ? TRIAL_HOOKED : ok ? TRIAL_UNIFIES : TRIAL_APART;
}

// '$dif_apart'(X, Y, Apart): dif/2's trial unification, unwatched by quads; unbound Apart leaves the flag or hooks to \=/2.

static bool bif_sys_dif_apart_3(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,any);

	if (q->flags.occurs_check != OCCURS_CHECK_FALSE)
		return true;								// the flag's error names (=)/2, raised from \=/2

	const bool save_watch = q->sto_watch;
	q->sto_watch = false;
	const enum trial t = trial_unify(q, p1, p1_ctx, p2, p2_ctx);
	q->sto_watch = save_watch;

	if ((t == TRIAL_THREW) || (t == TRIAL_HOOKED))
		return t == TRIAL_HOOKED;

	cell tmp;
	make_atom(&tmp, t == TRIAL_APART ? g_true_s : g_false_s);
	return unify(q, p3, p3_ctx, &tmp, q->st.cur_ctx);
}

static bool bif_sys_unifiable_3(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,list_or_nil_or_var);
	CHECKED(push_choice(q));
	pl_idx save_tp = q->st.tp;

	if (!unify(q, p1, p1_ctx, p2, p2_ctx) && !q->cycle_error) {
		drop_choice(q);
		return false;
	}

	CHECKED(init_tmp_heap(q));

	// Go thru trail, getting the bindings...

	while (save_tp < q->st.tp) {
		const trail *tr = get_trail(q, save_tp);

		if (is_frame_layout(tr)) {
			save_tp++;
			continue;
		}

		const frame *f = GET_FRAME(tr->val_ctx);
		slot *e = get_slot(q, f, tr->var_num);
		cell *c = deref(q, &e->c, e->c.val_ctx);
		pl_ctx c_ctx = q->latest_ctx;
		cell *tmp = TPL_malloc(sizeof(cell)*(2+c->num_cells));
		CHECKED(tmp);
		make_instr(tmp, g_unify_s, bif_iso_unify_2, 2, 1+c->num_cells);
		SET_OP(tmp, OP_XFX);
		cell v;
		make_ref(&v, tr->var_num, tr->val_ctx);
		tmp[1] = v;
		dup_cells_by_ref(tmp+2, c, c_ctx, c->num_cells);
		append_list(q, tmp);
		TPL_free(tmp);
		save_tp++;
	}

	undo_me(q);
	drop_choice(q);

	cell *l = end_list(q);
	return unify(q, p3, p3_ctx, l, q->st.cur_ctx);
}

static bool bif_iso_notunifiable_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);

	// Decided here unless the occurs_check flag, whose error names (=)/2, or an attribute's hooks have a say.

	if (q->flags.occurs_check == OCCURS_CHECK_FALSE) {
		const enum trial t = trial_unify(q, p1, p1_ctx, p2, p2_ctx);

		if (t == TRIAL_THREW)
			return false;

		if (t != TRIAL_HOOKED)
			return t == TRIAL_APART;
	}

	cell tmp2;
	make_instr(&tmp2, g_unify_s, bif_iso_unify_2, 2, 0);
	SET_OP(&tmp2, OP_XFX);
	cell *tmp = prepare_call(q, CALL_NOSKIP, &tmp2, q->st.cur_ctx, p1->num_cells+p2->num_cells+4);
	pl_idx num_cells = 0;
	tmp[num_cells++].num_cells += p1->num_cells+p2->num_cells;
	num_cells += dup_cells_by_ref(tmp+num_cells, p1, p1_ctx, p1->num_cells);
	num_cells += dup_cells_by_ref(tmp+num_cells, p2, p2_ctx, p2->num_cells);
	make_instr(tmp+num_cells++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
	make_uint(tmp+num_cells++, q->st.cp);
	make_instr(tmp+num_cells++, g_fail_s, bif_iso_fail_0, 0, 0);
	make_call(q, tmp+num_cells);
	CHECKED(push_succeed_on_retry_with_barrier(q, 0));
	q->st.instr = tmp;
	return true;
}

bool bif_iso_unify_2(query *q)
{
	if ((q->st.instr->flags & FLAG_INTERNED_FIRST_VARS)
		&& ((q->flags.occurs_check != OCCURS_CHECK_FALSE) || q->sto_watch)) {
		GET_FIRST_RAW_ARG(p1,any);
		GET_NEXT_RAW_ARG(p2,any);
		return unify_literal(q, p1, p1_ctx, p2, p2_ctx);
	}

	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	return unify(q, p1, p1_ctx, p2, p2_ctx);
}

static bool bif_iso_repeat_0(query *q)
{
	CHECKED(push_choice(q));
	return true;
}

bool bif_iso_halt_0(query *q)
{
	q->halt_code = 0;
	q->halt = q->error = true;
	return false;
}

static bool bif_iso_halt_1(query *q)
{
	GET_FIRST_ARG(p1,integer);

	if (is_bigint(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "small_integer_range");

	q->halt_code = get_smallint(p1);
	q->halt = q->error = true;
	return false;
}

static bool bif_iso_number_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	return is_number(p1);
}

static bool bif_iso_atom_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	return is_iso_atom(p1);
}

static bool bif_iso_compound_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	return is_structure(p1) ? 1 : 0;
}

// A blob, a foreign handle or a compiled regex, is atomic too: it was neither that nor compound.

static bool bif_iso_atomic_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	return is_iso_atomic(p1) || is_blob(p1);
}

static bool bif_iso_var_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	return is_var(p1);
}

static bool bif_iso_nonvar_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	return !is_var(p1);
}

static bool bif_iso_ground_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	return is_ground(p1) || !has_vars(q, p1, p1_ctx);
}

static bool bif_iso_callable_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	return is_callable(p1);
}

static bool bif_iso_char_code_2(query *q)
{
	GET_FIRST_ARG(p1,character_or_var);
	GET_NEXT_ARG(p2,integer_or_var);

	if (is_var(p1) && is_var(p2))
		return throw_error(q, p1, p1_ctx, "instantiation_error", "not_sufficiently_instantiated");

	if (is_var(p2)) {
		const char *src = C_STR(q, p1);
		size_t len = len_char_utf8(src);

		if (len != C_STRLEN(q, p1))
			return throw_error(q, p1, p1_ctx, "type_error", "character");

		int ch = peek_char_utf8(src);
		cell tmp;
		make_int(&tmp, ch);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	}

	if (!is_int_in(p2, 0, MAX_CODEPOINT))
		return throw_error(q, p2, p2_ctx, "representation_error", "character_code");

	if (is_var(p1)) {
		char tmpbuf[MAX_BYTES_PER_CODEPOINT+1];
		int n = put_char_utf8(tmpbuf, get_smallint(p2));
		cell tmp;
		make_smalln(&tmp, tmpbuf, n);
		return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}

	const char *src = C_STR(q, p1);
	size_t len = len_char_utf8(src);

	if (len != C_STRLEN(q, p1))
		return throw_error(q, p1, p1_ctx, "type_error", "integer");

	int ch = peek_char_utf8(src);
	return ch == get_smallint(p2);
}

static bool bif_iso_atom_chars_2(query *q)
{
	GET_FIRST_ARG(p1,iso_atom_or_var);
	GET_NEXT_ARG(p2,list_or_nil_or_var);

	if (is_var(p1) && is_var(p2))
		return throw_error(q, p1, p1_ctx, "instantiation_error", "not_sufficiently_instantiated");

	// This checks for a valid list (it allows for partial but acyclic lists)...

	bool is_partial = false;

	if (is_iso_list(p2) && !check_list(q, p2, p2_ctx, &is_partial, NULL) && !is_partial)
		return throw_error(q, p2, p2_ctx, "type_error", "list");

	if (is_atom(p1) && !C_STRLEN(q, p1) && is_nil(p2))
		return true;

	if (is_var(p1) && is_nil(p2)) {
		cell tmp;
		make_atom(&tmp, g_empty_s);
		return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}

	if (is_var(p2) && !C_STRLEN(q, p1))
		return unify(q, p2, p2_ctx, make_nil(), q->st.cur_ctx);

	if (is_var(p2)) {
		cell tmp;
		make_stringn(&tmp, C_STR(q, p1), C_STRLEN(q, p1));
		bool ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
		unshare_cell(&tmp);
		return ok;
	}

	// An atom's text is UTF-8, and read up to its NUL. So a byte string, each byte of it a character, is encoded, and a slice
	// of a mapped file copied: T =.. [A,1] made a functor named after all the rest of the file.

	if (is_string(p2)) {
		cell tmp;

		if (is_bytes(p2) || is_slice(p2)) {
			CHECKED(copy_text(&tmp, p2, false));
		} else {
			CHECKED(make_slice(q, &tmp, p2, 0, C_STRLEN(q, p2)));
			tmp.flags &= ~FLAG_CSTR_STRING;
			set_arity(&tmp, 0);
		}

		bool ok = unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
		unshare_cell(&tmp);
		return ok;
	}

	// Verify the list

	if (!is_var(p2)) {
		cell *save_p2 = p2;
		pl_ctx save_p2_ctx = p2_ctx;
		PROLOG_LIST_HANDLER(p2);

		while (is_list(p2)) {
			cell *head = PROLOG_LIST_HEAD(p2);
			head = deref(q, head, p2_ctx);

			// A string "a" is the list [a], not the char a: atom_chars(A, ["a"]) gave a

			if (!is_iso_atom(head) && is_var(p1))
				return throw_error(q, head, q->latest_ctx, "type_error", "character");

			if (!is_iso_atom(head) && !is_var(head))
				return throw_error(q, head, q->latest_ctx, "type_error", "character");

			// '' is no character: len_char_utf8() counts its terminating NUL as one, so the NUL went into the atom.

			if (is_atom(head)) {
				const char *src = C_STR(q, head);
				size_t len = len_char_utf8(src);

				if (!C_STRLEN(q, head) || (len < C_STRLEN(q, head)))
					return throw_error(q, head, q->latest_ctx, "type_error", "character");
			}

			cell *tail = PROLOG_LIST_TAIL(p2);
			p2 = deref(q, tail, p2_ctx);
			p2_ctx = q->latest_ctx;
		}

		if (!is_nil(p2) && !is_var(p2))
			return throw_error(q, p2, p2_ctx, "type_error", "list");

		p2 = save_p2;
		p2_ctx = save_p2_ctx;
	}

	if (!is_var(p2) && is_var(p1)) {
		SB(pr);
		PROLOG_LIST_HANDLER(p2);

		while (is_list(p2)) {
			cell *head = PROLOG_LIST_HEAD(p2);
			head = deref(q, head, p2_ctx);
			const char *src = C_STR(q, head);
			SB_strcatn(pr, src, len_char_utf8(src));
			cell *tail = PROLOG_LIST_TAIL(p2);
			p2 = deref(q, tail, p2_ctx);
			p2_ctx = q->latest_ctx;
		}

		if (!is_nil(p2)) {
			SB_free(pr);		// unreachable today: the arg type check
			return throw_error(q, p2, p2_ctx, "type_error", "list");
		}					// rejects improper lists first

		cell tmp;
		make_cstringn(&tmp, SB_cstr(pr), SB_strlen(pr));
		SB_free(pr);
		bool ok = unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
		unshare_cell(&tmp);
		return ok;
	}

	const char *src = C_STR(q, p1);
	size_t len = C_STRLEN(q, p1);
	CHECKED(init_tmp_heap(q));

	while (len) {
		const char *next = src;
		get_char_utf8_to(&next, src + len);
		size_t n = next - src;
		cell tmp2;
		make_smalln(&tmp2, src, n);
		src += n;
		len -= n;
		append_list(q, &tmp2);
	}

	cell *l = end_list(q);
	CHECKED(l);
	return unify(q, p2, p2_ctx, l, q->st.cur_ctx);
}

static bool bif_iso_number_chars_2(query *q)
{
	GET_FIRST_ARG(p1,number_or_var);
	GET_NEXT_ARG(p2,list_or_nil_or_var);
	cell *orig_p2 = p2;

	if (is_var(p1) && is_var(p2))
		return throw_error(q, p1, p1_ctx, "instantiation_error", "not_sufficiently_instantiated");

	// This checks for a valid list (it allows for partial but acyclic lists)...

	bool is_partial = false;

	if (is_iso_list(p2) && !check_list(q, p2, p2_ctx, &is_partial, NULL) && !is_partial)
		return throw_error(q, p2, p2_ctx, "type_error", "list");

	if (is_nil(p2))
		return throw_error(q, p2, p2_ctx, "syntax_error", "incomplete");

	// Verify the list

	pl_int cnt = 0;
	bool any_vars = false;

	if (!is_var(p2)) {
		cell *save_p2 = p2;
		pl_ctx save_p2_ctx = p2_ctx;
		PROLOG_LIST_HANDLER(p2);

		while (is_list(p2)) {
			cell *head = PROLOG_LIST_HEAD(p2);
			head = deref(q, head, p2_ctx);

			if (is_var(head))
				any_vars = true;

			// A string "a" is the list [a], not the char a: atom_chars(A, ["a"]) gave a

			if (!is_iso_atom(head) && is_var(p1))
				return throw_error(q, head, q->latest_ctx, "type_error", "character");

			if (!is_iso_atom(head) && !is_var(head))
				return throw_error(q, head, q->latest_ctx, "type_error", "character");

			// != as char_code/2 has it: len_char_utf8() counts ''s terminating NUL, so < took '' for a character,
			// and it then failed below as an illegal character, a syntax_error where ISO has a type_error.

			if (is_atom(head)) {
				const char *src = C_STR(q, head);
				size_t len = len_char_utf8(src);

				if (len != C_STRLEN(q, head))
					return throw_error(q, head, q->latest_ctx, "type_error", "character");
			}

			cell *tail = PROLOG_LIST_TAIL(p2);
			p2 = deref(q, tail, p2_ctx);
			p2_ctx = q->latest_ctx;
			cnt++;
		}

		if (!is_nil(p2) && !is_var(p2))
			return throw_error(q, orig_p2, p2_ctx, "type_error", "list");

		if (is_var(p2))
			any_vars = true;

		p2 = save_p2;
		p2_ctx = save_p2_ctx;
	}

	if (is_var(p1) && any_vars)
		return throw_error(q, p1, p1_ctx, "instantiation_error", "not_sufficiently_instantiated");

	if (!is_var(p2) && !any_vars) {
		SB(pr);
		PROLOG_LIST_HANDLER(p2);

		while (is_list(p2)) {
			cell *head = PROLOG_LIST_HEAD(p2);
			head = deref(q, head, p2_ctx);
			int ch = peek_char_utf8(C_STR(q, head));

			if (!ch) {
				SB_free(pr);
				return throw_error(q, head, q->latest_ctx, "syntax_error", "illegal_character");
			}

			if (!SB_try_putchar(pr, ch)) {
				SB_free(pr);
				return throw_error(q, q->st.instr, q->st.cur_ctx,
					"resource_error", "memory");
			}
			cell *tail = PROLOG_LIST_TAIL(p2);
			p2 = deref(q, tail, p2_ctx);
			p2_ctx = q->latest_ctx;
		}

		if (!SB_try_putchar(pr, '\0')) {
			SB_free(pr);
			return throw_error(q, q->st.instr, q->st.cur_ctx,
				"resource_error", "memory");
		}
		parser *p = query_parser(q);

		if (!p) {
			SB_free(pr);
			return throw_error(q, q->st.instr, q->st.cur_ctx,
				"resource_error", "memory");
		}

		clear_clause(p->cl);				// the last number parsed here: its cell owns any bigint
		parser_reset(p);
		p->srcptr = SB_cstr(pr);
		p->is_number_chars = true;
		p->do_read_term = true;
		bool ok = tokenize(p, false, false);
		p->do_read_term = false;

		if (q->did_throw) {
			SB_free(pr);
			return ok;
		}

		if (!is_number(&p->v) || p->error
			|| p->nesting_parens || p->nesting_braces || p->nesting_brackets
			|| (p->cl->cidx > 1)
			) {
			SB_free(pr);
			const char *error_type = p->error&&p->error_type?p->error_type:"syntax_error";
			bool ok = throw_error(q, orig_p2, p2_ctx, error_type, p->error&&p->error_desc?p->error_desc:"unexpected_char");
			return ok;
		}

		SB_free(pr);
		cell *tmp = &p->v;
		bool ok2 = unify(q, p1, p1_ctx, tmp, q->st.cur_ctx);
		return ok2;
	}

	q->ignore_ops = true;
	q->quoted = 1;
	char *buf = print_term_to_strbuf(q, p1, p1_ctx, 1);
	q->ignore_ops = false;
	q->quoted = 0;
	CHECKED(buf);
	cell tmp;
	make_string(&tmp, buf);
	TPL_free(buf);
	bool ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

static bool bif_iso_atom_codes_2(query *q)
{
	GET_FIRST_ARG(p1,iso_atom_or_var);
	GET_NEXT_ARG(p2,list_or_nil_or_var);

	if (is_var(p1) && is_var(p2))
		return throw_error(q, p1, p1_ctx, "instantiation_error", "not_sufficiently_instantiated");

	// This checks for a valid list (it allows for partial but acyclic lists)...

	bool is_partial = false;

	if (is_iso_list(p2) && !check_list(q, p2, p2_ctx, &is_partial, NULL) && !is_partial)
		return throw_error(q, p2, p2_ctx, "type_error", "list");

	if (!is_var(p2) && is_nil(p2)) {
		cell tmp;
		make_atom(&tmp, g_empty_s);
		return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}

	if (is_var(p2) && !C_STRLEN(q, p1))
		return unify(q, p2, p2_ctx, make_nil(), q->st.cur_ctx);

	// Verify the list

	if (!is_var(p2) && !is_codes(p2)) {
		cell *save_p2 = p2;
		pl_ctx save_p2_ctx = p2_ctx;
		PROLOG_LIST_HANDLER(p2);

		while (is_list(p2)) {
			cell *head = PROLOG_LIST_HEAD(p2);
			head = deref(q, head, p2_ctx);

			if (!is_integer(head) && is_var(p1))
				return throw_error(q, head, q->latest_ctx, "type_error", "integer");

			if (!is_integer(head) && !is_var(head))
				return throw_error(q, head, q->latest_ctx, "type_error", "integer");

			cell *tail = PROLOG_LIST_TAIL(p2);
			p2 = deref(q, tail, p2_ctx);
			p2_ctx = q->latest_ctx;
		}

		if (!is_nil(p2) && !is_var(p2))
			return throw_error(q, p2, p2_ctx, "type_error", "list");

		p2 = save_p2;
		p2_ctx = save_p2_ctx;
	}

	if (!is_var(p2) && is_var(p1)) {
		SB(pr);
		PROLOG_LIST_HANDLER(p2);

		while (is_list(p2)) {
			cell *head = PROLOG_LIST_HEAD(p2);
			head = deref(q, head, p2_ctx);

			if (!is_int_in(head, 0, MAX_CODEPOINT)) {
				SB_free(pr);
				return throw_error(q, head, q->latest_ctx, "representation_error", "character_code");
			}

			const int val = (int)get_smallint(head);
			char ch[MAX_BYTES_PER_CODEPOINT+1];
			int len;

			if (!val) {
				ch[0] = 0;
				len = 1;
			} else
				len = put_char_utf8(ch, val);

			SB_strcatn(pr, ch, len);
			cell *tail = PROLOG_LIST_TAIL(p2);
			p2 = deref(q, tail, p2_ctx);
			p2_ctx = q->latest_ctx;

		}

		if (!is_nil(p2)) {
			SB_free(pr);		// unreachable today: the arg type check
			return throw_error(q, p2, p2_ctx, "type_error", "list");
		}					// rejects improper lists first

		cell tmp;
		make_cstringn(&tmp, SB_cstr(pr), SB_strlen(pr));
		SB_free(pr);
		bool ok = unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
		unshare_cell(&tmp);
		return ok;
	}

	cell tmp;

	if (is_iso_atom(p1) || !is_codes(p1)) {
		make_stringn(&tmp, C_STR(q, p1), C_STRLEN(q, p1));
	} else {
		tmp = *p1;
		share_cell(&tmp);
	}

	tmp.flags |= FLAG_CSTR_STRING | FLAG_CSTR_CODES;
	bool ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

// A list of characters or codes as the string of its text, which string builtins take as SWI-Prolog does.

static bool text_list_string(query *q, cell *p, pl_ctx p_ctx, const char *type, cell *tmp)
{
	bool has_var = false, is_partial = false;
	size_t n = is_cyclic_term(q, p, p_ctx) ? 0 : scan_is_chars_list2(q, p, p_ctx, true, &has_var, &is_partial);

	if (has_var)
		return throw_error(q, p, p_ctx, "instantiation_error", "args_not_sufficiently_instantiated");

	if (!n || is_partial)
		return throw_error(q, p, p_ctx, "type_error", type);

	char *src = chars_list_to_string(q, p, p_ctx);
	CHECKED(src);
	bool ok = make_stringn(tmp, src, n);		// not to its first NUL
	TPL_free(src);
	return ok;
}

static bool do_string_codes(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx)
{
	if (is_var(p1) && is_var(p2))
		return throw_error(q, p1, p1_ctx, "instantiation_error", "not_sufficiently_instantiated");

	// This checks for a valid list (it allows for partial but acyclic lists)...

	bool is_partial = false;

	if (is_iso_list(p2) && !check_list(q, p2, p2_ctx, &is_partial, NULL) && !is_partial)
		return throw_error(q, p2, p2_ctx, "type_error", "list");

	if (!is_var(p1) && !is_atom(p1) && !is_cstring(p1))
		return throw_error(q, p1, p1_ctx, "type_error", "atom");

	// [] is the empty string, whose codes are none, not those of the text "[]".

	if (is_nil(p1))
		return unify(q, p2, p2_ctx, make_nil(), q->st.cur_ctx);

	if (!is_var(p2) && is_nil(p2)) {
		cell tmp;
		make_atom(&tmp, g_empty_s);
		return unify(q, p1, p1_ctx, is_var(p1) ? make_nil() : &tmp, q->st.cur_ctx);	// made "", not ''
	}

	if (is_var(p2) && !C_STRLEN(q, p1))
		return unify(q, p2, p2_ctx, make_nil(), q->st.cur_ctx);

	// Verify the list

	if (!is_var(p2) && !is_codes(p2)) {
		cell *save_p2 = p2;
		pl_ctx save_p2_ctx = p2_ctx;
		PROLOG_LIST_HANDLER(p2);

		while (is_list(p2)) {
			cell *head = PROLOG_LIST_HEAD(p2);
			head = deref(q, head, p2_ctx);

			if (!is_integer(head) && is_var(p1))
				return throw_error(q, head, q->latest_ctx, "type_error", "integer");

			if (!is_integer(head) && !is_var(head))
				return throw_error(q, head, q->latest_ctx, "type_error", "integer");

			cell *tail = PROLOG_LIST_TAIL(p2);
			p2 = deref(q, tail, p2_ctx);
			p2_ctx = q->latest_ctx;
		}

		if (!is_nil(p2) && !is_var(p2))
			return throw_error(q, p2, p2_ctx, "type_error", "list");

		p2 = save_p2;
		p2_ctx = save_p2_ctx;
	}

	if (!is_var(p2) && is_var(p1)) {
		SB(pr);
		PROLOG_LIST_HANDLER(p2);

		while (is_list(p2)) {
			cell *head = PROLOG_LIST_HEAD(p2);
			head = deref(q, head, p2_ctx);

			if (!is_int_in(head, 0, MAX_CODEPOINT)) {
				SB_free(pr);
				return throw_error(q, head, q->latest_ctx, "representation_error", "character_code");
			}

			const int val = (int)get_smallint(head);
			char ch[MAX_BYTES_PER_CODEPOINT+1];
			int len;

			if (!val) {
				ch[0] = 0;
				len = 1;
			} else
				len = put_char_utf8(ch, val);

			SB_strcatn(pr, ch, len);
			cell *tail = PROLOG_LIST_TAIL(p2);
			p2 = deref(q, tail, p2_ctx);
			p2_ctx = q->latest_ctx;

		}

		if (!is_nil(p2)) {
			SB_free(pr);		// unreachable today: the arg type check
			return throw_error(q, p2, p2_ctx, "type_error", "list");
		}					// rejects improper lists first

		cell tmp;
		make_stringn(&tmp, SB_cstr(pr), SB_strlen(pr));
		SB_free(pr);
		bool ok = unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
		unshare_cell(&tmp);
		return ok;
	}

	cell tmp;

	if (is_iso_atom(p1) || !is_codes(p1)) {
		make_stringn(&tmp, C_STR(q, p1), C_STRLEN(q, p1));
	} else {
		tmp = *p1;
		share_cell(&tmp);
	}

	tmp.flags |= FLAG_CSTR_STRING | FLAG_CSTR_CODES;
	bool ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

static bool bif_string_codes_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,list_or_nil_or_var);

	CHECKED(plain_text(q, &p1));

	if (!is_iso_list(p1))
		return do_string_codes(q, p1, p1_ctx, p2, p2_ctx);

	cell tmp;
	bool ok = text_list_string(q, p1, p1_ctx, "atom", &tmp);

	if (!ok || q->did_throw)
		return ok;

	ok = do_string_codes(q, &tmp, q->st.cur_ctx, p2, p2_ctx);
	unshare_cell(&tmp);
	return ok;
}

// An unbound element or tail, as in the lists uuid_string/2 hands hex_bytes/2 to fill.

static bool list_has_vars(query *q, cell *l, pl_ctx l_ctx)
{
	if (is_string(l))
		return false;

	PROLOG_LIST_HANDLER(l);

	while (is_list(l)) {
		if (is_var(deref(q, PROLOG_LIST_HEAD(l), l_ctx)))
			return true;

		l = deref(q, PROLOG_LIST_TAIL(l), l_ctx);
		l_ctx = q->latest_ctx;
	}

	return is_var(l);
}

static bool bif_hex_bytes_2(query *q)
{
	GET_FIRST_ARG(p1,list_or_nil_or_var);
	GET_NEXT_ARG(p2,iso_list_or_nil_or_var);
	cell *hex = p1;
	pl_ctx hex_ctx = p1_ctx;

	if (is_var(p1) && is_var(p2))
		return throw_error(q, p1, p1_ctx, "instantiation_error", "not_sufficiently_instantiated");

	// This checks for a valid list (it allows for partial but acyclic lists)...

	bool is_partial = false;

	if (is_iso_list(p2) && !check_list(q, p2, p2_ctx, &is_partial, NULL) && !is_partial)
		return throw_error(q, p2, p2_ctx, "type_error", "list");

	if (is_nil(p2))
		return unify(q, p1, p1_ctx, make_nil(), q->st.cur_ctx);

	// Verify the list

	if (!is_var(p2)) {
		cell *save_p2 = p2;
		pl_ctx save_p2_ctx = p2_ctx;
		PROLOG_LIST_HANDLER(p2);

		while (is_list(p2)) {
			cell *head = PROLOG_LIST_HEAD(p2);
			head = deref(q, head, p2_ctx);

			if (!is_integer(head) && is_var(p1))
				return throw_error(q, head, q->latest_ctx, "type_error", "integer");

			if (!is_integer(head) && !is_var(head))
				return throw_error(q, head, q->latest_ctx, "type_error", "integer");

			cell *tail = PROLOG_LIST_TAIL(p2);
			p2 = deref(q, tail, p2_ctx);
			p2_ctx = q->latest_ctx;
		}

		if (!is_nil(p2) && !is_var(p2))
			return throw_error(q, p2, p2_ctx, "type_error", "list");

		p2 = save_p2;
		p2_ctx = save_p2_ctx;
	}

	// Bytes to hex: upper case into a variable, lower case into a list
	// with unbound chars, as uuid_string/2 relies on. A ground hex list
	// is read below instead, in either case.

	if (!is_var(p2) && (is_var(p1) || list_has_vars(q, p1, p1_ctx))) {
		const char *fmt = is_var(p1) ? "%02X" : "%02x";
		SB(pr);
		PROLOG_LIST_HANDLER(p2);

		while (is_list(p2)) {
			cell *head = PROLOG_LIST_HEAD(p2);
			head = deref(q, head, p2_ctx);

			if (!is_integer(head)) {
				SB_free(pr);
				return throw_error(q, head, q->latest_ctx, "instantiation_error", "not_sufficiently_instantiated");
			}

			pl_int val = is_smallint(head) ? get_smallint(head) : -1;

			if ((val < 0) || (val > 255)) {
				SB_free(pr);
				return throw_error(q, head, q->latest_ctx, "representation_error", "byte");
			}

			char ch[10];
			snprintf(ch, sizeof(ch), fmt, (unsigned)val);
			SB_strcat(pr, ch);
			cell *tail = PROLOG_LIST_TAIL(p2);
			p2 = deref(q, tail, p2_ctx);
			p2_ctx = q->latest_ctx;

		}

		if (!is_nil(p2)) {
			SB_free(pr);
			return throw_error(q, p2, p2_ctx, "type_error", "list");
		}

		cell tmp;
		make_string(&tmp, SB_cstr(pr));
		SB_free(pr);
		bool ok = unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
		unshare_cell(&tmp);
		return ok;
	}

	PROLOG_LIST_HANDLER(p1);
	CHECKED(init_tmp_heap(q));

	while (is_list(p1)) {
		cell *h = PROLOG_LIST_HEAD(p1);
		h = deref(q, h, p1_ctx);

		if (!is_atom(h))
			return throw_error(q, h, q->latest_ctx, "type_error", "char");

		const char *src = C_STR(q, h);
		int n = peek_char_utf8(src);
		unsigned val = 0;

		if ((n >= '0') && (n <= '9'))
			val += n - '0';
		else if ((n >= 'a') && (n <= 'f'))
			val += (n - 'a') + 10;
		else if ((n >= 'A') && (n <= 'F'))
			val += (n - 'A') + 10;
		else
			return throw_error(q, hex, hex_ctx, "domain_error", "hex_encoding");

		val <<= 4;

		p1 = PROLOG_LIST_TAIL(p1);
		p1 = deref(q, p1, p1_ctx);
		p1_ctx = q->latest_ctx;

		if (!is_list(p1))
			return throw_error(q, is_var(p1) ? p1 : hex, is_var(p1) ? p1_ctx : hex_ctx, "domain_error", "hex_encoding");

		h = PROLOG_LIST_HEAD(p1);
		h = deref(q, h, p1_ctx);

		if (!is_atom(h))
			return throw_error(q, h, q->latest_ctx, "type_error", "char");

		src = C_STR(q, h);
		n = peek_char_utf8(src);

		if ((n >= '0') && (n <= '9'))
			val += n - '0';
		else if ((n >= 'a') && (n <= 'f'))
			val += (n - 'a') + 10;
		else if ((n >= 'A') && (n <= 'F'))
			val += (n - 'A') + 10;
		else
			return throw_error(q, hex, hex_ctx, "domain_error", "hex_encoding");

		cell tmp;
		make_int(&tmp, (int)val);
		append_list(q, &tmp);
		p1 = PROLOG_LIST_TAIL(p1);
		p1 = deref(q, p1, p1_ctx);
		p1_ctx = q->latest_ctx;
	}

	if (!is_nil(p1))
		return throw_error(q, is_var(p1) ? p1 : hex, is_var(p1) ? p1_ctx : hex_ctx, "domain_error", "hex_encoding");

	cell *l = end_list(q);
	CHECKED(l);
	return unify(q, p2, p2_ctx, l, q->st.cur_ctx);
}

static bool bif_iso_number_codes_2(query *q)
{
	GET_FIRST_ARG(p1,number_or_var);
	GET_NEXT_ARG(p2,list_or_nil_or_var);
	cell *orig_p2 = p2;

	if (is_var(p1) && is_var(p2))
		return throw_error(q, p1, p1_ctx, "instantiation_error", "not_sufficiently_instantiated");

	// This checks for a valid list (it allows for partial but acyclic lists)...

	bool is_partial = false;

	if (is_iso_list(p2) && !check_list(q, p2, p2_ctx, &is_partial, NULL) && !is_partial)
		return throw_error(q, p2, p2_ctx, "type_error", "list");

	if (is_nil(p2))
		return throw_error(q, p2, p2_ctx, "syntax_error", "incomplete");

	// Verify the list

	bool any_vars = false;

	if (!is_var(p2)) {
		cell *save_p2 = p2;
		pl_ctx save_p2_ctx = p2_ctx;
		PROLOG_LIST_HANDLER(p2);

		while (is_list(p2)) {
			cell *head = PROLOG_LIST_HEAD(p2);
			head = deref(q, head, p2_ctx);

			if (is_var(head))
				any_vars = true;

			if (!is_integer(head) && is_var(p1))
				return throw_error(q, head, q->latest_ctx, "type_error", "integer");

			if (!is_integer(head) && !is_var(head))
				return throw_error(q, head, q->latest_ctx, "type_error", "integer");

			cell *tail = PROLOG_LIST_TAIL(p2);
			p2 = deref(q, tail, p2_ctx);
			p2_ctx = q->latest_ctx;
		}

		if (!is_nil(p2) && !is_var(p2))
			return throw_error(q, orig_p2, p2_ctx, "type_error", "list");

		if (is_var(p2))
			any_vars = true;

		p2 = save_p2;
		p2_ctx = save_p2_ctx;
	}

	if (is_var(p1) && any_vars)
		return throw_error(q, p1, p1_ctx, "instantiation_error", "not_sufficiently_instantiated");

	if (!is_var(p2) && !any_vars) {
		SB(pr);
		PROLOG_LIST_HANDLER(p2);

		while (is_list(p2)) {
			cell *head = PROLOG_LIST_HEAD(p2);
			head = deref(q, head, p2_ctx);

			if (!is_int_in(head, 0, MAX_CODEPOINT)) {
				SB_free(pr);
				return throw_error(q, head, q->latest_ctx, "representation_error", "character_code");
			}

			const int val = (int)get_smallint(head);
			// NUL would end the text early, and alone left the parser's last number to be returned

			if (!val) {
				SB_free(pr);
				return throw_error(q, head, q->latest_ctx, "syntax_error", "illegal_character");
			}

			if (!SB_try_putchar(pr, val)) {
				SB_free(pr);
				return throw_error(q, q->st.instr, q->st.cur_ctx,
					"resource_error", "memory");
			}
			cell *tail = PROLOG_LIST_TAIL(p2);
			p2 = deref(q, tail, p2_ctx);
			p2_ctx = q->latest_ctx;
		}

		if (!SB_try_putchar(pr, '\0')) {
			SB_free(pr);
			return throw_error(q, q->st.instr, q->st.cur_ctx,
				"resource_error", "memory");
		}
		parser *p = query_parser(q);

		if (!p) {
			SB_free(pr);
			return throw_error(q, q->st.instr, q->st.cur_ctx,
				"resource_error", "memory");
		}

		clear_clause(p->cl);				// the last number parsed here: its cell owns any bigint
		parser_reset(p);
		p->srcptr = SB_cstr(pr);
		p->is_number_chars = true;
		p->do_read_term = true;
		bool ok = tokenize(p, false, false);
		p->do_read_term = false;

		if (q->did_throw) {
			p->srcptr = NULL;
			SB_free(pr);
			return ok;
		}

		if (!is_number(&p->v) || p->error
			|| p->nesting_parens || p->nesting_braces || p->nesting_brackets
			|| (p->cl->cidx > 1)
			) {
			SB_free(pr);
			const char *error_type = p->error&&p->error_type?p->error_type:"syntax_error";
			bool ok = throw_error(q, orig_p2, p2_ctx, error_type, p->error&&p->error_desc?p->error_desc:"unexpected_char");
			return ok;
		}

		SB_free(pr);
		cell tmp = p->v;
		bool ok2 = unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
		return ok2;
	}

	q->ignore_ops = true;
	q->quoted = 1;
	char *buf = print_term_to_strbuf(q, p1, p1_ctx, 1);
	q->ignore_ops = false;
	q->quoted = 0;
	CHECKED(buf);
	cell tmp;
	make_string(&tmp, buf);
	tmp.flags |= FLAG_CSTR_CODES;
	TPL_free(buf);
	bool ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

// Two dereferenced arguments are the same variable.

__attribute__((always_inline))
inline static bool is_same_var(const cell *c1, pl_ctx c1_ctx, const cell *c2, pl_ctx c2_ctx)
{
	if (!is_var(c1) || !is_var(c2) || (c1->var_num != c2->var_num))
		return false;

	return (is_ref(c1) ? c1->val_ctx : c1_ctx) == (is_ref(c2) ? c2->val_ctx : c2_ctx);
}

// The first len bytes at needle within hay's haylen, by length: an atom may hold a NUL, which ends strstr's search.

static const char *find_bytes(const char *hay, size_t haylen, const char *needle, size_t len)
{
	if (!len)
		return hay;

	while (haylen >= len) {
		const char *p = memchr(hay, needle[0], haylen - len + 1);

		if (!p)
			return NULL;

		if (!memcmp(p, needle, len))
			return p;

		haylen -= p + 1 - hay;
		hay = p + 1;
	}

	return NULL;
}

static bool do_sub_atom(query *q, cell *p1, cell *p2, pl_ctx p2_ctx, cell *p3, pl_ctx p3_ctx, cell *p4, pl_ctx p4_ctx, const char *s, const pl_int len)
{
	if (!q->retry) {
		q->st.v1 = 0;
	}

	const bool bytes = is_bytes(p1);
	const char *src = C_STR(q, p1);
	const pl_int srclen = C_STRLEN(q, p1);

	if ((q->retry && !srclen) || ((pl_int)q->st.v1 > srclen))
		return false;

	const char *src2 = find_bytes(src + q->st.v1, srclen - q->st.v1, s, len);

	if (!src2)
		return false;

	const pl_int off = src2 - src, after = srclen - off - len;

	if (after < 0)
		return false;

	// Resume past the whole character, not just its first byte, or the
	// next scan starts inside it - where an empty sub-atom matches.

	q->st.v1 = off + (bytes || (off == srclen) ? 1 : len_char_utf8(src2));

	if (after && find_bytes(src2+1, srclen - off - 1, s, len))
		CHECKED(push_choice(q));

	// The scan works in bytes, these three count characters.

	cell tmp;
	make_int(&tmp, bytes ? off : (pl_int)substrlen_utf8(src, off));
	unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	make_int(&tmp, bytes ? len : (pl_int)substrlen_utf8(s, len));
	unify(q, p3, p3_ctx, &tmp, q->st.cur_ctx);
	make_int(&tmp, bytes ? after : (pl_int)substrlen_utf8(src2 + len, after));
	unify(q, p4, p4_ctx, &tmp, q->st.cur_ctx);
	return true;
}

// The text of c with a byte for each character, NULL if one is over 0xFF

static char *text_as_bytes(query *q, const cell *c, size_t *len)
{
	const char *src = C_STR(q, c), *end = src + C_STRLEN(q, c);
	char *buf = TPL_malloc(C_STRLEN(q, c) + 1), *dst = buf;

	while (buf && (src < end)) {
		const int ch = get_text_char(&src, end, is_bytes(c));

		if ((ch < 0) || (ch > 0xFF)) {
			TPL_free(buf);
			return NULL;
		}

		*dst++ = ch;
	}

	*len = dst - buf;
	return buf;
}

// For sub_string/5, nil_is_empty: [] is the empty string, where to sub_atom/5 it is the atom '[]', two characters. Sub's
// text is in sub if not in the form of the first argument's: that isn't copied, as each solution would hold another.

static bool do_sub_string_5(query *q, bool nil_is_empty, const char *sub, size_t sub_len)
{
	GET_FIRST_CHARS(p1,atom);
	GET_NEXT_ARG(p2,integer_or_var);		// before
	GET_NEXT_ARG(p3,integer_or_var);		// len
	GET_NEXT_ARG(p4,integer_or_var);		// after
	GET_NEXT_CHARS(p5,atom_or_var);
	cell empty;
	make_atom(&empty, g_empty_s);
	bool of_string = nil_is_empty && (is_string(p1) || is_nil(p1));	// an empty Sub is "", which is []

	if (nil_is_empty && is_nil(p1))
		p1 = &empty;

	if (nil_is_empty && is_nil(p5))
		p5 = &empty;

	const bool bytes = is_bytes(p1);

	if (is_integer(p2) && is_negative(p2))
		return throw_error(q, p2, p2_ctx, "domain_error", "not_less_than_zero");

	if (is_integer(p3) && is_negative(p3))
		return throw_error(q, p3, p3_ctx, "domain_error", "not_less_than_zero");

	if (is_integer(p4) && is_negative(p4))
		return throw_error(q, p4, p4_ctx, "domain_error", "not_less_than_zero");

	if (is_bigint(p2) || is_bigint(p3) || is_bigint(p4))
		return false;						// past the end of any atom

	if (!sub && !is_var(p5) && (bytes != is_bytes(p5))) {
		char *tmp = bytes ? text_as_bytes(q, p5, &sub_len) : dup_text(q->pl, p5, &sub_len);

		if (!tmp)
			return false;

		const bool ok = do_sub_string_5(q, nil_is_empty, tmp, sub_len);
		TPL_free(tmp);
		return ok;
	}

	// A variable shared between two of these arguments is bound by the
	// first of them, so the rest have to be dereferenced again for every
	// candidate below. Testing for it here keeps that off the hot path.

	const bool shared = is_same_var(p2, p2_ctx, p3, p3_ctx)
		|| is_same_var(p2, p2_ctx, p4, p4_ctx)
		|| is_same_var(p2, p2_ctx, p5, p5_ctx)
		|| is_same_var(p3, p3_ctx, p4, p4_ctx)
		|| is_same_var(p3, p3_ctx, p5, p5_ctx)
		|| is_same_var(p4, p4_ctx, p5, p5_ctx);

	// The scan binds before, length and after without checking them, so
	// it needs three distinct variables.

	if (!is_var(p1) && is_var(p2) && is_var(p3) && is_var(p4) && !is_var(p5) && !shared) {
		return do_sub_atom(q, p1, p2, p2_ctx, p3, p3_ctx, p4, p4_ctx, sub ? sub : C_STR(q, p5), sub ? sub_len : C_STRLEN(q, p5));
	}

	const size_t len_p1 = bytes ? C_STRLEN(q, p1) : C_STRLEN_UTF8(p1);
	size_t before = 0, len = 0, after = 0;
	bool fixed = ((is_integer(p2) ? 1: 0) + (is_integer(p3) ? 1 : 0) + (is_integer(p4) ? 1 : 0)) >= 2;

	if ((!is_var(p2) || !is_var(p4)) && !is_var(p5))
		fixed = true;

	if (!q->retry) {
		CHECKED(push_choice(q));

		if (!is_var(p2))
			before = get_smallint(p2);

		if (!is_var(p3))
			len = get_smallint(p3);

		if (!is_var(p4))
			after = get_smallint(p4);

		if (is_var(p2) && is_integer(p3) && is_integer(p4))
			before = len_p1 - after - len;

		if (is_var(p3) && is_integer(p2) && is_integer(p4))
			len = len_p1 - before - after;
	} else {
		before = q->st.v1;
		len = q->st.v2;
	}

	if (len > (len_p1 - before)) {
		before++;
		len = 0;
	}

	if (before > len_p1) {
		drop_choice(q);
		return false;
	}

	for (size_t i = before; i <= len_p1; i++) {
		for (size_t j = len; j <= (len_p1 - i); j++) {
			q->st.v1 = i;
			q->st.v2 = j + 1;
			CHECKED(push_choice(q));
			cell tmp;
			size_t before = i;
			make_int(&tmp, before);

			cell *c2 = shared ? deref(q, p2, p2_ctx) : p2;
			pl_ctx c2_ctx = shared ? q->latest_ctx : p2_ctx;

			if (!unify(q, c2, c2_ctx, &tmp, q->st.cur_ctx)) {
				retry_choice(q);
				continue;
			}

			size_t len = j;
			make_int(&tmp, len);
			cell *c3 = shared ? deref(q, p3, p3_ctx) : p3;
			pl_ctx c3_ctx = shared ? q->latest_ctx : p3_ctx;

			if (!unify(q, c3, c3_ctx, &tmp, q->st.cur_ctx)) {
				retry_choice(q);
				continue;
			}

			size_t after = (len_p1 - before) - len;
			make_int(&tmp, after);
			cell *c4 = shared ? deref(q, p4, p4_ctx) : p4;
			pl_ctx c4_ctx = shared ? q->latest_ctx : p4_ctx;

			if (!unify(q, c4, c4_ctx, &tmp, q->st.cur_ctx)) {
				retry_choice(q);
				continue;
			}

			size_t ipos = bytes ? i : offset_at_pos(C_STR(q, p1), C_STRLEN(q, p1), i);
			size_t jpos = bytes ? i + j : offset_at_pos(C_STR(q, p1), C_STRLEN(q, p1), i + j);

			CHECKED(make_slice(q, &tmp, p1, ipos, jpos - ipos));
			cell *c5 = shared ? deref(q, p5, p5_ctx) : p5;
			pl_ctx c5_ctx = shared ? q->latest_ctx : p5_ctx;

			const size_t tmp_len = C_STRLEN(q, &tmp);

			if (sub ? (tmp_len == sub_len) && !memcmp(C_STR(q, &tmp), sub, sub_len)
				: is_atom(c5) && !CMP_STRING_TO_CSTRN(q, c5, C_STR(q, &tmp), tmp_len)) {
				unshare_cell(&tmp);

				if (fixed) {
					drop_choice(q);
					drop_choice(q);
				}

				return true;
			}

			if (of_string && (ipos == jpos))
				make_atom(&tmp, g_nil_s);

			if (!unify(q, c5, c5_ctx, &tmp, q->st.cur_ctx)) {
				unshare_cell(&tmp);
				retry_choice(q);
				continue;
			}

			unshare_cell(&tmp);

			if (fixed) {
				drop_choice(q);
				drop_choice(q);
			}

			return true;
		}

		len = 0;
	}

	drop_choice(q);
	return false;
}

static bool bif_iso_sub_string_5(query *q)
{
	return do_sub_string_5(q, true, NULL, 0);
}

static bool bif_iso_sub_atom_5(query *q)
{
	GET_FIRST_ARG(p1,iso_atom);
	GET_NEXT_ARG(p2,integer_or_var);		// before
	GET_NEXT_ARG(p3,integer_or_var);		// len
	GET_NEXT_ARG(p4,integer_or_var);		// after
	GET_NEXT_ARG(p5,iso_atom_or_var);

	return do_sub_string_5(q, false, NULL, 0);
}

// A piece of a split: for string_concat/3 a string, [] if empty; for atom_concat/3 a slice of p3, '' if empty.

static bool make_concat_piece(query *q, cell *d, cell *p3, const char *s3, size_t off, size_t n, bool strings)
{
	if (!strings)
		return make_slice(q, d, p3, off, n);

	if (n)
		return make_stringn(d, s3+off, n);

	make_atom(d, g_nil_s);
	return true;
}

// Both pieces unbound: each split on backtracking, v1 holding where the next one starts. The choice goes in before the
// bindings, so a retry finds both pieces unbound again and binds them by unify(), attribute hooks and all.

static bool do_concat_split(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx, cell *p3, const char *s3, size_t len3, bool strings)
{
	bool same = is_same_var(p1, p1_ctx, p2, p2_ctx);
	size_t off = q->retry ? q->st.v1 : 0;
	cell tmp;

	if (same) {
		if ((len3 & 1) || memcmp(s3, s3+len3/2, len3/2))
			return false;

		off = len3/2;
	} else if (off < len3) {
		const char *next = s3 + off;
		get_char_utf8_to(&next, s3 + len3);
		q->st.v1 = next - s3;
		CHECKED(push_choice(q));
	}

	CHECKED(make_concat_piece(q, &tmp, p3, s3, 0, off, strings));
	bool ok = unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);

	if (!ok || same)
		return ok;

	CHECKED(make_concat_piece(q, &tmp, p3, s3, off, len3-off, strings));
	ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);

	return ok;
}

static bool bif_iso_atom_concat_3(query *q)
{
	GET_FIRST_ARG(p1,iso_atom_or_var);
	GET_NEXT_ARG(p2,iso_atom_or_var);
	GET_NEXT_ARG(p3,iso_atom_or_var);

	if (is_var(p1) && is_var(p2)) {
		if (is_var(p3))
			return throw_error(q, p3, p3_ctx, "instantiation_error", "atom");

		return do_concat_split(q, p1, p1_ctx, p2, p2_ctx, p3, C_STR(q, p3), C_STRLEN(q, p3), false);
	}

	if (is_var(p3)) {
		if (!is_atom(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		if (!is_atom(p2))
			return throw_error(q, p2, p2_ctx, "type_error", "atom");

		SB(pr);
		SB_strcatn(pr, C_STR(q, p1), C_STRLEN(q, p1));
		SB_strcatn(pr, C_STR(q, p2), C_STRLEN(q, p2));
		cell tmp;
		make_cstringn(&tmp, SB_cstr(pr), SB_strlen(pr));
		SB_free(pr);
		bool ok = unify(q, p3, p3_ctx, &tmp, q->st.cur_ctx);
		unshare_cell(&tmp);
		return ok;
	}

	if (is_var(p1)) {
		size_t len2 = C_STRLEN(q, p2), len3 = C_STRLEN(q, p3);
		const char *s2 = C_STR(q, p2), *s3 = C_STR(q, p3);

		if (len2 > len3)
			return false;

		if (memcmp(s3+(len3-len2), s2, len2))
			return false;

		cell tmp;
		CHECKED(make_slice(q, &tmp, p3, 0, len3-len2));
		bool ok = unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
		unshare_cell(&tmp);
		return ok;
	}

	if (is_var(p2)) {
		size_t len1 = C_STRLEN(q, p1), len3 = C_STRLEN(q, p3);
		const char *s1 = C_STR(q, p1), *s3 = C_STR(q, p3);

		if (len1 > len3)
			return false;

		if (memcmp(s3, s1, len1))
			return false;

		cell tmp;
		CHECKED(make_slice(q, &tmp, p3, len1, len3-len1));
		bool ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
		unshare_cell(&tmp);
		return ok;
	}

	size_t len1 = C_STRLEN(q, p1), len2 = C_STRLEN(q, p2), len3 = C_STRLEN(q, p3);
	const char *s1 = C_STR(q, p1), *s2 = C_STR(q, p2), *s3 = C_STR(q, p3);

	if ((len1 + len2) != len3)
		return false;

	if (memcmp(s3, s1, len1))
		return false;

	if (memcmp(s3+len1, s2, len2))
		return false;

	return true;
}

static bool bif_iso_atom_length_2(query *q)
{
	GET_FIRST_ARG(p1,iso_atom);
	GET_NEXT_ARG(p2,integer_or_var);	// a bigint is too long, so fails as in SWI and Scryer

	if (is_negative(p2))
		return throw_error(q, p2, p2_ctx, "domain_error", "not_less_than_zero");

	size_t len = substrlen_utf8(C_STR(q, p1), C_STRLEN(q, p1));
	cell tmp;
	make_int(&tmp, len);
	bool ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

static void compare_and_zero(uint64_t v1, uint64_t *v2, uint64_t *v)
{
	if (v1 != *v2) {
		*v2 = v1;
		*v = 0;
	}
}

#define MASK_FINAL 0x0000FFFFFFFFFFFF // Final 48 bits

void uuid_gen(prolog *pl, uuid *u)
{
	prolog_lock(pl);

	if (!pl->seed)
		pl->seed = (uint64_t)time(0) & MASK_FINAL;

	uint64_t now = wall_time_in_usec();
	compare_and_zero(now, &pl->s_last, &pl->s_cnt);
	u->u1 = now;
	u->u2 = pl->s_cnt++;
	u->u2 <<= 48;
	u->u2 |= pl->seed;
	prolog_unlock(pl);
}

char *uuid_to_buf(const uuid *u, char *buf, size_t buflen)
{
	snprintf(buf, buflen, "%016"PRIx64"-%04"PRIx64"-%012"PRIx64"",
		 u->u1,
		 (u->u2 >> 48),
		 (u->u2 & MASK_FINAL));

	return buf;
}

int uuid_from_buf(const char *s, uuid *u)
{
	if (!s) {
		uuid tmp = {0};
		*u = tmp;
		return 0;
	}

	uint64_t p1 = 0, p2 = 0, p3 = 0;
	char sep1, sep2;	// read, not skipped with %*c, which Cosmopolitan's sscanf() fails

	if (sscanf(s, "%"PRIx64"%c%"PRIx64"%c%"PRIx64"", &p1, &sep1, &p2, &sep2, &p3) != 5) {
		uuid tmp = {0};
		*u = tmp;
		return 0;
	}

	u->u1 = p1;
	u->u2 = p2 << 48;
	u->u2 |= p3 & MASK_FINAL;
	return 1;
}

static bool bif_iso_arg_3(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,any);

	if (!is_structure(p2))
			return throw_error(q, p2, p2_ctx, "type_error", "compound");

	if (is_negative(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "not_less_than_zero");

	if (is_bigint(p1) || !get_smallint(p1) || (get_smallint(p1) > (pl_int)get_arity(p2)))
		return false;

	unsigned arg_nbr = get_smalluint(p1);

	if (is_list(p2)) {
		PROLOG_LIST_HANDLER(p2);
		cell *c = PROLOG_LIST_HEAD(p2);
		c = deref(q, c, p2_ctx);
		pl_ctx c_ctx = q->latest_ctx;

		if (arg_nbr == 1)
			return unify(q, c, c_ctx, p3, p3_ctx);

		p2 = PROLOG_LIST_TAIL(p2);
		p2 = deref(q, p2, p2_ctx);
		p2_ctx = q->latest_ctx;
		return unify(q, p2, p2_ctx, p3, p3_ctx);
	}

	p2 = p2 + 1;

	for (unsigned i = 1; i <= arg_nbr; i++) {
		if (i == arg_nbr) {
			cell *c = deref(q, p2, p2_ctx);
			pl_ctx c_ctx = q->latest_ctx;
			return unify(q, p3, p3_ctx, c, c_ctx);
		}

		p2 += p2->num_cells;
	}

	return true;
}

static bool bif_iso_univ_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,list_or_nil_or_var);

	if (is_var(p1) && is_var(p2))
		return throw_error(q, p1, p1_ctx, "instantiation_error", "not_sufficiently_instantiated");

	if (is_var(p1) && is_nil(p2))
		return throw_error(q, p2, p2_ctx, "domain_error", "non_empty_list");

	// This checks for a valid list (it allows for partial but acyclic lists)...

	bool is_partial = false;

	if (is_iso_list(p2) && !check_list(q, p2, p2_ctx, &is_partial, NULL) && !is_partial)
		return throw_error(q, p2, p2_ctx, "type_error", "list");

	if (is_string(p1)) {
		cell tmp;
		make_atom(&tmp, g_dot_s);
		allocate_list(q, &tmp);
		PROLOG_LIST_HANDLER(p1);
		cell *h = PROLOG_LIST_HEAD(p1);
		append_list(q, h);
		cell *t = PROLOG_LIST_TAIL(p1);
		append_list(q, t);
		cell *l = end_list(q);
		CHECKED(l);
		return unify(q, p2, p2_ctx, l, p1_ctx);
	}

	if (is_var(p2)) {
		// A big compound argument goes in as a new variable bound to it, as copying cost its size.
		int var_num = (p1->num_cells < (get_arity(p1) + SHARE_ARG_CELLS)) ? 0 : bind_args_to_vars(q, p1, p1_ctx);
		CHECKED(var_num >= 0);
		cell tmp2 = *p1;
		tmp2.num_cells = 1;
		CLR_OP(&tmp2);
		set_arity(&tmp2, 0);
		CHECKED(allocate_list(q, &tmp2));
		unsigned arity = get_arity(p1);
		p1++;

		while (arity--) {
			cell r;

			if (is_shared_arg(p1))
				make_ref(&r, var_num++, q->st.cur_ctx);

			CHECKED(append_list(q, is_shared_arg(p1) ? &r : p1));
			p1 += p1->num_cells;
		}

		cell *l = end_list(q);
		CHECKED(l);
		return unify(q, p2, p2_ctx, l, p1_ctx);
	}

	if (is_var(p1)) {
		cell *p22 = p2;
		if (is_iso_list(p2)) p22++;
		p22 = deref(q, p22, p2_ctx);

		if (is_var(p22))
			return throw_error(q, p2, p2_ctx, "instantiation_error", "not_sufficiently_instantiated");

		// A compound argument goes in as its variable, or a big one written in the list as a new variable bound to it,
		// as copying cost its size. The name stays a copy, as an error shows it.

		cell *tmp;
		CHECKED(init_tmp_heap(q));
		uint32_t arity = 0;
		cell *save_p2 = p2;
		cell *l = p2;
		pl_ctx l_ctx = p2_ctx;
		PROLOG_LIST_HANDLER(l);

		while (is_list(l)) {
			cell *h0 = PROLOG_LIST_HEAD(l);
			cell *h = deref(q, h0, l_ctx);
			pl_ctx h_ctx = q->latest_ctx;
			cell *tmp;

			if (!arity || (h->num_cells == 1) || (!is_var(h0) && !is_shared_arg(h))) {
				tmp = append_to_tmp(q, h, h_ctx);
			} else if (is_var(h0)) {
				if ((tmp = alloc_tmp(q, 1)))
					copy_cells_by_ref(tmp, h0, l_ctx, 1);
			} else {
				int var_num = create_vars(q, 1);
				CHECKED(var_num >= 0);
				make_indirect(&get_slot(q, GET_CURR_FRAME(), var_num)->c, h, h_ctx);

				if ((tmp = alloc_tmp(q, 1)))
					make_ref(tmp, var_num, q->st.cur_ctx);
			}

			CHECKED(tmp);

			if (is_cstring(tmp) && is_string(save_p2))
				convert_to_literal(q->st.m, tmp);

			l = PROLOG_LIST_TAIL(l);
			l = deref(q, l, l_ctx);
			l_ctx = q->latest_ctx;
			arity++;
		}

		if (is_var(l))
			return throw_error(q, p2, p2_ctx, "instantiation_error", "list");

		if (!is_nil(l))
			return throw_error(q, save_p2, p2_ctx, "type_error", "list");

		arity--;
		cell *tmp2 = get_tmp_heap(q, 0);
		pl_idx num_cells = tmp_heap_used(q);

		if (is_cstring(tmp2) && !is_string(save_p2) && arity) {	// only a functor's name is interned: T =.. [A] leaves A text
			// convert_to_literal() reads the text out and rewrites the
			// cell in place as an interned atom, clearing FLAG_MANAGED
			// - after which the cell no longer looks managed and
			// nothing can ever release this reference. Hold the blob
			// across the conversion, then hand it straight back.

			cell save = *tmp2;
			share_cell(tmp2);
			convert_to_literal(q->st.m, tmp2);
			unshare_cell(&save);
		}

		if (!is_interned(tmp2) && arity)
			return throw_error(q, tmp2, q->st.cur_ctx, "type_error", "atom");

		if (get_arity(tmp2) && arity)
			return throw_error(q, tmp2, q->st.cur_ctx, "type_error", "atom");

		if (get_arity(tmp2))
			return throw_error(q, tmp2, q->st.cur_ctx, "type_error", "atomic");

		CHECKED(tmp = alloc_heap(q, num_cells));
		dup_cells(tmp, tmp2, num_cells);
		tmp->num_cells = num_cells;
		set_arity(tmp, arity);
		bool found = false;

		if (is_callable(tmp) && is_interned(tmp)) {	// bif_ptr shares a text atom's characters
			tmp->flags = 0;							// the name's own: a builtin atom's mark isn't its arity-N namesake's
			if ((tmp->bif_ptr = get_builtin_term(q->st.m, tmp, &found, NULL)), found) {
				if (tmp->bif_ptr->evaluable)
					tmp->flags |= FLAG_INTERNED_EVALUABLE;
				else
					tmp->flags |= FLAG_INTERNED_BUILTIN;
			}
		}

		unsigned specifier;

		if (search_op(q->st.m, C_STR(q, tmp), &specifier, arity == 1)) {
			if ((arity == 2) && IS_INFIX(specifier))
				SET_OP(tmp, specifier);
			else if ((arity == 1) && IS_POSTFIX(specifier))
				SET_OP(tmp, specifier);
			else if ((arity == 1) && IS_PREFIX(specifier))
				SET_OP(tmp, specifier);
		}

		return unify(q, p1, p1_ctx, tmp, q->st.cur_ctx);
	}

	// Atomic / functor head of Term =.. List. Same cstring pitfall as
	// functor/3: clearing FLAG_CSTR_BLOB on a managed atom turns the
	// strbuf pointer into bogus character data.
	cell tmp;

	if (is_string(p1)) {
		make_atom(&tmp, g_dot_s);
	} else if (is_cstring(p1) && !get_arity(p1)) {
		pl_idx off = intern_text(q->pl, p1);
		CHECKED(off != ERR_IDX);
		make_atom(&tmp, off);
	} else if (is_interned(p1)) {
		tmp = *p1;
		tmp.num_cells = 1;
		tmp.flags = 0;

		if (is_builtin(p1)) {
			tmp.flags &= ~FLAG_INTERNED_BUILTIN;
			tmp.bif_ptr = NULL;
		}

		CLR_OP(&tmp);
		set_arity(&tmp, 0);
	} else {
		tmp = *p1;							// a number, blob or stream, its flags kept, as for functor/3
	}

	allocate_list(q, &tmp);
	unsigned arity = get_arity(p1);
	p1++;

	while (arity--) {
		append_list(q, p1);
		p1 += p1->num_cells;
	}

	cell *l = end_list(q);
	CHECKED(l);
	return unify(q, p2, p2_ctx, l, p1_ctx);
}

// The collected variables from the from'th on, as a list on the tmp heap.

static cell *collected_vars_list(query *q, unsigned from)
{
	const unsigned cnt = q->tab_idx - from;
	if (!init_tmp_heap(q)) return NULL;
	cell *tmp = alloc_tmp(q, (cnt*2)+1);
	if (!tmp) return NULL;

	if (cnt) {
		unsigned idx = 0;

		for (unsigned i = from, done = 0; i < q->tab_idx; i++) {
			make_atom(tmp+idx, g_dot_s);
			set_arity(&tmp[idx], 2);
			tmp[idx].num_cells = ((cnt-done)*2)+1;
			idx++;
			make_ref(tmp+idx, q->tabs[i].var_num, q->tabs[i].ctx);

			if (q->tabs[i].is_anon)
				tmp[idx].flags |= FLAG_VAR_ANON;

			idx++;
			done++;
		}

		make_atom(tmp+idx++, g_nil_s);
		set_arity(&tmp[0], 2);
		tmp[0].num_cells = idx;
	} else
		make_atom(tmp, g_nil_s);

	return tmp;
}

static cell *do_term_variables(query *q, cell *p1, pl_ctx p1_ctx)
{
	frame *f = GET_CURR_FRAME();
	q->varno = f->actual_slots;
	collect_vars(q, p1, p1_ctx);
	return collected_vars_list(q, 0);
}

static bool bif_iso_term_variables_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,iso_list_or_nil_or_var);

	// This checks for a valid list (it allows for partial but acyclic lists)...

	bool is_partial = false;

	if (is_iso_list(p2) && !check_list(q, p2, p2_ctx, &is_partial, NULL) && !is_partial)
		return throw_error(q, p2, p2_ctx, "type_error", "list");

	if (!is_var(p1) && (!is_compound(p1) || is_ground(p1)))
		return unify(q, p2, p2_ctx, make_nil(), q->st.cur_ctx);

	cell *tmp = do_term_variables(q, p1, p1_ctx);
	CHECKED(tmp);
	cell *tmp2 = alloc_heap(q, tmp->num_cells);
	CHECKED(tmp2);
	dup_cells(tmp2, tmp, tmp->num_cells);
	return unify(q, p2, p2_ctx, tmp2, q->st.cur_ctx);
}

// '$free_variable_set'(+Template^Goal, -Goal, -Vars): Goal loses its ^ prefix, Vars are its variables not in that prefix.

static bool bif_sys_free_variable_set_3(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,any);
	collect_vars_begin(q);

	while (is_compound(p1) && is_named(p1, g_caret_s) && (get_arity(p1) == 2)) {
		cell *c = p1 + 1;
		cell *v = deref(q, c, p1_ctx);
		collect_vars_add(q, v, q->latest_ctx);
		p1 = deref(q, c + c->num_cells, p1_ctx);
		p1_ctx = q->latest_ctx;
	}

	const unsigned from = q->tab_idx;
	collect_vars_add(q, p1, p1_ctx);
	collect_vars_end(q);
	cell *tmp = collected_vars_list(q, from);
	CHECKED(tmp);
	cell *tmp2 = alloc_heap(q, tmp->num_cells);
	CHECKED(tmp2);
	dup_cells(tmp2, tmp, tmp->num_cells);

	if (!unify(q, p2, p2_ctx, p1, p1_ctx))
		return false;

	return unify(q, p3, p3_ctx, tmp2, q->st.cur_ctx);
}

static cell *do_term_singletons(query *q, cell *p1, pl_ctx p1_ctx)
{
	frame *f = GET_CURR_FRAME();
	q->varno = f->actual_slots;
	collect_vars(q, p1, p1_ctx);
	const unsigned cnt = q->tab_idx;
	unsigned cnt2 = 0;

	for (unsigned i = 0; i < cnt; i++) {
		if (q->tabs[i].cnt != 1)
			continue;

		cnt2++;
	}

	if (!init_tmp_heap(q)) return NULL;
	cell *tmp = alloc_tmp(q, (cnt2*2)+1);
	if (!tmp) return NULL;

	if (cnt2) {
		unsigned idx = 0;

		for (unsigned i = 0, done = 0; i < cnt; i++) {
			if (q->tabs[i].cnt != 1)
				continue;

			make_atom(tmp+idx, g_dot_s);
			set_arity(&tmp[idx], 2);
			tmp[idx].num_cells = ((cnt2-done)*2)+1;
			idx++;
			make_ref(tmp+idx, q->tabs[i].var_num, q->tabs[i].ctx);
			idx++;
			done++;
		}

		make_atom(tmp+idx++, g_nil_s);
		set_arity(&tmp[0], 2);
		tmp[0].num_cells = idx;
	} else
		make_atom(tmp, g_nil_s);

	return tmp;		// returns on tmp_heap
}

static bool bif_term_singletons_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,iso_list_or_nil_or_var);

	// This checks for a valid list (it allows for partial but acyclic lists)...

	bool is_partial = false;

	if (is_iso_list(p2) && !check_list(q, p2, p2_ctx, &is_partial, NULL) && !is_partial)
		return throw_error(q, p2, p2_ctx, "type_error", "list");

	if (!is_var(p1) && (is_atom(p1) || is_number(p1)))
		return unify(q, p2, p2_ctx, make_nil(), q->st.cur_ctx);

	cell *tmp = do_term_singletons(q, p1, p1_ctx);
	CHECKED(tmp);
	cell *tmp2 = alloc_heap(q, tmp->num_cells);
	CHECKED(tmp2);
	dup_cells(tmp2, tmp, tmp->num_cells);
	return unify(q, p2, p2_ctx, tmp2, q->st.cur_ctx);
}

static bool do_copy_term(query *q, bool copy_attrs)
{
	GET_FIRST_RAW_ARG(p1r,any);
	GET_NEXT_RAW_ARG(p2r,any);
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);

	if (is_atomic(p1) || (is_atomic(p2) && !is_var(p1)))
		return unify(q, p1, p1_ctx, p2, p2_ctx);

	cell *tmp;

	// A variable copied into a variable is that variable: the one Copy ends at, not a bound one on its way there

	if (is_var(p1r) && is_var(p2))
		tmp = copy_term_to_heap_with_replacement(q, p1, p1_ctx, copy_attrs, p1r, p1r_ctx, p2, p2_ctx);
	else
		tmp = copy_term_to_heap(q, p1, p1_ctx, copy_attrs);

	CHECKED(tmp);

	// Reget as slots may have reallocated if copy_attrs=true...

	GET_FIRST_ARG(p1x,any);
	GET_NEXT_ARG(p2x,any);

	// The copy's variables carry their frames: read as this one's, a lone variable named the running clause's slot

	cell *c = deref(q, tmp, q->st.cur_ctx);
	pl_ctx c_ctx = q->latest_ctx;
	return unify(q, p2x, p2x_ctx, c, c_ctx);
}

static bool bif_iso_copy_term_2(query *q)
{
	return do_copy_term(q, false);
}

static bool bif_duplicate_term_2(query *q)
{
	return do_copy_term(q, true);
}

static bool bif_copy_term_nat_2(query *q)
{
	return do_copy_term(q, false);
}

static bool bif_sys_clone_term_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);

	if (is_atomic(p1) || is_atomic(p2))
		return unify(q, p1, p1_ctx, p2, p2_ctx);

	cell *tmp = clone_term_to_heap(q, p1, p1_ctx);
	CHECKED(tmp);
	return unify(q, p2, p2_ctx, tmp, q->st.cur_ctx);
}

static bool bif_iso_functor_3(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);

	if (is_var(p1)) {
		GET_NEXT_ARG(p3,any);

		if (!is_iso_atomic(p2))
			return throw_error(q, p2, p2_ctx, "type_error", "atomic");

		if (!is_integer(p3))
			return throw_error(q, p3, p3_ctx, "type_error", "integer");

		if (is_negative(p3))
			return throw_error(q, p3, p3_ctx, "domain_error", "not_less_than_zero");

		if (is_bigint(p3) || (get_smallint(p3) >= MAX_ARITY))		// with its functor, its cells would overflow
			return throw_error(q, p3, p3_ctx, "resource_error", "memory");

		if (!is_atom(p2) && is_positive(p3))
			return throw_error(q, p2, p2_ctx, "type_error", "atom");

		uint32_t arity = (uint32_t)get_smallint(p3);

		if (!arity)
			return unify(q, p1, p1_ctx, p2, p2_ctx);

		int var_num = create_vars(q, arity);
		CHECKED(var_num != -1);
		GET_FIRST_ARG(p1,any);
		GET_NEXT_ARG(p2,any);
		cell *tmp = alloc_heap(q, 1+arity);
		CHECKED(tmp);
		*tmp = (cell){0};
		tmp[0].tag = TAG_INTERNED;
		set_arity(&tmp[0], arity);
		tmp[0].num_cells = 1 + arity;

		if (!is_interned(p2)) {
			tmp[0].val_off = intern_text(q->pl, p2);

#if 1
			if (tmp[0].val_off == ERR_IDX) {
				q->oom = true;
				return false;
			}
#endif

			CHECKED(tmp[0].val_off != ERR_IDX);
		} else
			tmp[0].val_off = p2->val_off;

		for (unsigned i = 1; i <= arity; i++) {
			memset(tmp+i, 0, sizeof(cell));
			tmp[i].tag = TAG_VAR;
			tmp[i].num_cells = 1;
			tmp[i].var_num = var_num++;
			tmp[i].val_ctx = q->st.cur_ctx;
			tmp[i].flags = FLAG_VAR_REF | FLAG_VAR_ANON;
		}

		bool status;

		if (!call_check(q, tmp, &status, false))
			return status;

		return unify(q, p1, p1_ctx, tmp, q->st.cur_ctx);
	}

	// Return the atomic functor. Long cstring atoms are managed blobs;
	// clearing flags (as for interned atoms) makes C_STR read the
	// strbuf pointer bits as characters. Intern so the result is a
	// stable atom. ISO strings are the '.'/2 functor.
	cell tmp;

	if (is_string(p1)) {
		make_atom(&tmp, g_dot_s);
	} else if (is_cstring(p1)) {
		pl_idx off = intern_text(q->pl, p1);
		CHECKED(off != ERR_IDX);
		make_atom(&tmp, off);
	} else if (is_interned(p1)) {
		tmp = *p1;
		tmp.num_cells = 1;
		tmp.flags = 0;
		CLR_OP(&tmp);
		set_arity(&tmp, 0);
	} else {
		// A number, blob or stream is its own functor, flags and all: cleared, a bigint read as its pointer's bits.

		tmp = *p1;
	}

	if (!unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx))
		return false;

	GET_NEXT_ARG(p3,any);
	make_uint(&tmp, get_arity(p1));
	return unify(q, p3, p3_ctx, &tmp, q->st.cur_ctx);
}

// The key of Name/Arity, interned, since a name built at run time can be a cstring atom.

cell pi_key(query *q, cell *pn, unsigned arity)
{
	cell tmp = (cell){0};
	tmp.tag = TAG_INTERNED;
	tmp.val_off = intern_text(q->pl, pn);
	set_arity(&tmp, arity);
	return tmp;
}

// The name and arity of an indicator, deref'd, each checked and named in its error, with dcg as N/(A+2). *name is
// left NULL for a bigint or an arity past MAX_PROCEDURE_ARITY, which no procedure has, for the caller to raise or fail on.

bool check_name_arity(query *q, cell *pn, pl_ctx pn_ctx, cell *pa, pl_ctx pa_ctx, bool dcg, cell **name, unsigned *arity)
{
	*name = NULL;

	if (is_var(pn))
		return throw_error(q, pn, pn_ctx, "instantiation_error", "not_sufficiently_instantiated");

	if (is_var(pa))
		return throw_error(q, pa, pa_ctx, "instantiation_error", "not_sufficiently_instantiated");

	if (!is_atom(pn))
		return throw_error(q, pn, pn_ctx, "type_error", "atom");

	if (!is_integer(pa))
		return throw_error(q, pa, pa_ctx, "type_error", "integer");

	if (is_negative(pa))
		return throw_error(q, pa, pa_ctx, "domain_error", "not_less_than_zero");

	if (is_bigint(pa) || ((get_smallint(pa) + (dcg ? 2 : 0)) > MAX_PROCEDURE_ARITY))
		return true;

	*name = pn;
	*arity = get_smallint(pa) + (dcg ? 2 : 0);
	return true;
}

// The name and arity of N/A or N//A, as check_name_arity() gives them.

static bool pi_name_arity(query *q, cell *p1, pl_ctx p1_ctx, cell **name, unsigned *arity)
{
	const bool dcg = is_compound(p1) && (get_arity(p1) == 2) && !CMP_STRING_TO_CSTR(q, p1, "//");
	*name = NULL;

	if (!is_compound(p1) || (get_arity(p1) != 2) || (!is_named(p1, g_slash_s) && !dcg))
		return throw_error(q, p1, p1_ctx, "type_error", "predicate_indicator");

	cell *pn = deref(q, p1 + 1, p1_ctx);
	pl_ctx pn_ctx = q->latest_ctx;
	cell *pa = deref(q, p1 + 1 + p1[1].num_cells, p1_ctx);
	pl_ctx pa_ctx = q->latest_ctx;
	return check_name_arity(q, pn, pn_ctx, pa, pa_ctx, dcg, name, arity);
}

// Whether N/A, N//A or M:PI is a predicate or builtin. Each part is now checked and named in its error, where an
// unbound one was a type error naming the whole indicator, a negative or bigint arity was misread, and a module was
// looked for inside the name atom.

static bool bif_iso_current_rule_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	module *m = running_module(q);

	if (is_var(p1))
		return throw_error(q, p1, p1_ctx, "instantiation_error", "not_sufficiently_instantiated");

	if (is_compound(p1) && is_named(p1, g_colon_s) && (get_arity(p1) == 2)) {
		cell *pm = deref(q, p1 + 1, p1_ctx);
		pl_ctx pm_ctx = q->latest_ctx;

		if (is_var(pm))
			return throw_error(q, pm, pm_ctx, "instantiation_error", "not_sufficiently_instantiated");

		if (!is_atom(pm))
			return throw_error(q, pm, pm_ctx, "type_error", "atom");

		if (!(m = find_module_of(q->pl, pm)))
			return false;

		p1 = deref(q, p1 + 1 + p1[1].num_cells, p1_ctx);
		p1_ctx = q->latest_ctx;
	}

	cell *pn;
	unsigned arity;
	bool ok = pi_name_arity(q, p1, p1_ctx, &pn, &arity);

	if (!ok || q->did_throw || !pn)
		return ok && pn;

	cell key = pi_key(q, pn, arity);
	predicate *pr = search_predicate(m, &key);

	if (pr)
		return !is_dcg_guard(pr);

	bool found = false;
	get_builtin_by_atom(q->pl, key.val_off, arity, &found, NULL);
	return found;
}

// No iterator is kept between calls, as a cut would lose it: a retry finds its place again after the last key given.

static bool search_functor(query *q, module *m, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx)
{
	pl_idx last_off = 0;
	unsigned last_arity = 0;
	sliter *iter;

	if (!q->retry) {
		iter = sl_first(m->index);
	} else {
		last_off = (pl_idx)q->st.uv1;
		last_arity = (unsigned)q->st.uv2;
		cell last = (cell){0};
		last.tag = TAG_INTERNED;
		last.num_cells = 1;
		last.val_off = last_off;
		set_arity(&last, last_arity);
		iter = sl_find_key(m->index, &last);
	}

	predicate *pr = NULL;

	while (sl_next(iter, (void*)&pr)) {
		if (q->retry && (pr->key.val_off == last_off) && (get_arity(&pr->key) == last_arity))
			continue;

		const char *src = C_STR(q, &pr->key);

		if (src[0] == '$')
			continue;

		if (pr->is_abolished || pr->is_builtin)
			continue;

		// Every module declares these hooks, so as in SWI they don't
		// count until they have clauses.

		if (!pr->cnt && (get_arity(&pr->key) == 2)
			&& (!strcmp(src, "term_expansion") || !strcmp(src, "goal_expansion")))
			continue;

		cell tmpn, tmpa;
		make_atom(&tmpn, pr->key.val_off);
		make_int(&tmpa, get_arity(&pr->key));

		// The choice remembers this key, for a retry to carry on after it.

		q->st.uv1 = pr->key.val_off;
		q->st.uv2 = get_arity(&pr->key);
		CHECKED(push_choice(q), sl_done(iter));

		// Deref again between the two: a shared variable, as in N/N, is
		// bound by the name unify and the arity unify has to see that.

		if (unify(q, p1, p1_ctx, &tmpn, q->st.cur_ctx)) {
			cell *c2 = deref(q, p2, p2_ctx);
			pl_ctx c2_ctx = q->latest_ctx;

			if (unify(q, c2, c2_ctx, &tmpa, q->st.cur_ctx)) {
				sl_done(iter);
				return true;
			}
		}

		undo_me(q);
		drop_choice(q);
	}

	sl_done(iter);
	return false;
}

static bool bif_iso_current_predicate_1(query *q)
{
	GET_FIRST_ARG(p_pi,any);
	module *m = running_module(q);		// M:PI looks in M, but the caller stays in its own

	if ((get_arity(p_pi) == 2) && !CMP_STRING_TO_CSTR(q, p_pi, ":")) {
		cell *cm = deref(q, p_pi+1, p_pi_ctx);

		if (!is_atom(cm))
			return false;

		module *tmp_m = find_module_of(q->pl, cm);
		if(!tmp_m) return false;

		// A sandbox's code sees only its own sandbox's modules, as for clause/2 (sandbox_db_barred())

		if (q->sandbox && q->st.m->is_sandbox && (!tmp_m->is_sandbox || (tmp_m->sandbox_tag != q->sandbox)))
			return false;

		m = tmp_m;
		p_pi = deref(q, p_pi+2, p_pi_ctx);
		p_pi_ctx = q->latest_ctx;
	}

	if (is_var(p_pi)) {
		cell tmp1, tmp2;
		cell *p1 = &tmp1, *p2 = &tmp2;
		pl_ctx p1_ctx = q->st.cur_ctx;
		pl_ctx p2_ctx = q->st.cur_ctx;
		frame *f = GET_CURR_FRAME();
		unsigned var_num = f->actual_slots;
		make_ref(&tmp1, var_num++, q->st.cur_ctx);
		make_ref(&tmp2, var_num++, q->st.cur_ctx);
		if (create_vars(q, 2) < 0)
			return throw_error(q, p1, p1_ctx, "resource_error", "stack");
		GET_FIRST_ARG(p_pi,any);

		if ((get_arity(p_pi) == 2) && !CMP_STRING_TO_CSTR(q, p_pi, ":")) {
			p_pi = deref(q, p_pi+2, p_pi_ctx);
			p_pi_ctx = q->latest_ctx;
		}

		bool ok = search_functor(q, m, p1, p1_ctx, p2, p2_ctx) ? true : false;
		cell *tmp = alloc_heap(q, 3);
		make_instr(tmp, g_slash_s, NULL, 2, 2);
		tmp[1] = *p1;
		tmp[2] = *p2;
		SET_OP(tmp, OP_YFX);
		return ok && unify(q, p_pi, p_pi_ctx, tmp, q->st.cur_ctx);
	}

	if (get_arity(p_pi) != 2)
		return throw_error(q, p_pi, p_pi_ctx, "type_error", "predicate_indicator");

	if (CMP_STRING_TO_CSTR(q, p_pi, "/"))
		return throw_error(q, p_pi, p_pi_ctx, "type_error", "predicate_indicator");

	cell *p1 = p_pi + 1;
	p1 = deref(q, p1, p_pi_ctx);
	pl_ctx p1_ctx = q->latest_ctx;

	if (!is_atom(p1) && !is_var(p1))
		return throw_error(q, p_pi, p_pi_ctx, "type_error", "predicate_indicator");

	cell *p2 = p_pi + 2;
	p2 = deref(q, p2, p_pi_ctx);
	pl_ctx p2_ctx = q->latest_ctx;

	if ((!is_integer(p2) || is_negative(p2)) && !is_var(p2))
		return throw_error(q, p_pi, p_pi_ctx, "type_error", "predicate_indicator");

	if (is_var(p1) || is_var(p2))
		return search_functor(q, m, p1, p1_ctx, p2, p2_ctx);

	if (is_bigint(p2) || (get_smallint(p2) > MAX_ARITY))
		return false;

	cell tmp = (cell){0};
	tmp.tag = TAG_INTERNED;
	tmp.val_off = intern_text(q->pl, p1);
	set_arity(&tmp, get_smallint(p2));
	predicate *pr;

	if (m == q->pl->user_m)
		pr = search_predicate(m, &tmp);
	else
		pr = find_predicate(m, &tmp);

	if (!pr || is_dcg_guard(pr))
		return false;

	return true;
}

static bool bif_cyclic_term_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	return is_cyclic_term(q, p1, p1_ctx) ? true : false;
}

// '$acyclic_body'(G), '$acyclic_list'(L): raise if walking G's control constructs, or L's nested lists, would never end

static bool bif_sys_acyclic_body_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	return is_cyclic_body(q, p1, p1_ctx) ? throw_error(q, p1, p1_ctx, "representation_error", "cyclic_term") : true;
}

static bool bif_sys_acyclic_list_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	return is_cyclic_list(q, p1, p1_ctx) ? throw_error(q, p1, p1_ctx, "type_error", "list") : true;
}

static bool bif_iso_acyclic_term_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	return is_acyclic_term(q, p1, p1_ctx) ? true : false;
}

static bool bif_sys_current_prolog_flag_2(query *q)
{
	GET_FIRST_ARG(p1,atom);
	GET_NEXT_ARG(p2,any);

	if (!CMP_STRING_TO_CSTR(q, p1, "double_quotes")) {
		cell tmp;

		if (q->st.m->flags.double_quote_atom)
			make_atom(&tmp, new_atom(q->pl, "atom"));
		else if (q->st.m->flags.double_quote_codes)
			make_atom(&tmp, new_atom(q->pl, "codes"));
		else if (q->st.m->flags.double_quote_chars)
			make_atom(&tmp, new_atom(q->pl, "chars"));

		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "answer_write_options")) {
		cell tmp[2];
		make_instr(tmp+0, new_atom(q->pl, "max_depth"), NULL, 1, 1);
		make_uint(tmp+1, q->pl->def_max_depth);
		allocate_list(q, tmp);
		make_instr(tmp+0, new_atom(q->pl, "quoted"), NULL, 1, 1);
		make_atom(tmp+1, q->pl->def_quoted?g_true_s:g_false_s);
		append_list(q, tmp);
		make_instr(tmp+0, new_atom(q->pl, "double_quotes"), NULL, 1, 1);
		make_atom(tmp+1, q->pl->def_double_quotes?g_true_s:g_false_s);
		append_list(q, tmp);
		return unify(q, p2, p2_ctx, end_list(q), q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "char_conversion")) {
		cell tmp;

		if (q->st.m->flags.char_conversion)
			make_atom(&tmp, g_on_s);
		else
			make_atom(&tmp, g_off_s);

		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "verbose")) {
		cell tmp;
		make_atom(&tmp, q->pl->quiet ? g_false_s : g_true_s);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "global_bb")) {
		cell tmp;
		make_atom(&tmp, q->pl->global_bb ? g_true_s : g_false_s);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "gc")) {
		cell tmp;
		make_atom(&tmp, __atomic_load_n(&q->pl->gc, __ATOMIC_RELAXED) ? g_true_s : g_false_s);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "tabling")) {
		cell tmp;
		make_atom(&tmp, q->pl->tabling ? g_true_s : g_false_s);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "toplevel_list_wfs_residual_program")) {
		cell tmp;
		make_atom(&tmp, q->pl->tbl_list_residual ? g_true_s : g_false_s);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "float_representation_concise")) {
		cell tmp;
		make_atom(&tmp, q->pl->float_concise ? g_true_s : g_false_s);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "task_time_slice")) {
		cell tmp;
		make_int(&tmp, __atomic_load_n(&q->pl->task_time_slice, __ATOMIC_RELAXED));
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "stack_limit")) {
		cell tmp;
		make_int(&tmp, stack_limit(q) < NO_STACK_LIMIT ? (pl_int)stack_limit(q) : 0);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "max_table_answer_size")) {
		cell tmp;
		if (q->pl->tbl_max_answer_size)
			make_int(&tmp, q->pl->tbl_max_answer_size);
		else
			make_atom(&tmp, new_atom(q->pl, "infinite"));
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "max_table_subgoal_size")) {
		cell tmp;
		if (q->pl->tbl_max_subgoal_size)
			make_int(&tmp, q->pl->tbl_max_subgoal_size);
		else
			make_atom(&tmp, new_atom(q->pl, "infinite"));
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "max_answers_for_subgoal")) {
		cell tmp;
		if (q->pl->tbl_max_answers_for_subgoal)
			make_int(&tmp, q->pl->tbl_max_answers_for_subgoal);
		else
			make_atom(&tmp, new_atom(q->pl, "infinite"));
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "cpu_count_performance")) {
		cell tmp;
		make_int(&tmp, g_cpu_count_performance);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
#if USE_THREADS
	} else if (!CMP_STRING_TO_CSTR(q, p1, "threads")) {
		cell tmp;
		make_atom(&tmp, g_true_s);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "os_threads")) {
		cell tmp;
		make_int(&tmp, g_max_os_threads ? g_max_os_threads : MAX_ACTUAL_THREADS);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
#else
	} else if (!CMP_STRING_TO_CSTR(q, p1, "threads")) {
		cell tmp;
		make_atom(&tmp, g_false_s);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
#endif
	} else if (!CMP_STRING_TO_CSTR(q, p1, "unix")) {
		cell tmp;
		make_atom(&tmp, host_is_unix() ? g_true_s : g_false_s);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "os")) {
		cell tmp;
		make_atom(&tmp, new_atom(q->pl, host_os()));
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "rationals")) {
		cell tmp;
		make_atom(&tmp, HAS_RATIONALS ? g_true_s : g_false_s);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "occurs_check")) {
		cell tmp;

		if (q->st.m->flags.occurs_check == OCCURS_CHECK_TRUE)
			make_atom(&tmp, g_true_s);
		else if (q->st.m->flags.occurs_check == OCCURS_CHECK_FALSE)
			make_atom(&tmp, g_false_s);
		else
			make_atom(&tmp, new_atom(q->pl, "error"));

		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "encoding")) {
		cell tmp;
		make_atom(&tmp, new_atom(q->pl, "UTF-8"));
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "empty_args")) {
		cell tmp;

		if (q->st.m->flags.empty_args)
			make_atom(&tmp, g_on_s);
		else
			make_atom(&tmp, g_off_s);

		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "strict_iso")) {
		cell tmp;

		if (q->st.m->flags.strict_iso)
			make_atom(&tmp, g_on_s);
		else
			make_atom(&tmp, g_off_s);

		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "debug")) {
		cell tmp;

		if (q->st.m->flags.debug)
			make_atom(&tmp, g_on_s);
		else
			make_atom(&tmp, g_off_s);

		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "character_escapes")) {
		cell tmp;

		if (q->st.m->flags.character_escapes)
			make_atom(&tmp, g_true_s);
		else
			make_atom(&tmp, g_false_s);

		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "dialect")) {
		cell tmp;
		make_atom(&tmp, new_atom(q->pl, "trealla"));
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "integer_rounding_function")) {
		cell tmp;
		make_atom(&tmp, new_atom(q->pl, "toward_zero"));
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "bounded")) {
		cell tmp;
		make_atom(&tmp, g_false_s);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "max_arity")) {
		cell tmp;
		make_atom(&tmp, new_atom(q->pl, "unbounded"));
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "max_procedure_arity")) {
		cell tmp;
		make_int(&tmp, MAX_PROCEDURE_ARITY);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "max_integer")) {
		return false;
	} else if (!CMP_STRING_TO_CSTR(q, p1, "min_integer")) {
		return false;
	} else if (!CMP_STRING_TO_CSTR(q, p1, "version")) {
		unsigned v1 = 0;
		sscanf(g_version, "v%u", &v1);
		cell tmp;
		make_int(&tmp, v1);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "version_data")) {
		unsigned v1 = 0, v2 = 0, v3 = 0;
		sscanf(g_version, "v%u.%u.%u", &v1, &v2, &v3);
		cell *tmp = alloc_heap(q, 5);
		CHECKED(tmp);
		make_atom(&tmp[0], new_atom(q->pl, "trealla"));
		make_int(&tmp[1], v1);
		make_int(&tmp[2], v2);
		make_int(&tmp[3], v3);
		make_atom(&tmp[4], g_nil_s);
		set_arity(&tmp[0], 4);
		tmp[0].num_cells = 5;
		return unify(q, p2, p2_ctx, tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "version_git")) {
		cell tmp;
		make_atom(&tmp, new_atom(q->pl, g_version));
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "compiled_at")) {
		cell tmp;
		make_atom(&tmp, new_atom(q->pl, g_compiled_at));
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "argv")) {
		if (g_avc >= g_ac)
			return unify(q, p2, p2_ctx, make_nil(), q->st.cur_ctx);

		int i = g_avc;
		cell tmp;
		make_string(&tmp, g_av[i++]);
		allocate_list(q, &tmp);

		while (i < g_ac) {
			make_string(&tmp, g_av[i++]);
			append_list(q, &tmp);
		}

		cell *l = end_list_made(q);
		CHECKED(l);
		return unify(q, p2, p2_ctx, l, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "raw_argv")) {
		int i = 0;
		cell tmp;
		make_string(&tmp, g_argv[i++]);
		allocate_list(q, &tmp);

		while (i < g_argvc) {
			make_string(&tmp, g_argv[i++]);
			append_list(q, &tmp);
		}

		cell *l = end_list_made(q);
		CHECKED(l);
		return unify(q, p2, p2_ctx, l, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "unknown")) {
		cell tmp;
		make_atom(&tmp,
			q->st.m->flags.unknown == UNK_ERROR ? new_atom(q->pl, "error") :
			q->st.m->flags.unknown == UNK_WARNING ? new_atom(q->pl, "warning") :
			q->st.m->flags.unknown == UNK_CHANGEABLE ? new_atom(q->pl, "changeable") :
			new_atom(q->pl, "fail"));
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "generate_debug_info")) {
		cell tmp;	// it could be set but not read: a domain_error
		make_atom(&tmp, q->pl->debug_info ? g_true_s : g_false_s);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	}

	return throw_error(q, p1, p1_ctx, "domain_error", "prolog_flag");
}

static bool answer_write_options_error(query *q, cell *c)
{
	cell *tmp = alloc_heap(q, 2+c->num_cells);
	CHECKED(tmp);
	make_instr(tmp, g_plus_s, bif_iso_add_2, 2, 1+c->num_cells);
	make_atom(tmp+1, new_atom(q->pl, "answer_write_options"));
	dup_cells(tmp+2, c, c->num_cells);
	SET_OP(tmp, OP_YFX);
	return throw_error(q, tmp, q->st.cur_ctx, "domain_error", "flag_value");
}

static bool flag_value_error(query *q, cell *p1, cell *p2)
{
	cell *tmp = alloc_heap(q, 2+p2->num_cells);
	CHECKED(tmp);
	make_instr(tmp, g_plus_s, bif_iso_add_2, 2, 1+p2->num_cells);
	dup_cells(tmp+1, p1, 1);
	dup_cells(tmp+2, p2, p2->num_cells);
	SET_OP(tmp, OP_YFX);
	return throw_error(q, tmp, q->st.cur_ctx, "domain_error", "flag_value");
}

static bool set_prolog_flag(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);

	if (!is_atom(p1))
		return throw_error(q, p1, p1_ctx, "type_error", "atom");

	if (has_vars(q, p2, p2_ctx))
		return throw_error(q, p2, p2_ctx, "instantiation_error", "var");

	if (!CMP_STRING_TO_CSTR(q, p1, "double_quotes")) {
		if (!CMP_STRING_TO_CSTR(q, p2, "atom")) {
			q->st.m->flags.double_quote_chars = q->st.m->flags.double_quote_codes = false;
			q->st.m->flags.double_quote_atom = true;
		} else if (!CMP_STRING_TO_CSTR(q, p2, "codes")) {
			q->st.m->flags.double_quote_chars = q->st.m->flags.double_quote_atom = false;
			q->st.m->flags.double_quote_codes = true;
		} else if (!CMP_STRING_TO_CSTR(q, p2, "chars")) {
			q->st.m->flags.double_quote_atom = q->st.m->flags.double_quote_codes = false;
			q->st.m->flags.double_quote_chars = true;
		} else {
			return flag_value_error(q, p1, p2);
		}

		q->st.m->p->flags = q->st.m->flags;
	} else if (!CMP_STRING_TO_CSTR(q, p1, "answer_write_options")) {
		cell *l = p2;
		l = deref(q, l, p2_ctx);
		pl_ctx l_ctx = q->latest_ctx;

		if (!is_list_or_nil(l))
			return answer_write_options_error(q, l);

		PROLOG_LIST_HANDLER(l);

		while (is_iso_list(l)) {
			cell *h = PROLOG_LIST_HEAD(l);
			h = deref(q, h, l_ctx);
			pl_ctx h_ctx = q->latest_ctx;

			if (!is_compound(h))
				return answer_write_options_error(q, h);

			cell *h1 = h + 1;
			h1 = deref(q, h1, h_ctx);

			if (!CMP_STRING_TO_CSTR(q, h, "max_depth") && (get_arity(h) == 1)) {
				if (!is_integer(h1))
					return answer_write_options_error(q, h);

				if (is_negative(h1))
					return answer_write_options_error(q, h);

				// As write_term/2's: a depth past unsigned can't be reached, so no limit, not its low bits
				q->pl->def_max_depth = is_bigint(h1) || (get_smallint(h1) > (pl_int)UINT_MAX) ? 0 : (unsigned)get_smallint(h1);
			} else if (!CMP_STRING_TO_CSTR(q, h, "quoted") && (get_arity(h) == 1)) {
				if (!is_atom(h1))
					return answer_write_options_error(q, h);

				if (!CMP_STRING_TO_CSTR(q, h1, "true") || !CMP_STRING_TO_CSTR(q, h1, "on"))
					q->pl->def_quoted = true;
				else if (!CMP_STRING_TO_CSTR(q, h1, "false") || !CMP_STRING_TO_CSTR(q, h1, "off"))
					q->pl->def_quoted = false;
				else
					return answer_write_options_error(q, h);
			} else if (!CMP_STRING_TO_CSTR(q, h, "double_quotes") && (get_arity(h) == 1)) {
				if (!is_atom(h1))
					return answer_write_options_error(q, h);

				if (!CMP_STRING_TO_CSTR(q, h1, "true") || !CMP_STRING_TO_CSTR(q, h1, "on"))
					q->pl->def_double_quotes = true;
				else if (!CMP_STRING_TO_CSTR(q, h1, "false") || !CMP_STRING_TO_CSTR(q, h1, "off"))
					q->pl->def_double_quotes = false;
				else
					return answer_write_options_error(q, h);
			} else
				return answer_write_options_error(q, h);

			l = PROLOG_LIST_TAIL(l);
			l = deref(q, l, l_ctx);
			l_ctx = q->latest_ctx;
		}
	} else if (!CMP_STRING_TO_CSTR(q, p1, "character_escapes")) {
		if (!CMP_STRING_TO_CSTR(q, p2, "true") || !CMP_STRING_TO_CSTR(q, p2, "on"))
			q->st.m->flags.character_escapes = true;
		else if (!CMP_STRING_TO_CSTR(q, p2, "false") || !CMP_STRING_TO_CSTR(q, p2, "off"))
			q->st.m->flags.character_escapes = false;
		else {
			return flag_value_error(q, p1, p2);
		}
	} else if (!CMP_STRING_TO_CSTR(q, p1, "char_conversion")) {
		if (!CMP_STRING_TO_CSTR(q, p2, "true") || !CMP_STRING_TO_CSTR(q, p2, "on"))
			q->st.m->flags.char_conversion = true;
		else if (!CMP_STRING_TO_CSTR(q, p2, "false") || !CMP_STRING_TO_CSTR(q, p2, "off"))
			q->st.m->flags.char_conversion = false;
		else {
			return flag_value_error(q, p1, p2);
		}
	} else if (!CMP_STRING_TO_CSTR(q, p1, "occurs_check")) {
		if (!CMP_STRING_TO_CSTR(q, p2, "true") || !CMP_STRING_TO_CSTR(q, p2, "on"))
			q->st.m->flags.occurs_check = OCCURS_CHECK_TRUE;
		else if (!CMP_STRING_TO_CSTR(q, p2, "false") || !CMP_STRING_TO_CSTR(q, p2, "off"))
			q->st.m->flags.occurs_check = OCCURS_CHECK_FALSE;
		else if (!CMP_STRING_TO_CSTR(q, p2, "error"))
			q->st.m->flags.occurs_check = OCCURS_CHECK_ERROR;
		else {
			return flag_value_error(q, p1, p2);
		}
	} else if (!CMP_STRING_TO_CSTR(q, p1, "debug")) {
		if (!CMP_STRING_TO_CSTR(q, p2, "true") || !CMP_STRING_TO_CSTR(q, p2, "on"))
			q->st.m->flags.debug = true;
		else if (!CMP_STRING_TO_CSTR(q, p2, "false") || !CMP_STRING_TO_CSTR(q, p2, "off"))
			q->st.m->flags.debug = false;
		else {
			return flag_value_error(q, p1, p2);
		}
	} else if (!CMP_STRING_TO_CSTR(q, p1, "global_bb")) {
		if (!CMP_STRING_TO_CSTR(q, p2, "true") || !CMP_STRING_TO_CSTR(q, p2, "on"))
			q->pl->global_bb = true;
		else if (!CMP_STRING_TO_CSTR(q, p2, "false") || !CMP_STRING_TO_CSTR(q, p2, "off"))
			q->pl->global_bb = false;
		else {
			return flag_value_error(q, p1, p2);
		}
	} else if (!CMP_STRING_TO_CSTR(q, p1, "gc")) {
		if (!CMP_STRING_TO_CSTR(q, p2, "true") || !CMP_STRING_TO_CSTR(q, p2, "on"))
			set_gc(q->pl, 1);
		else if (!CMP_STRING_TO_CSTR(q, p2, "false") || !CMP_STRING_TO_CSTR(q, p2, "off"))
			set_gc(q->pl, 0);
		else {
			return flag_value_error(q, p1, p2);
		}
	} else if (!CMP_STRING_TO_CSTR(q, p1, "float_representation_concise")) {
		if (!CMP_STRING_TO_CSTR(q, p2, "true") || !CMP_STRING_TO_CSTR(q, p2, "on"))
			q->pl->float_concise = true;
		else if (!CMP_STRING_TO_CSTR(q, p2, "false") || !CMP_STRING_TO_CSTR(q, p2, "off"))
			q->pl->float_concise = false;
		else {
			return flag_value_error(q, p1, p2);
		}
	} else if (!CMP_STRING_TO_CSTR(q, p1, "tabling")) {
		if (!CMP_STRING_TO_CSTR(q, p2, "true") || !CMP_STRING_TO_CSTR(q, p2, "on"))
			q->pl->tabling = true;
		else if (!CMP_STRING_TO_CSTR(q, p2, "false") || !CMP_STRING_TO_CSTR(q, p2, "off"))
			q->pl->tabling = false;
		else {
			return flag_value_error(q, p1, p2);
		}
	} else if (!CMP_STRING_TO_CSTR(q, p1, "toplevel_list_wfs_residual_program")) {
		if (!CMP_STRING_TO_CSTR(q, p2, "true") || !CMP_STRING_TO_CSTR(q, p2, "on"))
			q->pl->tbl_list_residual = true;
		else if (!CMP_STRING_TO_CSTR(q, p2, "false") || !CMP_STRING_TO_CSTR(q, p2, "off"))
			q->pl->tbl_list_residual = false;
		else {
			return flag_value_error(q, p1, p2);
		}
	} else if (!CMP_STRING_TO_CSTR(q, p1, "task_time_slice")) {
		if (is_integer(p2) && is_negative(p2))
			return throw_error(q, p2, p2_ctx, "domain_error", "not_less_than_zero");
		else if (is_smallint(p2) && (get_smallint(p2) <= UINT_MAX))
			__atomic_store_n(&q->pl->task_time_slice, (unsigned)get_smallint(p2), __ATOMIC_RELAXED);	// sched_run() reads it on other threads
		else {
			return flag_value_error(q, p1, p2);
		}
	} else if (!CMP_STRING_TO_CSTR(q, p1, "stack_limit")) {
		if (is_integer(p2) && is_negative(p2))
			return throw_error(q, p2, p2_ctx, "domain_error", "not_less_than_zero");
		else if (!is_smallint(p2))
			return flag_value_error(q, p1, p2);

		uint64_t n = get_smallint(p2);

		if (!n || (n > NO_STACK_LIMIT))
			n = NO_STACK_LIMIT;

		if (q->stack_limit)			// a thread's own, as in SWI
			q->stack_limit = n;
		else
			__atomic_store_n(&q->pl->stack_limit, (size_t)n, __ATOMIC_RELAXED);
	} else if (!CMP_STRING_TO_CSTR(q, p1, "max_table_answer_size")) {
		if (is_atom(p2) && !CMP_STRING_TO_CSTR(q, p2, "infinite"))
			q->pl->tbl_max_answer_size = 0;
		else if (is_integer(p2) && is_negative(p2))
			return throw_error(q, p2, p2_ctx, "domain_error", "not_less_than_zero");
		else if (is_smallint(p2) && (get_smallint(p2) <= UINT_MAX))
			q->pl->tbl_max_answer_size = (unsigned)get_smallint(p2);
		else {
			return flag_value_error(q, p1, p2);
		}
	} else if (!CMP_STRING_TO_CSTR(q, p1, "max_table_subgoal_size")) {
		if (is_atom(p2) && !CMP_STRING_TO_CSTR(q, p2, "infinite"))
			q->pl->tbl_max_subgoal_size = 0;
		else if (is_integer(p2) && is_negative(p2))
			return throw_error(q, p2, p2_ctx, "domain_error", "not_less_than_zero");
		else if (is_smallint(p2) && (get_smallint(p2) <= UINT_MAX))
			q->pl->tbl_max_subgoal_size = (unsigned)get_smallint(p2);
		else {
			return flag_value_error(q, p1, p2);
		}
	} else if (!CMP_STRING_TO_CSTR(q, p1, "max_answers_for_subgoal")) {
		if (is_atom(p2) && !CMP_STRING_TO_CSTR(q, p2, "infinite"))
			q->pl->tbl_max_answers_for_subgoal = 0;
		else if (is_integer(p2) && is_negative(p2))
			return throw_error(q, p2, p2_ctx, "domain_error", "not_less_than_zero");
		else if (is_smallint(p2) && (get_smallint(p2) <= UINT_MAX))
			q->pl->tbl_max_answers_for_subgoal = (unsigned)get_smallint(p2);
		else {
			return flag_value_error(q, p1, p2);
		}
	} else if (!CMP_STRING_TO_CSTR(q, p1, "strict_iso")) {
		if (!CMP_STRING_TO_CSTR(q, p2, "true") || !CMP_STRING_TO_CSTR(q, p2, "on"))
			q->st.m->flags.strict_iso = true;
		else if (!CMP_STRING_TO_CSTR(q, p2, "false") || !CMP_STRING_TO_CSTR(q, p2, "off"))
			q->st.m->flags.strict_iso = false;
		else {
			return flag_value_error(q, p1, p2);
		}
	} else if (!CMP_STRING_TO_CSTR(q, p1, "empty_args")) {
		if (!CMP_STRING_TO_CSTR(q, p2, "true") || !CMP_STRING_TO_CSTR(q, p2, "on"))
			q->st.m->flags.empty_args = true;
		else if (!CMP_STRING_TO_CSTR(q, p2, "false") || !CMP_STRING_TO_CSTR(q, p2, "off"))
			q->st.m->flags.empty_args = false;
		else {
			return flag_value_error(q, p1, p2);
		}
	} else if (!CMP_STRING_TO_CSTR(q, p1, "unknown")) {
		if (!CMP_STRING_TO_CSTR(q, p2, "fail")) {
			q->st.m->flags.unknown = UNK_FAIL;
		} else if (!CMP_STRING_TO_CSTR(q, p2, "error")) {
			q->st.m->flags.unknown = UNK_ERROR;
		} else if (!CMP_STRING_TO_CSTR(q, p2, "warning")) {
			q->st.m->flags.unknown = UNK_WARNING;
		} else if (!CMP_STRING_TO_CSTR(q, p2, "changeable")) {
			q->st.m->flags.unknown = UNK_CHANGEABLE;
		} else {
			return flag_value_error(q, p1, p2);
		}
	} else if (!CMP_STRING_TO_CSTR(q, p1, "bounded")
		|| !CMP_STRING_TO_CSTR(q, p1, "max_procedure_arity")
		|| !CMP_STRING_TO_CSTR(q, p1, "max_arity")
		|| !CMP_STRING_TO_CSTR(q, p1, "max_integer")
		|| !CMP_STRING_TO_CSTR(q, p1, "min_integer")
		|| !CMP_STRING_TO_CSTR(q, p1, "version")
		|| !CMP_STRING_TO_CSTR(q, p1, "version_data")
		|| !CMP_STRING_TO_CSTR(q, p1, "version_git")
		|| !CMP_STRING_TO_CSTR(q, p1, "compiled_at")
		|| !CMP_STRING_TO_CSTR(q, p1, "encoding")
		|| !CMP_STRING_TO_CSTR(q, p1, "unix")
		|| !CMP_STRING_TO_CSTR(q, p1, "os")
		|| !CMP_STRING_TO_CSTR(q, p1, "rationals")
		|| !CMP_STRING_TO_CSTR(q, p1, "cpu_count_performance")
		|| !CMP_STRING_TO_CSTR(q, p1, "threads")
#if USE_THREADS
		|| !CMP_STRING_TO_CSTR(q, p1, "os_threads")
#endif
		|| !CMP_STRING_TO_CSTR(q, p1, "verbose")
		|| !CMP_STRING_TO_CSTR(q, p1, "integer_rounding_function")
		|| !CMP_STRING_TO_CSTR(q, p1, "dialect")
		|| !CMP_STRING_TO_CSTR(q, p1, "pid")
		) {
		return throw_error(q, p1, p1_ctx, "permission_error", "modify,flag");
	} else if (!CMP_STRING_TO_CSTR(q, p1, "generate_debug_info")) {
		if (!CMP_STRING_TO_CSTR(q, p2, "true") || !CMP_STRING_TO_CSTR(q, p2, "on"))
			q->pl->debug_info = true;
		else if (!CMP_STRING_TO_CSTR(q, p2, "false") || !CMP_STRING_TO_CSTR(q, p2, "off"))
			q->pl->debug_info = false;
		else {
			return flag_value_error(q, p1, p2);
		}
	} else {
		return throw_error(q, p1, p1_ctx, "domain_error", "prolog_flag");
	}

	q->flags = q->st.m->flags;
	return true;
}

static bool bif_iso_set_prolog_flag_2(query *q)
{
	module *m = lock_running_module(q);

	if (!m)
		return throw_no_module(q);

	const bool ok = set_prolog_flag(q);
	prolog_unlock_mod(q->pl, m);
	return ok;
}

static bool bif_sys_list_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	cell *l = queue_to_list(q);
	CHECKED(l);
	return unify(q, p1, p1_ctx, l, q->st.cur_ctx);
}

bool bif_sys_queue_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	CHECKED(init_tmp_heap(q), q->st.qnum--);
	cell *tmp = clone_whole_to_tmp(q, p1, p1_ctx);		// a cyclic answer as an image, for the drain to join
	CHECKED(tmp, q->st.qnum--);
	cell *dst = alloc_queuen(q, q->st.qnum, tmp);
	CHECKED(dst, q->st.qnum--);

	// A queued solution outlives the mapping any slice in it points into:
	// backtracking into the goal is what releases that mapping. Unsliced
	// after the copy, where the reference the new string carries is the
	// queue's own - a slice has none for dup_cells() to have shared.

	if (!unslice_cells(dst, dst->num_cells)) {
		q->st.qnum--;
		return throw_error(q, p1, p1_ctx, "resource_error", "memory");
	}

	return true;
}

static bool do_op(query *q, cell *p3, pl_ctx p3_ctx)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_ARG(p2,atom);

	if (!is_atom(p3))
		return throw_error(q, p3, p3_ctx, "type_error", "atom");

	unsigned specifier, pri = get_smallint(p1);

	if (!CMP_STRING_TO_CSTR(q, p2, "fx"))
		specifier = OP_FX;
	else if (!CMP_STRING_TO_CSTR(q, p2, "fy"))
		specifier = OP_FY;
	else if (!CMP_STRING_TO_CSTR(q, p2, "xf"))
		specifier = OP_XF;
	else if (!CMP_STRING_TO_CSTR(q, p2, "xfx"))
		specifier = OP_XFX;
	else if (!CMP_STRING_TO_CSTR(q, p2, "xfy"))
		specifier = OP_XFY;
	else if (!CMP_STRING_TO_CSTR(q, p2, "yf"))
		specifier = OP_YF;
	else if (!CMP_STRING_TO_CSTR(q, p2, "yfx"))
		specifier = OP_YFX;
	else
		return throw_error(q, p2, p2_ctx, "domain_error", "operator_specifier");

	if (pri && !CMP_STRING_TO_CSTR(q, p3, "|") && (!IS_INFIX(specifier) || (pri < 1001)))
		return throw_error(q, p3, p3_ctx, "permission_error", "create,operator");

	if (true /*q->st.m->flags.strict_iso*/) {
		if (!CMP_STRING_TO_CSTR(q, p3, "[]"))
			return throw_error(q, p3, p3_ctx, "permission_error", "create,operator");

		if (!CMP_STRING_TO_CSTR(q, p3, "{}"))
			return throw_error(q, p3, p3_ctx, "permission_error", "create,operator");
	}

	if (!CMP_STRING_TO_CSTR(q, p3, ","))
		return throw_error(q, p3, p3_ctx, "permission_error", "modify,operator");

	CHECKED(end_text(q, &p3));
	unsigned tmp_optype = 0;
	unsigned tmp_pri = search_op(q->st.m, C_STR(q, p3), &tmp_optype, false);

	if (IS_INFIX(specifier) && IS_POSTFIX(tmp_optype) && (true || q->st.m->flags.strict_iso))
		return throw_error(q, p3, p3_ctx, "permission_error", "create,operator");

	if (!tmp_pri && !pri)
		return true;

	if (IS_POSTFIX(specifier) && (IS_INFIX(tmp_optype)/* || tmp_pri*/) && (true || q->st.m->flags.strict_iso))
		return throw_error(q, p3, p3_ctx, "permission_error", "create,operator");

	if (IS_POSTFIX(specifier) && IS_INFIX(tmp_optype) && (true || q->st.m->flags.strict_iso))
		return throw_error(q, p3, p3_ctx, "permission_error", "create,operator");

	module *m = lock_running_module(q);

	if (!m)
		return throw_no_module(q);

	const bool ok = set_op(m, C_STR(q, p3), specifier, pri);
	prolog_unlock_mod(q->pl, m);

	if (!ok)
		return throw_error(q, p3, p3_ctx, "resource_error", "too_many_ops");

	return true;
}

static bool bif_iso_op_3(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_ARG(p2,atom);
	GET_NEXT_ARG(p3,list_or_atom);

	if (!is_int_in(p1, 0, 1200))
		return throw_error(q, p1, p1_ctx, "domain_error", "operator_priority");

	// The whole list is checked before any of it is made, so [a|b] no longer makes b too, nor [a|f(x)] a alone.

	if (is_list(p3)) {
		cell *l = p3;
		pl_ctx l_ctx = p3_ctx;
		PROLOG_LIST_HANDLER(l);

		while (is_list(l)) {
			cell *h = PROLOG_LIST_HEAD(l);
			h = deref(q, h, l_ctx);

			if (is_var(h))
				return throw_error(q, h, q->latest_ctx, "instantiation_error", "atom");

			if (!is_atom(h))
				return throw_error(q, h, q->latest_ctx, "type_error", "atom");

			l = PROLOG_LIST_TAIL(l);
			l = deref(q, l, l_ctx);
			l_ctx = q->latest_ctx;
		}

		if (is_var(l))
			return throw_error(q, l, l_ctx, "instantiation_error", "list");

		if (!is_nil(l))
			return throw_error(q, p3, p3_ctx, "type_error", "list");
	}

	PROLOG_LIST_HANDLER(p3);

	while (is_list(p3)) {
		cell *h = PROLOG_LIST_HEAD(p3);
		h = deref(q, h, p3_ctx);
		bool ok = do_op(q, h, q->latest_ctx);

		if (ok != true)
			return ok;

		p3 = PROLOG_LIST_TAIL(p3);
		p3 = deref(q, p3, p3_ctx);
		p3_ctx = q->latest_ctx;

		if (is_var(p3))
			return throw_error(q, p3, p3_ctx, "instantiation_error", "atom");

		if (is_nil(p3))
			return true;
	}

	if (is_atom(p3))
		return do_op(q, p3, p3_ctx);

	return true;
}

// Help and other listings go to current output, so with_output_to/2 captures them.

void out_printf(query *q, const char *fmt, ...)
{
	va_list ap, ap2;
	va_start(ap, fmt);
	va_copy(ap2, ap);
	int len = vsnprintf(NULL, 0, fmt, ap);
	va_end(ap);
	char *buf = len >= 0 ? TPL_malloc(len+1) : NULL;

	if (buf) {
		vsnprintf(buf, len+1, fmt, ap2);
		stream_write(q, buf, len, &q->pl->streams[q->pl->current_output]);
		TPL_free(buf);
	}

	va_end(ap2);
}

static bool bif_help_0(query *q)
{
	sliter *iter = sl_first(q->pl->help);
	builtins *fn;

	while (sl_next(iter, (void**)&fn)) {
		if (fn->arity)
			out_printf(q, "%s/%u: %s(%s)%s%s\n", fn->name, fn->arity, fn->name, fn->help ? fn->help : "no args", fn->iso?" [ISO]":"", fn->evaluable?" [EVALUABLE]":"");
		else
			out_printf(q, "%s/%u: %s%s%s\n", fn->name, fn->arity, fn->name, fn->iso?" [ISO]":"", fn->evaluable?" [EVALUABLE]":"");
	}

	sl_done(iter);
	return true;
}

static bool bif_module_info_2(query *q)
{
	GET_FIRST_TEXT(p1,atom);
	GET_NEXT_ARG(p2,var);
	const char *name = C_STR(q, p1);
	module *m = find_module(q->pl, name);

	if (!m)
		return false;

	CHECKED(init_tmp_heap(q));

	for (predicate *pr = list_front(&m->predicates);
		pr; pr = list_next(pr)) {
		if (!pr->is_public)
			continue;

		cell tmp[3];
		make_instr(tmp+0, g_slash_s, NULL, 2, 2);
		SET_OP(tmp, OP_YFX);
		make_atom(tmp+1, pr->key.val_off);
		make_int(tmp+2, get_arity(&pr->key));
		append_list(q, tmp);
	}

	cell *l = end_list(q);
	CHECKED(l);
	return unify(q, p2, p2_ctx, l, q->st.cur_ctx);
}

// The Name/Arity or Name//Arity that help/1,2, module_help/2,3 and source_info/2 take, checked as pi_name_arity()
// does, where every bad part was type_error(predicate_indicator, PI), an unbound one included, and N//A was refused.
// False when it threw, or for an arity no procedure has, which each of them takes as not found.

static bool help_pi(query *q, cell *p1, pl_ctx p1_ctx, cell **name, unsigned *arity)
{
	return pi_name_arity(q, p1, p1_ctx, name, arity) && !q->did_throw && *name;
}

static bool bif_source_info_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,var);

	cell *f;
	unsigned arity;

	if (!help_pi(q, p1, p1_ctx, &f, &arity))
		return false;

	cell key = pi_key(q, f, arity);
	predicate *pr = find_predicate(q->st.m, &key);

	if (!pr || pr->is_dynamic)
		return false;

	CHECKED(init_tmp_heap(q));

	for (rule *r = pr->head; r; r = r->next) {
		cell tmp[8];
		make_instr(tmp+0, g_dot_s, NULL, 2, 7);
		make_instr(tmp+1, new_atom(q->pl, "filename"), NULL, 1, 1);
		make_cstring(tmp+2, r->filename);
		make_instr(tmp+3, g_dot_s, NULL, 2, 4);
		make_instr(tmp+4, new_atom(q->pl, "lines"), NULL, 2, 2);
		make_uint(tmp+5, r->line_num_start);
		make_uint(tmp+6, r->line_num_end);
		make_atom(tmp+7, g_nil_s);
		append_list(q, tmp);
	}

	cell *l = end_list_made(q);
	CHECKED(l);
	return unify(q, p2, p2_ctx, l, q->st.cur_ctx);
}

static bool bif_help_1(query *q)
{
	GET_FIRST_TEXT(p1,any);
	bool found = false, evaluable = false;

	if (!get_arity(p1)) {
		if (!is_atom(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		const char *functor = C_STR(q, p1);
		sliter *iter = sl_find_key(q->pl->help, functor);
		builtins *fn;

		while (sl_next_key(iter, (void**)&fn)) {
			if (fn->help_alt) {
				if (fn->arity)
					out_printf(q, "%% %s/%u: %s(%s)%s%s\n", fn->name, fn->arity, fn->name, fn->help_alt ? fn->help_alt : "no args", fn->iso?" [ISO]":"", fn->evaluable?" [EVALUABLE]":"");
			}

			if (fn->arity)
				out_printf(q, "%% %s/%u: %s(%s)%s%s\n", fn->name, fn->arity, fn->name, fn->help ? fn->help : "no args", fn->iso?" [ISO]":"", fn->evaluable?" [EVALUABLE]":"");
			else
				out_printf(q, "%% %s/%u: %s%s%s\n", fn->name, fn->arity, fn->name, fn->iso?" [ISO]":"", fn->evaluable?" [EVALUABLE]":"");
		}

		sl_done(iter);
		return true;
	}

	cell *f;
	unsigned arity;

	if (!help_pi(q, p1, p1_ctx, &f, &arity))
		return false;

	const char *functor = C_STR(q, f);
	builtins *fn = get_help(q->pl, functor, arity, &found, &evaluable);

	if (!found || !fn)
		return false;

	if (fn->help_alt) {
		if (fn->arity)
			out_printf(q, "%% %s/%u: %s(%s)%s%s\n", fn->name, fn->arity, fn->name, fn->help_alt ? fn->help_alt : "no args", fn->iso?" [ISO]":"", fn->evaluable?" [EVALUABLE]":"");
	}

	if (arity)
		out_printf(q, "%% %s/%u: %s(%s)%s%s\n%s\n", fn->name, arity, fn->name, fn->help ? fn->help : "no args", fn->iso?" [ISO]":"", fn->evaluable?" [EVALUABLE]":"", fn->desc?fn->desc:"");
	else
		out_printf(q, "%% %s/%u: %s%s%s\n%s\n", fn->name, arity, fn->name, fn->iso?" [ISO]":"", fn->evaluable?" [EVALUABLE]":"", fn->desc?fn->desc:"");

	return true;
}


// Trealla has no per-predicate documentation site. The generated
// predicate reference in README.md is what the GitHub Pages site
// renders, so point there.

#define DOC_URL_TREALLA "https://trealla-prolog.github.io/trealla/#predicate-reference"

// Emit a documentation URL, as an OSC 8 terminal hyperlink when we are
// talking to a terminal and as plain text otherwise.
//
// Guarded on stdin *and* stdout being ttys. stdin is the interactive
// check; stdout matters because otherwise
//
//     tpl -g "help(append/3,swi)" > notes.txt
//
// would write escape sequences into the file. Terminals that don't
// understand OSC 8 ignore it and show the text, which is why the URL
// is also the link label.

static void print_doc_url(query *q, const char *url)
{
	stream *str = &q->pl->streams[q->pl->current_output];

	if ((str->fp == stdout) && !is_captured(q, str) && isatty(fileno(stdin)) && isatty(fileno(stdout)))
		out_printf(q, "\x1b]8;;%s\x1b\\%s\x1b]8;;\x1b\\", url, url);
	else
		out_printf(q, "%s", url);
}

static bool bif_help_2(query *q)
{
	GET_FIRST_TEXT(p1,any);
	GET_NEXT_TEXT(p2,atom);
	bool found = false, evaluable = false;
	const char *pr = C_STR(q, p2);
	char url[1024];

	if (!get_arity(p1)) {
		if (!is_atom(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		const char *functor = C_STR(q, p1);
		sliter *iter = sl_find_key(q->pl->help, functor);
		builtins *fn;

		while (sl_next_key(iter, (void**)&fn)) {
			if (fn->arity)
				out_printf(q, "%% %s/%u: %s(%s)%s%s\n", fn->name, fn->arity, fn->name, fn->help ? fn->help : "no args", fn->iso?" [ISO]":"", fn->evaluable?" [EVALUABLE]":"");
			else
				out_printf(q, "%% %s/%u: %s%s%s\n", fn->name, fn->arity, fn->name, fn->iso?" [ISO]":"", fn->evaluable?" [EVALUABLE]":"");
		}

		sl_done(iter);
		return true;
	}

	cell *f;
	unsigned arity;

	if (!help_pi(q, p1, p1_ctx, &f, &arity))
		return false;

	const char *functor = C_STR(q, f);
	builtins *fn = get_help(q->pl, functor, arity, &found, &evaluable);

	if (!found || !fn)
		return false;

	// url was only ever written for swi and tau. Any other flavour -
	// including the obvious help(F/A, trealla) - left it as whatever
	// was on the stack and printed that with %s, reading on until it
	// happened to find a zero byte.
	//
	// trealla now reports our own entry, the same as help/1, and an
	// unrecognised flavour is an error rather than garbage.

	if (!strcmp(pr, "swi"))
		snprintf(url, sizeof(url), "http://swi-prolog.org/pldoc/man?predicate=%s/%u", functor, arity);
	else if (!strcmp(pr, "tau"))
		snprintf(url, sizeof(url), "http://tau-prolog.org/documentation/prolog/builtin/%s/%u", functor, arity);
	else if (!strcmp(pr, "trealla")) {
		// Trealla has no per-predicate documentation site, so this
		// reports the local entry and links to the generated predicate
		// reference in the README, which is what the GitHub Pages site
		// renders. Deep-linking to the predicate itself would need
		// per-row anchors in util/gen_reference.py.

		if (arity)
			out_printf(q, "%% %s/%u: %s(%s)%s%s\n", fn->name, arity, fn->name, fn->help ? fn->help : "no args", fn->iso?" [ISO]":"", fn->evaluable?" [EVALUABLE]":"");
		else
			out_printf(q, "%% %s/%u: %s%s%s\n", fn->name, arity, fn->name, fn->iso?" [ISO]":"", fn->evaluable?" [EVALUABLE]":"");

		// Only 31 of the help declarations carry a desc, so most
		// predicates would otherwise print a blank line here.

		if (fn->desc && *fn->desc)
			out_printf(q, "%s\n", fn->desc);

		out_printf(q, "%% ");
		print_doc_url(q, DOC_URL_TREALLA);
		out_printf(q, "\n");
		return true;
	} else
		return throw_error(q, p2, p2_ctx, "domain_error", "help_flavour");

	out_printf(q, "%% %s/%u: ", fn->name, arity);
	print_doc_url(q, url);
	out_printf(q, "\n");
	return true;
}

static bool bif_module_help_1(query *q)
{
	GET_FIRST_ARG(pm,atom);
	module *m = find_module_of(q->pl, pm);

	if (!m)
		return false;

	sliter *iter = sl_first(q->pl->help);
	builtins *fn;

	while (sl_next(iter, (void**)&fn)) {
		if (fn->m != m)
			continue;

		if (fn->arity)
			out_printf(q, "%% %s/%u: %s(%s)%s%s\n", fn->name, fn->arity, fn->name, fn->help ? fn->help : "no args", fn->iso?" [ISO]":"", fn->evaluable?" [EVALUABLE]":"");
		else
			out_printf(q, "%% %s/%u: %s%s%s\n", fn->name, fn->arity, fn->name, fn->iso?" [ISO]":"", fn->evaluable?" [EVALUABLE]":"");
	}

	sl_done(iter);
	return true;
}

static bool bif_module_help_2(query *q)
{
	GET_FIRST_TEXT(pm,atom);
	GET_NEXT_TEXT(p1,any);
	bool found = false, evaluable = false;
	module *m = find_module_of(q->pl, pm);

	if (!m)
		return false;

	if (!get_arity(p1)) {
		if (!is_atom(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		const char *functor = C_STR(q, p1);
		sliter *iter = sl_find_key(q->pl->help, functor);
		builtins *fn;

		while (sl_next_key(iter, (void**)&fn)) {
			if (fn->m != m)
				continue;

			if (fn->arity)
				out_printf(q, "%% %s/%u: %s(%s)%s%s\n", fn->name, fn->arity, fn->name, fn->help ? fn->help : "no args", fn->iso?" [ISO]":"", fn->evaluable?" [EVALUABLE]":"");
			else
				out_printf(q, "%% %s/%u: %s%s%s\n", fn->name, fn->arity, fn->name, fn->iso?" [ISO]":"", fn->evaluable?" [EVALUABLE]":"");
		}

		sl_done(iter);
		return true;
	}

	cell *f;
	unsigned arity;

	if (!help_pi(q, p1, p1_ctx, &f, &arity))
		return false;

	const char *functor = C_STR(q, f);
	builtins *fn = get_module_help(m, functor, arity, &found, &evaluable);

	if (!found || !fn)
		return false;

	if (arity)
		out_printf(q, "%% %s/%u: %s(%s)%s%s\n", fn->name, arity, fn->name, fn->help ? fn->help : "no args", fn->iso?" [ISO]":"", fn->evaluable?" [EVALUABLE]":"");
	else
		out_printf(q, "%% %s/%u: %s%s%s\n", fn->name, arity, fn->name, fn->iso?" [ISO]":"", fn->evaluable?" [EVALUABLE]":"");

	return true;
}

static bool bif_module_help_3(query *q)
{
	GET_FIRST_TEXT(pm,atom);
	GET_NEXT_TEXT(p1,any);
	GET_NEXT_TEXT(p2,atom);
	bool found = false, evaluable = false;
	const char *pr = C_STR(q, p2);
	char url[1024];
	module *m = find_module_of(q->pl, pm);

	if (!m)
		return false;

	if (!get_arity(p1)) {
		if (!is_atom(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		const char *functor = C_STR(q, p1);
		sliter *iter = sl_find_key(q->pl->help, functor);
		builtins *fn;

		while (sl_next_key(iter, (void**)&fn)) {
			if (fn->m != m)
				continue;

			if (fn->arity)
				out_printf(q, "%% %s/%u: %s(%s)%s%s\n", fn->name, fn->arity, fn->name, fn->help ? fn->help : "no args", fn->iso?" [ISO]":"", fn->evaluable?" [EVALUABLE]":"");
			else
				out_printf(q, "%% %s/%u: %s%s%s\n", fn->name, fn->arity, fn->name, fn->iso?" [ISO]":"", fn->evaluable?" [EVALUABLE]":"");
		}

		sl_done(iter);
		return true;
	}

	cell *f;
	unsigned arity;

	if (!help_pi(q, p1, p1_ctx, &f, &arity))
		return false;

	const char *functor = C_STR(q, f);
	builtins *fn = get_module_help(m, functor, arity, &found, &evaluable);

	if (!found || !fn)
		return false;

	// As in help/2: url was only written for swi and tau, and printed
	// regardless, so any other flavour printed uninitialised stack.

	if (!strcmp(pr, "swi"))
		snprintf(url, sizeof(url), "http://swi-prolog.org/pldoc/man?predicate=%s/%u", functor, arity);
	else if (!strcmp(pr, "tau"))
		snprintf(url, sizeof(url), "http://tau-prolog.org/documentation/prolog/builtin/%s/%u", functor, arity);
	else if (!strcmp(pr, "trealla"))
		snprintf(url, sizeof(url), "%s", DOC_URL_TREALLA);
	else
		return throw_error(q, p2, p2_ctx, "domain_error", "help_flavour");

	if (arity)
		out_printf(q, "%s/%u: %s(%s)%s%s", fn->name, arity, fn->name, fn->help ? fn->help : "no args", fn->iso?" [ISO]":"", fn->evaluable?" [EVALUABLE]":"");
	else
		out_printf(q, "%s/%u: %s%s%s", fn->name, arity, fn->name, fn->iso?" [ISO]":"", fn->evaluable?" [EVALUABLE]":"");

	if (url[0]) {
		out_printf(q, " %% ");
		print_doc_url(q, url);
		out_printf(q, "\n");
	} else
		out_printf(q, "\n%s\n", fn->desc ? fn->desc : "");

	return true;
}

const char *dump_key(const void *k, const void *v, const void *p)
{
	query *q = (query*)p;
	cell *c = (cell*)k;
	return print_term_to_strbuf(q, c, q->st.cur_ctx, 0);
}

static bool bif_sys_first_non_octet_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,integer_or_var);

	if (is_bytes(p1))
		return false;

	const char *src = C_STR(q, p1), *end = src + C_STRLEN(q, p1);

	for (size_t i = 0; src < end; i++) {
		int ch = get_char_utf8_to(&src, end);

		if (ch > 255) {
			cell tmp;
			make_uint(&tmp, i);
			return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
		}
	}

	return false;
}

static bool bif_trace_0(query *q)
{
	q->trace = !q->trace;
	return true;
}

static bool do_profile(query *q)
{
	fprintf(stderr, "#functor/arity,match_attempts,matched,tcos\n");

	for (module *m = list_front(&q->pl->modules);
		m; m = list_next(m)) {
		for (predicate *pr = list_front(&m->predicates);
			pr; pr = list_next(pr)) {
			for (rule *r = pr->head; r; r = r->next) {
				if (!r->attempted)
					continue;

				fprintf(stderr, "'%s/%u',%llu,%llu,%llu\n",
					C_STR(q, &pr->key), get_arity(&pr->key),
					(unsigned long long)r->attempted, (unsigned long long)r->matched, (unsigned long long)r->tcos);
			}
		}
	}

	return true;
}

bool bif_statistics_0(query *q)
{
	out_printf(q,
		"%% Matches %"PRIu64","
		"(succeeded %"PRIu64")\n"
		"%% Backtracks %"PRIu64", "
		"Retries %"PRIu64"\n"
		"%% TCOs:%"PRIu64", "
		"Frame recovs:%"PRIu64", "
		"Frame norecovs:%"PRIu64"\n"
		"%% Max frames %u, "
		"choices %u, "
		"trails %u, "
		"slots %u, "
		"heap %u\n",
		q->total_matches, q->total_matched,
		q->total_backtracks, q->total_retries, q->total_tcos, q->total_recovs, q->total_no_recovs,
		stack_frames(q->hw_frames), q->hw_choices, q->hw_trails, q->hw_slots, q->hw_heap
		);

	if (__atomic_load_n(&q->pl->gc, __ATOMIC_RELAXED))
		out_printf(q, "%% Garbage collections %"PRIu64", freed %"PRIu64" bytes in %.3f seconds, %"PRIu64" bytes left\n",
			q->gc_count, q->gc_freed, q->gc_ns / 1e9, q->gc_left);
	else
		out_printf(q, "%% Garbage collection off\n");

	return true;
}

// Collect the global region at the next goal, however little has grown, when the gc flag is on.

static bool bif_garbage_collect_0(query *q)
{
	if (__atomic_load_n(&q->pl->gc, __ATOMIC_RELAXED))
		q->gc_due = q->gc_force = q->goal_trap = true;

	return true;
}

static bool bif_statistics_2(query *q)
{
	GET_FIRST_ARG(p1,atom);
	GET_NEXT_ARG(p2,list_or_var);

	if (!CMP_STRING_TO_CSTR(q, p1, "cputime") && is_var(p2)) {
		uint64_t now = cpu_time_in_usec();
		double elapsed = now - q->st.cpu_time;
		cell tmp;
		make_float(&tmp, elapsed/1000/1000);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "gctime") && is_var(p2)) {
		cell tmp;
		make_float(&tmp, q->gc_ns / 1e9);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	}

	// As SWI: collections, bytes freed, milliseconds taken, and bytes left in use after the last.

	if (!CMP_STRING_TO_CSTR(q, p1, "garbage_collection")) {
		cell tmp;
		make_uint(&tmp, q->gc_count);
		allocate_list(q, &tmp);
		make_uint(&tmp, q->gc_freed);
		append_list(q, &tmp);
		make_uint(&tmp, q->gc_ns / 1000000);
		append_list(q, &tmp);
		make_uint(&tmp, q->gc_left);
		append_list(q, &tmp);
		cell *l = end_list(q);
		CHECKED(l);
		return unify(q, p2, p2_ctx, l, q->st.cur_ctx);
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "profile") && is_var(p2)) {
		return do_profile(q);
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "wall") && is_var(p2)) {
		uint64_t now = wall_time_in_usec();
		cell tmp;
		make_uint(&tmp, now/1000);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "runtime")) {
		uint64_t now = cpu_time_in_usec();
		double elapsed = now - q->st.cpu_time;
		cell tmp;
		make_int(&tmp, elapsed/1000);
		allocate_list(q, &tmp);
		elapsed = now - q->time_cpu_last_started;
		q->time_cpu_last_started = now;
		make_uint(&tmp, elapsed/1000);
		append_list(q, &tmp);
		cell *l = end_list(q);
		CHECKED(l);
		return unify(q, p2, p2_ctx, l, q->st.cur_ctx);
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "inferences") && is_var(p2)) {
		cell tmp;
		make_int(&tmp, (pl_int)q->total_goals);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "frames") && is_var(p2)) {
		cell tmp;
		make_int(&tmp, stack_frames(q->st.fp));
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "choices") && is_var(p2)) {
		cell tmp;
		make_int(&tmp, q->st.cp);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "trails") && is_var(p2)) {
		cell tmp;
		make_int(&tmp, q->st.tp);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "slots") && is_var(p2)) {
		cell tmp;
		make_int(&tmp, slot_index(q, q->st.sp));
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "max_frames") && is_var(p2)) {
		cell tmp;
		make_int(&tmp, stack_frames(q->hw_frames));
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "max_choices") && is_var(p2)) {
		cell tmp;
		make_int(&tmp, q->hw_choices);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "max_trails") && is_var(p2)) {
		cell tmp;
		make_int(&tmp, q->hw_trails);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "max_slots") && is_var(p2)) {
		cell tmp;
		make_int(&tmp, q->hw_slots);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "max_heap") && is_var(p2)) {
		cell tmp;
		make_int(&tmp, q->hw_heap);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "heap") && is_var(p2)) {
		cell tmp;
		make_int(&tmp, q->st.hp);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	}

	return throw_error(q, p1, p1_ctx, "domain_error", "statistics_key");
}

// split_string(+String, +SepChars, +PadChars, -SubStrings)
//
// This follows SWI's pl-string.c. The three points that are easy to get
// wrong, and were: sep and pad are character *sets*, not single chars;
// pad is stripped from BOTH ends of the input and of every field; and
// the result always has at least one element, so an all-padding input
// gives [""] rather than []. Empty fields are preserved - that is what
// the `skip_padding` flag is for, mirroring SWI's `no_skip_padding`
// label: after a separator that is not itself a pad character, and with
// another separator next, the padding skip is suppressed so the empty
// field between them survives.
//
// A nil argument is the empty text. Without that, C_STR() hands back the
// atom's name and "" (which reads as [] under any double_quotes setting)
// splits on '[' and ']'.

static bool do_split_string(query *q, cell *p1, cell *p2, cell *p3, cell *p4, pl_ctx p4_ctx)
{
	CHECKED(plain_text(q, &p2) && plain_text(q, &p3));
	const char *src = is_nil(p1) ? "" : C_STR(q, p1);
	const size_t srclen = is_nil(p1) ? 0 : C_STRLEN(q, p1);
	const bool bytes = is_bytes(p1);
	const char *seps = is_nil(p2) ? "" : C_STR(q, p2);
	const size_t seps_len = is_nil(p2) ? 0 : C_STRLEN(q, p2);
	const char *pads = is_nil(p3) ? "" : C_STR(q, p3);
	const size_t pads_len = is_nil(p3) ? 0 : C_STRLEN(q, p3);

	CHECKED(init_tmp_heap(q));

	// The input, minus trailing padding. Tracked forwards so no part of
	// this needs to walk a UTF-8 sequence backwards.

	size_t end = 0;

	for (size_t off = 0; off < srclen; ) {
		const char *ptr = src + off;
		const int ch = get_text_char(&ptr, src + srclen, bytes);
		off = (size_t)(ptr - src);

		if (!char_in_set(pads, pads_len, ch))
			end = off;
	}

	size_t i = 0;
	bool skip_padding = true;

	for (;;) {
		if (skip_padding) {
			while (i < end) {
				const char *ptr = src + i;

				if (!char_in_set(pads, pads_len, get_text_char(&ptr, src + end, bytes)))
					break;

				i = (size_t)(ptr - src);
			}

			if (i == end) {
				cell tmp;

				if (is_string(p1) || is_nil(p1))
					make_atom(&tmp, g_nil_s);
				else
					make_atom(&tmp, g_empty_s);

				append_list(q, &tmp);
				break;
			}
		}

		skip_padding = true;

		// Scan to the next separator, remembering where the field ends
		// once its own trailing padding is discounted.

		size_t last = i, field_end = i;

		while (i < end) {
			const char *ptr = src + i;
			const int ch = get_text_char(&ptr, src + end, bytes);

			if (char_in_set(seps, seps_len, ch))
				break;

			i = (size_t)(ptr - src);

			if (!char_in_set(pads, pads_len, ch))
				field_end = i;
		}

		const size_t sep_at = i;
		cell tmp;

		if (field_end > last) {
			CHECKED(make_slice(q, &tmp, p1, last, field_end-last));
		} else if (is_string(p1) || is_nil(p1))		// "" is []
			make_atom(&tmp, g_nil_s);
		else
			make_atom(&tmp, g_empty_s);

		append_list(q, &tmp);

		if (sep_at == end)
			break;

		const char *ptr = src + sep_at;
		const int sep_ch = get_text_char(&ptr, src + end, bytes);
		i = (size_t)(ptr - src);

		if (!char_in_set(pads, pads_len, sep_ch)
			&& (i < end) && char_in_set(seps, seps_len, get_text_char(&ptr, src + end, bytes)))
			skip_padding = false;
	}

	cell *l = end_list_made(q);
	CHECKED(l);
	return unify(q, p4, p4_ctx, l, q->st.cur_ctx);
}

static bool bif_split_string_4(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,any);
	GET_NEXT_ARG(p4,any);
	cell *args[3] = {p1, p2, p3}, tmp[3];
	pl_ctx ctxs[3] = {p1_ctx, p2_ctx, p3_ctx};
	unsigned made = 0;
	bool ok = true;

	for (unsigned i = 0; i < 3; i++) {
		if (!is_atom(args[i]) && !is_iso_list(args[i])) {
			ok = throw_error(q, args[i], ctxs[i], "type_error", "atom");
			break;
		}

		if (!is_iso_list(args[i]))
			continue;

		ok = text_list_string(q, args[i], ctxs[i], "atom", &tmp[made]);

		if (!ok || q->did_throw)
			break;

		args[i] = &tmp[made++];
	}

	if (ok && !q->did_throw)
		ok = do_split_string(q, args[0], args[1], args[2], p4, p4_ctx);

	for (unsigned i = 0; i < made; i++)
		unshare_cell(&tmp[i]);		// a macro: no side effects in its argument

	return ok;
}

static bool bif_split_4(query *q)
{
	GET_FIRST_CHARS(p1,atom);
	GET_NEXT_CHARS(p2,atom);
	GET_NEXT_ARG(p3,any);
	GET_NEXT_ARG(p4,any);

	if (is_nil(p1) || !C_STRLEN(q, p1)) {
		if (!unify(q, p3, p3_ctx, make_nil(), q->st.cur_ctx))
			return false;

		return unify(q, p4, p4_ctx, make_nil(), q->st.cur_ctx);
	}

	CHECKED(plain_text(q, &p1) && plain_text(q, &p2));
	const char *start = C_STR(q, p1), *end = start + C_STRLEN(q, p1), *ptr = start, *next = start;
	int ch = peek_char_utf8(C_STR(q, p2));

	// Only up to its end: part of a mapped file has the rest of the file after it, and the separator there gave a crash

	while ((ptr < end) && ((get_char_utf8_to(&next, end) != ch) || !C_STRLEN(q, p2)))
		ptr = next;

	if (ptr < end) {
		cell tmp;

		if (ptr != start)
			make_stringn(&tmp, start, ptr-start);
		else
			make_atom(&tmp, g_nil_s);

		if (!unify(q, p3, p3_ctx, &tmp, q->st.cur_ctx)) {
			unshare_cell(&tmp);
			return false;
		}

		unshare_cell(&tmp);

		while ((next < end) && isspace((unsigned char)*next))
			next++;

		if (next < end)
			make_stringn(&tmp, next, end - next);
		else
			make_atom(&tmp, g_nil_s);

		bool ok = unify(q, p4, p4_ctx, &tmp, q->st.cur_ctx);
		unshare_cell(&tmp);
		return ok;
	}

	if (!unify(q, p3, p3_ctx, p1, p1_ctx))
		return false;

	return unify(q, p4, p4_ctx, make_nil(), q->st.cur_ctx);
}

static bool bif_sys_is_partial_string_1(query *q)
{
	GET_FIRST_ARG(p1,any);

	if (!is_iso_list(p1))
		return false;

	bool has_var, is_partial;
	scan_is_chars_list2(q, p1, p1_ctx, true, &has_var, &is_partial);
	return is_partial;
}

static bool bif_is_list_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	bool is_partial;
	return check_list(q, p1, p1_ctx, &is_partial, NULL);
}

static bool bif_is_partial_list_1(query *q)
{
	GET_FIRST_ARG(p1,any);

	if (is_var(p1))
		return true;

	bool is_partial;

	if (check_list(q, p1, p1_ctx, &is_partial, NULL))
		return false;

	return is_partial;
}

static bool bif_is_list_or_partial_list_1(query *q)
{
	GET_FIRST_ARG(p1,any);

	if (is_var(p1))
		return true;

	bool is_partial;

	if (check_list(q, p1, p1_ctx, &is_partial, NULL))
		return true;

	return is_partial;
}

static bool bif_is_bigint_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	return is_bigint(p1);
}

static bool bif_load_text_2(query *q)
{
	GET_FIRST_TEXT(p1,any);
	GET_NEXT_ARG(p2,list_or_nil);
	PROLOG_LIST_HANDLER(p2);
	const char *src = NULL;
	bool src_alloced = false;	// FIX: track owned buffer

	if (is_cstring(p1)) {
		src = C_STR(q, p1);
	} else if (scan_is_chars_list(q, p1, p1_ctx, true) > 0) {
		src = chars_list_to_string(q, p1, p1_ctx);
		CHECKED(src);
		src_alloced = true;	// FIX
	} else if (is_nil(p1)) {
		return false;
	} else
		return throw_error(q, p1, p1_ctx, "type_error", "chars");

	module *m = running_module(q);

	while (is_iso_list(p2)) {
		cell *h = PROLOG_LIST_HEAD(p2);
		cell *c = deref(q, h, p2_ctx);
		pl_ctx c_ctx = q->latest_ctx;

		if (is_compound(c) && (get_arity(c) == 1)) {
			cell *name = c + 1;
			name = deref(q, name, c_ctx);

			if (!CMP_STRING_TO_CSTR(q, c, "module") && is_atom(name)) {
				CHECKED(end_text(q, &name));
				const char *name_s = C_STR(q, name);
				m = find_module(q->pl, name_s);

				if (!m) {
					if (q->top && q->top->is_command && !q->run_init)
						fprintf(stdout, "Info: created module '%s'\n", name_s);

					m = module_need(q->pl, name_s);
					CHECKED(m);
				}
			} else {
				if (src_alloced) TPL_free((void*)src);	// FIX: free owned buffer
				return throw_error(q, c, q->latest_ctx, "domain_error", "option");
			}
		} else {
			if (src_alloced) TPL_free((void*)src);	// FIX: free owned buffer
			return throw_error(q, c, q->latest_ctx, "domain_error", "option");
		}

		p2 = PROLOG_LIST_TAIL(p2);
		p2 = deref(q, p2, p2_ctx);
		p2_ctx = q->latest_ctx;
	}

	const uint32_t mid = m->id;

	if (!is_module_gone(m, mid))
		load_text(m, src, load_filename(q->st.m));

	if (src_alloced) TPL_free((void*)src);	// FIX: free owned buffer
	return loaded_into(q, m, mid, true);
}

// A predicate indicator is Name/Arity, an atom over a non-negative
// integer. A missing part sets *has_var and asks for an
// instantiation_error, where a part of the wrong type asks for a type_error.

static bool is_predicate_indicator(query *q, cell *p1, pl_ctx p1_ctx, bool *has_var)
{
	*has_var = is_var(p1);

	if (is_var(p1))
		return false;

	if (!is_compound(p1) || (get_arity(p1) != 2) || !is_named(p1, g_slash_s))
		return false;

	cell *f = FIRST_ARG(p1), *a = NEXT_ARG(f);
	f = deref(q, f, p1_ctx);
	a = deref(q, a, p1_ctx);

	if (!is_var(f) && !is_atom(f))
		return false;

	if (!is_var(a) && (!is_integer(a) || is_negative(a)))
		return false;

	*has_var = is_var(f) || is_var(a);
	return !*has_var;
}

// A type is a name must_be/2 or can_be/2 checks, or list(Type). For one it isn't, the error is raised and
// throw_error()'s result returned with *known false, for the builtin to return as it is: true once caught.

static bool check_type(query *q, cell *p1, pl_ctx p1_ctx, bool *known)
{
	*known = false;

	static const char *names[] = {
		"acyclic", "assoc", "atom", "atomic", "boolean", "callable", "character",
		"chars", "compound", "float", "ground", "in_character", "integer", "list",
		"list_or_partial_list", "nonvar", "not_less_than_zero", "number",
		"octet_character", "octet_chars", "pair", "predicate_indicator", "term",
		"type", "var", NULL
	};

	cell *c = p1;
	pl_ctx c_ctx = p1_ctx;

	while (is_compound(c) && (get_arity(c) == 1) && !strcmp(C_STR(q, c), "list")) {
		c = deref(q, FIRST_ARG(c), c_ctx);
		c_ctx = q->latest_ctx;
	}

	if (is_var(c))
		return throw_error(q, c, c_ctx, "instantiation_error", "not_sufficiently_instantiated");

	if (is_iso_atom(c)) {
		const char *src = C_STR(q, c);

		for (const char **name = names; *name; name++) {
			if (!strcmp(src, *name)) {
				*known = true;
				return true;
			}
		}
	}

	return throw_error(q, p1, p1_ctx, "type_error", "type");
}

// A character or end_of_file, what must_be(in_character, C) takes

static bool is_char_or_eof(query *q, cell *c)
{
	return is_character(c) || (is_iso_atom(c) && !CMP_STRING_TO_CSTR(q, c, "end_of_file"));
}

// The first bound element of list or partial list l that is not a character, or with octet one past code 255, or NULL

// A packed string's element is made in a cell of this frame, so it is copied out to *tmp, whole in one cell

static cell *first_bad_char(query *q, cell *l, pl_ctx l_ctx, bool octet, cell *tmp, pl_ctx *h_ctx)
{
	PROLOG_LIST_HANDLER(l);

	while (is_list(l)) {
		cell *h = PROLOG_LIST_HEAD(l);
		h = deref(q, h, l_ctx);
		*h_ctx = q->latest_ctx;

		if (!is_var(h) && (!is_character(h) || (octet && (peek_char_utf8(C_STR(q, h)) > 255)))) {
			if (h != &l_h_tmp)
				return h;

			*tmp = *h;
			return tmp;
		}

		l = PROLOG_LIST_TAIL(l);
		l = deref(q, l, l_ctx);
		l_ctx = q->latest_ctx;
	}

	return NULL;
}

static bool bif_must_be_4(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_TEXT(p2,atom);
	GET_NEXT_ARG(p3,callable);
	GET_NEXT_ARG(p4,any);

	const char *src = C_STR(q, p2);

	if (!strcmp(src, "var") && !is_var(p1))
		return throw_error2(q, p1, p1_ctx, "type_error", "var", p3);
	else if (!strcmp(src, "nonvar") && is_var(p1))
		return throw_error2(q, p1, p1_ctx, "instantiation_error", "instantiated", p3);

	if (strcmp(src, "ground") && strcmp(src, "acyclic") && is_var(p1))
		return throw_error(q, p1, p1_ctx, "instantiation_error", "not_sufficiently_instantiated");

	if (!strcmp(src, "callable") && !is_callable(p1))
		return throw_error2(q, p1, p1_ctx, "type_error", "callable", p3);
	else if (!strcmp(src, "acyclic") && !is_acyclic_term(q, p1, p1_ctx))
		return throw_error(q, p1, p1_ctx, "domain_error", "acyclic_term");
	else if (!strcmp(src, "character") && !is_character(p1))
		return throw_error2(q, p1, p1_ctx, "type_error", "character", p3);
	else if (!strcmp(src, "chars")) {
		bool is_partial;

		if (!check_list(q, p1, p1_ctx, &is_partial, NULL) && !is_partial)
			return throw_error(q, p1, p1_ctx, "type_error", "list");

		if (has_vars(q, p1, p1_ctx))
			return throw_error(q, p1, p1_ctx, "instantiation_error", "not_sufficiently_instantiated");

		q->suspect = p1;

		if (!is_chars(q, p1, p1_ctx))
			return throw_error2(q, q->suspect, p1_ctx, "type_error", "character", p3);
	} else if (!strcmp(src, "boolean") && !is_boolean(p1))
		return throw_error2(q, p1, p1_ctx, "type_error", "boolean", p3);
	else if (!strcmp(src, "atom") && !is_iso_atom(p1))
		return throw_error2(q, p1, p1_ctx, "type_error", "atom", p3);
	else if (!strcmp(src, "atomic") && !is_iso_atomic(p1))
		return throw_error2(q, p1, p1_ctx, "type_error", "atomic", p3);
	else if (!strcmp(src, "not_less_than_zero") && !is_integer(p1))
		return throw_error2(q, p1, p1_ctx, "type_error", "integer", p3);
	else if (!strcmp(src, "not_less_than_zero") && is_negative(p1))
		return throw_error2(q, p1, p1_ctx, "domain_error", "not_less_than_zero", p3);
	else if (!strcmp(src, "integer") && !is_integer(p1))
		return throw_error2(q, p1, p1_ctx, "type_error", "integer", p3);
	else if (!strcmp(src, "float") && !is_float(p1))
		return throw_error2(q, p1, p1_ctx, "type_error", "float", p3);
	else if (!strcmp(src, "number") && !is_number(p1))
		return throw_error2(q, p1, p1_ctx, "type_error", "number", p3);
	else if (!strcmp(src, "ground")) {
		if (has_vars(q, p1, p1_ctx))
			return throw_error2(q, p1, p1_ctx, "instantiation_error", "ground", p3);
	} else if (!strcmp(src, "compound") && !is_structure(p1))
		return throw_error2(q, p1, p1_ctx, "type_error", "compound", p3);
	else if (!strcmp(src, "list")) {
		bool is_partial;

		if (!check_list(q, p1, p1_ctx, &is_partial, NULL)) {
			if (is_partial)
				return throw_error(q, p1, p1_ctx, "instantiation_error", "list");
			else
				return throw_error(q, p1, p1_ctx, "type_error", "list");
		}
	} else if (!strcmp(src, "list_or_partial_list")) {
		bool is_partial;

		if (!check_list(q, p1, p1_ctx, &is_partial, NULL) && !is_partial)
			return throw_error2(q, p1, p1_ctx, "type_error", "list", p3);
	} else if (!strcmp(src, "predicate_indicator")) {
		bool has_var;

		if (!is_predicate_indicator(q, p1, p1_ctx, &has_var)) {
			if (has_var)
				return throw_error(q, p1, p1_ctx, "instantiation_error", "not_sufficiently_instantiated");

			return throw_error2(q, p1, p1_ctx, "type_error", "predicate_indicator", p3);
		}
	} else if (!strcmp(src, "pair")) {
		if (!is_compound(p1) || (get_arity(p1) != 2))
			return throw_error(q, p1, p1_ctx, "type_error", "pair");
		if (!is_named(p1, g_minus_s))
			return throw_error(q, p1, p1_ctx, "type_error", "pair");
	}

	return true;
}

static bool do_must_be_2(query *q, cell *p2, pl_ctx p2_ctx, cell *p1, pl_ctx p1_ctx)
{
	CHECKED(end_text(q, &p2));
	const char *src = C_STR(q, p2);

	if (!strcmp(src, "var") && !is_var(p1))
		return throw_error(q, p1, p1_ctx, "type_error", "var");
	else if (!strcmp(src, "nonvar") && is_var(p1))
		return throw_error(q, p1, p1_ctx, "instantiation_error", "instantiated");

	if (strcmp(src, "var") && strcmp(src, "ground") && strcmp(src, "acyclic") && is_var(p1))
		return throw_error(q, p1, p1_ctx, "instantiation_error", "not_sufficiently_instantiated");

	if (!strcmp(src, "callable")) {
		if (!is_callable(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "callable");
	} else if (!strcmp(src, "acyclic")) {
		if (!is_acyclic_term(q, p1, p1_ctx))
			return throw_error(q, p1, p1_ctx, "domain_error", "acyclic_term");
	} else if (!strcmp(src, "character")) {
		if (!is_character(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "character");
	} else if (!strcmp(src, "in_character")) {
		if (!is_char_or_eof(q, p1))
			return throw_error(q, p1, p1_ctx, "type_error", "in_character");
	} else if (!strcmp(src, "octet_character")) {
		if (!is_character(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "character");

		if (peek_char_utf8(C_STR(q, p1)) > 255)
			return throw_error(q, p1, p1_ctx, "domain_error", "octet_character");
	} else if (!strcmp(src, "chars") || !strcmp(src, "octet_chars")) {
		bool is_partial;

		if (!check_list(q, p1, p1_ctx, &is_partial, NULL) && !is_partial)
			return throw_error(q, p1, p1_ctx, "type_error", "list");

		// As in Scryer, a type error outranks an instantiation error, which outranks a domain error
		cell h_tmp;
		pl_ctx h_ctx;
		cell *h = first_bad_char(q, p1, p1_ctx, false, &h_tmp, &h_ctx);

		if (h)
			return throw_error(q, h, h_ctx, "type_error", "character");

		if (has_vars(q, p1, p1_ctx))
			return throw_error(q, p1, p1_ctx, "instantiation_error", "not_sufficiently_instantiated");

		if (!strcmp(src, "octet_chars") && (h = first_bad_char(q, p1, p1_ctx, true, &h_tmp, &h_ctx)))
			return throw_error(q, h, h_ctx, "domain_error", "octet_character");
	} else if (!strcmp(src, "type")) {
		bool known;
		return check_type(q, p1, p1_ctx, &known);
	} else if (!strcmp(src, "boolean")) {
		if (!is_boolean(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "boolean");
	} else if (!strcmp(src, "atom")) {
		if (!is_iso_atom(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "atom");
	} else if (!strcmp(src, "atomic")) {
		if (!is_iso_atomic(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "atomic");
	} else if (!strcmp(src, "integer")) {
		if (!is_integer(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "integer");
	} else if (!strcmp(src, "float")) {
		if (!is_float(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "float");
	} else if (!strcmp(src, "number")) {
		if (!is_number(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "number");
	} else if (!strcmp(src, "not_less_than_zero")) {
		if (!is_integer(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "integer");
		if (is_negative(p1))
			return throw_error(q, p1, p1_ctx, "domain_error", "not_less_than_zero");
	} else if (!strcmp(src, "ground")) {
		if (has_vars(q, p1, p1_ctx))
			return throw_error(q, p1, p1_ctx, "instantiation_error", "ground");
	} else if (!strcmp(src, "compound")) {
		if (!is_structure(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "compound");
	} else if (is_compound(p2) && (get_arity(p2) == 1) && !strcmp(src, "list")) {
		cell *c = p2+1;
		c = deref(q, c, p2_ctx);
		pl_ctx c_ctx = q->latest_ctx;
		bool is_partial;

		if (!check_list(q, p1, p1_ctx, &is_partial, NULL))
			return throw_error(q, p1, p1_ctx, "type_error", "list");

		cell *l = p1;
		pl_ctx l_ctx = p1_ctx;
		PROLOG_LIST_HANDLER(l);

		while (is_iso_list(l)) {
			cell *h = PROLOG_LIST_HEAD(l);
			h = deref(q, h, l_ctx);
			pl_ctx h_ctx = q->latest_ctx;

			// A caught error comes back true, so did_throw tells it from a good element

			bool ok = do_must_be_2(q, c, c_ctx, h, h_ctx);

			if (!ok || q->did_throw)
				return ok;

			l = PROLOG_LIST_TAIL(l);
			l = deref(q, l, l_ctx);
			l_ctx = q->latest_ctx;
		}
	} else if (!strcmp(src, "list")) {
		bool is_partial;

		if (!check_list(q, p1, p1_ctx, &is_partial, NULL)) {
			if (is_partial)
				return throw_error(q, p1, p1_ctx, "instantiation_error", "list");
			else
				return throw_error(q, p1, p1_ctx, "type_error", "list");
		}
	} else if (!strcmp(src, "list_or_partial_list")) {
		bool is_partial;

		if (!check_list(q, p1, p1_ctx, &is_partial, NULL) && !is_partial)
			return throw_error(q, p1, p1_ctx, "type_error", "list");
	} else if (!strcmp(src, "predicate_indicator")) {
		bool has_var;

		if (!is_predicate_indicator(q, p1, p1_ctx, &has_var)) {
			if (has_var)
				return throw_error(q, p1, p1_ctx, "instantiation_error", "not_sufficiently_instantiated");

			return throw_error(q, p1, p1_ctx, "type_error", "predicate_indicator");
		}
	} else if (!strcmp(src, "pair")) {
		if (!is_compound(p1) || (get_arity(p1) != 2))
			return throw_error(q, p1, p1_ctx, "type_error", "pair");
		if (!is_named(p1, g_minus_s))
			return throw_error(q, p1, p1_ctx, "type_error", "pair");
	} else if (!strcmp(src, "assoc")) {
		if (!is_callable(p1) || strcmp(C_STR(q, p1), "t") || (get_arity(p1) && (get_arity(p1) != 5)))
			return throw_error(q, p1, p1_ctx, "type_error", "assoc");
	}

	return true;
}

static bool bif_must_be_2(query *q)
{
	GET_FIRST_ARG(p2,any);
	GET_NEXT_ARG(p1,any);

	bool known, ok = check_type(q, p2, p2_ctx, &known);

	if (!known)
		return ok;

	return do_must_be_2(q, p2, p2_ctx, p1, p1_ctx);
}

static bool bif_can_be_4(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_TEXT(p2,atom);
	GET_NEXT_ARG(p3,callable);
	GET_NEXT_ARG(p4,any);

	if (is_var(p1))
		return true;

	const char *src = C_STR(q, p2);

	if (!strcmp(src, "callable") && !is_callable(p1))
		return throw_error2(q, p1, p1_ctx, "type_error", "callable", p3);
	else if (!strcmp(src, "character") && !is_character(p1))
		return throw_error2(q, p1, p1_ctx, "type_error", "character", p3);
	else if (!strcmp(src, "boolean") && !is_boolean(p1))
		return throw_error2(q, p1, p1_ctx, "type_error", "boolean", p3);
	else if (!strcmp(src, "atom") && !is_iso_atom(p1))
		return throw_error2(q, p1, p1_ctx, "type_error", "atom", p3);
	else if (!strcmp(src, "atomic") && !is_iso_atomic(p1))
		return throw_error2(q, p1, p1_ctx, "type_error", "atomic", p3);
	else if (!strcmp(src, "integer") && !is_integer(p1))
		return throw_error2(q, p1, p1_ctx, "type_error", "integer", p3);
	else if (!strcmp(src, "float") && !is_float(p1))
		return throw_error2(q, p1, p1_ctx, "type_error", "float", p3);
	else if (!strcmp(src, "number") && !is_number(p1))
		return throw_error2(q, p1, p1_ctx, "type_error", "number", p3);
	else if (!strcmp(src, "compound") && !is_structure(p1))
		return throw_error2(q, p1, p1_ctx, "type_error", "compound", p3);
	else if (!strcmp(src, "term") && is_cyclic_term(q, p1, p1_ctx))
		return throw_error(q, p1, p1_ctx, "type_error", "term");
	else if (!strcmp(src, "list") || !strcmp(src, "list_or_partial_list")) {
		bool is_partial;

		// A partial list can still become a list, as can_be/2 has it
		if (!check_list(q, p1, p1_ctx, &is_partial, NULL) && !is_partial)
			return throw_error2(q, p1, p1_ctx, "type_error", "list", p3);
	} else if (!strcmp(src, "not_less_than_zero") && !is_integer(p1)) {
		return throw_error2(q, p1, p1_ctx, "type_error", "integer", p3);
	} else if (!strcmp(src, "not_less_than_zero") && is_negative(p1)) {
		return throw_error2(q, p1, p1_ctx, "domain_error", "not_less_than_zero", p3);
	} else if (!strcmp(src, "predicate_indicator")) {
		bool has_var;

		if (!is_predicate_indicator(q, p1, p1_ctx, &has_var) && !has_var)
			return throw_error(q, p1, p1_ctx, "type_error", "predicate_indicator");
	} else if (!strcmp(src, "pair")) {
		if (!is_compound(p1) || (get_arity(p1) != 2))
			return throw_error(q, p1, p1_ctx, "type_error", "pair");
		if (!is_named(p1, g_minus_s))
			return throw_error(q, p1, p1_ctx, "type_error", "pair");
	}

	return true;
}

// Scryer's can_be/2: Term is a variable, or can become Type once its variables are bound

static bool bif_can_be_2(query *q)
{
	GET_FIRST_TEXT(p2,any);
	GET_NEXT_ARG(p1,any);

	// list(Type) is must_be/2's, as SWI has it; Scryer's can_be/2 has no such type
	if (is_compound(p2))
		return throw_error(q, p2, p2_ctx, "type_error", "type");

	bool known, ok = check_type(q, p2, p2_ctx, &known);

	if (!known)
		return ok;

	if (is_var(p1))
		return true;

	const char *src = C_STR(q, p2);

	if (!strcmp(src, "callable") && !is_callable(p1))
		return throw_error(q, p1, p1_ctx, "type_error", "callable");
	else if (!strcmp(src, "character") && !is_character(p1))
		return throw_error(q, p1, p1_ctx, "type_error", "character");
	else if (!strcmp(src, "in_character") && !is_char_or_eof(q, p1))
		return throw_error(q, p1, p1_ctx, "type_error", "in_character");
	else if (!strcmp(src, "octet_character") && !is_character(p1))
		return throw_error(q, p1, p1_ctx, "type_error", "character");
	else if (!strcmp(src, "octet_character") && (peek_char_utf8(C_STR(q, p1)) > 255))
		return throw_error(q, p1, p1_ctx, "domain_error", "octet_character");
	else if (!strcmp(src, "type")) {
		cell *c = p1;
		pl_ctx c_ctx = p1_ctx;

		while (is_compound(c) && (get_arity(c) == 1) && !strcmp(C_STR(q, c), "list")) {
			c = deref(q, FIRST_ARG(c), c_ctx);
			c_ctx = q->latest_ctx;
		}

		// list(_) can still become a type
		if (is_var(c))
			return true;

		bool known;
		return check_type(q, p1, p1_ctx, &known);
	} else if (!strcmp(src, "boolean") && !is_boolean(p1))
		return throw_error(q, p1, p1_ctx, "type_error", "boolean");
	else if (!strcmp(src, "atom") && !is_iso_atom(p1))
		return throw_error(q, p1, p1_ctx, "type_error", "atom");
	else if (!strcmp(src, "atomic") && !is_iso_atomic(p1))
		return throw_error(q, p1, p1_ctx, "type_error", "atomic");
	else if (!strcmp(src, "integer") && !is_integer(p1))
		return throw_error(q, p1, p1_ctx, "type_error", "integer");
	else if (!strcmp(src, "float") && !is_float(p1))
		return throw_error(q, p1, p1_ctx, "type_error", "float");
	else if (!strcmp(src, "number") && !is_number(p1))
		return throw_error(q, p1, p1_ctx, "type_error", "number");
	else if (!strcmp(src, "compound") && !is_structure(p1))
		return throw_error(q, p1, p1_ctx, "type_error", "compound");
	else if (!strcmp(src, "term") && is_cyclic_term(q, p1, p1_ctx))
		return throw_error(q, p1, p1_ctx, "type_error", "term");
	else if (!strcmp(src, "acyclic") && is_cyclic_term(q, p1, p1_ctx))
		return throw_error(q, p1, p1_ctx, "domain_error", "acyclic_term");
	else if (!strcmp(src, "var"))
		return throw_error(q, p1, p1_ctx, "type_error", "var");
	else if (!strcmp(src, "list") || !strcmp(src, "list_or_partial_list")) {
		bool is_partial;

		if (!check_list(q, p1, p1_ctx, &is_partial, NULL) && !is_partial)
			return throw_error(q, p1, p1_ctx, "type_error", "list");
	} else if (!strcmp(src, "chars") || !strcmp(src, "octet_chars")) {
		bool is_partial;

		if (!check_list(q, p1, p1_ctx, &is_partial, NULL) && !is_partial)
			return throw_error(q, p1, p1_ctx, "type_error", "list");

		cell h_tmp;
		pl_ctx h_ctx;
		cell *h = first_bad_char(q, p1, p1_ctx, false, &h_tmp, &h_ctx);

		if (h)
			return throw_error(q, h, h_ctx, "type_error", "character");

		if (!strcmp(src, "octet_chars") && (h = first_bad_char(q, p1, p1_ctx, true, &h_tmp, &h_ctx)))
			return throw_error(q, h, h_ctx, "domain_error", "octet_character");
	} else if (!strcmp(src, "not_less_than_zero") && !is_integer(p1)) {
		// Not is_number: a float passed, so succ(X, 1.5) fell through to an instantiation error
		return throw_error(q, p1, p1_ctx, "type_error", "integer");
	} else if (!strcmp(src, "not_less_than_zero") && is_negative(p1)) {
		return throw_error(q, p1, p1_ctx, "domain_error", "not_less_than_zero");
	} else if (!strcmp(src, "predicate_indicator")) {
		bool has_var;

		if (!is_predicate_indicator(q, p1, p1_ctx, &has_var) && !has_var)
			return throw_error(q, p1, p1_ctx, "type_error", "predicate_indicator");
	} else if (!strcmp(src, "pair")) {
		if (!is_compound(p1) || (get_arity(p1) != 2))
			return throw_error(q, p1, p1_ctx, "type_error", "pair");
		if (!is_named(p1, g_minus_s))
			return throw_error(q, p1, p1_ctx, "type_error", "pair");
	} else if (!strcmp(src, "assoc")) {
		if (!is_callable(p1) || strcmp(C_STR(q, p1), "t") || (get_arity(p1) && (get_arity(p1) != 5)))
			return throw_error(q, p1, p1_ctx, "type_error", "assoc");
	}

	return true;
}

static bool bif_sys_skip_max_list_4(query *q)
{
	GET_FIRST_ARG(p1,integer_or_var);
	GET_NEXT_ARG(p2,integer_or_var);
	GET_NEXT_ARG(p3,any);
	GET_NEXT_ARG(p4,any);

	if (is_integer(p2) && is_negative(p2))
		return throw_error(q, p2, p2_ctx, "domain_error", "not_less_than_zero");

	if (is_atomic(p3) && !is_string(p3)) {
		cell tmp;
		make_int(&tmp, 0);
		return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx)
			&& unify(q, p3, p3_ctx, p4, p4_ctx);
	}

	pl_int skip=0, max = is_smallint(p2) ? get_smallint(p2) : PL_INT_MAX;
	pl_ctx c_ctx = p3_ctx;
	cell tmp = {0};
	cell *c = skip_max_list(q, p3, &c_ctx, max, &skip, &tmp);

	if (!c) {
		c_ctx = p3_ctx;
		c = p3;
	}

	bool ok = unify(q, p4, p4_ctx, c, c_ctx);

	if (ok != true)
		return ok;


	unshare_cell(&tmp);

	if (!is_iso_list_or_nil(c) && !(is_cstring(c) && !strcmp(C_STR(q,c), "[]")) && !is_var(c)) {
		make_int(&tmp, -1);
		unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	}

	make_int(&tmp, skip);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

// flag/3 keys as SWI has them: an atom, an integer, or a compound by name/arity.

static bool flag_key(query *q, cell *c, pl_ctx c_ctx, char *buf, size_t len)
{
	if (is_var(c))
		return throw_error(q, c, c_ctx, "instantiation_error", "key");

	CHECKED(end_text(q, &c));

	if (is_atom(c))
		snprintf(buf, len, "a%s", C_STR(q, c));
	else if (is_smallint(c))
		snprintf(buf, len, "i%"PRId64"", (int64_t)get_smallint(c));
	else if (is_compound(c))
		snprintf(buf, len, "c%s/%u", C_STR(q, c), (unsigned)get_arity(c));
	else
		return throw_error(q, c, c_ctx, "type_error", "key");

	return true;
}

static bool flag_value_eq(const cell *a, const cell *b)
{
	if (is_float(a) && is_float(b))
		return a->val_float == b->val_float;

	if (is_smallint(a) && is_smallint(b))
		return get_smallint(a) == get_smallint(b);

	return is_atom(a) && is_atom(b) && (a->val_off == b->val_off);
}

// '$flag_get'(+Key, -Value): 0 for a flag never set.

static bool bif_sys_flag_get_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	char key[1024];

	bool ok = flag_key(q, p1, p1_ctx, key, sizeof(key));

	if (!ok || q->did_throw)		// a caught error comes back true
		return ok;

	cell tmp, *val;
	make_int(&tmp, 0);
	prolog_lock(q->pl);

	if (sl_get(q->pl->flagtab, key, (void*)&val))
		tmp = *val;

	prolog_unlock(q->pl);
	return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
}

// '$flag_cas'(+Key, +Old, +New): set New only if the value is still Old,
// so flag/3 can evaluate outside any lock and retry when it lost a race.

static bool bif_sys_flag_cas_3(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,any);
	char key[1024];

	bool ok = flag_key(q, p1, p1_ctx, key, sizeof(key));

	if (!ok || q->did_throw)		// a caught error comes back true
		return ok;

	cell v;

	if (is_atom(p3))
		make_atom(&v, intern_text(q->pl, p3));
	else if (is_smallint(p3))
		make_int(&v, get_smallint(p3));
	else if (is_float(p3))
		make_float(&v, p3->val_float);
	else if (is_number(p3))
		return throw_error(q, p3, p3_ctx, "representation_error", "int64_t");
	else
		return throw_error(q, p3, p3_ctx, "type_error", "flag_value");

	cell zero, *cur = &zero;
	make_int(&zero, 0);
	prolog_lock(q->pl);
	sl_get(q->pl->flagtab, key, (void*)&cur);

	if (!flag_value_eq(cur, p2)) {
		prolog_unlock(q->pl);
		return false;
	}

	if (cur != &zero) {
		*cur = v;
		prolog_unlock(q->pl);
		return true;
	}

	char *k = TPL_strdup(key);
	cell *val = TPL_malloc(sizeof(cell));

	if (!k || !val) {
		prolog_unlock(q->pl);
		TPL_free(k);
		TPL_free(val);
		return throw_error(q, p1, p1_ctx, "resource_error", "memory");
	}

	*val = v;
	sl_set(q->pl->flagtab, k, val);
	prolog_unlock(q->pl);
	return true;
}

// The goal count call_with_inference_limit/3 limits, and the limit in force.

static bool bif_sys_inferences_1(query *q)
{
	GET_FIRST_ARG(p1,var);
	cell tmp;
	make_int(&tmp, (pl_int)q->total_goals);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

static bool bif_sys_inference_limit_1(query *q)
{
	GET_FIRST_ARG(p1,var);
	cell tmp;
	make_int(&tmp, (pl_int)q->inference_limit);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

// '$start_inference_limit'(+Limit, +Old, -New): count from here, just as
// the goal starts, with room for the goals call_with_inference_limit/3
// itself runs after the goal exits, and never past an outer limit.

#define INFERENCE_LIMIT_TAIL 20

static bool bif_sys_start_inference_limit_3(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_ARG(p2,integer);
	GET_NEXT_ARG(p3,var);
	uint64_t limit = q->total_goals + (uint64_t)clamp_int(p1, 0, PL_INT_MAX / 2) + INFERENCE_LIMIT_TAIL;
	uint64_t old = (uint64_t)clamp_int(p2, 0, PL_INT_MAX);

	if (old && (old < limit))
		limit = old;

	q->inference_limit = limit;
	q->goal_trap = goal_trap_armed(q);
	cell tmp;
	make_int(&tmp, (pl_int)limit);
	return unify(q, p3, p3_ctx, &tmp, q->st.cur_ctx);
}

// '$pause_inference_limit'(+Old, -Rest): the goal has exited, so stop
// charging it, put the outer limit back, and keep what it has left for a retry.

static bool bif_sys_pause_inference_limit_2(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_ARG(p2,var);
	uint64_t rest = q->inference_limit > q->total_goals ? q->inference_limit - q->total_goals : 0;
	q->inference_limit = (uint64_t)get_smallint(p1);
	q->goal_trap = goal_trap_armed(q);
	cell tmp;
	make_int(&tmp, (pl_int)rest);
	return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
}

// '$restore_inference_limit'(+Old): after an inner limit was exceeded, an
// outer one already passed gets the same room, so its own wrapper can finish.

static bool bif_sys_restore_inference_limit_1(query *q)
{
	GET_FIRST_ARG(p1,integer);
	uint64_t old = (uint64_t)get_smallint(p1);

	if (old && (old < q->total_goals + INFERENCE_LIMIT_TAIL))
		old = q->total_goals + INFERENCE_LIMIT_TAIL;

	q->inference_limit = old;
	q->goal_trap = goal_trap_armed(q);
	return true;
}

static bool bif_sys_set_inference_limit_1(query *q)
{
	GET_FIRST_ARG(p1,integer);
	q->inference_limit = is_smallint(p1) && (get_smallint(p1) > 0) ? (uint64_t)get_smallint(p1) : 0;
	q->goal_trap = goal_trap_armed(q);
	return true;
}

// Bytes from the OS random source; never a seeded PRNG, so fail rather than fall back.

bool os_random_bytes(unsigned char *buf, size_t len)
{
#if defined(_WIN32)
	while (len) {
		unsigned r;

		if (rand_s(&r))
			return false;

		for (unsigned i = 0; (i < sizeof(r)) && len; i++, len--, r >>= 8)
			*buf++ = r & 0xFF;
	}
#elif defined(__ANDROID__)
	arc4random_buf(buf, len);			// bionic has getentropy only from API 28
#elif TPL_FREESTANDING || defined(__riscos__)		// tpl_features.h always defines it, as 0 or 1
	(void) buf;							// no OS random source to ask
	(void) len;
	return false;
#elif defined(__GLIBC__) && (__GLIBC__ < 2 || (__GLIBC__ == 2 && __GLIBC_MINOR__ < 25))
	int fd = open("/dev/urandom", O_RDONLY | O_CLOEXEC);	// getentropy arrived in glibc 2.25

	if (fd < 0)
		return false;

	while (len) {
		ssize_t n = read(fd, buf, len);

		if ((n < 0) && (errno == EINTR))
			continue;

		if (n <= 0) {
			close(fd);
			return false;
		}

		buf += n;
		len -= n;
	}

	close(fd);
#else
	while (len) {
		size_t n = len < 256 ? len : 256;		// getentropy's per-call limit

		if (getentropy(buf, n))
			return false;

		buf += n;
		len -= n;
	}
#endif

	return true;
}

static bool bif_crypto_n_random_bytes_2(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_ARG(p2,list_or_var);
	GET_INT(n, p1, 1, INT_MAX, "domain_error", "not_less_than_zero", "resource_error", "memory");
	unsigned char *bytes = TPL_malloc(n);
	CHECKED(bytes);

	if (!os_random_bytes(bytes, n)) {
		TPL_free(bytes);
		return throw_error(q, p1, p1_ctx, "system_error", "random_source");
	}

	CHECKED(init_tmp_heap(q), TPL_free(bytes));

	for (int i = 0; i < n; i++) {
		cell tmp;
		make_int(&tmp, bytes[i]);
		append_list(q, &tmp);
	}

	TPL_free(bytes);

	cell *l = end_list(q);
	CHECKED(l);
	return unify(q, p2, p2_ctx, l, q->st.cur_ctx);
}

// One code of sha_hash/3's data: as UTF-8, or with octet as a byte, refusing a code over 255.

#define SHA_PUT(pr, ch, octet, err) {				\
	if (!(octet))									\
		SB_putchar(pr, ch)							\
	else if (((ch) < 0) || ((ch) > 255))			\
		err = "representation_error";				\
	else {											\
		char b_ = (char)(ch);						\
		SB_strcatn(pr, &b_, 1);						\
	}												\
}

// An error the hash predicates' helpers found: its type, what it's about and the culprit, for the caller to raise.

typedef struct { const char *type, *what; cell *c; pl_ctx c_ctx; } sha_err;

static bool sha_fail(sha_err *e, const char *type, const char *what, cell *c, pl_ctx c_ctx)
{
	e->type = type, e->what = what, e->c = c, e->c_ctx = c_ctx;
	return false;
}

// sha_hash/3 and hmac_sha/4's options: algorithm(A) into *sha as 1, 256, 384 or 512, all but sha1 needing TLS and
// hmac_sha/4 taking only sha1 and sha256 as SWI does, and encoding(utf8|octet). Others are skipped, as in SWI.

static bool sha_options(query *q, cell *p3, pl_ctx p3_ctx, bool hmac, unsigned *sha, bool *octet, sha_err *e)
{
	PROLOG_LIST_HANDLER(p3);

	while (is_iso_list(p3)) {
		cell *h = PROLOG_LIST_HEAD(p3);
		h = deref(q, h, p3_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		if (is_var(h))
			return sha_fail(e, "instantiation_error", "not_sufficiently_instantiated", h, h_ctx);

		if (is_compound(h) && (get_arity(h) == 1)) {
			cell *arg = h+1;
			arg = deref(q, arg, h_ctx);
			pl_ctx arg_ctx = q->latest_ctx;
			bool is_algo = !CMP_STRING_TO_CSTR(q, h, "algorithm"), is_enc = !CMP_STRING_TO_CSTR(q, h, "encoding");

			if ((is_algo || is_enc) && is_var(arg))
				return sha_fail(e, "instantiation_error", "not_sufficiently_instantiated", arg, arg_ctx);

			if (is_algo) {
				if (is_atom(arg) && !CMP_STRING_TO_CSTR(q, arg, "sha1"))
					*sha = 1;
#if TPL_FEATURE_TLS
				else if (is_atom(arg) && !CMP_STRING_TO_CSTR(q, arg, "sha256"))
					*sha = 256;
				else if (!hmac && is_atom(arg) && !CMP_STRING_TO_CSTR(q, arg, "sha384"))
					*sha = 384;
				else if (!hmac && is_atom(arg) && !CMP_STRING_TO_CSTR(q, arg, "sha512"))
					*sha = 512;
#endif
				else
					return sha_fail(e, "domain_error", "algorithm", arg, arg_ctx);
			} else if (is_enc) {
				if (is_atom(arg) && !CMP_STRING_TO_CSTR(q, arg, "utf8"))
					*octet = false;
				else if (is_atom(arg) && !CMP_STRING_TO_CSTR(q, arg, "octet"))
					*octet = true;
				else
					return sha_fail(e, "domain_error", "encoding", arg, arg_ctx);
			}
		}

		p3 = PROLOG_LIST_TAIL(p3);
		p3 = deref(q, p3, p3_ctx);
		p3_ctx = q->latest_ctx;
	}

	if (is_var(p3))
		return sha_fail(e, "instantiation_error", "not_sufficiently_instantiated", p3, p3_ctx);
	else if (!is_nil(p3))
		return sha_fail(e, "type_error", "list", p3, p3_ctx);

	return true;
}

// The bytes the hash predicates take for Data, and base64/3 for a Base64 list: an atom, a string, or a list of codes
// or chars, as its UTF-8, or with octet one byte per code. Into *out, which the caller frees.

static bool sha_text(query *q, cell *p1, pl_ctx p1_ctx, bool octet, char **out, size_t *outlen, sha_err *e)
{
	if (is_var(p1))
		return sha_fail(e, "instantiation_error", "not_sufficiently_instantiated", p1, p1_ctx);

	SB(pr);
	const char *err = NULL;
	cell *culprit = p1;
	pl_ctx culprit_ctx = p1_ctx;

	if (is_nil(p1)) {
	} else if (is_atom(p1) && !is_bytes(p1) && !octet) {
		SB_strcatn(pr, C_STR(q, p1), C_STRLEN(q, p1));
	} else if (is_atom(p1) && !is_bytes(p1)) {
		const char *s = C_STR(q, p1), *end = s + C_STRLEN(q, p1);

		while (!err && (s < end)) {
			int ch = get_char_utf8_to(&s, end);
			SHA_PUT(pr, ch, true, err);
		}
	} else if (is_list(p1)) {
		cell *l = p1;
		pl_ctx l_ctx = p1_ctx;
		bool is_partial;

		if (is_iso_list(p1) && !check_list(q, p1, p1_ctx, &is_partial, NULL) && !is_partial)
			err = "type_error";				// cyclic or improper, so the walk below never starts

		PROLOG_LIST_HANDLER(l);

		while (!err && is_list(l)) {
			cell *h = PROLOG_LIST_HEAD(l);
			h = deref(q, h, l_ctx);

			if (is_var(h)) {
				err = "instantiation_error";
				culprit = h, culprit_ctx = q->latest_ctx;
			} else if (is_smallint(h) && (get_smallint(h) >= 0) && (get_smallint(h) <= MAX_CODEPOINT)) {
				int ch = (int)get_smallint(h);
				SHA_PUT(pr, ch, octet, err);
			} else if (is_atom(h) && C_STRLEN(q, h) && (len_char_utf8(C_STR(q, h)) == C_STRLEN(q, h))) {
				int ch = peek_char_utf8(C_STR(q, h));
				SHA_PUT(pr, ch, octet, err);
			} else {
				err = "type_error";
				culprit = h, culprit_ctx = q->latest_ctx;
			}

			l = PROLOG_LIST_TAIL(l);
			l = deref(q, l, l_ctx);
			l_ctx = q->latest_ctx;
		}

		if (!err && is_var(l))
			err = "instantiation_error";
		else if (!err && !is_nil(l))
			err = "type_error";
	} else {
		err = "type_error";
	}

	if (err) {
		SB_free(pr);

		if (!strcmp(err, "instantiation_error"))
			return sha_fail(e, err, "not_sufficiently_instantiated", culprit, culprit_ctx);
		else if (!strcmp(err, "representation_error"))
			return sha_fail(e, err, "encoding", p1, p1_ctx);
		else
			return sha_fail(e, err, "string", culprit, culprit_ctx);
	}

	*outlen = SB_strlen(pr);
	*out = TPL_malloc(*outlen + 1);

	if (*out)
		memcpy(*out, SB_cstr(pr), *outlen);

	SB_free(pr);
	return *out ? true : sha_fail(e, "resource_error", "memory", p1, p1_ctx);
}

// The same for a secret, a key or a password. An error may well be logged, so what it holds is name, not any of the
// text; tmp is for it to refer to.

static bool secret_text(query *q, const char *name, cell *p1, pl_ctx p1_ctx, bool octet, char **out, size_t *outlen, cell *tmp, sha_err *e)
{
	if (sha_text(q, p1, p1_ctx, octet, out, outlen, e))
		return true;

	if (!is_var(e->c)) {
		make_atom(tmp, new_atom(q->pl, name));
		e->c = tmp, e->c_ctx = q->st.cur_ctx;
	}

	return false;
}

// The digest of data with algorithm sha (1, 256, 384 or 512), an HMAC when key isn't NULL: its length, 0 on failure.

static size_t sha_digest(unsigned sha, const char *key, size_t keylen, const char *data, size_t len, unsigned char *out)
{
	if (sha == 1) {
		if (key)
			hmac_sha1(key, keylen, data, len, out);
		else
			sha1(data, len, out);

		return SHA1_DIGEST_LEN;
	}

#if TPL_FEATURE_TLS
	return tls_hash(sha == 256 ? TLS_SHA256 : sha == 384 ? TLS_SHA384 : TLS_SHA512, key, keylen, data, len, out);
#else
	return 0;
#endif
}

// Unify p with the bytes as a list of integers.

static bool unify_bytes(query *q, cell *p, pl_ctx p_ctx, const unsigned char *b, size_t len)
{
	CHECKED(init_tmp_heap(q));

	for (size_t i = 0; i < len; i++) {
		cell tmp;
		make_int(&tmp, b[i]);
		append_list(q, &tmp);
	}

	cell *l = end_list(q);
	CHECKED(l);
	return unify(q, p, p_ctx, l, q->st.cur_ctx);
}

// sha_hash(+Data, -Hash, +Options), as SWI's library(sha): Hash is the digest as a list of bytes. Data is an atom,
// a string, or a list of codes or chars, hashed as its UTF-8, or with encoding(octet) one byte per code. SHA-1 is
// built in, the default; sha256, sha384 and sha512 need TLS. Options it doesn't know are skipped, as in SWI.

static bool bif_sha_hash_3(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,list_or_nil);
	unsigned sha = 1;
	bool octet = false;
	char *data;
	size_t len;
	sha_err e;

	if (!sha_options(q, p3, p3_ctx, false, &sha, &octet, &e) || !sha_text(q, p1, p1_ctx, octet, &data, &len, &e))
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);

	unsigned char digest[64];			// SHA-512's
	size_t n = sha_digest(sha, NULL, 0, data, len, digest);
	TPL_free(data);

	if (!n)
		return throw_error(q, p1, p1_ctx, "system_error", "sha_hash");

	return unify_bytes(q, p2, p2_ctx, digest, n);
}

// hmac_sha(+Key, +Data, -Hash, +Options), as SWI's library(sha): Hash is the HMAC as a list of bytes. Key and Data
// are an atom, a string, or a list of codes or chars, one byte per code as in SWI, so a code over 255 is an error.
// algorithm(sha1), the default, is built in, and sha256 needs TLS; SWI has no others. encoding(E) is checked but, as
// in SWI, has no effect.

static bool bif_hmac_sha_4(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,any);
	GET_NEXT_ARG(p4,list_or_nil);
	unsigned sha = 1;
	bool octet = true;
	char *key = NULL, *data;
	size_t keylen, len;
	sha_err e;
	cell tmp;

	if (!secret_text(q, "key", p1, p1_ctx, true, &key, &keylen, &tmp, &e) || !sha_text(q, p2, p2_ctx, true, &data, &len, &e)) {
		TPL_free(key);
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);
	}

	if (!sha_options(q, p4, p4_ctx, true, &sha, &octet, &e)) {
		TPL_free(key);
		TPL_free(data);
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);
	}

	unsigned char digest[64];
	size_t n = sha_digest(sha, key, keylen, data, len, digest);
	TPL_free(key);
	TPL_free(data);

	if (!n)
		return throw_error(q, p1, p1_ctx, "system_error", "hmac_sha");

	return unify_bytes(q, p3, p3_ctx, digest, n);
}

// hash_atom(+Bytes, -Hex), as SWI's library(sha): the bytes as an atom of lowercase hex.

static bool bif_hash_atom_2(query *q)
{
	GET_FIRST_ARG(p1,list_or_nil);
	GET_NEXT_ARG(p2,atom_or_var);
	cell *l = p1;
	pl_ctx l_ctx = p1_ctx;
	PROLOG_LIST_HANDLER(l);
	SB(pr);

	while (is_list(l)) {
		cell *h = PROLOG_LIST_HEAD(l);
		h = deref(q, h, l_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		if (is_var(h)) {
			SB_free(pr);
			return throw_error(q, h, h_ctx, "instantiation_error", "not_sufficiently_instantiated");
		}

		if (!is_smallint(h) || (get_smallint(h) < 0) || (get_smallint(h) > 255)) {
			SB_free(pr);
			return throw_error(q, h, h_ctx, "type_error", "byte");
		}

		SB_sprintf(pr, "%02x", (unsigned)get_smallint(h));
		l = PROLOG_LIST_TAIL(l);
		l = deref(q, l, l_ctx);
		l_ctx = q->latest_ctx;
	}

	if (!is_nil(l)) {
		SB_free(pr);
		return is_var(l) ? throw_error(q, l, l_ctx, "instantiation_error", "not_sufficiently_instantiated")
			: throw_error(q, p1, p1_ctx, "type_error", "list");
	}

	cell tmp;

	if (!make_cstringn(&tmp, SB_cstr(pr), SB_strlen(pr))) {
		SB_free(pr);
		return throw_error(q, p1, p1_ctx, "resource_error", "memory");
	}

	SB_free(pr);
	bool ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

#if TPL_FEATURE_TLS
// hmac(Key): an atom or string as its UTF-8, a list of bytes as they are, a list of chars as their UTF-8. NULL if
// it's one, else the error to raise.

static const char *hmac_key(query *q, cell *k, pl_ctx k_ctx, char **key, size_t *keylen)
{
	SB(pr);

	if (is_var(k)) {
		SB_free(pr);
		return "instantiation_error";
	} else if ((is_atom(k) && !is_nil(k)) || is_string(k)) {
		SB_strcatn(pr, C_STR(q, k), C_STRLEN(q, k));
	} else {
		bool is_partial;

		if (is_iso_list(k) && !check_list(q, k, k_ctx, &is_partial, NULL) && !is_partial) {
			SB_free(pr);
			return "domain_error";			// cyclic or improper, so the walk below never starts
		}

		PROLOG_LIST_HANDLER(k);

		while (is_iso_list(k)) {
			cell *h = PROLOG_LIST_HEAD(k);
			h = deref(q, h, k_ctx);

			if (is_smallint(h) && (get_smallint(h) >= 0) && (get_smallint(h) <= 255)) {
				char ch = (char)get_smallint(h);
				SB_strcatn(pr, &ch, 1);
			} else if (is_atom(h) && C_STRLEN(q, h) && (len_char_utf8(C_STR(q, h)) == C_STRLEN(q, h))) {
				SB_strcatn(pr, C_STR(q, h), C_STRLEN(q, h));
			} else {
				SB_free(pr);
				return is_var(h) ? "instantiation_error" : "domain_error";
			}

			k = PROLOG_LIST_TAIL(k);
			k = deref(q, k, k_ctx);
			k_ctx = q->latest_ctx;
		}

		if (!is_nil(k)) {
			SB_free(pr);
			return is_var(k) ? "instantiation_error" : "domain_error";
		}
	}

	*keylen = SB_strlen(pr);
	*key = TPL_malloc(*keylen + 1);	// a key of no bytes is still a key

	if (*key)
		memcpy(*key, SB_cstr(pr), *keylen);

	SB_free(pr);
	return *key ? NULL : "resource_error";
}

// domain_error(hash_option, Option), but of an hmac, whose argument is a key, only its name.

static bool throw_hash_option(query *q, cell *h, pl_ctx h_ctx)
{
	cell tmp;

	if (is_compound(h) && !CMP_STRING_TO_CSTR(q, h, "hmac")) {
		make_atom(&tmp, h->val_off);
		h = &tmp, h_ctx = q->st.cur_ctx;
	}

	return throw_error(q, h, h_ctx, "domain_error", "hash_option");
}

// The digests crypto_data_hash/3 and crypto_data_hkdf/4 take, by SWI-Prolog's names, and Scryer's sha512_256.

static const struct { const char *name; enum tls_hash algo; } g_digests[] = {
	{"sha256", TLS_SHA256}, {"sha384", TLS_SHA384}, {"sha512", TLS_SHA512}, {"sha1", TLS_SHA1},
	{"sha224", TLS_SHA224}, {"sha512_256", TLS_SHA512_256}, {"md5", TLS_MD5}, {"ripemd160", TLS_RIPEMD160},
	{"sha3_224", TLS_SHA3_224}, {"sha3_256", TLS_SHA3_256}, {"sha3_384", TLS_SHA3_384}, {"sha3_512", TLS_SHA3_512},
	{"blake2s256", TLS_BLAKE2S256}, {"blake2b512", TLS_BLAKE2B512}, {NULL, TLS_SHA256}
};

// A digest, an HMAC when key isn't NULL, SHA-1 the built-in one as a library need not have it: its length, or 0.

static size_t crypto_digest(enum tls_hash algo, const char *key, size_t keylen, const char *data, size_t len, unsigned char *out)
{
	return algo == TLS_SHA1 ? sha_digest(1, key, keylen, data, len, out) : tls_hash(algo, key, keylen, data, len, out);
}

// The digest an algorithm names, if it's one the library has.

static bool digest_algo(query *q, cell *c, enum tls_hash *algo)
{
	unsigned char tmp[TLS_HASH_MAX];

	for (int i = 0; is_atom(c) && g_digests[i].name; i++) {
		if (!CMP_STRING_TO_CSTR(q, c, g_digests[i].name)) {
			*algo = g_digests[i].algo;
			return crypto_digest(*algo, NULL, 0, "", 0, tmp) > 0;
		}
	}

	return false;
}

// The options of crypto_data_hash/3 and crypto_context_new/2, sha256 and utf8 if not given. False for an error thrown,
// when the caller returns *thrown, true for one caught. *key, NULL but for an HMAC, is the caller's to free. With
// close_parent, crypto_open_hash_stream/3's own option is one too.

static bool hash_options(query *q, cell *l, pl_ctx l_ctx, enum tls_hash *algo, bool *octet, char **key, size_t *keylen, bool *close_parent, bool *thrown)
{
	*algo = TLS_SHA256;
	*octet = false;
	*key = NULL;
	*keylen = 0;
	PROLOG_LIST_HANDLER(l);

	while (is_list(l)) {
		cell *h = PROLOG_LIST_HEAD(l);
		h = deref(q, h, l_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		if (is_compound(h) && (get_arity(h) == 1)) {
			cell *arg = h+1;
			arg = deref(q, arg, h_ctx);
			pl_ctx arg_ctx = q->latest_ctx;

			if (!CMP_STRING_TO_CSTR(q, h, "algorithm")) {
				if (is_var(arg)) {
					cell tmp;
					make_atom(&tmp, new_atom(q->pl, "sha256"));
					unify(q, arg, arg_ctx, &tmp, q->st.cur_ctx);
					*algo = TLS_SHA256;
				} else if (!digest_algo(q, arg, algo)) {
					TPL_free(*key), *key = NULL;
					return *thrown = throw_error(q, arg, arg_ctx, "domain_error", "algorithm"), false;
				}
			} else if (!CMP_STRING_TO_CSTR(q, h, "encoding")) {
				if (is_var(arg)) {
					TPL_free(*key), *key = NULL;
					return *thrown = throw_error(q, arg, arg_ctx, "instantiation_error", "not_sufficiently_instantiated"), false;
				} else if (is_atom(arg) && !CMP_STRING_TO_CSTR(q, arg, "utf8")) {
					*octet = false;
				} else if (is_atom(arg) && !CMP_STRING_TO_CSTR(q, arg, "octet")) {
					*octet = true;
				} else {
					TPL_free(*key), *key = NULL;
					return *thrown = throw_error(q, arg, arg_ctx, "domain_error", "encoding"), false;
				}
			} else if (!CMP_STRING_TO_CSTR(q, h, "hmac")) {
				TPL_free(*key);		// the last hmac/1 given counts
				*key = NULL;

				const char *err = hmac_key(q, arg, arg_ctx, key, keylen);

				if (err && !strcmp(err, "instantiation_error"))
					return *thrown = throw_error(q, arg, arg_ctx, err, "not_sufficiently_instantiated"), false;
				else if (err && !strcmp(err, "resource_error"))
					return *thrown = throw_error(q, arg, arg_ctx, err, "memory"), false;
				else if (err)
					return *thrown = throw_hash_option(q, h, h_ctx), false;
			} else if (close_parent && !CMP_STRING_TO_CSTR(q, h, "close_parent")) {
				const bool yes = is_atom(arg) && !CMP_STRING_TO_CSTR(q, arg, "true");

				if (!yes && (!is_atom(arg) || CMP_STRING_TO_CSTR(q, arg, "false"))) {
					TPL_free(*key), *key = NULL;
					return *thrown = is_var(arg) ? throw_error(q, arg, arg_ctx, "instantiation_error", "not_sufficiently_instantiated")
						: throw_error(q, arg, arg_ctx, "type_error", "bool"), false;
				}

				*close_parent = yes;
			} else {
				TPL_free(*key), *key = NULL;
				return *thrown = throw_hash_option(q, h, h_ctx), false;
			}
		} else {
			TPL_free(*key), *key = NULL;
			return *thrown = throw_hash_option(q, h, h_ctx), false;
		}

		l = PROLOG_LIST_TAIL(l);
		l = deref(q, l, l_ctx);
		l_ctx = q->latest_ctx;
	}

	return true;
}

// A digest as a string of lowercase hex.

static bool unify_digest(query *q, cell *p, pl_ctx p_ctx, const unsigned char *digest, size_t n)
{
	char hex[(TLS_HASH_MAX*2)+1];

	for (size_t i = 0; i < n; i++)
		snprintf(hex+(i*2), 3, "%02x", digest[i]);

	cell tmp;
	make_string(&tmp, hex);
	bool ok = unify(q, p, p_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

// crypto_data_hash(+Data, -Hash, +Options): Hash is the digest as a string of lowercase hex. Data is an atom, a
// string, or a list of codes or chars, hashed as its UTF-8, or with encoding(octet) one byte per code.

static bool bif_crypto_data_hash_3(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,atom_or_var);
	GET_NEXT_ARG(p3,list_or_nil);
	enum tls_hash algo;
	bool octet, thrown = false;
	char *key, *data;
	size_t keylen, len;

	if (is_var(p1))
		return throw_error(q, p1, p1_ctx, "instantiation_error", "not_sufficiently_instantiated");

	if (!hash_options(q, p3, p3_ctx, &algo, &octet, &key, &keylen, NULL, &thrown))
		return thrown;

	sha_err e;

	if (!sha_text(q, p1, p1_ctx, octet, &data, &len, &e)) {
		TPL_free(key);
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);
	}

	unsigned char digest[TLS_HASH_MAX];
	size_t n = crypto_digest(algo, key, keylen, data, len, digest);
	TPL_free(key);
	TPL_free(data);

	if (!n)
		return throw_error(q, p1, p1_ctx, "system_error", "crypto_data_hash");

	return unify_digest(q, p2, p2_ctx, digest, n);
}

// A hash in steps. The HMAC (RFC 2104) is made here from two digests, as PSA can't copy one begun: the inner one is
// under way, and opad is the key's block for the outer one. SHA-1 is the built-in one, as in crypto_digest().

struct hash_context_ {
	tls_hash_ctx *tls;					// NULL for SHA-1
	sha1_ctx sha1;
	enum tls_hash algo;
	bool octet, hmac;
	unsigned char opad[144];			// SHA3-224's block, the longest
};

static size_t hash_block(enum tls_hash algo)
{
	switch (algo) {
	case TLS_SHA384: case TLS_SHA512: case TLS_SHA512_256: case TLS_BLAKE2B512: return 128;
	case TLS_SHA3_224: return 144;
	case TLS_SHA3_256: return 136;
	case TLS_SHA3_384: return 104;
	case TLS_SHA3_512: return 72;
	default: return 64;
	}
}

static bool hash_context_start(hash_context *h)
{
	if (h->algo == TLS_SHA1)
		sha1_init(&h->sha1);
	else
		h->tls = tls_hash_new(h->algo);

	return h->tls || (h->algo == TLS_SHA1);
}

bool hash_context_add(hash_context *h, const void *data, size_t len)
{
	if (h->tls)
		return tls_hash_update(h->tls, data, len);

	sha1_update(&h->sha1, data, len);
	return true;
}

static size_t hash_context_end(hash_context *h, unsigned char *out)
{
	if (h->tls)
		return tls_hash_final(h->tls, out);

	sha1_final(&h->sha1, out);
	return SHA1_DIGEST_LEN;
}

void hash_context_free(void *ptr)
{
	hash_context *h = ptr;

	if (!h)
		return;

	tls_hash_free(h->tls);
	tls_cleanse(h, sizeof(*h));
	TPL_free(h);
}

static hash_context *hash_context_new(enum tls_hash algo, bool octet, const char *key, size_t keylen)
{
	hash_context *h = TPL_calloc(1, sizeof(*h));

	if (!h)
		return NULL;

	h->algo = algo;
	h->octet = octet;
	h->hmac = key != NULL;
	bool ok = hash_context_start(h);

	if (ok && key) {
		const size_t block = hash_block(algo);
		unsigned char ipad[sizeof(h->opad)] = {0};

		if (keylen > block) {
			unsigned char digest[TLS_HASH_MAX];		// not ipad: PSA fills what the digest leaves of its buffer
			const size_t n = crypto_digest(algo, NULL, 0, key, keylen, digest);
			memcpy(ipad, digest, n);
			tls_cleanse(digest, sizeof(digest));
			ok = n > 0;
		} else
			memcpy(ipad, key, keylen);

		for (size_t i = 0; i < block; i++) {
			h->opad[i] = ipad[i] ^ 0x5C;
			ipad[i] ^= 0x36;
		}

		ok = ok && hash_context_add(h, ipad, block);
		tls_cleanse(ipad, sizeof(ipad));
	}

	if (!ok) {
		hash_context_free(h);
		return NULL;
	}

	return h;
}

static hash_context *hash_context_copy(const hash_context *h)
{
	hash_context *h2 = TPL_malloc(sizeof(*h2));

	if (!h2)
		return NULL;

	*h2 = *h;

	if (h->tls && !(h2->tls = tls_hash_copy(h->tls))) {
		hash_context_free(h2);
		return NULL;
	}

	return h2;
}

// The digest of what a context has had, which it goes on from as it was: its length, 0 on failure.

size_t hash_context_digest(const hash_context *h, unsigned char *out)
{
	hash_context *h2 = hash_context_copy(h);
	size_t n = h2 ? hash_context_end(h2, out) : 0;

	if (n && h->hmac) {
		tls_hash_free(h2->tls);
		h2->tls = NULL;
		n = hash_context_start(h2) && hash_context_add(h2, h->opad, hash_block(h->algo)) && hash_context_add(h2, out, n)
			? hash_context_end(h2, out) : 0;
	}

	hash_context_free(h2);
	return n;
}

// Unify p with a blob holding h, which is freed with its last reference. h is NULL if it couldn't be made.

static bool unify_hash_context(query *q, cell *p, pl_ctx p_ctx, hash_context *h)
{
	if (!h)
		return throw_error(q, p, p_ctx, "resource_error", "memory");

	cell tmp = {0};
	tmp.tag = TAG_BLOB;
	tmp.flags = FLAG_MANAGED | FLAG_BLOB_HASH;
	tmp.num_cells = 1;
	tmp.val_blob = TPL_calloc(1, sizeof(blob));

	if (!tmp.val_blob) {
		hash_context_free(h);
		return throw_error(q, p, p_ctx, "resource_error", "memory");
	}

	tmp.val_blob->ptr = (char*)h;
	tmp.val_blob->refcnt = 1;
	bool ok = unify(q, p, p_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

static bool throw_hash_context(query *q, cell *p, pl_ctx p_ctx)
{
	return is_var(p) ? throw_error(q, p, p_ctx, "instantiation_error", "not_sufficiently_instantiated")
		: throw_error(q, p, p_ctx, "type_error", "crypto_hash_context");
}

// crypto_context_new(-Context, +Options): the context of a hash of nothing yet, with crypto_data_hash/3's options. A
// context is never changed: crypto_data_context(+Data, +Context0, -Context) gives a new one with Data added, and
// crypto_context_hash(+Context, -Hash) the hash so far.

static bool bif_crypto_context_new_2(query *q)
{
	GET_FIRST_ARG(p1,var);
	GET_NEXT_ARG(p2,list_or_nil);
	enum tls_hash algo;
	bool octet, thrown = false;
	char *key;
	size_t keylen;

	if (!hash_options(q, p2, p2_ctx, &algo, &octet, &key, &keylen, NULL, &thrown))
		return thrown;

	hash_context *h = hash_context_new(algo, octet, key, keylen);

	if (key) {
		tls_cleanse(key, keylen);
		TPL_free(key);
	}

	return unify_hash_context(q, p1, p1_ctx, h);
}

static bool bif_crypto_data_context_3(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,var);
	char *data;
	size_t len;
	sha_err e;

	if (!is_hash_context(p2))
		return throw_hash_context(q, p2, p2_ctx);

	const hash_context *h0 = (const hash_context*)p2->val_blob->ptr;

	if (!sha_text(q, p1, p1_ctx, h0->octet, &data, &len, &e))
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);

	hash_context *h = hash_context_copy(h0);

	if (h && !hash_context_add(h, data, len)) {
		hash_context_free(h);
		h = NULL;
	}

	TPL_free(data);
	return unify_hash_context(q, p3, p3_ctx, h);
}

static bool bif_crypto_context_hash_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,atom_or_var);

	if (!is_hash_context(p1))
		return throw_hash_context(q, p1, p1_ctx);

	unsigned char digest[TLS_HASH_MAX];
	size_t n = hash_context_digest((const hash_context*)p1->val_blob->ptr, digest);

	if (!n)
		return throw_error(q, p1, p1_ctx, "system_error", "crypto_context_hash");

	return unify_digest(q, p2, p2_ctx, digest, n);
}

// '$crypto_stream_context'(+Stream, +Context0, -Context), for crypto_file_hash/3: the next bytes of a file added, or
// failure at its end. A piece at a time, so a time limit or a signal is seen between them.

static bool bif_sys_crypto_stream_context_3(query *q)
{
	GET_FIRST_ARG(pstr,input_stream_or_alias);
	GET_NEXT_ARG(p1,any);
	GET_NEXT_ARG(p2,var);
	stream *str = &q->pl->streams[get_input_stream(q, pstr)];
	const size_t piece = 1024*1024;

	if (!is_hash_context(p1))
		return throw_hash_context(q, p1, p1_ctx);

	unsigned char *buf = TPL_malloc(piece);
	CHECKED(buf);
	const size_t len = tpl_read(buf, piece, str);
	const int err = errno;

	if (!len) {
		TPL_free(buf);

		if (err == EINTR) {
			stream_clearerr(str);
			return throw_read_timeout(q, str);
		}

		// Not the end, or an unreadable file, such as a directory, would have the hash of an empty one

		if (stream_error(str)) {
			stream_clearerr(str);
			return throw_error(q, pstr, pstr_ctx, "system_error", err ? strerror(err) : "read");
		}

		return false;
	}

	hash_context *h = hash_context_copy((const hash_context*)p1->val_blob->ptr);

	if (h && !hash_context_add(h, buf, len)) {
		hash_context_free(h);
		h = NULL;
	}

	TPL_free(buf);
	return unify_hash_context(q, p2, p2_ctx, h);
}

// crypto_open_hash_stream(+Stream, -HashStream, +Options): reads and writes of HashStream are of Stream, and hashed.
// The options are crypto_data_hash/3's, where encoding/1 makes no odds, and close_parent(Bool), whether closing
// HashStream closes Stream. Its default is false, as SWI's is, though SWI's manual has true.

static bool bif_crypto_open_hash_stream_3(query *q)
{
	GET_FIRST_ARG(pstr,stream_or_alias);
	GET_NEXT_ARG(p1,var);
	GET_NEXT_ARG(p2,list_or_nil);
	enum tls_hash algo;
	bool octet, close_parent = false, thrown = false;
	char *key;
	size_t keylen;

	if (!hash_options(q, p2, p2_ctx, &algo, &octet, &key, &keylen, &close_parent, &thrown))
		return thrown;

	hash_context *h = hash_context_new(algo, octet, key, keylen);

	if (key) {
		tls_cleanse(key, keylen);
		TPL_free(key);
	}

	CHECKED(h);
	const int n = hash_stream_open(q, get_stream(q, pstr), h, close_parent);

	if (n < 0) {
		hash_context_free(h);
		return throw_error(q, pstr, pstr_ctx, "resource_error", "too_many_streams");
	}

	cell tmp;
	make_int(&tmp, n);
	tmp.flags |= FLAG_INT_STREAM;
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

// crypto_stream_hash(+HashStream, -Hash): the hash of what has been read from or written to it so far.

static bool bif_crypto_stream_hash_2(query *q)
{
	GET_FIRST_ARG(pstr,stream_or_alias);
	GET_NEXT_ARG(p1,atom_or_var);
	stream *str = &q->pl->streams[get_stream(q, pstr)];

	if (!str->filter)
		return throw_error(q, pstr, pstr_ctx, "type_error", "hash_stream");

	unsigned char digest[TLS_HASH_MAX];
	const size_t n = hash_stream_digest(str, digest);

	if (!n)
		return throw_error(q, pstr, pstr_ctx, "system_error", "crypto_stream_hash");

	return unify_digest(q, p1, p1_ctx, digest, n);
}

// Hex text, an atom, a string or a list of codes or chars, two digits of either case to a byte, as SWI's hex_bytes/2
// reads it: its bytes into *out, which the caller frees, or domain_error(hex_encoding, Text). With odd, an odd count
// is read with a 0 in front, as BN_hex2bn reads SWI's private scalars. *out has room for 2 * *outlen bytes.

static int hex_digit(int ch)
{
	return (ch >= '0') && (ch <= '9') ? ch - '0' : (ch >= 'a') && (ch <= 'f') ? ch - 'a' + 10
		: (ch >= 'A') && (ch <= 'F') ? ch - 'A' + 10 : -1;
}

static bool hex_text_(query *q, cell *p, pl_ctx p_ctx, bool odd, unsigned char **out, size_t *outlen, sha_err *e)
{
	char *s;
	size_t n;

	if (!sha_text(q, p, p_ctx, false, &s, &n, e))
		return false;

	if ((n % 2) && odd) {
		char *t = TPL_malloc(n + 2);

		if (t) {
			t[0] = '0';
			memcpy(t + 1, s, n);
		}

		tls_cleanse(s, n);
		TPL_free(s);

		if (!(s = t))
			return sha_fail(e, "resource_error", "memory", p, p_ctx);

		n++;
	}

	if (n % 2) {
		TPL_free(s);
		return sha_fail(e, "domain_error", "hex_encoding", p, p_ctx);
	}

	for (size_t i = 0; i < n; i += 2) {
		int hi = hex_digit((unsigned char)s[i]), lo = hex_digit((unsigned char)s[i+1]);

		if ((hi < 0) || (lo < 0)) {
			TPL_free(s);
			return sha_fail(e, "domain_error", "hex_encoding", p, p_ctx);
		}

		s[i/2] = (char)((hi << 4) | lo);
	}

	*out = (unsigned char*)s;
	*outlen = n / 2;
	return true;
}

static bool hex_text(query *q, cell *p, pl_ctx p_ctx, unsigned char **out, size_t *outlen, sha_err *e)
{
	return hex_text_(q, p, p_ctx, false, out, outlen, e);
}

// Bytes as a string of uppercase hex, as SWI gives keys and signatures.

static bool unify_hex(query *q, cell *p, pl_ctx p_ctx, const unsigned char *b, size_t len)
{
	char *hex = TPL_malloc((len*2) + 1);
	CHECKED(hex);

	for (size_t i = 0; i < len; i++)
		snprintf(hex+(i*2), 3, "%02X", b[i]);

	hex[len*2] = '\0';
	cell tmp;
	bool ok = make_stringn(&tmp, hex, len*2);
	tls_cleanse(hex, len*2);
	TPL_free(hex);

	if (!ok)
		return false;

	ok = unify(q, p, p_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

// The bytes of Data for the signing predicates, as encoding(hex), octet, utf8 or text says, enc if not given.

static bool encoded_data(query *q, cell *data, pl_ctx data_ctx, cell *opts, pl_ctx opts_ctx, const char *enc, unsigned char **out, size_t *outlen, sha_err *e)
{
	cell *l = opts;
	pl_ctx l_ctx = opts_ctx;
	PROLOG_LIST_HANDLER(l);

	while (is_iso_list(l)) {
		cell *h = PROLOG_LIST_HEAD(l);
		h = deref(q, h, l_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		if (is_var(h))
			return sha_fail(e, "instantiation_error", "not_sufficiently_instantiated", h, h_ctx);

		if (is_compound(h) && (get_arity(h) == 1) && !CMP_STRING_TO_CSTR(q, h, "encoding")) {
			cell *arg = h+1;
			arg = deref(q, arg, h_ctx);
			pl_ctx arg_ctx = q->latest_ctx;

			if (is_var(arg))
				return sha_fail(e, "instantiation_error", "not_sufficiently_instantiated", arg, arg_ctx);
			else if (is_atom(arg) && (!CMP_STRING_TO_CSTR(q, arg, "hex") || !CMP_STRING_TO_CSTR(q, arg, "octet")
				|| !CMP_STRING_TO_CSTR(q, arg, "utf8") || !CMP_STRING_TO_CSTR(q, arg, "text")) && end_text(q, &arg))
				enc = C_STR(q, arg);
			else
				return sha_fail(e, "domain_error", "encoding", arg, arg_ctx);
		}

		l = PROLOG_LIST_TAIL(l);
		l = deref(q, l, l_ctx);
		l_ctx = q->latest_ctx;
	}

	if (is_var(l))
		return sha_fail(e, "instantiation_error", "not_sufficiently_instantiated", l, l_ctx);
	else if (!is_nil(l))
		return sha_fail(e, "type_error", "list", opts, opts_ctx);

	if (!strcmp(enc, "hex"))
		return hex_text(q, data, data_ctx, out, outlen, e);

	return sha_text(q, data, data_ctx, !strcmp(enc, "octet"), (char**)out, outlen, e);
}

static bool ecdsa_data(query *q, cell *data, pl_ctx data_ctx, cell *opts, pl_ctx opts_ctx, unsigned char **out, size_t *outlen, sha_err *e)
{
	return encoded_data(q, data, data_ctx, opts, opts_ctx, "hex", out, outlen, e);
}

// domain_error(private_key, K) or public_key, for a key that won't do. An error may well be logged, so of a private key
// it names only the kind, as ec or rsa, and none of its parts. tmp is for the error to refer to.

static bool key_fail(query *q, cell *k, pl_ctx k_ctx, bool private, cell *tmp, sha_err *e)
{
	if (is_compound(k) && (get_arity(k) == 1) && !CMP_STRING_TO_CSTR(q, k, "private_key")) {
		cell *c = deref(q, k+1, k_ctx);

		if (is_compound(c)) {
			make_atom(tmp, c->val_off);
			k = tmp, k_ctx = q->st.cur_ctx;
		}
	}

	return sha_fail(e, "domain_error", private ? "private_key" : "public_key", k, k_ctx);
}

// The same in place of an error over the text of a private key's part, as that is what it holds.

static bool key_part_fail(query *q, cell *k, pl_ctx k_ctx, bool private, cell *tmp, sha_err *e)
{
	if (!strcmp(e->type, "domain_error") || (private && !strcmp(e->type, "type_error")))
		return key_fail(q, k, k_ctx, private, tmp, e);

	return false;
}

// private_key(ec(Private, Public, Curve)), or public_key(ec(_, Public, Curve)), as load_private_key/3 and
// load_public_key/2 give them: the curve's name and, for a private key, the scalar padded to the curve's length, which
// must be below the curve's order, and for a public one the point. A private key's point isn't needed to sign. The
// caller wipes key->priv, success or not.

typedef struct { const char *curve; size_t n, privlen, publen; unsigned char priv[TLS_EC_SCALAR_MAX], pub[TLS_EC_POINT_MAX]; } ec_key;

static bool ec_key_term(query *q, cell *k, pl_ctx k_ctx, bool private, ec_key *key, cell *tmp, sha_err *e)
{
	static const struct { const char *name; size_t bytes; const char *order; } curves[] = {
		{"prime256v1", 32, "ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551"},
		{"secp384r1", 48, "ffffffffffffffffffffffffffffffffffffffffffffffffc7634d81f4372ddf581a0db248b0a77aecec196accc52973"},
		{"secp521r1", 66, "01fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffa51868783bf2f966b7fcc0148f709a5d03bb5c9b8899c47aebb6fb71e91386409"},
		{NULL, 0, NULL}
	};

	const char *what = private ? "private_key" : "public_key";

	if (is_var(k))
		return sha_fail(e, "instantiation_error", "not_sufficiently_instantiated", k, k_ctx);

	if (!is_compound(k) || (get_arity(k) != 1) || CMP_STRING_TO_CSTR(q, k, what))
		return key_fail(q, k, k_ctx, private, tmp, e);

	cell *ec = deref(q, k+1, k_ctx);
	pl_ctx ec_ctx = q->latest_ctx;

	if (is_var(ec))
		return sha_fail(e, "instantiation_error", "not_sufficiently_instantiated", ec, ec_ctx);

	if (!is_compound(ec) || (get_arity(ec) != 3) || CMP_STRING_TO_CSTR(q, ec, "ec"))
		return key_fail(q, k, k_ctx, private, tmp, e);

	cell *a1 = ec+1, *a2 = a1+a1->num_cells, *a3 = a2+a2->num_cells;
	cell *d = deref(q, a1, ec_ctx);
	pl_ctx d_ctx = q->latest_ctx;
	cell *pt = deref(q, a2, ec_ctx);
	pl_ctx pt_ctx = q->latest_ctx;
	cell *c = deref(q, a3, ec_ctx);
	pl_ctx c_ctx = q->latest_ctx;

	if (is_var(c))
		return sha_fail(e, "instantiation_error", "not_sufficiently_instantiated", c, c_ctx);

	key->curve = NULL;
	const char *order = NULL;

	for (int i = 0; curves[i].name && is_atom(c); i++) {
		if (!CMP_STRING_TO_CSTR(q, c, curves[i].name))
			key->curve = curves[i].name, key->n = curves[i].bytes, order = curves[i].order;
	}

	if (!key->curve)
		return sha_fail(e, "domain_error", "ec_curve", c, c_ctx);

	unsigned char *b;
	size_t len;
	bool ok;

	if (!private) {
		if (!hex_text(q, pt, pt_ctx, &b, &len, e))
			return false;

		ok = (len == (1 + 2*key->n)) && (b[0] == 4);

		if (ok)
			memcpy(key->pub, b, len), key->publen = len;

		TPL_free(b);
		return ok ? true : key_fail(q, k, k_ctx, private, tmp, e);
	}

	if (!hex_text_(q, d, d_ctx, true, &b, &len, e))
		return key_part_fail(q, k, k_ctx, true, tmp, e);

	size_t skip = 0;

	while ((skip < len) && !b[skip])
		skip++;

	ok = (len - skip) && ((len - skip) <= key->n);

	if (ok) {
		memset(key->priv, 0, key->n - (len - skip));
		memcpy(key->priv + (key->n - (len - skip)), b + skip, len - skip);
		key->privlen = key->n;
	}

	tls_cleanse(b, len*2);
	TPL_free(b);

	for (size_t i = 0; ok && (i < key->n); i++) {
		int o = (hex_digit(order[i*2]) << 4) | hex_digit(order[i*2+1]);

		if (key->priv[i] != o) {
			ok = key->priv[i] < o;
			break;
		}

		ok = i + 1 < key->n;					// the order itself isn't a key
	}

	return ok ? true : key_fail(q, k, k_ctx, private, tmp, e);
}

// ecdsa_sign(+Key, +Data, -Signature, +Options), as SWI's library(crypto): Signature is the DER signature of Data,
// meant to be a hash, as a string of hex; encoding(Enc) says how Data is read, hex unless given, octet, utf8 or text.

static bool bif_ecdsa_sign_4(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,any);
	GET_NEXT_ARG(p4,list_or_nil);
	ec_key key;
	unsigned char *data = NULL, sig[TLS_ECDSA_SIG_MAX];
	size_t len = 0, n = 0;
	sha_err e;
	cell tmp;
	bool ok = ec_key_term(q, p1, p1_ctx, true, &key, &tmp, &e) && ecdsa_data(q, p2, p2_ctx, p4, p4_ctx, &data, &len, &e);
	bool data_ok = ok && tls_ecdsa_data_ok(key.curve, data, len);

	if (data_ok)
		n = tls_ecdsa_sign(key.curve, key.priv, key.privlen, data, len, sig);

	tls_cleanse(key.priv, sizeof(key.priv));
	TPL_free(data);

	if (!ok)
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);

	if (!data_ok)
		return throw_error(q, p2, p2_ctx, "representation_error", "ecdsa_data");

	if (!n) {
		key_fail(q, p1, p1_ctx, true, &tmp, &e);
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);
	}

	return unify_hex(q, p3, p3_ctx, sig, n);
}

// ecdsa_verify(+Key, +Data, +Signature, +Options), as SWI's library(crypto): true if Signature, DER as hex, is
// Data's under Key; a signature that isn't DER fails.

static bool bif_ecdsa_verify_4(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,any);
	GET_NEXT_ARG(p4,list_or_nil);
	ec_key key;
	unsigned char *data, *sig;
	size_t len, siglen;
	sha_err e;
	cell tmp;

	if (!ec_key_term(q, p1, p1_ctx, false, &key, &tmp, &e) || !ecdsa_data(q, p2, p2_ctx, p4, p4_ctx, &data, &len, &e))
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);

	if (!hex_text(q, p3, p3_ctx, &sig, &siglen, &e)) {
		TPL_free(data);
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);
	}

	if (!tls_ecdsa_data_ok(key.curve, data, len)) {
		TPL_free(data);
		TPL_free(sig);
		return throw_error(q, p2, p2_ctx, "representation_error", "ecdsa_data");
	}

	int ok = tls_ecdsa_verify(key.curve, key.pub, key.publen, data, len, sig, siglen);
	TPL_free(data);
	TPL_free(sig);

	if (ok < 0)
		return throw_error(q, p1, p1_ctx, "domain_error", "public_key");

	return ok == 1;
}

// RSA keys are private_key(rsa(N, E, D, P, Q, DP, DQ, QI)) and public_key(rsa(N, E, -, -, -, -, -, -)), each part hex,
// as SWI's load_private_key/3 and load_public_key/2 give them. The TLS library takes and gives them as PKCS#1 DER (RFC
// 8017, A.1), a sequence of the same integers in the same order, after a version in a private key.

#define RSA_PARTS 8

static size_t der_header(unsigned char *out, int tag, size_t len)
{
	size_t n = 0;
	out[n++] = (unsigned char)tag;

	if (len > 255)
		out[n++] = 0x82, out[n++] = (unsigned char)(len >> 8);
	else if (len > 127)
		out[n++] = 0x81;

	out[n++] = (unsigned char)len;
	return n;
}

static bool der_open(const unsigned char **p, const unsigned char *end, int tag, size_t *len)
{
	const unsigned char *s = *p;

	if (((end - s) < 2) || (*s++ != tag))
		return false;

	size_t n = *s++;

	if (n > 127) {
		size_t k = n & 127;

		if (!k || (k > 2) || ((size_t)(end - s) < k))
			return false;

		for (n = 0; k; k--)
			n = (n << 8) | *s++;
	}

	if ((size_t)(end - s) < n)
		return false;

	*p = s;
	*len = n;
	return true;
}

// The DER of a key given as a term into *der, which the caller wipes and frees, and its modulus's length into *bytes.

static bool rsa_key_term(query *q, cell *k, pl_ctx k_ctx, bool private, unsigned char **der, size_t *derlen, size_t *bytes, cell *tmp, sha_err *e)
{
	const char *what = private ? "private_key" : "public_key";

	if (is_var(k))
		return sha_fail(e, "instantiation_error", "not_sufficiently_instantiated", k, k_ctx);

	if (!is_compound(k) || (get_arity(k) != 1) || CMP_STRING_TO_CSTR(q, k, what))
		return key_fail(q, k, k_ctx, private, tmp, e);

	cell *rsa = deref(q, k+1, k_ctx);
	pl_ctx rsa_ctx = q->latest_ctx;

	if (is_var(rsa))
		return sha_fail(e, "instantiation_error", "not_sufficiently_instantiated", rsa, rsa_ctx);

	if (!is_compound(rsa) || (get_arity(rsa) != RSA_PARTS) || CMP_STRING_TO_CSTR(q, rsa, "rsa"))
		return key_fail(q, k, k_ctx, private, tmp, e);

	unsigned char *b[RSA_PARTS] = {0};
	size_t len[RSA_PARTS] = {0}, skip[RSA_PARTS] = {0};
	unsigned parts = private ? RSA_PARTS : 2, i;
	size_t body = private ? 3 : 0;
	bool ok = true;
	cell *c = rsa+1;

	for (i = 0; ok && (i < parts); i++, c += c->num_cells) {
		cell *a = deref(q, c, rsa_ctx);
		pl_ctx a_ctx = q->latest_ctx;

		if (is_atom(a) && !CMP_STRING_TO_CSTR(q, a, "-"))
			ok = key_fail(q, k, k_ctx, private, tmp, e);
		else
			ok = hex_text_(q, a, a_ctx, true, &b[i], &len[i], e) || key_part_fail(q, k, k_ctx, private, tmp, e);

		if (!ok)
			break;

		while ((skip[i] < len[i]) && !b[i][skip[i]])
			skip[i]++;

		size_t n = len[i] - skip[i];

		if (!n || (n > TLS_RSA_MAX) || (n > (len[0] - skip[0])))		// none is zero, or longer than the modulus
			ok = key_fail(q, k, k_ctx, private, tmp, e);
		else {
			unsigned char hdr[4];
			n += b[i][skip[i]] >> 7;
			body += der_header(hdr, 2, n) + n;
		}
	}

	if (ok && !(*der = TPL_malloc(body + 4)))
		ok = sha_fail(e, "resource_error", "memory", k, k_ctx);

	if (ok) {
		unsigned char *p = *der;
		p += der_header(p, 0x30, body);

		if (private)
			memcpy(p, "\x02\x01\x00", 3), p += 3;

		for (i = 0; i < parts; i++) {
			size_t n = len[i] - skip[i], pad = b[i][skip[i]] >> 7;	// a 0 keeps it from reading as negative
			p += der_header(p, 2, n + pad);

			if (pad)
				*p++ = 0;

			memcpy(p, b[i] + skip[i], n);
			p += n;
		}

		*derlen = (size_t)(p - *der);
		*bytes = len[0] - skip[0];
	}

	for (i = 0; i < parts; i++) {
		if (b[i])
			tls_cleanse(b[i], len[i]*2);

		TPL_free(b[i]);
	}

	return ok;
}

// Whether DER is a key rsa_key_term() could write: a private key of more than two primes isn't.

static bool rsa_parts(const unsigned char *der, size_t derlen, bool private, const unsigned char *part[], size_t len[])
{
	const unsigned char *p = der, *end = der + derlen;
	size_t n;

	if (!der_open(&p, end, 0x30, &n))
		return false;

	end = p + n;

	if (private && (!der_open(&p, end, 2, &n) || (n != 1) || *p++))
		return false;

	for (unsigned i = 0; i < (private ? RSA_PARTS : 2); i++) {
		if (!der_open(&p, end, 2, &n))
			return false;

		for (part[i] = p, len[i] = n, p += n; (len[i] > 1) && !*part[i]; part[i]++)
			len[i]--;
	}

	return p == end;
}

static bool crypto_option(query *q, cell *l, pl_ctx l_ctx, const char *name, cell **arg, pl_ctx *arg_ctx);

// type(T), the digest Data was made by, sha256 if not given or unbound, when *type is left for the caller to bind.

static bool rsa_type(query *q, cell *opts, pl_ctx opts_ctx, enum tls_hash *algo, size_t *size, cell **type, pl_ctx *type_ctx, sha_err *e)
{
	static const struct { const char *name; enum tls_hash algo; size_t size; } types[] = {
		{"sha1", TLS_SHA1, 20}, {"sha224", TLS_SHA224, 28}, {"sha256", TLS_SHA256, 32}, {"sha384", TLS_SHA384, 48},
		{"sha512", TLS_SHA512, 64}, {NULL, TLS_SHA256, 0}
	};

	*algo = TLS_SHA256;
	*size = 32;
	*type = NULL;
	cell *arg;
	pl_ctx arg_ctx;

	if (!crypto_option(q, opts, opts_ctx, "type", &arg, &arg_ctx))
		return true;

	*type = arg;
	*type_ctx = arg_ctx;

	if (is_var(arg))
		return true;

	for (int i = 0; is_atom(arg) && types[i].name; i++) {
		if (!CMP_STRING_TO_CSTR(q, arg, types[i].name)) {
			*algo = types[i].algo;
			*size = types[i].size;
			return true;
		}
	}

	return sha_fail(e, "domain_error", "digest_type", arg, arg_ctx);
}

static bool unify_rsa_type(query *q, cell *type, pl_ctx type_ctx)
{
	if (!type || !is_var(type))
		return true;

	cell tmp;
	make_atom(&tmp, new_atom(q->pl, "sha256"));
	return unify(q, type, type_ctx, &tmp, q->st.cur_ctx);
}

// rsa_sign(+Key, +Data, -Signature, +Options), as SWI's library(crypto): Signature is the PKCS#1 v1.5 signature, a
// string of hex, of Data, which is a hash made already, by the algorithm type(T) names: sha1, sha224, sha256 (the
// default), sha384 or sha512. encoding(Enc) says how Data is read, hex unless given, octet, utf8 or text.

static bool bif_rsa_sign_4(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,any);
	GET_NEXT_ARG(p4,list_or_nil);
	unsigned char *key, *data;
	size_t keylen, bytes, len, size;
	enum tls_hash algo;
	cell *type;
	pl_ctx type_ctx = 0;
	sha_err e;
	cell tmp;

	if (!rsa_type(q, p4, p4_ctx, &algo, &size, &type, &type_ctx, &e) || !ecdsa_data(q, p2, p2_ctx, p4, p4_ctx, &data, &len, &e))
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);

	if (len != size) {
		TPL_free(data);
		return throw_error(q, p2, p2_ctx, "domain_error", "digest_length");
	}

	if (!rsa_key_term(q, p1, p1_ctx, true, &key, &keylen, &bytes, &tmp, &e)) {
		TPL_free(data);
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);
	}

	unsigned char *sig = TPL_malloc(TLS_RSA_MAX);
	int n = sig ? tls_rsa_sign(algo, key, keylen, data, len, sig) : 0;
	tls_cleanse(key, keylen);
	TPL_free(key);
	TPL_free(data);
	CHECKED(sig);

	if (n <= 0) {
		TPL_free(sig);

		if (n < 0)
			return throw_error(q, type ? type : p4, type ? type_ctx : p4_ctx, "domain_error", "digest_type");

		key_fail(q, p1, p1_ctx, true, &tmp, &e);
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);
	}

	bool ok = unify_hex(q, p3, p3_ctx, sig, (size_t)n) && unify_rsa_type(q, type, type_ctx);
	TPL_free(sig);
	return ok;
}

// rsa_verify(+Key, +Data, +Signature, +Options), as SWI's library(crypto): true if Signature, hex, is Data's under Key,
// with the options of rsa_sign/4. Data or a signature of the wrong length fails.

static bool bif_rsa_verify_4(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,any);
	GET_NEXT_ARG(p4,list_or_nil);
	unsigned char *key, *data, *sig;
	size_t keylen, bytes, len, siglen, size;
	enum tls_hash algo;
	cell *type;
	pl_ctx type_ctx = 0;
	sha_err e;
	cell tmp;

	if (!rsa_type(q, p4, p4_ctx, &algo, &size, &type, &type_ctx, &e) || !ecdsa_data(q, p2, p2_ctx, p4, p4_ctx, &data, &len, &e))
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);

	if (!hex_text(q, p3, p3_ctx, &sig, &siglen, &e)) {
		TPL_free(data);
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);
	}

	if (!rsa_key_term(q, p1, p1_ctx, false, &key, &keylen, &bytes, &tmp, &e)) {
		TPL_free(data);
		TPL_free(sig);
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);
	}

	int ok = (len == size) && (siglen == bytes) ? tls_rsa_verify(algo, key, keylen, data, len, sig, siglen) : 0;
	TPL_free(key);
	TPL_free(data);
	TPL_free(sig);

	if (ok < 0)
		return throw_error(q, p1, p1_ctx, "domain_error", "public_key");

	return (ok == 1) && unify_rsa_type(q, type, type_ctx);
}

// '$load_ec_key'(+Bytes, +Password, +Private, -Kind, -Curve, -PrivateHex, -PublicHex, -RSA), for load_private_key/3 and
// load_public_key/2: Kind ec with the next three bound; rsa with the parts of RSA, an rsa/8 of variables, bound, those a
// public key lacks to -; or a kind with them all unbound, ec for another curve; fails if Bytes holds no key.

static bool bif_sys_load_ec_key_8(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,atom);
	GET_NEXT_ARG(p4,var);
	GET_NEXT_ARG(p5,var);
	GET_NEXT_ARG(p6,var);
	GET_NEXT_ARG(p7,var);
	GET_NEXT_ARG(p8,compound);
	bool private = !CMP_STRING_TO_CSTR(q, p3, "true");
	char *data, *pw;
	size_t len, pwlen;
	sha_err e;

	if (!sha_text(q, p1, p1_ctx, true, &data, &len, &e))
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);

	cell tmp;

	if (!secret_text(q, "password", p2, p2_ctx, false, &pw, &pwlen, &tmp, &e)) {
		TPL_free(data);
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);
	}

	char *pwz = TPL_malloc(pwlen + 1);
	unsigned char *rsa = TPL_malloc(TLS_RSA_DER_MAX);
	size_t rsalen = 0;

	if (!pwz || !rsa) {
		TPL_free(rsa);
		TPL_free(pwz);
		TPL_free(data);
		TPL_free(pw);
		return throw_error(q, p2, p2_ctx, "resource_error", "memory");
	}

	memcpy(pwz, pw, pwlen);
	pwz[pwlen] = '\0';
	const char *curve, *kind;
	unsigned char priv[TLS_EC_SCALAR_MAX], pub[TLS_EC_POINT_MAX];
	size_t privlen = 0, publen = 0;
	int r = tls_load_ec_key(data, len, pwz, private, &curve, priv, &privlen, pub, &publen, &kind, rsa, &rsalen);
	tls_cleanse(pwz, pwlen);
	tls_cleanse(pw, pwlen);
	tls_cleanse(data, len);
	TPL_free(pwz);
	TPL_free(pw);
	TPL_free(data);
	bool ok = r >= 0;

	if (ok) {
		make_atom(&tmp, new_atom(q->pl, r == 1 ? "ec" : kind));
		ok = unify(q, p4, p4_ctx, &tmp, q->st.cur_ctx);
	}

	const unsigned char *part[RSA_PARTS];
	size_t len8[RSA_PARTS];

	if (ok && (r == 3) && rsa_parts(rsa, rsalen, private, part, len8)) {
		cell *c = p8+1;
		make_atom(&tmp, new_atom(q->pl, "-"));

		for (unsigned i = 0; ok && (i < RSA_PARTS); i++, c += c->num_cells) {
			cell *a = deref(q, c, p8_ctx);
			pl_ctx a_ctx = q->latest_ctx;
			ok = private || (i < 2) ? unify_hex(q, a, a_ctx, part[i], len8[i]) : unify(q, a, a_ctx, &tmp, q->st.cur_ctx);
		}
	}

	tls_cleanse(rsa, rsalen);
	TPL_free(rsa);

	if (r == 3)
		return ok;

	// An Ed25519 key pair as SWI gives it, a PKCS#8 v2 key with its public key: its seed and public key in place.

	if (ok && (r == 2)) {
		unsigned char der[83] = {0x30, 81, 2, 1, 1, 0x30, 5, 6, 3, 43, 101, 112, 4, 34, 4, 32};
		memcpy(der + 16, priv, 32);
		memcpy(der + 48, "\x81\x21\x00", 3);
		memcpy(der + 51, pub, 32);
		ok = (!private || unify_hex(q, p6, p6_ctx, der, sizeof(der))) && unify_hex(q, p7, p7_ctx, pub, 32);
		tls_cleanse(der, sizeof(der));
		tls_cleanse(priv, sizeof(priv));
		return ok;
	}

	if (ok && r) {
		size_t skip = 0;

		while ((skip + 1 < privlen) && !priv[skip])		// as SWI gives it, without leading zero bytes
			skip++;

		make_atom(&tmp, new_atom(q->pl, curve));
		ok = unify(q, p5, p5_ctx, &tmp, q->st.cur_ctx)
			&& (!private || unify_hex(q, p6, p6_ctx, priv + skip, privlen - skip))
			&& unify_hex(q, p7, p7_ctx, pub, publen);
	}

	tls_cleanse(priv, sizeof(priv));
	return ok;
}
// The first Name(Arg) in an option list, as SWI's option/3 finds it, Arg dereferenced: false if there's none.

static bool crypto_option(query *q, cell *l, pl_ctx l_ctx, const char *name, cell **arg, pl_ctx *arg_ctx)
{
	PROLOG_LIST_HANDLER(l);

	while (is_iso_list(l)) {
		cell *h = PROLOG_LIST_HEAD(l);
		h = deref(q, h, l_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		if (is_compound(h) && (get_arity(h) == 1) && !CMP_STRING_TO_CSTR(q, h, name)) {
			cell *a = h+1;
			*arg = deref(q, a, h_ctx);
			*arg_ctx = q->latest_ctx;
			return true;
		}

		l = PROLOG_LIST_TAIL(l);
		l = deref(q, l, l_ctx);
		l_ctx = q->latest_ctx;
	}

	return false;
}

// encoding(utf8) or encoding(octet), utf8 if not given.

static bool crypto_encoding(query *q, cell *opts, pl_ctx opts_ctx, bool *octet, sha_err *e)
{
	cell *arg;
	pl_ctx arg_ctx;
	*octet = false;

	if (!crypto_option(q, opts, opts_ctx, "encoding", &arg, &arg_ctx))
		return true;

	if (is_var(arg))
		return sha_fail(e, "instantiation_error", "not_sufficiently_instantiated", arg, arg_ctx);

	if (is_atom(arg) && !CMP_STRING_TO_CSTR(q, arg, "octet"))
		*octet = true;
	else if (!is_atom(arg) || CMP_STRING_TO_CSTR(q, arg, "utf8"))
		return sha_fail(e, "domain_error", "encoding", arg, arg_ctx);

	return true;
}

// A non-negative integer option, def if not given, at most max (else the domain error what).

static bool crypto_count(query *q, cell *opts, pl_ctx opts_ctx, const char *name, int64_t def, int64_t max, const char *what, int64_t *n, sha_err *e)
{
	cell *arg;
	pl_ctx arg_ctx;
	*n = def;

	if (!crypto_option(q, opts, opts_ctx, name, &arg, &arg_ctx))
		return true;

	if (is_var(arg))
		return sha_fail(e, "instantiation_error", "not_sufficiently_instantiated", arg, arg_ctx);

	if (!is_integer(arg))
		return sha_fail(e, "type_error", "integer", arg, arg_ctx);

	if (is_negative(arg))
		return sha_fail(e, "domain_error", "not_less_than_zero", arg, arg_ctx);

	if (!is_smallint(arg) || (get_smallint(arg) > max))
		return sha_fail(e, "domain_error", what, arg, arg_ctx);

	*n = get_smallint(arg);
	return true;
}

// HKDF (RFC 5869) with algo's HMAC: len bytes of key material into out, at most 255 digests of it.

static bool hkdf(enum tls_hash algo, const char *salt, size_t saltlen, const char *ikm, size_t ikmlen, const char *info, size_t infolen, unsigned char *out, size_t len)
{
	unsigned char prk[TLS_HASH_MAX], t[TLS_HASH_MAX];
	static const char zeros[TLS_HASH_MAX] = {0};
	size_t hlen = crypto_digest(algo, NULL, 0, "", 0, t), tlen = 0;

	if (!hlen || (len > 255 * hlen))
		return false;

	if (!saltlen)
		salt = zeros, saltlen = hlen;

	char *buf = TPL_malloc(hlen + infolen + 1);
	bool ok = buf && (crypto_digest(algo, salt, saltlen, ikm, ikmlen, prk) == hlen);

	for (size_t done = 0, i = 1; ok && (done < len); i++) {
		memcpy(buf, t, tlen);
		memcpy(buf + tlen, info, infolen);
		buf[tlen + infolen] = (char)i;
		ok = crypto_digest(algo, (char*)prk, hlen, buf, tlen + infolen + 1, t) == hlen;
		tlen = hlen;
		size_t n = (len - done) < hlen ? (len - done) : hlen;
		memcpy(out + done, t, n);
		done += n;
	}

	if (buf)
		tls_cleanse(buf, hlen + infolen);

	TPL_free(buf);
	tls_cleanse(prk, sizeof(prk));
	tls_cleanse(t, sizeof(t));
	return ok;
}

// crypto_data_hkdf(+Data, +Length, -Bytes, +Options), as SWI's library(crypto): Length bytes of key material from
// Data by HKDF, as a list. The options are algorithm(A), a digest crypto_data_hash/3 takes, sha256 if not given or
// unbound; salt(Bytes) and info(Text), one byte per code; encoding(utf8|octet) for Data. A length the digest can't
// give, 255 times its own, is a domain error, where SWI raises an OpenSSL error.

static bool bif_crypto_data_hkdf_4(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,integer);
	GET_NEXT_ARG(p3,any);
	GET_NEXT_ARG(p4,list_or_nil);
	enum tls_hash algo = TLS_SHA256;
	cell *arg;
	pl_ctx arg_ctx;
	sha_err e;
	bool octet;

	if (is_negative(p2))
		return throw_error(q, p2, p2_ctx, "domain_error", "not_less_than_zero");

	if (crypto_option(q, p4, p4_ctx, "algorithm", &arg, &arg_ctx)) {
		if (is_var(arg)) {
			cell tmp;
			make_atom(&tmp, new_atom(q->pl, "sha256"));
			unify(q, arg, arg_ctx, &tmp, q->st.cur_ctx);
		} else if (!digest_algo(q, arg, &algo))
			return throw_error(q, arg, arg_ctx, "domain_error", "algorithm");
	}

	unsigned char tmp[TLS_HASH_MAX];
	size_t hlen = crypto_digest(algo, NULL, 0, "", 0, tmp);

	if (!is_smallint(p2) || ((size_t)get_smallint(p2) > 255 * hlen))
		return throw_error(q, p2, p2_ctx, "domain_error", "hkdf_length");

	if (!crypto_encoding(q, p4, p4_ctx, &octet, &e))
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);

	size_t len = get_smallint(p2), datalen, saltlen = 0, infolen = 0;
	char *data = NULL, *salt = NULL, *info = NULL;
	cell name;
	bool ok = secret_text(q, "data", p1, p1_ctx, octet, &data, &datalen, &name, &e);

	if (ok && crypto_option(q, p4, p4_ctx, "salt", &arg, &arg_ctx))
		ok = sha_text(q, arg, arg_ctx, true, &salt, &saltlen, &e);

	if (ok && crypto_option(q, p4, p4_ctx, "info", &arg, &arg_ctx))
		ok = sha_text(q, arg, arg_ctx, true, &info, &infolen, &e);

	unsigned char *out = ok ? TPL_malloc(len + 1) : NULL;
	bool derived = out && hkdf(algo, salt ? salt : "", saltlen, data, datalen, info ? info : "", infolen, out, len);

	if (data)
		tls_cleanse(data, datalen);

	TPL_free(data);
	TPL_free(salt);
	TPL_free(info);

	if (!ok)
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);

	if (!derived) {
		TPL_free(out);
		return out ? throw_error(q, p1, p1_ctx, "system_error", "crypto_data_hkdf") : false;
	}

	ok = unify_bytes(q, p3, p3_ctx, out, len);
	tls_cleanse(out, len);
	TPL_free(out);
	return ok;
}

// Password hashes in the PHC string format SWI and Scryer write, $pbkdf2-sha512$t=Iterations$Salt$Hash, the salt
// and hash in Base64 without padding.

#define PBKDF2_LEN 64
#define PBKDF2_MAX_ITERATIONS (1 << 24)
#define PBKDF2_GOALS 6								// a budget's goals an iteration costs: about 200 ns

static const char g_b64[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

static size_t b64_unpadded(const unsigned char *b, size_t len, char *out)
{
	size_t n = 0;

	for (size_t i = 0; i < len; i += 3) {
		unsigned v = ((unsigned)b[i] << 16) | ((i+1 < len) ? (unsigned)b[i+1] << 8 : 0)
			| ((i+2 < len) ? b[i+2] : 0);
		out[n++] = g_b64[(v >> 18) & 63];
		out[n++] = g_b64[(v >> 12) & 63];

		if (i+1 < len)
			out[n++] = g_b64[(v >> 6) & 63];

		if (i+2 < len)
			out[n++] = g_b64[v & 63];
	}

	out[n] = '\0';
	return n;
}

static bool b64_unpadded_decode(const char *s, size_t len, unsigned char *out, size_t *outlen)
{
	unsigned v = 0, bits = 0;
	size_t n = 0;

	if ((len % 4) == 1)
		return false;

	for (size_t i = 0; i < len; i++) {
		const char *p = s[i] ? strchr(g_b64, s[i]) : NULL;

		if (!p)
			return false;

		v = (v << 6) | (unsigned)(p - g_b64);
		bits += 6;

		if (bits >= 8) {
			bits -= 8;
			out[n++] = (unsigned char)(v >> bits);
		}
	}

	*outlen = n;
	return true;
}

static bool password_hash(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx, cell *opts, pl_ctx opts_ctx)
{
	unsigned char salt[256], hash[PBKDF2_LEN];
	size_t saltlen = 16, pwlen;
	int64_t cost = 17;
	cell *arg;
	pl_ctx arg_ctx;
	char *pw;
	sha_err e;

	if (opts && !crypto_count(q, opts, opts_ctx, "cost", 17, 62, "pbkdf2_iterations", &cost, &e))
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);

	if (cost > 24) {
		cell tmp;
		make_int(&tmp, (pl_int)1 << cost);
		return throw_error(q, &tmp, q->st.cur_ctx, "domain_error", "pbkdf2_iterations");
	}

	if (opts && crypto_option(q, opts, opts_ctx, "algorithm", &arg, &arg_ctx)) {
		if (is_var(arg)) {
			cell tmp;
			make_atom(&tmp, new_atom(q->pl, "pbkdf2-sha512"));
			unify(q, arg, arg_ctx, &tmp, q->st.cur_ctx);
		} else if (!is_atom(arg) || CMP_STRING_TO_CSTR(q, arg, "pbkdf2-sha512"))
			return throw_error(q, arg, arg_ctx, "domain_error", "algorithm");
	}

	if (opts && crypto_option(q, opts, opts_ctx, "salt", &arg, &arg_ctx)) {
		char *s;

		if (!sha_text(q, arg, arg_ctx, true, &s, &saltlen, &e))
			return throw_error(q, e.c, e.c_ctx, e.type, e.what);

		if (saltlen > sizeof(salt)) {
			TPL_free(s);
			return throw_error(q, arg, arg_ctx, "domain_error", "salt");
		}

		memcpy(salt, s, saltlen);
		TPL_free(s);
	} else if (!os_random_bytes(salt, saltlen))
		return throw_error(q, p1, p1_ctx, "system_error", "random_source");

	if (!budget_pays(q, ((uint64_t)1 << cost) * PBKDF2_GOALS))
		return throw_budget(q);

	cell tmp;

	if (!secret_text(q, "password", p1, p1_ctx, false, &pw, &pwlen, &tmp, &e))
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);

	bool ok = tls_pbkdf2(TLS_SHA512, pw, pwlen, salt, saltlen, 1U << cost, hash, PBKDF2_LEN);
	tls_cleanse(pw, pwlen);
	TPL_free(pw);

	if (!ok)
		return throw_error(q, p1, p1_ctx, "system_error", "crypto_password_hash");

	char out[64 + (sizeof(salt)*4/3) + (PBKDF2_LEN*4/3) + 16];
	size_t n = (size_t)snprintf(out, sizeof(out), "$pbkdf2-sha512$t=%u$", 1U << cost);
	n += b64_unpadded(salt, saltlen, out + n);
	out[n++] = '$';
	n += b64_unpadded(hash, PBKDF2_LEN, out + n);
	tls_cleanse(hash, sizeof(hash));

	if (!make_cstringn(&tmp, out, n))		// not interned: each hash is new
		return throw_error(q, p1, p1_ctx, "resource_error", "memory");

	ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

// crypto_password_hash(+Password, -Hash, +Options), as SWI's library(crypto): Hash, an atom, is PBKDF2 of
// Password's UTF-8 with HMAC-SHA512, with its parameters. The options are cost(C) for 2^C iterations, 17 if not
// given and at most 24; salt(Bytes), 16 random bytes if not given; and algorithm(pbkdf2-sha512), the only one, as
// SWI's bcrypt isn't here.

static bool bif_crypto_password_hash_3(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,list_or_nil);
	return password_hash(q, p1, p1_ctx, p2, p2_ctx, p3, p3_ctx);
}

// crypto_password_hash(+Password, ?Hash): with Hash unbound, as crypto_password_hash/3 with no options; else true
// if Hash is Password's. A hash that isn't one this writes fails.

static bool bif_crypto_password_hash_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_CHARS(p2,any);

	if (is_var(p2))
		return password_hash(q, p1, p1_ctx, p2, p2_ctx, NULL, 0);

	if (!is_atom(p2))
		return throw_error(q, p2, p2_ctx, "type_error", "atom");

	const char *s = C_STR(q, p2), *prefix = "$pbkdf2-sha512$t=";
	size_t slen = C_STRLEN(q, p2);

	if ((slen < strlen(prefix)) || strncmp(s, prefix, strlen(prefix)))
		return false;

	const char *p = s + strlen(prefix), *end = s + slen;
	uint64_t iterations = 0;

	for (; (p < end) && isdigit((unsigned char)*p); p++) {
		if (iterations < PL_INT_MAX / 10)			// past that it's out of range anyway
			iterations = (iterations * 10) + (unsigned)(*p - '0');
	}

	if ((p == s + strlen(prefix)) || (p == end) || (*p++ != '$'))
		return false;

	if (!iterations || (iterations > PBKDF2_MAX_ITERATIONS)) {
		cell tmp;
		make_int(&tmp, (pl_int)iterations);
		return throw_error(q, &tmp, q->st.cur_ctx, "domain_error", "pbkdf2_iterations");
	}

	const char *dollar = memchr(p, '$', end - p);

	if (!dollar)
		return false;

	unsigned char salt[256], stored[PBKDF2_LEN + 3], hash[PBKDF2_LEN];
	size_t saltlen, storedlen, pwlen;

	if (((size_t)(dollar - p) > sizeof(salt)) || ((size_t)(end - dollar - 1) > ((PBKDF2_LEN + 2) / 3) * 4)
		|| !b64_unpadded_decode(p, dollar - p, salt, &saltlen)
		|| !b64_unpadded_decode(dollar + 1, end - dollar - 1, stored, &storedlen) || (storedlen != PBKDF2_LEN))
		return false;

	char *pw;
	sha_err e;

	if (!budget_pays(q, iterations * PBKDF2_GOALS))
		return throw_budget(q);

	cell tmp;

	if (!secret_text(q, "password", p1, p1_ctx, false, &pw, &pwlen, &tmp, &e))
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);

	bool ok = tls_pbkdf2(TLS_SHA512, pw, pwlen, salt, saltlen, (unsigned)iterations, hash, PBKDF2_LEN);
	tls_cleanse(pw, pwlen);
	TPL_free(pw);

	if (!ok)
		return throw_error(q, p1, p1_ctx, "system_error", "crypto_password_hash");

	unsigned char diff = 0;

	for (size_t i = 0; i < PBKDF2_LEN; i++)
		diff |= hash[i] ^ stored[i];

	tls_cleanse(hash, sizeof(hash));
	return !diff;
}

// Bytes as text: as UTF-8, a byte that isn't part of a well-formed sequence taken as the code it is, as SWI does,
// or with octet each byte as a code. b has a NUL after its len bytes.

static bool unify_byte_text(query *q, cell *p, pl_ctx p_ctx, const unsigned char *b, size_t len, bool octet)
{
	if (!len)
		return unify(q, p, p_ctx, make_nil(), q->st.cur_ctx);

	char *buf = TPL_malloc((len * 2) + 1);
	CHECKED(buf);
	const char *s = (const char*)b, *end = s + len;
	size_t n = 0;

	while (s < end) {
		const char *save = s;
		int ch = octet ? (unsigned char)*s++ : get_char_utf8_strict(&s);

		if ((ch == UTF8_INVALID) || (ch < 0) || (s > end)) {
			s = save + 1;
			ch = (unsigned char)*save;
		}

		n += put_char_utf8(buf + n, ch);
	}

	cell tmp;
	bool ok = make_stringn(&tmp, buf, n);
	tls_cleanse(buf, n);
	TPL_free(buf);

	if (!ok)
		return false;

	ok = unify(q, p, p_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

// crypto_data_encrypt/6 and crypto_data_decrypt/6, as SWI's library(crypto). Key and IV are lists of bytes, or
// atoms or strings one byte per code; the cipher text is a string of such codes, the plain text read and given as
// encoding(utf8|octet) says. padding(block|none) is for block ciphers, and aad(Data), from Scryer, is authenticated
// with the text. Encrypting, tag(Tag) gives an authenticating cipher's tag as tag_length(L) bytes, 16 if not given;
// decrypting, it takes one, at least min_tag_length(L) bytes long, 16 if not given. The tag option is ignored for a
// cipher that doesn't authenticate. A failed decryption is error(ssl_error(decrypt, crypto, crypto_data_decrypt,
// 'decryption failed'), _), as in SWI.

#define MAX_TAG_LEN 256

static bool throw_ssl_error(query *q, const char *op, const char *pred, const char *msg)
{
	cell *tmp = alloc_heap(q, 7);
	CHECKED(tmp);
	int var_num = create_vars(q, 1);

	if (var_num < 0)
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

	make_instr(tmp, g_error_s, NULL, 2, 6);
	make_instr(tmp+1, new_atom(q->pl, "ssl_error"), NULL, 4, 4);
	make_atom(tmp+2, new_atom(q->pl, op));
	make_atom(tmp+3, new_atom(q->pl, "crypto"));
	make_atom(tmp+4, new_atom(q->pl, pred));
	make_atom(tmp+5, new_atom(q->pl, msg));
	make_ref(tmp+6, var_num, q->st.cur_ctx);
	cell *img = make_ball_image(q, tmp, q->st.cur_ctx);

	if (!img)
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

	q->did_throw = true;
	bool ok = find_exception_handler(q, img);
	free_ball_image(img);
	return ok;
}

static bool crypto_crypt(query *q, bool enc)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,any);
	GET_NEXT_ARG(p4,any);
	GET_NEXT_ARG(p5,any);
	GET_NEXT_ARG(p6,list_or_nil);
	cell *arg, *tag_c = NULL;
	pl_ctx arg_ctx, tag_ctx = 0;
	bool octet, padding = true;
	int64_t taglen = 16, mintag = 16;
	sha_err e = {0};

	if (is_var(p2))
		return throw_error(q, p2, p2_ctx, "instantiation_error", "not_sufficiently_instantiated");

	if (!is_atom(p2) && !is_string(p2))
		return throw_error(q, p2, p2_ctx, "type_error", "atom");

	if (!crypto_encoding(q, p6, p6_ctx, &octet, &e))
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);

	if (crypto_option(q, p6, p6_ctx, "padding", &arg, &arg_ctx)) {
		if (is_var(arg))
			return throw_error(q, arg, arg_ctx, "instantiation_error", "not_sufficiently_instantiated");
		else if (is_atom(arg) && !CMP_STRING_TO_CSTR(q, arg, "none"))
			padding = false;
		else if (!is_atom(arg) || CMP_STRING_TO_CSTR(q, arg, "block"))
			return throw_error(q, arg, arg_ctx, "domain_error", "padding");
	}

	if (!crypto_count(q, p6, p6_ctx, "tag_length", 16, MAX_TAG_LEN, "tag_length", &taglen, &e)
		|| !crypto_count(q, p6, p6_ctx, "min_tag_length", 16, MAX_TAG_LEN, "min_tag_length", &mintag, &e))
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);

	if (crypto_option(q, p6, p6_ctx, "tag", &arg, &arg_ctx))
		tag_c = arg, tag_ctx = arg_ctx;

	char name[64];
	size_t namelen = C_STRLEN(q, p2);

	if (namelen >= sizeof(name))
		return throw_error(q, p2, p2_ctx, "domain_error", "cipher");

	memcpy(name, C_STR(q, p2), namelen);
	name[namelen] = '\0';
	int aead = tls_cipher_aead(name);

	if (aead < 0)
		return throw_error(q, p2, p2_ctx, "domain_error", "cipher");

	if (aead && !tag_c) {
		cell tmp;
		make_atom(&tmp, new_atom(q->pl, "tag"));
		return throw_error(q, &tmp, q->st.cur_ctx, "existence_error", "option");
	}

	char *text = NULL, *key = NULL, *iv = NULL, *aad = NULL, *tag = NULL;
	size_t len = 0, keylen = 0, ivlen = 0, aadlen = 0, n = 0;
	cell tmp;
	bool ok = sha_text(q, p1, p1_ctx, !enc || octet, &text, &len, &e)
		&& secret_text(q, "key", p3, p3_ctx, true, &key, &keylen, &tmp, &e)
		&& sha_text(q, p4, p4_ctx, true, &iv, &ivlen, &e);

	if (ok && crypto_option(q, p6, p6_ctx, "aad", &arg, &arg_ctx))
		ok = sha_text(q, arg, arg_ctx, octet, &aad, &aadlen, &e);

	if (ok && aead && !enc) {
		size_t given;
		ok = sha_text(q, tag_c, tag_ctx, true, &tag, &given, &e);
		taglen = (int64_t)given;

		if (ok && (taglen < mintag)) {
			e.type = "domain_error", e.what = "tag_is_too_short", e.c = tag_c, e.c_ctx = tag_ctx;
			ok = false;
		}
	} else if (ok && aead)
		ok = (tag = TPL_malloc(taglen + 1)) != NULL;

	unsigned char *out = ok ? TPL_malloc(len + TLS_BLOCK_MAX + 1) : NULL;
	int rc = !ok ? TLS_CRYPT_ERROR : !out ? TLS_CRYPT_ERROR
		: tls_crypt(name, enc, (unsigned char*)key, keylen, (unsigned char*)iv, ivlen, (unsigned char*)aad,
			aadlen, padding, (unsigned char*)text, len, out, &n, aead ? (unsigned char*)tag : NULL,
			aead ? taglen : 0);

	if (text)
		tls_cleanse(text, len);

	if (key)
		tls_cleanse(key, keylen);

	TPL_free(text);
	TPL_free(key);
	TPL_free(iv);
	TPL_free(aad);

	if (!ok) {
		TPL_free(tag);
		TPL_free(out);
		if (!e.type)
			return throw_error(q, p1, p1_ctx, "resource_error", "memory");

		return throw_error(q, e.c, e.c_ctx, e.type, e.what);
	}

	if (rc != TLS_CRYPT_OK) {
		TPL_free(tag);

		if (out)
			tls_cleanse(out, len + TLS_BLOCK_MAX);

		TPL_free(out);

		if (!out)
			return throw_error(q, p1, p1_ctx, "resource_error", "memory");

		switch (rc) {
		case TLS_CRYPT_CIPHER: return throw_error(q, p2, p2_ctx, "domain_error", "cipher");
		case TLS_CRYPT_KEY:
			make_atom(&tmp, new_atom(q->pl, "key"));
			return throw_error(q, &tmp, q->st.cur_ctx, "domain_error", "cipher_key_length");
		case TLS_CRYPT_IV: return throw_error(q, p4, p4_ctx, "domain_error", "cipher_iv_length");
		case TLS_CRYPT_LENGTH:
			return throw_ssl_error(q, "encrypt", "crypto_data_encrypt", "wrong final block length");
		case TLS_CRYPT_TAG:
			make_int(&tmp, taglen);
			return throw_error(q, &tmp, q->st.cur_ctx, "domain_error", "tag_length");
		case TLS_CRYPT_FAILED:
			return throw_ssl_error(q, "decrypt", "crypto_data_decrypt", "decryption failed");
		default:
			return throw_error(q, p2, p2_ctx, "system_error", enc ? "crypto_data_encrypt" : "crypto_data_decrypt");
		}
	}

	out[n] = '\0';
	ok = unify_byte_text(q, p5, p5_ctx, out, n, enc || octet);
	tls_cleanse(out, n);
	TPL_free(out);

	if (ok && aead && enc)
		ok = unify_bytes(q, tag_c, tag_ctx, (unsigned char*)tag, taglen);

	TPL_free(tag);
	return ok;
}

static bool bif_crypto_data_encrypt_6(query *q)
{
	return crypto_crypt(q, true);
}

static bool bif_crypto_data_decrypt_6(query *q)
{
	return crypto_crypt(q, false);
}

// in to the power of the public exponent, modulo the modulus, each bytes long: all there is to RSA with a public key.
// OpenSSL's limit on a long key's exponent holds here too, for the time it would take. 1 when done, -2 for a key past
// that limit, -4 when out of memory, or stopped for a sandbox's budget.

static int rsa_public(const unsigned char *const part[], const size_t partlen[], const unsigned char *in, unsigned char *out)
{
	const size_t bytes = partlen[0];
	mpz_t n, e, m;

	if ((bytes > 384) && (partlen[1] > 8))
		return -2;

	mp_int_init(&n);
	mp_int_init(&e);
	mp_int_init(&m);
	bool ok = (mp_int_read_unsigned(&n, (unsigned char*)part[0], (int)bytes) == MP_OK)
		&& (mp_int_read_unsigned(&e, (unsigned char*)part[1], (int)partlen[1]) == MP_OK)
		&& (mp_int_read_unsigned(&m, (unsigned char*)in, (int)bytes) == MP_OK)
		&& (mp_int_exptmod(&m, &e, &n, &m) == MP_OK);

	const int len = ok ? mp_int_unsigned_len(&m) : 0;
	ok = ok && ((size_t)len <= bytes);

	if (ok) {
		memset(out, 0, bytes);
		ok = mp_int_to_unsigned(&m, out + (bytes - len), len) == MP_OK;
	}

	mp_int_clear(&n);
	mp_int_clear(&e);
	mp_int_clear(&m);
	return ok ? 1 : -4;
}

// rsa_public_encrypt(+Key, +Plain, -Cipher, +Options), rsa_private_decrypt/4, rsa_private_encrypt/4 and
// rsa_public_decrypt/4, as SWI's library(crypto): one key decrypts what the other encrypts. The cipher text is a string
// of codes below 256, as many as the key has bytes, the plain text read and given as encoding(utf8|octet) says.
// padding(P) is pkcs1 unless given, pkcs1_oaep, for the public key to encrypt, or none, for text as long as the key.
// A text of the wrong length, or one that doesn't decrypt, is an ssl_error/4, as in SWI.

static bool rsa_crypt(query *q, enum tls_rsa_op op, bool recover, const char *pred)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,any);
	GET_NEXT_ARG(p4,list_or_nil);
	const bool private = op != TLS_RSA_PUBLIC_ENCRYPT, enc = !recover && (op != TLS_RSA_PRIVATE_DECRYPT);
	const char *verb = enc ? "encrypt" : "decrypt", *msg = enc ? "encryption failed" : "decryption failed";
	enum tls_rsa_padding padding = TLS_RSA_PKCS1;
	unsigned char *key, *in;
	size_t keylen, bytes, len;
	cell *pad = NULL;
	pl_ctx pad_ctx = 0;
	bool octet;
	sha_err e;
	cell tmp;

	cell *enc_c;
	pl_ctx enc_ctx;

	if (crypto_option(q, p4, p4_ctx, "encoding", &enc_c, &enc_ctx) && is_atom(enc_c) && !CMP_STRING_TO_CSTR(q, enc_c, "text"))
		octet = false;							// UTF-8, as for rsa_sign/4
	else if (!crypto_encoding(q, p4, p4_ctx, &octet, &e))
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);

	if (crypto_option(q, p4, p4_ctx, "padding", &pad, &pad_ctx)) {
		if (is_var(pad))
			return throw_error(q, pad, pad_ctx, "instantiation_error", "not_sufficiently_instantiated");

		if (is_atom(pad) && !CMP_STRING_TO_CSTR(q, pad, "none"))
			padding = TLS_RSA_NONE;
		else if (is_atom(pad) && !CMP_STRING_TO_CSTR(q, pad, "pkcs1_oaep") && !recover && (op != TLS_RSA_PRIVATE_ENCRYPT))
			padding = TLS_RSA_OAEP;
		else if (!is_atom(pad) || CMP_STRING_TO_CSTR(q, pad, "pkcs1"))
			return throw_error(q, pad, pad_ctx, "domain_error", "padding");
	}

	if (!sha_text(q, p2, p2_ctx, !enc || octet, (char**)&in, &len, &e))
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);

	if (!rsa_key_term(q, p1, p1_ctx, private, &key, &keylen, &bytes, &tmp, &e)) {
		tls_cleanse(in, len);
		TPL_free(in);
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);
	}

	const unsigned char *part[RSA_PARTS];
	size_t partlen[RSA_PARTS], n = 0;
	const size_t over = padding == TLS_RSA_PKCS1 ? 11 : padding == TLS_RSA_OAEP ? 42 : 0;	// OAEP's is two SHA-1s and 2
	unsigned char *out = TPL_malloc(TLS_RSA_MAX + 1);
	int r = 0;

	if (!out || !rsa_parts(key, keylen, private, part, partlen))
		;
	else if (enc && (len + over > bytes))
		msg = "data too large for key size";
	else if (enc && (padding == TLS_RSA_NONE) && (len < bytes))
		msg = "data too small for key size";
	else if ((!enc || (padding == TLS_RSA_NONE)) && ((len != bytes) || (memcmp(in, part[0], len) >= 0)))
		msg = enc ? "data too large for modulus" : msg;
	else if (private && !budget_pays(q, ((uint64_t)bytes * bytes * bytes) >> 12))		// 4096 goals for 2048 bits, and as the time grows
		r = -3;
	else if (recover)
		r = rsa_public(part, partlen, in, out), n = bytes;
	else if (((r = tls_rsa_crypt(op, padding, key, keylen, in, len, out, &n)) == -1) && !private && (padding == TLS_RSA_NONE))
		r = rsa_public(part, partlen, in, out), n = bytes;

	tls_cleanse(key, keylen);
	tls_cleanse(in, len);
	TPL_free(key);
	TPL_free(in);
	CHECKED(out);
	size_t skip = 0;

	// What a private key padded: 0, 1, at least eight 255s, 0 and the text

	if ((r == 1) && recover && (padding == TLS_RSA_PKCS1)) {
		for (skip = 2; (skip < n) && (out[skip] == 255); skip++)
			;

		r = !out[0] && (out[1] == 1) && (skip >= 10) && (skip < n) && !out[skip];
		skip++;
	}

	bool ok;

	if (r == 1) {
		out[n] = '\0';
		ok = unify_byte_text(q, p3, p3_ctx, out + skip, n - skip, enc || octet);
	} else if (r == -3)
		ok = throw_budget(q);
	else if (r == -4)
		ok = throw_error(q, p1, p1_ctx, "resource_error", "memory");
	else if (r == -2) {
		key_fail(q, p1, p1_ctx, private, &tmp, &e);
		ok = throw_error(q, e.c, e.c_ctx, e.type, e.what);
	} else if ((r == -1) && pad)
		ok = throw_error(q, pad, pad_ctx, "domain_error", "padding");
	else
		ok = throw_ssl_error(q, verb, pred, msg);

	tls_cleanse(out, TLS_RSA_MAX);
	TPL_free(out);
	return ok;
}

static bool bif_rsa_public_encrypt_4(query *q)
{
	return rsa_crypt(q, TLS_RSA_PUBLIC_ENCRYPT, false, "rsa_public_encrypt");
}

static bool bif_rsa_private_decrypt_4(query *q)
{
	return rsa_crypt(q, TLS_RSA_PRIVATE_DECRYPT, false, "rsa_private_decrypt");
}

static bool bif_rsa_private_encrypt_4(query *q)
{
	return rsa_crypt(q, TLS_RSA_PRIVATE_ENCRYPT, false, "rsa_private_encrypt");
}

static bool bif_rsa_public_decrypt_4(query *q)
{
	return rsa_crypt(q, TLS_RSA_PUBLIC_ENCRYPT, true, "rsa_public_decrypt");
}

// The primitives under library(crypto)'s Ed25519 and X25519 predicates. Seeds, keys, points and signatures are
// lists of bytes; Data is text, as utf8, octet or text says. A library without them raises domain_error(algorithm,
// ed25519) or domain_error(algorithm, x25519).

// '$crypto_hex_bytes'(+Hex, -Bytes): Hex an atom, string or list of codes or chars, either case.

static bool bif_sys_crypto_hex_bytes_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	unsigned char *b;
	size_t n;
	sha_err e;

	if (!hex_text(q, p1, p1_ctx, &b, &n, &e))
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);

	bool ok = unify_bytes(q, p2, p2_ctx, b, n);
	tls_cleanse(b, n);
	TPL_free(b);
	return ok;
}

static bool crypto_bytes(query *q, cell *p, pl_ctx p_ctx, size_t want, unsigned char *out, sha_err *e)
{
	char *s;
	size_t n;

	if (!sha_text(q, p, p_ctx, true, &s, &n, e))
		return false;

	bool ok = n == want;

	if (ok)
		memcpy(out, s, n);

	tls_cleanse(s, n);
	TPL_free(s);
	return ok ? true : sha_fail(e, "domain_error", "bytes", p, p_ctx);
}

static bool unavailable_25519(query *q, const char *name)
{
	cell tmp;
	make_atom(&tmp, new_atom(q->pl, name));
	return throw_error(q, &tmp, q->st.cur_ctx, "domain_error", "algorithm");
}

static bool bif_sys_ed25519_public_key_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	unsigned char seed[32], pub[32];
	sha_err e;

	if (!crypto_bytes(q, p1, p1_ctx, 32, seed, &e))
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);

	int r = tls_ed25519_public(seed, pub);
	tls_cleanse(seed, sizeof(seed));
	return r < 0 ? unavailable_25519(q, "ed25519") : unify_bytes(q, p2, p2_ctx, pub, 32);
}

static bool bif_sys_ed25519_sign_4(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,atom);
	GET_NEXT_ARG(p4,any);
	unsigned char seed[32], sig[64];
	char *data;
	size_t len;
	sha_err e;

	if (!crypto_bytes(q, p1, p1_ctx, 32, seed, &e))
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);

	if (!sha_text(q, p2, p2_ctx, !CMP_STRING_TO_CSTR(q, p3, "octet"), &data, &len, &e)) {
		tls_cleanse(seed, sizeof(seed));
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);
	}

	int r = tls_ed25519_sign(seed, data, len, sig);
	tls_cleanse(seed, sizeof(seed));
	TPL_free(data);
	return r < 0 ? unavailable_25519(q, "ed25519") : unify_bytes(q, p4, p4_ctx, sig, 64);
}

static bool bif_sys_ed25519_verify_4(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,atom);
	GET_NEXT_ARG(p4,any);
	unsigned char pub[32], sig[64];
	char *data;
	size_t len;
	sha_err e;

	if (!crypto_bytes(q, p1, p1_ctx, 32, pub, &e) || !crypto_bytes(q, p4, p4_ctx, 64, sig, &e))
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);

	if (!sha_text(q, p2, p2_ctx, !CMP_STRING_TO_CSTR(q, p3, "octet"), &data, &len, &e))
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);

	int r = tls_ed25519_verify(pub, data, len, sig);
	TPL_free(data);
	return r < 0 ? unavailable_25519(q, "ed25519") : r == 1;
}

static bool bif_sys_x25519_3(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,any);
	unsigned char scalar[32], point[32], out[32];
	sha_err e;

	if (!crypto_bytes(q, p1, p1_ctx, 32, scalar, &e) || !crypto_bytes(q, p2, p2_ctx, 32, point, &e))
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);

	int r = tls_x25519(scalar, point, out);
	tls_cleanse(scalar, sizeof(scalar));

	if (r < 0)
		return unavailable_25519(q, "x25519");

	return r && unify_bytes(q, p3, p3_ctx, out, 32);
}

#endif

static int do_b64encode_2(query *q, const char *str, size_t len, cell *p2, pl_ctx p2_ctx)
{
	char *dstbuf = TPL_malloc((((len + 2) / 3) * 4) + 1);
	CHECKED(dstbuf);
	size_t n = tpl_b64_encode(str, len, &dstbuf, 0, 0);

	if (!is_var(p2)) {
		char *data;
		size_t dlen;
		sha_err e;

		if (sha_text(q, p2, p2_ctx, false, &data, &dlen, &e)) {
			bool ok = (dlen == n) && !memcmp(data, dstbuf, n);
			TPL_free(data);
			TPL_free(dstbuf);
			return ok;
		}

		if (strcmp(e.type, "instantiation_error")) {
			TPL_free(dstbuf);
			return throw_error(q, e.c, e.c_ctx, e.type, e.what);
		}
	}

	cell tmp;						// unbound, or a partial list to unify with
	make_stringn(&tmp, dstbuf, n);
	TPL_free(dstbuf);
	bool ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

static int do_b64decode_2(query *q, cell *p1, pl_ctx p1_ctx, const char *str, size_t len)
{
	char *dstbuf = TPL_malloc(len+1);
	CHECKED(dstbuf);
	size_t n = tpl_b64_decode(str, len, &dstbuf);

	if (n == (size_t)-1) {
		TPL_free(dstbuf);
		return false;
	}

	cell tmp;
	make_stringn(&tmp, dstbuf, n);
	TPL_free(dstbuf);
	bool ok = unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

// base64(?Plain, ?Base64, +Options): a bound Plain is encoded and compared as text, else Base64 is decoded into a
// string. Either may be an atom, a string, or a list of codes or chars.

static bool bif_base64_3(query *q)
{
	GET_FIRST_ARG(p1,list_or_atom_or_var);
	GET_NEXT_ARG(p2,list_or_atom_or_var);

	if (is_var(p1) && is_var(p2))
		return throw_error(q, p1, p1_ctx, "instantiation_error", "atom");

	cell *p = is_var(p1) ? p2 : p1;
	pl_ctx p_ctx = is_var(p1) ? p2_ctx : p1_ctx;
	char *data;
	size_t len;
	sha_err e;

	if (!sha_text(q, p, p_ctx, false, &data, &len, &e))
		return throw_error(q, e.c, e.c_ctx, e.type, e.what);

	bool ok = is_var(p1) ? do_b64decode_2(q, p1, p1_ctx, data, len) : do_b64encode_2(q, data, len, p2, p2_ctx);
	TPL_free(data);
	return ok;
}

char *url_encode(const char *src, int len, char *dstbuf, size_t dstlen)
{
	char *dst = dstbuf;

	// As per RFC3986 (2005)

	while (len-- > 0) {
		if (*src == ' ') {
			*dst++ = '+';
			src++;
		} else if (!is_ascii_alnum(*src) && (*src != '-') && (*src != '_') && (*src != '.') && (*src != '~')) {
			const unsigned char* src2 = (unsigned char*)src;
			dst += snprintf(dst, dstlen, "%%%02X", *src2);
			src++;
		} else
			*dst++ = *src++;
	}

	*dst = '\0';
	return dstbuf;
}

static int url_hex(int ch)
{
	return isdigit(ch) ? ch - '0' : tolower(ch) - 'a' + 10;
}

// The decoded length, as %00 decodes to a NUL. Only a % with two hex digits after it is an escape: anything else
// stays as it is, as in SWI, where skipping two characters regardless ran past the end of "a%".

size_t url_decode(const char *src, size_t len, char *dstbuf)
{
	const char *end = src + len;
	char *dst = dstbuf;

	while (src < end) {
		if ((*src == '%') && ((end - src) >= 3)
			&& isxdigit((unsigned char)src[1]) && isxdigit((unsigned char)src[2])) {
			*dst++ = (char)((url_hex((unsigned char)src[1]) << 4) | url_hex((unsigned char)src[2]));
			src += 3;
		} else if (*src == '+') {
			*dst++ = ' ';
			src++;
		} else
			*dst++ = *src++;
	}

	*dst = '\0';
	return dst - dstbuf;
}

static bool do_urlencode_2(query *q)
{
	GET_FIRST_CHARS(p1,atom);
	GET_NEXT_ARG(p2,var);
	CHECKED(plain_text(q, &p1));
	const char *str = C_STR(q, p1);
	size_t len = C_STRLEN(q, p1);
	char *dstbuf = TPL_malloc((len*3)+1);	// URL's can increase length x3
	CHECKED(dstbuf);
	url_encode(str, len, dstbuf, (len*3)+1);
	cell tmp;

	if (is_string(p1))
		make_string(&tmp, dstbuf);
	else
		make_cstring(&tmp, dstbuf);

	TPL_free(dstbuf);
	bool ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

static bool do_urldecode_2(query *q)
{
	GET_FIRST_ARG(p1,var);
	GET_NEXT_CHARS(p2,atom);
	CHECKED(plain_text(q, &p2));
	const char *str = C_STR(q, p2);
	size_t len = C_STRLEN(q, p2);
	char *dstbuf = TPL_malloc(len+1);
	CHECKED(dstbuf);
	size_t n = url_decode(str, len, dstbuf);
	cell tmp;

	if (is_string(p2))
		make_stringn(&tmp, dstbuf, n);
	else
		make_cstringn(&tmp, dstbuf, n);

	TPL_free(dstbuf);
	bool ok = unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

static bool bif_urlenc_3(query *q)
{
	GET_FIRST_CHARS(p1,atom_or_var);
	GET_NEXT_CHARS(p2,atom_or_var);

	if ((is_atom(p1) || is_string(p1)) && is_var(p2))
		return do_urlencode_2(q);
	else if (is_var(p1) && (is_atom(p2) || is_string(p2)))
		return do_urldecode_2(q);

	return throw_error(q, p1, p1_ctx, "instantiation_error", "atom");
}

static bool bif_atom_lower_2(query *q)
{
	GET_FIRST_ARG(p1,iso_atom);
	GET_NEXT_ARG(p2,iso_atom_or_var);
	const char *src = C_STR(q, p1), *end = src + C_STRLEN(q, p1);
	char *tmps = TPL_malloc(((end - src)*MAX_BYTES_PER_CODEPOINT)+1);
	CHECKED(tmps);
	char *dst = tmps;

	while (src < end) {
		int ch = get_char_utf8_to(&src, end);
		ch = towlower(ch);
		dst += put_char_utf8(dst, ch);
	}

	*dst = '\0';
	cell tmp;
	make_cstringn(&tmp, tmps, dst - tmps);			// mapped, it need not be as long as the source
	TPL_free(tmps);
	bool ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

static bool bif_atom_upper_2(query *q)
{
	GET_FIRST_ARG(p1,iso_atom);
	GET_NEXT_ARG(p2,iso_atom_or_var);
	const char *src = C_STR(q, p1), *end = src + C_STRLEN(q, p1);
	char *tmps = TPL_malloc(((end - src)*MAX_BYTES_PER_CODEPOINT)+1);
	CHECKED(tmps);
	char *dst = tmps;

	while (src < end) {
		int ch = get_char_utf8_to(&src, end);
		ch = towupper(ch);
		dst += put_char_utf8(dst, ch);
	}

	*dst = '\0';
	cell tmp;
	make_cstringn(&tmp, tmps, dst - tmps);			// mapped, it need not be as long as the source
	TPL_free(tmps);
	bool ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

// Text case-mapped to a string: [] is the empty string, not the text "[]", and the result is as long as the mapped
// text, which need not match the source (U+0131 upper-cases to the one-byte I).

static bool do_string_case_2(query *q, bool upper)
{
	GET_FIRST_CHARS(p1,atom);
	GET_NEXT_CHARS(p2,atom_or_var);
	CHECKED(plain_text(q, &p1));
	const char *src = is_nil(p1) ? "" : C_STR(q, p1);
	const char *end = src + (is_nil(p1) ? 0 : C_STRLEN(q, p1));
	char *tmps = TPL_malloc(((end - src)*MAX_BYTES_PER_CODEPOINT)+1);
	CHECKED(tmps);
	char *dst = tmps;

	while (src < end) {
		int ch = get_char_utf8_to(&src, end);
		dst += put_char_utf8(dst, upper ? towupper(ch) : towlower(ch));
	}

	cell tmp;

	if (dst > tmps)
		CHECKED(make_stringn(&tmp, tmps, dst - tmps), TPL_free(tmps));
	else
		make_atom(&tmp, g_nil_s);

	TPL_free(tmps);
	bool ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

static bool bif_string_lower_2(query *q)
{
	return do_string_case_2(q, false);
}

static bool bif_string_upper_2(query *q)
{
	return do_string_case_2(q, true);
}

#define FNV_OFFSET_64 0xCBF29CE484222325ULL
#define FNV_PRIME_64  0x100000001B3ULL

#ifdef __clang__
__attribute__((no_sanitize("unsigned-integer-overflow")))
#endif
static uint64_t fnv1a_64(const void* data, size_t size)
{
	const unsigned char* bytes = (const unsigned char*)data;
	unsigned long long hash = FNV_OFFSET_64;

	for (size_t i = 0; i < size; i++) {
		hash ^= bytes[i];
		hash *= FNV_PRIME_64;
	}

	return hash;
}

static bool bif_term_hash_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,integer_or_var);

	if (is_bigint(p2))
		return throw_error(q, p2, p2_ctx, "domain_error", "small_integer_range");

	// As in SWI, a term with variables has no hash yet: its printed names made one that changed from call to call

	if (is_var(p1) || has_vars(q, p1, p1_ctx))
		return true;

	cell tmp;

	if (is_smallint(p1)) {
		char tmpbuf[256];
		snprintf(tmpbuf, sizeof(tmpbuf), "%"PRId64"", (int64_t)get_smallint(p1));
		make_int(&tmp, fnv1a_64(tmpbuf, strlen(tmpbuf)));
	} else if (is_iso_atom(p1)) {
		make_int(&tmp, fnv1a_64(C_STR(q, p1), C_STRLEN(q, p1)));
	} else {
		// Canonical, so a packed list prints as its unpacked equal does: written, "abc" and [a,b,c] differed
		char *tmpbuf = print_canonical_to_strbuf(q, p1, p1_ctx, 1);
		CHECKED(tmpbuf);
		make_int(&tmp, fnv1a_64(tmpbuf, strlen(tmpbuf)));
		TPL_free(tmpbuf);
	}

	return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
}

static bool bif_hex_chars_2(query *q)
{
	GET_FIRST_ARG(p1,integer_or_var);
	GET_NEXT_CHARS(p2,atom_or_var);

	if (is_var(p1) && is_var(p2))
		return throw_error(q, p1, p1_ctx, "instantiation_error", "atom");

	if (is_var(p2)) {
		char tmpbuf[256];
		char *dst = tmpbuf;

		if (is_bigint(p1)) {
			size_t len = mp_int_string_len(&p1->val_bigint->ival, 16) -1;
			dst = TPL_malloc(len+10);
			CHECKED(dst);
			mp_int_to_string(&p1->val_bigint->ival, 16, dst, len+1);
		} else {
			pl_int v = get_smallint(p1);		// signed as number_chars is, not two's complement
			uint64_t mag = v < 0 ? 0 - (uint64_t)v : (uint64_t)v;
			snprintf(tmpbuf, sizeof(tmpbuf), "%s%"PRIx64"", v < 0 ? "-" : "", mag);
		}

		cell tmp;
		make_string(&tmp, dst);
		if (dst != tmpbuf) TPL_free(dst);
		bool ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
		unshare_cell(&tmp);
		return ok;
	}

	char *src = DUP_STRING(q, p2);
	char *end = NULL;
	mpz_t v2;
	mp_int_init(&v2);

	// Digits in either case, but all of it: "1g" or "" isn't a number.

	if ((mp_int_read_cstring(&v2, 16, src, &end) != MP_OK) || !*src || isspace((unsigned char)*src) || !end || *end) {
		mp_int_clear(&v2);
		TPL_free(src);
		return throw_error(q, p2, p2_ctx, "syntax_error", "illegal_number");
	}

	TPL_free(src);
	mp_small val;
	cell tmp = {0};

	if (mp_int_to_int(&v2, &val) == MP_RANGE) {
		tmp.tag = TAG_INT;
		tmp.num_cells = 1;
		tmp.val_bigint = TPL_malloc(sizeof(bigint));
		CHECKED(tmp.val_bigint);
		tmp.val_bigint->refcnt = 1;
		mp_int_init_copy(&tmp.val_bigint->ival, &v2);
		tmp.flags |= FLAG_INT_BIG | FLAG_MANAGED;
	} else {
		make_uint(&tmp, (unsigned long long)val);
	}

	mp_int_clear(&v2);
	bool ok = unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

static bool bif_octal_chars_2(query *q)
{
	GET_FIRST_ARG(p1,integer_or_var);
	GET_NEXT_CHARS(p2,atom_or_var);

	if (is_var(p1) && is_var(p2))
		return throw_error(q, p1, p1_ctx, "instantiation_error", "atom");

	if (is_var(p2)) {
		char tmpbuf[256];
		char *dst = tmpbuf;

		if (is_bigint(p1)) {
			size_t len = mp_int_string_len(&p1->val_bigint->ival, 8) -1;
			dst = TPL_malloc(len+10);
			CHECKED(dst);
			mp_int_to_string(&p1->val_bigint->ival, 8, dst, len+1);
		} else {
			pl_int v = get_smallint(p1);		// signed as number_chars is, not two's complement
			uint64_t mag = v < 0 ? 0 - (uint64_t)v : (uint64_t)v;
			snprintf(tmpbuf, sizeof(tmpbuf), "%s%"PRIo64"", v < 0 ? "-" : "", mag);
		}

		cell tmp;
		make_string(&tmp, dst);
		if (dst != tmpbuf) TPL_free(dst);
		bool ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
		unshare_cell(&tmp);
		return ok;
	}

	char *src = DUP_STRING(q, p2);
	char *end = NULL;
	mpz_t v2;
	mp_int_init(&v2);

	// Digits in either case, but all of it: "1g" or "" isn't a number.

	if ((mp_int_read_cstring(&v2, 8, src, &end) != MP_OK) || !*src || isspace((unsigned char)*src) || !end || *end) {
		mp_int_clear(&v2);
		TPL_free(src);
		return throw_error(q, p2, p2_ctx, "syntax_error", "illegal_number");
	}

	TPL_free(src);
	mp_small val;
	cell tmp = {0};

	if (mp_int_to_int(&v2, &val) == MP_RANGE) {
		tmp.tag = TAG_INT;
		tmp.num_cells = 1;
		tmp.val_bigint = TPL_malloc(sizeof(bigint));
		CHECKED(tmp.val_bigint);
		tmp.val_bigint->refcnt = 1;
		mp_int_init_copy(&tmp.val_bigint->ival, &v2);
		tmp.flags |= FLAG_INT_BIG | FLAG_MANAGED;
	} else {
		make_uint(&tmp, (unsigned long long)val);
	}

	mp_int_clear(&v2);
	bool ok = unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

// Whether a term is stored as a packed string: internal, as a list of characters equal to it is the same term (#1187)

static bool bif_sys_string_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	return is_string(p1);
}

static bool bif_uuid_1(query *q)
{
	GET_FIRST_ARG(p1,var);
	uuid u;
	uuid_gen(q->pl, &u);
	char tmpbuf[128];
	uuid_to_buf(&u, tmpbuf, sizeof(tmpbuf));
	cell tmp;
	make_string(&tmp, tmpbuf);
	bool ok = unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

// A packed string joins as its text, as a string does in SWI, not written out as the list it also is.

static char *concat_text(query *q, cell *c, pl_ctx c_ctx, size_t *n)
{
	if (!is_string(c))
		return print_term_to_strbufn(q, c, c_ctx, 1, n);

	return dup_text(q->pl, c, n);
}

static bool bif_atomic_concat_3(query *q)
{
	GET_FIRST_CHARS(p1,atomic);
	GET_NEXT_CHARS(p2,atomic);
	GET_NEXT_CHARS(p3,atom_or_var);
	size_t n1, n2;		// by length: either may hold a NUL
	char *src1 = concat_text(q, p1, p1_ctx, &n1);
	CHECKED(src1);
	char *src2 = concat_text(q, p2, p2_ctx, &n2);
	CHECKED(src2, TPL_free(src1));
	SB(pr);
	SB_strcatn(pr, src1, n1);
	SB_strcatn(pr, src2, n2);
	TPL_free(src1);
	TPL_free(src2);
	cell tmp;
	make_cstringn(&tmp, SB_cstr(pr), SB_strlen(pr));
	SB_free(pr);
	bool ok = unify(q, p3, p3_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

// Split mode: Atom is bound and List isn't, so break Atom apart on
// each occurrence of Sep. Pieces are always atoms, and an empty piece
// is '' - so 'a--b' split on '-' gives [a,'',b].

static bool do_atomic_list_concat_split(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx, cell *p3, pl_ctx p3_ctx)
{
	CHECKED(plain_text(q, &p2) && plain_text(q, &p3));
	char *sep_alloc = NULL;
	const char *sep, *src;
	size_t sep_len, src_len;

	if (is_atom(p2)) {
		sep = C_STR(q, p2);
		sep_len = C_STRLEN(q, p2);
	} else {
		sep = sep_alloc = print_term_to_strbuf(q, p2, p2_ctx, 1);
		CHECKED(sep_alloc);
		sep_len = strlen(sep);
	}

	if (!sep_len) {
		TPL_free(sep_alloc);
		return throw_error(q, p2, p2_ctx, "domain_error", "non_empty_atom");
	}

	src = C_STR(q, p3);
	src_len = C_STRLEN(q, p3);
	CHECKED(init_tmp_heap(q), TPL_free(sep_alloc));
	const char *start = src, *end = src + src_len;

	while (true) {
		const char *ptr = NULL;

		for (const char *s = start; (size_t)(end - s) >= sep_len; s++) {
			if (!memcmp(s, sep, sep_len)) {
				ptr = s;
				break;
			}
		}

		cell tmp;
		make_cstringn(&tmp, start, (ptr ? ptr : end) - start);
		append_list(q, &tmp);

		if (!ptr)
			break;

		start = ptr + sep_len;
	}

	TPL_free(sep_alloc);
	cell *l = end_list_made(q);
	CHECKED(l);
	return unify(q, p1, p1_ctx, l, q->st.cur_ctx);
}

// Join mode: the list is proper, so run the elements together with Sep
// between them. A var element means we can't join; whether that's an
// error or a cue to split instead is the caller's call - atomic_list_-
// concat/2 has no separator to split on, so for it it's always an error.

static bool do_atomic_list_concat_join(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx, cell *p3, pl_ctx p3_ctx, bool can_split)
{
	cell *p1_orig = p1;
	pl_ctx p1_orig_ctx = p1_ctx;
	PROLOG_LIST_HANDLER(p1);
	SB(pr);

	while (is_list(p1)) {
		cell *h = PROLOG_LIST_HEAD(p1);
		h = deref(q, h, p1_ctx);

		if (is_var(h)) {
			SB_free(pr);

			if (!can_split || is_var(p3))
				return throw_error(q, h, q->latest_ctx, "instantiation_error", "atomic");

			return do_atomic_list_concat_split(q, p1_orig, p1_orig_ctx, p2, p2_ctx, p3, p3_ctx);
		}

		const pl_ctx h_ctx = q->latest_ctx;
		pack_text(q, &h, h_ctx);

		if (!is_atomic(h)) {
			SB_free(pr);
			return throw_error(q, h, h_ctx, "type_error", "atomic");
		}

		// By length throughout: an element or the separator may hold a NUL.
		size_t n;
		char *dst = concat_text(q, h, h_ctx, &n);
		CHECKED(dst, SB_free(pr));
		SB_strcatn(pr, dst, n);
		TPL_free(dst);

		p1 = PROLOG_LIST_TAIL(p1);
		p1 = deref(q, p1, p1_ctx);
		p1_ctx = q->latest_ctx;

		if (is_list(p1)) {
			dst = concat_text(q, p2, p2_ctx, &n);
			CHECKED(dst, SB_free(pr));
			SB_strcatn(pr, dst, n);
			TPL_free(dst);
		}
	}

	cell tmp;
	make_cstringn(&tmp, SB_cstr(pr), SB_strlen(pr));
	SB_free(pr);
	bool ok = unify(q, p3, p3_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

static bool bif_atomic_list_concat_2(query *q)
{
	GET_FIRST_ARG(p1,list_or_nil_or_var);
	GET_NEXT_CHARS(p2,atom_or_var);
	bool is_partial;

	// There's no separator here, so nothing to split on: a list that
	// isn't fully there is an error, not a request to split...

	if (!check_list(q, p1, p1_ctx, &is_partial, NULL)) {
		if (is_partial)
			return throw_error(q, p1, p1_ctx, "instantiation_error", "not_sufficiently_instantiated");

		return throw_error(q, p1, p1_ctx, "type_error", "list");
	}

	cell tmp;
	make_atom(&tmp, g_empty_s);
	return do_atomic_list_concat_join(q, p1, p1_ctx, &tmp, q->st.cur_ctx, p2, p2_ctx, false);
}

static bool bif_atomic_list_concat_3(query *q)
{
	GET_FIRST_ARG(p1,list_or_nil_or_var);
	GET_NEXT_CHARS(p2,atomic);
	GET_NEXT_CHARS(p3,atom_or_var);
	bool is_partial;

	if (!check_list(q, p1, p1_ctx, &is_partial, NULL)) {
		if (!is_partial)
			return throw_error(q, p1, p1_ctx, "type_error", "list");

		if (is_var(p3))
			return throw_error(q, p3, p3_ctx, "instantiation_error", "not_sufficiently_instantiated");

		return do_atomic_list_concat_split(q, p1, p1_ctx, p2, p2_ctx, p3, p3_ctx);
	}

	return do_atomic_list_concat_join(q, p1, p1_ctx, p2, p2_ctx, p3, p3_ctx, true);
}

static bool bif_replace_4(query *q)
{
	GET_FIRST_CHARS(p1,atom);
	GET_NEXT_CHARS(p2,atom);
	GET_NEXT_CHARS(p3,atom);
	GET_NEXT_ARG(p4,var);
	CHECKED(plain_text(q, &p1) && plain_text(q, &p2) && plain_text(q, &p3));
	size_t srclen = C_STRLEN(q, p1);
	const char *src = C_STR(q, p1);
	const char *s1 = C_STR(q, p2);
	const char *s2 = C_STR(q, p3);
	size_t s1len = C_STRLEN(q, p2);
	size_t s2len = C_STRLEN(q, p3);

	if (!s1len)
		return throw_error(q, p2, p2_ctx, "domain_error", "non_empty_atom");

	SB(pr);

	// By length, not strncmp: a shorter tail matched and wrapped srclen, and a NUL stopped the compare early

	while (srclen > 0) {
		if ((srclen >= s1len) && !memcmp(src, s1, s1len)) {
			SB_strcatn(pr, s2, s2len);
			src += s1len;
			srclen -= s1len;
		} else {
			SB_strcatn(pr, src, 1);
			src++;
			srclen--;
		}
	}

	cell tmp;

	if (SB_strlen(pr))
		make_stringn(&tmp, SB_cstr(pr), SB_strlen(pr));
	else
		make_atom(&tmp, g_nil_s);

	SB_free(pr);
	bool ok = unify(q, p4, p4_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

static void load_properties(module *m);

static bool bif_sys_load_properties_0(query *q)
{
	load_properties(q->st.m);
	return true;
}

static void load_flags(query *q);

static bool bif_sys_load_flags_0(query *q)
{
	load_flags(q);
	return true;
}

static void do_template(char *tmpbuf, size_t buflen, const char *name, unsigned arity, const char *help, bool function, bool quote)
{
	SB(t);

	if (quote) {
		SB_sprintf(t, "template('%s'", name);
	} else {
		SB_sprintf(t, "template(%s", name);
	}

	if (arity)
		SB_strcat(t, "(");

	const char *src = help + (function?1:0);

	// Split by hand: Cosmopolitan's sscanf() fails every %[^,], which left the buffers it was to fill as they were.
	// A function's arguments and result each lose their first character, the mode, as they always have.

	for (unsigned i = 0; i < arity; i++) {
		const char *end = strchr(src, ',');
		size_t len = end ? (size_t)(end - src) : strlen(src);

		if (i > 0)
			SB_strcat(t, ",");

		SB_strcatn(t, src, len);

		if (end)
			src = end + 1 + (function && end[1] ? 1 : 0);
	}

	if (arity)
		SB_strcat(t, ")");

	if (function) {
		SB_sprintf(t, ",%s", src);
	}

	snprintf(tmpbuf, buflen, "%s", SB_cstr(t));
	SB_free(t);
}

static bool bif_sys_predicate_property_2(query *q)
{
	GET_FIRST_ARG(p1,callable);
	GET_NEXT_ARG(p2,atom_or_var);
	cell tmp;
	bool found = false, evaluable = false;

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

	if (get_builtin_term(q->st.m, p1, &found, &evaluable), found) {
		if (evaluable)
			return false;

		make_atom(&tmp, new_atom(q->pl, "built_in"));

		if (unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx))
			return true;

		make_atom(&tmp, new_atom(q->pl, "static"));

		if (unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx))
			return true;

		make_atom(&tmp, new_atom(q->pl, "dynamic"));

		if (unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx))
			return false;

		// Properties a system predicate doesn't have, as against no property at all.

		static const char *props[] = {"exported", "public", "multifile", "discontiguous",
			"thread_local", "foreign", "private", "tabled", "incremental", "choice_construct", "visible", NULL};

		for (const char **pp = props; is_atom(p2) && *pp; pp++) {
			if (!CMP_STRING_TO_CSTR(q, p2, *pp))
				return !strcmp(*pp, "visible");
		}

		return throw_error(q, p2, p2_ctx, "domain_error", "predicate_property");
	}

	predicate *pr = find_predicate(q->st.m, p1);

	// A system predicate written in Prolog is in system or user, and seen
	// from every module.

	if (!pr) {
		predicate *pr2 = find_predicate(q->pl->system_m, p1);

		if (!pr2)
			pr2 = find_predicate(q->pl->user_m, p1);

		if (pr2 && pr2->is_builtin)
			pr = pr2;
	}

	if (!pr)
		return false;

	if (pr->alias)
		pr = pr->alias;

	if (pr->is_builtin) {
		make_atom(&tmp, new_atom(q->pl, "built_in"));

		if (unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx))
			return true;
	}

	if (!pr->is_dynamic) {
		make_atom(&tmp, new_atom(q->pl, "static"));

		if (unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx))
			return true;
	}

	if (pr->is_dynamic) {
		make_atom(&tmp, new_atom(q->pl, "dynamic"));

		if (unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx))
			return true;
	}

	if (pr->is_thread_local) {
		make_atom(&tmp, new_atom(q->pl, "thread_local"));

		if (unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx))
			return true;
	}

	if (pr->is_incremental) {
		make_atom(&tmp, new_atom(q->pl, "incremental"));

		if (unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx))
			return true;
	}

	if (pr->is_multifile) {
		make_atom(&tmp, new_atom(q->pl, "multifile"));

		if (unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx))
			return true;
	}

	// Enumerating found it among the recorded properties, but asked for by name it failed

	if (pr->is_discontiguous) {
		make_atom(&tmp, new_atom(q->pl, "discontiguous"));

		if (unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx))
			return true;
	}

	if (pr->is_public) {
		make_atom(&tmp, new_atom(q->pl, "public"));

		if (unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx))
			return true;
	}

	if (pr->is_public) {
		make_atom(&tmp, new_atom(q->pl, "exported"));

		if (unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx))
			return true;
	}

	make_atom(&tmp, new_atom(q->pl, "meta_predicate"));

	if (unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx))
		return true;

	make_atom(&tmp, new_atom(q->pl, "visible"));

	if (unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx))
		return true;

	return false;
}

static bool append_indicator(query *q, pl_idx name, unsigned arity)
{
	cell tmp[3];
	make_instr(tmp, g_slash_s, NULL, 2, 2);
	SET_OP(tmp, OP_YFX);
	make_atom(tmp+1, name);
	make_int(tmp+2, arity);
	return append_list(q, tmp) != NULL;
}

// '$builtin_indicators'(-List), the public builtins as Name/Arity for
// predicate_property(system:H, _) to enumerate: C ones, then those
// library/builtins.pl defines. May hold duplicates.

static bool bif_sys_builtin_indicators_1(query *q)
{
	GET_FIRST_ARG(p1,var);
	CHECKED(init_tmp_heap(q));
	sliter *iter = sl_first(q->pl->biftab);
	builtins *ptr;

	while (sl_next(iter, (void**)&ptr)) {
		if ((ptr->name[0] == '$') || ptr->evaluable || ptr->ffi)
			continue;

		CHECKED(append_indicator(q, new_atom(q->pl, ptr->name), ptr->arity), sl_done(iter));
	}

	sl_done(iter);
	module *mods[] = { q->pl->system_m, q->pl->user_m };

	for (unsigned i = 0; i < sizeof(mods)/sizeof(mods[0]); i++) {
		iter = sl_first(mods[i]->index);
		predicate *pr;

		while (sl_next(iter, (void**)&pr)) {
			if (!pr->is_builtin || pr->is_abolished || (C_STR(q, &pr->key)[0] == '$'))
				continue;

			CHECKED(append_indicator(q, pr->key.val_off, get_arity(&pr->key)), sl_done(iter));
		}

		sl_done(iter);
	}

	cell *l = end_list(q);
	CHECKED(l);
	return unify(q, p1, p1_ctx, l, q->st.cur_ctx);
}

// '$predicate_counts'(:Head, -Clauses, -Rules), for predicate_property/2's
// number_of_clauses and number_of_rules: fails unless Head's predicate is
// dynamic or has clauses here, so not for one only imported.

static bool bif_sys_predicate_counts_3(query *q)
{
	GET_FIRST_ARG(p1,callable);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,any);
	module *m = running_module(q);

	if (is_named(p1, g_colon_s) && (get_arity(p1) == 2)) {
		cell *cm = deref(q, p1 + 1, p1_ctx);

		if (!is_atom(cm) || !(m = find_module_of(q->pl, cm)))
			return false;

		p1 = deref(q, p1 + 2, p1_ctx);

		if (!is_callable(p1))
			return false;
	}

	predicate *pr = find_predicate(m, p1);

	if (pr && pr->is_thread_local)
		pr = thread_local_shadow(pr);

	if (!pr || (!pr->head && !pr->is_dynamic))
		return false;

	pl_int clauses = 0, rules = 0;
	prolog_lock_mod(q->pl, pr->m);
	predicate *worker = tbl_worker_of(pr);			// where a tabled one's clauses are

	for (rule *r = worker ? worker->head : pr->head; r; r = r->next) {
		if (r->dbgen_retracted)
			continue;

		clauses++;

		if (!r->cl.is_fact)
			rules++;
	}

	prolog_unlock_mod(q->pl, pr->m);
	cell tmp;
	make_int(&tmp, clauses);

	if (!unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx))
		return false;

	make_int(&tmp, rules);
	return unify(q, p3, p3_ctx, &tmp, q->st.cur_ctx);
}

static bool bif_sys_evaluable_property_2(query *q)
{
	GET_FIRST_ARG(p1,callable);
	GET_NEXT_ARG(p2,atom_or_var);
	cell tmp;
	bool found = false, evaluable = false;

	if (CMP_STRING_TO_CSTR(q, p2, "built_in")
		&& CMP_STRING_TO_CSTR(q, p2, "static")
		&& CMP_STRING_TO_CSTR(q, p2, "dynamic")
		&& CMP_STRING_TO_CSTR(q, p2, "foreign")
		)
		return throw_error(q, p2, p2_ctx, "domain_error", "evaluable_property");

	if (get_builtin_term(q->st.m, p1, &found, &evaluable), found) {
		if (!evaluable
			&& CMP_STRING_TO_CSTR(q, p1, "integer")	// both evaluable & predicate
			&& CMP_STRING_TO_CSTR(q, p1, "float")	// both evaluable & predicate
			&& !get_evaluable_by_atom(q->pl, p1->val_off, get_arity(p1))	// a foreign function registered as both
			)
			return false;

		make_atom(&tmp, new_atom(q->pl, "built_in"));

		if (unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx))
			return true;

		make_atom(&tmp, new_atom(q->pl, "static"));

		if (unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx))
			return true;

		make_atom(&tmp, new_atom(q->pl, "dynamic"));

		if (unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx))
			return false;

		make_atom(&tmp, new_atom(q->pl, "foreign"));

		if (unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx))
			return false;

		return throw_error(q, p2, p2_ctx, "domain_error", "evaluable_property");
	}

	return false;
}

// The ISO character classes char_type/2 builds on, as Scryer has them

static bool is_graphic_ch(int ch) { return ch && (ch < 128) && strchr("#$&*+-./:<=>?@^~", ch); }
static bool is_solo_ch(int ch) { return ch && (ch < 128) && strchr("!(),;[]{}|%", ch); }
static bool is_meta_ch(int ch) { return ch && (ch < 128) && strchr("\\'\"`", ch); }
static bool is_alnum_ch(int ch) { return (ch == '_') || uni_isalnum(ch); }

static bool bif_char_type_2(query *q)
{
	GET_FIRST_ARG(p1,atom_or_integer);
	GET_NEXT_ARG(p2,atom_or_compound);
	int ch;

	if (is_bigint(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "small_integer_range");

	if (is_atom(p1)) {
		if (C_STRLEN_UTF8(p1) != 1)
			return false;

		ch = peek_char_utf8(C_STR(q, p1));
	} else
		ch = get_smallint(p1);

	// alpha and alnum take _ as ISO's alpha char does; alphabetic and alphanumeric do not
	if (!CMP_STRING_TO_CSTR(q, p2, "alpha"))
		return (ch == '_') || uni_isalpha(ch);
	else if (!CMP_STRING_TO_CSTR(q, p2, "alphabetic"))
		return uni_isalpha(ch);
	else if (!CMP_STRING_TO_CSTR(q, p2, "alnum"))
		return is_alnum_ch(ch);
	else if (!CMP_STRING_TO_CSTR(q, p2, "alphanumeric"))
		return uni_isalnum(ch);
	else if (!CMP_STRING_TO_CSTR(q, p2, "prolog"))
		return is_graphic_ch(ch) || is_alnum_ch(ch) || is_solo_ch(ch) || is_space_utf8(ch) || is_meta_ch(ch);
	else if (!CMP_STRING_TO_CSTR(q, p2, "binary_digit"))
		return (ch == '0') || (ch == '1');
	else if (!CMP_STRING_TO_CSTR(q, p2, "control"))
		return ((ch >= 0) && (ch < 32)) || ((ch >= 127) && (ch < 160));
	else if (!CMP_STRING_TO_CSTR(q, p2, "symbolic_control"))
		return ch && (ch < 128) && strchr("abfnrtv0", ch);
	else if (!CMP_STRING_TO_CSTR(q, p2, "symbolic_hexadecimal"))
		return ch == 'x';
	// The digit types are ASCII, as in Scryer, and numeric takes any decimal digit (١ too), not what the C library says
	else if (!CMP_STRING_TO_CSTR(q, p2, "hexadecimal_digit"))
		return is_ascii_digit(ch) || ((ch >= 'a') && (ch <= 'f')) || ((ch >= 'A') && (ch <= 'F'));
	else if (!CMP_STRING_TO_CSTR(q, p2, "octal_digit"))
		return (ch >= '0') && (ch <= '7');
	else if (!CMP_STRING_TO_CSTR(q, p2, "decimal_digit"))
		return is_ascii_digit(ch);
	else if (!CMP_STRING_TO_CSTR(q, p2, "numeric"))
		return uni_isdigit(ch);
	else if (!CMP_STRING_TO_CSTR(q, p2, "whitespace"))
		return is_space_utf8(ch);
	else if (!CMP_STRING_TO_CSTR(q, p2, "lower") && !get_arity(p2))
		return uni_islower(ch);
	else if (!CMP_STRING_TO_CSTR(q, p2, "upper") && !get_arity(p2))
		return uni_isupper(ch);
	else if (!CMP_STRING_TO_CSTR(q, p2, "lower") && get_arity(p2)) {
		cell *arg21 = deref(q, p2+1, p2_ctx);
		pl_ctx arg21_ctx = q->latest_ctx;
		char tmpbuf[MAX_BYTES_PER_CODEPOINT+1];
		put_char_utf8(tmpbuf, towlower(ch));
		cell tmp;
		make_string(&tmp, tmpbuf);
		bool ok = unify(q, arg21, arg21_ctx, &tmp, q->st.cur_ctx);
		unshare_cell(&tmp);
		return ok;
	} else if (!CMP_STRING_TO_CSTR(q, p2, "upper") && get_arity(p2)) {
		cell *arg21 = deref(q, p2+1, p2_ctx);
		pl_ctx arg21_ctx = q->latest_ctx;
		char tmpbuf[MAX_BYTES_PER_CODEPOINT+1];
		put_char_utf8(tmpbuf, towupper(ch));
		cell tmp;
		make_string(&tmp, tmpbuf);
		bool ok = unify(q, arg21, arg21_ctx, &tmp, q->st.cur_ctx);
		unshare_cell(&tmp);
		return ok;
	} else if (!CMP_STRING_TO_CSTR(q, p2, "graphic"))
		return is_graphic_ch(ch);
	else if (!CMP_STRING_TO_CSTR(q, p2, "graphic_token"))
		return (ch == '\\') || is_graphic_ch(ch);
	else if (!CMP_STRING_TO_CSTR(q, p2, "ascii_graphic"))
		return iswgraph(ch) && (ch < 128);
	else if (!CMP_STRING_TO_CSTR(q, p2, "ascii"))
		return ch < 128;
	else if (!CMP_STRING_TO_CSTR(q, p2, "ascii_punctuation"))
		return is_ascii_graph(ch) && !isalnum(ch);
	else if (!CMP_STRING_TO_CSTR(q, p2, "octet"))
		return ch < 256;
	else if (!CMP_STRING_TO_CSTR(q, p2, "layout"))
		return is_space_utf8(ch);
	else if (!CMP_STRING_TO_CSTR(q, p2, "exponent"))
		return (ch == 'e') || (ch == 'E');
	else if (!CMP_STRING_TO_CSTR(q, p2, "sign"))
		return (ch == '-') || (ch == '+');
	else if (!CMP_STRING_TO_CSTR(q, p2, "meta"))
		return is_meta_ch(ch);
	else if (!CMP_STRING_TO_CSTR(q, p2, "solo"))
		return is_solo_ch(ch);

	return false;
}

static bool bif_sys_lt_3(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_ARG(p2,integer);
	GET_NEXT_ARG(p3,integer);

	if (is_bigint(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "small_integer_range");

	if (is_bigint(p2))
		return throw_error(q, p2, p2_ctx, "domain_error", "small_integer_range");

	pl_idx cp = get_smalluint(p3);
	pl_int num = get_smallint(p1);

	if (num < get_smallint(p2)) {
		set_smallint(p1, num+1);
		drop_barrier(q, cp);
		return true;
	}

	// The last solution: cut the goal's choices back to its barrier, as once/1 does.

	frame *f = GET_CURR_FRAME();
	f->chgen = GET_CHOICE(cp)->gen;
	cut(q);
	drop_barrier(q, cp);
	return true;
}

static bool bif_limit_2(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_ARG(p2,callable);
	bool status;

	if (!goal_arg_ok(q, p2, p2_ctx, &status))
		return status;

	if (is_bigint(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "small_integer_range");

	if (get_smallint(p1) <= 0)
		return false;

	cell *tmp = prepare_call(q, CALL_NOSKIP, p2, p2_ctx, 5);
	CHECKED(tmp);
	pl_idx num_cells = p2->num_cells;
	make_instr(tmp+num_cells++, g_fail_s, bif_sys_lt_3, 3, 3);
	make_int(tmp+num_cells++, 1);
	make_int(tmp+num_cells++, get_smallint(p1));
	make_uint(tmp+num_cells++, q->st.cp);
	make_call(q, tmp+num_cells);
	CHECKED(push_fail_on_retry_with_barrier(q));
	q->st.instr = tmp;
	return true;
}

static bool bif_sys_gt_3(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_ARG(p2,integer);
	GET_NEXT_ARG(p3,integer);

	if (is_bigint(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "small_integer_range");

	if (is_bigint(p2))
		return throw_error(q, p2, p2_ctx, "domain_error", "small_integer_range");

	pl_int num = get_smallint(p1);

	if (num <= get_smallint(p2)) {
		set_smallint(p1, num+1);
		return false;
	}

	drop_barrier(q, get_smalluint(p3));
	return true;
}

static bool bif_offset_2(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_ARG(p2,callable);
	bool status;

	if (!goal_arg_ok(q, p2, p2_ctx, &status))
		return status;

	if (is_bigint(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "small_integer_range");

	cell *tmp = prepare_call(q, CALL_NOSKIP, p2, p2_ctx, 5);
	CHECKED(tmp);
	pl_idx num_cells = p2->num_cells;
	make_instr(tmp+num_cells++, g_fail_s, bif_sys_gt_3, 3, 3);
	make_int(tmp+num_cells++, 1);
	make_int(tmp+num_cells++, get_smallint(p1));
	make_uint(tmp+num_cells++, q->st.cp);
	make_call(q, tmp+num_cells);
	CHECKED(push_fail_on_retry_with_barrier(q));
	q->st.instr = tmp;
	return true;
}

static bool bif_sys_ne_2(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_ARG(p2,integer);

	if (is_bigint(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "small_integer_range");

	if (is_bigint(p2))
		return throw_error(q, p2, p2_ctx, "domain_error", "small_integer_range");

	pl_int num = get_smallint(p1);

	if (num != get_smallint(p2)) {
		set_smallint(p1, num+1);
		return false;
	}

	drop_choice(q);
	return true;
}

static bool bif_sys_incr_2(query *q)
{
	GET_FIRST_ARG(p1, integer_or_var);
	GET_NEXT_ARG(p2, integer);

	if (is_bigint(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "small_integer_range");

	pl_int n = get_smallint(p2);
	n++;
	set_smallint(p2, n);

	if (is_integer(p1))
		return get_smallint(p1) == n;

	return unify(q, p1, p1_ctx, p2, q->st.cur_ctx);
}

static bool bif_call_nth_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,integer_or_var);

	if (is_bigint(p2))
		return throw_error(q, p2, p2_ctx, "domain_error", "small_integer_range");

	if (is_integer(p2) && is_zero(p2))
		return false;

	if (is_integer(p2) && is_negative(p2))
		return throw_error(q, p2, p2_ctx, "domain_error", "not_less_than_zero");

	// Check the goal only after Nth, so call_nth(_, 0) fails, re issue #1155
	if (!is_callable(p1))
		return throw_error(q, p1, p1_ctx, "type_error", "callable");

	if (is_var(p2)) {
		cell *tmp = prepare_call(q, CALL_NOSKIP, p1, p1_ctx, 6);
		pl_idx num_cells = p1->num_cells;
		make_instr(tmp+num_cells++, g_sys_incr_s, bif_sys_incr_2, 2, 2);
		GET_RAW_ARG(2,p2_raw);
		tmp[num_cells] = *p2_raw;
		tmp[num_cells++].num_cells = 1;
		make_int(tmp+num_cells++, 0);
		make_instr(tmp+num_cells++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
		make_uint(tmp+num_cells++, q->st.cp);
		make_call(q, tmp+num_cells);
		CHECKED(push_fail_on_retry_with_barrier(q));
		q->st.instr = tmp;
		return true;
	}

	cell *tmp = prepare_call(q, CALL_NOSKIP, p1, p1_ctx, 7);
	pl_idx num_cells = p1->num_cells;
	make_instr(tmp+num_cells++, g_sys_ne_s, bif_sys_ne_2, 2, 2);
	make_int(tmp+num_cells++, 1);
	make_int(tmp+num_cells++, get_smallint(p2));
	make_instr(tmp+num_cells++, g_cut_s, bif_iso_cut_0, 0, 0);
	make_instr(tmp+num_cells++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
	make_uint(tmp+num_cells++, q->st.cp);
	make_call(q, tmp+num_cells);
	CHECKED(push_fail_on_retry_with_barrier(q));
	q->st.instr = tmp;
	return true;
}

// Text of a string_concat/3 argument, by length as it may hold a NUL: [] is the empty string, a number is written out into *buf.

static const char *string_concat_text(query *q, cell *c, pl_ctx c_ctx, size_t *len, char **buf)
{
	*buf = NULL;

	if (is_nil(c)) {
		*len = 0;
		return "";
	}

	if (is_number(c))
		return *buf = print_term_to_strbufn(q, c, c_ctx, 1, len);

	if (is_bytes(c))
		return *buf = dup_text(q->pl, c, len);

	*len = C_STRLEN(q, c);
	return C_STR(q, c);
}

static bool make_string_piece(cell *d, const char *s, size_t len)
{
	if (len)
		return make_stringn(d, s, len);

	make_atom(d, g_nil_s);
	return true;
}

static bool bif_string_concat_3(query *q)
{
	GET_FIRST_CHARS(p1,atomic_or_var);
	GET_NEXT_CHARS(p2,atomic_or_var);
	GET_NEXT_CHARS(p3,atomic_or_var);

	if (is_var(p3) && (is_var(p1) || is_var(p2)))
		return throw_error(q, is_var(p1) ? p1 : p2, is_var(p1) ? p1_ctx : p2_ctx, "instantiation_error", "atomic");

	char *buf1 = NULL, *buf2 = NULL, *buf3 = NULL;
	size_t len1 = 0, len2 = 0, len3 = 0;
	const char *s1 = NULL, *s2 = NULL, *s3 = NULL;

	if (!is_var(p1))
		CHECKED(s1 = string_concat_text(q, p1, p1_ctx, &len1, &buf1));

	if (!is_var(p2))
		CHECKED(s2 = string_concat_text(q, p2, p2_ctx, &len2, &buf2), TPL_free(buf1));

	if (!is_var(p3))
		CHECKED(s3 = string_concat_text(q, p3, p3_ctx, &len3, &buf3), TPL_free(buf1), TPL_free(buf2));

	// The one piece to bind, if any: the whole text, or what is left of the third argument.
	cell *c = NULL;
	pl_ctx c_ctx = 0;
	const char *s = NULL;
	size_t len = 0;
	bool ok = true;
	SB(pr);

	if (is_var(p3)) {
		SB_strcatn(pr, s1, len1);
		SB_strcatn(pr, s2, len2);
		c = p3; c_ctx = p3_ctx; s = SB_cstr(pr); len = SB_strlen(pr);
	} else if (is_var(p1) && is_var(p2))
		ok = do_concat_split(q, p1, p1_ctx, p2, p2_ctx, p3, s3, len3, true);
	else if (is_var(p1)) {
		ok = (len2 <= len3) && !memcmp(s3+len3-len2, s2, len2);
		c = p1; c_ctx = p1_ctx; s = s3; len = len3-len2;
	} else if (is_var(p2)) {
		ok = (len1 <= len3) && !memcmp(s3, s1, len1);
		c = p2; c_ctx = p2_ctx; s = s3+len1; len = len3-len1;
	} else
		ok = (len1+len2 == len3) && !memcmp(s3, s1, len1) && !memcmp(s3+len1, s2, len2);

	if (ok && c) {
		cell tmp;
		CHECKED(make_string_piece(&tmp, s, len), SB_free(pr), TPL_free(buf1), TPL_free(buf2), TPL_free(buf3));
		ok = unify(q, c, c_ctx, &tmp, q->st.cur_ctx);
		unshare_cell(&tmp);
	}

	SB_free(pr);
	TPL_free(buf1);
	TPL_free(buf2);
	TPL_free(buf3);
	return ok;
}

// Bytes of an atom's or a packed string's UTF-8, as stored: O(1), where string_length/2 counts characters.

static bool bif_sys_byte_length_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,integer_or_var);
	cell tmp;

	if (is_var(p1))
		return throw_error(q, p1, p1_ctx, "instantiation_error", "not_sufficiently_instantiated");
	else if (is_nil(p1))
		make_int(&tmp, 0);
	else if (is_string(p1) || is_atom(p1))
		make_uint(&tmp, C_STRLEN(q, p1));
	else
		return throw_error(q, p1, p1_ctx, "type_error", "string");

	return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
}

// Atom's name is in the atom table already, so a functor of that name adds nothing to it.

static bool bif_sys_interned_atom_1(query *q)
{
	GET_FIRST_ARG(p1,atom);
	return get_atom_idx(q->pl, p1) != ERR_IDX;
}

static bool bif_string_length_2(query *q)
{
	GET_FIRST_ARG(p1,atom_or_list_or_nil);
	GET_NEXT_ARG(p2,integer_or_var);

	if (is_interned(p1) && !CMP_STRING_TO_CSTR(q, p1, "[]")) {
		cell tmp;
		make_int(&tmp, 0);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	}

	if (is_atom(p1)) {
		cell tmp;
		make_int(&tmp, is_bytes(p1) ? C_STRLEN(q, p1) : C_STRLEN_UTF8(p1));
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	}

	bool has_var = false, is_partial = false;

	if (q->st.m->flags.double_quote_chars
		&& !is_cyclic_term(q, p1, p1_ctx)
		&& scan_is_chars_list2(q, p1, p1_ctx, true, &has_var, &is_partial)
		&& !is_partial) {
		size_t n = 0;		// the scan gives the length of the text in UTF-8 bytes
		PROLOG_LIST_HANDLER(p1);

		while (is_list(p1)) {
			PROLOG_LIST_HEAD(p1);
			p1 = PROLOG_LIST_TAIL(p1);
			p1 = deref(q, p1, p1_ctx);
			p1_ctx = q->latest_ctx;
			n++;
		}

		cell tmp;
		make_int(&tmp, n);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	}

	if (has_var)
		return throw_error(q, p1, p1_ctx, "instantiation_error", "args_not_sufficiently_instantiated");

	return throw_error(q, p1, p1_ctx, "type_error", "chars");
}

static bool bif_numlist_3(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_ARG(p2,integer);
	GET_NEXT_ARG(p3,any);

	if (is_bigint(p1) || is_bigint(p2)) {
		if (compare(q, p1, p1_ctx, p2, p2_ctx) > 0)
			return false;

		return throw_error(q, is_bigint(p1) ? p1 : p2, is_bigint(p1) ? p1_ctx : p2_ctx, "representation_error", "max_integer");
	}

	pl_int from = get_smallint(p1);
	pl_int to = get_smallint(p2);

	if (from > to)
		return false;

	// Unsigned, as min_integer to max_integer overflowed to an empty list, and bounded by what the heap can index

	uint64_t span = (uint64_t)to - (uint64_t)from;

	if (span >= (UINT32_MAX / 2))
		return throw_error(q, p2, p2_ctx, "resource_error", "memory");

	CHECKED(init_tmp_heap(q));

	for (uint64_t i = 0; i <= span; i++) {
		cell tmp;
		make_int(&tmp, (pl_int)((uint64_t)from + i));
		cell *l = append_list(q, &tmp);
		CHECKED(l);
		l->flags |= FLAG_INTERNED_GROUND;
	}

	cell *l = end_list(q);
	CHECKED(l);
	l->flags |= FLAG_INTERNED_GROUND;
	return unify(q, p3, p3_ctx, l, q->st.cur_ctx);
}

// module:goal

bool bif_iso_qualify_2(query *q)
{
	GET_FIRST_ARG(p1,atom_or_var);
	GET_NEXT_ARG(p2,callable);
	module *m = q->st.m;
	uint32_t mid = q->st.mid;

	cell atom;

	if (is_cstring(p2)) {				// not in place, as it can be in a clause that other threads run
		atom = *p2;
		convert_to_literal(m, &atom);
		p2 = &atom;
	}

	if (is_cyclic_qualified(q, p2, p2_ctx))
		return throw_error(q, p2, p2_ctx, "type_error", "acyclic_term");

	if (is_atom(p1)) {
		m = find_module_of(q->pl, p1);

		if (!m && strcmp(C_STR(q, p1), "loader"))
			return throw_error(q, p1, q->st.cur_ctx, "existence_error", "module");

		if (!m)
			m = q->st.m;
		else
			mid = named_module_id(q->pl, m, p1);
	}

	bool status;

	if (get_arity(p2) && !call_check(q, p2, &status, false))
		return status;

	// A cut in Goal cuts the clause, as in SWI: M:Goal sets the module, it isn't a meta-call. A Goal that was a
	// variable in the clause is called as call/1 would (ISO 7.6.2), and its cuts stay inside.
	const cell *raw = q->st.instr + 1;
	raw += raw->num_cells;
	const bool opaque = is_var(raw);

	if (is_control_pair(p2) && (opaque || control_has_var(p2)) && is_cyclic_goal(q, p2, p2_ctx))
		return throw_cyclic_goal(q, p2, p2_ctx);

	cell *tmp = prepare_call(q, CALL_NOSKIP, p2, p2_ctx, opaque ? 4 : 2);
	CHECKED(tmp);
	pl_idx num_cells = 0;

	// Resolve the goal in the module it was qualified with, not in the
	// caller. Looking it up in q->st.m pins the caller's predicate of
	// the same name/arity, and the engine prefers a set 'match' over
	// resolving the goal itself, so the qualification is lost whenever
	// the calling module happens to define that name.

	if (!get_arity(p2))
		bind_goal(q, m, tmp);
	else if (is_builtin(p2) && m->bif_overrides && is_bif_overridden(m, p2))
		tmp->flags &= ~FLAG_INTERNED_BUILTIN;		// that module's clauses, not the builtin bound in the caller

	if (get_arity(p2) && !is_builtin(tmp))
		tmp->match = search_predicate(m, p2);

	num_cells += p2->num_cells;
	make_instr(tmp+num_cells++, g_true_s, bif_iso_true_0, 0, 0); // see query fact matching

	if (opaque) {
		make_instr(tmp+num_cells++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
		make_uint(tmp+num_cells++, q->st.cp);
	}

	make_call(q, tmp+num_cells);

	if (opaque)
		CHECKED(push_fail_on_retry_with_barrier(q));

	q->st.instr = tmp;
	enter_module_by_id(q, mid);
	return true;
}

static bool bif_current_module_1(query *q)
{
	GET_FIRST_TEXT(p1,atom_or_var);

	if (!q->retry) {
		if (is_atom(p1)) {
			const char *name = C_STR(q, p1);
			return find_module(q->pl, name) ? true : false;
		}

		CHECKED(push_choice(q));
		module *m = q->current_m = list_front(&q->pl->modules);
		cell tmp;
		make_atom(&tmp, m->name_idx);
		return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}

	if (!q->current_m)
		return false;

	module *m = q->current_m = list_next(q->current_m);

	if (!m)
		return false;

	CHECKED(push_choice(q));
	cell tmp;
	make_atom(&tmp, m->name_idx);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

static bool bif_use_module_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	if (!is_atom(p1) && !is_compound(p1)) return false;
	CHECKED(init_tmp_heap(q));
	cell *tmp = clone_term_to_tmp(q, q->st.instr, q->st.cur_ctx);
	module *m = running_module(q);
	return loaded_into(q, m, q->st.mid, do_use_module_1(m, q->st.mid, tmp));
}

static bool bif_use_module_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	if (!is_atom(p1) && !is_compound(p1)) return false;		// as use_module/1: a number's text was read
	GET_NEXT_ARG(p2,list_or_nil);
	CHECKED(init_tmp_heap(q));
	cell *tmp = clone_term_to_tmp(q, q->st.instr, q->st.cur_ctx);
	module *m = running_module(q);
	return loaded_into(q, m, q->st.mid, do_use_module_2(m, q->st.mid, tmp));
}

// The test create_predicate() refuses by: an ISO builtin, which nothing may declare.

static bool iso_builtin_pi(query *q, module *m, cell *pn, unsigned arity)
{
	cell tmp = pi_key(q, pn, arity);
	bool found = false, evaluable = false;
	builtins *b = get_builtin_term(m, &tmp, &found, &evaluable);
	return found && !evaluable && b && b->iso;
}

// An option of dynamic(Spec as Opts), taken as the directive takes it: only whether the predicates are incremental.

static bool dynamic_option(query *q, cell *o, pl_ctx o_ctx, bool *incremental)
{
	if (is_var(o))
		return throw_error(q, o, o_ctx, "instantiation_error", "not_sufficiently_instantiated");

	if (is_atom(o) && (!CMP_STRING_TO_CSTR(q, o, "incremental") || !CMP_STRING_TO_CSTR(q, o, "opaque"))) {
		*incremental = !CMP_STRING_TO_CSTR(q, o, "incremental");
		return true;
	}

	if (is_compound(o) && (get_arity(o) == 1)) {
		cell *arg = deref(q, o + 1, o_ctx);

		if (!CMP_STRING_TO_CSTR(q, o, "incremental") && is_atom(arg)
			&& (!CMP_STRING_TO_CSTR(q, arg, "true") || !CMP_STRING_TO_CSTR(q, arg, "false"))) {
			*incremental = !CMP_STRING_TO_CSTR(q, arg, "true");
			return true;
		}

		if (!CMP_STRING_TO_CSTR(q, o, "abstract") && is_smallint(arg) && !get_smallint(arg))
			return true;
	}

	return throw_error(q, o, o_ctx, "domain_error", "predicate_option");
}

typedef enum { DECL_DYNAMIC, DECL_MULTIFILE, DECL_DISCONTIGUOUS } decl_kind;

typedef enum { DECL_OK, DECL_STATIC, DECL_NO_MEMORY } decl_result;

// Declares Name/Arity in m, whose lock the caller holds, so this doesn't throw

static decl_result decl_one(query *q, module *m, cell *pn, unsigned arity, decl_kind kind, bool incremental)
{
	if (!end_text(q, &pn))
		return DECL_NO_MEMORY;

	if (kind == DECL_MULTIFILE)
		return set_multifile_in_db(m, C_STR(q, pn), arity) ? DECL_OK : DECL_NO_MEMORY;

	if (kind == DECL_DISCONTIGUOUS)
		return set_discontiguous_in_db(m, C_STR(q, pn), arity) ? DECL_OK : DECL_NO_MEMORY;

	// A static predicate with clauses stays static, as in the directive; a tabled one's clauses are its worker's

	cell key = pi_key(q, pn, arity);
	predicate *pr = find_predicate(m, &key);

	if (pr && !pr->is_dynamic && pr->head && !pr->is_tabled)
		return DECL_STATIC;

	if (!(pr = set_dynamic_in_db(m, C_STR(q, pn), arity)))
		return DECL_NO_MEMORY;

	if (incremental)
		set_incremental_in_db(pr);

	return DECL_OK;
}

// One Spec of dynamic/1, multifile/1 or discontiguous/1 in module m, which pm named if given: N/A, N//A, M:Spec, a
// conjunction or list of them, and for dynamic Spec as Opts, walked in a loop. A caught throw returns true, so each
// part's result is passed on as soon as it fails or threw.

static bool decl_spec(query *q, module *m, const cell *pm, cell *p1, pl_ctx p1_ctx, decl_kind kind, bool incremental)
{
	for (;;) {
		p1 = deref(q, p1, p1_ctx);
		p1_ctx = q->latest_ctx;

		if (is_var(p1))
			return throw_error(q, p1, p1_ctx, "instantiation_error", "not_sufficiently_instantiated");

		if (is_nil(p1))
			return true;

		if (!is_compound(p1) || (get_arity(p1) != 2))
			return throw_error(q, p1, p1_ctx, "type_error", "predicate_indicator");

		cell *rhs = p1 + 1 + p1[1].num_cells;

		if (is_named(p1, g_conjunction_s) || is_named(p1, g_dot_s)) {
			bool ok = decl_spec(q, m, pm, p1 + 1, p1_ctx, kind, incremental);

			if (!ok || q->did_throw)
				return ok;

			p1 = rhs;
			continue;
		}

		if (is_named(p1, g_colon_s)) {
			cell *p = deref(q, p1 + 1, p1_ctx);
			pl_ctx p_ctx = q->latest_ctx;

			if (is_var(p))
				return throw_error(q, p, p_ctx, "instantiation_error", "not_sufficiently_instantiated");

			if (!is_atom(p))
				return throw_error(q, p, p_ctx, "type_error", "atom");

			if (!(m = module_need_of(q->pl, p)))
				return throw_error(q, p, p_ctx, "resource_error", "memory");

			pm = p;
			p1 = rhs;
			continue;
		}

		if ((kind == DECL_DYNAMIC) && !CMP_STRING_TO_CSTR(q, p1, "as")) {
			cell *o = deref(q, rhs, p1_ctx);
			pl_ctx o_ctx = q->latest_ctx;

			while (is_compound(o) && is_named(o, g_conjunction_s) && (get_arity(o) == 2)) {
				cell *opt = deref(q, o + 1, o_ctx);
				bool ok = dynamic_option(q, opt, q->latest_ctx, &incremental);

				if (!ok || q->did_throw)
					return ok;

				o = deref(q, o + 1 + o[1].num_cells, o_ctx);
				o_ctx = q->latest_ctx;
			}

			bool ok = dynamic_option(q, o, o_ctx, &incremental);

			if (!ok || q->did_throw)
				return ok;

			p1 = p1 + 1;
			continue;
		}

		cell *pn;
		unsigned arity;
		bool ok = pi_name_arity(q, p1, p1_ctx, &pn, &arity);

		if (!ok || q->did_throw)
			return ok;

		if (!pn)
			return throw_error(q, p1, p1_ctx, "representation_error", "max_procedure_arity");

		if (iso_builtin_pi(q, m, pn, arity))
			return throw_error(q, p1, p1_ctx, "permission_error", "modify,static_procedure");

		// Another thread can destroy the module that was named, so it is found again and locked

		if (!(m = pm ? lock_module(m, pm) : lock_running_module(q)))
			return throw_no_module(q);

		decl_result res = decl_one(q, m, pn, arity, kind, incremental);
		prolog_unlock_mod(q->pl, m);

		if (res == DECL_STATIC)
			return throw_error(q, p1, p1_ctx, "permission_error", "modify,static_procedure");

		return (res == DECL_OK) ? true : throw_error(q, p1, p1_ctx, "resource_error", "memory");
	}
}

static bool decl_specs(query *q, cell *p1, pl_ctx p1_ctx, decl_kind kind)
{
	if (is_cyclic_term(q, p1, p1_ctx))
		return throw_error(q, p1, p1_ctx, "type_error", "acyclic_term");

	return decl_spec(q, q->st.m, NULL, p1, p1_ctx, kind, false);
}

// multifile/1 as a goal takes what the directive takes, where conjunctions, lists and N//A failed, a negative or
// too large arity succeeded having made nothing, and every bad part was type_error(predicate_indicator, Spec).

static bool bif_multifile_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	return decl_specs(q, p1, p1_ctx, DECL_MULTIFILE);
}

// dynamic/1 as a goal, as in SWI and Ciao, where only the directive was known and a call raised existence_error.

static bool bif_dynamic_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	return decl_specs(q, p1, p1_ctx, DECL_DYNAMIC);
}

// discontiguous/1 as a goal, as in SWI, where only the directive was known and a call raised existence_error.

static bool bif_discontiguous_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	return decl_specs(q, p1, p1_ctx, DECL_DISCONTIGUOUS);
}

// Each specifier is checked, and a conjunction is its specs: meta_predicate(foo(x)) was taken, and
// meta_predicate((a(0), b(0))) declared (',')/2.

static bool bif_meta_predicate_1(query *q)
{
	GET_FIRST_ARG(p1,compound);

	while (is_named(p1, g_conjunction_s) && (get_arity(p1) == 2)) {
		cell *lhs = deref(q, p1 + 1, p1_ctx);
		pl_ctx lhs_ctx = q->latest_ctx;

		if (is_var(lhs))
			return throw_error(q, lhs, lhs_ctx, "instantiation_error", "args_not_sufficiently_instantiated");

		if (!is_compound(lhs))
			return throw_error(q, lhs, lhs_ctx, "type_error", "compound");

		for (cell *a = lhs + 1, *end = lhs + lhs->num_cells; a < end; a += a->num_cells) {
			cell *c = deref(q, a, lhs_ctx);
			const char *type, *expected = meta_spec_error(q->st.m, c, &type);

			if (expected)
				return throw_error(q, c, q->latest_ctx, type, expected);
		}

		module *m = lock_running_module(q);

		if (!m)
			return throw_no_module(q);

		set_meta_predicate_in_db(m, lhs);
		prolog_unlock_mod(q->pl, m);
		p1 = deref(q, p1 + 1 + p1[1].num_cells, p1_ctx);
		p1_ctx = q->latest_ctx;

		if (is_var(p1))
			return throw_error(q, p1, p1_ctx, "instantiation_error", "args_not_sufficiently_instantiated");

		if (!is_compound(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "compound");
	}

	for (cell *a = p1 + 1, *end = p1 + p1->num_cells; a < end; a += a->num_cells) {
		cell *c = deref(q, a, p1_ctx);
		const char *type, *expected = meta_spec_error(q->st.m, c, &type);

		if (expected)
			return throw_error(q, c, q->latest_ctx, type, expected);
	}

	module *m = lock_running_module(q);

	if (!m)
		return throw_no_module(q);

	set_meta_predicate_in_db(m, p1);
	prolog_unlock_mod(q->pl, m);
	return true;
}

static bool bif_prolog_load_context_2(query *q)
{
	GET_FIRST_TEXT(p1,atom);
	GET_NEXT_ARG(p2,atom_or_var);
	const char *key = C_STR(q, p1), *val = NULL;
	pl_idx off;

	// As in SWI, module and dialect hold at any time; the others only while a file loads

	if (!strcmp(key, "module"))
		val = g_load_module ? g_load_module->name : q->st.m->name;
	else if (!strcmp(key, "dialect"))
		val = "trealla";
	else if (!strcmp(key, "source"))
		val = g_load_source;
	else if (!strcmp(key, "file"))
		val = g_load_file;

	if (val) {
		off = new_atom(q->pl, val);
	} else if (!strcmp(key, "directory") && g_load_file) {
		const char *sep = last_dir_sep(g_load_file);
		size_t len = !sep ? 1 : (sep == g_load_file) ? 1 : (size_t)(sep - g_load_file);
		char *dir = TPL_malloc(len + 1);
		CHECKED(dir);
		memcpy(dir, sep ? g_load_file : ".", len);
		dir[len] = '\0';
		off = new_atom(q->pl, dir);
		TPL_free(dir);
	} else
		return false;

	cell tmp;
	make_atom(&tmp, off);
	return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
}

static bool bif_strip_module_3(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,atom_or_var);
	GET_NEXT_ARG(p3,any);

	if (is_cyclic_qualified(q, p1, p1_ctx))
		return throw_error(q, p1, p1_ctx, "type_error", "acyclic_term");

	if (is_named(p1, g_colon_s) && (get_arity(p1) == 2)) {
		cell *cm = deref(q, p1+1, p1_ctx);
		pl_ctx cm_ctx = q->latest_ctx;
		cell *ct = deref(q, p1+1+p1[1].num_cells, p1_ctx);		// past a compound module, as in f(x):g
		pl_ctx ct_ctx = q->latest_ctx;

		// As in SWI, the innermost of nested qualifications: a:b:c is b and c.

		while (is_atom(cm) && is_named(ct, g_colon_s) && (get_arity(ct) == 2)) {
			cell *ct2 = ct;
			pl_ctx ct2_ctx = ct_ctx;
			cell *cm2 = deref(q, ct2+1, ct2_ctx);

			if (!is_atom(cm2))
				break;

			cm = cm2;
			cm_ctx = q->latest_ctx;
			ct = deref(q, ct2+2, ct2_ctx);
			ct_ctx = q->latest_ctx;
		}

		if (!unify(q, p2, p2_ctx, cm, cm_ctx))
			return false;

		return unify(q, p3, p3_ctx, ct, ct_ctx);
	}

#if 0
	cell tmp;
	make_atom(&tmp, q->st.m->name_idx);

	if (!unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx))
		return false;
#endif

	return unify(q, p3, p3_ctx, p1, p1_ctx);
}

bool bif_sys_module_1(query *q)
{
	GET_FIRST_TEXT(p1,atom_or_var);

	if (is_var(p1)) {
		cell tmp;
		make_atom(&tmp, q->st.m->name_idx);
		return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}

	const char *name = C_STR(q, p1);
	module *m = find_module(q->pl, name);

	if (!strcmp(name, "loader"))
		return true;

	if (!m) {
		if (q->top && q->top->is_command && !q->run_init)
			fprintf(stdout, "Info: created module '%s'\n", name);

		m = module_need(q->pl, name);
		CHECKED(m);
	}

	enter_named_module(q, m, p1);
	return true;
}

static bool bif_sys_modules_1(query *q)
{
	GET_FIRST_ARG(p1,var);
	CHECKED(init_tmp_heap(q));

	for (module *m = list_front(&q->pl->modules);
		m; m = list_next(m)) {
		cell tmp;
		make_atom(&tmp, m->name_idx);
		append_list(q, &tmp);
	}

	cell *l = end_list(q);
	CHECKED(l);
	return unify(q, p1, p1_ctx, l, q->st.cur_ctx);
}

static bool bif_using_0(query *q)
{
	module *m = running_module(q);
	out_printf(q, "%% %s --> [", m->name);

	for (unsigned i = 0; i < m->idx_used; i++) {
		if (i) out_printf(q, "%s", ",");
		out_printf(q, "%s", m->used[i]->name);
	}

	out_printf(q, "].\n");
	return true;
}

static bool bif_sys_det_length_rundown_2(query *q)
{
	GET_FIRST_ARG(p1,list_or_var);
	GET_NEXT_ARG(p2,integer);

	GET_INT(len, p2, 0, INT32_MAX, "domain_error", "not_less_than_zero", "resource_error", "memory");
	unsigned n = (unsigned)len;
	int var_num = create_vars(q, n);
	CHECKED(var_num != -1);
	cell *l = alloc_heap(q, n*2+1);
	CHECKED(l);
	cell *save_l = l;

	while (n) {
		l->tag = TAG_INTERNED;
		l->val_off = g_dot_s;
		l->num_cells = n-- * 2 + 1;
		l->flags = 0;
		set_arity(l, 2);
		l++;
		make_ref(l, var_num++, q->st.cur_ctx);
		l->flags |= FLAG_VAR_ANON | FLAG_VAR_VOID;
		l++;
	}

	make_atom(l, g_nil_s);
	GET_FIRST_ARG(xp1,list_or_var);
	return unify(q, xp1, xp1_ctx, save_l, q->st.cur_ctx);
}

// '$memberchk'(E, List, Tail): Tail is [] when found, or List's open tail. A hook that an element's unification wakes
// may refuse it, so Tail is then the list from that element and '$memberchk_hooked'(E, Tail) runs next, to try it and
// the rest as once(member/2) would.

static bool memberchk_hooked(query *q, cell *l, pl_ctx l_ctx, cell *p3, pl_ctx p3_ctx)
{
	undo_me(q);
	drop_choice(q);
	CHECKED(unify(q, p3, p3_ctx, l, l_ctx));
	GET_RAW_ARG(1,e);
	GET_RAW_ARG(3,t);
	cell *tmp = alloc_heap(q, 2+e->num_cells+t->num_cells);
	CHECKED(tmp);
	make_instr(tmp, new_atom(q->pl, "$memberchk_hooked"), NULL, 2, e->num_cells+t->num_cells);
	pl_idx n = 1;
	n += dup_cells_by_ref(tmp+n, e, e_ctx, e->num_cells);
	n += dup_cells_by_ref(tmp+n, t, t_ctx, t->num_cells);
	make_call(q, tmp+n);
	q->noskip = true;
	q->st.instr = tmp;
	return true;
}

static bool bif_sys_memberchk_3(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,list_or_nil_or_var);
	GET_NEXT_ARG(p3,var);
	PROLOG_LIST_HANDLER(p2);

	while (is_list(p2)) {
		CHECKED(push_choice(q));
		cell *h = PROLOG_LIST_HEAD(p2);
		h = deref(q, h, p2_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		if (unify(q, p1, p1_ctx, h, h_ctx)) {
			if (q->run_hook)
				return memberchk_hooked(q, p2, p2_ctx, p3, p3_ctx);

			drop_choice(q);
			unify(q, p3, p3_ctx, make_nil(), q->st.cur_ctx);
			return true;
		}

		retry_choice(q);
		p2 = PROLOG_LIST_TAIL(p2);
		p2 = deref(q, p2, p2_ctx);
		p2_ctx = q->latest_ctx;
	}

	if (is_nil(p2))
		return false;

	if (!is_var(p2))
		return throw_error(q, p2, p2_ctx, "type_error", "list");

	return unify(q, p3, p3_ctx, p2, p2_ctx);
}

bool bif_sys_make_string_2(query *q)
{
	GET_FIRST_ARG(p1,iso_list);
	GET_NEXT_ARG(p2,var);
	bool has_vars, is_partial;
	size_t len = scan_is_chars_list2(q, p1, p1_ctx, true, &has_vars, &is_partial);

	if (has_vars || !len)
		return false;

	char *src = chars_list_to_string(q, p1, p1_ctx);
	CHECKED(src);
	cell tmp;
	make_stringn(&tmp, src, len);
	bool ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	TPL_free(src);
	return ok;
}

bool bif_sys_reset_handler_1(query *q)
{
	GET_FIRST_ARG(p1,var);
	cell tmp;
	make_uint(&tmp, (pl_uint)q->st.cp);
	CHECKED(push_reset_handler(q));
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

static bool bif_iso_compare_3(query *q)
{
	GET_FIRST_ARG(p1,atom_or_var);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,any);

	if (is_atom(p1)) {
		if (CMP_STRING_TO_CSTR(q, p1, "<")
			&& CMP_STRING_TO_CSTR(q, p1, ">")
			&& CMP_STRING_TO_CSTR(q, p1, "="))
			return throw_error(q, p1, p1_ctx, "domain_error", "order");
	}

	int status = compare(q, p2, p2_ctx, p3, p3_ctx);
	cell tmp;
	make_atom(&tmp, (status == 0)?g_eq_s:status<0?g_lt_s:g_gt_s);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

static bool bif_sys_counter_1(query *q)
{
	GET_FIRST_ARG(p1,integer_or_var);
	pl_uint n = 0;

	if (is_smallint(p1))
		n = get_smalluint(p1);

	cell tmp;
	make_uint(&tmp, n+1);
	GET_FIRST_RAW_ARG(p1_raw,var);
	reset_var(q, p1_raw, p1_raw_ctx, &tmp, q->st.cur_ctx);
	return true;
}

static bool bif_sys_countall_2(query *q)
{
	GET_FIRST_ARG(p1,callable);
	GET_NEXT_ARG(p2,var);

	CHECKED(init_tmp_heap(q));
	cell *tmp2 = clone_term_to_tmp(q, p1, p1_ctx);
	CHECKED(tmp2);
	bool status;

	if (!call_check(q, tmp2, &status, false))
		return status;

	cell n;
	make_uint(&n, 0);
	reset_var(q, p2, p2_ctx, &n, q->st.cur_ctx);
	cell *tmp = prepare_call(q, CALL_NOSKIP, tmp2, q->st.cur_ctx, 4);
	CHECKED(tmp);
	pl_idx num_cells = tmp2->num_cells;
	make_instr(tmp+num_cells++, g_sys_counter_s, bif_sys_counter_1, 1, 1);
	make_ref(tmp+num_cells++, p2->var_num, p2_ctx);
	make_instr(tmp+num_cells++, g_fail_s, bif_iso_fail_0, 0, 0);
	make_call(q, tmp+num_cells);
	CHECKED(push_succeed_on_retry_with_barrier(q, 0));
	q->st.instr = tmp;
	return true;
}

// Compare two integer cells by value, across the small/big divide.

static int cmp_int_cells(const cell *c1, const cell *c2)
{
	if (is_bigint(c1) && is_bigint(c2))
		return mp_int_compare(&c1->val_bigint->ival, &c2->val_bigint->ival);

	if (is_bigint(c1))
		return mp_int_compare_value(&c1->val_bigint->ival, get_smallint(c2));

	if (is_bigint(c2))
		return -mp_int_compare_value(&c2->val_bigint->ival, get_smallint(c1));

	pl_int v1 = get_smallint(c1), v2 = get_smallint(c2);
	return v1 < v2 ? -1 : v1 > v2 ? 1 : 0;
}

// Make an integer cell from an mpz, demoting to a smallint when it fits.
// On success the caller owns the cell and must unshare_cell() it.

static bool make_int_from_mpz(cell *tmp, mpz_t *v)
{
	*tmp = (cell){0};
	mp_small val;

	if (mp_int_to_int(v, &val) == MP_RANGE) {
		tmp->tag = TAG_INT;
		tmp->num_cells = 1;
		tmp->val_bigint = TPL_malloc(sizeof(bigint));

		if (!tmp->val_bigint)
			return false;

		tmp->val_bigint->refcnt = 1;

		if (mp_int_init_copy(&tmp->val_bigint->ival, v) == MP_MEMORY) {
			TPL_free(tmp->val_bigint);
			return false;
		}

		tmp->flags |= FLAG_INT_BIG | FLAG_MANAGED;
	} else
		make_int(tmp, (pl_int)val);

	return true;
}

static bool bif_between_3(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_ARG(p2,integer);
	GET_NEXT_ARG(p3,integer_or_var);

	// Fast path: all bounds are smallints, so the counter can hold the
	// value itself. This is the hot path (loops over small ranges).

	if (!is_bigint(p1) && !is_bigint(p2) && !is_bigint(p3)) {
		if (!q->retry) {
			if (get_smallint(p1) > get_smallint(p2))
				return false;

			if (!is_var(p3)) {
				if (get_smallint(p3) > get_smallint(p2))
					return false;

				if (get_smallint(p3) < get_smallint(p1))
					return false;

				return true;
			}

			if (get_smallint(p1) != get_smallint(p2)) {
				q->st.cnt = get_smallint(p1);
				CHECKED(push_choice(q));
			}

			return unify(q, p3, p3_ctx, p1, p1_ctx);
		}

		cell tmp;
		make_int(&tmp, ++q->st.cnt);

		if (q->st.cnt != get_smallint(p2))
			CHECKED(push_choice(q));

		return unify(q, p3, p3_ctx, &tmp, q->st.cur_ctx);
	}

	// General path: a bound (or the value) is a bigint. Rather than keep a
	// bigint counter in the query state, q->st.cnt holds the *offset* from
	// Low and each value is recomputed as Low+offset. An int64 offset is
	// ample: no enumeration will ever reach 2^63 steps. (#1105)

	if (!q->retry) {
		if (cmp_int_cells(p1, p2) > 0)
			return false;

		if (!is_var(p3)) {
			if (cmp_int_cells(p3, p2) > 0)
				return false;

			if (cmp_int_cells(p3, p1) < 0)
				return false;

			return true;
		}

		if (cmp_int_cells(p1, p2) != 0) {
			q->st.cnt = 0;
			CHECKED(push_choice(q));
		}

		return unify(q, p3, p3_ctx, p1, p1_ctx);
	}

	q->st.cnt++;

	mpz_t v;

	if (is_bigint(p1))
		mp_int_init_copy(&v, &p1->val_bigint->ival);
	else
		mp_int_init_value(&v, get_smallint(p1));

	mp_int_add_value(&v, q->st.cnt, &v);

	cell tmp;

	if (!make_int_from_mpz(&tmp, &v)) {
		mp_int_clear(&v);
		return throw_error(q, p1, p1_ctx, "resource_error", "memory");
	}

	mp_int_clear(&v);

	if (cmp_int_cells(&tmp, p2) != 0) {
		if (!push_choice(q)) {
			unshare_cell(&tmp);
			return false;
		}
	}

	bool ok = unify(q, p3, p3_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

void format_property(module *m, char *tmpbuf, size_t buflen, const char *name, unsigned arity, const char *type, bool function)
{
	// The key is Name/Arity in the first argument, and being ground the ordinary index
	// discriminates on it. It used to be a template, Name(_,_), in the second, which only
	// find_key() could reach, and only by matching this predicate's name.

	// Canonical '/'(Name,Arity), because the first properties are pushed before the module
	// has an op table, and an operator may not be an operand anyway, as in (\)/1.

	char *dst2 = formatted(name, strlen(name));
	snprintf(tmpbuf, buflen, "'$predicate_property'('/'('%s',%u), %s, (%s)).\n", dst2, arity, function?"function":"predicate", type);
	TPL_free(dst2);
}

void format_template(module *m, char *tmpbuf, size_t buflen, const char *name, unsigned arity, const builtins *ptr, bool function, bool alt)
{
	tmpbuf[0] = '\0';

	if (!ptr->help || !*ptr->help)
		return;

	if (alt && (!ptr->help_alt || !*ptr->help_alt))
		return;

	char *dst = tmpbuf;
	bool quote = needs_quoting(name, strlen(name));

	{
		char *dst2 = formatted(name, strlen(name));
		dst += snprintf(dst, buflen-(dst-tmpbuf), "'$predicate_property'('/'('%s',%u)", dst2, arity);
		TPL_free(dst2);
	}

	char tmpbuf2[256];
	do_template(tmpbuf2, sizeof(tmpbuf2), name, ptr->arity, alt?ptr->help_alt:ptr->help, function, quote);
	dst += snprintf(dst, buflen-(dst-tmpbuf), ", %s, (%s))).\n", function?"function":"predicate", tmpbuf2);
}

static void load_properties(module *m)
{
	if (m->loaded_properties)
		return;

	m->loaded_properties = true;
	SB_alloc(pr, 1024*64);
	char tmpbuf[1024];

	format_property(m, tmpbuf, sizeof(tmpbuf), "!", 0, "choice_construct", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "true", 0, "choice_construct", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "fail", 0, "choice_construct", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), ",", 2, "choice_construct", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), ";", 2, "choice_construct", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "->", 2, "choice_construct", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "*->", 2, "choice_construct", false); SB_strcat(pr, tmpbuf);

	format_property(m, tmpbuf, sizeof(tmpbuf), "\\+", 1, "meta_predicate((\\+0))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "catch", 3, "meta_predicate(catch(0,?,0))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "reset", 3, "meta_predicate(parser_reset(0,?,?))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), ",", 2, "meta_predicate((0,0))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), ";", 2, "meta_predicate((0;0))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "->", 2, "meta_predicate((0->0))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "*->", 2, "meta_predicate((0*->0))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "if", 3, "meta_predicate(if(0,0,0))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "once", 1, "meta_predicate(once(0))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "ignore", 1, "meta_predicate(ignore(0))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "call", 1, "meta_predicate(call(0))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "task_call", 1, "meta_predicate(task_call(0))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "findall", 3, "meta_predicate(findall(?,0,-))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "findnsols", 4, "meta_predicate(findnsols(?,?,0,-))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "forall", 2, "meta_predicate(forall(0,0))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "limit", 2, "meta_predicate(limit(+,0))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "offset", 2, "meta_predicate(offset(+,0))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "with_output_to", 2, "meta_predicate(with_output_to(?,0))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "format", 2, "meta_predicate(format(+,:))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "format", 3, "meta_predicate(format(+,+,:))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "task_create", 2, "meta_predicate(task_create(0,-))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "in_temporary_module", 3, "meta_predicate(in_temporary_module(?,0,0))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "|", 2, "meta_predicate(((:)|(+)))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "time", 1, "meta_predicate(time(0))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "call_nth", 2, "meta_predicate(call_nth(0,?))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "asserta", 1, "meta_predicate(asserta(:))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "asserta", 2, "meta_predicate(asserta(:,-))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "assertz", 1, "meta_predicate(assertz(:))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "assertz", 2, "meta_predicate(assertz(:,-))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "retract", 1, "meta_predicate(retract(:))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "retract", 2, "meta_predicate(retract(:,?))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "retractall", 1, "meta_predicate(retractall(:))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "current_predicate", 1, "meta_predicate(current_predicate(:))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "predicate_property", 2, "meta_predicate(predicate_property(:,?))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "abolish", 1, "meta_predicate(abolish(:))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "clause", 2, "meta_predicate(clause(:,?))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "clause", 3, "meta_predicate(clause(:,?,?))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "bb_b_put", 2, "meta_predicate(bb_b_put(:,?))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "bb_put", 2, "meta_predicate(bb_put(:,?))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "bb_get", 2, "meta_predicate(bb_get(:,?))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "bb_update", 3, "meta_predicate(bb_update(:,?,?))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "bb_delete", 2, "meta_predicate(bb_delete(:,?))", false); SB_strcat(pr, tmpbuf);

#if USE_THREADS
	format_property(m, tmpbuf, sizeof(tmpbuf), "thread_create", 3, "meta_predicate(thread_create(0,-,?))", false); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "thread_signal", 2, "meta_predicate(thread_signal(+,0))", false); SB_strcat(pr, tmpbuf);
#endif

	for (int i = 2; i <= 7; i++) {
		char metabuf[256];
		char *dst2 = metabuf;
		dst2 += snprintf(dst2, sizeof(metabuf), "meta_predicate(call(%d", i-1);

		for (int j = 1; j < i; j++)
			dst2 += snprintf(dst2, sizeof(metabuf)-(dst2-metabuf), ",?");


		snprintf(dst2, sizeof(metabuf)-(dst2-metabuf), "))");
		format_property(m, tmpbuf, sizeof(tmpbuf), "call", i, metabuf, false); SB_strcat(pr, tmpbuf);
	}

	for (int i = 2; i <= 8; i++) {
		char metabuf[256];
		char *dst2 = metabuf;
		dst2 += snprintf(dst2, sizeof(metabuf), "meta_predicate(task_call(%d", i-1);

		for (int j = 1; j < i; j++)
			dst2 += snprintf(dst2, sizeof(metabuf)-(dst2-metabuf), ",?");


		snprintf(dst2, sizeof(metabuf)-(dst2-metabuf), "))");
		format_property(m, tmpbuf, sizeof(tmpbuf), "task_call", i, metabuf, false); SB_strcat(pr, tmpbuf);
	}

	for (const builtins *ptr = g_atts_bifs; ptr->name; ptr++) {
		sl_app(m->pl->biftab, (void*)(size_t)new_atom(m->pl, ptr->name), ptr);
		if (ptr->name[0] == '$') continue;
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "built_in", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "static", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		if (ptr->iso) { format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "iso", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf); }
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, false); SB_strcat(pr, tmpbuf);
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, true); SB_strcat(pr, tmpbuf);
	}

	for (const builtins *ptr = g_bboard_bifs; ptr->name; ptr++) {
		sl_app(m->pl->biftab, (void*)(size_t)new_atom(m->pl, ptr->name), ptr);
		if (ptr->name[0] == '$') continue;
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "built_in", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "static", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		if (ptr->iso) { format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "iso", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf); }
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, false); SB_strcat(pr, tmpbuf);
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, true); SB_strcat(pr, tmpbuf);
	}

	for (const builtins *ptr = g_csv_bifs; ptr->name; ptr++) {
		sl_app(m->pl->biftab, (void*)(size_t)new_atom(m->pl, ptr->name), ptr);
		if (ptr->name[0] == '$') continue;
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "built_in", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "static", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		if (ptr->iso) { format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "iso", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf); }
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, false); SB_strcat(pr, tmpbuf);
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, true); SB_strcat(pr, tmpbuf);
	}

	for (const builtins *ptr = g_database_bifs; ptr->name; ptr++) {
		sl_app(m->pl->biftab, (void*)(size_t)new_atom(m->pl, ptr->name), ptr);
		if (ptr->name[0] == '$') continue;
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "built_in", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "static", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		if (ptr->iso) { format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "iso", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf); }
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, false); SB_strcat(pr, tmpbuf);
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, true); SB_strcat(pr, tmpbuf);
	}

	for (const builtins *ptr = g_evaluable_bifs; ptr->name; ptr++) {
		sl_app(m->pl->biftab, (void*)(size_t)new_atom(m->pl, ptr->name), ptr);
		if (ptr->name[0] == '$') continue;
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "built_in", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "static", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		if (ptr->iso) { format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "iso", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf); }
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, false); SB_strcat(pr, tmpbuf);
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, true); SB_strcat(pr, tmpbuf);
	}

	format_property(m, tmpbuf, sizeof(tmpbuf), "float", 1, "built_in", true); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "float", 1, "static", true); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "integer", 1, "built_in", true); SB_strcat(pr, tmpbuf);
	format_property(m, tmpbuf, sizeof(tmpbuf), "integer", 1, "static", true); SB_strcat(pr, tmpbuf);

	for (const builtins *ptr = g_ffi_bifs; ptr->name; ptr++) {
		sl_app(m->pl->biftab, (void*)(size_t)new_atom(m->pl, ptr->name), ptr);
		if (ptr->name[0] == '$') continue;
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "foreign", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "built_in", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "static", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		if (ptr->iso) { format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "iso", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf); }
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, false); SB_strcat(pr, tmpbuf);
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, true); SB_strcat(pr, tmpbuf);
	}

	for (const builtins *ptr = g_iso_bifs; ptr->name; ptr++) {
		sl_app(m->pl->biftab, (void*)(size_t)new_atom(m->pl, ptr->name), ptr);
		if (ptr->name[0] == '$') continue;
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "built_in", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "static", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		if (ptr->iso) { format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "iso", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf); }
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, false); SB_strcat(pr, tmpbuf);
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, true); SB_strcat(pr, tmpbuf);
 	}

	for (const builtins *ptr = g_misc_bifs; ptr->name; ptr++) {
		sl_app(m->pl->biftab, (void*)(size_t)new_atom(m->pl, ptr->name), ptr);
		if (ptr->name[0] == '$') continue;
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "built_in", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "static", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		if (ptr->iso) { format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "iso", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf); }
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, false); SB_strcat(pr, tmpbuf);
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, true); SB_strcat(pr, tmpbuf);
 	}

	for (const builtins *ptr = g_net_bifs; ptr->name; ptr++) {
		sl_app(m->pl->biftab, (void*)(size_t)new_atom(m->pl, ptr->name), ptr);
		if (ptr->name[0] == '$') continue;
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "built_in", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "static", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		if (ptr->iso) { format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "iso", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf); }
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, false); SB_strcat(pr, tmpbuf);
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, true); SB_strcat(pr, tmpbuf);
 	}

	for (const builtins *ptr = g_uri_bifs; ptr->name; ptr++) {
		sl_app(m->pl->biftab, (void*)(size_t)new_atom(m->pl, ptr->name), ptr);
		if (ptr->name[0] == '$') continue;
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "built_in", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "static", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		if (ptr->iso) { format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "iso", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf); }
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, false); SB_strcat(pr, tmpbuf);
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, true); SB_strcat(pr, tmpbuf);
 	}

	for (const builtins *ptr = g_websocket_bifs; ptr->name; ptr++) {
		sl_app(m->pl->biftab, (void*)(size_t)new_atom(m->pl, ptr->name), ptr);
		if (ptr->name[0] == '$') continue;
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "built_in", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "static", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		if (ptr->iso) { format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "iso", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf); }
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, false); SB_strcat(pr, tmpbuf);
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, true); SB_strcat(pr, tmpbuf);
 	}

	for (const builtins *ptr = g_os_bifs; ptr->name; ptr++) {
		sl_app(m->pl->biftab, (void*)(size_t)new_atom(m->pl, ptr->name), ptr);
		if (ptr->name[0] == '$') continue;
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "built_in", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "static", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		if (ptr->iso) { format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "iso", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf); }
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, false); SB_strcat(pr, tmpbuf);
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, true); SB_strcat(pr, tmpbuf);
	}

	for (const builtins *ptr = g_other_bifs; ptr->name; ptr++) {
		sl_app(m->pl->biftab, (void*)(size_t)new_atom(m->pl, ptr->name), ptr);
		if (ptr->name[0] == '$') continue;
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "built_in", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "static", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		if (ptr->iso) { format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "iso", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf); }
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, false); SB_strcat(pr, tmpbuf);
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, true); SB_strcat(pr, tmpbuf);
	}

	for (const builtins *ptr = g_control_bifs; ptr->name; ptr++) {
		sl_app(m->pl->biftab, (void*)(size_t)new_atom(m->pl, ptr->name), ptr);
		if (ptr->name[0] == '$') continue;
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "built_in", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "static", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		if (ptr->iso) { format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "iso", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf); }
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, false); SB_strcat(pr, tmpbuf);
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, true); SB_strcat(pr, tmpbuf);
	}

	for (const builtins *ptr = g_posix_bifs; ptr->name; ptr++) {
		sl_app(m->pl->biftab, (void*)(size_t)new_atom(m->pl, ptr->name), ptr);
		if (ptr->name[0] == '$') continue;
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "built_in", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "static", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		if (ptr->iso) { format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "iso", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf); }
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, false); SB_strcat(pr, tmpbuf);
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, true); SB_strcat(pr, tmpbuf);
	}

	for (const builtins *ptr = g_sort_bifs; ptr->name; ptr++) {
		sl_app(m->pl->biftab, (void*)(size_t)new_atom(m->pl, ptr->name), ptr);
		if (ptr->name[0] == '$') continue;
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "built_in", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "static", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		if (ptr->iso) { format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "iso", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf); }
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, false); SB_strcat(pr, tmpbuf);
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, true); SB_strcat(pr, tmpbuf);
	}

	// Tables that register their builtins elsewhere: their properties only.

	const builtins *more[] = { g_format_bifs, g_dcgs_bifs, g_tabling_bifs };

	for (unsigned i = 0; i < sizeof(more)/sizeof(more[0]); i++) {
		for (const builtins *ptr = more[i]; ptr->name; ptr++) {
			if (ptr->name[0] == '$') continue;
			format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "built_in", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
			format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "static", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
			if (ptr->iso) { format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "iso", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf); }
			format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, false); SB_strcat(pr, tmpbuf);
			format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, true); SB_strcat(pr, tmpbuf);
		}
	}

	for (const builtins *ptr = g_sregex_bifs; ptr->name; ptr++) {
		sl_app(m->pl->biftab, (void*)(size_t)new_atom(m->pl, ptr->name), ptr);
		if (ptr->name[0] == '$') continue;
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "built_in", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "static", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		if (ptr->iso) { format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "iso", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf); }
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, false); SB_strcat(pr, tmpbuf);
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, true); SB_strcat(pr, tmpbuf);
	}

	for (const builtins *ptr = g_streams_bifs; ptr->name; ptr++) {
		sl_app(m->pl->biftab, (void*)(size_t)new_atom(m->pl, ptr->name), ptr);
		if (ptr->name[0] == '$') continue;
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "built_in", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "static", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		if (ptr->iso) { format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "iso", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf); }
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, false); SB_strcat(pr, tmpbuf);
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, true); SB_strcat(pr, tmpbuf);
 	}

	for (const builtins *ptr = g_tasks_bifs; ptr->name; ptr++) {
		sl_app(m->pl->biftab, (void*)(size_t)new_atom(m->pl, ptr->name), ptr);
		if (ptr->name[0] == '$') continue;
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "built_in", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "static", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		if (ptr->iso) { format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "iso", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf); }
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, false); SB_strcat(pr, tmpbuf);
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, true); SB_strcat(pr, tmpbuf);
	}

	for (const builtins *ptr = g_threads_bifs; ptr->name; ptr++) {
		sl_app(m->pl->biftab, (void*)(size_t)new_atom(m->pl, ptr->name), ptr);
		if (ptr->name[0] == '$') continue;
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "built_in", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "static", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf);
		if (ptr->iso) { format_property(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, "iso", ptr->evaluable?true:false); SB_strcat(pr, tmpbuf); }
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, false); SB_strcat(pr, tmpbuf);
		format_template(m, tmpbuf, sizeof(tmpbuf), ptr->name, ptr->arity, ptr, ptr->evaluable?true:false, true); SB_strcat(pr, tmpbuf);
 	}

	parser *p = parser_create(m);

	if (!p) {
		SB_free(pr);
		return;
	}

	p->srcptr = SB_cstr(pr);
	p->is_consulting = true;
	tokenize(p, false, false);
	parser_destroy(p);
	SB_free(pr);
}

static void load_flags(query *q)
{
	cell tmp;
	make_atom(&tmp, new_atom(q->pl, "$current_prolog_flag"));
	set_arity(&tmp, 2);

	if (do_abolish(q, &tmp, &tmp, false) != true)
		return;

	module *m = running_module(q);
	SB_alloc(pr, 1024*8);

	SB_sprintf(pr, "'$current_prolog_flag'(%s, %s).\n", "double_quotes", m->flags.double_quote_atom?"atom":m->flags.double_quote_chars?"chars":m->flags.double_quote_codes?"codes":"???");
	SB_sprintf(pr, "'$current_prolog_flag'(%s, %s).\n", "char_conversion", m->flags.char_conversion?"on":"off");
	SB_sprintf(pr, "'$current_prolog_flag'(%s, %s).\n", "occurs_check", m->flags.occurs_check==OCCURS_CHECK_TRUE?"true":m->flags.occurs_check==OCCURS_CHECK_FALSE?"false":"error");
	SB_sprintf(pr, "'$current_prolog_flag'(%s, %s).\n", "character_escapes", m->flags.character_escapes?"true":"false");
	SB_sprintf(pr, "'$current_prolog_flag'(%s, %s).\n", "strict_iso", m->flags.strict_iso?"on":"off");
	SB_sprintf(pr, "'$current_prolog_flag'(%s, %s).\n", "debug", m->flags.debug?"on":"off");
	SB_sprintf(pr, "'$current_prolog_flag'(%s, %s).\n", "unknown", m->flags.unknown == UNK_ERROR?"error":m->flags.unknown == UNK_WARNING?"warning":m->flags.unknown == UNK_CHANGEABLE?"changeable":"fail");
	SB_sprintf(pr, "'$current_prolog_flag'(%s, %s).\n", "encoding", "'UTF-8'");
	SB_sprintf(pr, "'$current_prolog_flag'(%s, %s).\n", "unix", host_is_unix()?"true":"false");
	SB_sprintf(pr, "'$current_prolog_flag'(%s, %s).\n", "os", host_os());
	SB_sprintf(pr, "'$current_prolog_flag'(%s, %s).\n", "rationals", HAS_RATIONALS?"true":"false");
	SB_sprintf(pr, "'$current_prolog_flag'(%s, %u).\n", "cpu_count_performance", g_cpu_count_performance);
#if USE_THREADS
	SB_sprintf(pr, "'$current_prolog_flag'(%s, %s).\n", "threads", "true");
	SB_sprintf(pr, "'$current_prolog_flag'(%s, %u).\n", "os_threads", g_max_os_threads ? g_max_os_threads : MAX_ACTUAL_THREADS);
#else
	SB_sprintf(pr, "'$current_prolog_flag'(%s, %s).\n", "threads", "false");
#endif
	SB_sprintf(pr, "'$current_prolog_flag'(%s, %s).\n", "global_bb", q->pl->global_bb?"true":"false");
	SB_sprintf(pr, "'$current_prolog_flag'(%s, %s).\n", "gc", __atomic_load_n(&q->pl->gc, __ATOMIC_RELAXED)?"true":"false");
	SB_sprintf(pr, "'$current_prolog_flag'(%s, %s).\n", "tabling", q->pl->tabling?"true":"false");
	SB_sprintf(pr, "'$current_prolog_flag'(%s, %s).\n", "toplevel_list_wfs_residual_program", q->pl->tbl_list_residual?"true":"false");
	SB_sprintf(pr, "'$current_prolog_flag'(%s, %s).\n", "float_representation_concise", q->pl->float_concise?"true":"false");
	SB_sprintf(pr, "'$current_prolog_flag'(%s, %s).\n", "generate_debug_info", q->pl->debug_info?"true":"false");

	SB_sprintf(pr, "'$current_prolog_flag'(%s, %u).\n", "task_time_slice", __atomic_load_n(&q->pl->task_time_slice, __ATOMIC_RELAXED));
	SB_sprintf(pr, "'$current_prolog_flag'(%s, %"PRIu64").\n", "stack_limit", stack_limit(q) < NO_STACK_LIMIT ? stack_limit(q) : 0);

	if (q->pl->tbl_max_answer_size) {
		SB_sprintf(pr, "'$current_prolog_flag'(%s, %u).\n", "max_table_answer_size", q->pl->tbl_max_answer_size);
	} else {
		SB_sprintf(pr, "'$current_prolog_flag'(%s, %s).\n", "max_table_answer_size", "infinite");
	}

	if (q->pl->tbl_max_subgoal_size) {
		SB_sprintf(pr, "'$current_prolog_flag'(%s, %u).\n", "max_table_subgoal_size", q->pl->tbl_max_subgoal_size);
	} else {
		SB_sprintf(pr, "'$current_prolog_flag'(%s, %s).\n", "max_table_subgoal_size", "infinite");
	}

	if (q->pl->tbl_max_answers_for_subgoal) {
		SB_sprintf(pr, "'$current_prolog_flag'(%s, %u).\n", "max_answers_for_subgoal", q->pl->tbl_max_answers_for_subgoal);
	} else {
		SB_sprintf(pr, "'$current_prolog_flag'(%s, %s).\n", "max_answers_for_subgoal", "infinite");
	}

	SB_sprintf(pr, "'$current_prolog_flag'(%s, %s).\n", "verbose", q->pl->quiet?"false":"true");
	SB_sprintf(pr, "'$current_prolog_flag'(%s, %s).\n", "dialect", "trealla");
	SB_sprintf(pr, "'$current_prolog_flag'(%s, '%s').\n", "compiled_at", g_compiled_at);
	SB_sprintf(pr, "'$current_prolog_flag'(%s, %s).\n", "bounded", "false");
	SB_sprintf(pr, "'$current_prolog_flag'(%s, %d).\n", "max_procedure_arity", MAX_PROCEDURE_ARITY);
	SB_sprintf(pr, "'$current_prolog_flag'(%s, %s).\n", "max_arity", "unbounded");
	SB_sprintf(pr, "'$current_prolog_flag'(%s, %s).\n", "integer_rounding_function", "toward_zero");
	SB_sprintf(pr, "'$current_prolog_flag'(%s, [max_depth(%u),quoted(%s),double_quotes(%s)]).\n", "answer_write_options", (unsigned)q->pl->def_max_depth, q->pl->def_quoted?"true":"false", q->pl->def_double_quotes?"true":"false");

	parser *p = parser_create(m->pl->user_m);

	if (!p) {
		SB_free(pr);
		return;
	}

	p->srcptr = SB_cstr(pr);
	p->is_consulting = true;
	tokenize(p, false, false);
	parser_destroy(p);
	SB_free(pr);
}

static void append_op(void *ctx, const op_table *ptr)
{
	query *q = ctx;
	const char *spec = ptr->specifier == OP_FX ? "fx" : ptr->specifier == OP_FY ? "fy"
		: ptr->specifier == OP_XF ? "xf" : ptr->specifier == OP_YF ? "yf"
		: ptr->specifier == OP_XFX ? "xfx" : ptr->specifier == OP_XFY ? "xfy" : "yfx";
	cell tmp[4];
	make_instr(tmp, new_atom(q->pl, "op"), NULL, 3, 3);
	make_int(tmp+1, ptr->priority);
	make_atom(tmp+2, new_atom(q->pl, spec));
	make_atom(tmp+3, new_atom(q->pl, ptr->name));
	append_list(q, tmp);
}

// '$current_ops'(-List) and '$current_ops'(+Name, -List): op(Priority,
// Type,Name) for each operator the calling module sees, or just those
// called Name, for current_op/3.

static bool bif_sys_current_ops_1(query *q)
{
	GET_FIRST_ARG(p1,var);
	CHECKED(init_tmp_heap(q));
	visit_ops(q->st.m, NULL, append_op, q);
	cell *l = end_list(q);
	CHECKED(l);
	return unify(q, p1, p1_ctx, l, q->st.cur_ctx);
}

static bool bif_sys_current_ops_2(query *q)
{
	GET_FIRST_TEXT(p1,atom);
	GET_NEXT_ARG(p2,var);
	CHECKED(init_tmp_heap(q));
	visit_ops(q->st.m, C_STR(q, p1), append_op, q);
	cell *l = end_list(q);
	CHECKED(l);
	return unify(q, p2, p2_ctx, l, q->st.cur_ctx);
}

builtins g_iso_bifs[] =
{
	{":", 2, bif_iso_qualify_2, "+atom,:callable", true, false, BLAH},
	{"=..", 2, bif_iso_univ_2, "+term,?list", true, false, BLAH},
	{"=", 2, bif_iso_unify_2, "+term,+term", true, false, BLAH},
	{"\\=", 2, bif_iso_notunifiable_2, "+term,+term", true, false, BLAH},

	{"repeat", 0, bif_iso_repeat_0, NULL, true, false, BLAH},
	{"atom", 1, bif_iso_atom_1, "+term", true, false, BLAH},
	{"atomic", 1, bif_iso_atomic_1, "+term", true, false, BLAH},
	{"number", 1, bif_iso_number_1, "+term", true, false, BLAH},
	{"compound", 1, bif_iso_compound_1, "+term", true, false, BLAH},
	{"var", 1, bif_iso_var_1, "+term", true, false, BLAH},
	{"nonvar", 1, bif_iso_nonvar_1, "+term", true, false, BLAH},
	{"ground", 1, bif_iso_ground_1, "+term", true, false, BLAH},
	{"callable", 1, bif_iso_callable_1, "+term", true, false, BLAH},
	{"char_code", 2, bif_iso_char_code_2, "?atom,?integer", true, false, BLAH},
	{"atom_chars", 2, bif_iso_atom_chars_2, "?atom,?list", true, false, BLAH},
	{"atom_codes", 2, bif_iso_atom_codes_2, "?atom,?list", true, false, BLAH},
	{"number_chars", 2, bif_iso_number_chars_2, "?number,?list", true, false, BLAH},
	{"number_codes", 2, bif_iso_number_codes_2, "?number,?list", true, false, BLAH},
	{"arg", 3, bif_iso_arg_3, "+integer,+term,?term", true, false, BLAH},
	{"functor", 3, bif_iso_functor_3, "?term,?atom,?integer", true, false, BLAH},
	{"copy_term", 2, bif_iso_copy_term_2, "+term,?term", true, false, BLAH},
	{"term_variables", 2, bif_iso_term_variables_2, "+term,-list", true, false, BLAH},
	{"atom_length", 2, bif_iso_atom_length_2, "+atom,?integer", true, false, BLAH},
	{"atom_concat", 3, bif_iso_atom_concat_3, "+atom,+atom,?atom", true, false, BLAH},
	{"sub_atom", 5, bif_iso_sub_atom_5, "+atom,?before,?length,?after,?atom", true, false, BLAH},
	{"sub_string", 5, bif_iso_sub_string_5, "+character_list,?before,?length,?after,?character_list", true, false, BLAH},
	{"current_rule", 1, bif_iso_current_rule_1, "-term", true, false, BLAH},
	{"$halt", 0, bif_iso_halt_0, NULL, true, false, BLAH},
	{"$halt", 1, bif_iso_halt_1, "+integer", true, false, BLAH},
	{"set_prolog_flag", 2, bif_iso_set_prolog_flag_2, "+atom,+term", true, false, BLAH},
	{"op", 3, bif_iso_op_3, "?integer,?atom,+atom", true, false, BLAH},
	{"findall", 3, bif_iso_findall_3, "+term,:callable,-list", true, false, BLAH},
	{"current_predicate", 1, bif_iso_current_predicate_1, "+predicate_indicator", true, false, BLAH},
	{"acyclic_term", 1, bif_iso_acyclic_term_1, "+term", true, false, BLAH},
	{"compare", 3, bif_iso_compare_3, "+atom,+term,+term", true, false, BLAH},
	{"unify_with_occurs_check", 2, bif_iso_unify_with_occurs_check_2, "+term,+term", true, false, BLAH},
	{"$sto_begin", 0, bif_sys_sto_begin_0, NULL, false, false, BLAH},
	{"$sto_end", 1, bif_sys_sto_end_1, "-atom", false, false, BLAH},
	{"$sto_watch", 2, bif_sys_sto_watch_2, "-atom,+atom", false, false, BLAH},
	{"$dif_apart", 3, bif_sys_dif_apart_3, "?term,?term,-atom", false, false, BLAH},

	{0}
};

builtins g_other_bifs[] =
{
	{"trace", 0, bif_trace_0, NULL, false, false, BLAH},
	{"statistics", 0, bif_statistics_0, NULL, false, false, BLAH},
	{"statistics", 2, bif_statistics_2, "+atom,-term", false, false, BLAH},
	{"garbage_collect", 0, bif_garbage_collect_0, NULL, false, false, BLAH},
	{"current_module", 1, bif_current_module_1, "-atom", false, false, BLAH},
	{"prolog_load_context", 2, bif_prolog_load_context_2, "+atom,?term", false, false, BLAH},
	{"strip_module", 3, bif_strip_module_3, "+callable,?atom,?callable", false, false, BLAH},
	{"using", 0, bif_using_0, NULL, false, false, BLAH},
	{"use_module", 1, bif_use_module_1, "+term", false, false, BLAH},
	{"use_module", 2, bif_use_module_2, "+term,+list", false, false, BLAH},
	{"module_info", 2, bif_module_info_2, "+atom,-list", false, false, BLAH},
	{"source_info", 2, bif_source_info_2, "+predicate_indicator,-list", false, false, BLAH},
	{"multifile", 1, bif_multifile_1, "+term", false, false, BLAH},
	{"dynamic", 1, bif_dynamic_1, "+term", false, false, BLAH},
	{"discontiguous", 1, bif_discontiguous_1, "+term", false, false, BLAH},
	{"meta_predicate", 1, bif_meta_predicate_1, "+term", false, false, BLAH},
	{"findnsols", 4, bif_findnsols_4, "+integer,+term,:callable,?list", false, false, BLAH},

	{"help", 2, bif_help_2, "+predicate_indicator,+atom", false, false, BLAH},
	{"help", 1, bif_help_1, "+predicate_indicator", false, false, BLAH},
	{"help", 0, bif_help_0, NULL, false, false, BLAH},
	{"module_help", 3, bif_module_help_3, "+atom,+predicate_indicator,+atom", false, false, BLAH},
	{"module_help", 2, bif_module_help_2, "+atom,+predicate_indicator", false, false, BLAH},
	{"module_help", 1, bif_module_help_1, "+atom", false, false, BLAH},

	{"string_codes", 2, bif_string_codes_2, "+string,-list", false, false, BLAH},
	{"term_singletons", 2, bif_term_singletons_2, "+term,-list", false, false, BLAH},
	{"atomic_concat", 3, bif_atomic_concat_3, "+atomic,+atomic,?atomic", false, false, BLAH},
	{"atomic_list_concat", 2, bif_atomic_list_concat_2, "+list,?atom", false, false, BLAH},
	{"atomic_list_concat", 3, bif_atomic_list_concat_3, "?list,+atomic,?atom", false, false, BLAH},
	{"replace", 4, bif_replace_4, "+string,+string,+string,-string", false, false, BLAH},
	{"split_string", 4, bif_split_string_4, "+string,+atom,+atom,-list", false, false, BLAH},
	{"split", 4, bif_split_4, "+string,+string,?string,?string", false, false, BLAH},
	{"is_list_or_partial_list", 1, bif_is_list_or_partial_list_1, "+term", false, false, BLAH},
	{"is_partial_list", 1, bif_is_partial_list_1, "+term", false, false, BLAH},
	{"is_list", 1, bif_is_list_1, "+term", false, false, BLAH},
	{"is_bigint", 1, bif_is_bigint_1, "+term", false, false, BLAH},
	{"list", 1, bif_is_list_1, "+term", false, false, BLAH},
	{"term_hash", 2, bif_term_hash_2, "+term,?integer", false, false, BLAH},
	{"base64", 3, bif_base64_3, "?string,?string,+list", false, false, BLAH},
	{"urlenc", 3, bif_urlenc_3, "?string,?string,+list", false, false, BLAH},
	{"atom_lower", 2, bif_atom_lower_2, "?atom,?atom", false, false, BLAH},
	{"atom_upper", 2, bif_atom_upper_2, "?atom,?atom", false, false, BLAH},
	{"string_lower", 2, bif_string_lower_2, "?string,?string", false, false, BLAH},
	{"string_upper", 2, bif_string_upper_2, "?string,?string", false, false, BLAH},
	{"hex_bytes", 2, bif_hex_bytes_2, "?string,?list", false, false, BLAH},
	{"hex_chars", 2, bif_hex_chars_2, "?integer,?string", false, false, BLAH},
	{"octal_chars", 2, bif_octal_chars_2, "?integer,?string", false, false, BLAH},
	{"$char_type", 2, bif_char_type_2, "+character,+term", false, false, BLAH},
	{"$code_type", 2, bif_char_type_2, "+integer,+term", false, false, BLAH},
	{"uuid", 1, bif_uuid_1, "-string", false, false, BLAH},
	{"call_nth", 2, bif_call_nth_2, ":callable,+integer", false, false, BLAH},
	{"limit", 2, bif_limit_2, "+integer,:callable", false, false, BLAH},
	{"offset", 2, bif_offset_2, "+integer,+callable", false, false, BLAH},
	{"unifiable", 3, bif_sys_unifiable_3, "+term,+term,-list", false, false, BLAH},
	{"string_concat", 3, bif_string_concat_3, "?string,?string,?string", false, false, BLAH},
	{"string_length", 2, bif_string_length_2, "+string,?integer", false, false, BLAH},
	{"crypto_n_random_bytes", 2, bif_crypto_n_random_bytes_2, "+integer,-codes", false, false, BLAH},
	{"sha_hash", 3, bif_sha_hash_3, "+string,-list,+list", false, false, BLAH},
	{"hmac_sha", 4, bif_hmac_sha_4, "+string,+string,-list,+list", false, false, BLAH},
	{"hash_atom", 2, bif_hash_atom_2, "+list,-atom", false, false, BLAH},
	{"$flag_get", 2, bif_sys_flag_get_2, "+term,-number", false, false, BLAH},
	{"$inferences", 1, bif_sys_inferences_1, "-integer", false, false, BLAH},
	{"$inference_limit", 1, bif_sys_inference_limit_1, "-integer", false, false, BLAH},
	{"$set_inference_limit", 1, bif_sys_set_inference_limit_1, "+integer", false, false, BLAH},
	{"$start_inference_limit", 3, bif_sys_start_inference_limit_3, "+integer,+integer,-integer", false, false, BLAH},
	{"$pause_inference_limit", 2, bif_sys_pause_inference_limit_2, "+integer,-integer", false, false, BLAH},
	{"$restore_inference_limit", 1, bif_sys_restore_inference_limit_1, "+integer", false, false, BLAH},
	{"$flag_cas", 3, bif_sys_flag_cas_3, "+term,+number,+number", false, false, BLAH},
	{"cyclic_term", 1, bif_cyclic_term_1, "+term", false, false, BLAH},
	{"load_text", 2, bif_load_text_2, "+string,+list", false, false, BLAH},
	{"between", 3, bif_between_3, "+integer,+integer,?integer", false, false, BLAH},
	{"numlist", 3, bif_numlist_3, "+integer,+integer,?list", false, false, BLAH},

	{"must_be", 4, bif_must_be_4, "+term,+atom,+term,?any", false, false, BLAH},
	{"must_be", 2, bif_must_be_2, "+atom,+term", false, false, BLAH},
	{"can_be", 4, bif_can_be_4, "+term,+atom,+term,?any", false, false, BLAH},
	{"can_be", 2, bif_can_be_2, "+atom,+term,", false, false, BLAH},

	{"duplicate_term", 2, bif_duplicate_term_2, "+term,?term", false, false, BLAH},
	{"copy_term_with_attributes", 2, bif_duplicate_term_2, "+term,?term", false, false, BLAH},
	{"copy_term_nat", 2, bif_copy_term_nat_2, "+term,?term", false, false, BLAH},

#if TPL_FEATURE_TLS
	{"crypto_data_hash", 3, bif_crypto_data_hash_3, "?string,?string,?list", false, false, BLAH},
	{"crypto_context_new", 2, bif_crypto_context_new_2, "-blob,?list", false, false, BLAH},
	{"crypto_data_context", 3, bif_crypto_data_context_3, "+term,+blob,-blob", false, false, BLAH},
	{"crypto_context_hash", 2, bif_crypto_context_hash_2, "+blob,?string", false, false, BLAH},
	{"crypto_open_hash_stream", 3, bif_crypto_open_hash_stream_3, "+stream,--stream,?list", false, false, BLAH},
	{"crypto_stream_hash", 2, bif_crypto_stream_hash_2, "+stream,?string", false, false, BLAH},
	{"$crypto_stream_context", 3, bif_sys_crypto_stream_context_3, "+stream,+blob,-blob", false, false, BLAH},
	{"ecdsa_sign", 4, bif_ecdsa_sign_4, "+term,+string,-string,+list", false, false, BLAH},
	{"ecdsa_verify", 4, bif_ecdsa_verify_4, "+term,+string,+string,+list", false, false, BLAH},
	{"rsa_public_encrypt", 4, bif_rsa_public_encrypt_4, "+term,+string,-string,+list", false, false, BLAH},
	{"rsa_private_decrypt", 4, bif_rsa_private_decrypt_4, "+term,+string,-string,+list", false, false, BLAH},
	{"rsa_private_encrypt", 4, bif_rsa_private_encrypt_4, "+term,+string,-string,+list", false, false, BLAH},
	{"rsa_public_decrypt", 4, bif_rsa_public_decrypt_4, "+term,+string,-string,+list", false, false, BLAH},
	{"rsa_sign", 4, bif_rsa_sign_4, "+term,+string,-string,+list", false, false, BLAH},
	{"rsa_verify", 4, bif_rsa_verify_4, "+term,+string,+string,+list", false, false, BLAH},
	{"$load_ec_key", 8, bif_sys_load_ec_key_8, "+string,+string,+atom,-atom,-atom,-string,-string,-term", false, false, BLAH},
	{"crypto_data_hkdf", 4, bif_crypto_data_hkdf_4, "+term,+integer,-list,+list", false, false, BLAH},
	{"crypto_password_hash", 2, bif_crypto_password_hash_2, "+term,?atom", false, false, BLAH},
	{"crypto_password_hash", 3, bif_crypto_password_hash_3, "+term,-atom,+list", false, false, BLAH},
	{"crypto_data_encrypt", 6, bif_crypto_data_encrypt_6, "+term,+atom,+term,+term,-string,+list", false, false, BLAH},
	{"crypto_data_decrypt", 6, bif_crypto_data_decrypt_6, "+term,+atom,+term,+term,-string,+list", false, false, BLAH},
	{"$crypto_hex_bytes", 2, bif_sys_crypto_hex_bytes_2, "+term,-list", false, false, BLAH},
	{"$ed25519_public_key", 2, bif_sys_ed25519_public_key_2, "+list,-list", false, false, BLAH},
	{"$ed25519_sign", 4, bif_sys_ed25519_sign_4, "+list,+term,+atom,-list", false, false, BLAH},
	{"$ed25519_verify", 4, bif_sys_ed25519_verify_4, "+list,+term,+atom,+list", false, false, BLAH},
	{"$x25519", 3, bif_sys_x25519_3, "+list,+list,-list", false, false, BLAH},
#endif

	{"$clone_term", 2, bif_sys_clone_term_2, "+term,?term", false, false, BLAH},
	{"$acyclic_body", 1, bif_sys_acyclic_body_1, "+term", false, false, BLAH},
	{"$acyclic_list", 1, bif_sys_acyclic_list_1, "+term", false, false, BLAH},
	{"$module", 1, bif_sys_module_1, "?atom", false, false, BLAH},
	{"$modules", 1, bif_sys_modules_1, "-list", false, false, BLAH},
	{"$countall", 2, bif_sys_countall_2, "@callable,-integer", false, false, BLAH},
	{"$free_variable_set", 3, bif_sys_free_variable_set_3, "+term,-term,-list", false, false, BLAH},
	{"$counter", 1, bif_sys_counter_1, NULL, false, false, BLAH},
	{"$legacy_current_prolog_flag", 2, bif_sys_current_prolog_flag_2, "+atom,?term", true, false, BLAH},
	{"$legacy_predicate_property", 2, bif_sys_predicate_property_2, "+callable,?string", false, false, BLAH},
	{"$predicate_counts", 3, bif_sys_predicate_counts_3, "+callable,?integer,?integer", false, false, BLAH},
	{"$legacy_evaluable_property", 2, bif_sys_evaluable_property_2, "+callable,?string", false, false, BLAH},
	{"$det_length_rundown", 2, bif_sys_det_length_rundown_2, "?list,+integer", false, false, BLAH},
	{"$memberchk", 3, bif_sys_memberchk_3, "?term,?list,-term", false, false, BLAH},
	{"$is_partial_string", 1, bif_sys_is_partial_string_1, "+string", false, false, BLAH},
	{"$string", 1, bif_sys_string_1, "+term", false, false, BLAH},
	{"$load_properties", 0, bif_sys_load_properties_0, NULL, false, false, BLAH},
	{"$builtin_indicators", 1, bif_sys_builtin_indicators_1, "-list", false, false, BLAH},
	{"$load_flags", 0, bif_sys_load_flags_0, NULL, false, false, BLAH},
	{"$current_ops", 1, bif_sys_current_ops_1, "-list", false, false, BLAH},
	{"$current_ops", 2, bif_sys_current_ops_2, "+atom,-list", false, false, BLAH},
	{"$list", 1, bif_sys_list_1, "?list", false, false, BLAH},
	{"$queue", 1, bif_sys_queue_1, "+term", false, false, BLAH},
	{"$incr", 2, bif_sys_incr_2, "@integer,+integer", false, false, BLAH},
	{"$first_non_octet", 2, bif_sys_first_non_octet_2, "+chars,-integer", false, false, BLAH},
	{"$byte_length", 2, bif_sys_byte_length_2, "+string,?integer", false, false, BLAH},
	{"$interned_atom", 1, bif_sys_interned_atom_1, "+atom", false, false, BLAH},
	{"$skip_max_list", 4, bif_sys_skip_max_list_4, "?integer,?integer?,?term,?term", false, false, BLAH},
	{"$lt", 3, bif_sys_lt_3, NULL, false, false, BLAH},
	{"$gt", 3, bif_sys_gt_3, NULL, false, false, BLAH},
	{"$ge", 2, bif_findnsols_ge_2, NULL, false, false, BLAH},
	{"$ne", 2, bif_sys_ne_2, NULL, false, false, BLAH},
	{"$make_string", 2, bif_sys_make_string_2, "+list,-string", false, false, BLAH},

	{0}
};
