#include <stdlib.h>
#include <stdio.h>

#include "module.h"
#include "query.h"

#define DO_DUMP 0

#define DUMP_TERM2(s,k,c,c_ctx,running) { \
	fprintf(stderr, "%s %s ", s, k); \
	q->nl = true; q->quoted = true; \
	print_term(q, stderr, c, c_ctx, running); \
	q->nl = false; q->quoted = false; \
}


// Attributed-variable support for the blackboard, done natively.
//
// The raw '$bb_put' copy drops variable attributes (they live in frame
// slots, not in the term). To let attributed terms survive a round-trip
// we store an augmented image '$bb'('$bb_attv'(T, [V-Attrs|...])) where
// the pair list records, for every attributed variable reachable from T
// (transitively, including through attribute values - attvar graphs may
// be cyclic through attributes), the raw slot attribute list. On
// '$bb_get' the attributes are re-attached directly to the freshly
// imported variables' slots. No Prolog-level residualization runs, and
// no cooperation from attribute_goals//1 hooks is needed.

static pl_idx g_bb_attv_s = 0;

typedef struct {
	pl_ctx ctx;
	unsigned var_num;
	cell *attrs;
} bb_attv_ent;

typedef struct {
	cell *c;
	pl_ctx ctx;
} bb_blk_ent;

typedef struct {
	bb_attv_ent *ents;
	unsigned num_ents, max_ents;
	bb_blk_ent *blks;
	unsigned num_blks, done_blks, max_blks;
	const cell **seen_blks;
	unsigned num_seen, max_seen;
} bb_attv_scan;

static bool bb_scan_push_blk(bb_attv_scan *sc, cell *c, pl_ctx ctx)
{
	for (unsigned i = 0; i < sc->num_seen; i++) {
		if (sc->seen_blks[i] == c)
			return true;
	}

	if (sc->num_seen >= sc->max_seen) {
		const unsigned max = sc->max_seen ? sc->max_seen*2 : 64;
		void *at = TPL_realloc(sc->seen_blks, sizeof(cell*)*max);
		if (!at) return false;
		sc->seen_blks = at;
		sc->max_seen = max;
	}

	sc->seen_blks[sc->num_seen++] = c;

	if (sc->num_blks >= sc->max_blks) {
		const unsigned max = sc->max_blks ? sc->max_blks*2 : 64;
		void *at = TPL_realloc(sc->blks, sizeof(bb_blk_ent)*max);
		if (!at) return false;
		sc->blks = at;
		sc->max_blks = max;
	}

	sc->blks[sc->num_blks].c = c;
	sc->blks[sc->num_blks].ctx = ctx;
	sc->num_blks++;
	return true;
}

// Collect every attributed variable reachable from (T,T_ctx), including
// those reachable only through other variables' attribute values.

static bool bb_collect_attv(query *q, cell *T, pl_ctx T_ctx, bb_attv_scan *sc)
{
	memset(sc, 0, sizeof(*sc));

	if (!bb_scan_push_blk(sc, T, T_ctx))
		return false;

	while (sc->done_blks < sc->num_blks) {
		bb_blk_ent blk = sc->blks[sc->done_blks++];
		cell *c = blk.c;

		for (pl_idx i = 0; i < blk.c->num_cells; i++, c++) {
			if (!is_var(c))
				continue;

			cell *d = deref(q, c, blk.ctx);
			pl_ctx d_ctx = q->latest_ctx;

			if (!is_var(d)) {
				if (is_compound(d) && !bb_scan_push_blk(sc, d, d_ctx))
					return false;

				continue;
			}

			const frame *f = GET_FRAME(d_ctx);
			const slot *e = get_slot(q, f, d->var_num);
			cell *attrs = e->c.val_attrs;

			if (!attrs)
				continue;

			bool found = false;

			for (unsigned j = 0; j < sc->num_ents; j++) {
				if ((sc->ents[j].ctx == d_ctx) && (sc->ents[j].var_num == d->var_num)) {
					found = true;
					break;
				}
			}

			if (found)
				continue;

			if (sc->num_ents >= sc->max_ents) {
				const unsigned max = sc->max_ents ? sc->max_ents*2 : 64;
				void *at = TPL_realloc(sc->ents, sizeof(bb_attv_ent)*max);
				if (!at) return false;
				sc->ents = at;
				sc->max_ents = max;
			}

			sc->ents[sc->num_ents].ctx = d_ctx;
			sc->ents[sc->num_ents].var_num = d->var_num;
			sc->ents[sc->num_ents].attrs = attrs;
			sc->num_ents++;

			if (!bb_scan_push_blk(sc, attrs, d_ctx))
				return false;
		}
	}

	return true;
}

static void bb_scan_free(bb_attv_scan *sc)
{
	if (sc->ents) TPL_free(sc->ents);
	if (sc->blks) TPL_free(sc->blks);
	if (sc->seen_blks) TPL_free(sc->seen_blks);
}

// Build the by-ref source image '$bb'('$bb_attv'(T, [V-Attrs|...])) in a
// malloc'd scratch buffer, ready for one consistent copy_term_to_tmp.
// Returns the buffer (caller frees) or NULL.

static cell *bb_build_attv_image(query *q, cell *bb_wrapper, cell *T, pl_ctx T_ctx, bb_attv_scan *sc)
{
	unsigned n = sc->num_ents;
	pl_idx list_cells = 1;			// trailing nil

	for (unsigned i = 0; i < n; i++)
		list_cells += 3 + sc->ents[i].attrs->num_cells; // dot + minus + var + attrs

	pl_idx total = 2 + T->num_cells + list_cells;
	cell *S = TPL_malloc(sizeof(cell)*total);
	if (!S) return NULL;

	pl_idx idx = 0;
	S[idx] = *bb_wrapper;			// '$bb'/1 header
	S[idx].num_cells = total;
	idx++;

	if (!g_bb_attv_s)
		g_bb_attv_s = new_atom(q->pl, "$bb_attv");

	make_instr(S+idx, g_bb_attv_s, NULL, 2, total-2);
	idx++;

	idx += copy_cells_by_ref(S+idx, T, T_ctx, T->num_cells);

	// Remaining sizes from each pair onward, for the dot num_cells.
	pl_idx rest = list_cells;

	for (unsigned i = 0; i < n; i++) {
		pl_idx pair_sz = 2 + sc->ents[i].attrs->num_cells; // minus + var + attrs
		make_instr(S+idx, g_dot_s, NULL, 2, rest-1);
		idx++;
		make_instr(S+idx, g_minus_s, NULL, 2, pair_sz-1);
		idx++;
		make_ref(S+idx, sc->ents[i].var_num, sc->ents[i].ctx);
		idx++;
		idx += copy_cells_by_ref(S+idx, sc->ents[i].attrs, sc->ents[i].ctx, sc->ents[i].attrs->num_cells);
		rest -= 1 + pair_sz;
	}

	make_atom(S+idx, g_nil_s);
	idx++;
	(void)idx;
	return S;
}

// On retrieval of an augmented image, re-attach the recorded attributes
// to the freshly imported variables and return a plain '$bb'(T) view.

static cell *bb_reattach_attv(query *q, cell *tmp)
{
	if (!g_bb_attv_s)
		g_bb_attv_s = new_atom(q->pl, "$bb_attv");

	cell *inner = tmp+1;

	if (!is_interned(inner) || (inner->val_off != g_bb_attv_s) || (get_arity(inner) != 2))
		return tmp;

	cell *T = inner+1;
	cell *lst = T + T->num_cells;

	while (is_interned(lst) && (lst->val_off == g_dot_s) && (get_arity(lst) == 2)) {
		cell *pair = lst+1;		// '-'(V, Attrs)
		cell *v = pair+1;
		cell *attrs = v+1;
		cell *d = deref(q, v, q->st.cur_ctx);
		pl_ctx d_ctx = q->latest_ctx;

		if (is_var(d)) {
			const frame *f = GET_FRAME(d_ctx);
			slot *e = get_slot(q, f, d->var_num);

			if (!e->c.val_attrs) {
				// The imported cells were stripped of their ref flags by
				// rebase_term. Attribute cells outlive this call and get
				// read from other frames, so they must carry an explicit
				// context again.
				cell *ac = attrs;

				for (pl_idx j = 0; j < attrs->num_cells; j++, ac++) {
					if (is_var(ac) && !is_ref(ac)) {
						ac->flags |= FLAG_VAR_REF;
						ac->val_ctx = q->st.cur_ctx;
					}
				}

				if (!add_trail(q, d_ctx, d->var_num, e->c.val_attrs))
					return NULL;
				e->c.val_attrs = attrs;
				q->attrs_used = true;
			}
		}

		lst = pair + pair->num_cells;
	}

	cell *tmp2 = alloc_heap(q, 1 + T->num_cells);
	if (!tmp2) return NULL;
	*tmp2 = *tmp;
	tmp2->num_cells = 1 + T->num_cells;
	dup_cells_by_ref(tmp2+1, T, q->st.cur_ctx, T->num_cells);
	return tmp2;
}

// Format the blackboard key module:key (with a :b suffix for the
// backtrackable variant) into buf. Returns false if it would not fit,
// so the caller can throw rather than silently truncate a key long
// enough to collide with another.

static bool bb_make_key(query *q, char *buf, size_t bufsz, const char *mod, cell *key, bool backtrackable)
{
	int n;

	if (!end_text(q, &key))
		return false;

	if (is_atom(key))
		n = snprintf(buf, bufsz, backtrackable ? "%s:%s:b" : "%s:%s", mod, C_STR(q, key));
	else if (is_smallint(key))
		n = snprintf(buf, bufsz, backtrackable ? "%s:%lld:b" : "%s:%lld", mod, (long long)get_smallint(key));
	else {
		// Read as an int, 4294967296 was key 0, a bigint any key, and floats went by their bits: 1.5 was 2.5's key

		char *s = print_canonical_to_strbuf(q, key, q->st.cur_ctx, 0);

		if (!s)
			return false;

		n = snprintf(buf, bufsz, backtrackable ? "%s:%s:b" : "%s:%s", mod, s);
		TPL_free(s);
	}

	return (n > 0) && ((size_t)n < bufsz);
}

// With the lock held: undoes what was made for it, and throws, if m has been destroyed

#define CHECK_BB_MODULE(undo) if (is_module_gone(m, mid)) { prolog_unlock(q->pl); undo; return throw_module_gone(q); }

static bool bif_bb_b_put_2(query *q)
{
	GET_FIRST_CHARS(p1,nonvar);
	GET_NEXT_ARG(p2,any);

	if (is_compound(p1) &&
		(!is_named(p1, g_colon_s) || (get_arity(p1) != 2)))
		return throw_error(q, p1, p1_ctx, "type_error", "callable");

	module *m;
	char tmpbuf[1024];

	if (is_compound(p1)) {
		// Both parts are deref'd, since a M:Key built from variables holds var cells here.

		cell *p1_m = p1 + 1;
		p1 = p1_m + p1_m->num_cells;
		pl_ctx pair_ctx = p1_ctx;
		p1_m = deref(q, p1_m, pair_ctx);
		p1 = deref(q, p1, pair_ctx);
		p1_ctx = q->latest_ctx;

		if (!is_atom(p1_m) || !is_smallint_or_atom(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		m = find_module_of(q->pl, p1_m);

		if (!m)
			return throw_error(q, p1_m, p1_ctx, "existence_error", "module");
	} else
		m = q->pl->global_bb ? q->pl->user_m : running_module(q);

	const uint32_t mid = m->id;

	if (!bb_make_key(q, tmpbuf, sizeof(tmpbuf), m->name, p1, true))
		return throw_error(q, p1, p1_ctx, "representation_error", "bb_key");

	if (DO_DUMP) DUMP_TERM2("bb_b_put", tmpbuf, p2, p2_ctx, 1);

	CHECKED(init_tmp_heap(q));
	cell *tmp = clone_term_to_tmp(q, p2, p2_ctx);
	CHECKED(tmp);
	pl_idx num_cells = tmp->num_cells;
	cell *val = TPL_malloc(sizeof(cell)*num_cells);
	CHECKED(val);
	dup_cells(val, tmp, tmp->num_cells);

	// The entry outlives the mapping any slice in it points into.
	// Unsliced here, not in the tmp heap: this copy owns the reference the
	// new string carries, and a slice had none for dup_cells() to share.

	if (!unslice_cells(val, num_cells)) {
		unshare_cells(val, num_cells);
		TPL_free(val);
		return throw_error(q, tmp, q->st.cur_ctx, "resource_error", "memory");
	}

	val->flags |= FLAG_LIVE;
	char *key = TPL_strdup(tmpbuf);
	CHECKED(key, unshare_cells(val, num_cells); TPL_free(val));

	prolog_lock(q->pl);
	CHECK_BB_MODULE(TPL_free(key); unshare_cells(val, num_cells); TPL_free(val));
	CHECKED(sl_set(m->keyval, key, val), prolog_unlock(q->pl); TPL_free(key); unshare_cells(val, num_cells); TPL_free(val));
	CHECKED(undo_bb_on_backtrack(q, m, key, val), sl_rem(m->keyval, key, val); prolog_unlock(q->pl));
	prolog_unlock(q->pl);

	pin_refs(q, val, num_cells, 0);
	return true;
}

// The stored image of a '$bb'(T) term, for bb_put, bb_update and nb_setval: NULL when out of memory, or with
// *cyclic set when T is cyclic, as a stored image has nowhere to keep a cycle.

static cell *bb_make_value(query *q, cell *p2, pl_ctx p2_ctx, bool *cyclic)
{
	*cyclic = false;

	// If the term contains attributed variables, store an augmented
	// image carrying the raw attributes so they survive the round-trip.

	cell *scratch = NULL;
	cell *src = p2;
	pl_ctx src_ctx = p2_ctx;

	if (is_compound(p2) && (get_arity(p2) == 1)) {
		bb_attv_scan sc;

		if (bb_collect_attv(q, p2+1, p2_ctx, &sc) && sc.num_ents) {
			scratch = bb_build_attv_image(q, p2, p2+1, p2_ctx, &sc);

			if (scratch) {
				src = scratch;
				src_ctx = q->st.cur_ctx;
			}
		}

		bb_scan_free(&sc);
	}

	cell *tmp = init_tmp_heap(q) ? copy_term_to_tmp(q, src, src_ctx, false) : NULL;
	if (scratch) TPL_free(scratch);
	if (!tmp) return NULL;
	if ((*cyclic = q->cycle_dropped)) return NULL;
	pl_idx num_cells = tmp->num_cells;
	cell *val = TPL_malloc(sizeof(cell)*num_cells);
	if (!val) return NULL;
	dup_cells(val, tmp, tmp->num_cells);

	// The entry outlives the mapping any slice in it points into.
	// Unsliced here, not in the tmp heap: this copy owns the reference the
	// new string carries, and a slice had none for dup_cells() to share.

	if (!unslice_cells(val, num_cells)) {
		unshare_cells(val, num_cells);
		TPL_free(val);
		return NULL;
	}

	return val;
}

// Puts val under key2 in place of what it and the backtrackable key1 had: false, with nothing changed, if out of memory

static bool bb_store(module *m, const char *key1, char *key2, cell *val)
{
	if (!sl_app(m->keyval, key2, val))
		return false;

	while (sl_del(m->keyval, key1))
		;

	for (const void *old; sl_get(m->keyval, key2, &old) && (old != val); )
		sl_rem(m->keyval, key2, old);

	return true;
}

static bool bif_bb_put_2(query *q)
{
	GET_FIRST_CHARS(p1,nonvar);
	GET_NEXT_ARG(p2,any);

	if (is_compound(p1) &&
		(!is_named(p1, g_colon_s) || (get_arity(p1) != 2)))
		return throw_error(q, p1, p1_ctx, "type_error", "callable");

	module *m;
	char tmpbuf1[1024], tmpbuf2[1024];

	if (is_compound(p1)) {
		// Both parts are deref'd, since a M:Key built from variables holds var cells here.

		cell *p1_m = p1 + 1;
		p1 = p1_m + p1_m->num_cells;
		pl_ctx pair_ctx = p1_ctx;
		p1_m = deref(q, p1_m, pair_ctx);
		p1 = deref(q, p1, pair_ctx);
		p1_ctx = q->latest_ctx;

		if (!is_atom(p1_m) || !is_smallint_or_atom(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		m = find_module_of(q->pl, p1_m);

		if (!m)
			return throw_error(q, p1_m, p1_ctx, "existence_error", "module");
	} else
		m = q->pl->global_bb ? q->pl->user_m : running_module(q);

	const uint32_t mid = m->id;

	if (!bb_make_key(q, tmpbuf1, sizeof(tmpbuf1), m->name, p1, true))
		return throw_error(q, p1, p1_ctx, "representation_error", "bb_key");

	const char *key1 = tmpbuf1;

	if (!bb_make_key(q, tmpbuf2, sizeof(tmpbuf2), m->name, p1, false))
		return throw_error(q, p1, p1_ctx, "representation_error", "bb_key");

	if (DO_DUMP) DUMP_TERM2("bb_put", tmpbuf2, p2, p2_ctx, 1);

	bool cyclic;
	cell *val = bb_make_value(q, p2, p2_ctx, &cyclic);

	if (cyclic)
		return throw_error(q, p2, p2_ctx, "representation_error", "cyclic_term");

	CHECKED(val);
	char *key2 = TPL_strdup(tmpbuf2);
	CHECKED(key2, unshare_cells(val, val->num_cells); TPL_free(val));

	prolog_lock(q->pl);
	CHECK_BB_MODULE(TPL_free(key2); unshare_cells(val, val->num_cells); TPL_free(val));

	CHECKED(bb_store(m, key1, key2, val), prolog_unlock(q->pl); TPL_free(key2); unshare_cells(val, val->num_cells); TPL_free(val));
	prolog_unlock(q->pl);

	return true;
}

static cell *bb_import_term_to_heap(query *q, cell *c, pl_ctx c_ctx)
{
	cell *tmp = alloc_heap(q, c->num_cells);
	if (!tmp) return NULL;
	dup_cells_by_ref(tmp, c, c_ctx, c->num_cells);
	return tmp;
}

// A stored value onto the heap, unless bb_reattach_attv() will point attributes into the copy, which must then be
// import_term()'s: the collector finds an attribute list inside one, but heap cells move.

static cell *bb_import(query *q, cell *val)
{
	if (val->flags & FLAG_LIVE)
		return bb_import_term_to_heap(q, val, q->st.cur_ctx);

	// Interned here too, so this and bb_reattach_attv() always agree on which values carry attributes.

	if (!g_bb_attv_s)
		g_bb_attv_s = new_atom(q->pl, "$bb_attv");

	cell *inner = val + 1;

	if (is_compound(val) && (get_arity(val) == 1)
		&& is_interned(inner) && (inner->val_off == g_bb_attv_s) && (get_arity(inner) == 2))
		return import_term(q, val, q->st.cur_ctx);

	return import_term_to_heap(q, val, q->st.cur_ctx);
}

static bool bif_bb_get_2(query *q)
{
	GET_FIRST_CHARS(p1,nonvar);

	if (is_compound(p1) &&
		(!is_named(p1, g_colon_s) || (get_arity(p1) != 2)))
		return throw_error(q, p1, p1_ctx, "type_error", "callable");

	module *m;
	char tmpbuf[1024];

	if (is_compound(p1)) {
		// Both parts are deref'd, since a M:Key built from variables holds var cells here.

		cell *p1_m = p1 + 1;
		p1 = p1_m + p1_m->num_cells;
		pl_ctx pair_ctx = p1_ctx;
		p1_m = deref(q, p1_m, pair_ctx);
		p1 = deref(q, p1, pair_ctx);
		p1_ctx = q->latest_ctx;

		if (!is_atom(p1_m) || !is_smallint_or_atom(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		m = find_module_of(q->pl, p1_m);

		if (!m)
			return throw_error(q, p1_m, p1_ctx, "existence_error", "module");
	} else
		m = q->pl->global_bb ? q->pl->user_m : running_module(q);

	const uint32_t mid = m->id;

	if (!bb_make_key(q, tmpbuf, sizeof(tmpbuf), m->name, p1, true))
		return throw_error(q, p1, p1_ctx, "representation_error", "bb_key");

	const char *key = tmpbuf;
	cell *val;

	prolog_lock(q->pl);

	if (is_module_gone(m, mid) || !sl_get(m->keyval, key, (void*)&val)) {
		// The plain key is shorter than the :b form already checked, so it cannot overflow here under the lock.
		bb_make_key(q, tmpbuf, sizeof(tmpbuf), m->name, p1, false);
		key = tmpbuf;

		if (is_module_gone(m, mid) || !sl_get(m->keyval, key, (void*)&val)) {
			prolog_unlock(q->pl);
			return false;
		}
	}

	// Copy out before unlocking: a bb_put in another thread frees the old value.

	bool live = val->flags & FLAG_LIVE;
	cell *tmp = bb_import(q, val);
	prolog_unlock(q->pl);
	CHECKED(tmp);

	if (!live && is_compound(tmp) && (get_arity(tmp) == 1)) {
		tmp = bb_reattach_attv(q, tmp);
		CHECKED(tmp);
	}

	GET_FIRST_ARG(p1x,nonvar);
	GET_NEXT_ARG(p2,any);

	if (DO_DUMP) DUMP_TERM2("bb_get", tmpbuf, tmp, q->st.cur_ctx, 1);

	return unify(q, p2, p2_ctx, tmp, q->st.cur_ctx);
}

// '$bb_delete'(K, '$bb'(T), Mode): a match that woke a hook leaves the entry, binding a variable Mode to true for
// bb_delete/2 to call again with Mode = commit once the hooks have accepted it, as SWI's retract/1 waits for them.

static bool bif_sys_bb_delete_3(query *q)
{
	GET_FIRST_CHARS(p1,nonvar);

	if (is_compound(p1) &&
		(!is_named(p1, g_colon_s) || (get_arity(p1) != 2)))
		return throw_error(q, p1, p1_ctx, "type_error", "callable");

	module *m;
	char tmpbuf[1024];

	if (is_compound(p1)) {
		// Both parts are deref'd, since a M:Key built from variables holds var cells here.

		cell *p1_m = p1 + 1;
		p1 = p1_m + p1_m->num_cells;
		pl_ctx pair_ctx = p1_ctx;
		p1_m = deref(q, p1_m, pair_ctx);
		p1 = deref(q, p1, pair_ctx);
		p1_ctx = q->latest_ctx;

		if (!is_atom(p1_m) || !is_smallint_or_atom(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		m = find_module_of(q->pl, p1_m);

		if (!m)
			return throw_error(q, p1_m, p1_ctx, "existence_error", "module");
	} else
		m = q->pl->global_bb ? q->pl->user_m : running_module(q);

	const uint32_t mid = m->id;

	if (!bb_make_key(q, tmpbuf, sizeof(tmpbuf), m->name, p1, false))
		return throw_error(q, p1, p1_ctx, "representation_error", "bb_key");

	const char *key = tmpbuf;
	cell *val;

	prolog_lock(q->pl);

	if (is_module_gone(m, mid) || !sl_get(m->keyval, key, (void*)&val)) {
		prolog_unlock(q->pl);
		return false;
	}

	cell *tmp = bb_import(q, val);
	CHECKED(tmp, prolog_unlock(q->pl));

	// As bb_get does, re-attach any stored attributes to the imported variables.

	if (!(val->flags & FLAG_LIVE) && is_compound(tmp) && (get_arity(tmp) == 1)) {
		tmp = bb_reattach_attv(q, tmp);
		CHECKED(tmp, prolog_unlock(q->pl));
	}

	GET_FIRST_ARG(p1x,nonvar);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,any);

	if (DO_DUMP) DUMP_TERM2("bb_delete", tmpbuf, tmp, q->st.cur_ctx, 1);

	if (!unify(q, p2, p2_ctx, tmp, q->st.cur_ctx) || q->did_throw) {
		prolog_unlock(q->pl);
		return false;
	}

	if (q->run_hook && is_var(p3)) {
		prolog_unlock(q->pl);
		cell tmp2;
		make_atom(&tmp2, g_true_s);
		return unify(q, p3, p3_ctx, &tmp2, q->st.cur_ctx);
	}

	bool ok = sl_del(m->keyval, key);

	if (ok) {
		while (sl_del(m->keyval, key))
			;
	}

	prolog_unlock(q->pl);
	return ok;
}

// '$bb_update'(K, '$bb'(Old), '$bb'(New), Mode) under one hold of the lock, so
// no other thread's put lands between reading Old and storing New. New is
// copied after unifying Old, so it sees what that bound. Mode is as for
// '$bb_delete'/3: a hook woken by Old's match is let run before the store.

static bool bif_sys_bb_update_4(query *q)
{
	GET_FIRST_CHARS(p1,nonvar);

	if (is_compound(p1) &&
		(!is_named(p1, g_colon_s) || (get_arity(p1) != 2)))
		return throw_error(q, p1, p1_ctx, "type_error", "callable");

	module *m;
	char tmpbuf1[1024], tmpbuf2[1024];

	if (is_compound(p1)) {
		// Both parts are deref'd, since a M:Key built from variables holds var cells here.

		cell *p1_m = p1 + 1;
		p1 = p1_m + p1_m->num_cells;
		pl_ctx pair_ctx = p1_ctx;
		p1_m = deref(q, p1_m, pair_ctx);
		p1 = deref(q, p1, pair_ctx);
		p1_ctx = q->latest_ctx;

		if (!is_atom(p1_m) || !is_smallint_or_atom(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		m = find_module_of(q->pl, p1_m);

		if (!m)
			return throw_error(q, p1_m, p1_ctx, "existence_error", "module");
	} else
		m = q->pl->global_bb ? q->pl->user_m : running_module(q);

	const uint32_t mid = m->id;

	if (!bb_make_key(q, tmpbuf1, sizeof(tmpbuf1), m->name, p1, true)
		|| !bb_make_key(q, tmpbuf2, sizeof(tmpbuf2), m->name, p1, false))
		return throw_error(q, p1, p1_ctx, "representation_error", "bb_key");

	char *key2 = TPL_strdup(tmpbuf2);
	CHECKED(key2);
	cell *val;
	prolog_lock(q->pl);

	if (is_module_gone(m, mid)
		|| (!sl_get(m->keyval, tmpbuf1, (void*)&val) && !sl_get(m->keyval, tmpbuf2, (void*)&val))) {
		prolog_unlock(q->pl);
		TPL_free(key2);
		return false;
	}

	bool live = val->flags & FLAG_LIVE;
	cell *tmp = bb_import(q, val);

	if (tmp && !live && is_compound(tmp) && (get_arity(tmp) == 1))
		tmp = bb_reattach_attv(q, tmp);

	CHECKED(tmp, prolog_unlock(q->pl); TPL_free(key2));

	// The import can move the heap, so fetch the args again.

	GET_FIRST_ARG(p1x,nonvar);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,any);
	GET_NEXT_ARG(p4,any);

	if (!unify(q, p2, p2_ctx, tmp, q->st.cur_ctx) || q->did_throw) {
		prolog_unlock(q->pl);
		TPL_free(key2);
		return false;
	}

	if (q->run_hook && is_var(p4)) {
		prolog_unlock(q->pl);
		TPL_free(key2);
		cell tmp2;
		make_atom(&tmp2, g_true_s);
		return unify(q, p4, p4_ctx, &tmp2, q->st.cur_ctx);
	}

	bool cyclic;
	cell *newval = bb_make_value(q, p3, p3_ctx, &cyclic);

	if (cyclic) {
		prolog_unlock(q->pl);
		TPL_free(key2);
		return throw_error(q, p3, p3_ctx, "representation_error", "cyclic_term");
	}

	CHECKED(newval, prolog_unlock(q->pl); TPL_free(key2));

	CHECKED(bb_store(m, tmpbuf1, key2, newval), prolog_unlock(q->pl); TPL_free(key2); unshare_cells(newval, newval->num_cells); TPL_free(newval));
	prolog_unlock(q->pl);
	return true;
}

static bool bif_sys_bb_is_live_1(query *q)
{
	GET_FIRST_CHARS(p1,nonvar);

	if (is_compound(p1) &&
		(!is_named(p1, g_colon_s) || (get_arity(p1) != 2)))
		return throw_error(q, p1, p1_ctx, "type_error", "callable");

	module *m;
	char tmpbuf[1024];

	if (is_compound(p1)) {
		// Both parts are deref'd, since a M:Key built from variables holds var cells here.

		cell *p1_m = p1 + 1;
		p1 = p1_m + p1_m->num_cells;
		pl_ctx pair_ctx = p1_ctx;
		p1_m = deref(q, p1_m, pair_ctx);
		p1 = deref(q, p1, pair_ctx);
		p1_ctx = q->latest_ctx;

		if (!is_atom(p1_m) || !is_smallint_or_atom(p1))
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		m = find_module_of(q->pl, p1_m);

		if (!m)
			return throw_error(q, p1_m, p1_ctx, "existence_error", "module");
	} else
		m = q->pl->global_bb ? q->pl->user_m : running_module(q);

	const uint32_t mid = m->id;

	if (!bb_make_key(q, tmpbuf, sizeof(tmpbuf), m->name, p1, true))
		return throw_error(q, p1, p1_ctx, "representation_error", "bb_key");

	const char *key = tmpbuf;
	cell *val;
	bool live = false;

	prolog_lock(q->pl);

	if (!is_module_gone(m, mid) && sl_get(m->keyval, key, (void*)&val))
		live = (val->flags & FLAG_LIVE) ? true : false;

	prolog_unlock(q->pl);
	return live;
}

// Global variables, SWI's b_setval/2 and nb_setval/2, belong to a thread,
// engine or task, as SWI gives each thread and engine its own; shared state
// goes on the blackboard. Only one query runs on a store at a time, so
// unlike the blackboard they need no lock. A key holds a stack: nb_setval
// replaces it with one entry, b_setval pushes one that backtracking pops,
// but only while it is still on top, which its id tells.

typedef struct {
	uint64_t id;
	cell *val;
} gvar;

static void gvar_free(const void *key, const void *val, const void *p)
{
	gvar *g = (gvar*)val;
	TPL_free((void*)key);
	unshare_cells(g->val, g->val->num_cells);
	TPL_free(g->val);
	TPL_free(g);
}

void gvar_store_destroy(gvar_store *s)
{
	sl_destroy(s->sl);
	s->sl = NULL;
	s->seq = 0;
}

void gvars_destroy(void *tp)
{
	thread *t = tp;
	gvar_store_destroy(&t->gvars);
}

void gvar_undo(void *sp, const char *key, uint64_t id)
{
	gvar_store *s = sp;
	gvar *g;

	if (s->sl && sl_get(s->sl, key, (void*)&g) && (g->id == id))
		sl_del(s->sl, key);
}

// The nearest engine or task owns the variables, and the subqueries under it share them; otherwise the thread does.

static gvar_store *gvar_home(query *q)
{
	for (query *e = q; e; e = e->parent) {
		if (e->is_engine || e->is_task)
			return &e->gvars;
	}

	return &get_self_query(q)->gvars;
}

// For the collector's roots, the value one of q's b_setval/2 or bb_b_put/2 undo items stands for, while it is still
// stored: only q's own, as another query's references name slots of its own global store. A blackboard entry is found,
// and fn runs, under the lock that keeps another thread from freeing it; one another query stored at the same address
// since would pass for q's, which takes two queries racing on one key.

void undo_item_value(query *q, const undo_item *u, void (*fn)(void *arg, cell *c), void *arg)
{
	if (u->is_gvar) {
		const gvar_store *s = u->tptr;
		sliter space, *it = s->sl ? sl_find_key(s->sl, u->key, &space) : NULL;
		gvar *g;

		while (sl_next_key(it, (void**)&g)) {
			if (g->id == u->gvar_id) {
				fn(arg, g->val);
				break;
			}
		}

		sl_done(it);
	} else if (u->is_bboard && u->tptr) {
		prolog_lock(q->pl);
		sliter space, *it = sl_find_key(u->m->keyval, u->key, &space);
		cell *v;

		while (sl_next_key(it, (void**)&v)) {
			if (v == u->tptr) {
				fn(arg, v);
				break;
			}
		}

		sl_done(it);
		prolog_unlock(q->pl);
	}
}

static bool gvar_key(query *q, cell *p1, pl_ctx p1_ctx)
{
	if (is_var(p1))
		return throw_error(q, p1, p1_ctx, "instantiation_error", "atom");

	if (!is_atom(p1))
		return throw_error(q, p1, p1_ctx, "type_error", "atom");

	return true;
}

static bool gvar_store_(query *q, const char *keystr, cell *p2, pl_ctx p2_ctx, bool backtrackable, bool *cyclic);
static bool gvar_put(query *q, const char *key, cell *p2, pl_ctx p2_ctx, bool backtrackable);

// '$gvar_put'(+Key, +'$bb'(Value), +Backtrackable)

static bool bif_sys_gvar_put_3(query *q)
{
	GET_FIRST_TEXT(p1,any);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,atom);

	bool ok = gvar_key(q, p1, p1_ctx);

	if (!ok || q->did_throw)		// a caught error comes back true
		return ok;

	return gvar_put(q, C_STR(q, p1), p2, p2_ctx, !CMP_STRING_TO_CSTR(q, p3, "true"));
}

// For C callers: Key's value here, as stored, or NULL if unset.

cell *gvar_peek(query *q, const char *key)
{
	gvar_store *s = gvar_home(q);
	gvar *g;

	if (!s->sl || !sl_get(s->sl, key, (void*)&g))
		return NULL;

	return g->val + 1;			// the V of '$bb'(V)
}

// b_setval/2 for C callers, who pass V rather than '$bb'(V), and raise the error if it's false, for no memory.

bool gvar_b_set(query *q, const char *key, cell *v, pl_ctx v_ctx)
{
	cell *tmp = alloc_heap(q, 1 + v->num_cells);

	if (!tmp)
		return false;

	make_struct(tmp, new_atom(q->pl, "$bb"), 1, v->num_cells);
	dup_cells_by_ref(tmp+1, v, v_ctx, v->num_cells);
	bool cyclic = false;
	return gvar_store_(q, key, tmp, q->st.cur_ctx, true, &cyclic);
}

// False if out of memory, or if cyclic, which only one not backtrackable can't be

static bool gvar_store_(query *q, const char *keystr, cell *p2, pl_ctx p2_ctx, bool backtrackable, bool *cyclic)
{
	gvar_store *s = gvar_home(q);

	if (!s->sl && !(s->sl = sl_create((void*)fake_strcmp, (void*)gvar_free, NULL)))
		return false;

	cell *val;

	if (backtrackable) {
		// As bb_b_put/2 stores it: sharing the term's variables, like SWI.

		cell *tmp = init_tmp_heap(q) ? clone_term_to_tmp(q, p2, p2_ctx) : NULL;
		pl_idx num_cells = tmp ? tmp->num_cells : 0;

		if (!tmp || !(val = TPL_malloc(sizeof(cell)*num_cells)))
			return false;

		dup_cells(val, tmp, num_cells);

		if (!unslice_cells(val, num_cells)) {
			unshare_cells(val, num_cells);
			TPL_free(val);
			return false;
		}

		val->flags |= FLAG_LIVE;
	} else {
		val = bb_make_value(q, p2, p2_ctx, cyclic);

		if (*cyclic || !val)
			return false;
	}

	gvar *g = TPL_malloc(sizeof(gvar));
	char *key = TPL_strdup(keystr);

	if (!g || !key) {
		TPL_free(g);
		TPL_free(key);
		unshare_cells(val, val->num_cells);
		TPL_free(val);
		return false;
	}

	g->id = ++s->seq;
	g->val = val;

	if (backtrackable) {
		if (!undo_gvar_on_backtrack(q, s, key, g->id)) {
			gvar_free(key, g, NULL);
			return false;
		}


		if (!sl_set(s->sl, key, g)) {			// on top of what it shadows
			gvar_free(key, g, NULL);
			return false;
		}

		pin_refs(q, val, val->num_cells, 0);
	} else {
		while (sl_del(s->sl, key))
			;

		if (!sl_app(s->sl, key, g)) {
			gvar_free(key, g, NULL);
			return false;
		}
	}

	return true;
}

static bool gvar_put(query *q, const char *key, cell *p2, pl_ctx p2_ctx, bool backtrackable)
{
	bool cyclic = false;

	if (gvar_store_(q, key, p2, p2_ctx, backtrackable, &cyclic))
		return true;

	return cyclic ? throw_error(q, p2, p2_ctx, "representation_error", "cyclic_term")
		: throw_error(q, p2, p2_ctx, "resource_error", "memory");
}

// '$gvar_get'(+Key, ?'$bb'(Value))

static bool bif_sys_gvar_get_2(query *q)
{
	GET_FIRST_TEXT(p1,any);

	bool ok = gvar_key(q, p1, p1_ctx);

	if (!ok || q->did_throw)		// a caught error comes back true
		return ok;

	gvar_store *s = gvar_home(q);
	gvar *g;

	if (!s->sl || !sl_get(s->sl, C_STR(q, p1), (void*)&g))
		return throw_error(q, p1, p1_ctx, "existence_error", "variable");

	bool live = g->val->flags & FLAG_LIVE;
	cell *tmp = bb_import(q, g->val);
	CHECKED(tmp);

	if (!live && is_compound(tmp) && (get_arity(tmp) == 1)) {
		tmp = bb_reattach_attv(q, tmp);
		CHECKED(tmp);
	}

	GET_FIRST_ARG(p1x,any);
	GET_NEXT_ARG(p2,any);
	return unify(q, p2, p2_ctx, tmp, q->st.cur_ctx);
}

// '$gvar_del'(+Key), nb_delete/1: drops whatever the key has stacked.

static bool bif_sys_gvar_del_1(query *q)
{
	GET_FIRST_TEXT(p1,any);

	bool ok = gvar_key(q, p1, p1_ctx);

	if (!ok || q->did_throw)		// a caught error comes back true
		return ok;

	gvar_store *s = gvar_home(q);

	if (s->sl) {
		while (sl_del(s->sl, C_STR(q, p1)))
			;
	}

	return true;
}

// '$gvar_keys'(-List): each key set here, once.

static bool bif_sys_gvar_keys_1(query *q)
{
	GET_FIRST_ARG(p1,var);
	gvar_store *s = gvar_home(q);
	CHECKED(init_tmp_heap(q));

	if (s->sl) {
		sliter space, *iter = sl_first(s->sl, &space);
		const char *prev = NULL;

		while (sl_next(iter, NULL)) {
			const char *key = sl_key(iter);

			if (prev && !strcmp(prev, key))
				continue;

			prev = key;
			cell tmp;
			make_atom(&tmp, new_atom(q->pl, key));
			CHECKED(tmp.val_off != ERR_IDX, sl_done(iter));
			append_list(q, &tmp);
		}

		sl_done(iter);
	}

	cell *l = end_list(q);
	CHECKED(l);
	return unify(q, p1, p1_ctx, l, q->st.cur_ctx);
}

builtins g_bboard_bifs[] =
{
	{"$bb_b_put", 2, bif_bb_b_put_2, ":atom,+term", false, false, BLAH},
	{"$bb_put", 2, bif_bb_put_2, ":atom,+term", false, false, BLAH},
	{"$bb_get", 2, bif_bb_get_2, ":atom,?term", false, false, BLAH},
	{"$bb_delete", 3, bif_sys_bb_delete_3, ":atom,?term,?atom", false, false, BLAH},
	{"$bb_update", 4, bif_sys_bb_update_4, ":atom,?term,+term,?atom", false, false, BLAH},
	{"$gvar_put", 3, bif_sys_gvar_put_3, "+atom,+term,+atom", false, false, BLAH},
	{"$gvar_get", 2, bif_sys_gvar_get_2, "+atom,?term", false, false, BLAH},
	{"$gvar_del", 1, bif_sys_gvar_del_1, "+atom", false, false, BLAH},
	{"$gvar_keys", 1, bif_sys_gvar_keys_1, "-list", false, false, BLAH},
	{"$bb_is_live", 1, bif_sys_bb_is_live_1, ":atom", false, false, BLAH},

	{0}
};
