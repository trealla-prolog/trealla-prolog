// The global-region collector (docs/gc-design.md). At a goal boundary, once the global heap has grown enough since the
// last collection, it marks what can still be reached above the newest choicepoint's marks, rewrites every reference
// into that region, tidies the trail above the choicepoint, and slides the live cells and global slots down. Nothing
// below the choicepoint moves, so no choicepoint is touched. It is on unless the gc flag is false or tpl --nogc.

#include <stdlib.h>
#include <string.h>

#include "prolog.h"
#include "query.h"

uint64_t g_gc_cells = 1000000;			// TPL_GC_CELLS: global heap cells between collections, at the least
unsigned g_gc_every;					// TPL_GC_EVERY: collect at every Nth goal, for stress runs
static bool g_gc_poison;				// TPL_GC_POISON: overwrite what is vacated, which a GC_DEBUG build checks for
static bool g_gc_fresh;					// TPL_GC_FRESH: move live cells to a new page and free the old ones, for ASan
static bool g_gc_trace;					// TPL_GC_TRACE: a line per collection

// A task's share of g_gc_cells: a thread can run hundreds, each keeping its garbage until it reaches its own trigger.

#define GC_TASK_SHARE 1024

uint64_t gc_least_trigger(const query *q)
{
	if (!q->is_task)
		return g_gc_cells;

	return g_gc_cells > GC_TASK_SHARE ? g_gc_cells / GC_TASK_SHARE : 1;
}

static struct {
	uint64_t runs, gaveup, region, live, slots, live_slots, trail, kept, ns, max_ns;
} g_gc;

static bool g_gc_stats;

static void gc_report(void)
{
	if (!g_gc.runs && !g_gc.gaveup)
		return;

	fprintf(stderr,
		"%% gc: %llu collections (%llu given up), %.1f ms in all, max %.2f ms\n"
		"%% gc: region mean %.0f cells, %.2f%% live; slots mean %.0f, %.2f%% live; trail mean %.0f, %.1f%% kept\n",
		(unsigned long long)g_gc.runs, (unsigned long long)g_gc.gaveup, g_gc.ns / 1e6, g_gc.max_ns / 1e6,
		g_gc.runs ? (double)g_gc.region / g_gc.runs : 0.0, g_gc.region ? 100.0 * g_gc.live / g_gc.region : 0.0,
		g_gc.runs ? (double)g_gc.slots / g_gc.runs : 0.0, g_gc.slots ? 100.0 * g_gc.live_slots / g_gc.slots : 0.0,
		g_gc.runs ? (double)g_gc.trail / g_gc.runs : 0.0, g_gc.trail ? 100.0 * g_gc.kept / g_gc.trail : 0.0);
}

void gc_config(void)
{
	static bool done;

	if (!done) {
		done = true;
		const char *s;

		if ((s = getenv("TPL_GC_CELLS")) && (strtoull(s, NULL, 10) > 0))
			g_gc_cells = strtoull(s, NULL, 10);

		if ((s = getenv("TPL_GC_EVERY")) && (strtoul(s, NULL, 10) > 0))
			g_gc_every = strtoul(s, NULL, 10);

		g_gc_poison = getenv("TPL_GC_POISON") != NULL;
		g_gc_fresh = getenv("TPL_GC_FRESH") != NULL;
		g_gc_trace = getenv("TPL_GC_TRACE") != NULL;
		g_gc_stats = getenv("TPL_GC_STATS") != NULL;

#if !TPL_FREESTANDING								// atexit() pulls in newlib's _fini, which the bare-metal ports lack
		if (g_gc_stats)
			atexit(gc_report);
#endif
	}
}

void gc_poisoned(query *q, const cell *c)
{
	fprintf(stderr, "*** gc: read a cell vacated at %p, goal %llu\n", (void*)c, (unsigned long long)q->total_goals);
	abort();
}

static void gc_fatal(query *q, const char *what, const void *at)
{
	fprintf(stderr, "*** gc: %s at %p, goal %llu\n", what, at, (unsigned long long)q->total_goals);
	abort();
}

#if defined(__GNUC__) || defined(__clang__)
static inline unsigned gc_popcount(uint64_t w) { return __builtin_popcountll(w); }
static inline unsigned gc_ctz(uint64_t w) { return __builtin_ctzll(w); }
#else
static inline unsigned gc_popcount(uint64_t w) { unsigned n = 0; while (w) { w &= w - 1; n++; } return n; }
static inline unsigned gc_ctz(uint64_t w) { unsigned n = 0; while (!(w & 1)) { w >>= 1; n++; } return n; }
#endif

static inline bool bit_get(const uint64_t *bits, pl_idx i) { return bits[i >> 6] & (1ULL << (i & 63)); }

static inline bool bit_set(uint64_t *bits, pl_idx i)
{
	const uint64_t b = 1ULL << (i & 63);
	const bool was = bits[i >> 6] & b;
	bits[i >> 6] |= b;
	return was;
}

// The first index from i below n whose bit is v.

static pl_idx bit_next(const uint64_t *bits, pl_idx i, pl_idx n, bool v)
{
	while (i < n) {
		uint64_t w = bits[i >> 6];

		if (!v)
			w = ~w;

		w &= ~0ULL << (i & 63);

		if (w) {
			pl_idx j = (i & ~(pl_idx)63) + gc_ctz(w);
			return j < n ? j : n;
		}

		i = (i | 63) + 1;
	}

	return n;
}

// Set bits before each word, so a bit's rank is one lookup and one count.

static void bit_ranks(const uint64_t *bits, pl_idx *ranks, pl_idx words)
{
	pl_idx n = 0;

	for (pl_idx w = 0; w < words; w++) {
		ranks[w] = n;
		n += gc_popcount(bits[w]);
	}
}

static inline pl_idx bit_rank(const uint64_t *bits, const pl_idx *ranks, pl_idx i)
{
	return ranks[i >> 6] + gc_popcount(bits[i >> 6] & ((1ULL << (i & 63)) - 1));
}

// Global slot gi, the inverse of global_index(): chunk k holds GLOBAL_CHUNK_SLOTS << (k-1) slots.

static inline pl_ctx gc_chunk(pl_idx gi)
{
	pl_idx t = gi / GLOBAL_CHUNK_SLOTS + 1;
	pl_ctx k = 0;

	while (t) {
		t >>= 1;
		k++;
	}

	return k;
}

static inline slot *gc_gslot(const query *q, pl_idx gi)
{
	pl_ctx k = gc_chunk(gi);
	return q->g_chunks[k] + (gi - global_index(k, 0));
}

// A set of malloc'd cell arrays, such as attribute lists, each fixed once however many holders share it.

typedef struct { const cell *key; bool done; } gc_entry;
typedef struct { gc_entry *e; size_t n, cap; } gc_set;

static size_t gc_hash(const cell *p, size_t cap) { return ((uintptr_t)p >> 4) * 0x9E3779B97F4A7C15ULL >> 7 & (cap - 1); }

static gc_entry *gc_set_find(gc_set *s, const cell *p)
{
	if (!s->cap)
		return NULL;

	for (size_t i = gc_hash(p, s->cap);; i = (i + 1) & (s->cap - 1)) {
		if (!s->e[i].key || (s->e[i].key == p))
			return s->e + i;
	}
}

static bool gc_set_add(gc_set *s, const cell *p)
{
	if ((s->n + 1) * 2 > s->cap) {
		size_t cap = s->cap ? s->cap * 2 : 256;
		gc_entry *e = TPL_calloc(cap, sizeof(gc_entry));

		if (!e)
			return false;

		gc_set old = *s;
		s->e = e;
		s->cap = cap;

		for (size_t i = 0; i < old.cap; i++) {
			if (old.e[i].key)
				*gc_set_find(s, old.e[i].key) = old.e[i];
		}

		TPL_free(old.e);
	}

	gc_entry *e = gc_set_find(s, p);

	if (!e->key) {
		e->key = p;
		s->n++;
	}

	return true;
}

// A region page, oldest first: the cells from lo to hi are the region's, and its live runs are run0 on.

typedef struct {
	page *pg;
	cell *cells;
	pl_idx lo, hi, fill;
	uint64_t *bits;
	size_t run0, nrun;
} gc_page;

typedef struct { cell *src, *dst; pl_idx n; } gc_run;

// Cells the newest undo list holds, an attribute list or an imported copy, which nothing older can refer to: freed
// unless marking reaches them.

typedef struct { cell *lo, *hi; undo_item *u; bool qmark, qfix; } gc_cand;

typedef struct { cell *c; pl_ctx ctx; pl_idx gi; } gc_item;	// a term in the region with its context, or (c NULL) global slot gi

typedef struct {
	query *q;
	gc_page *pages;
	unsigned npages;
	pl_idx g_lo, g_hi, floor_tp, floor_fp, floor_num, old_tp;
	uint64_t *gbits;				// live region slots
	pl_idx *granks;
	uint64_t *tkeep;				// trail entries above floor_tp that stay
	pl_idx *tranks;
	uint64_t *oldseen;				// global slots below g_lo walked already, which the trail can name many times
	gc_set seen;
	gc_set resid;					// slots a trail entry kept only for residue scans names: one entry each is enough
	gc_cand *cands;					// by address
	size_t ncands, npend;
	gc_cand **pend;					// lists a cell refers into, walked from the drain rather than by recursion
	undo_list *cand_list;
	const cell *cand_lo, *cand_hi;
	uint64_t array_cells;			// in the malloc'd arrays marking walked
	uint64_t freed_arrays, freed_bytes;
	gc_item *stack;
	size_t n, cap;
	gc_run *runs;
	size_t nruns, runs_cap;
	page *fresh;
	uint64_t live, live_slots, region, kept;
	uint64_t roots;					// slots, heap cells and trail entries the roots scan reads, however little is live
	uint64_t t_roots, t_mark;
	bool fix;						// rewriting rather than marking
	bool tidy;						// no residue mark is open, so trail positions can change
	bool odd;						// met something it cannot move: give up before writing anything
	bool oom;
} gc_state;

static gc_cand *gc_cand_find(const gc_state *m, const cell *c)
{
	if (!m->ncands || (c < m->cand_lo) || (c >= m->cand_hi))
		return NULL;

	size_t lo = 0, hi = m->ncands;

	while (lo < hi) {
		size_t mid = (lo + hi) / 2;

		if (m->cands[mid].lo <= c)
			lo = mid + 1;
		else
			hi = mid;
	}

	return lo && (c < m->cands[lo-1].hi) ? m->cands + lo - 1 : NULL;
}

// Reached from a cell or code: walked later, once per phase. Room for every one was taken with the list.

static void gc_reach(gc_state *m, gc_cand *k)
{
	bool *done = m->fix ? &k->qfix : &k->qmark;

	if (*done)
		return;

	if (m->fix && !k->qmark)
		gc_fatal(m->q, "undo cells not met while marking", k->lo);

	*done = true;
	m->pend[m->npend++] = k;
}

static gc_page *gc_find(const gc_state *m, const cell *c)
{
	for (unsigned i = 0; i < m->npages; i++) {
		gc_page *p = m->pages + i;

		if ((c >= (p->cells + p->lo)) && (c < (p->cells + p->hi)))
			return ((const char*)c - (const char*)p->cells) % sizeof(cell) ? NULL : p;
	}

	return NULL;
}

static void gc_push(gc_state *m, cell *c, pl_ctx ctx, pl_idx gi)
{
	if (m->n == m->cap) {
		size_t cap = m->cap ? m->cap * 2 : 1024;
		gc_item *s = TPL_realloc(m->stack, sizeof(gc_item) * cap);

		if (!s) {
			m->oom = true;
			return;
		}

		m->stack = s;
		m->cap = cap;
	}

	m->stack[m->n++] = (gc_item){.c = c, .ctx = ctx, .gi = gi};
}

static void gc_slot(gc_state *m, pl_idx gi)
{
	if ((gi < m->g_lo) || (gi >= m->g_hi) || bit_set(m->gbits, gi - m->g_lo))
		return;

	m->live_slots++;
	gc_push(m, NULL, 0, gi);
}

static pl_idx gc_new_slot(const gc_state *m, pl_idx gi)
{
	if (!bit_get(m->gbits, gi - m->g_lo))
		gc_fatal(m->q, "a reference to a global slot found unreachable", gc_gslot(m->q, gi));

	return m->g_lo + bit_rank(m->gbits, m->granks, gi - m->g_lo);
}

// Point a reference to region slot gi at where it moves. Through an unsigned, as some 32-bit targets make uint32_t a long.

static void gc_renumber(const gc_state *m, pl_idx gi, pl_ctx *ctx, uint32_t *var_num)
{
	unsigned n;
	global_slot(gc_new_slot(m, gi), ctx, &n);
	*var_num = n;
}

static cell *gc_forward(const gc_state *m, const gc_page *p, cell *c)
{
	const gc_run *r = m->runs + p->run0;
	size_t lo = 0, hi = p->nrun;

	while (lo < hi) {
		size_t mid = (lo + hi) / 2;

		if (r[mid].src <= c)
			lo = mid + 1;
		else
			hi = mid;
	}

	if (!lo || (c >= (r[lo-1].src + r[lo-1].n)))
		gc_fatal(m->q, "a pointer to a cell found unreachable", c);

	return r[lo-1].dst + (c - r[lo-1].src);
}

// One cell anywhere. Marking, what it refers to in the region is reached; fixing, the reference is moved with it. A
// plain variable is paired with ctx: copies use refs, so one paired with the global store is a reference this cannot
// renumber.

static void gc_cell(gc_state *m, cell *c, pl_ctx ctx)
{
	if (is_ref(c)) {
		if (!is_global_ctx(c->val_ctx))
			return;

		pl_idx gi = global_index(c->val_ctx, c->var_num);

		if (!m->fix)
			gc_slot(m, gi);
		else if ((gi >= m->g_lo) && (gi < m->g_hi))
			gc_renumber(m, gi, &c->val_ctx, &c->var_num);
	} else if (is_var(c)) {
		if (!m->fix && is_global_ctx(ctx))
			m->odd = true;
	} else if (is_indirect(c)) {
		gc_page *p = gc_find(m, c->val_ptr);

		if (!p) {
			gc_cand *k = gc_cand_find(m, c->val_ptr);

			if (k)
				gc_reach(m, k);

			return;
		}

		if (m->fix)
			c->val_ptr = gc_forward(m, p, c->val_ptr);
		else if (!bit_get(p->bits, c->val_ptr - p->cells))
			gc_push(m, c->val_ptr, c->val_ctx, 0);
	}
}

static void gc_cells(gc_state *m, cell *c, pl_idx n, pl_ctx ctx)
{
	for (pl_idx i = 0; i < n; i++, c++)
		gc_cell(m, c, ctx);
}

// A malloc'd array: an attribute list, an undo item's cells or a global variable's value. Marking records it, so that
// fixing, which must not allocate, only looks it up.

static void gc_array(gc_state *m, cell *a)
{
	if (!a)
		return;

	gc_cand *k = gc_cand_find(m, a);

	if (k) {
		a = k->lo;

		if (m->fix)
			k->qfix = true;
		else
			k->qmark = true;
	}

	if (!m->fix) {
		gc_entry *e = gc_set_find(&m->seen, a);

		if (e && e->key)
			return;

		if (!gc_set_add(&m->seen, a)) {
			m->oom = true;
			return;
		}
	} else {
		gc_entry *e = gc_set_find(&m->seen, a);

		if (!e || !e->key)
			gc_fatal(m->q, "an array not met while marking", a);

		if (e->done)
			return;

		e->done = true;
	}

	if (!m->fix)
		m->array_cells += a->num_cells;

	gc_cells(m, a, a->num_cells, 0);
}

static void gc_slot_cell(gc_state *m, cell *c, pl_ctx ctx)
{
	if (!is_empty(c))
		gc_cell(m, c, ctx);
	else if (c->val_attrs)
		gc_array(m, c->val_attrs);
}

static void gc_ptr(gc_state *m, cell **pp, pl_ctx ctx)
{
	gc_page *p = *pp ? gc_find(m, *pp) : NULL;

	if (!p) {
		gc_cand *k = *pp ? gc_cand_find(m, *pp) : NULL;

		if (k)
			gc_reach(m, k);

		return;
	}

	if (m->fix)
		*pp = gc_forward(m, p, *pp);
	else if (!bit_get(p->bits, *pp - p->cells))
		gc_push(m, *pp, ctx, 0);
}

// A value a store holds for the query. Fixing takes only what marking met: another thread may have freed a blackboard
// entry in between, and one at the same address since is not this query's.

static void gc_held(void *arg, cell *c)
{
	gc_state *m = arg;

	if (m->fix) {
		const gc_entry *e = gc_set_find(&m->seen, c);

		if (!e || !e->key)
			return;
	}

	gc_array(m, c);
}

// Code running from undo cells, as a goal a hook took from an attribute list, keeps them.

static void gc_code(gc_state *m, const cell *instr)
{
	gc_cand *k = instr ? gc_cand_find(m, instr) : NULL;

	if (k)
		gc_reach(m, k);
}

// Whether a trail entry above the floor stays. Backtracking to the floor needs those naming the query's variables,
// older global slots and frames older than the floor; the rest only residue scans read, which list an unbound
// attributed variable: GC_RESIDUE, as one such entry for a slot does.

enum { GC_DROP, GC_KEEP, GC_RESIDUE };

static int gc_keep(const gc_state *m, const trail *tr, const cell **at)
{
	if (m->tidy && is_dead_trail(tr))
		return GC_DROP;

	if (!m->tidy || is_frame_layout(tr) || !tr->val_ctx)
		return GC_KEEP;

	query *q = m->q;
	pl_ctx ctx = tr->val_ctx;
	unsigned var_num = tr->var_num;

	if (is_global_ctx(ctx)) {
		if (global_index(ctx, var_num) < m->g_lo)
			return GC_KEEP;
	} else if (ctx < m->floor_fp)
		return GC_KEEP;

	for (unsigned hops = 0; hops < 1000; hops++) {
		if (is_global_ctx(ctx) ? (global_index(ctx, var_num) >= q->st.g_used) : ((ctx >= q->st.fp) || (var_num >= GET_FRAME(ctx)->actual_slots)))
			return GC_DROP;

		const cell *c = is_global_ctx(ctx) ? &gc_gslot(q, global_index(ctx, var_num))->c : &get_slot(q, GET_FRAME(ctx), var_num)->c;

		if (!hops)
			*at = c;

		if (!is_ref(c))
			return is_empty(c) && c->val_attrs ? GC_RESIDUE : GC_DROP;

		ctx = c->val_ctx;
		var_num = c->var_num;
	}

	return GC_KEEP;
}

// Marking drains as it goes, so the stack holds what one root reaches rather than what all of them do.

static void gc_drain(gc_state *m);
#define GC_DRAIN_AT 4096

static void gc_roots(gc_state *m)
{
	query *q = m->q;

	// Frame 0 and every stack frame below fp: none below it is ever left half made.

	for (pl_ctx ctx = 0; !m->oom && (ctx < q->st.fp); ctx = ctx ? ctx + 1 : FIRST_STACK_FRAME) {
		const frame *f = GET_FRAME(ctx);

		for (unsigned i = 0; i < f->actual_slots; i++)
			gc_slot_cell(m, &get_slot(q, f, i)->c, ctx);

		if (!m->fix)
			m->roots += f->actual_slots;

		if (!m->fix && f->instr && gc_find(m, f->instr))
			m->odd = true;

		gc_code(m, f->instr);

		if (!m->fix && (m->n > GC_DRAIN_AT))
			gc_drain(m);
	}

	// The heap in a line: every cell carries its own tag.

	for (const page *a = q->heap_pages; !m->oom && a; a = a->next) {
		if (!m->fix)
			m->roots += a->idx;

		for (pl_idx i = 0; i < a->idx; i += GC_DRAIN_AT) {
			gc_cells(m, a->cells + i, MIN_OF(GC_DRAIN_AT, a->idx - i), 0);

			if (!m->fix && (m->n > GC_DRAIN_AT))
				gc_drain(m);
		}
	}

	// The trail above the floor: older slots bound since the choicepoint, by needs_trail()'s rule, and what residue
	// scans list. A region slot an entry names is kept with it.

	const pl_idx nt = m->old_tp - m->floor_tp;

	if (!m->fix)
		m->roots += nt;

	for (pl_idx j = m->fix ? bit_next(m->tkeep, 0, nt, true) : 0; !m->oom && (j < nt); j = m->fix ? bit_next(m->tkeep, j + 1, nt, true) : j + 1) {
		trail *tr = get_trail(q, m->floor_tp + j);

		if (!m->fix && (m->n > GC_DRAIN_AT))
			gc_drain(m);

		if (!m->fix) {
			const cell *at = NULL;
			int keep = gc_keep(m, tr, &at);

			if (keep == GC_RESIDUE) {
				gc_entry *e = gc_set_find(&m->resid, at);

				if (e && e->key)
					keep = GC_DROP;
				else if (!gc_set_add(&m->resid, at))
					m->oom = true;
			}

			if (keep != GC_DROP) {
				bit_set(m->tkeep, j);
				m->kept++;
			}
		}

		if (!bit_get(m->tkeep, j) || is_frame_layout(tr))
			continue;

		gc_array(m, trail_attrs(tr));

		if (!is_global_ctx(tr->val_ctx))
			continue;

		pl_idx gi = global_index(tr->val_ctx, tr->var_num);

		if (gi < m->g_lo) {
			if (!bit_set(m->oldseen, gi))
				gc_slot_cell(m, &gc_gslot(q, gi)->c, tr->val_ctx);
		} else if (!m->fix)
			gc_slot(m, gi);
		else
			gc_renumber(m, gi, &tr->val_ctx, &tr->var_num);
	}

	if (m->oom)
		return;

	// What the query and its choicepoints hold off the heaps: undo items' cells, and the values its b_setval/2 and
	// bb_b_put/2 calls stored, found by their undo items, as the stores are shared with other queries.

	for (pl_idx i = 0; i <= q->st.cp; i++) {
		undo_list *undo = i < q->st.cp ? GET_CHOICE(i)->undo : &q->undo;

		if (!undo)
			continue;

		for (const undo_item *u = list_front(&undo->items); u; u = list_next((void*)u)) {
			if (u->is_cells && (undo != m->cand_list))
				gc_array(m, u->c);
			else if (u->is_gvar || u->is_bboard)
				undo_item_value(q, u, gc_held, m);
		}
	}

	if (!m->fix && q->st.instr && gc_find(m, q->st.instr))
		m->odd = true;

	gc_code(m, q->st.instr);

	gc_ptr(m, &q->ball, q->ball_ctx);
	gc_ptr(m, &q->cont, q->cont_ctx);
	gc_ptr(m, &q->variable_names, q->variable_names_ctx);
	gc_ptr(m, &q->suspect, 0);
	gc_ptr(m, &q->st.key, q->st.key_ctx);
}

static void gc_drain(gc_state *m)
{
	query *q = m->q;

	while ((m->n || m->npend) && !m->oom) {
		if (!m->n) {
			gc_array(m, m->pend[--m->npend]->lo);
			continue;
		}

		const gc_item w = m->stack[--m->n];

		if (!w.c) {
			gc_slot_cell(m, &gc_gslot(q, w.gi)->c, gc_chunk(w.gi));
			continue;
		}

		gc_page *p = gc_find(m, w.c);
		pl_idx i = w.c - p->cells, n = w.c->num_cells;

		if (bit_get(p->bits, i))
			continue;

		if (!n || ((i + n) > p->hi)) {
			m->odd = true;
			n = 1;
		}

		for (pl_idx j = 0; j < n; j++) {
			if (!bit_set(p->bits, i + j))
				m->live++;
		}

		gc_cells(m, w.c, n, w.ctx);
	}
}

// Through monotonic_time_in_usec(), which freestanding ports supply where there is no clock_gettime().

static uint64_t gc_ns(void)
{
	return monotonic_time_in_usec() * 1000;
}

// Where each live run goes: down to the first place it fits, oldest page first, never across a page's end. The
// destination never overtakes the source, so each run can be moved in turn.

static bool gc_plan(gc_state *m)
{
	unsigned dk = 0;
	cell *dst = NULL;
	pl_idx d = 0, cap = 0;

	if (m->fresh) {
		dst = m->fresh->cells;
		cap = m->fresh->page_size;
	} else if (m->npages) {
		dst = m->pages[0].cells;
		d = m->pages[0].lo;
		cap = m->pages[0].pg->page_size;
	}

	for (unsigned k = 0; k < m->npages; k++) {
		gc_page *p = m->pages + k;
		p->run0 = m->nruns;
		p->fill = p->lo;

		for (pl_idx i = bit_next(p->bits, p->lo, p->hi, true); i < p->hi; ) {
			pl_idx j = bit_next(p->bits, i, p->hi, false), n = j - i;

			while (!m->fresh && ((d + n) > cap)) {
				m->pages[dk].fill = d;
				dk++;
				dst = m->pages[dk].cells;
				d = m->pages[dk].lo;
				cap = m->pages[dk].pg->page_size;
			}

			if (m->nruns == m->runs_cap) {
				size_t c = m->runs_cap ? m->runs_cap * 2 : 256;
				gc_run *r = TPL_realloc(m->runs, sizeof(gc_run) * c);

				if (!r)
					return false;

				m->runs = r;
				m->runs_cap = c;
			}

			m->runs[m->nruns++] = (gc_run){p->cells + i, dst + d, n};
			d += n;
			i = bit_next(p->bits, j, p->hi, true);
		}

		p->nrun = m->nruns - p->run0;
	}

	if (m->fresh)
		m->fresh->idx = d;
	else if (m->npages)
		m->pages[dk].fill = d;

	return true;
}

static void gc_poison_cells(cell *c, pl_idx n)
{
	for (pl_idx i = 0; i < n; i++) {
		c[i].tag = TAG_POISON;
		c[i].flags = 0;
	}
}

// Release the dead, move the live, and give back the pages left empty.

static void gc_move_heap(gc_state *m)
{
	query *q = m->q;

	for (unsigned k = 0; k < m->npages; k++) {
		gc_page *p = m->pages + k;

		for (pl_idx i = bit_next(p->bits, p->lo, p->hi, false); i < p->hi; i = bit_next(p->bits, i + 1, p->hi, false))
			unshare_cell(p->cells + i);
	}

	for (size_t r = 0; r < m->nruns; r++) {
		if (m->runs[r].dst != m->runs[r].src)
			memmove(m->runs[r].dst, m->runs[r].src, sizeof(cell) * m->runs[r].n);
	}

	if (!m->npages)
		return;

	// The floor's page keeps what lies below the region. Other pages left empty are freed; those kept keep their
	// numbers, so positions compare as before and backtracking's trim_gheap() is unchanged.

	page *floor = (m->pages[0].pg->num + 1) == m->floor_num ? m->pages[0].pg : NULL;
	page *chain = m->pages[0].pg->next;

	for (unsigned k = 0; k < m->npages; k++) {
		gc_page *p = m->pages + k;
		const pl_idx fill = m->fresh ? p->lo : p->fill;

		if ((p->pg != floor) && (m->fresh || ((fill == p->lo) && k))) {
			TPL_free(p->pg->cells);
			TPL_free(p->pg);
			continue;
		}

		if (g_gc_poison && (p->hi > fill))
			gc_poison_cells(p->cells + fill, p->hi - fill);

		p->pg->idx = fill;
		p->pg->next = chain;
		p->pg->base = chain ? chain->base + chain->idx : 0;
		chain = p->pg;
	}

	if (m->fresh) {
		m->fresh->next = chain;
		m->fresh->num = chain ? chain->num + 1 : 0;
		m->fresh->base = chain ? chain->base + chain->idx : 0;
		chain = m->fresh;
		m->fresh = NULL;
	}

	q->gheap_pages = chain;
	q->st.ghp = chain ? chain->idx : 0;
	q->st.ghp_num = chain ? chain->num + 1 : 0;
}

static void gc_move_slots(gc_state *m)
{
	query *q = m->q;

	for (pl_idx gi = m->g_lo; gi < m->g_hi; gi++) {
		slot *e = gc_gslot(q, gi);

		if (!bit_get(m->gbits, gi - m->g_lo)) {
			unshare_cell(&e->c);
			continue;
		}

		pl_idx ngi = m->g_lo + bit_rank(m->gbits, m->granks, gi - m->g_lo);

		if (ngi != gi)
			*gc_gslot(q, ngi) = *e;
	}

	// any_attributed() sweeps whole chunks, so what is vacated is zeroed.

	for (pl_idx gi = m->g_lo + m->live_slots; gi < m->g_hi; gi++) {
		slot *e = gc_gslot(q, gi);
		memset(e, 0, sizeof(slot));

		if (g_gc_poison)
			gc_poison_cells(&e->c, 1);
	}

	q->st.g_used = m->g_lo + m->live_slots;
}

// A live frame counts the entries above its tp naming it (add_trail()): one dropped here drops from its count too, or
// a last call's reuse_frame() would scan on for it to the bottom.

static void gc_uncount(query *q, const trail *tr, pl_idx r)
{
	if (is_dead_trail(tr) || !tr->val_ctx || is_global_ctx(tr->val_ctx) || (tr->val_ctx >= q->st.fp))
		return;

	frame *f = GET_FRAME(tr->val_ctx);

	if ((r >= f->tp) && f->trails && (f->trails != UINT16_MAX))
		f->trails--;
}

// Kept entries close up in order; a frame's saved position maps to the kept entries before it.

static void gc_tidy_trail(gc_state *m)
{
	query *q = m->q;
	pl_idx w = m->floor_tp;

	for (pl_idx r = m->floor_tp; r < m->old_tp; r++) {
		if (!bit_get(m->tkeep, r - m->floor_tp)) {
			gc_uncount(q, get_trail(q, r), r);
			continue;
		}

		if (w != r)
			*get_trail(q, w) = *get_trail(q, r);

		w++;
	}

	while (q->st.tp > w)
		pop_trail(q);

	for (pl_ctx ctx = 0; ctx < q->st.fp; ctx = ctx ? ctx + 1 : FIRST_STACK_FRAME) {
		frame *f = GET_FRAME(ctx);

		if (f->tp <= m->floor_tp)
			continue;

		f->tp = f->tp >= m->old_tp ? w : m->floor_tp + bit_rank(m->tkeep, m->tranks, f->tp - m->floor_tp);
	}
}

static void gc_free(gc_state *m)
{
	for (unsigned k = 0; m->pages && (k < m->npages); k++)
		TPL_free(m->pages[k].bits);

	if (m->fresh) {
		TPL_free(m->fresh->cells);
		TPL_free(m->fresh);
	}

	TPL_free(m->pages);
	TPL_free(m->gbits);
	TPL_free(m->granks);
	TPL_free(m->tkeep);
	TPL_free(m->tranks);
	TPL_free(m->oldseen);
	TPL_free(m->seen.e);
	TPL_free(m->resid.e);
	TPL_free(m->cands);
	TPL_free(m->pend);
	TPL_free(m->stack);
	TPL_free(m->runs);
}

// Cells to allocate before the next collection: twice what survived, and no fewer than the roots scan just read, which a
// big heap or a deep stack makes cost more than a task's small least trigger would pay for.

static uint64_t gc_next_trigger(const query *q, const gc_state *m)
{
	uint64_t t = gc_least_trigger(q);
	const uint64_t live = m->live + m->array_cells;

	if ((live * 2) > t)
		t = live * 2;

	if (m->roots > t)
		t = m->roots;

	return t;
}

static int gc_cand_cmp(const void *a, const void *b)
{
	const cell *x = ((const gc_cand*)a)->lo, *y = ((const gc_cand*)b)->lo;
	return x < y ? -1 : x > y;
}

// The undo cells made since the newest choicepoint: what refers to them is all in what a collection scans, as
// what is older than the choicepoint cannot.

static void gc_cands(gc_state *m)
{
	list *l = m->cand_list ? &m->cand_list->items : NULL;
	size_t n = 0;

	for (const undo_item *u = l ? list_front(l) : NULL; u; u = list_next((void*)u))
		n += u->is_cells;

	if (!n)
		return;

	m->cands = TPL_malloc(sizeof(gc_cand) * n);
	m->pend = TPL_malloc(sizeof(gc_cand*) * n);

	if (!m->cands || !m->pend) {
		m->oom = true;
		return;
	}

	for (undo_item *u = list_front(l); u; u = list_next(u)) {
		if (u->is_cells)
			m->cands[m->ncands++] = (gc_cand){.lo = u->c, .hi = u->c + u->c->num_cells, .u = u};
	}

	qsort(m->cands, m->ncands, sizeof(gc_cand), gc_cand_cmp);
	m->cand_lo = m->cands[0].lo;

	for (size_t i = 0; i < m->ncands; i++) {
		if (m->cands[i].hi > m->cand_hi)
			m->cand_hi = m->cands[i].hi;
	}
}

static void gc_free_cands(gc_state *m)
{
	for (size_t i = 0; i < m->ncands; i++) {
		gc_cand *k = m->cands + i;

		if (k->qmark)
			continue;

		list_remove(&m->cand_list->items, k->u);
		m->cand_list->num_cells -= k->lo->num_cells;
		m->freed_arrays++;
		m->freed_bytes += sizeof(cell) * k->lo->num_cells + sizeof(undo_item);
		unshare_cells(k->lo, k->lo->num_cells);
		TPL_free(k->lo);
		TPL_free(k->u);
	}
}

static void gc_collect(query *q)
{
	const uint64_t t0 = gc_ns();
	gc_state m = {.q = q, .tidy = !q->residue_depth && !q->residue_sticky, .old_tp = q->st.tp};
	pl_idx floor_hp = 0;

	if (q->st.cp) {
		const choice *ch = GET_CURR_CHOICE();
		m.floor_num = ch->st.ghp_num;
		floor_hp = ch->st.ghp;
		m.g_lo = ch->st.g_used;
		m.floor_tp = ch->st.tp;
		m.floor_fp = ch->st.fp;
	}

	m.g_hi = q->st.g_used;
	m.cand_list = q->st.cp ? GET_CURR_CHOICE()->undo : &q->undo;
	gc_cands(&m);

	// The region's pages, oldest first. A mark's ghp_num is one past the page it was taken on: that page is the
	// region from ghp, later ones wholly.

	for (const page *a = q->gheap_pages; a && ((a->num + 1) >= m.floor_num); a = a->next)
		m.npages++;

	m.pages = TPL_calloc(m.npages + 1, sizeof(gc_page));
	unsigned k = m.npages;

	for (page *a = q->gheap_pages; m.pages && k; a = a->next) {
		gc_page *p = m.pages + --k;
		p->pg = a;
		p->cells = a->cells;
		p->lo = ((a->num + 1) == m.floor_num) ? floor_hp : 0;
		p->hi = a->idx;

		if (p->lo > p->hi)
			p->lo = p->hi;

		if (!(p->bits = TPL_calloc(a->page_size / 64 + 1, sizeof(uint64_t))))
			m.oom = true;

		m.region += p->hi - p->lo;
	}

	const pl_idx gwords = (m.g_hi - m.g_lo) / 64 + 1, twords = (m.old_tp - m.floor_tp) / 64 + 1;
	m.gbits = TPL_calloc(gwords, sizeof(uint64_t));
	m.granks = TPL_calloc(gwords, sizeof(pl_idx));
	m.tkeep = TPL_calloc(twords, sizeof(uint64_t));
	m.tranks = TPL_calloc(twords, sizeof(pl_idx));
	m.oldseen = TPL_calloc(m.g_lo / 64 + 1, sizeof(uint64_t));

	if (!m.pages || !m.gbits || !m.granks || !m.tkeep || !m.tranks || !m.oldseen)
		m.oom = true;

	if (!m.oom) {
		gc_roots(&m);
		m.t_roots = gc_ns();
		gc_drain(&m);
	}

	m.t_mark = gc_ns();

#ifdef GC_DEBUG
	// The region argument: every choicepoint's state predates it.

	for (pl_idx i = 0; !m.oom && (i < q->st.cp); i++) {
		const choice *ch = GET_CHOICE(i);

		if ((ch->st.instr && gc_find(&m, ch->st.instr)) || (ch->st.key && gc_find(&m, ch->st.key)))
			gc_fatal(q, "a choicepoint's state in the region", ch);
	}
#endif

	// Moving pays only when enough is dead: otherwise only the trail is tidied. Stress runs always move.

	const uint64_t slots = m.g_hi - m.g_lo;
	const bool compact = g_gc_every || ((m.region - m.live) * 4 >= m.region) || ((slots - m.live_slots) * 4 >= slots);

	if (compact && !m.oom && !m.odd && g_gc_fresh && m.live) {
		if ((m.fresh = TPL_calloc(1, sizeof(page))) && (m.fresh->cells = TPL_calloc(m.live + 1, sizeof(cell))))
			m.fresh->page_size = m.live + 1;
		else
			m.oom = true;
	}

	if (m.oom || m.odd || (compact && !gc_plan(&m))) {
		g_gc.gaveup++;

		if (g_gc_trace)
			fprintf(stderr, "%% gc: gave up (%s)\n", m.odd ? "odd" : "out of memory");

		// Only raised: the scan was paid for even so, and an attempt that never got that far knows nothing new.

		const uint64_t next = gc_next_trigger(q, &m);

		if (next > q->gc_trigger)
			q->gc_trigger = next;

		gc_free(&m);
		q->gc_alloc = 0;
		return;
	}

	bit_ranks(m.gbits, m.granks, gwords);
	bit_ranks(m.tkeep, m.tranks, twords);

	// Nothing has been written until here.

	gc_free_cands(&m);

	if (compact) {
		m.fix = true;
		memset(m.oldseen, 0, sizeof(uint64_t) * (m.g_lo / 64 + 1));
		gc_roots(&m);

		for (size_t r = 0; r < m.nruns; r++)
			gc_cells(&m, m.runs[r].src, m.runs[r].n, KEPT_CTX);

		for (pl_idx gi = bit_next(m.gbits, 0, slots, true); gi < slots; gi = bit_next(m.gbits, gi + 1, slots, true))
			gc_slot_cell(&m, &gc_gslot(q, m.g_lo + gi)->c, gc_chunk(m.g_lo + gi));

		while (m.npend)
			gc_array(&m, m.pend[--m.npend]->lo);
	}

	const uint64_t t_fix = gc_ns();

	if (m.tidy)
		gc_tidy_trail(&m);

	const uint64_t t_trail = gc_ns();

	if (compact) {
		gc_move_heap(&m);
		gc_move_slots(&m);
	}

	uint64_t total = 0;

	for (const page *a = q->gheap_pages; a; a = a->next)
		total += a->idx;

	const uint64_t ns = gc_ns() - t0;
	q->gc_count++;

	if (compact)
		q->gc_freed += (m.region - m.live) * sizeof(cell) + (slots - m.live_slots) * sizeof(slot);

	q->gc_freed += m.freed_bytes;

	q->gc_ns += ns;
	q->gc_left = total * sizeof(cell) + q->st.g_used * sizeof(slot);
	q->gc_alloc = 0;
	q->gc_trigger = gc_next_trigger(q, &m);

	g_gc.runs++;
	g_gc.region += m.region;
	g_gc.live += m.live;
	g_gc.slots += slots;
	g_gc.live_slots += m.live_slots;
	g_gc.trail += m.old_tp - m.floor_tp;
	g_gc.kept += m.kept;
	g_gc.ns += ns;

	if (ns > g_gc.max_ns)
		g_gc.max_ns = ns;

	if (g_gc_trace)
		fprintf(stderr, "%% gc %llu: %llu choices; region %llu cells in %u pages, %llu live; slots %llu, %llu live; "
			"trail %llu, %llu kept; undo cells %llu, %llu freed; heap now %llu, store %llu;%s "
			"%.2f ms (roots %.2f, mark %.2f, fix %.2f, trail %.2f, move %.2f)\n",
			(unsigned long long)g_gc.runs, (unsigned long long)q->st.cp, (unsigned long long)m.region, m.npages,
			(unsigned long long)m.live, (unsigned long long)slots, (unsigned long long)m.live_slots,
			(unsigned long long)(m.old_tp - m.floor_tp), (unsigned long long)(m.tidy ? m.kept : m.old_tp - m.floor_tp),
			(unsigned long long)m.ncands, (unsigned long long)m.freed_arrays, (unsigned long long)total, (unsigned long long)q->st.g_used, compact ? "" : " not moved;", ns / 1e6,
			(m.t_roots - t0) / 1e6, (m.t_mark - m.t_roots) / 1e6, (t_fix - m.t_mark) / 1e6, (t_trail - t_fix) / 1e6, (gc_ns() - t_trail) / 1e6);

	gc_free(&m);
}

// Global heap cells above the newest choicepoint's mark: what a collection there could free.

static uint64_t gc_region_cells(const query *q)
{
	pl_idx floor_num = 0, floor_hp = 0;

	if (q->st.cp) {
		const choice *ch = GET_CURR_CHOICE();
		floor_num = ch->st.ghp_num;
		floor_hp = ch->st.ghp;
	}

	uint64_t n = 0;

	for (const page *a = q->gheap_pages; a && ((a->num + 1) >= floor_num); a = a->next)
		n += a->idx - ((((a->num + 1) == floor_num) && (floor_hp <= a->idx)) ? floor_hp : 0);

	// And the newest undo list, whose cells a collection there can free, at their size: an attribute grown in a loop
	// leaves big ones, which counted as items only never made a collection due.

	undo_list *undo = q->st.cp ? GET_CURR_CHOICE()->undo : (undo_list*)&q->undo;

	if (undo)
		n += (uint64_t)list_count(&undo->items) * GC_UNDO_CELLS + undo->num_cells;

	return n;
}

// At a goal boundary, when one is due. Not while a hook is open: '$undo_trail'/2 holds the bindings it took back where
// no root reaches. Not in a subquery, which refers to its parent's frames by index and shares its global variables;
// a task or an engine has its own. And it waits while a young choicepoint holds the region small.

void gc_at_goal(query *q)
{
	if (!__atomic_load_n(&q->pl->gc, __ATOMIC_RELAXED)) {
		q->gc_due = q->gc_force = false;
		q->gc_watch_cp = 0;
		return;
	}

	if (q->hook_tp || q->run_hook)
		return;

	if (q->parent && !q->is_task && !q->is_engine) {
		q->gc_due = q->gc_force = false;
		q->gc_watch_cp = 0;
		q->gc_alloc = 0;
		return;
	}

	if (!g_gc_every && !q->gc_force) {
		// Woken by a pop, but the choice was put back or a newer one pushed: the region is no bigger.

		if (q->gc_watch_cp && (q->st.cp >= q->gc_watch_cp) && (q->gc_alloc < q->gc_trigger)) {
			q->gc_due = false;
			return;
		}

		// A young choicepoint holds the region small: wait for it to go, or for an eighth of the trigger more.

		if (gc_region_cells(q) < (q->gc_trigger / 2)) {
			q->gc_due = false;
			q->gc_watch_cp = q->st.cp;
			q->gc_alloc = q->gc_trigger - q->gc_trigger / 8;
			return;
		}
	}

	q->gc_due = q->gc_force = false;
	q->gc_watch_cp = 0;
	gc_collect(q);
}
