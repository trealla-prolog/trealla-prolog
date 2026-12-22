#include <ctype.h>
#include <errno.h>
#include <stdlib.h>

#include "prolog.h"
#include "query.h"

struct heap_save {
	cell *heap;
	pl_idx size, hp;
};

size_t alloc_grow(query *q, void **addr, size_t elem_size, size_t min_elements, size_t max_elements)
{
	if (min_elements > max_elements)
		max_elements = min_elements;

	// Cap single allocations when memory limiting is enabled (8GB).
	// If only the optimistic max overshoots (e.g. check_slot's num*3/2),
	// clamp to the largest fitting size instead of failing when min fits.
	const uint64_t limit_bytes = 1024ULL * 1024ULL * 1024ULL * 8ULL;
	const size_t effective_limit = limit_bytes > SIZE_MAX ? SIZE_MAX : (size_t)limit_bytes;

	if (q->pl->limit && elem_size) {
		size_t capped = effective_limit / elem_size;

		if (max_elements > capped) {
			if (capped < min_elements) {
				q->oom = true;
				return 0;
			}

			max_elements = capped;
		}
	}

	size_t elements = max_elements;
	void *mem = NULL;

	do {
		mem = TPL_realloc(*addr, elem_size * elements);
		if (mem) break;
		elements = min_elements + (elements - min_elements) / 2;
	}
	 while (elements > min_elements);

	if (!mem) {
		q->oom = true;
		return 0;
	}

	*addr = mem;
	return elements;
}

cell *init_tmp_heap(query *q)
{
	if (!q->tmp_heap) {
		q->tmp_heap = TPL_malloc(q->tmph_size * sizeof(cell));
		if (!q->tmp_heap) return NULL;
	}

	q->tmphp = 0;
	return q->tmp_heap;
}

// The tmp heap is used for temporary allocations (a scratch-pad)
// for work in progress. As such it can survive a TPL_realloc() call.
// No need to incr refcnt on tmp heap cells.

cell *alloc_tmp(query *q, unsigned num_cells)
{
	pl_idx new_size = q->tmphp + num_cells;

	if (new_size >= q->tmph_size) {
		size_t elements = alloc_grow(q, (void**)&q->tmp_heap, sizeof(cell), new_size, new_size*5/4);
		if (!elements) return NULL;
		q->tmph_size = elements;
	}

	cell *c = q->tmp_heap + q->tmphp;
	q->tmphp = new_size;
	return c;
}

// A copy under q->noderef, of a queued solution, follows no ref. Each was unbound when the solution was queued, and
// what its slot holds now is not that variable's: backtracking may have taken the slot back, a later solution taken
// it again and bound it untrailed, or the collector renumbered it.

#define deep_copy(c) (!q->noderef)

// The slot a variable ultimately names, following the chain of refs the
// way deref() does.

static slot *ultimate_slot(const query *q, const cell *c, pl_ctx c_ctx)
{
	if (is_ref(c))
		c_ctx = c->val_ctx;

	const frame *f = GET_FRAME(c_ctx);
	slot *e = get_slot(q, f, c->var_num);

	while (is_var(&e->c)) {
		c_ctx = e->c.val_ctx;
		c = &e->c;

		if (is_ref(c))
			c_ctx = c->val_ctx;

		f = GET_FRAME(c_ctx);
		slot *e2 = get_slot(q, f, c->var_num);

		if (e == e2)
			break;

		e = e2;
	}

	return e;
}

// Whether a variable in the term being copied denotes the same thing as
// the variable copy_term/2 is replacing, so that a reference back to it
// becomes the target variable instead of a newly invented one.
//
// Comparing var_num and context is not enough, and neither is comparing
// slots. Given
//
//     cyclic(X) :- X = f(g(X,_),_).
//     wrap(X, Y) :- copy_term(X, Y).
//
// the back-reference inside the term names the slot of whoever built it
// (cyclic/1's X), while copy_term/2 is handed the term through another
// slot again (wrap/2's X), arguments being passed by value. All three
// name the same term, which is what makes the reference a cycle, so a
// bound variable is compared by the term it denotes. Getting this wrong
// left copy_term/2 with nothing to replace, and it then invented a
// variable for the back-reference: an acyclic unrolling of a cyclic
// term, with one variable too many (#1002).
//
// A term is a cell together with a context, and both halves have to
// match: activations of a recursive clause share its cells and are told
// apart only by their context.

static bool denotes_same(query *q, cell *c, pl_ctx c_ctx, const cell *from_val, pl_ctx from_val_ctx, const slot *from_e)
{
	if (!from_val)
		return ultimate_slot(q, c, c_ctx) == from_e;

	const pl_ctx save_latest_ctx = q->latest_ctx;
	const cell *val = deref(q, c, c_ctx);
	const pl_ctx val_ctx = q->latest_ctx;
	q->latest_ctx = save_latest_ctx;
	return (val == from_val) && (val_ctx == from_val_ctx);
}

// Whether a dereferenced argument is a reference back to the whole term
// being copied. Only the raw argument tells us: dereferencing it lands
// on the term itself, and it is the variable that named it which has to
// be kept, for copy_vars() to turn into the target variable. Descending
// instead copies one level of the cycle before catching it, so that each
// copy of a cyclic term came out larger than the last.
//
// The context matters as much as the cell: the arguments of a recursive
// clause's head are the same cells at every depth, and comparing cells
// alone takes the deeper one for the term the copy started from.
//
// Callers test the raw argument for being a variable first: that cell has
// just been read, whereas this walks off into the query.

static bool cycles_back(const query *q, const cell *c, pl_ctx c_ctx)
{
	return (q->clone_root && (c == q->clone_root) && (c_ctx == q->clone_root_ctx))
		|| (q->clone_outer && (c == q->clone_outer) && (c_ctx == q->clone_outer_ctx));
}

// A variable as a map key. Its frame and slot must not share bits, or two variables become one, as ctx*100+var_num
// once made a frame's hundredth variable the next frame's first. A 64-bit pointer holds the pair; a 32-bit one points at it.

const void *var_key(uint64_t *buf, pl_ctx ctx, unsigned var_num)
{
	*buf = ((uint64_t)ctx << 32) | var_num;
#if SIZE_MAX > UINT32_MAX
	return (const void*)(size_t)*buf;
#else
	return buf;
#endif
}

#if SIZE_MAX > UINT32_MAX
skiplist *var_map_create(void)
{
	return sl_create(NULL, NULL, NULL);
}

bool var_map_app(skiplist *m, const void *k, const void *v)
{
	return sl_app(m, k, v);
}
#else
static int var_key_cmp(const void *k1, const void *k2, const void *p, void *l)
{
	(void)p; (void)l;
	const uint64_t a = *(const uint64_t*)k1, b = *(const uint64_t*)k2;
	return a < b ? -1 : a > b ? 1 : 0;
}

static void var_key_del(void *k, void *v, const void *p)
{
	(void)v; (void)p;
	TPL_free(k);
}

skiplist *var_map_create(void)
{
	return sl_create(var_key_cmp, var_key_del, NULL);
}

bool var_map_app(skiplist *m, const void *k, const void *v)
{
	uint64_t *copy = TPL_malloc(sizeof(uint64_t));

	if (!copy)
		return false;

	*copy = *(const uint64_t*)k;

	if (sl_app(m, copy, v))
		return true;

	TPL_free(copy);
	return false;
}
#endif

static void record_clone_def(query *q, pl_ctx ctx, unsigned var_num, pl_idx tmp_offset);

// Note: convert vars to refs
// Note: doesn't increment ref counts

// clone_term_to_tmp_internal() walks a term with a stack of its own, as one can nest deeper than the C stack allows:
// a frame per compound or list not yet finished. 'e'/'save_vgen' belong to the argument slot that led to it, and are
// restored once it is done, where a recursive call would have returned.

enum { CLONE_ARGS, CLONE_HEAD, CLONE_TAIL, CLONE_END };	// a compound; a list at an element, back from one, or at its end

typedef struct {
	cell *p1, *save_p1;					// the next argument, or list cell; a list's first cell, to unmark its tails
	pl_ctx p1_ctx, save_p1_ctx;
	pl_idx save_idx;					// where its copy starts
	slot *e;
	uint32_t save_vgen, arity;
	uint8_t kind;
	bool any2;							// the list's tails marked a variable
} clone_frame;

#define CLONE_FRAMES 64

typedef struct { clone_frame *frames; unsigned depth, cap; cell *result; clone_frame local[CLONE_FRAMES]; } clone_walk;

static clone_frame *clone_push(clone_walk *w)
{
	if (w->depth == w->cap) {
		const bool local = w->frames == w->local;
		clone_frame *frames = local ? TPL_malloc(sizeof(clone_frame) * w->cap * 2) : TPL_realloc(w->frames, sizeof(clone_frame) * w->cap * 2);

		if (!frames)
			return NULL;

		if (local)
			memcpy(frames, w->local, sizeof(w->local));

		w->frames = frames;
		w->cap *= 2;
	}

	return &w->frames[w->depth++];
}

// One cell into the copy, a variable in it made a ref to its frame.

static inline cell *clone_cell(query *q, cell *p1, pl_ctx p1_ctx)
{
	cell *tmp = alloc_tmp(q, 1);
	if (!tmp) return NULL;
	copy_cells(tmp, p1, 1);

	if (is_var(p1))
		q->has_vars = true;

	if (is_var(tmp) && !is_ref(tmp) && !q->noderef) {
		tmp->flags |= FLAG_VAR_REF;
		tmp->val_ctx = p1_ctx;
	}

	return tmp;
}

// Cell p1 of the term into the copy. A compound's arguments, or a list's elements, are left to the walk.

static bool clone_visit(query *q, clone_walk *w, cell *p1, pl_ctx p1_ctx, slot *e, uint32_t save_vgen)
{
	pl_idx save_idx = tmp_heap_used(q);
	cell *tmp = clone_cell(q, p1, p1_ctx);
	if (!tmp) return false;

	if (!is_compound(p1)) {
		w->result = tmp;

		if (e)
			set_vgen(q, e, save_vgen);

		return true;
	}

	clone_frame *n = clone_push(w);
	if (!n) return false;
	*n = (clone_frame){.p1 = p1, .save_p1 = p1, .p1_ctx = p1_ctx, .save_p1_ctx = p1_ctx, .save_idx = save_idx, .e = e, .save_vgen = save_vgen, .kind = CLONE_HEAD};

	if (!is_iso_list(p1)) {
		n->kind = CLONE_ARGS;
		n->p1 = p1 + 1;
		n->arity = get_arity(p1);
	}

	return true;
}

// A term done: where a recursive call would have returned.

static void clone_done(query *q, clone_walk *w, const clone_frame *n)
{
	w->result = get_tmp_heap(q, n->save_idx);
	w->result->num_cells = tmp_heap_used(q) - n->save_idx;

	if (n->kind == CLONE_END) {
		// Each inner '.' was copied with its source's size, which is only the whole rest of the list when the
		// source was laid out in one piece: one whose tails were bound one by one, as maplist/3 makes, said 3,
		// and =.., assert and the rest that skip by size cut the copy short.

		fix_list(w->result);
	}

	if (!q->has_vars)
		w->result->flags |= FLAG_INTERNED_GROUND;

	slot *e = n->e;
	uint32_t save_vgen = n->save_vgen;
	w->depth--;

	if (e)
		set_vgen(q, e, save_vgen);
}

static cell *clone_term_to_tmp_internal(query *q, cell *p1, pl_ctx p1_ctx)
{
	const bool record = q->record_clone_defs;
	clone_walk w;
	w.frames = w.local;
	w.depth = 0;
	w.cap = CLONE_FRAMES;
	w.result = NULL;
	bool ok = clone_visit(q, &w, p1, p1_ctx, NULL, 0);

	while (ok && w.depth) {
		clone_frame *n = &w.frames[w.depth - 1];
		slot *e = NULL;
		uint32_t save_vgen = 0;
		int both = 0;

		if ((n->kind == CLONE_ARGS) && !n->arity) {
			clone_done(q, &w, n);
		} else if (n->kind == CLONE_ARGS) {
			n->arity--;
			cell *c = n->p1;
			pl_ctx c_ctx = n->p1_ctx;
			bool any = false;
			if (deep_copy(c)) DEREF_CHECKED(any, both, save_vgen, e, c, c_ctx, q->vgen);
			if (both) q->cycle_error = q->cycle_dropped = true;

			if (is_var(n->p1) && cycles_back(q, c, c_ctx)) {
				c = n->p1;
				c_ctx = n->p1_ctx;
				q->cycle_error = true;
			}

			// As for a list tail: a cycle may close on an argument's slot as well as on the whole term.

			if (record && e && is_compound(c))
				record_clone_def(q, is_ref(n->p1) ? n->p1->val_ctx : n->p1_ctx, n->p1->var_num, tmp_heap_used(q));

			n->p1 += n->p1->num_cells;
			ok = clone_visit(q, &w, c, c_ctx, e, save_vgen);
		} else if (n->kind != CLONE_END) {
			// A list's elements in turn, staying here while they are not compound, as most are not. Its place is kept in
			// locals meanwhile, and written back to the frame only to leave.

			cell *l = n->p1;
			pl_ctx l_ctx = n->p1_ctx;
			bool any2 = n->any2, head = n->kind == CLONE_HEAD;

			for (;;) {
				if (head) {
					cell *h = l + 1;
					pl_ctx h_ctx = l_ctx;
					bool any1 = false;
					e = NULL;
					save_vgen = 0;
					both = 0;
					if (deep_copy(h)) DEREF_CHECKED(any1, both, save_vgen, e, h, h_ctx, q->vgen);
					if (both) q->cycle_error = q->cycle_dropped = true;

					if (is_var(l + 1) && cycles_back(q, h, h_ctx)) {
						h = l + 1;
						h_ctx = l_ctx;
						q->cycle_error = true;
					}

					if (record && e && is_compound(h))
						record_clone_def(q, is_ref(l + 1) ? l[1].val_ctx : l_ctx, l[1].var_num, tmp_heap_used(q));

					if (is_compound(h)) {
						n->p1 = l;
						n->p1_ctx = l_ctx;
						n->any2 = any2;
						n->kind = CLONE_TAIL;
						ok = clone_visit(q, &w, h, h_ctx, e, save_vgen);
						break;
					}

					if (!(ok = clone_cell(q, h, h_ctx) != NULL))
						break;

					if (e)
						set_vgen(q, e, save_vgen);
				}

				head = true;
				cell *p = l + 1;
				p += p->num_cells;
				cell *t = p;
				pl_ctx t_ctx = l_ctx;

				if (is_var(t) && (t->var_num == q->dump_var_num) && (t_ctx == q->dump_var_ctx)) {
					q->cycle_error = true;
					n->any2 = any2;
					n->kind = CLONE_END;
					ok = clone_visit(q, &w, t, t_ctx, NULL, 0);
					break;
				}

				bool t_was_var = is_var(t);
				unsigned t_var_num = t_was_var ? t->var_num : 0;
				pl_ctx t_owning_ctx = t_was_var ? (is_ref(t) ? t->val_ctx : t_ctx) : 0;
				both = 0;
				if (deep_copy(t)) DEREF_CHECKED(any2, both, save_vgen, e, t, t_ctx, q->vgen);

				// Slot is about to be flattened in for the first time: remember
				// where, so a later back-edge to it (issue #1121) has something
				// to bind to instead of coming out dangling.
				if (record && t_was_var && !both && is_compound(t))
					record_clone_def(q, t_owning_ctx, t_var_num, tmp_heap_used(q));

				if (both)
					q->cycle_error = q->cycle_dropped = true;

				if (is_var(p) && cycles_back(q, t, t_ctx)) {
					t = p;
					t_ctx = l_ctx;
					q->cycle_error = true;
				}

				if (is_iso_list(t)) {
					cell *tmp = alloc_tmp(q, 1);

					if (!(ok = tmp != NULL))
						break;

					copy_cells(tmp, t, 1);
					l = t;
					l_ctx = t_ctx;
					continue;
				}

				n->any2 = any2;
				n->kind = CLONE_END;
				ok = clone_visit(q, &w, t, t_ctx, NULL, 0);
				break;
			}
		} else {
			if (n->any2) {
				cell *p = n->save_p1;
				pl_ctx p_ctx = n->save_p1_ctx;

				while (is_iso_list(p) && !q->cycle_error) {
					p = p + 1; p += p->num_cells;
					cell *c = p;
					pl_ctx c_ctx = p_ctx;
					RESTORE_VAR(c, c_ctx, p, p_ctx, q->vgen);
				}
			}

			clone_done(q, &w, n);
		}
	}

	if (w.frames != w.local)
		TPL_free(w.frames);

	return ok ? w.result : NULL;
}

// A slice points into a stream's mmap, which goes when the query does, so a
// term that is to outlive the query - asserted, put on the blackboard, tabled,
// sent to a task - is given bytes of its own on the way in. An owned string is
// measured in 32 bits, so one too large to have an owned form is refused here
// rather than quietly cut down to one: checked first, so a refusal leaves the
// cells as they were.

bool unslice_cells(cell *c, pl_idx num_cells)
{
	cell *p = c;

	for (pl_idx i = 0; i < num_cells; i++, p++) {
		if (is_slice(p) && (p->str_len > UINT32_MAX))
			return false;
	}

	for (pl_idx i = 0; i < num_cells; i++, c++) {
		if (!is_slice(c))
			continue;

		cell tmp;
		unsigned arity = get_arity(c);

		if (is_string(c))
			make_stringn(&tmp, c->val_str, c->str_len);
		else
			make_cstringn(&tmp, c->val_str, c->str_len);

		tmp.flags |= c->flags & (FLAG_CSTR_CODES | FLAG_CSTR_BYTES);
		tmp.num_cells = c->num_cells;
		set_arity(&tmp, arity);
		*c = tmp;
	}

	return true;
}

cell *clone_term_to_tmp(query *q, cell *p1, pl_ctx p1_ctx)
{
	q->cycle_dropped = false;
	if (++q->vgen == 0) q->vgen = 1;
	q->has_vars = false;
	cell *rec = clone_term_to_tmp_internal(q, p1, p1_ctx);
	if (!rec) return NULL;
	return rec;
}

cell *append_to_tmp(query *q, cell *p1, pl_ctx p1_ctx)
{
	cell *tmp = alloc_tmp(q, p1->num_cells);
	if (!tmp) return NULL;
	copy_cells_by_ref(tmp, p1, p1_ctx, p1->num_cells);
	return tmp;
}

// A close_cycles copy's second pass only (see internal.h): first-write-wins, so a slot keeps
// the offset of its own definition rather than some later revisit of it.

static void record_clone_def(query *q, pl_ctx ctx, unsigned var_num, pl_idx tmp_offset)
{
	uint64_t buf;
	const void *k = var_key(&buf, ctx, var_num), *v;

	if (q->clone_defs && sl_get(q->clone_defs, k, &v))
		return;

	if (!q->clone_defs)
		q->clone_defs = var_map_create();

	var_map_app(q->clone_defs, k, (void*)(size_t)tmp_offset);
}

static int accum_slot(query *q, pl_ctx ctx, unsigned var_num, unsigned new_var_num)
{
	uint64_t buf;
	const void *k = var_key(&buf, ctx, var_num), *vnbr;

	if (q->vars && sl_get(q->vars, k, &vnbr))
		return (unsigned)(size_t)vnbr;

	if (!q->vars)
		q->vars = var_map_create();

	var_map_app(q->vars, k, (void*)(size_t)new_var_num);
	return -1;
}

static bool copy_vars(query *q, cell *c, bool copy_attrs, cell *from, pl_ctx from_ctx, cell *to, pl_ctx to_ctx)
{
	unsigned num_cells = c->num_cells;
	unsigned cnt = 0;
	const slot *from_e = NULL;			// the slot 'from' names
	cell *from_val = NULL;				// the term it denotes, if bound
	pl_ctx from_val_ctx = 0;

	if (from) {
		const pl_ctx save_latest_ctx = q->latest_ctx;
		from_val = deref(q, from, from_ctx);
		from_val_ctx = q->latest_ctx;
		q->latest_ctx = save_latest_ctx;
		from_e = ultimate_slot(q, from, from_ctx);

		if (is_var(from_val))
			from_val = NULL;
	}

	for (unsigned i = 0; i < num_cells; i++, c++) {
		if (!is_ref(c))
			continue;

		if (from && denotes_same(q, c, c->val_ctx, from_val, from_val_ctx, from_e)) {
			c->var_num = to->var_num;
			c->val_ctx = to_ctx;

			// The source variable's attributes go to the target, their own references to it included.

			if (copy_attrs && !c->tmp_attrs) {
				cell *attrs = from_e->c.val_attrs;

				if (attrs) {
					cell *save_tmp_heap = q->tmp_heap;
					pl_idx save_tmp_hp = q->tmphp;
					pl_idx save_tmph_size = q->tmph_size;
					q->tmp_heap = NULL;
					c->tmp_attrs = copy_term_to_heap_with_replacement(q, attrs, q->st.cur_ctx, false, from, from_ctx, to, to_ctx);
					TPL_free(q->tmp_heap);
					q->tmp_heap = save_tmp_heap;
					q->tmphp = save_tmp_hp;
					q->tmph_size = save_tmph_size;
					CHECKED(c->tmp_attrs);
				}
			}
		} else {
			const frame *f = GET_FRAME(c->val_ctx);
			// NB. The key is pure arithmetic (no deref), so it is safe
			// even when c->val_ctx names a long-dead frame, as happens
			// when rebasing an imported (detached) term image. Only
			// consult the slot itself when attributes are wanted:
			// dereferencing a dead frame's slot is undefined.
			cell *attrs = NULL;

			if (copy_attrs) {
				const slot *e = get_slot(q, f, c->var_num);
				attrs = c->tmp_attrs ? c->tmp_attrs : e->c.val_attrs;
			}
			int var_num;

			if ((var_num = accum_slot(q, c->val_ctx, c->var_num, q->varno)) == -1) {
				var_num = q->varno++;
				cnt++;

				if (create_vars(q, 1) < 0)
					return false;
			}

			if (!q->tab_idx) {
				q->tab0_varno = var_num;
				q->tab_idx++;
			}

			c->var_num = var_num;
			c->val_ctx = q->st.cur_ctx;

			if (copy_attrs && attrs) {
				cell *save_tmp_heap = q->tmp_heap;
				pl_idx save_tmp_hp = q->tmphp;
				pl_idx save_tmph_size = q->tmph_size;
				q->tmp_heap = NULL;

				if (!c->tmp_attrs) {
					c->tmp_attrs =
						from ?copy_term_to_heap_with_replacement(q, attrs, q->st.cur_ctx, false, from, from_ctx, to, to_ctx)
						:copy_term_to_heap(q, attrs, q->st.cur_ctx, false);
				}

				TPL_free(q->tmp_heap);
				q->tmp_heap = save_tmp_heap;
				q->tmphp = save_tmp_hp;
				q->tmph_size = save_tmph_size;
				CHECKED(c->tmp_attrs);
			}
		}
	}

	return true;
}

// rebase_term() for a copy no frame holds, as a ball's image: its vars numbered from 0 in order of first occurrence and
// made plain, with no slots made for them. UINT_MAX if out of memory.

unsigned rebase_detached(cell *c)
{
	skiplist *vars = NULL;
	unsigned n = 0;
	cell *p = c;

	for (pl_idx i = 0; i < c->num_cells; i++, p++) {
		if (!is_var(p))
			continue;

		uint64_t buf;
		const void *k = var_key(&buf, is_ref(p) ? p->val_ctx : 0, p->var_num), *v;
		unsigned var_num;

		if (vars && sl_get(vars, k, &v)) {
			var_num = (unsigned)(size_t)v;
		} else {
			var_num = n++;

			if (!vars && !(vars = var_map_create()))
				return UINT_MAX;

			if (!var_map_app(vars, k, (void*)(size_t)var_num)) {
				sl_destroy(vars);
				return UINT_MAX;
			}
		}

		p->var_num = var_num;
		p->val_ctx = 0;
		p->flags &= ~FLAG_VAR_REF;
	}

	if (vars)
		sl_destroy(vars);

	return n;
}

// A cyclic term as an image, which has no slots to keep a cycle: '$cycles'(V0,T0,V1,T1,...), T0 the term's own cells and
// the other Ti what its variables were bound to, each once, with Vj written for every variable bound to Tj. So a shared
// subterm stays shared, and a term copied over and over, as a ball rethrown is, doesn't grow. NULL if out of memory.

typedef struct { cell *c; pl_ctx c_ctx; } cycle_part;
typedef struct { cycle_part *parts; size_t cnt, size; } cycle_parts;

static int cycle_part_cmp(const void *k1, const void *k2, const void *p, void *l)
{
	(void)l;
	const cycle_part *a = ((const cycle_parts*)p)->parts + (size_t)k1, *b = ((const cycle_parts*)p)->parts + (size_t)k2;
	return a->c != b->c ? (a->c < b->c ? -1 : 1) : a->c_ctx < b->c_ctx ? -1 : a->c_ctx > b->c_ctx;
}

// The part c is, a new one if it hasn't been met. False if out of memory.

static bool cycle_part_of(cycle_parts *l, skiplist *seen, cell *c, pl_ctx c_ctx, size_t *n)
{
	if (l->cnt == l->size) {
		cycle_part *parts = TPL_realloc(l->parts, sizeof(cycle_part) * (l->size ? l->size*2 : 16));
		if (!parts) return false;
		l->parts = parts;
		l->size = l->size ? l->size*2 : 16;
	}

	const void *v;
	l->parts[*n = l->cnt] = (cycle_part){.c = c, .c_ctx = c_ctx};		// the key looked up is its place

	if (sl_get(seen, (void*)*n, &v)) {
		*n = (size_t)v;
		return true;
	}

	l->cnt++;
	return sl_app(seen, (void*)*n, (void*)*n);
}

cell *detach_cyclic_term(query *q, cell *c, pl_ctx c_ctx)
{
	cycle_parts l = {0};
	skiplist *seen = sl_create(cycle_part_cmp, NULL, &l);
	size_t used = 1, size = 0, n;
	cell *img = NULL;
	c = deref(q, c, c_ctx);
	bool ok = seen && cycle_part_of(&l, seen, c, q->latest_ctx, &n);

	for (size_t i = 0; ok && (i < l.cnt); i++) {
		const cycle_part t = l.parts[i];

		if ((used + 1 + t.c->num_cells) > size) {
			size = (used + 1 + t.c->num_cells) * 2;
			cell *grown = size <= UINT32_MAX ? TPL_realloc(img, sizeof(cell) * size) : NULL;
			if (!(ok = grown != NULL)) break;
			img = grown;
		}

		make_ref(img + used++, i, UINT32_MAX);			// no frame's, so none of the term's own variables

		for (pl_idx j = 0; ok && (j < t.c->num_cells); j++) {
			cell *v = deref(q, t.c + j, t.c_ctx), *dst = img + used++;
			const pl_ctx v_ctx = q->latest_ctx;

			if (is_var(t.c + j) && is_compound(v)) {
				ok = cycle_part_of(&l, seen, v, v_ctx, &n);
				make_ref(dst, n, UINT32_MAX);
				continue;
			}

			*dst = *v;

			if (is_var(v) && !is_ref(v)) {
				dst->flags |= FLAG_VAR_REF;
				dst->val_ctx = v_ctx;
			}
		}
	}

	if (seen) sl_destroy(seen);
	TPL_free(l.parts);

	if (ok) {
		make_struct(img, g_sys_cycles_s, l.cnt*2, used-1);
		img->flags = FLAG_INTERNED_CYCLES;
		ok = rebase_detached(img) != UINT_MAX;
	}

	if (!ok) {
		TPL_free(img);
		return NULL;
	}

	share_cells(img, used);

	if (!unslice_cells(img, used)) {
		free_detached_term(img);
		return NULL;
	}

	return img;
}

// The term a rebased heap copy of an image stands for: itself, or if detach_cyclic_term() made it, T0 with each Vj now
// Tj, bound directly so the occurs check can't refuse it.

cell *join_cycles(query *q, cell *c)
{
	if (!is_interned(c) || !(c->flags & FLAG_INTERNED_CYCLES))
		return c;

	for (cell *v = c + 1, *end = c + c->num_cells; v < end; v += 1 + v[1].num_cells) {
		slot *e = get_slot(q, GET_CURR_FRAME(), v->var_num);
		make_indirect(&e->c, v+1, q->st.cur_ctx);

		if (!add_trail(q, q->st.cur_ctx, v->var_num, NULL))
			return NULL;
	}

	return c + 2;
}

unsigned rebase_term(query *q, cell *c, unsigned start_nbr, bool copy_attrs)
{
	q->vars = NULL;
	q->varno = start_nbr;
	q->tab_idx = 0;

	if (!copy_vars(q, c, copy_attrs, NULL, 0, NULL, 0)) {
		if (q->vars)
			sl_destroy(q->vars);

		q->vars = NULL;
		return q->varno;
	}

	if (q->vars) {
		sl_destroy(q->vars);
		q->vars = NULL;
	}

	// Turn refs back into vars to recontextualize

	cell *tmp = c;

	for (unsigned i = 0; i < c->num_cells; i++, tmp++) {
		if (!is_ref(tmp))
			continue;

		tmp->flags &= ~FLAG_VAR_REF;
	}

	return q->varno;
}

static cell *copy_term_to_tmp_with_replacement(query *q, cell *p1, pl_ctx p1_ctx, bool copy_attrs, cell *from, pl_ctx from_ctx, cell *to, pl_ctx to_ctx)
{
	cell *c = p1;
	pl_ctx c_ctx = p1_ctx;

	if (deep_copy(p1)) {
		c = deref(q, p1, p1_ctx);
		c_ctx = q->latest_ctx;
	}

	// Have the walk stop at references back to the whole term, but only
	// when there is a target variable for such a reference to become:
	// without one it has to be a newly invented variable wherever the
	// cycle is caught, and catching it later at least keeps a level of
	// the structure.

	cell *save_root = q->clone_root;
	pl_ctx save_root_ctx = q->clone_root_ctx;
	q->clone_root = (from && to && is_compound(c)) ? c : NULL;
	q->clone_root_ctx = c_ctx;
	pl_idx save_tmphp = tmp_heap_used(q);
	cell *tmp = clone_term_to_tmp(q, c, c_ctx);

	// Closing a cycle below the root needs where each slot's value was copied to, a map entry per bound variable,
	// so it is recorded only on a second pass, once the first has had to cut a cycle.

	if (tmp && q->close_cycles && q->cycle_dropped) {
		q->tmphp = save_tmphp;
		q->record_clone_defs = true;
		tmp = clone_term_to_tmp(q, c, c_ctx);
		q->record_clone_defs = false;
	}

	q->clone_root = save_root;
	q->clone_root_ctx = save_root_ctx;

	if (!tmp)
		return NULL;

	bool created = false;

	if (!q->vars) {
		created = true;
		const frame *f = GET_CURR_FRAME();
		q->varno = f->actual_slots;
		q->tab_idx = 0;
	}

	bool ok = copy_vars(q, tmp, copy_attrs, from, from_ctx, to, to_ctx);

	// close_cycles needs q->vars alive a bit longer, to resolve interior
	// back-edges once the heap copy exists - see close_clone_cycles().

	if (created && !q->close_cycles) {
		if (q->vars)
			sl_destroy(q->vars);

		q->vars = NULL;
	}

	c = tmp;

	for (pl_idx i = 0; i < tmp->num_cells; i++, c++) {
		if (is_var(c) && copy_attrs && c->tmp_attrs) {
			const frame *f = GET_FRAME(c->val_ctx);
			slot *e = get_slot(q, f, c->var_num);
			cell *attrs = c->tmp_attrs;
			c->tmp_attrs = NULL;

			// A target older than this frame outlives its heap, gone on return or a tail call: copy as put_atts/2

			if (c->val_ctx != q->st.cur_ctx) {
				cell *l = TPL_malloc(sizeof(cell)*attrs->num_cells);
				if (!l) return NULL;
				dup_cells(l, attrs, attrs->num_cells);

				if (!undo_on_backtrack(q, l, UNDO_CELLS)) {
					unshare_cells(l, l->num_cells);
					TPL_free(l);
					return NULL;
				}

				pin_refs(q, l, l->num_cells, c->val_ctx+1);
				attrs = l;
			}

			if (!add_trail(q, c->val_ctx, c->var_num, e->c.val_attrs))
				return NULL;

			e->c.val_attrs = attrs;
			q->attrs_used = true;
		}
	}

	return ok ? tmp : NULL;
}

cell *copy_term_to_tmp(query *q, cell *p1, pl_ctx p1_ctx, bool copy_attrs)
{
	q->has_vars = false;
	return copy_term_to_tmp_with_replacement(q, p1, p1_ctx, copy_attrs, NULL, 0, NULL, 0);
}

static void free_page(page *a)
{
	TPL_free(a->cells);
	TPL_free(a);
}

void drop_spare_page(query *q)
{
	if (q->spare_page) free_page(q->spare_page);
	q->spare_page = NULL;
}

void drop_spare_gpage(query *q)
{
	if (q->spare_gpage) free_page(q->spare_gpage);
	q->spare_gpage = NULL;
}

// A page of at least n cells, the spare if it is that big: pages double, so a loop that trims each new one would
// otherwise zero a page as big as the heap per pass. A spare's idx counts the cells it used, zeroed here.

static page *take_page(page **spare, bool *taken, unsigned n)
{
	page *a = *spare;
	*spare = NULL;

	if (a && (a->page_size >= n)) {
		memset(a->cells, 0, sizeof(cell)*a->idx);
		*taken = true;
		return a;
	}

	if (a) free_page(a);
	a = TPL_calloc(1, sizeof(page));
	if (!a) return NULL;
	a->cells = TPL_calloc(a->page_size=n, sizeof(cell));
	if (!a->cells) { TPL_free(a); return NULL; }
	return a;
}

// The oldest page a trim let go, its cells unshared, is the size asked for next unless a big request made it bigger.

static void keep_page(page **spare, page *keep, size_t next_size)
{
	if (keep->page_size <= next_size) {
		if (*spare) free_page(*spare);
		*spare = keep;
	} else
		free_page(keep);
}

cell *alloc_heap(query *q, unsigned num_cells)
{
	size_t page_size = q->heap_pages ? q->heap_pages->page_size*2 : q->heap_size;

	if (!q->heap_pages || ((q->st.hp + num_cells) >= q->heap_pages->page_size))  {
		page *a = take_page(&q->spare_page, &q->spare_taken, MAX_OF(page_size, num_cells));
		if (!a) return NULL;
		a->next = q->heap_pages;
		a->idx = 0;
		a->num = q->st.hp_num++;
		a->base = a->next ? a->next->base + a->next->idx : 0;
		q->heap_pages = a;
		q->st.hp = 0;
		check_stack_limit(q);
	}

	cell *c = q->heap_pages->cells + q->st.hp;
	q->st.hp += num_cells;
	q->heap_pages->idx = q->st.hp;

	if ((q->heap_pages->base + q->st.hp) > q->hw_heap)
		q->hw_heap = q->heap_pages->base + q->st.hp;

	return c;
}

// A mark's hp_num is one past the num of the page it was taken on, as alloc_heap() numbers a page before counting it.

void trim_heap(query *q)
{
	page *keep = NULL;

	for (page *a = q->heap_pages; a;) {
		if (a->num < q->st.hp_num)
			break;

		cell *c = a->cells;

		for (pl_idx i = 0; i < a->idx; i++, c++)
			unshare_cell(c);

		page *save = a;
		q->heap_pages = a = a->next;

		if (keep) free_page(keep);
		keep = save;
	}

	if (keep)
		keep_page(&q->spare_page, keep, q->heap_pages ? q->heap_pages->page_size*2 : q->heap_size);

	if (!q->heap_pages)
		return;

	while (q->heap_pages->idx > q->st.hp) {
		cell *c = q->heap_pages->cells + --q->heap_pages->idx;
		unshare_cell(c);
		c->tag = TAG_EMPTY;
		c->val_attrs = NULL;
	}
}

// Would trim_heap() back to frame f's heap mark take c? Reusing f for a tail call does that.

bool is_heap_since(const query *q, const frame *f, const cell *c)
{
	const page *a = q->heap_pages;

	for (; a && (a->num >= f->hp_num); a = a->next) {
		if ((c >= a->cells) && (c < (a->cells + a->idx)))
			return true;
	}

	return a && (c >= (a->cells + f->hp)) && (c < (a->cells + a->idx));
}

// Is c anywhere in the heap's pages? A term that isn't, such as a clause's own, no trim can take.

// The global heap, where a term escaping its frame is copied (docs/DESIGN-global-vars.md). No frame's return winds it
// back, only backtracking, to the mark its choicepoint saved. Pages as the heap's, so positions compare the same way.

cell *alloc_gheap(query *q, unsigned num_cells)
{
	size_t page_size = q->gheap_pages ? q->gheap_pages->page_size*2 : q->heap_size;

	if (!q->gheap_pages || ((q->st.ghp + num_cells) >= q->gheap_pages->page_size)) {
		page *a = take_page(&q->spare_gpage, &q->spare_gtaken, MAX_OF(page_size, num_cells));
		if (!a) return NULL;
		a->next = q->gheap_pages;
		a->idx = 0;
		a->num = q->st.ghp_num++;
		a->base = a->next ? a->next->base + a->next->idx : 0;
		q->gheap_pages = a;
		q->st.ghp = 0;
		check_stack_limit(q);
	}

	cell *c = q->gheap_pages->cells + q->st.ghp;
	q->st.ghp += num_cells;
	q->gheap_pages->idx = q->st.ghp;

	if (__atomic_load_n(&q->pl->gc, __ATOMIC_RELAXED) && ((q->gc_alloc += num_cells) >= q->gc_trigger))
		q->gc_due = q->goal_trap = true;

	return c;
}

// As trim_heap(): a mark's ghp_num is one past the num of the page it was taken on.

void trim_gheap(query *q)
{
	page *keep = NULL;

	for (page *a = q->gheap_pages; a;) {
		if (a->num < q->st.ghp_num)
			break;

		cell *c = a->cells;

		for (pl_idx i = 0; i < a->idx; i++, c++)
			unshare_cell(c);

		page *save = a;
		q->gheap_pages = a = a->next;

		if (keep) free_page(keep);
		keep = save;
	}

	if (keep)
		keep_page(&q->spare_gpage, keep, q->gheap_pages ? q->gheap_pages->page_size*2 : q->heap_size);

	if (!q->gheap_pages)
		return;

	while (q->gheap_pages->idx > q->st.ghp) {
		cell *c = q->gheap_pages->cells + --q->gheap_pages->idx;
		unshare_cell(c);
		c->tag = TAG_EMPTY;
		c->val_attrs = NULL;
	}
}

// Is c in the global heap: a copy nothing in any frame's reach of it can be recovered?

bool is_kept(const query *q, const cell *c)
{
	for (const page *a = q->gheap_pages; a; a = a->next) {
		if ((c >= a->cells) && (c < (a->cells + a->page_size)))
			return true;
	}

	return false;
}

bool is_on_heap(const query *q, const cell *c)
{
	for (const page *a = q->heap_pages; a; a = a->next) {
		if ((c >= a->cells) && (c < (a->cells + a->page_size)))
			return true;
	}

	return false;
}

// Cleans up q->clone_defs/q->vars when a close_cycles copy bails out
// (e.g. OOM) before close_clone_cycles() gets to run them.

void abandon_clone_cycles(query *q)
{
	if (q->clone_defs) {
		sl_destroy(q->clone_defs);
		q->clone_defs = NULL;
	}

	if (q->vars) {
		sl_destroy(q->vars);
		q->vars = NULL;
	}
}

// close_cycles only: bind each fresh var created for an interior back-edge
// (record_clone_def) to where its slot's value landed in the heap copy.

static void close_clone_cycles(query *q, cell *tmp2)
{
	if (!q->close_cycles)
		return;

	if (q->clone_defs) {
		sliter *iter = sl_first(q->clone_defs);
		void *offset_v;

		while (sl_next(iter, &offset_v)) {
			const void *var_v;

			if (!q->vars || !sl_get(q->vars, sl_key(iter), &var_v))
				continue;

			unsigned var_num = (unsigned)(size_t)var_v;
			const frame *f = GET_FRAME(q->st.cur_ctx);
			slot *e = get_slot(q, f, var_num);
			make_indirect(&e->c, tmp2 + (pl_idx)(size_t)offset_v, q->st.cur_ctx);
			add_trail(q, q->st.cur_ctx, var_num, NULL);
		}

		// Every other sl_first() in the tree is paired with sl_done() to
		// return the iterator to the skiplist's pool; this was the one
		// site that dropped it instead, leaking sizeof(sliter) on every
		// copy_term/2 (etc.) of a term with an interior cycle.
		sl_done(iter);
		sl_destroy(q->clone_defs);
		q->clone_defs = NULL;
	}

	if (q->vars) {
		sl_destroy(q->vars);
		q->vars = NULL;
	}
}

// A queued answer copied again because its first copy cut a cycle, this time recording where each slot's value went.
// Each cut is then a variable naming a recorded slot: it becomes a placeholder atom, which no drain dereferences, and
// a qcycle in b. NULL if out of memory; *cut if a variable names a bound slot never copied, so it stays cut.

cell *clone_cyclic_for_queue(query *q, cell *p1, pl_ctx p1_ctx, qbuf *b, bool *cut)
{
	*cut = false;
	const pl_idx placeholder = new_atom(q->pl, "$cycle");

	if ((placeholder == ERR_IDX) || !init_tmp_heap(q))
		return NULL;

	q->record_clone_defs = true;
	cell *tmp = clone_term_to_tmp(q, p1, p1_ctx);
	q->record_clone_defs = false;
	cell *c = tmp;

	for (pl_idx i = 0; tmp && (i < tmp->num_cells); i++, c++) {
		if (!is_var(c))
			continue;

		uint64_t buf;
		const void *def;

		if (!q->clone_defs || !sl_get(q->clone_defs, var_key(&buf, c->val_ctx, c->var_num), &def)) {
			if (is_compound(deref(q, c, c->val_ctx)))
				*cut = true;

			continue;
		}

		if (b->cycles_cnt == b->cycles_size) {
			pl_idx n = b->cycles_size ? b->cycles_size * 2 : 4;
			qcycle *cycles = TPL_realloc(b->cycles, sizeof(qcycle)*n);

			if (!cycles) {
				tmp = NULL;
				break;
			}

			b->cycles = cycles;
			b->cycles_size = n;
		}

		b->cycles[b->cycles_cnt++] = (qcycle){ .soln = b->qcnt, .at = i, .def = (pl_idx)(size_t)def };
		make_atom(c, placeholder);
	}

	if (q->clone_defs) {
		sl_destroy(q->clone_defs);
		q->clone_defs = NULL;
	}

	return tmp;
}

// Rejoins the cycles clone_cyclic_for_queue() cut, in l, the list its queue's answers were drained into: each
// placeholder becomes a new variable bound to the subterm it named, bound directly so the occurs check cannot refuse it.

bool close_queued_cycles(query *q, const qcycle *cycles, pl_idx cnt, cell *l)
{
	pl_idx i = 0;

	for (pl_idx soln = 0; (i < cnt) && is_iso_list(l); soln++) {
		cell *h = l + 1;

		for (; (i < cnt) && (cycles[i].soln == soln); i++) {
			int var_num = create_vars(q, 1);

			if (var_num < 0)
				return false;

			slot *e = get_slot(q, GET_CURR_FRAME(), var_num);
			make_indirect(&e->c, h + cycles[i].def, q->st.cur_ctx);
			make_ref(h + cycles[i].at, var_num, q->st.cur_ctx);

			// Copied holding an atom, the compounds around it were marked ground: is_cyclic_term() would stop at them.

			for (pl_idx j = 0; j < cycles[i].at; j++) {
				if (is_compound(h + j) && (j + h[j].num_cells > cycles[i].at))
					h[j].flags &= ~FLAG_INTERNED_GROUND;
			}

			if (!add_trail(q, q->st.cur_ctx, var_num, NULL))
				return false;
		}

		l = h + h->num_cells;
	}

	return true;
}

cell *clone_term_to_heap(query *q, cell *p1, pl_ctx p1_ctx)
{
	if (!init_tmp_heap(q))
		return NULL;

	q->has_vars = false;
	p1 = clone_term_to_tmp(q, p1, p1_ctx);
	if (!p1) return p1;
	cell *tmp = alloc_heap(q, p1->num_cells);
	if (!tmp) return NULL;
	dup_cells(tmp, p1, p1->num_cells);
	return tmp;
}

cell *copy_term_to_heap_with_replacement(query *q, cell *p1, pl_ctx p1_ctx, bool copy_attrs, cell *from, pl_ctx from_ctx, cell *to, pl_ctx to_ctx)
{
	if (!init_tmp_heap(q))
		return NULL;

	cell *tmp = copy_term_to_tmp_with_replacement(q, p1, p1_ctx, copy_attrs, is_var(from)?from:NULL, from_ctx, is_var(to)?to:NULL, to_ctx);
	if (!tmp) return tmp;
	cell *tmp2 = alloc_heap(q, tmp->num_cells);
	if (!tmp2) return NULL;
	dup_cells(tmp2, tmp, tmp->num_cells);
	close_clone_cycles(q, tmp2);

	if (!copy_attrs)
		return tmp2;

	cell *c = tmp2;

	for (pl_idx i = 0; i < tmp2->num_cells; i++, c++) {
		if (is_var(c) && copy_attrs && c->tmp_attrs) {
			const frame *f = GET_FRAME(c->val_ctx);
			slot *e = get_slot(q, f, c->var_num);
			e->c.val_attrs = c->tmp_attrs;
			q->attrs_used = true;
			c->tmp_attrs = NULL;
		}
	}

	return tmp2;
}

cell *copy_term_to_heap(query *q, cell *p1, pl_ctx p1_ctx, bool copy_attrs)
{
	if (!init_tmp_heap(q))
		return NULL;

	q->has_vars = false;
	cell *tmp = copy_term_to_tmp_with_replacement(q, p1, p1_ctx, copy_attrs, NULL, 0, NULL, 0);
	if (!tmp) return tmp;
	cell *tmp2 = alloc_heap(q, tmp->num_cells);
	if (!tmp2) return NULL;
	dup_cells(tmp2, tmp, tmp->num_cells);
	close_clone_cycles(q, tmp2);

	if (!copy_attrs)
		return tmp2;

	cell *c = tmp2;

	for (pl_idx i = 0; i < tmp2->num_cells; i++, c++) {
		if (is_var(c) && copy_attrs && c->tmp_attrs) {
			const frame *f = GET_FRAME(c->val_ctx);
			slot *e = get_slot(q, f, c->var_num);
			e->c.val_attrs = c->tmp_attrs;
			q->attrs_used = true;
			c->tmp_attrs = NULL;
			if (!add_trail(q, c->val_ctx, c->var_num, NULL))
				return NULL;
		}
	}

	return tmp2;
}

void fix_list(cell *c)
{
	pl_idx cnt = c->num_cells;

	while (is_iso_list(c)) {
		c->num_cells = cnt;
		c = c + 1;					// skip .
		cnt -= 1 + c->num_cells;
		c = c + c->num_cells;		// skip head
	}
}

cell *allocate_list(query *q, const cell *c)
{
	if (!init_tmp_heap(q))
		return NULL;

	append_list(q, c);
	return get_tmp_heap(q, 0);
}

cell *append_list(query *q, const cell *c)
{
	cell *tmp = alloc_tmp(q, 1+c->num_cells);
	if (!tmp) return NULL;
	cell *save = tmp;
	tmp->tag = TAG_INTERNED;
	tmp->num_cells = 1 + c->num_cells;
	tmp->val_off = g_dot_s;
	tmp->flags = 0;
	set_arity(tmp, 2);
	tmp++;
	copy_cells(tmp, c, c->num_cells);
	return save;
}

cell *end_list(query *q)
{
	cell *tmp = alloc_tmp(q, 1);
	if (!tmp) return NULL;
	tmp->tag = TAG_INTERNED;
	tmp->num_cells = 1;
	tmp->val_off = g_nil_s;
	tmp->flags = 0;
	set_arity(tmp, 0);

	if (is_nil(get_tmp_heap(q, 0))) {
		init_tmp_heap(q);
		return make_nil();
	}

	pl_idx num_cells = tmp_heap_used(q);
	tmp = alloc_heap(q, num_cells);
	if (!tmp) return NULL;
	dup_cells(tmp, get_tmp_heap(q, 0), num_cells);
	tmp->num_cells = num_cells;
	fix_list(tmp);
	init_tmp_heap(q);
	return tmp;
}

// end_list() for a list of cells made for it, such as make_cstring()'s: the heap copy took its own reference
// to each, so the one each was made with goes, or every such string outlives the query.

// A list begun for end_list_made() and given up: release what its cells were made with.

void abandon_list_made(query *q)
{
	for (pl_idx i = 0; i < q->tmphp; i++)
		unshare_cell(q->tmp_heap + i);

	init_tmp_heap(q);
}

cell *end_list_made(query *q)
{
	cell *l = end_list(q);

	if (l && !is_nil(l)) {
		for (pl_idx i = 0; i < l->num_cells; i++)
			unshare_cell(l + i);
	}

	return l;
}

cell *allocate_structure(query *q, const char *functor, const cell *c)
{
	if (!init_tmp_heap(q))
		return NULL;

	cell *tmp = alloc_tmp(q, 1);
	if (!tmp) return NULL;
	tmp->tag = TAG_INTERNED;
	tmp->num_cells = 1;
	tmp->val_off = new_atom(q->pl, functor);
	tmp->flags = 0;
	set_arity(tmp, 0);
	append_structure(q, c);
	return get_tmp_heap(q, 0);
}

cell *append_structure(query *q, const cell *c)
{
	cell *tmp = alloc_tmp(q, c->num_cells);
	if (!tmp) return NULL;
	copy_cells(tmp, c, c->num_cells);
	tmp = q->tmp_heap;
	set_arity(tmp, get_arity(tmp) + 1);
	return tmp;
}

cell *end_structure_heap(query *q)
{
	pl_idx num_cells = tmp_heap_used(q);
	cell *tmp = alloc_heap(q, num_cells);
	if (!tmp) return NULL;
	dup_cells(tmp, get_tmp_heap(q, 0), num_cells);
	tmp->num_cells = num_cells;

	if (q->tmp_heap && (q->tmph_size > 1000)) {
		TPL_free(q->tmp_heap);
		q->tmp_heap = NULL;
		q->tmph_size = 1000;
	}

	return tmp;
}

cell *alloc_queuen(query *q, unsigned qnum, const cell *c)
{
	if (!ensure_queuen(q, qnum))
		return NULL;

	qbuf *b = &q->queues[qnum];

	if (!b->queue) {
		b->queue = TPL_malloc(sizeof(cell)*b->q_size);
		if (!b->queue) return NULL;
	}

	while ((b->qp+c->num_cells) >= b->q_size) {
		size_t n = b->q_size + b->q_size / 2;
		void *ptr = TPL_realloc(b->queue, sizeof(cell)*n);
		if (!ptr) return NULL;
		b->queue = ptr;
		b->q_size = n;
		check_stack_limit(q);
	}

	cell *dst = b->queue + b->qp;
	b->qp += dup_cells(dst, c, c->num_cells);
	b->qcnt++;
	return dst;
}

// Release a detached term image built for import_term().

void free_detached_term(cell *c)
{
	if (!c)
		return;

	unshare_cells(c, c->num_cells);
	TPL_free(c);
}

cell *import_term(query *q, cell *c, pl_ctx c_ctx)
{
	cell *tmp = TPL_malloc(sizeof(cell) * c->num_cells);
	if (!tmp) return NULL;
	dup_cells_by_ref(tmp, c, c_ctx, c->num_cells);
	const frame *f = GET_CURR_FRAME();
	rebase_term(q, tmp, f->actual_slots, false);
	undo_on_backtrack(q, tmp, UNDO_CELLS);
	return tmp;
}

// A clause's goal marks hold for it in place: a copy of its body taken out as data is a term like any other.

void unmark_body(cell *c)
{
	cell *body = get_body(c);

	if (!body)
		return;

	for (pl_idx n = body->num_cells; n--; body++) {
		if (is_interned(body))
			body->flags &= ~FLAG_INTERNED_TAIL_CALL;
	}
}

// As import_term(), but on the heap, which a frame's return frees and not only backtracking: for a copy only unified
// with an argument. A loop receiving messages, reading a global variable or retracting would otherwise keep every copy.

cell *import_term_to_heap(query *q, cell *c, pl_ctx c_ctx)
{
	cell *tmp = alloc_heap(q, c->num_cells);
	if (!tmp) return NULL;
	dup_cells_by_ref(tmp, c, c_ctx, c->num_cells);
	const frame *f = GET_CURR_FRAME();
	rebase_term(q, tmp, f->actual_slots, false);
	return join_cycles(q, tmp);
}
