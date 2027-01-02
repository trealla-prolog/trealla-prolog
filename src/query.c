#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include "module.h"
#include "network.h"
#include "parser.h"
#include "prolog.h"
#include "query.h"

#if TPL_FREESTANDING
#include "platform/platform.h"
static void msleep(int ms)
{
	uint64_t until = tpl_platform_monotonic_usec() + (uint64_t)ms * 1000u;

	while (tpl_platform_monotonic_usec() < until)
		;
}
#elif defined(_WIN32)
#include <windows.h>
#define msleep Sleep
#else
static void msleep(int ms)
{
	struct timespec tv = {0};
	tv.tv_sec = (ms) / 1000;
	tv.tv_nsec = ((ms) % 1000) * 1000 * 1000;
	nanosleep(&tv, &tv);
}
#endif

#define Trace(p1,p2,p3,p4) if (q->trace /*&& !consulting*/) trace_call(p1,p2,p3,p4)

#define DEBUG_MATCH if (0)

#ifdef INDEX_PROFILE

// Deliberately process-global and opt-in: this is diagnostic accounting for
// one workload, not query state. It reports which dynamic predicate lookups
// lose selectivity after an indexing change.

#define INDEX_PROFILE_ROWS 1024

typedef struct {
	const predicate *pr;
	char name[64];
	unsigned arity;
	uint64_t calls, linear, idx1, idx2, idx3, candidates;
} index_profile_row;

static index_profile_row g_index_profile[INDEX_PROFILE_ROWS];
static bool g_index_profile_registered;

static index_profile_row *index_profile_get(const predicate *pr)
{
	unsigned i = ((size_t)pr >> 4) % INDEX_PROFILE_ROWS;

	for (unsigned probes = 0; probes < INDEX_PROFILE_ROWS; probes++) {
		index_profile_row *r = &g_index_profile[i];

		if (!r->pr) {
			r->pr = pr;
			r->arity = get_arity(&pr->key);
			snprintf(r->name, sizeof(r->name), "%s", C_STR(pr->m, &pr->key));
			return r;
		}

		if (r->pr == pr)
			return r;

		i = (i + 1) % INDEX_PROFILE_ROWS;
	}

	return NULL;
}

static void index_profile_report(void)
{
	for (unsigned rank = 0; rank < 20; rank++) {
		index_profile_row *best = NULL;

		for (unsigned i = 0; i < INDEX_PROFILE_ROWS; i++) {
			index_profile_row *r = &g_index_profile[i];
			if (r->pr && (!best || (r->candidates > best->candidates)))
				best = r;
		}

		if (!best || !best->candidates)
			break;

		fprintf(stderr, "INDEX_PROFILE %s/%u calls=%llu linear=%llu idx1=%llu idx2=%llu idx3=%llu candidates=%llu avg=%.1f\n",
			best->name, best->arity,
			(unsigned long long)best->calls, (unsigned long long)best->linear,
			(unsigned long long)best->idx1,
			(unsigned long long)best->idx2, (unsigned long long)best->idx3,
			(unsigned long long)best->candidates,
			best->calls ? (double)best->candidates / best->calls : 0.0);

		best->candidates = 0;
	}
}

#define INDEX_PROFILE_START(pr) index_profile_row *ip = index_profile_get(pr); if (ip) ip->calls++
#define INDEX_PROFILE_MODE(ip, n) if (ip) (ip)->n++
#define INDEX_PROFILE_CANDIDATES(ip, n) if (ip) ((ip)->candidates += (n))

#else

#define INDEX_PROFILE_START(pr)
#define INDEX_PROFILE_MODE(ip, n)
#define INDEX_PROFILE_CANDIDATES(ip, n)

#endif

static const unsigned INITIAL_NBR_QUEUE_CELLS = 100;

// The query's scratch parser, built on first use.
//
// Only number_codes/2 and number_chars/2 ever ask for one, but a parser is
// 39KB - a 16000-byte name pool and six MAX_VARS arrays - and one was built
// for every query ever created, which made it much the largest thing a query
// allocated. Most queries never parse anything at all: a task, a findall, a
// goal expansion, a format/3 sub-query.
//
// Built against the module the query was created in rather than the one in
// force when it is first needed, because parser_create() fixes p->m and
// p->flags and parser_reset() never revisits them. So a scratch parse means
// the same thing wherever execution has got to, exactly as before.

parser *query_parser(query *q)
{
	if (q->p)
		return q->p;

	q->p = parser_create(q->parser_m);

	if (q->p)
		q->p->q = q;

	return q->p;
}

// Depths are entered one at a time and nearly always just the one, so this
// grows to fit rather than doubling. A new depth starts with no buffer and
// the initial size as its hint; alloc_queuen() does the rest.

bool ensure_queuen(query *q, unsigned qnum)
{
	if (qnum < q->queues_alloc)
		return true;

	if (qnum >= MAX_QUEUES)
		return false;

	unsigned wanted = qnum + 1;
	qbuf *queues = TPL_realloc(q->queues, wanted * sizeof(qbuf));

	if (!queues)
		return false;

	for (unsigned i = q->queues_alloc; i < wanted; i++) {
		queues[i].queue = NULL;
		queues[i].qp = 0;
		queues[i].q_size = INITIAL_NBR_QUEUE_CELLS;
	}

	q->queues = queues;
	q->queues_alloc = wanted;
	return true;
}

static const unsigned INITIAL_NBR_HEAP_CELLS = 100;
static const unsigned INITIAL_NBR_SLOTS = 1000;
static const unsigned INITIAL_NBR_TRAILS = 1000;
static const unsigned INITIAL_NBR_CHOICES = 100;
static const unsigned INITIAL_NBR_CELLS = 100;

// A task starts smaller, as a thread can run hundreds: each page doubles as it fills, as a query's does.

static const unsigned TASK_NBR_SLOTS = 100;
static const unsigned TASK_NBR_TRAILS = 100;
static const unsigned TASK_NBR_CHOICES = 10;

int g_tpl_interrupt = 0;

typedef enum { CALL, EXIT, REDO, NEXT, FAIL } box_t;

#define YIELD_INTERVAL 100000	// Goal interval between yield and pressure checks
#define REDUCE_PRESSURE 1
#define TRACE_MEM 0
#define OOM_RESERVE_SIZE (64U * 1024U)
#define OOM_RESERVE_SPARE 2

// Rather than a block per query, the instance keeps one for the main thread and each thread_create/3 one, as they can
// run out of memory at once, and a spare for an error a cleanup rethrows; tasks, engines and the parser's queries
// share them. A slot is taken by exchange and filled by compare-and-swap, so the check every catch/3 makes is loads.

static unsigned oom_reserve_wanted(prolog *pl)
{
	unsigned want = OOM_RESERVE_SPARE + __atomic_load_n(&pl->oom_threads, __ATOMIC_RELAXED);
	return want < OOM_RESERVE_SLOTS ? want : OOM_RESERVE_SLOTS;
}

static void rearm_oom_reserve(query *q)
{
	prolog *pl = q->pl;
	unsigned want = oom_reserve_wanted(pl);

	for (unsigned i = 0; i < want; i++) {
		if (__atomic_load_n(&pl->oom_reserve[i], __ATOMIC_RELAXED))
			continue;

		void *block = TPL_malloc(OOM_RESERVE_SIZE);

		if (!block)
			return;

		void *empty = NULL;

		if (!__atomic_compare_exchange_n(&pl->oom_reserve[i], &empty, block, false, __ATOMIC_RELAXED, __ATOMIC_RELAXED))
			TPL_free(block);
	}
}

static bool take_oom_reserve(prolog *pl, unsigned i)
{
	void *block = __atomic_load_n(&pl->oom_reserve[i], __ATOMIC_RELAXED)
		? __atomic_exchange_n(&pl->oom_reserve[i], NULL, __ATOMIC_RELAXED) : NULL;

	bool taken = block != NULL;
	TPL_free(block);
	return taken;
}

// Gives a block back to the allocator, for the next allocation on any thread to use; false if none was left.

bool release_oom_reserve(query *q)
{
	for (unsigned i = 0; i < OOM_RESERVE_SLOTS; i++) {
		if (take_oom_reserve(q->pl, i))
			return true;
	}

	return false;
}

// A thread's query adds a block to the reserve while it lives.

static void oom_reserve_thread(query *q, bool starting)
{
	prolog *pl = q->pl;

	if (starting) {
		__atomic_add_fetch(&pl->oom_threads, 1, __ATOMIC_RELAXED);
		rearm_oom_reserve(q);
		return;
	}

	__atomic_sub_fetch(&pl->oom_threads, 1, __ATOMIC_RELAXED);

	for (unsigned i = oom_reserve_wanted(pl); i < OOM_RESERVE_SLOTS; i++)
		take_oom_reserve(pl, i);
}

void dump_term(query *q, const char *s, const cell *c)
{
	unsigned num_cells = c->num_cells;
	printf("*** %s\n", s);

	for (unsigned i = 0; i < num_cells; i++, c++) {
		printf("    ");
		printf("[%u] tag=%u ", i, c->tag);

		if (is_atom(c))
			printf("%s ", C_STR(q, c));
		else if (is_var(c))
			printf("_%u ", c->var_num);
		else if (is_compound(c))
			printf("%s/%u ", C_STR(q, c), get_arity(c));

		printf("\n");
	}
}

static void trace_call(query *q, cell *c, pl_ctx c_ctx, box_t box)
{
	if (!c || is_empty(c))
		return;

	if (is_builtin(c) && c->bif_ptr && !c->bif_ptr->fn)
		return;

#ifndef DEBUG
	if (is_named(c, g_sys_succeed_on_retry_s))
		return;

	if (is_named(c, g_sys_fail_on_retry_s))
		return;

	if (is_named(c, g_sys_jump_s))
		return;

	if (is_named(c, g_sys_drop_barrier_s))
		return;

	if (is_named(c, g_sys_block_catcher_s))
		return;

	if (is_named(c, g_sys_catch_s))
		return;

	if (is_named(c, g_sys_catch_exit_s))
		return;

	if (is_named(c, g_conjunction_s))
		return;

	if (is_named(c, g_disjunction_s))
		return;
#endif

	if (box == CALL)
		box = q->retry?REDO:CALL;

	// '$member'(X, L, V) is member(X, L) to whoever is tracing: print its cells without the hidden V

	cell *as_member = NULL;

	if (is_named(c, g_sys_member_s) && (get_arity(c) == 3)) {
		pl_idx n = c->num_cells - 1;

		if ((as_member = TPL_malloc(sizeof(cell)*n)) != NULL) {
			memcpy(as_member, c, sizeof(cell)*n);
			as_member->val_off = g_member_s;
			set_arity(as_member, 2);
			as_member->num_cells = n;
			c = as_member;
		}
	}

	const char *src = C_STR(q, c);
	frame *f = GET_CURR_FRAME();
	q->step++;
	SB(pr);

	SB_sprintf(pr, "[%u:%s:%"PRIu64":f%"PRIu32":fp%"PRIu32":cp%"PRIu32":sp%"PRIu32":tp%"PRIu32":hp%"PRIu32"/%"PRIu32":nr%d] ",
		q->my_chan,
		q->st.m->name,
		q->step,
		q->st.cur_ctx, q->st.fp, q->st.cp, slot_index(q, q->st.sp),
		q->st.tp,
		q->st.hp, q->st.hp_num,
		f->no_recov
		);

	SB_sprintf(pr, "%s ",
		box == CALL ? "CALL" :
		box == EXIT ? "EXIT" :
		box == REDO ? "REDO" :
		box == NEXT ? "NEXT" :
		box == FAIL ? "FAIL":
		"????");

	q->quoted = true;
	q->double_quotes = true;
	char *dst = print_term_to_strbuf(q, c, c_ctx, -1);
	TPL_free(as_member);
	if (dst) SB_strcat(pr, dst);
	TPL_free(dst);
	q->quoted = false;
	q->double_quotes = false;
	SB_sprintf(pr, "%s", "\n");
	src = SB_cstr(pr);
	size_t srclen = srclen = SB_strlen(pr);
	int n = q->pl->current_error;
	stream *str = &q->pl->streams[n];
	stream_write(q, src, srclen, str);
	SB_free(pr);
	if (++q->vgen == 0) q->vgen = 1;

	if (q->creep) {
		msleep(250);
	}
}

static void free_slot_pages(slot_page *a)
{
	while (a) {
		slot_page *save = a;
		a = a->next;
		TPL_free(save->slots);
		TPL_free(save);
	}
}

// An area failed to grow, so the query ends: unless a sandbox's account refused the memory, when the goal fails or
// throws as its caller has it and the actor is past its limit (alloc_account_open()).

static void out_of_memory(query *q)
{
#if TPL_FEATURE_NODES
	if (q->account && alloc_account_over(q->account)) {
		q->oom = false;

		if (!q->limit_out)
			q->limit_out = LIMIT_STACK;

		q->goal_trap = true;
		return;
	}
#endif

	q->oom = q->error = true;
	q->walk_oom = false;
}

// What bounds this query: its own limit, or else the stack_limit flag, which any thread may set.

uint64_t stack_limit(const query *q)
{
	return q->stack_limit ? q->stack_limit : __atomic_load_n(&q->pl->stack_limit, __ATOMIC_RELAXED);
}

// What the query has in use, against the stack_limit flag, a thread's own or a
// sandbox's memory: frames, choices, trail, slots, heap, the global store
// terms escape to, and the solutions findall/3 and its kind are collecting.
// It is worked out only when an area takes a new page or a queue grows, which
// is rare, and the engine throws on its next goal, where a throw is safe.

void check_stack_limit(query *q)
{
	size_t slots = q->st.sp_page ? q->st.sp_page->base + (size_t)(q->st.sp - q->st.sp_page->slots) : 0;
	size_t cells = q->heap_pages ? q->heap_pages->base + q->st.hp : 0;
	cells += q->gheap_pages ? q->gheap_pages->base + q->st.ghp : 0;

	for (unsigned i = 0; (i <= q->st.qnum) && (i < q->queues_alloc); i++)
		cells += q->queues[i].qp;			// not q_size, which a queue keeps once emptied

	size_t used = (size_t)q->st.fp * sizeof(frame) + (size_t)q->st.cp * sizeof(choice)
		+ (size_t)q->st.tp * sizeof(trail) + (slots + q->st.g_used) * sizeof(slot) + cells * sizeof(cell);

	if (used > stack_limit(q))
		q->stack_over = q->goal_trap = true;
}

void check_pressure(query *q)
{
#if REDUCE_PRESSURE
	if (q->tmp_heap && (q->tmph_size > 4000)) {
		TPL_free(q->tmp_heap);
		q->tmp_heap = NULL;
		q->tmph_size = 1000;
	}

	// A spare page not taken again since the last check goes, so it doesn't outlive the loop that wanted it

	if (!q->spare_taken)
		drop_spare_page(q);

	if (!q->spare_gtaken)
		drop_spare_gpage(q);

	q->spare_taken = q->spare_gtaken = false;
#endif
}

// A choicepoint's undo list, allocated the first time one is needed and kept with the choicepoint slot for reuse.

static undo_list *choice_undo(choice *ch)
{
	if (!ch->undo)
		ch->undo = TPL_calloc(1, sizeof(undo_list));

	return ch->undo;
}

static bool check_choice(query *q)
{
	choice_page *a = q->choice_current;

	if (a && (q->choice_next < (a->entries + a->page_size)))
		return true;

	if (a && a->next) {
		q->choice_current = a = a->next;
		q->choice_next = a->entries;
		return true;
	}

	a = TPL_calloc(1, sizeof(choice_page));
	if (!a) {
		out_of_memory(q);
		return false;
	}

	a->page_size = q->choice_current ? q->choice_current->page_size * 2 : q->is_task ? TASK_NBR_CHOICES : INITIAL_NBR_CHOICES;
	a->entries = TPL_calloc(a->page_size, sizeof(choice));

	if (!a->entries) {
		TPL_free(a);
		out_of_memory(q);
		return false;
	}

	a->base = q->st.cp;
	a->prev = q->choice_current;

	if (a->prev)
		a->prev->next = a;
	else
		q->choice_pages = a;

	q->choice_current = a;
	q->choice_next = a->entries;
	check_stack_limit(q);
	return true;
}

bool check_frame(query *q, unsigned max_vars)
{
	if (!check_slot(q, max_vars))
		return false;

	pl_idx page_idx = q->st.fp >> FRAME_PAGE_SHIFT;

	if (page_idx >= q->frame_pages_size) {
		pl_idx pages = alloc_grow(q, (void**)&q->frame_pages, sizeof(frame *),
			page_idx + 1, (page_idx + 1) * 2);

		if (!pages) {
			out_of_memory(q);
			return false;
		}

		memset(q->frame_pages + q->frame_pages_size, 0,
			(pages - q->frame_pages_size) * sizeof(frame *));
		q->frame_pages_size = pages;
	}

	if (!q->frame_pages[page_idx]) {
		frame *frames = TPL_calloc(FRAME_PAGE_SIZE, sizeof(frame));
		if (!frames) {
			out_of_memory(q);
			return false;
		}

		for (unsigned i = 0; i < FRAME_PAGE_SIZE; i++)
			frames[i].slots = frames[i].ovf = q->slot_pages->slots;

		q->frame_pages[page_idx] = frames;
		check_stack_limit(q);
	}

	frame *f = GET_NEW_FRAME();
	f->slots = q->st.sp;
	return true;
}

// A too-small next page stays in the list past the new one, as a stale frame above fp can still point into it.

static bool next_slot_page(query *q, unsigned cnt)
{
	slot_page *a = q->st.sp_page, *b = a->next;

	if (!b || ((size_t)(b->end - b->slots) <= cnt)) {
		slot *slots = NULL;
		size_t n = alloc_grow(q, (void**)&slots, sizeof(slot), (size_t)cnt + 1, (size_t)(a->end - a->slots) * 2);
		b = n ? TPL_calloc(1, sizeof(slot_page)) : NULL;

		if (!b) {
			TPL_free(slots);
			out_of_memory(q);
			return false;
		}

		b->slots = slots;
		b->end = slots + n;
		b->prev = a;
		b->next = a->next;

		if (b->next)
			b->next->prev = b;

		a->next = b;
	}

	a->used = q->st.sp - a->slots;
	b->base = a->base + a->used;
	q->st.sp_page = b;
	q->st.sp = b->slots;
	check_stack_limit(q);
	return true;
}

// The visit-stamp table beside the slots (see get_vgen() in builtins.h), doubled, keeping this generation's entries.

static bool vgens_grow(query *q)
{
	const unsigned size = q->vgens_size ? q->vgens_size * 2 : 256;
	vgen_entry *tab = TPL_calloc(size, sizeof(vgen_entry));

	if (!tab)
		return false;

	for (unsigned i = 0; i < q->vgens_size; i++) {
		const vgen_entry *v = &q->vgens[i];

		if (v->gen != q->vgen)
			continue;

		unsigned j = vgen_hash(v->e, size - 1);

		while (tab[j].gen == q->vgen)
			j = (j + 1) & (size - 1);

		tab[j] = *v;
	}

	TPL_free(q->vgens);
	q->vgens = tab;
	q->vgens_size = size;
	return true;
}

// A walk of a term has no room for its marks or to go deeper, so what it finds is worth nothing. The query ends, unless it
// is a built-in's: nothing else is the worse for it, so that raises, see walk_failed().

void no_walk_room(query *q)
{
	const bool others = q->oom && !q->walk_oom;
	out_of_memory(q);
	q->walk_oom = q->oom && !others;
	q->deferred_frees |= q->walk_oom;			// for the run loop to look
}

// The out-of-line half of set_vgen(): e has no entry this generation yet, and val is not 0.

void add_vgen(query *q, const slot *e, uint32_t val)
{
	if (((q->vgens_used + 1) * 2) > q->vgens_size) {
		if (!vgens_grow(q)) {
			no_walk_room(q);
			return;
		}
	}

	unsigned i = vgen_hash(e, q->vgens_size - 1);

	while (q->vgens[i].gen == q->vgen)
		i = (i + 1) & (q->vgens_size - 1);

	q->vgens[i] = (vgen_entry){ e, q->vgen, val };
	q->vgens_used++;
}

// Make room for a run of cnt slots at sp, which moves to the start of the next page if its own is short.

bool check_slot(query *q, unsigned cnt)
{
	if (cnt > UINT32_MAX - 2) {
		out_of_memory(q);
		return false;
	}

	cnt += 2;	// Allow some extra

	if ((size_t)(q->st.sp_page->end - q->st.sp) > cnt)
		return true;

	return next_slot_page(q, cnt);
}

static inline void check_slots_highwater(query *q)
{
	pl_idx n = q->st.sp_page->base + (pl_idx)(q->st.sp - q->st.sp_page->slots);

	if (n > q->hw_slots)
		q->hw_slots = n;
}

// A slot's index as if the live slots were one array, skipped page tails left out, which is what names a variable when printing.

pl_idx slot_index(const query *q, const slot *e)
{
	pl_idx n = 0;

	for (const slot_page *a = q->slot_pages; a; a = a->next) {
		if ((e >= a->slots) && (e <= a->end))
			return n + (pl_idx)(e - a->slots);

		n += a->used;
	}

	// A global variable is on no page: number it past every stack slot.

	for (pl_idx k = 1, base = 0, size = GLOBAL_CHUNK_SLOTS; k <= MAX_GLOBAL_CHUNKS; k++, base += size, size *= 2) {
		if (q->g_chunks[k] && (e >= q->g_chunks[k]) && (e < (q->g_chunks[k] + size)))
			return GLOBAL_NAME_BASE + base + (pl_idx)(e - q->g_chunks[k]);
	}

	return n;
}

// Where global slot n lives: its chunk's frame, its slot there, and the chunk's size.

static bool global_at(pl_idx n, pl_ctx *ctx, unsigned *var_num, pl_idx *size)
{
	pl_idx base = 0, sz = GLOBAL_CHUNK_SLOTS;
	pl_ctx k = 1;

	while (n >= (base + sz)) {
		base += sz;
		sz *= 2;

		if (++k > MAX_GLOBAL_CHUNKS)
			return false;
	}

	*ctx = k;
	*var_num = n - base;
	*size = sz;
	return true;
}

void global_slot(pl_idx n, pl_ctx *ctx, unsigned *var_num)
{
	pl_idx size;
	global_at(n, ctx, var_num, &size);
}

// A slot in the global store, for a variable that must outlive its frame: only backtracking takes it back.

bool alloc_global(query *q, pl_ctx *ctx, unsigned *var_num)
{
	pl_idx n = q->st.g_used, size;
	pl_ctx k;
	unsigned off;

	if (!global_at(n, &k, &off, &size))
		return false;

	if (!q->g_chunks[k]) {
		slot *chunk = TPL_calloc(size, sizeof(slot));

		if (!chunk)
			return false;

		frame *f = GET_FRAME(k);
		f->slots = chunk;
		f->initial_slots = f->actual_slots = size;
		f->prev = CTX_NUL;
		q->g_chunks[k] = chunk;
		check_stack_limit(q);
	}

	memset(q->g_chunks[k] + off, 0, sizeof(slot));
	q->st.g_used = n + 1;
	*ctx = k;
	*var_num = off;
	return true;
}

// Global slots hold their values counted, and only backtracking or the collector lets them go: what neither reached goes at teardown.

static void release_globals(query *q)
{
	for (pl_idx k = 1, base = 0, size = GLOBAL_CHUNK_SLOTS; (k <= MAX_GLOBAL_CHUNKS) && (base < q->st.g_used); k++, base += size, size *= 2) {
		if (!q->g_chunks[k])
			continue;

		pl_idx n = q->st.g_used - base < size ? q->st.g_used - base : size;

		for (pl_idx i = 0; i < n; i++)
			unshare_cell(&q->g_chunks[k][i].c);
	}
}

bool check_trail(query *q)
{
	trail_page *a = q->trail_current;

	if (a && (q->trail_next < (a->entries + a->page_size)))
		return true;

	if (a && a->next) {
		q->trail_current = a = a->next;
		q->trail_next = a->entries;
		return true;
	}

	a = TPL_calloc(1, sizeof(trail_page));
	if (!a) {
		out_of_memory(q);
		return false;
	}

	a->page_size = q->trail_current ? q->trail_current->page_size * 2 : q->is_task ? TASK_NBR_TRAILS : INITIAL_NBR_TRAILS;
	a->entries = TPL_calloc(a->page_size, sizeof(trail));

	if (!a->entries) {
		TPL_free(a);
		out_of_memory(q);
		return false;
	}

	a->base = q->st.tp;
	a->prev = q->trail_current;

	if (a->prev)
		a->prev->next = a;
	else
		q->trail_pages = a;

	q->trail_current = a;
	q->trail_next = a->entries;
	check_stack_limit(q);
	return true;
}

trail *get_trail(query *q, pl_idx idx)
{
	trail_page *a = q->trail_current;

	while (a && (idx < a->base))
		a = a->prev;

	while (a && (idx >= (a->base + a->page_size)))
		a = a->next;

	assert(a);
	return a->entries + (idx - a->base);
}

// An item goes on the current choicepoint, or on the query when there is
// none, and a cut promotes it outwards rather than dropping it.

static undo_item *push_undo_item(query *q, pl_idx num_cells)
{
	undo_item *u = TPL_calloc(1, sizeof(undo_item));
	if (!u) return NULL;
	u->m = q->st.m;

	undo_list *undo;

	if (q->st.cp) {
		choice *ch = GET_CURR_CHOICE();
		undo = choice_undo(ch);

		if (!undo) {
			TPL_free(u);
			return NULL;
		}
	} else
		undo = &q->undo;

	list_push_back(&undo->items, u);
	undo->num_cells += num_cells;
	return u;
}

// UNDO_CELLS: a malloc'd term only what the collector scans may refer to, as an attribute list or an imported copy
// unified into a variable. A collection frees one nothing refers to; otherwise backtracking past it does.

bool undo_on_backtrack(query *q, void *v, enum undo_item type)
{
	undo_item *u = push_undo_item(q, type == UNDO_CELLS ? ((cell*)v)->num_cells : 0);
	if (!u) return false;
	u->c = v;

	if (type == UNDO_RULE) {
		u->is_rule = true;
		return true;
	}

	// Counted towards the collector's trigger as heap cells are, since a collection can free it

	u->is_cells = true;

	if (__atomic_load_n(&q->pl->gc, __ATOMIC_RELAXED)
		&& ((q->gc_alloc += u->c->num_cells + GC_UNDO_CELLS) >= q->gc_trigger))
		q->gc_due = q->goal_trap = true;

	return true;
}

// A b_setval/2 entry to take back off store t's variables, if still on top.

bool undo_gvar_on_backtrack(query *q, void *t, const char *key, uint64_t id)
{
	char *k = TPL_strdup(key);
	if (!k) return false;
	undo_item *u = push_undo_item(q, 0);
	if (!u) { TPL_free(k); return false; }
	u->tptr = t;
	u->key = k;
	u->gvar_id = id;
	u->is_gvar = true;
	return true;
}

// A bb_b_put/2 entry to take back off m's blackboard. The key is the
// undo's own copy: a bb_put/2 meanwhile frees the one the entry holds.
// The value is only for the collector to find (undo_item_value()).

bool undo_bb_on_backtrack(query *q, module *m, const char *key, cell *val)
{
	char *k = TPL_strdup(key);
	if (!k) return false;
	undo_item *u = push_undo_item(q, 0);
	if (!u) { TPL_free(k); return false; }
	u->m = m;
	u->key = k;
	u->tptr = val;
	u->is_bboard = true;
	return true;
}

// close/1 does not unmap: a slice carries no refcount, so the mapping has to
// outlive the stream for a term that holds one to stay good. Backtracking over
// the open/4 undoes every binding made since, so nothing can reach it then.

bool undo_mmap_on_backtrack(query *q, void *addr, size_t len)
{
	undo_item *u = push_undo_item(q, 0);
	if (!u) return false;
	u->addr = addr;
	u->mmap_len = len;
	u->is_mmap = true;
	return true;
}

void make_call_engine(query *q, cell *tmp, cell *c)
{
	make_end(tmp);
	const frame *f = GET_CURR_FRAME();
	tmp->ret_instr = c + c->num_cells;	// save next as the return instruction
	tmp->chgen = f->chgen;				// ... choice-generation
	tmp->mid = q->st.mid;				// ... current-module
}

void make_call(query *q, cell *tmp)
{
	make_end(tmp);
	const frame *f = GET_CURR_FRAME();
	cell *c = q->st.instr;
	tmp->ret_instr = c + c->num_cells;	// save next as the return instruction
	tmp->chgen = f->chgen;				// ... choice-generation
	tmp->mid = q->st.mid;				// ... current-module
}

void make_call_redo(query *q, cell *tmp)
{
	make_end(tmp);
	const frame *f = GET_CURR_FRAME();
	tmp->ret_instr = q->st.instr;		// save the return instruction
	tmp->chgen = f->chgen;				// ... choice-generation
	tmp->mid = q->st.mid;				// ... current-module
}

// A control-construct goal is run as its body: the control structure as
// the clone made to check it has it, every variable in it dereferenced at
// the time of the call (ISO 7.6.2), so a cut nested behind one still cuts,
// but each leaf goal by reference from the original, so the terms its
// arguments are bound to are the caller's, not copies. The walk follows
// the clone, which is finite even where the goal is cyclic.

// A control construct by its functor, not by the builtin flag, which a
// goal built as data, say by unifying a clause head (A;B), does not carry.

bool is_control_functor(pl_idx val_off, unsigned arity)
{
	return (arity == 2)
		&& ((val_off == g_conjunction_s) || (val_off == g_disjunction_s)
			|| (val_off == g_if_then_s) || (val_off == g_soft_cut_s));
}

bool is_control_pair(const cell *c)
{
	return is_interned(c) && is_control_functor(c->val_off, get_arity(c));
}

// What a body can have goals inside of. In M:G only G is one.

bool is_goal_construct(const cell *c)
{
	return is_control_pair(c) || (is_named(c, g_negation_s) && (get_arity(c) == 1))
		|| (is_named(c, g_colon_s) && (get_arity(c) == 2));
}

// The first goal inside a construct. From there the next one follows each, in or after it.

const cell *first_goal(const cell *c)
{
	return is_named(c, g_colon_s) ? c + 1 + c[1].num_cells : c + 1;
}

// A term built as data, by unifying a clause head (A;B) say, carries no
// builtin: run as it is, a ,/2 there was a call, and the cut inside it
// cut only that call. Give it the builtin, as call_check() does on top.

static void resolve_control(query *q, cell *c)
{
	if (is_builtin(c) && c->bif_ptr)
		return;

	bool found = false;
	builtins *bif = get_builtin_term(q->st.m, c, &found, NULL);

	if (found && bif) {
		c->bif_ptr = bif;
		c->flags |= FLAG_INTERNED_BUILTIN;
	}
}

// The same for all the control constructs of goal c, whose goals follow each one

static void resolve_controls(query *q, cell *c)
{
	for (const cell *end = c + c->num_cells; c < end;) {
		if (is_control_pair(c))
			resolve_control(q, c++);
		else
			c += c->num_cells;
	}
}

// The clone and the original are walked together, the clone's control constructs copied and the original's goals taken
// by reference. A construct's right argument waits on a stack, as does its header for its length, so neither a long
// conjunction nor a deep left nesting uses the C stack. Zero if a stack can't grow.

typedef struct { cell *cl, *o; pl_ctx o_ctx; } body_goal;
typedef struct { pl_idx pos; unsigned left; } body_header;

static bool grow_stack(void **stk, void *local, size_t *max, size_t size)
{
	void *tmp = (*stk == local) ? TPL_malloc(size * *max * 2) : TPL_realloc(*stk, size * *max * 2);

	if (!tmp)
		return false;

	if (*stk == local)
		memcpy(tmp, local, size * *max);

	*stk = tmp;
	*max *= 2;
	return true;
}

static pl_idx body_cells(query *q, cell *cl, cell *o, pl_ctx o_ctx, cell *dst)
{
	body_goal goals_local[64];
	body_header headers_local[64];
	body_goal *goals = goals_local;
	body_header *headers = headers_local;
	size_t ngoals = 0, max_goals = 64, nheaders = 0, max_headers = 64;
	pl_idx n = 0;

	for (;;) {
		o = deref(q, o, o_ctx);
		o_ctx = q->latest_ctx;

		if (is_goal_construct(cl) && is_goal_construct(o) && (o->val_off == cl->val_off)) {
			if (((ngoals == max_goals) && !grow_stack((void**)&goals, goals_local, &max_goals, sizeof(body_goal)))
				|| ((nheaders == max_headers) && !grow_stack((void**)&headers, headers_local, &max_headers, sizeof(body_header)))) {
				n = 0;
				break;
			}

			if (dst) {
				copy_cells(dst + n, cl, 1);
				resolve_control(q, dst + n);
			}

			cell *cl1 = cl + 1, *o1 = o + 1;

			if (get_arity(cl) == 2)
				goals[ngoals++] = (body_goal){cl1 + cl1->num_cells, o1 + o1->num_cells, o_ctx};

			headers[nheaders++] = (body_header){n, get_arity(cl)};
			n++;
			cl = cl1;
			o = o1;
			continue;
		}

		if (dst) {
			dup_cells_by_ref(dst + n, o, o_ctx, o->num_cells);

			if (is_interned(dst + n) && !get_arity(dst + n) && (dst[n].val_off == g_cut_s))
				resolve_control(q, dst + n);
		}

		n += o->num_cells;

		// A header spans from itself to the end of its last goal

		while (nheaders && !--headers[nheaders-1].left) {
			if (dst)
				dst[headers[nheaders-1].pos].num_cells = n - headers[nheaders-1].pos;

			nheaders--;
		}

		if (!ngoals)
			break;

		ngoals--;
		cl = goals[ngoals].cl;
		o = goals[ngoals].o;
		o_ctx = goals[ngoals].o_ctx;
	}

	if (goals != goals_local)
		TPL_free(goals);

	if (headers != headers_local)
		TPL_free(headers);

	return n;
}

cell *prepare_call_body(query *q, bool noskip, cell *clone, cell *p1, pl_ctx p1_ctx, unsigned extras)
{
	pl_idx n = body_cells(q, clone, p1, p1_ctx, NULL);
	if (!n) return NULL;
	cell *tmp = alloc_heap(q, n + extras);
	if (!tmp) return NULL;
	q->noskip = noskip;
	if (!body_cells(q, clone, p1, p1_ctx, tmp)) return NULL;
	return tmp;
}

cell *prepare_call(query *q, bool noskip, cell *p1, pl_ctx p1_ctx, unsigned extras)
{
	unsigned num_cells = p1->num_cells + extras;
	cell *tmp = alloc_heap(q, num_cells);
	if (!tmp) return NULL;
	q->noskip = noskip;
	dup_cells_by_ref(tmp, p1, p1_ctx, p1->num_cells);
	return tmp;
}

// prepare_call() for a goal call/1 and the like run: an argument written in it as a big compound goes in as a new
// variable of this frame bound to it, as a direct call passes a bound one, since copying cost its size each call.
// A control construct's goals, and M:G's, are run as its own cells, so those are copied whole.

cell *prepare_goal(query *q, bool noskip, cell *p1, pl_ctx p1_ctx, unsigned extras)
{
	unsigned arity = get_arity(p1);

	if (!is_interned(p1) || (p1->num_cells < (arity + SHARE_ARG_CELLS))
		|| is_control_functor(p1->val_off, arity) || ((arity == 2) && (p1->val_off == g_colon_s)))
		return prepare_call(q, noskip, p1, p1_ctx, extras);

	int var_num = bind_args_to_vars(q, p1, p1_ctx);

	if (var_num < 0)
		return NULL;

	pl_idx num_cells = shared_args_size(p1);
	cell *tmp = alloc_heap(q, num_cells + extras);
	if (!tmp) return NULL;
	q->noskip = noskip;
	dup_cells_by_ref(tmp, p1, p1_ctx, 1);
	tmp->num_cells = num_cells;
	cell *dst = tmp + 1;

	for (cell *a = p1 + 1; arity--; a += a->num_cells) {
		if (is_shared_arg(a)) {
			make_ref(dst++, var_num++, q->st.cur_ctx);
		} else {
			dup_cells_by_ref(dst, a, p1_ctx, a->num_cells);
			dst += a->num_cells;
		}
	}

	return tmp;
}

// A new variable of the current frame for each big compound argument of c (see SHARE_ARG_CELLS), bound to it in turn:
// the first's number, or -1. Being new, they need no trail entry, as backtracking to before them drops them with the frame's layout.

int bind_args_to_vars(query *q, cell *c, pl_ctx c_ctx)
{
	unsigned cnt = 0, arity = get_arity(c);

	for (cell *a = c + 1, *end = c + c->num_cells; a < end; a += a->num_cells)
		if (is_shared_arg(a)) cnt++;

	int var_num = create_vars(q, cnt);

	if (var_num < 0)
		return -1;

	frame *f = GET_CURR_FRAME();
	unsigned n = var_num;

	for (cell *a = c + 1; arity--; a += a->num_cells) {
		if (is_shared_arg(a))
			make_indirect(&get_slot(q, f, n++)->c, a, c_ctx);
	}

	return var_num;
}

// c's size once bind_args_to_vars() has made each big argument one cell.

pl_idx shared_args_size(const cell *c)
{
	pl_idx n = 1;
	unsigned arity = get_arity(c);

	for (const cell *a = c + 1; arity--; a += a->num_cells)
		n += is_shared_arg(a) ? 1 : a->num_cells;

	return n;
}

const char *dump_id(const void *k, const void *v, const void *p)
{
	uint64_t id = (uint64_t)(size_t)k;
	static char tmpbuf[1024];
	snprintf(tmpbuf, sizeof(tmpbuf), "%"PRIu64"", id);
	return tmpbuf;
}

static size_t scan_is_chars_list_internal(query *q, cell *l, pl_ctx l_ctx, bool allow_codes, bool *has_var, bool *is_partial)
{
	*is_partial = *has_var = false;
	size_t is_chars_list = 0;
	cell *save_l = l;
	pl_ctx save_l_ctx = l_ctx;
	bool any1 = false, any2 = false;
	PROLOG_LIST_HANDLER(l);

	while (is_list(l) && (q->st.m->flags.double_quote_chars || allow_codes)) {
		cell *h = PROLOG_LIST_HEAD(l);
		pl_ctx h_ctx = l_ctx;
		slot *e = NULL;
		uint32_t save_vgen = 0;
		int both = 0;
		DEREF_VAR(any1, both, save_vgen, e, h, h_ctx, q->vgen);
		q->suspect = h;

		if (is_var(h)) {
			*has_var = true;
			return 0;
		}

		if (!is_integer(h) && !is_iso_atom(h))
			return 0;

		if (is_integer(h) && (!allow_codes || !is_int_in(h, 0, MAX_CODEPOINT)))
			return 0;

		if (is_integer(h)) {
			int ch = get_smallint(h);
			char tmp[MAX_BYTES_PER_CODEPOINT+1];
			put_char_utf8(tmp, ch);
			size_t len = len_char_utf8(tmp);
			is_chars_list += len;
		} else {
			const char *src = C_STR(q, h);
			size_t len = len_char_utf8(src);

			if (len != C_STRLEN(q, h))
				return 0;

			is_chars_list += len;
		}

		if (e) set_vgen(q, e, save_vgen);
		l = PROLOG_LIST_TAIL(l);
		cell *lsave = l;

		both = 0;
		DEREF_VAR(any2, both, save_vgen, e, l, l_ctx, q->vgen);

		if (both) {
			*is_partial = true;
			save_l = lsave;
			break;
		}
	}

	if (any2 && !*is_partial) {
		cell *l2 = save_l;
		pl_ctx l2_ctx = save_l_ctx;
		PROLOG_LIST_HANDLER(l2);

		while (is_list(l2) && (q->st.m->flags.double_quote_chars || allow_codes)) {
			PROLOG_LIST_HEAD(l2);
			l2 = PROLOG_LIST_TAIL(l2);
			RESTORE_VAR(l2, l2_ctx, l2, l2_ctx, q->vgen);
		}
	}

	if (is_var(l))
		*has_var = *is_partial = true;
	else if ((is_interned(l) || is_string(l) || is_number(l)) && !is_nil(l))
		*is_partial = true;
	else if (!is_interned(l) || !is_nil(l))
		is_chars_list = 0;

	return is_chars_list;
}

size_t scan_is_chars_list2(query *q, cell *l, pl_ctx l_ctx, bool allow_codes, bool *has_var, bool *is_partial)
{
	if (++q->vgen == 0) q->vgen = 1;
	return scan_is_chars_list_internal(q, l, l_ctx, allow_codes, has_var, is_partial);
}

size_t scan_is_chars_list(query *q, cell *l, pl_ctx l_ctx, bool allow_codes)
{
	bool has_var, is_partial;
	return scan_is_chars_list2(q, l, l_ctx, allow_codes, &has_var, &is_partial);
}

// A text cell's text as UTF-8 with a NUL, to be freed: a byte string's bytes are each a character

char *dup_text(prolog *pl, const cell *c, size_t *len)
{
	const char *src = _C_STR(pl, c);
	const size_t n = _C_STRLEN(pl, c);

	if (len)
		*len = n;

	if (!is_bytes(c))
		return slicedup(src, n);

	char *dst = TPL_malloc(n * 2 + 1);

	if (!dst)
		return NULL;

	size_t off = 0;

	for (size_t i = 0; i < n; i++)
		off += put_char_utf8(dst + off, (unsigned char)src[i]);

	dst[off] = '\0';

	if (len)
		*len = off;

	return dst;
}

// A copy of a text cell's text, as an atom or a string

bool copy_text(cell *d, const cell *c, bool as_string)
{
	const char *src = _CSTRING_STR(c);
	size_t len = _CSTRING_LEN(c);
	char *dst = NULL;

	if (is_bytes(c)) {
		dst = dup_text(NULL, c, &len);

		if (!dst)
			return false;

		src = dst;
	}

	bool ok = (len <= UINT32_MAX) && (as_string ? make_stringn(d, src, len) : make_cstringn(d, src, len));
	TPL_free(dst);
	return ok;
}

bool make_slice(query *q, cell *d, const cell *orig, size_t off, size_t n)
{
	if (!n) {
		make_atom(d, g_empty_s);
		return true;
	}

	if (is_slice(orig)) {
		*d = *orig;
		d->val_str += off;
		d->str_len = n;
		return true;
	}

	const char *s = C_STR(q, orig);

	if (!is_string(orig))
		return make_cstringn(d, s+off, n);

	if (!make_stringn(d, s+off, n))
		return false;

	if (is_bytes(orig) && is_string(d))
		d->flags |= FLAG_CSTR_BYTES;

	return true;
}

// Unify p with the text as an atom or a string, or throw if there is no memory for it

bool unify_text(query *q, cell *p, pl_ctx p_ctx, const char *s, size_t n, bool as_string)
{
	cell tmp;
	CHECKED(as_string ? make_stringn(&tmp, s, n) : make_cstringn(&tmp, s, n));
	bool ok = unify(q, p, p_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

// With the text of a string buffer, which is freed

bool unify_sb(query *q, cell *p, pl_ctx p_ctx, stringbuf *sb, bool as_string)
{
	CHECKED(!sb->oom, sb_free(sb));
	bool ok = unify_text(q, p, p_ctx, sb->buf, sb->dst - sb->buf, as_string);
	sb_free(sb);
	return ok;
}

// As a list of characters, which is [] when empty

bool unify_chars(query *q, cell *p, pl_ctx p_ctx, const char *s, size_t n)
{
	return n ? unify_text(q, p, p_ctx, s, n, true) : unify(q, p, p_ctx, make_nil(), q->st.cur_ctx);
}

bool make_chars(cell *d, const char *s, size_t n)
{
	make_atom(d, g_nil_s);
	return !n || make_stringn(d, s, n);
}

#define MAX_LOCAL_VARS (1L<<30)

int create_vars(query *q, unsigned cnt)
{
	frame *f = GET_CURR_FRAME();

	if (!cnt)
		return f->actual_slots;

	// Fail soft: callers use CHECKED() to throw resource_error(memory).
	// Setting oom/error here would make start() abort the query even when
	// catch/3 handles the throw (issue #1094).
	if ((f->actual_slots > MAX_LOCAL_VARS) || (cnt > (MAX_LOCAL_VARS - f->actual_slots)))
		return -1;

	if (!check_slot(q, cnt))
		return -1;

	unsigned var_num = f->actual_slots;
	const bool no_ovf = f->ovf == q->slot_pages->slots;

	// A choicepoint made since this frame restores only its own frame's layout, yet rewinds sp under a run moved up here.

	if (q->st.cp && (GET_CURR_CHOICE()->st.fp > q->st.cur_ctx)
		&& !add_trail(q, q->st.cur_ctx, TRAIL_FRAME_LAYOUT | f->actual_slots, no_ovf ? NULL : (cell*)f->ovf))
		return -1;

	if (no_ovf && ((f->slots + f->initial_slots) == q->st.sp)) {
		f->initial_slots += cnt;
	} else if (no_ovf) {
		f->ovf = q->st.sp;
	} else if ((f->ovf + (f->actual_slots - f->initial_slots)) == q->st.sp) {
	} else {
		const slot *save_overflow = f->ovf;
		pl_idx cnt2 = f->actual_slots - f->initial_slots;

		// The overflow moves up to sp whole, so the room has to hold it and the new slots together.

		if (!check_slot(q, cnt2 + cnt))
			return -1;

		f->ovf = q->st.sp;
		memmove(f->ovf, save_overflow, sizeof(slot)*cnt2);
		q->st.sp += cnt2;
	}

	slot *e = get_slot(q, f, f->actual_slots);
	memset(e, 0, sizeof(slot)*cnt);
	q->st.sp += cnt;
	f->actual_slots += cnt;
	check_slots_highwater(q);
	return var_num;
}

// One reader more, returning the generation it entered at: under the lock a leave counts under, so a drain's count of
// the readers present is exact.

static uint64_t count_reader(predicate *pr)
{
	prolog *pl = pr->m->pl;
	const bool mt = pl->is_multithreaded;

	if (mt)
		prolog_lock_mod(pl, pr->m);

	const uint64_t dbgen = pl->dbgen;
	pr->refcnt++;

	if (mt)
		prolog_unlock_mod(pl, pr->m);

	return dbgen;
}

static void enter_predicate(query *q, predicate *pr, bool called)
{
	frame *f = GET_FRAME(q->st.cur_ctx);
	q->st.pr = pr;

	// Incremental tabling (item 3). Once per CALL, not once per clause
	// tried, and the bit is false for everything unless declared, so
	// the null case is a test on a struct already in cache. retract/1
	// and clause/2 come here too, as reads that aren't calls.

	if (pr->is_incremental)
		tbl_note_predicate_dep(q, pr, called);

	if (!pr->is_dynamic) {
		f->dbgen = q->pl->dbgen;
		q->st.pr_dbgen = 0;				// not counted, so nothing to leave, even if it is dynamic by then
		return;
	}

	f->dbgen = q->st.pr_dbgen = count_reader(pr);
}

void leave_predicate_and_drop(query *q, predicate *pr, bool is_final)
{
	leave_predicate(q, pr, q->st.pr_dbgen, is_final);
	drop_choice(q);
}

// Retracted clauses leave the chain while readers are still about, as far as the logical update view
// allows. A reader that entered before a clause was retracted may still see it (can_view()), so the
// clause can come out only once every such reader has gone. A drain bumps the generation to G and
// counts the readers present, all of which entered before G; when the last of them leaves, no reader
// can see a clause retracted at or before G, and those come out of the chain. Nothing is freed here:
// that still waits for the count to reach zero, because a query goes on running a clause body, and
// holding terms out of a clause, after it has left the predicate (tests/misc/db_purge_window.pl).

static void drain_complete(predicate *pr)
{
	rule *r;

	while ((r = list_front(&pr->dirty)) != NULL) {
		if (r->dbgen_retracted > pr->drain_gen)
			break;

		list_pop_front(&pr->dirty);
		predicate_delink(pr, r);
		list_push_back(&pr->delinked, r);
	}

	pr->drain_gen = 0;
	pr->drain_old = 0;
}

#define TOUCH_SHARED UINT64_MAX

// 64-bit atomics only where there are threads to need them: a 32-bit freestanding target has none to link

#if USE_THREADS
#define touch_load(p) __atomic_load_n(p, __ATOMIC_RELAXED)
#define touch_store(p, v) __atomic_store_n(p, v, __ATOMIC_RELAXED)
#define touch_claim(p, t, v) __atomic_compare_exchange_n(p, t, v, false, __ATOMIC_RELAXED, __ATOMIC_RELAXED)
#else
#define touch_load(p) (*(p))
#define touch_store(p, v) (*(p) = (v))
#define touch_claim(p, t, v) (*(p) = (v), true)
#endif

// Only matching binds into a clause's cells or runs out of them (a fact's too, see tests/misc/db_purge_window.pl),
// so the first query to match marks it with its push clock, and a second makes it shared for good.

static void touch_rule(query *q, rule *r)
{
	const uint64_t me = q->qid + 1;
	uint64_t t = touch_load(&r->touch_qid);

	if ((t == me) || (t == TOUCH_SHARED))
		return;

	// Not stored again after a claim: another thread's TOUCH_SHARED may have landed since, and must stay.

	if (q->pl->q_cnt == 1)
		touch_store(&r->touch_qid, me);
	else if (t || !touch_claim(&r->touch_qid, &t, me)) {
		touch_store(&r->touch_qid, TOUCH_SHARED);
		return;
	}

	r->touch_at = q->push_clock;
}

// Where a reclaimed clause waits to be freed. If this query made the only live bindings into it, they
// all came after its first match, so it goes with the newest choicepoint pushed by then: backtracking
// there undoes every one of them. With no live binding into it, the current choicepoint will do. Any
// other case waits for the query to end, hand_off() having taken those another query holds.

static undo_list *reclaim_list(query *q, const rule *r)
{
	const uint64_t me = q->qid + 1, t = r->touch_qid;
	undo_list *l = NULL;

	if (t == me) {
		pl_idx lo = 0, hi = q->st.cp;

		while (lo < hi) {
			pl_idx mid = lo + (hi - lo) / 2;

			if (GET_CHOICE(mid)->pushgen <= r->touch_at)
				lo = mid + 1;
			else
				hi = mid;
		}

		if (lo)
			l = choice_undo(GET_CHOICE(lo - 1));
	} else if (!t || ((t != TOUCH_SHARED) && (q->pl->q_cnt == 1))) {
		if (q->st.cp)
			l = choice_undo(GET_CURR_CHOICE());
	}

	return l ? l : &q->undo;
}

// splitmix64 over the pid, the time and the query id, so seeds from nearby values share no structure

static unsigned seed_from(uint64_t pid, uint64_t id)
{
	uint64_t x = (pid << 32) ^ wall_time_in_usec() ^ (id * 0x9e3779b97f4a7c15ULL);
	x = (x ^ (x >> 30)) * 0xbf58476d1ce4e5b9ULL;
	x = (x ^ (x >> 27)) * 0x94d049bb133111ebULL;
	x ^= x >> 31;
	return (unsigned)(x ^ (x >> 32));
}

static uint64_t g_query_id = 0;	// process-wide; taken under live_guard, so a query is live once it has one

// Freed once every query alive now has ended, as any of them might hold it.

void retain_rule(prolog *pl, rule *r)
{
	acquire_lock(&pl->live_guard);
	r->touch_at = g_query_id;
	list_push_back(&pl->retained, r);
	release_lock(&pl->live_guard);
}

// To the live query that alone touched r, to free when it ends; false if that query has gone.

static bool adopt_rule(prolog *pl, rule *r)
{
	bool taken = false;
	acquire_lock(&pl->live_guard);

	for (query *o = pl->live_queries; o; o = o->live_next) {
		if (o->qid + 1 == r->touch_qid) {
			list_push_back(&o->adopted, r);
			taken = true;
			break;
		}
	}

	release_lock(&pl->live_guard);
	return taken;
}

// Another query may hold r, so it takes it: the one that touched it at its end, several at every live query's.

static bool hand_off(query *q, rule *r)
{
	const uint64_t me = q->qid + 1, t = r->touch_qid;

	if (!t || (t == me) || (q->pl->q_cnt == 1))
		return false;

	if (t == TOUCH_SHARED) {
		retain_rule(q->pl, r);
		return true;
	}

	return adopt_rule(q->pl, r);
}

// A dynamic clause with no query to place it goes now, unless a live query touched it.

void release_rule(prolog *pl, rule *r)
{
	if (r->touch_qid == TOUCH_SHARED)
		retain_rule(pl, r);
	else if (!r->touch_qid || !adopt_rule(pl, r)) {
		clear_clause(&r->cl);
		TPL_free(r);
	}
}

// An undo list, not q->dirty: rules there are freed with clear_clause() only, while q->dirty pays
// index_remove_clause() at teardown - an sl_rem() per rule against an index that can hold hundreds of
// thousands of entries with many sharing a key, which once cost giso's full tester 80 seconds.
// reclaim_rule() has already taken the rule out of the index, so there is nothing left to remove.

static void reclaim_rule(query *q, predicate *pr, rule *r)
{
	if (pr->cnt)
		index_remove_clause(pr, r);

	r->cl.is_deleted = true;

	if (hand_off(q, r))
		return;

	q->dirty_cnt++;
	undo_item *u = TPL_calloc(1, sizeof(undo_item));

	if (!u) {
		list_push_back(&q->dirty, r);
		return;
	}

	u->m = q->st.m;
	u->r = r;
	u->is_rule = true;
	list_push_back(&reclaim_list(q, r)->items, u);
}

// No reader is left in pr, so its retracted clauses leave the chain; the caller holds pr's module lock under threads.

void reclaim_predicate(query *q, predicate *pr)
{
	pr->drain_gen = 0;
	pr->drain_old = 0;
	sl_destroy(pr->idx3_old);
	pr->idx3_old = NULL;

	if (!list_count(&pr->dirty) && !list_count(&pr->delinked))
		return;

	rule *r;

	while ((r = list_pop_front(&pr->delinked)) != NULL)
		reclaim_rule(q, pr, r);

	while ((r = list_pop_front(&pr->dirty)) != NULL) {
		predicate_delink(pr, r);
		reclaim_rule(q, pr, r);
	}

	if (pr->idx1 && !pr->cnt) {
		index_free(pr);
		pr->needs_index = false;
		pr->has_rules = false;
		pr->no_idx3 = false;
		pr->idx3_want = 0;
		pr->is_var_in_head = false;
		pr->is_var_in_first_arg = false;
		pr->is_open_first_arg = false;
		pr->is_var_in_idx2_arg = false;
		pr->idx2_arg = 0;
	} else if (pr->is_var_in_head || pr->is_var_in_first_arg || pr->is_var_in_idx2_arg) {
		// Clauses just left the chain. If the last var-headed one was
		// among them the flags are now stale, and being stale here is
		// one-way: they are only ever set by assert_commit(). Safe to
		// walk - refcnt is 0, so no query is iterating this predicate.

		recheck_var_in_indexed_args(pr);
	}
}

// One reader fewer, which entered at dbgen, 0 if it wasn't counted

static void uncount_reader(query *q, predicate *pr, uint64_t dbgen)
{
	if (!dbgen || !pr->refcnt)
		return;

	// Must span the decrement, not just the purge: shrinking it lets a
	// thread run a clause that has been reclaimed. See
	// tests/misc/db_purge_window.pl.

	const bool mt = pr->m->pl->is_multithreaded;

	if (mt)
		prolog_lock_mod(pr->m->pl, pr->m);

	if (pr->drain_gen && (dbgen < pr->drain_gen) && (pr->drain_old > 0))
		pr->drain_old--;

	if (--pr->refcnt != 0) {
		if (pr->drain_gen && !pr->drain_old)
			drain_complete(pr);

		if (!pr->drain_gen && list_count(&pr->dirty)) {
			pr->drain_gen = ++pr->m->pl->dbgen;
			pr->drain_old = pr->refcnt;
		}

		if (mt) prolog_unlock_mod(pr->m->pl, pr->m);
		return;
	}

	reclaim_predicate(q, pr);

	if (mt)
		prolog_unlock_mod(pr->m->pl, pr->m);
}

void leave_predicate(query *q, predicate *pr, uint64_t dbgen, bool is_final)
{
	if (!pr)
		return;

	q->st.iter = NULL;
	q->st.kchain = false;
	uncount_reader(q, pr, dbgen);
}

// The clause of pr's made at generation ref, for the caller to read and then leave_reader(): its predicate is entered,
// or another thread could free it at once.

rule *hold_clause(query *q, predicate *pr, uint64_t ref, reader *in)
{
	*in = (reader){ .pr = pr, .dbgen = count_reader(pr) };

	for (rule *r = pr->head; r; r = r->next) {
		if (!r->dbgen_retracted && (r->dbgen_created == ref))
			return r;
	}

	leave_reader(q, in);
	return NULL;
}

void leave_reader(query *q, const reader *in)
{
	uncount_reader(q, in->pr, in->dbgen);
}

// An unwind's leaves wait for the builtin that threw to return: it may hold a module's lock, and be reading a clause
// one would free. Without the memory to note one, its predicate stays entered.

static void defer_leave(query *q, predicate *pr, uint64_t dbgen)
{
	if (!pr || !dbgen)
		return;

	if (q->left_cnt == q->left_max) {
		const unsigned n = q->left_max ? q->left_max * 2 : 16;
		reader *l = TPL_realloc(q->left, sizeof(*l) * n);

		if (!l)
			return;

		q->left = l;
		q->left_max = n;
	}

	q->left[q->left_cnt++] = (reader){ .pr = pr, .dbgen = dbgen };
	q->deferred_frees = true;
}

static void leave_deferred(query *q)
{
	for (unsigned i = 0; i < q->left_cnt; i++)
		leave_reader(q, &q->left[i]);

	TPL_free(q->left);
	q->left = NULL;
	q->left_cnt = q->left_max = 0;
}

// Free what is on q->dirty and can be proved unreachable now, rather than waiting for the query
// to end. Without this a deterministic loop that retracts accumulates every clause it retracts:
// nothing drains q->dirty until teardown, and only an actual retry drains the undo list.
//
// A clause reaches here already delinked and with no reader inside its predicate, so iteration
// cannot reach it. nothing_binds_into() rules out a binding pointing into its cells. What is left is
// code running out of them, which is this scan. Another thread's query is not scanned, so this only
// runs single-threaded; the concurrent case still waits, as before.

#define PURGE_DIRTY_AT 512
#define PURGE_MAX_STACK 64

static bool clause_holds_instr(const query *q, const clause *cl, const rule *r)
{
	const cell *lo = cl->cells, *hi = cl->cells + cl->cidx;

	if ((q->st.instr >= lo) && (q->st.instr < hi))
		return true;

	for (pl_idx i = 0; i < q->st.fp; i++) {
		const frame *f = GET_FRAME(i);

		if (f->instr && (f->instr >= lo) && (f->instr < hi))
			return true;
	}

	for (pl_idx i = 0; i < q->st.cp; i++) {
		const choice *ch = GET_CHOICE(i);

		if (ch->st.instr && (ch->st.instr >= lo) && (ch->st.instr < hi))
			return true;

		if (ch->st.dbe == r)
			return true;
	}

	return false;
}

// A fact with only atomic arguments can't be bound into, nor can a clause no call has matched, as retract/1 and
// clause/2 match a copy of a compound one; only a clause made in a dynamic predicate has every match touch_rule()'d.
// Neither has a compiled block that could be live: a fact has none, and the other never ran.

static bool nothing_binds_into(const rule *r)
{
	return r->cl.is_purgeable || (r->cl.is_touch_tracked && !touch_load(&r->touch_qid));
}

// A retracted rule on an undo list is freed when backtracking undoes past it, which a
// deterministic loop never does. The undo item's whole action is that free, so releasing it
// early is the same work done sooner - the same two roots have to be ruled out as for
// q->dirty, and index entries are already gone either way, because reclaim_rule() runs
// before leave_predicate() destroys the index.

static void purge_undo_rules(query *q, list *l)
{
	undo_item *u = list_front(l);

	while (u) {
		undo_item *next = list_next(u);

		if (u->is_rule && nothing_binds_into(u->r) && !clause_holds_instr(q, &u->r->cl, u->r)) {
			list_remove(l, u);
			clear_clause(&u->r->cl);
			TPL_free(u->r);
			TPL_free(u);
			q->dirty_cnt--;
		}

		u = next;
	}
}

static void purge_reclaimed(query *q)
{
	// A deep stack makes the scan above dear, and a program with one is not the retract loop
	// this is for. Leave those to teardown rather than pay per clause.

	// Whatever this pass cannot free stays on the list, so the next attempt waits for another
	// PURGE_DIRTY_AT arrivals. Without that, a list of clauses that are all held would have
	// every following goal walking it again.

	q->purge_at = q->dirty_cnt + PURGE_DIRTY_AT;

	if ((q->st.fp > PURGE_MAX_STACK) || (q->st.cp > PURGE_MAX_STACK))
		return;

	const bool mt = q->pl->is_multithreaded;

	purge_undo_rules(q, &q->undo.items);

	for (pl_idx i = 0; i < q->st.cp; i++)
		if (GET_CHOICE(i)->undo)
			purge_undo_rules(q, &GET_CHOICE(i)->undo->items);

	rule *r = list_front(&q->dirty);

	while (r) {
		rule *next = list_next(r);

		if (nothing_binds_into(r) && !clause_holds_instr(q, &r->cl, r)) {
			// reclaim_rule() only drops index entries while the predicate still has clauses,
			// so an index can still name this rule. query_purge_dirty_list() does the same
			// before freeing; skipping it leaves the skiplist pointing into freed cells.

			if (mt) prolog_lock_mod(q->pl, r->owner->m);
			index_remove_clause(r->owner, r);
			if (mt) prolog_unlock_mod(q->pl, r->owner->m);

			list_remove(&q->dirty, r);
			clear_clause(&r->cl);
			TPL_free(r);
			q->dirty_cnt--;
		}

		r = next;
	}

	q->purge_at = q->dirty_cnt + PURGE_DIRTY_AT;
}

static void query_purge_dirty_list(query *q)
{
	unsigned cnt = 0;
	rule *r;
	const bool mt = q->pl->is_multithreaded;

	// q->dirty can mix rules from different predicates/modules, unlike
	// leave_predicate()'s single pr->m - lock per rule's own owner
	// rather than once for the whole pass.

	for (r = list_front(&q->dirty); r; r = list_next(r)) {
		if (mt) prolog_lock_mod(q->pl, r->owner->m);
		index_remove_clause(r->owner, r);
		if (mt) prolog_unlock_mod(q->pl, r->owner->m);
	}

	while ((r = list_pop_front(&q->dirty)) != NULL) {
		clear_clause(&r->cl);
		TPL_free(r);
		cnt++;
	}

	if (cnt && 0)
		printf("*** query_purge_dirty_list %u\n", cnt);
}

static void trim_trail(query *q, bool reused)
{
	pl_idx tp;

	if (q->st.cp)  {
		const choice *ch = GET_CURR_CHOICE();
		tp = ch->st.tp;
	} else
		tp = 0;

	if (tp < q->hook_tp)
		tp = q->hook_tp;

	frame *cf = GET_CURR_FRAME();

	while (q->st.tp > tp) {
		const trail *tr = get_trail(q, q->st.tp - 1);

		// A dead entry stops it too, as one may lie below this frame's tp, where its later entries would then go.

		if ((tr->val_ctx != q->st.cur_ctx) || (is_frame_layout(tr) && !is_frame_chgen(tr)))
			break;

		if (!reused && !is_frame_layout(tr)) {
			const frame *f = GET_FRAME(tr->val_ctx);

			if (f->no_recov) {
				const slot *e = get_slot(q, f, tr->var_num);

				if (is_managed(&e->c))
					break;
			}
		}

		if (cf->trails && (cf->trails != UINT16_MAX))
			cf->trails--;

		pop_trail(q);
	}
}

// Nothing from a run on an earlier page onwards is live once sp falls back to it.

static void rewind_slots(query *q, slot *run)
{
	slot_page *a = q->st.sp_page;

	while ((run < a->slots) || (run > a->end))
		a = a->prev;

	q->st.sp_page = a;
	q->st.sp = run;
}

// Back to frame f's heap mark, releasing what was built since as reuse_frame() does: in the same page too, where the
// next allocation would otherwise write over counted cells, and in an older one, freeing the newer.

static void wind_heap(query *q, const frame *f)
{
	q->st.hp = f->hp;
	q->st.hp_num = f->hp_num;
	trim_heap(q);
}

// Its own trail entries, gone with it: left in, backtracking would release them again into whatever slots lie where
// its did by then. Not past positions an open hook or residue scan holds: there it stays.

static bool drop_frame_entries_moving(query *q, const frame *f)
{
	const pl_ctx ctx = q->st.cur_ctx;
	pl_idx w = f->tp;

	if (q->st.cp && (GET_CURR_CHOICE()->st.tp > w))
		w = GET_CURR_CHOICE()->st.tp;

	while ((w < q->st.tp) && (get_trail(q, w)->val_ctx != ctx))
		w++;

	if (w == q->st.tp)
		return true;

	if ((w < q->hook_tp) || q->residue_depth || q->residue_sticky)
		return false;

	for (pl_idx r = w, end = q->st.tp; r < end; r++) {
		const trail *tr = get_trail(q, r);

		if ((tr->val_ctx != ctx) && !is_dead_trail(tr))
			*get_trail(q, w++) = *tr;
	}

	while (q->st.tp > w)
		pop_trail(q);

	return true;
}

// Those near the top move out and the rest die where they lie: moving all above each, which deeper calls can leave
// many of, made deep recursion quadratic. The count says when all are found.

static bool drop_frame_entries(query *q, const frame *f)
{
	if (!f->trails)
		return true;

	const pl_ctx ctx = q->st.cur_ctx;
	pl_idx w = f->tp;

	if (q->st.cp && (GET_CURR_CHOICE()->st.tp > w))
		w = GET_CURR_CHOICE()->st.tp;

	if ((w < q->hook_tp) || q->residue_depth || q->residue_sticky)
		return drop_frame_entries_moving(q, f);

	if (w >= q->st.tp)
		return true;

	// Within reach of the top, which grows with the entries it made, as many as are there move out.

	unsigned left = f->trails == UINT16_MAX ? UINT_MAX : f->trails;
	const pl_idx reach = 64 + 4 * (pl_idx)f->trails;
	const pl_idx top = (q->st.tp - w) > reach ? q->st.tp - reach : w;
	pl_idx to = top;

	for (pl_idx r = top, end = q->st.tp; r < end; r++) {
		const trail *tr = get_trail(q, r);

		if (tr->val_ctx == ctx) {
			if (left)
				left--;

			continue;
		}

		if (is_dead_trail(tr))
			continue;

		if (to != r)
			*get_trail(q, to) = *tr;

		to++;
	}

	while (q->st.tp > to)
		pop_trail(q);

	// From both ends: those made before its calls lie low, those made after high.

	for (pl_idx lo = w, hi = top; left && (lo < hi); ) {
		trail *tr = get_trail(q, lo++);

		if (tr->val_ctx == ctx) {
			kill_trail(tr);
			left--;
		}

		if (!left || (lo == hi))
			break;

		tr = get_trail(q, --hi);

		if (tr->val_ctx == ctx) {
			kill_trail(tr);
			left--;
		}
	}

	return true;
}

static void trim_frame(query *q, const frame *f)
{
	for (unsigned i = 0; i < f->actual_slots; i++) {
		slot *e = get_slot(q, f, i);
		cell *c = &e->c;
		unshare_cell(c);
		memset(e, 0, sizeof(slot));
	}

	if ((size_t)(q->st.sp - q->st.sp_page->slots) >= f->actual_slots)
		q->st.sp -= f->actual_slots;
	else
		rewind_slots(q, f->slots);

	q->st.fp = q->st.cur_ctx;
}

// Backtracking to a choice discards the frames made since. trim_trail() dropped their own variables' entries once each
// head matched, so the counted values their slots still hold go here, after undo_me() has released the trailed ones.

static void release_frames(query *q, pl_ctx from)
{
	if (q->managed_hi <= from)
		return;

	for (pl_ctx i = from; i < q->st.fp; i++) {
		frame *f = GET_FRAME(i);

		if (!f->holds_managed)
			continue;

		f->holds_managed = false;

		for (unsigned j = 0; j < f->actual_slots; j++) {
			slot *e = get_slot(q, f, j);

			if (is_managed(&e->c)) {
				unshare_cell_(&e->c);
				memset(e, 0, sizeof(slot));
			}
		}
	}

	q->managed_hi = from;
}

bool add_trail(query *q, pl_ctx c_ctx, unsigned c_var_nbr, cell *attrs)
{
	if (!check_trail(q))
		return false;

	trail *tr = q->trail_next++;
	q->st.tp++;

	if (q->st.tp > q->hw_trails)
		q->hw_trails = q->st.tp;

	tr->val_ctx = c_ctx;
	tr->var_num = c_var_nbr;
	tr->attrs = attrs;

	if (!is_global_ctx(c_ctx)) {
		frame *f = GET_FRAME(c_ctx);

		if (f->trails != UINT16_MAX)
			f->trails++;
	}

	// '$list_attributed'/2 reads entries back from a mark by frame index, so while a mark awaits it, keep the frame.

	if ((q->residue_depth || q->residue_sticky) && !(c_var_nbr & TRAIL_FRAME_LAYOUT))
		pin_frame(q, c_ctx);

	return true;
}

void undo_me(query *q)
{
	q->total_retries++;
	const choice *ch = GET_CURR_CHOICE();

	while (q->st.tp > ch->st.tp) {
		const trail *tr = pop_trail(q);

		// A frame made before the choice outlives it: its count drops, or each retry would leave it higher.

		if ((tr->val_ctx < ch->st.fp) && !is_global_ctx(tr->val_ctx)) {
			frame *fc = GET_FRAME(tr->val_ctx);

			if (fc->trails && (fc->trails != UINT16_MAX))
				fc->trails--;
		}

		if (is_frame_layout(tr)) {
			// A frame backtracking discards needs no layout, and may be a later call's with the index: keep that one's.

			if (tr->val_ctx >= ch->st.fp)
				continue;

			frame *fl = GET_FRAME(tr->val_ctx);

			// A choice older than the call the frame was in then, being of an older generation, has nothing to go back to in it.

			if (is_frame_chgen(tr)) {
				const uint64_t was = ((uint64_t)(tr->var_num & (TRAIL_FRAME_CHGEN-1)) << 32) | (uint32_t)(uintptr_t)tr->attrs;

				if (was <= ch->gen)
					fl->chgen = was;

				continue;
			}

			fl->actual_slots = tr->var_num & ~TRAIL_FRAME_LAYOUT;
			fl->ovf = tr->attrs ? (slot*)tr->attrs : q->slot_pages->slots;

			// Without an overflow run a frame's slots are all initial ones.

			if (!tr->attrs)
				fl->initial_slots = fl->actual_slots;

			continue;
		}

		const frame *f = GET_FRAME(tr->val_ctx);
		slot *e;

		// An entry can name a slot its frame no longer has, when a smaller frame took the index: that slot was
		// released already and backtracking discards the frame, so skip it rather than reach into the overflow area.

		if (tr->var_num < f->initial_slots)
			e = f->slots + tr->var_num;
		else if (tr->var_num < f->actual_slots)
			e = f->ovf + (tr->var_num - f->initial_slots);
		else
			continue;

		cell *c = &e->c;
		unshare_cell(c);
		memset(e, 0, sizeof(slot));
		c->val_attrs = trail_attrs(tr);
	}

	if (q->st.tp <= q->before_hook_tp)
		q->run_hook = false;
}

static void try_me(query *q, unsigned num_vars)
{
	frame *f = GET_NEW_FRAME();
	f->initial_slots = f->actual_slots = num_vars;
	f->heap_pinned = f->holds_managed = false;
	f->trails = 0;
	q->try_tp = q->st.tp;
	q->total_matches++;

	for (unsigned i = 0; i < num_vars; i++) {
		slot *e = get_slot(q, f, i);
		memset(e, 0, sizeof(slot));
	}
}

// Skip the branch join points compile_term() emits on the way to the
// clause end: a bare `true` landing, or a forward `$jump` to one. Both
// are no-ops for machine state (bif_sys_jump_1 only moves q->st.instr),
// so a goal followed by nothing but these is followed by nothing.
// is_end() on the result means the clause is over.

static const cell *skip_landings(const cell *c)
{
	while (!is_end(c)) {
		if (!is_interned(c))
			break;

		if ((c->val_off == g_true_s) && !get_arity(c))
			c += c->num_cells;						// landing
		else if ((c->val_off == g_sys_jump_s) && (get_arity(c) == 1)
			&& is_smallint(c+1) && (get_smallint(c+1) > 0))
			c += get_smallint(c+1);					// jump to a landing
		else
			break;
	}

	return c;
}

// The new frame keeps where its call returns to, and the module, caller_mid, it returns in: kept by the call, not by
// the caller's frame, which later calls would overwrite, so that a call resumed by backtracking returns in its own.

static void push_frame(query *q, bool vetoed, uint32_t caller_mid)
{
	const frame *f_cur = GET_CURR_FRAME();
	frame *f_new = GET_NEW_FRAME();
	const cell *next_cell = skip_landings(q->st.instr + q->st.instr->num_cells);

	// Avoid long chains of useless returns...

	if (q->pl->opt && is_end(next_cell) && !next_cell->ret_instr) {
		f_new->prev = f_cur->prev;
		f_new->instr = f_cur->instr;
		f_new->mid = f_cur->mid;
	} else {
		f_new->prev = q->st.cur_ctx;
		f_new->instr = q->st.instr;
		f_new->mid = caller_mid;
	}

	f_new->ovf = q->slot_pages->slots;
	f_new->tp = GET_CURR_CHOICE()->st.tp;
	f_new->no_recov = q->no_recov;
	f_new->tail_vetoes = vetoed ? f_cur->tail_vetoes + (f_cur->tail_vetoes < 15) : 0;
	f_new->chgen = ++q->chgen;
	f_new->hp = q->st.hp;
	f_new->hp_num = q->st.hp_num;
	q->st.sp += f_new->actual_slots;
	q->st.cur_ctx = q->st.fp;
	q->st.fp++;

	if (q->st.fp > q->hw_frames)
		q->hw_frames = q->st.fp;

	check_slots_highwater(q);
}

// A reused frame whose run is on a page before sp's restarts it at that page's start: nothing live lies past the old run.

static void restart_run(query *q, frame *f)
{
	slot_page *a = q->st.sp_page->prev;

	while ((f->slots < a->slots) || (f->slots > a->end)) {
		a->used = 0;
		a = a->prev;
	}

	a->used = f->slots - a->slots;
	q->st.sp_page->base = a->base + a->used;
	f->slots = q->st.sp_page->slots;
}

// The entries from w naming the frame a last call reuses or the new one it ends, but for layouts: as in
// drop_frame_entries(), those near the top move out and the rest die where they lie, the counts saying when all are
// found. Moving all above w made a deep recursion quadratic, as each last call passed over what deeper calls left.
// One naming the new frame's index from before try_me(), left by a frame that had the index, is dropped if passed but
// not counted, as its count doesn't include it.

static void drop_reused_entries(query *q, const frame *f_cur, const frame *f_new, pl_idx w)
{
	const pl_ctx c1 = q->st.cur_ctx, c2 = q->st.fp;

	if (w >= q->st.tp)
		return;

	if (q->residue_depth || q->residue_sticky) {
		for (pl_idx r = w, end = q->st.tp; r < end; r++) {
			const trail *tr = get_trail(q, r);

			if (is_dead_trail(tr))
				continue;

			if ((!is_frame_layout(tr) || is_frame_chgen(tr)) && ((tr->val_ctx == c1) || (tr->val_ctx == c2)))
				continue;

			if (w != r)
				*get_trail(q, w) = *tr;

			w++;
		}

		while (q->st.tp > w)
			pop_trail(q);

		return;
	}

	const bool unknown = (f_cur->trails == UINT16_MAX) || (f_new->trails == UINT16_MAX);
	unsigned left = unknown ? UINT_MAX : (unsigned)f_cur->trails + f_new->trails;

	if (!left)
		return;

	const pl_idx reach = 64 + 4 * ((pl_idx)f_cur->trails + f_new->trails);
	const pl_idx top = (q->st.tp - w) > reach ? q->st.tp - reach : w;
	pl_idx to = top;

	for (pl_idx r = top, end = q->st.tp; r < end; r++) {
		const trail *tr = get_trail(q, r);

		if (is_dead_trail(tr))
			continue;

		if ((tr->val_ctx == c1) || (tr->val_ctx == c2)) {
			if (left && ((tr->val_ctx == c1) || (r >= q->try_tp)))
				left--;

			if (!is_frame_layout(tr) || is_frame_chgen(tr))
				continue;
		}

		if (to != r)
			*get_trail(q, to) = *tr;

		to++;
	}

	while (q->st.tp > to)
		pop_trail(q);

	for (pl_idx lo = w, hi = top; left && (lo < hi); ) {
		pl_idx r = lo++;
		trail *tr = get_trail(q, r);

		if ((tr->val_ctx == c1) || (tr->val_ctx == c2)) {
			if ((tr->val_ctx == c1) || (r >= q->try_tp))
				left--;

			if (!is_frame_layout(tr) || is_frame_chgen(tr))
				kill_trail(tr);
		}

		if (!left || (lo == hi))
			break;

		r = --hi;
		tr = get_trail(q, r);

		if ((tr->val_ctx == c1) || (tr->val_ctx == c2)) {
			if ((tr->val_ctx == c1) || (r >= q->try_tp))
				left--;

			if (!is_frame_layout(tr) || is_frame_chgen(tr))
				kill_trail(tr);
		}
	}
}

// Note: TCO's clause might not be the caller clause, nor even the caller's
// predicate... hence passing num_vars.

static void reuse_frame(query *q, unsigned num_vars, unsigned barriers)
{
	// The barriers of the calls this one ends, as call/N's (is_last_call())

	while (barriers--)
		drop_choice(q);

	// Release all the current frame's slots before copying: the new frame's can overlap them...

	const frame *f_new = GET_NEW_FRAME();
	frame *f_cur = GET_CURR_FRAME();

	for (unsigned i = 0; i < f_cur->actual_slots; i++) {
		slot *e = get_slot(q, f_cur, i);

		if (is_managed(&e->c)) {
			unshare_cell_(&e->c);
			memset(e, 0, sizeof(slot));
		}
	}

	f_cur->initial_slots = f_cur->actual_slots = num_vars;
	f_cur->no_recov = false;
	f_cur->heap_pinned = f_new->heap_pinned;
	f_cur->holds_managed = f_new->holds_managed;

	if ((f_cur->slots < q->st.sp_page->slots) || (f_cur->slots > f_new->slots))
		restart_run(q, f_cur);

	slot *to = f_cur->slots;
	slot *from = f_new->slots;

	// A move, not a copy: an old trail entry naming the index the new frame had must find no counted value left past
	// this frame to release again. Released slots are left empty for the same reason, as trim_frame() leaves them.

	const slot *to_end = to + num_vars;

	for (unsigned i = 0; i < num_vars; i++) {
		to[i] = from[i];

		if (((from + i) >= to_end) && is_managed(&from[i].c))
			memset(from + i, 0, sizeof(slot));
	}

	// Every choicepoint left is older than this frame (commit_any_choices()), so backtracking discards it and
	// release_frames() frees what it holds: drop the entries naming it or the new frame, or a loop passing a counted
	// value piles up one a call. Only from where this frame's call began: no entry before that can name them, nor
	// below an open post-unify hook's, which it reads back by position.

	pl_idx w = f_cur->tp;

	if ((q->st.cp > 1) && (w < GET_CHOICE(q->st.cp - 2)->st.tp))
		w = GET_CHOICE(q->st.cp - 2)->st.tp;

	if (w < q->hook_tp)
		w = q->hook_tp;

	drop_reused_entries(q, f_cur, f_new, w);
	f_cur->tp = q->st.tp;
	f_cur->trails = 0;
	q->st.sp = f_cur->slots + f_cur->actual_slots;
	check_slots_highwater(q);
	q->st.dbe->tcos++;
	q->total_tcos++;
	q->st.hp = f_cur->hp;
	q->st.hp_num = f_cur->hp_num;
	trim_heap(q);
}

// Does a slot of the new frame refer to a term that reusing this frame would trim from the heap? A term
// built here can carry an older context (=../2 does that), which set_var() cannot tell from the context.

static bool refs_trimmed_heap(const query *q, const frame *f, unsigned num_vars)
{
	const page *a = q->heap_pages;

	if (!a || ((a->num < f->hp_num) && (a->idx <= f->hp)))
		return false;

	const frame *f_new = GET_NEW_FRAME();

	for (unsigned i = 0; i < num_vars; i++) {
		const cell *c = &get_slot(q, f_new, i)->c;

		if (is_indirect(c) && is_heap_since(q, f, c->val_ptr))
			return true;
	}

	return false;
}

static bool commit_any_choices(const query *q, unsigned skip)
{
	if (q->st.cp <= skip)
		return false;

	const choice *ch = GET_CHOICE(q->st.cp - 1 - skip);

	// The clause's own alternatives carry its frame's generation: reusing the frame would put them in reach of the callee's cut.

	return (ch->st.fp >= q->st.fp) || (ch->gen >= GET_CURR_FRAME()->chgen);
}

// Does nothing but end this frame follow c? Landings, $module restores and the return cells that end a body run off
// the heap do nothing once nothing else runs here, as returning restores what they would. A $drop_barrier is passed,
// counted in barriers, for reuse_frame() to drop that barrier, which is_last_call() checks is the one it finds.

bool leads_to_frame_end(const cell *c, unsigned *barriers)
{
	unsigned n = 0;

	for (;;) {
		c = skip_landings(c);

		if (is_end(c)) {
			if (!c->ret_instr)
				break;

			c = c->ret_instr;
			continue;
		}

		if (!is_interned(c))
			return false;

		if (c->val_off == g_sys_drop_barrier_s)
			n++;
		else if (c->val_off != g_sys_module_s)
			return false;

		c += c->num_cells;
	}

	if (barriers)
		*barriers = n;

	return true;
}

// The callee's clause choice is on top. Under it must lie the barriers the continuation drops, made in this frame:
// commit_any_choices() then looks past them, and a choice still between them refuses.

static bool is_last_call(const query *q, unsigned *barriers)
{
	if (!leads_to_frame_end(q->st.instr + q->st.instr->num_cells, barriers))
		return false;

	if (q->st.cp < (*barriers + 1))
		return false;

	for (unsigned i = 0; i < *barriers; i++) {
		const choice *ch = GET_CHOICE(q->st.cp - 2 - i);

		if (!ch->barrier || (ch->st.cur_ctx != q->st.cur_ctx))
			return false;
	}

	return true;
}

// A tail call head unification vetoed goes ahead once what it referred to is copied out of this frame. That costs more
// than the frame, which returning soon frees, so it waits for a run of them: a loop.

#define TAIL_COPY_AFTER 4

// The body (or NULL if not compiled) and num_vars are as match_head() read them, for the frame it made.

static void commit_frame(query *q, cell *body, unsigned num_vars, bool head_has_vars)
{
	q->st.dbe->matched++;
	q->total_matched++;

	clause *cl = &q->st.dbe->cl;
	frame *f = GET_CURR_FRAME();
	const uint32_t caller_mid = q->call_mid = q->st.mid;

	bool is_det = !head_has_vars && cl->is_unique
		&& !q->st.pr->is_var_in_head && !q->st.pr->is_var_in_first_arg
		&& !q->st.pr->is_var_in_idx2_arg;

	// A hook woken by the head match runs after this and may fail, so only is_det and has_next_key(), which judge the
	// goal as called, may drop the clause choice before it has.

	bool last_match = is_det || !has_next_key(q)
		|| (!q->run_hook && cl->is_first_cut);
	bool tco = false;
	unsigned barriers = 0;
	const bool tail = last_match && is_tail_call(q->st.instr);
	const bool vetoed = tail && q->no_tco;

#if 0
	if (last_match) {
		fprintf(stderr, "*** q->no_recov=%d, last_match=%d %s/%u, q->st.cur_ctx=%u,q->st.fp=%u\n",
			q->no_recov, last_match,
			C_STR(q, q->st.key), get_arity(q->st.key),
			q->st.cur_ctx, q->st.fp
			);
	}
#endif

	// A frame whose heap another frame now points into cannot be
	// reused: reuse_frame() winds hp back to this frame's own base and
	// trims, which would take those cells with it. q->no_recov cannot
	// carry that on its own - the next unify() clears it, and head
	// unification of this very call is one - so set_var() pins the
	// frame and the pin is what is read here. f->no_recov is not, it
	// being set by every if-then-else, \+, ignore/1 and \= as well
	// (docs/tco-then-branch-report.md, 3), which would cost those
	// their TCO.
	//
	// Frame 0 is never reused: it holds the query's own variables, which
	// the toplevel prints, and a caller reads, once the query is done.
	//
	// Nor is a frame whose head bound an attributed variable: the hook
	// still to run reads that binding back from the trail, in a slot of
	// this frame or the new one, and reuse would overwrite or drop it.

	if (tail
		&& !q->no_recov && (!vetoed || (f->tail_vetoes >= TAIL_COPY_AFTER))
		&& !q->run_hook
		&& !f->heap_pinned
		&& q->st.cur_ctx
		&& (q->st.fp == (q->st.cur_ctx + 1))
		) {
		tco = is_last_call(q, &barriers)
			&& !commit_any_choices(q, barriers + 1)
			&& (!vetoed || globalize_tail_call(q, num_vars))
			&& !refs_trimmed_heap(q, f, num_vars);

#if 0
		cell *head = get_head(cl->cells);

		fprintf(stderr,
			"*** %s/%u tco=%d,q->no_recov=%d,last_match=%d,is_det=%d,"
			"num_vars=%u,f->initial_slots=%u/%u\n",
			C_STR(q, head), get_arity(head),
			tco, q->no_recov, last_match, is_det,
			num_vars, f->initial_slots, f->actual_slots);
#endif
	}

	if (!q->st.dbe->owner->is_builtin) {
		q->st.m = q->st.dbe->owner->m;
		q->st.mid = q->st.dbe->owner->mid;
	}

	const bool reused = tco && q->pl->opt;

	// No EXIT port for a reused frame: the calls sharing it get one, from resume_frame(), when they are done. It returns
	// where it did, and in the module it did.

	if (reused)
		reuse_frame(q, num_vars, barriers);
	else
		push_frame(q, vetoed, caller_mid);

	// Read what we still need out of cl BEFORE giving up the reference.
	// leave_predicate() may take the refcount to zero and reclaim, and a
	// concurrent purge can free this very clause the moment it does -
	// leaving the continuation to be read out of freed memory.

	cell *next_instr = body ? body : get_body(cl->cells);
	if (!next_instr) next_instr = cl->cells + (cl->cidx-1);

	if (last_match) {
		leave_predicate_and_drop(q, q->st.pr, false);
		trim_trail(q, reused);


	} else {
		choice *ch = GET_CURR_CHOICE();
		ch->st.dbe = q->st.dbe;
		ch->gen = q->chgen;
	}

	q->st.instr = next_instr;
	q->st.iter = NULL;
}

static void undo_list_drain(undo_list *l)
{
	undo_item *u;

	while ((u = list_pop_back(&l->items)) != NULL) {
		if (u->is_gvar) {
			gvar_undo(u->tptr, u->key, u->gvar_id);
			TPL_free(u->key);
		} else if (u->is_bboard) {
			prolog_lock(u->m->pl);
			sl_del(u->m->keyval, u->key);
			prolog_unlock(u->m->pl);
			TPL_free(u->key);
		} else if (u->is_mmap)
			stream_unmap(u->addr, u->mmap_len);
		else if (u->is_rule) {
			clear_clause(&u->r->cl);
			TPL_free(u->r);
		} else {
			unshare_cells(u->c, u->c->num_cells);
			TPL_free(u->c);
		}

		TPL_free(u);
	}

	l->num_cells = 0;
}

// Release the prefetch a choicepoint owns.
//
// run_state is snapshotted whole into every choice raised after
// find_key(), so the handle is aliased by all of them and only the
// choice it was built for may free it. iter_owner names that slot, and a
// choice's slot is simply its own index - which is why this takes the
// choice rather than a caller-computed cp. The three call sites had
// spelled that index two different ways (q->st.cp in retry_choice, where
// the decrement comes after; q->st.cp - 1 in drop_choice, where it comes
// before), which looked like a discrepancy and was not.

static void release_prefetch(query *q, choice *ch, pl_idx cp)
{
	if (!ch->st.iter || (ch->st.iter_owner != cp))
		return;

	// q->st may still alias it - defuse before the free.

	if (q->st.iter == ch->st.iter)
		q->st.iter = NULL;

	sl_done(ch->st.iter);
	ch->st.iter = NULL;
}

// Let go of what a popped choice held that is not to be retried

void abandon_choice(query *q, choice *ch, pl_idx cp)
{
	release_prefetch(q, ch, cp);

	if (ch->owns_pr && g_unwinding)
		defer_leave(q, ch->st.pr, ch->st.pr_dbgen);
	else if (ch->owns_pr)
		leave_predicate(q, ch->st.pr, ch->st.pr_dbgen, true);
}

int retry_choice(query *q)
{
	while (q->st.cp) {
		undo_me(q);
		pl_idx cp = q->st.cp - 1;
		choice *ch = GET_CURR_CHOICE();
		release_frames(q, ch->st.fp);
		pop_choice(q);
		if (ch->undo)
			undo_list_drain(ch->undo);

		if (q->num_marks)
			unmark_shifts(q, ch->pushgen);

		q->st = ch->st;
		running_module(q);
		q->residue_depth = ch->residue_depth;
		q->hook_tp = ch->hook_tp;

		frame *f = GET_CURR_FRAME();
		f->dbgen = ch->dbgen;
		f->chgen = ch->chgen;
		f->initial_slots = ch->initial_slots;
		f->actual_slots = ch->actual_slots;
		f->ovf = ch->ovf;
		f->slots = ch->slots;

		if (ch->reset)
			continue;

		// Every choice carries the st.pr current when it was pushed, but only a clause matcher's entered it.

		if (ch->catchme_exception || ch->fail_on_retry) {
			abandon_choice(q, ch, cp);
			continue;
		}

		// Below noretry_cp only a cleanup is retried, and its own choices, pushed from its index up, retry as usual.

		if (q->noretry && (cp < q->noretry_cp)) {
			if (!ch->register_cleanup) {
				abandon_choice(q, ch, cp);
				continue;
			}

			q->noretry_cp = cp;
			q->cleanup_due = true;
		}

		trim_heap(q);
		trim_gheap(q);

		if (ch->rerun_on_retry)
			return -2;

		if (ch->succeed_on_retry) {
			q->st.instr += ch->skip;
			return ch->skip ? -2 : -1;
		}

		return 1;
	}

	trim_heap(q);
	trim_gheap(q);
	return 0;
}

void drop_choice(query *q)
{
	if (!q->st.cp)
		return;

	pl_idx cp = q->st.cp - 1;
	choice *ch = GET_CHOICE(cp);

	release_prefetch(q, ch, cp);

	// All at once, as a nest of choices each with items would otherwise move them all again at each level.

	if (ch->undo && list_count(&ch->undo->items)) {
		undo_list *undo = q->st.cp > 1 ? choice_undo(GET_PREV_CHOICE()) : &q->undo;

		if (!undo)
			undo = &q->undo;

		list_append(&undo->items, &ch->undo->items);
		undo->num_cells += ch->undo->num_cells;
		ch->undo->num_cells = 0;
	}

	pop_choice(q);
}

// Like the others that push one, false if out of memory, for the caller to raise: a caught error comes back true

bool push_choice(query *q)
{
	if (!check_choice(q))
		return false;

	const frame *f = GET_CURR_FRAME();
	choice *ch = q->choice_next++;
	ch->skip = 0;
	ch->st = q->st;
	ch->residue_depth = q->residue_depth;
	ch->hook_tp = q->hook_tp;
	ch->pushgen = ++q->push_clock;
	q->st.cp++;

	if (q->st.cp > q->hw_choices)
		q->hw_choices = q->st.cp;

	if (ch->undo) {
		list_init(&ch->undo->items);
		ch->undo->num_cells = 0;
	}

	ch->dbgen = f->dbgen;
	ch->chgen = ch->gen = f->chgen;
	ch->initial_slots = f->initial_slots;
	ch->actual_slots = f->actual_slots;
	ch->ovf = f->ovf;
	ch->slots = f->slots;

	ch->catchme_retry =
		ch->catchme_exception = ch->barrier = ch->register_cleanup =
		ch->block_catcher = ch->fail_on_retry =
		ch->succeed_on_retry = ch->reset = ch->owns_pr = ch->rerun_on_retry = ch->is_cut = false;

	return true;
}

bool push_succeed_on_retry(query *q, pl_idx skip)
{
	if (!push_choice(q))
		return false;

	choice *ch = GET_CURR_CHOICE();
	ch->succeed_on_retry = true;
	ch->skip = skip;
	return true;
}

// A barrier is used when making a call, it sets a new
// choice generation so that normal cuts are contained.

bool push_barrier(query *q)
{
	if (!push_choice(q))
		return false;

	choice *ch = GET_CURR_CHOICE();
	frame *f = GET_CURR_FRAME();
	ch->gen = f->chgen = ++q->chgen;
	ch->barrier = true;
	return true;
}

bool push_succeed_on_retry_with_barrier(query *q, pl_idx skip)
{
	if (!push_barrier(q))
		return false;

	choice *ch = GET_CURR_CHOICE();
	ch->succeed_on_retry = true;
	ch->skip = skip;
	return true;
}

bool push_fail_on_retry_with_barrier(query *q)
{
	if (!push_barrier(q))
		return false;

	choice *ch = GET_CURR_CHOICE();
	ch->fail_on_retry = true;
	return true;
}

// The captures open on q, as many as a uint8_t holds.

uint8_t open_captures(const query *q)
{
	uint8_t n = 0;

	for (const capture *c = q->captures; c && (n < UINT8_MAX); c = c->prev)
		n++;

	return n;
}

bool push_reset_handler(query *q)
{
	if (!push_fail_on_retry_with_barrier(q))
		return false;

	choice *ch = GET_CURR_CHOICE();
	ch->reset = true;
	ch->capture_depth = open_captures(q);
	return true;
}

bool push_catcher(query *q, enum q_retry retry)
{
	if (!push_barrier(q))
		return false;

	choice *ch = GET_CURR_CHOICE();

	if (retry == QUERY_RETRY)
		ch->catchme_retry = true;
	else if (retry == QUERY_EXCEPTION)
		ch->catchme_exception = true;

	rearm_oom_reserve(q);

	return true;
}

// Have backtracking put back how far a cut in this frame reached, for the choices made since the call that set it

bool trail_chgen(query *q, pl_ctx ctx, uint64_t was)
{
	return add_trail(q, ctx, TRAIL_FRAME_LAYOUT | TRAIL_FRAME_CHGEN | (uint32_t)(was >> 32), (cell*)(uintptr_t)(uint32_t)was);
}

// If the call is det then the barrier can be dropped. False if out of memory.

bool drop_barrier(query *q, pl_idx cp)
{
	if ((q->st.cp-1) != cp) {
		if (cp >= q->st.cp)
			return true;

		// The call's choices still need the barrier, but a cut after the call must reach the caller's. Going back into one
		// has to undo that, for a cut still to come in the call: a choice does so for the frame it was made in alone.

		frame *f = GET_CURR_FRAME();
		const uint64_t was = f->chgen;
		f->chgen = GET_CHOICE(cp)->chgen;

		if ((was == f->chgen) || ((q->st.cp == (cp+2)) && (GET_CURR_CHOICE()->st.cur_ctx == q->st.cur_ctx)))
			return true;

		return trail_chgen(q, q->st.cur_ctx, was);
	}

	const choice *ch = GET_CURR_CHOICE();
	frame *f = GET_CURR_FRAME();
	f->chgen = ch->chgen;
	drop_choice(q);
	return true;
}

static void drop_cut_frames(query *q);
static void collapse_cut_frame(query *q);

// False, or true with q->did_throw if it was caught, if out of memory to run a cleanup

bool cut(query *q)
{
	const frame *f = GET_CURR_FRAME();

	while (q->st.cp) {
		choice *ch = GET_CURR_CHOICE();

		// A normal cut can't break out of a barrier...

		if (ch->barrier) {
			if (ch->gen <= f->chgen)
				break;
		} else {
			if (ch->gen < f->chgen)
				break;
		}

		// Done...

		if (ch->owns_pr)
			leave_predicate(q, ch->st.pr, ch->st.pr_dbgen, false);

		drop_choice(q);

		if (ch->register_cleanup && !ch->fail_on_retry) {
			cell *c = FIRST_ARG(ch->st.instr);
			pl_ctx c_ctx = ch->st.cur_ctx;
			c = deref(q, c, c_ctx);
			c_ctx = q->latest_ctx;

			if (q->noretry && (q->st.cp < q->noretry_cp))
				q->noretry_cp = q->st.cp;		// the cleanup's own choices retry as usual

			// The frames go when the ! do_cleanup() appends comes back here, once the cleanup has run in one of them.

			return do_cleanup(q, c, c_ctx, ch->st.mid);
		}
	}

	drop_cut_frames(q);
	collapse_cut_frame(q);
	return true;
}

static bool resume_any_choices(const query *q, const frame *f)
{
	if (!q->st.cp)
		return false;

	const choice *ch = GET_CURR_CHOICE();
	return ch->gen >= f->chgen;
}

// How many slots lie from run up to sp, over the pages between less their skipped tails; false if run is on none.

static bool slots_since(const query *q, const slot *run, pl_idx *n)
{
	const slot_page *a = q->st.sp_page;

	if ((run >= a->slots) && (run <= q->st.sp)) {
		*n = (pl_idx)(q->st.sp - run);
		return true;
	}

	pl_idx total = (pl_idx)(q->st.sp - a->slots);

	for (a = a->prev; a; a = a->prev) {
		const slot *end = a->slots + a->used;

		if ((run >= a->slots) && (run <= end)) {
			*n = total + (pl_idx)(end - run);
			return true;
		}

		total += a->used;
	}

	return false;
}

// Free frames lo and up, finished with: only with their slots lying together on top, maybe over pages (#1210), as a
// frame below made current since may have put an overflow run among them.

static bool free_frames_from(query *q, pl_ctx lo)
{
	const frame *base = GET_FRAME(lo);
	pl_idx n = 0, have;

	for (pl_ctx i = lo; i < q->st.fp; i++)
		n += GET_FRAME(i)->actual_slots;

	if (!slots_since(q, base->slots, &have) || (have != n))
		return false;

	for (pl_ctx i = lo; i < q->st.fp; i++) {
		const frame *g = GET_FRAME(i);

		for (unsigned j = 0; j < g->actual_slots; j++) {
			slot *e = get_slot(q, g, j);
			unshare_cell(&e->c);
			memset(e, 0, sizeof(slot));
		}
	}

	// Their trail entries only ever released what their slots held, done just now, and all come after these frames'
	// calls began and after the newest choicepoint: backtracking must not release it again into whoever takes the index.

	pl_idx w = GET_FRAME(lo)->tp;

	if (q->st.cp && (GET_CURR_CHOICE()->st.tp > w))
		w = GET_CURR_CHOICE()->st.tp;

	for (pl_idx r = w, end = q->st.tp; r < end; r++) {
		const trail *tr = get_trail(q, r);

		if (((tr->val_ctx >= lo) && (tr->val_ctx < q->st.fp)) || is_dead_trail(tr))
			continue;

		if (w != r)
			*get_trail(q, w) = *tr;

		w++;
	}

	while (q->st.tp > w)
		pop_trail(q);

	q->total_recovs += q->st.fp - lo;
	rewind_slots(q, base->slots);
	q->st.fp = lo;
	return true;
}

// A frame is finished with once it returns, and so is everything made after it and every frame it was called past on the
// way, being returned to by nothing: free the lot, down to the first one something older holds or a choicepoint may
// resume (docs/DESIGN-global-vars.md). Frames returning into their callers never left these behind; those whose calls
// skipped them did, and stranded everything under them.

static bool drop_frames(query *q, const frame *f)
{
	// An open attribute hook and residue scans hold trail positions, which dropping these frames' entries would move.

	if (q->hook_tp || q->residue_depth || q->residue_sticky)
		return false;

	for (pl_ctx i = q->st.cur_ctx + 1; i < q->st.fp; i++) {
		if (GET_FRAME(i)->no_recov)
			return false;
	}

	const pl_ctx floor_ctx = q->st.cp ? GET_CURR_CHOICE()->st.fp : FIRST_STACK_FRAME;
	pl_ctx lo = q->st.cur_ctx;

	while (((lo - 1) > f->prev) && ((lo - 1) >= floor_ctx) && ((lo - 1) >= FIRST_STACK_FRAME)
		&& !GET_FRAME(lo - 1)->no_recov)
		lo--;

	if ((lo == q->st.cur_ctx) && (q->st.fp == (q->st.cur_ctx + 1)))
		return false;

	if (!free_frames_from(q, lo))
		return false;

	wind_heap(q, f);
	return true;
}

// A cut that leaves no choicepoint made since the frames above this one leaves nothing to resume them, and nothing
// returns to a frame above the current one: free them as drop_frames() does, but not the heap, as this clause carries
// on and may hold terms built since. Not under an open hook or residue scan, nor past a pinned frame.

static void drop_cut_frames(query *q)
{
	const pl_ctx lo = (q->st.cur_ctx + 1) > FIRST_STACK_FRAME ? (q->st.cur_ctx + 1) : FIRST_STACK_FRAME;

	if ((q->st.fp <= lo) || !q->pl->opt)
		return;

	if (q->st.cp && (GET_CURR_CHOICE()->st.fp > lo))
		return;

	if (q->hook_tp || q->residue_depth || q->residue_sticky)
		return;

	for (pl_ctx i = lo; i < q->st.fp; i++) {
		if (GET_FRAME(i)->no_recov)
			return;
	}

	free_frames_from(q, lo);
}

// Whether frame g holds an attributed variable.

static bool frame_attributed(query *q, const frame *g)
{
	for (unsigned j = 0; j < g->actual_slots; j++) {
		const cell *c = &get_slot(q, g, j)->c;

		if (is_empty(c) && c->val_attrs)
			return true;
	}

	return false;
}

// A call that left a choice for later clauses took a frame of its own though it ended its caller's (push_frame() sets it
// to return past them): with the choice cut, nothing resumes the frames in between. Move this one down over them, as
// reuse_frame() does for a tail call, once what its slots refer to in them or on the heap since is copied out. Not
// under an open hook or residue scan, past a pinned frame, nor while this clause runs off the heap the move winds back.

static void collapse_cut_frame(query *q)
{
	const pl_ctx cur = q->st.cur_ctx;
	frame *f = GET_CURR_FRAME();

	if ((cur <= FIRST_STACK_FRAME) || ((cur - 1) <= f->prev) || !q->pl->opt) {
		if (q->collapse_ctx == cur)
			q->collapse_ctx = 0;

		return;
	}

	if ((q->st.fp != (cur + 1)) || f->no_recov || q->run_hook || q->hook_tp || q->residue_depth || q->residue_sticky)
		return;

	// Not with an attributed variable in this frame, nor past a frame holding one: attributes name variables by frame,
	// and get_atts/2's values point into them. Looked at first, so a loop keeping one a turn has each cut give up at
	// once rather than walk every frame kept. A cut run off the heap tries again as calls return, as below.

	if (frame_attributed(q, f)) {
		if (is_on_heap(q, q->st.instr))
			q->collapse_ctx = cur;

		return;
	}

	const pl_ctx floor_ctx = q->st.cp ? GET_CURR_CHOICE()->st.fp : FIRST_STACK_FRAME;
	pl_ctx lo = cur;

	while (((lo - 1) > f->prev) && ((lo - 1) >= floor_ctx) && ((lo - 1) >= FIRST_STACK_FRAME)
		&& !GET_FRAME(lo - 1)->no_recov && !frame_attributed(q, GET_FRAME(lo - 1)))
		lo--;

	if (lo == cur)
		return;

	frame *f_lo = GET_FRAME(lo);
	slot *base = f_lo->slots;
	pl_idx n = 0;

	for (pl_ctx i = lo; i <= cur; i++)
		n += GET_FRAME(i)->actual_slots;

	if ((base < q->st.sp_page->slots) || (base > q->st.sp) || ((pl_idx)(q->st.sp - base) != n))
		return;

	// A cut in a branch built on the heap, as an uncompiled clause runs its if-then-else: the wind would take the
	// branch, so proceed() tries again in this frame, till this succeeds or no frame lies under this one.

	if (is_heap_since(q, f_lo, q->st.instr)) {
		q->collapse_ctx = cur;
		return;
	}

	if (!globalize_collapse(q, lo))
		return;

	for (pl_ctx i = lo; i < cur; i++) {
		const frame *g = GET_FRAME(i);

		for (unsigned j = 0; j < g->actual_slots; j++) {
			slot *e = get_slot(q, g, j);
			unshare_cell(&e->c);
			memset(e, 0, sizeof(slot));
		}
	}

	// A move, as reuse_frame()'s: what refers to this frame now refers to frame lo. Every slot moves down or stays.

	const unsigned num_vars = f->actual_slots;

	for (unsigned i = 0; i < num_vars; i++) {
		slot *from = get_slot(q, f, i);
		cell *c = &from->c;

		if ((is_ref(c) || is_indirect(c)) && (c->val_ctx == cur))
			c->val_ctx = lo;

		if (from != (base + i)) {
			base[i] = *from;

			if (from >= (base + num_vars))
				memset(from, 0, sizeof(slot));
		}
	}

	// Their trail entries, and this frame's, only ever released what the slots held: no choicepoint left can resume
	// any of them, as free_frames_from() finds.

	pl_idx w = f_lo->tp;

	if (q->st.cp && (GET_CURR_CHOICE()->st.tp > w))
		w = GET_CURR_CHOICE()->st.tp;

	for (pl_idx r = w, end = q->st.tp; r < end; r++) {
		const trail *tr = get_trail(q, r);

		if (((tr->val_ctx >= lo) && (tr->val_ctx <= cur)) || is_dead_trail(tr))
			continue;

		if (w != r)
			*get_trail(q, w) = *tr;

		w++;
	}

	while (q->st.tp > w)
		pop_trail(q);

	// Only this frame's heap goes, as its return would take it: a frame below lo, resumed since lo began, may have
	// built on the heap in between. No trail entry of theirs is left: later scans start at the top, not lo's start.

	*f_lo = *f;
	f_lo->slots = base;
	f_lo->ovf = q->slot_pages->slots;
	f_lo->initial_slots = f_lo->actual_slots = num_vars;
	f_lo->tp = q->st.tp;
	f_lo->trails = 0;
	q->total_recovs += cur - lo;
	q->st.cur_ctx = lo;
	q->st.fp = lo + 1;
	q->st.sp = base + num_vars;
	q->collapse_ctx = 0;
	wind_heap(q, f_lo);
}

// Resume at next goal in previous clause...

static bool resume_frame(query *q)
{
	const frame *f = GET_CURR_FRAME();

	if (f->prev == CTX_NUL)
		return false;

#if 0
	printf("*** q->st.cur_ctx=%d, f->no_recov=%d, any_choices=%d\n",
		(unsigned)q->st.cur_ctx,
		(unsigned)f->no_recov, (unsigned)resume_any_choices(q, f));
#endif
	Trace(q, get_head(f->instr), f->prev, EXIT);

	if (q->pl->opt
		&& !f->no_recov
		&& !resume_any_choices(q, f)
		&& !drop_frames(q, f)
		&& (q->st.fp == (q->st.cur_ctx + 1))
		&& drop_frame_entries(q, f)
		) {
		q->total_recovs++;
		wind_heap(q, f);
		trim_frame(q, f);
	}

	q->st.instr = f->instr;
	q->st.cur_ctx = f->prev;
	enter_module_by_id(q, f->mid);
	return true;
}

// Proceed to next goal in current clause...

static void proceed(query *q)
{
	if (!q->noskip)
		q->st.instr += q->st.instr->num_cells;

	q->noskip = false;

	if (!is_end(q->st.instr))
		return;

	if (!q->st.instr->ret_instr) {
		q->st.instr = NULL;
		return;
	}

	// A goal requeued last in a heap-built call (a signal retry) returns to that call's own end: follow the chain.

	do {
		frame *f = GET_CURR_FRAME();
		f->chgen = q->st.instr->chgen;
		enter_module_by_id(q, q->st.instr->mid);
		q->st.instr = q->st.instr->ret_instr;
	} while (is_end(q->st.instr) && q->st.instr->ret_instr);

	// A cut put off moving this frame down while it ran off the heap: what it checked is checked again.

	if (q->collapse_ctx && (q->collapse_ctx == q->st.cur_ctx))
		collapse_cut_frame(q);
}

static bool can_view(query *q, uint64_t dbgen, const rule *r)
{
	if (r->cl.is_deleted)
		return false;

	if (r->dbgen_created > dbgen)
		return false;

	if (r->dbgen_retracted && (r->dbgen_retracted <= dbgen))
		return false;

	return true;
}

// What has_next_key() needs to know of the goal, given its first three arguments dereferenced (NULL past the arity).

static void setup_key(query *q, const cell *arg1, const cell *arg2, const cell *arg3)
{
	q->st.karg1_is_ground = !is_var(arg1);
	q->st.karg1_is_atomic = is_atomic(arg1);
	q->st.karg2_is_ground = arg2 && !is_var(arg2);
	q->st.karg2_is_atomic = arg2 && is_atomic(arg2);
	q->st.karg3_is_ground = arg3 && !is_var(arg3);
	q->st.karg3_is_atomic = arg3 && is_atomic(arg3);

	// When every bound argument is atomic and among the first three, the per-argument tests in
	// has_next_key() already decide a match and its whole-head compare adds nothing.

	const unsigned arity = get_arity(q->st.key);
	bool checked = (q->st.karg1_is_atomic || !q->st.karg1_is_ground)
		&& ((arity < 2) || q->st.karg2_is_atomic || !q->st.karg2_is_ground)
		&& ((arity < 3) || q->st.karg3_is_atomic || !q->st.karg3_is_ground);

	if (checked && (arity > 3)) {
		cell *arg = get_nth_arg(q->st.key, 3);

		for (unsigned i = 3; checked && (i < arity); i++, arg += arg->num_cells)
			checked = is_var(deref(q, arg, q->st.key_ctx));
	}

	q->st.key_args_checked = checked;
}

// The clause after r on the chain dbe walks: a key chain after an indexed lookup, else pr->head's.

static inline rule *chain_next(const query *q, const rule *r)
{
	return q->st.kchain ? r->knext[q->st.kchain2] : r->next;
}

// The same from the goal itself, when find_key() left a chain walk: for callers without match_head()'s dereferences.

static void setup_chain_key(query *q)
{
	if (q->st.iter || q->st.iter_single || !q->st.dbe || !chain_next(q, q->st.dbe) || !get_arity(q->st.key))
		return;

	const unsigned arity = get_arity(q->st.key);
	cell *d[3] = {0}, *ga = FIRST_ARG(q->st.key);

	for (unsigned i = 0; (i < 3) && (i < arity); i++, ga += ga->num_cells)
		d[i] = deref(q, ga, q->st.key_ctx);

	setup_key(q, d[0], d[1], d[2]);
}

static void next_key(query *q)
{
	if (q->st.iter_single) {
		q->st.iter_single = false;
		q->st.dbe = NULL;
		return;
	}

	if (!q->st.iter) {
		q->st.dbe = chain_next(q, q->st.dbe);
		return;
	}

	if (!sl_next(q->st.iter, (void*)&q->st.dbe)) {
		// The choice it was built for frees it (see release_prefetch()), but match_clause() and match_rule() have popped theirs

		if (q->st.cp <= q->st.iter_owner)
			sl_done(q->st.iter);

		q->st.dbe = NULL;
		q->st.iter = NULL;
	}
}

bool has_next_key(query *q)
{
	if (q->st.iter_single)
		return false;

	if (q->st.iter)
		return sl_has_next(q->st.iter, NULL);

	if (!chain_next(q, q->st.dbe))
		return false;

	if (!get_arity(q->st.key))
		return true;

	if (q->st.dbe->cl.is_unique) {
		if ((get_arity(q->st.key) == 1) && q->st.karg1_is_atomic)
			return false;

		if ((get_arity(q->st.key) == 2) && q->st.karg1_is_atomic && q->st.karg2_is_atomic)
			return false;

		if ((get_arity(q->st.key) == 3) && q->st.karg1_is_atomic && q->st.karg2_is_atomic && q->st.karg3_is_atomic)
			return false;
	}

	cell *karg1 = FIRST_ARG(q->st.key), *karg2 = NULL, *karg3 = NULL;
	cell *save_arg1 = karg1;

	if (q->st.karg1_is_ground)
		karg1 = deref(q, save_arg1, q->st.key_ctx);

	if (q->st.karg2_is_ground)
		karg2 = deref(q, NEXT_ARG(save_arg1), q->st.key_ctx);

	if (q->st.karg3_is_ground)
		karg3 = deref(q, NEXT_ARG(NEXT_ARG(save_arg1)), q->st.key_ctx);

	//DUMP_TERM("key ", q->st.key, q->st.key_ctx, 1);

	for (rule *next = chain_next(q, q->st.dbe); next; next = chain_next(q, next)) {
		cell *dkey = next->cl.cells;

		if (is_named(dkey, g_neck_s) && (get_arity(dkey) == 2))
			dkey++;

		//DUMP_TERM("next", dkey, q->st.cur_ctx, 0);

		if (karg1) {
			if (index_cmpkey(karg1, FIRST_ARG(dkey), q->st.m, NULL) != 0)
				continue;
		}

		if (karg2) {
			if (index_cmpkey(karg2, NEXT_ARG(FIRST_ARG(dkey)), q->st.m, NULL) != 0)
				continue;
		}

		if (karg3) {
			if (index_cmpkey(karg3, NEXT_ARG(NEXT_ARG(FIRST_ARG(dkey))), q->st.m, NULL) != 0)
				continue;
		}

		if (q->st.key_args_checked)
			return true;

		// The arguments only: a goal of an import made under another name has that one

		unsigned n = get_arity(q->st.key);

		for (cell *ka = FIRST_ARG(q->st.key), *da = FIRST_ARG(dkey); n && !index_cmpkey(ka, da, q->st.m, NULL); n--) {
			ka += ka->num_cells;
			da += da->num_cells;
		}

		if (!n)
			return true;
	}

	return false;
}

// A closure (1..9) always gets the caller's module, and so does a goal (0, or ^ for one
// with V^ in front) unless user calls a predicate of its own, where it runs in user anyway.

static bool meta_arg_wants_module(const query *q, const predicate *pr, const cell *m)
{
	if (is_smallint(m) && (get_smallint(m) > 0) && (get_smallint(m) <= 9))
		return true;

	bool is_goal = (is_smallint(m) && (get_smallint(m) == 0))
		|| (is_interned(m) && (m->val_off == g_caret_s));

	return is_goal && ((q->st.m != q->pl->user_m) || (pr->m != q->pl->user_m));
}

static bool expand_meta_predicate(query *q, predicate *pr)
{
	uint32_t arity = get_arity(q->st.key);
	cell *tmp = alloc_heap(q, q->st.key->num_cells*3);	// allocate max possible
	CHECKED(tmp);
	cell *save_tmp = tmp;
	tmp += copy_cells(tmp, q->st.key, 1);

	// Expand module-sensitive args...

	for (cell *k = q->st.key+1, *m = pr->meta_args+1; arity--; k += k->num_cells, m += m->num_cells) {
		cell *k0 = deref(q, k, q->st.key_ctx);
		pl_ctx k0_ctx = q->latest_ctx;

		// Already qualified, whatever M is, as in SWI and Scryer.

		if ((get_arity(k0) == 2) && is_named(k0, g_colon_s))
			;
		else if (!is_interned(k0) || is_iso_list(k0))
			;
		else if (is_interned(m) && (m->val_off == g_colon_s)) {
			make_instr(tmp, g_colon_s, bif_iso_qualify_2, 2, 1+k->num_cells);
			SET_OP(tmp, OP_XFY); tmp++;
			make_atom(tmp++, q->st.m->name_idx);
		} else if (meta_arg_wants_module(q, pr, m)) {
			make_instr(tmp, g_colon_s, bif_iso_qualify_2, 2, 1+k->num_cells);
			SET_OP(tmp, OP_XFY); tmp++;
			make_atom(tmp++, q->st.m->name_idx);
		}

		tmp += dup_cells_by_ref(tmp, k, q->st.key_ctx, k->num_cells);
	}

	save_tmp->num_cells = tmp - save_tmp;
	q->st.key = save_tmp;
	return true;
}

int g_index_check = 0;
unsigned long g_index_check_lookups = 0, g_index_check_bad = 0;

static bool in_candidates(const rule **got, unsigned num_got, const rule *c)
{
	for (unsigned i = 0; i < num_got; i++) {
		if (got[i] == c)
			return true;
	}

	return false;
}

static void index_check(query *q, predicate *pr, cell *goal, pl_ctx goal_ctx, cell *key,
	const rule **got, unsigned num_got, int idx_arg, skiplist *idx, bool composite)
{
	const uint64_t dbgen = q->pl->dbgen;
	unsigned missing = 0;

	g_index_check_lookups++;

	for (const rule *c = pr->head; c; c = c->next) {
		if (!can_view(q, dbgen, c))
			continue;

		cell *ch = get_head(((rule*)c)->cl.cells);
		cell *ck = ch;

		if (!composite && get_arity(ch))
			ck = get_nth_arg(ch, idx_arg);

		if (composite) {
			if (index_cmpkey2(ck, key, pr, NULL) != 0)
				continue;
		} else if (index_cmpkey(ck, key, q->st.m, NULL) != 0)
			continue;

		if (in_candidates(got, num_got, c))
			continue;

		if (!missing) {
			fprintf(stderr, "\n*** index-check FAILED for %s/%u (%s)\n",
				C_STR(q, &pr->key), get_arity(&pr->key),
				composite ? "composite" : "argument");
			fprintf(stderr, "***   goal   ");
			DUMP_TERM("", goal, goal_ctx, 1);
		}

		fprintf(stderr, "***   MISSING db_id=%llu  ",
			(unsigned long long)c->db_id);
		DUMP_TERM("", ch, q->st.cur_ctx, 1);

		sliter space, *probe = sl_find_key(idx, ck, &space);
		const rule *probe_r;
		bool self = false;

		while (probe && sl_next_key(probe, (void*)&probe_r)) {
			if (probe_r == c) {
				self = true;
				break;
			}
		}

		if (probe)
			sl_done(probe);

		fprintf(stderr, "***     reachable by its own key: %s\n",
			self ? "YES (ordering ok, query descent went astray)"
			     : "NO (mis-filed on insert, or lost on removal)");
		fprintf(stderr, "***     cmp(clause,goal)=%d\n",
			index_cmpkey(ck, key, q->st.m, NULL));
		missing++;
	}

	if (missing) {
		fprintf(stderr, "***   indexed set had %u entr%s, %u missing\n",
			num_got, num_got == 1 ? "y" : "ies", missing);
		fprintf(stderr, "***   predicate has %u clauses, idx1=%s idx2(arg%u)=%s idx3=%s\n",
			(unsigned)pr->cnt, pr->idx1 ? "yes" : "no", pr->idx2_arg + 1,
			pr->idx2 ? "yes" : "no", pr->idx3 ? "yes" : "no");

		g_index_check_bad++;
	}
}

// A goal with both key arguments bound gets every clause sharing the first, and the candidate
// filter rejects the rest one at a time. Once enough of those go by, build the index that
// answers them directly. Counting is approximate under threads on purpose: it only decides when
// to build, and the build itself takes the lock and re-checks.

#define COMPOSITE_INDEX_THRESHOLD 100

// With both keys bound, a chain this short is walked rather than the composite index consulted.

#define SHORT_CHAIN 8

// A key's chain in idx1 (k = 0) or idx2 (k = 1), or NULL if no clause has that key.

static const void *chain_lookup(const predicate *pr, unsigned k, cell *key)
{
	const void *v = NULL;
	return sl_get(k ? pr->idx2 : pr->idx1, key, &v) && kchain_first(v) ? v : NULL;
}

static void index_check_chain(query *q, predicate *pr, cell *goal, pl_ctx goal_ctx, cell *key,
	const rule *first, unsigned k)
{
	unsigned n = 0, max = 32;
	const rule **got = TPL_malloc(max * sizeof(*got));

	for (const rule *r = first; r && got; r = r->knext[k]) {
		if (n == max)
			got = TPL_realloc(got, (max *= 2) * sizeof(*got));

		if (got)
			got[n++] = r;
	}

	if (got)
		index_check(q, pr, goal, goal_ctx, key, got, n, k ? (int)pr->idx2_arg : 0, NULL, false);

	TPL_free(got);
}

// Walk a key chain in place: dbe is its first clause, and next_key() follows the chain from there.

static bool walk_chain(query *q, predicate *pr, cell *goal, pl_ctx goal_ctx, cell *key, const void *v, unsigned k)
{
	if (g_index_check)
		index_check_chain(q, pr, goal, goal_ctx, key, v ? kchain_first(v) : NULL, k);

	// Callers test dbe, not the result, so a key with no clauses must leave it NULL.

	q->st.dbe = v ? kchain_first(v) : NULL;

	if (!v)
		return false;

	q->st.kchain = true;
	q->st.kchain2 = k;
	return true;
}

static void composite_index_wanted(query *q, predicate *pr)
{
	if (++pr->idx3_want < COMPOSITE_INDEX_THRESHOLD)
		return;

	const bool mt = q->pl->is_multithreaded;

	if (mt)
		prolog_lock_mod(pr->m->pl, pr->m);

	build_predicate_composite_index(pr);

	if (mt)
		prolog_unlock_mod(pr->m->pl, pr->m);
}

static bool find_key(query *q, predicate *pr, cell *key, pl_ctx key_ctx)
{
	q->st.iter = NULL;
	q->st.iter_single = false;
	q->st.kchain = false;
	q->st.karg1_is_ground = q->st.karg2_is_ground = q->st.karg3_is_ground = false;
	q->st.karg1_is_atomic = q->st.karg2_is_atomic = q->st.karg3_is_atomic = false;
	q->st.key_args_checked = false;
	q->st.key = key;
	q->st.key_ctx = key_ctx;

	if (!pr->idx1 && pr->needs_index) {
		// First lookup since the predicate outgrew the threshold: build the index now.

		const bool mt = q->pl->is_multithreaded;

		if (mt)
			prolog_lock_mod(pr->m->pl, pr->m);

		build_predicate_index(pr);

		if (mt)
			prolog_unlock_mod(pr->m->pl, pr->m);
	}

	if (!pr->idx1) {
		q->st.dbe = pr->head;

		if (get_arity(key)) {
			if (pr->is_meta_predicate) {
				if (!expand_meta_predicate(q, pr))
					return false;
			}
		}

		return true;
	}

	INDEX_PROFILE_START(pr);

	// The goal is cloned only where the key needs it to be self-contained: the composite index
	// compares whole heads, and a compound key argument may hold bound variables the comparator
	// cannot follow. An atomic key argument is used where it derefs to (see wmd-profile.md).

	bool cloned = false;

	if (pr->is_meta_predicate) {
		const bool ok = expand_meta_predicate(q, pr);

		if (!ok || q->did_throw)		// a caught error comes back true
			return ok;

		key = q->st.key;
		key_ctx = q->st.cur_ctx;
		cloned = true;
	}

	cell *arg1 = get_arity(key) ? deref(q, FIRST_ARG(key), key_ctx) : NULL;
	skiplist *idx = pr->idx1;
	cell *goal = key;
	pl_ctx goal_ctx = key_ctx;
	int idx_arg = 0, idx_arg2 = -1;
	bool composite = false;

	// A clause keyed f(_) is kept out of the overflow, so a compound key that might match it walks the clauses.

	if (arg1 && (is_var(arg1) || pr->is_var_in_first_arg || (pr->is_open_first_arg && !key_chainable(arg1)))) {
		if (!pr->idx2 || pr->is_var_in_idx2_arg) {
			INDEX_PROFILE_MODE(ip, linear);
			INDEX_PROFILE_CANDIDATES(ip, pr->cnt);
			q->st.dbe = pr->head;
			return true;
		}

		cell *arg2 = deref(q, get_nth_arg(key, pr->idx2_arg), key_ctx);

		if (is_var(arg2)) {
			INDEX_PROFILE_MODE(ip, linear);
			INDEX_PROFILE_CANDIDATES(ip, pr->cnt);
			q->st.dbe = pr->head;
			return true;
		}

		key = arg2;
		idx = pr->idx2;
		idx_arg = pr->idx2_arg;
		INDEX_PROFILE_MODE(ip, idx2);
	} else if (arg1) {
		cell *argn = pr->idx2_arg ? deref(q, get_nth_arg(key, pr->idx2_arg), key_ctx) : NULL;
		const bool both_bound = argn && !is_var(argn) && !pr->is_var_in_first_arg
			&& !pr->is_open_first_arg && !pr->is_var_in_idx2_arg;

		// Both keys atomic: every clause with both is on both chains, so walk the shorter. Only two long
		// chains call for the composite index, and once it is built the chains are not consulted.

		if (both_bound && pr->idx2 && !pr->idx3 && key_chainable(arg1) && key_chainable(argn)) {
			const void *v1 = chain_lookup(pr, 0, arg1), *v2 = v1 ? chain_lookup(pr, 1, argn) : NULL;

			if (!v2)
				return walk_chain(q, pr, goal, goal_ctx, v1 ? argn : arg1, NULL, v1 != NULL);

			const unsigned k = kchain_count(v2) < kchain_count(v1);

			if ((kchain_count(k ? v2 : v1) > SHORT_CHAIN) && !pr->no_idx3)
				composite_index_wanted(q, pr);

			INDEX_PROFILE_MODE(ip, idx1);
			return walk_chain(q, pr, goal, goal_ctx, k ? argn : arg1, k ? v2 : v1, k);
		} else if (both_bound && !pr->idx3 && !pr->no_idx3)
			composite_index_wanted(q, pr);

		if (both_bound && pr->idx3) {
			// Keyed on both, so the whole goal is the key (see index_cmpkey2).
			idx = pr->idx3;
			idx_arg2 = pr->idx2_arg;
			composite = true;
			INDEX_PROFILE_MODE(ip, idx3);
		} else {
			// idx1 is keyed on Arg1 only (see assert_commit).
			key = arg1;
			INDEX_PROFILE_MODE(ip, idx1);
		}
	}

	if (!arg1) {
		INDEX_PROFILE_MODE(ip, idx1);
	}

	if (!cloned && (composite || is_compound(key))) {
		CHECKED(init_tmp_heap(q));
		goal = clone_term_to_tmp(q, goal, goal_ctx);
		CHECKED(goal);
		goal_ctx = q->st.cur_ctx;

		if (composite)
			key = goal;
		else
			key = idx_arg ? get_nth_arg(goal, idx_arg) : FIRST_ARG(goal);
	}

	q->st.dbe = NULL;

	// A chainable key's clauses are chained in database order and walked in place, with no prefetch.
	// Any other key is in the overflow, one entry per clause.

	if (!composite && key_chainable(key))
		return walk_chain(q, pr, goal, goal_ctx, key, chain_lookup(pr, idx_arg != 0, key), idx_arg != 0);

	if (!composite)
		idx = idx_arg ? pr->ovf2 : pr->ovf1;

	sliter space, *iter;

	if (!(iter = sl_find_key(idx, key, &space))) {
		if (g_index_check)
			index_check(q, pr, goal, goal_ctx, key, NULL, 0, idx_arg, idx, composite);

		return false;
	}

	// If the index search has found just one (definite) solution
	// then we can use it with no problems. If more than one then
	// results must be returned in database order, so prefetch all
	// the results and return them sorted as an iterator...

	skiplist *tmp_idx = NULL;
	const rule *first = NULL;
	const rule *r;
	const rule **got = NULL;
	unsigned num_got = 0, max_got = 0;
	const unsigned key_arity = get_arity(goal);

	// The candidate filter compares only atomic arguments, so resolve the goal's once here
	// (NULL where not atomic) rather than dereferencing them again for every candidate.

	cell *kargs[16];
	const unsigned num_kargs = key_arity < 16 ? key_arity : 16;
	cell *ka = key_arity ? FIRST_ARG(goal) : NULL;

	for (unsigned n = 0; n < num_kargs; n++, ka = NEXT_ARG(ka)) {
		cell *kd = deref(q, ka, goal_ctx);
		kargs[n] = is_atomic(kd) ? kd : NULL;
	}

	while (sl_next_key(iter, (void*)&r)) {
		INDEX_PROFILE_CANDIDATES(ip, 1);
		if (g_index_check) {
			if (num_got == max_got) {
				max_got = max_got ? max_got * 2 : 32;
				got = TPL_realloc(got, max_got * sizeof(*got));
			}

			got[num_got++] = r;
		}

		// The index keys on one argument, so candidates sharing that key can
		// still differ in another: a clause whose atomic argument differs from
		// the call's cannot unify, and is dropped here rather than prefetched
		// and unified. Only atomic against atomic, so no walk of a compound.

		if (num_kargs) {
			cell *ch = get_head(((rule*)r)->cl.cells);
			cell *ca = FIRST_ARG(ch);
			bool may_match = true;

			for (unsigned n = 0; n < num_kargs; n++, ca = NEXT_ARG(ca)) {
				if (kargs[n] && ((int)n != idx_arg) && ((int)n != idx_arg2)
					&& is_atomic(ca) && index_cmpkey(kargs[n], ca, q->st.m, NULL)) {
					may_match = false;
					break;
				}
			}

			if (!may_match)
				continue;
		}

		if (!first) {
			first = r;
			continue;
		}

		if (!tmp_idx) {
			tmp_idx = sl_create(NULL, NULL, NULL);
			CHECKED(tmp_idx);
			sl_set_tmp(tmp_idx);
			CHECKED(sl_app(tmp_idx, (void*)(size_t)first->db_id, (void*)first), sl_destroy(tmp_idx));
		}

		CHECKED(sl_app(tmp_idx, (void*)(size_t)r->db_id, (void*)r), sl_destroy(tmp_idx));
	}

	sl_done(iter);

	if (g_index_check) {
		index_check(q, pr, goal, goal_ctx, key, got, num_got, idx_arg, idx, composite);
		TPL_free(got);
	}

	if (!first)
		return false;

	if (!tmp_idx) {
		q->st.dbe = (rule*)first;
		q->st.iter = NULL;
		q->st.iter_single = true;
		return true;
	}

	// More than one: results must come back in database order, so the
	// prefetch stands.

	iter = sl_first(tmp_idx, NULL);

	if (!sl_next(iter, (void*)&q->st.dbe)) {
		sl_done(iter);
		return false;
	}

	q->st.iter = iter;
	q->st.iter_owner = q->st.cp;
	return true;
}

// A predicate cached from a module destroy_module/1 emptied may since have
// been revived in a module that took its place (see module_empty()), so
// such a one is only good when its module is the one running. So is any
// other in a goal that was data, as in a fact of user's run as M:Goal: it
// was cached where it was read. A builtin is left alone, as library code
// runs in its caller's module and relies on what it cached from its own.
// So is a table's worker, called from module tabling, as the wrapper that
// names it went with its module. pr is only compared, never followed: a
// builtin's cell holds its bif here, which the caller searches past anyway.

static inline bool match_in_view(query *q, const predicate *pr)
{
	if (!pr->is_revived)
		return (pr->m == q->st.m) || pr->is_builtin || pr->is_tbl_worker;

	return (pr->m == running_module(q)) || pr->is_tbl_worker;
}

// search_predicate(), kept with the goals bind_goal() looked up

static predicate *search_cached(query *q, cell *c)
{
	const unsigned gen = q->pl->pred_gen, arity = get_arity(c);
	running_module(q);
	lookup_entry *e = is_interned(c) ? &q->lookup_cache[(c->val_off + arity) % LOOKUP_CACHE_SIZE] : NULL;

	if (e && (e->m == q->st.m) && (e->val_off == c->val_off) && (e->arity == arity) && (e->gen == gen) && !e->is_builtin)
		return e->match;

	predicate *pr = search_predicate(q->st.m, c);

	if (pr && e && !builtin_behind(pr))
		*e = (lookup_entry){ .m = q->st.m, .match = pr, .gen = gen, .arity = arity, .val_off = c->val_off };

	return pr;
}

// For one out of view, what the running module has of that name. If nothing, the goal was handed over by a module that
// has it, to a predicate not declared to take one, so what it cached is kept. It isn't put in c, maybe another's too.

static predicate *search_in_view(query *q, cell *c, predicate *pr)
{
	predicate *own = search_cached(q, c);
	return own || pr->is_revived ? own : pr;
}

// The predicate clause/retract act on. An explicit module, from M:Head,
// is looked up every time: M may be bound at run time, so the head cell's
// cached match could belong to another module. Reading it, clause/2 sees
// what M inherits from user, as in SWI; changing it, retract/1 doesn't
// reach past M, as in SWI and Scryer, so retract(m:foo) never takes a
// clause of user's foo. NULL with c still text if out of memory.

static predicate *find_db_predicate(query *q, module *m, cell *c, bool inherit)
{
	predicate *pr = NULL;

	if (m) {
		if (is_cstring(c) && !convert_owned_to_literal(m, c))
			return NULL;

		pr = inherit ? search_db_predicate(m, c) : find_predicate(m, c);
		return pr ? db_predicate(pr) : NULL;
	}

	if (is_interned(c))
		pr = c->match;
	else if (is_cstring(c) && !convert_owned_to_literal(q->st.m, c))
		return NULL;

	if (running_module(q)->is_sandbox) {
		pr = find_predicate(q->st.m, c);				// its own only, whatever match the term has cached
		return pr ? db_predicate(pr) : NULL;
	}

	// What is found isn't kept in c, which can be in a clause run in other modules too

	if (!pr || is_evaluable(c) || is_builtin(c) || pr->is_abolished)
		pr = search_cached(q, c);
	else if (!match_in_view(q, pr))
		pr = search_in_view(q, c, pr);

	return pr ? db_predicate(pr) : NULL;
}

#if TPL_FEATURE_NODES
// In a sandbox's task, its own code's database builtins find only predicates of that sandbox's modules, and a
// library's only those of libraries and that sandbox: an explicit module, or a library's lookup falling through to
// user, would reach the node's facts or another sandbox's. The node's own code, as an entry point, isn't held to it.

bool sandbox_db_barred(query *q, const predicate *pr)
{
	if (!pr || !q->sandbox)
		return false;

	const module *cm = q->st.m, *pm = pr->m;
	bool own = pm->is_sandbox && (pm->sandbox_tag == q->sandbox);

	if (cm->is_sandbox)
		return !own;

	if (cm->is_library)
		return !own && !pm->is_library;

	return false;
}
#endif

// find_key() for pr, just entered. False if it threw, for no memory: pr is left again, and *ok is what to return, as the
// throw may have been caught, and q->st is then the catcher's.

static inline bool find_key_of(query *q, predicate *pr, cell *key, pl_ctx key_ctx, bool *ok)
{
	const uint64_t dbgen = q->st.pr_dbgen;
	*ok = find_key(q, pr, key, key_ctx);

	if (!q->did_throw)
		return true;

	uncount_reader(q, pr, dbgen);
	return false;
}

// Match HEAD :- BODY.

// pass_gone passes by a clause another thread has taken since this walk began, which can_view() still shows.

bool match_rule(query *q, module *m, cell *p1, pl_ctx p1_ctx, enum clause_type is_retract, bool pass_gone)
{
	if (!q->retry) {
		cell *c = deref(q, get_head(p1), p1_ctx);
		pl_ctx c_ctx = q->latest_ctx;
		predicate *pr = find_db_predicate(q, m, c, false);
		CHECKED(pr || !is_cstring(c));

		if (sandbox_db_barred(q, pr))
			return throw_error(q, c, c_ctx, "permission_error", "modify,static_procedure");

		if (!pr) {
			bool found = false, evaluable = false;

			if (get_builtin_term(m ? m : q->st.m, c, &found, &evaluable), found && !evaluable)
				return throw_error(q, c, c_ctx, "permission_error", "modify,static_procedure");

			q->st.dbe = NULL;
			return false;
		}

		if (!pr->is_dynamic)
			return throw_error(q, c, c_ctx, "permission_error", "modify,static_procedure");

		// Enter before finding: find_key() reads pr->head and parks a
		// rule pointer in q->st.dbe, and it is the refcount taken by
		// enter_predicate() that stops leave_predicate() reclaiming
		// what it parked.
		enter_predicate(q, pr, false);
		bool ok;

		if (!find_key_of(q, pr, c, c_ctx, &ok))
			return ok;

		setup_chain_key(q);
	} else {
		next_key(q);
	}

	if (!q->st.dbe) {
		leave_predicate(q, q->st.pr, q->st.pr_dbgen, true);
		return false;
	}

	const frame *f = GET_CURR_FRAME();
	const bool any_body = is_var(deref(q, get_logical_body(p1), p1_ctx));

	for (; q->st.dbe; next_key(q)) {
		if (!can_view(q, f->dbgen, q->st.dbe) || (pass_gone && q->st.dbe->dbgen_retracted))
			continue;

		CHECKED(push_choice(q));
		GET_CURR_CHOICE()->owns_pr = true;
		clause *cl = &q->st.dbe->cl;
		cell *c = cl->cells;
		cell *tmp = import_term_to_heap(q, c, q->st.cur_ctx);
		CHECKED(tmp);
		unmark_body(tmp);
		c = tmp;
		get_head(c)->val_off = q->st.key->val_off;	// an import can be under another name. Not p1's, which can be text
		const bool needs_true = any_body && !get_logical_body(c);
		cell *want = p1;
		pl_ctx want_ctx = p1_ctx;

		if (needs_true) {
			want = deref(q, get_head(p1), p1_ctx);
			want_ctx = q->latest_ctx;
			c = get_head(c);
		}

		const bool matched = unify_clause(q, want, want_ctx, c, q->st.cur_ctx);

		if (q->did_throw)				// the unwind has popped our choice and more
			return matched;

		if (matched) {
			int ok;

			if (needs_true) {
				cell *p1_body = deref(q, get_logical_body(p1), p1_ctx);
				pl_ctx p1_body_ctx = q->latest_ctx;
				cell tmp;
				make_instr(&tmp, g_true_s, bif_iso_true_0, 0, 0);
				ok = unify_clause(q, p1_body, p1_body_ctx, &tmp, q->st.cur_ctx);
				if (q->did_throw)
					return true;
			} else
				ok = true;

			return ok;
		}

		retry_choice(q);
	}

	// Each choice this loop pushed was popped by its retry_choice(), so there is none of ours to drop.

	leave_predicate(q, q->st.pr, q->st.pr_dbgen, true);
	return false;
}

// Match HEAD.
// Match HEAD :- true.

bool match_clause(query *q, module *m, cell *p1, pl_ctx p1_ctx, cell **ret_body, enum clause_type is_retract, bool pass_gone)
{
	if (!q->retry) {
		cell *c = p1;
		pl_ctx c_ctx = p1_ctx;
		predicate *pr = find_db_predicate(q, m, c, (is_retract == DO_CLAUSE) || (is_retract == DO_CLAUSE_STATIC));
		CHECKED(pr || !is_cstring(c));

		if (sandbox_db_barred(q, pr)) {
			if ((is_retract != DO_CLAUSE) && (is_retract != DO_CLAUSE_STATIC))
				return throw_error(q, p1, p1_ctx, "permission_error", "modify,static_procedure");

			return throw_error(q, p1, p1_ctx, "permission_error", "access,private_procedure");
		}

		if (!pr) {
			bool found = false, evaluable = false;

			if (get_builtin_term(m ? m : q->st.m, p1, &found, &evaluable), found && !evaluable) {
				if ((is_retract != DO_CLAUSE) && (is_retract != DO_CLAUSE_STATIC))
					return throw_error(q, p1, p1_ctx, "permission_error", "modify,static_procedure");
				else
					return throw_error(q, p1, p1_ctx, "permission_error", "access,private_procedure");
			}

			q->st.dbe = NULL;
			return false;
		}

		if (!pr->is_dynamic && (is_retract != DO_CLAUSE_STATIC)) {
			if (is_retract == DO_CLAUSE)
				return throw_error(q, p1, p1_ctx, "permission_error", "access,private_procedure");

			return throw_error(q, p1, p1_ctx, "permission_error", "modify,static_procedure");
		}

		// Enter before finding: find_key() reads pr->head and parks a
		// rule pointer in q->st.dbe, and it is the refcount taken by
		// enter_predicate() that stops leave_predicate() reclaiming
		// what it parked.
		enter_predicate(q, pr, false);
		bool ok;

		if (!find_key_of(q, pr, c, c_ctx, &ok))
			return ok;

		setup_chain_key(q);
	} else {
		next_key(q);
	}

	if (!q->st.dbe) {
		leave_predicate(q, q->st.pr, q->st.pr_dbgen, true);
		return false;
	}

	const frame *f = GET_CURR_FRAME();

	for (; q->st.dbe; next_key(q)) {
		if (!can_view(q, f->dbgen, q->st.dbe) || (pass_gone && q->st.dbe->dbgen_retracted))
			continue;

		clause *cl = &q->st.dbe->cl;
		cell *c = cl->cells;
		cell *body = get_logical_body(c);

		// retract(HEAD) should ignore rules (and directives)

		if ((is_retract == DO_RETRACT) && body)
			continue;

		CHECKED(push_choice(q));
		GET_CURR_CHOICE()->owns_pr = true;

		// A copy on the heap, as copy_term/2 makes, so the caller can't be left pointing into cells retract takes
		// away; backtracking or the frame's return frees it. A fact with only atomic arguments can't be pointed into,
		// as unify() copies those values, so it matches the clause itself; clause/2 always copies, for the body.

		cell *tmp;
		const bool renamed = get_head(c)->val_off != q->st.key->val_off;	// an import under another name

		if ((is_retract != DO_CLAUSE) && (is_retract != DO_CLAUSE_STATIC) && cl->is_purgeable && !renamed) {
			tmp = c;
		} else {
			tmp = import_term_to_heap(q, c, q->st.cur_ctx);
			CHECKED(tmp);
			unmark_body(tmp);
		}

		cell *head = get_head(tmp);
		body = get_body(tmp);

		if (renamed)
			head->val_off = q->st.key->val_off;

		const bool matched = unify_clause(q, p1, p1_ctx, head, q->st.cur_ctx);

		if (q->did_throw)
			return matched;

		if (matched) {
			if (ret_body)
				*ret_body = body;

			return true;
		}

		retry_choice(q);
	}

	leave_predicate(q, q->st.pr, q->st.pr_dbgen, true);
	return false;
}

// A goal that reaches here untagged - built at run time, bound before a foreign predicate was registered, or left
// with the empty entry an export makes - becomes the builtin of its name and arity, whether that builtin is C or
// foreign; match_head() then returns true with q->st.instr unchanged, and the run loop dispatches it as one.
//
// Without this a goal read at run time and metacalled raised existence_error for a C builtin that was sitting right
// there: call/1 only looks a goal up when it is call/N or an atom, and nothing else repaired the cell (#1183).

static bool rebind_builtin(query *q, cell *c, const predicate *pr)
{
	builtins *b = NULL;

	if (pr) {
		b = builtin_behind(pr);
	} else {
		bool found = false, evaluable = false;
		b = get_builtin_term(q->st.m, c, &found, &evaluable);

		if (!found || evaluable)
			b = NULL;
	}

	if (!b)
		return false;

	// Another thread running this clause could see the one without the other, so run a copy of the goal instead

	if (q->pl->is_multithreaded) {
		cell *tmp = prepare_goal(q, CALL_SKIP, c, q->st.cur_ctx, 1);
		CHECKED(tmp);
		resolve_controls(q, tmp);			// or each would copy the rest of a conjunction again
		make_call(q, tmp + tmp->num_cells);
		q->st.instr = c = tmp;
	}

	c->bif_ptr = b;
	c->flags |= FLAG_INTERNED_BUILTIN;
	return true;
}

bool match_head(query *q)
{
	if (!q->retry) {
		cell *c = q->st.instr;
		pl_ctx c_ctx = q->st.cur_ctx;
		predicate *pr = NULL;

		if (is_interned(c))
			pr = c->match;
		else if (is_cstring(c))
			CHECKED(convert_owned_to_literal(q->st.m, c));

		// One abolished and since redefined is cached afresh, or every call here would search for it.

		if (pr && pr->is_abolished) {
			if ((pr = search_predicate(pr->is_tbl_worker ? pr->m : running_module(q), c)) != NULL)
				c->match = pr;
		} else if (pr && !match_in_view(q, pr) && !is_builtin(c) && !is_evaluable(c))
			pr = search_in_view(q, c, pr);

		if (!pr || is_evaluable(c) || is_builtin(c)) {
			pr = search_cached(q, c);

			if (pr) {
				c->match = pr;
				// Keep the tail-call mark; only drop builtin tags.
				c->flags &= ~(FLAG_INTERNED_BUILTIN | FLAG_INTERNED_EVALUABLE);
			}
		}

		if (!pr) {
			if (rebind_builtin(q, c, NULL))
				return true;

			if (!is_end(c) && !(is_interned(c) && !strcmp(C_STR(q, c), "initialization"))) {
				if (q->st.m->flags.unknown == UNK_ERROR)
					return throw_error(q, c, c_ctx, "existence_error", "procedure");
				return false;
			} else
				q->error = true;

			return false;
		}

		predicate *alias = pr->alias;			// once, as a load in another thread can make the name its module's own

		if (alias) {
			c->val_off = alias->key.val_off;
			pr = alias;
		}

		if (pr->is_thread_local && !(pr = thread_local_shadow(pr)))
			return throw_error(q, c, c_ctx, "resource_error", "memory");

		// A predicate that exists in the module but has no clauses and is
		// neither dynamic nor multifile (e.g. a static predicate left empty
		// after a file reconsult removed its last clause) must be treated as
		// an undefined procedure and honor the `unknown` flag, rather than
		// silently failing.
		if (!pr->head && !pr->is_dynamic && !pr->is_multifile && !pr->is_discontiguous && !pr->is_builtin) {
			if (rebind_builtin(q, c, pr))
				return true;

			if (!is_end(c) && !(is_interned(c) && !strcmp(C_STR(q, c), "initialization"))) {
				if (q->st.m->flags.unknown == UNK_ERROR)
					return throw_error(q, c, c_ctx, "existence_error", "procedure");
				return false;
			} else {
				q->error = true;
				return false;
			}
		}

		// Enter before finding: find_key() reads pr->head and parks a
		// rule pointer in q->st.dbe, and it is the refcount taken by
		// enter_predicate() that stops leave_predicate() reclaiming
		// what it parked.
		enter_predicate(q, pr, true);
		bool ok;

		if (!find_key_of(q, pr, c, c_ctx, &ok))
			return ok;
	} else
		next_key(q);

	if (!q->st.dbe) {
		leave_predicate(q, q->st.pr, q->st.pr_dbgen, true);
		return false;
	}

	// Nothing under the index threshold has an index, so a call walks the chain and unifies
	// every head until one takes. Most of those fail: 73% of attempts in chess. Summarise the
	// goal's first argument once and throw out the clauses that cannot match it, which costs
	// a compare instead of try_me()'s memset, a unify() and an undo_me().

	uint64_t goal_sig[3] = {0};

	if (!q->st.pr->sig_chosen)
		choose_sig_args(q->st.pr, q->pl->is_multithreaded);

	// Only where nothing else has narrowed the field: an index hit was filtered by find_key(), and a
	// lone clause is tried whatever its head looks like. An indexed predicate whose goal fell back to
	// the chain (neither indexed argument bound) walks it unfiltered too, so it gets the same test.

	if ((!q->st.pr->idx1 || (!q->st.iter && !q->st.iter_single)) && chain_next(q, q->st.dbe) && get_arity(q->st.key)) {
		const uint32_t arity = get_arity(q->st.key);
		cell *ga = FIRST_ARG(q->st.key);

		// A chain walk: set up what has_next_key() needs once, not per retry, sharing the dereferences where it can.

		if (q->st.pr->sig_custom) {
			for (unsigned i = 0; i < 3; i++)
				goal_sig[i] = cell_signature(deref(q, get_nth_arg(q->st.key, q->st.pr->sig_args[i]), q->st.key_ctx));

			if (!q->retry)
				setup_chain_key(q);
		} else {
			cell *d[3] = {0};

			for (unsigned i = 0; (i < 3) && (i < arity); i++, ga += ga->num_cells) {
				d[i] = deref(q, ga, q->st.key_ctx);
				goal_sig[i] = cell_signature(d[i]);
			}

			if (!q->retry)
				setup_key(q, d[0], d[1], d[2]);
		}
	}

	// Only now, so the choicepoint saves what setup_key() worked out and a retry has it for has_next_key().

	unsigned max_vars = q->st.pr->max_vars;
	CHECKED(check_frame(q, max_vars));
	CHECKED(push_choice(q));
	GET_CURR_CHOICE()->owns_pr = true;
	const frame *f = GET_CURR_FRAME();

	for (; q->st.dbe; next_key(q)) {
		if (!can_view(q, f->dbgen, q->st.dbe))
			continue;

		clause *cl = &q->st.dbe->cl;

		if ((goal_sig[0] && cl->arg_sig[0] && (cl->arg_sig[0] != goal_sig[0]))
			|| (goal_sig[1] && cl->arg_sig[1] && (cl->arg_sig[1] != goal_sig[1]))
			|| (goal_sig[2] && cl->arg_sig[2] && (cl->arg_sig[2] != goal_sig[2])))
			continue;
		cell *head = get_head(cl->cells);

		// Another thread may be compiling the clause, which adds variables: a body seen has all of its own counted

		cell *body = pl_load_acquire(cl->alt);
		const unsigned num_vars = cl->num_vars;

		if (num_vars > max_vars) {
			CHECKED(check_slot(q, max_vars = num_vars));
			GET_NEW_FRAME()->slots = q->st.sp;

			if (max_vars > q->st.pr->max_vars)
				q->st.pr->max_vars = max_vars;
		}

		try_me(q, num_vars);
		q->st.dbe->attempted++;

		const bool matched = unify_head(q, q->st.key, q->st.key_ctx, head, q->st.fp);

		if (q->did_throw)				// the unwind has popped our choice and more
			return matched;

		if (matched) {
			if (q->st.pr->is_dynamic)
				touch_rule(q, q->st.dbe);

			const bool head_has_vars = q->has_vars;

			if (q->error)
				break;

			commit_frame(q, body, num_vars, head_has_vars);
			return true;
		}

		undo_me(q);

		// Terms the failed head copied out of their frames: nothing refers to them any more.

		const choice *ch = GET_CURR_CHOICE();
		q->st.g_used = ch->st.g_used;

		if ((q->st.ghp != ch->st.ghp) || (q->st.ghp_num != ch->st.ghp_num)) {
			q->st.ghp = ch->st.ghp;
			q->st.ghp_num = ch->st.ghp_num;
			trim_gheap(q);
		}
	}

	leave_predicate_and_drop(q, q->st.pr, true);
	return false;
}

static bool any_outstanding_choices(query *q)
{
	while (q->st.cp) {
		const choice *ch = GET_CURR_CHOICE();

		if (!ch->barrier)
			break;

		drop_choice(q);			// its undo items go outwards, as a cut's would
	}

	return q->st.cp > 0;
}

// Ready q to cut from frame 0 the choices its goal left, running their
// cleanups newest first, as a cut does, so they see its bindings. A
// cleanup's exception goes on to the older ones, keeping the first in
// cleanup_ball. The caller then runs q, once only, as noretry stays set.

bool arm_leftover_cleanups(query *q)
{
	if (q->noretry || !q->st.cp)
		return false;

	cell *tmp = alloc_heap(q, 2);

	if (!tmp)
		return false;

	make_instr(tmp, g_cut_s, bif_iso_cut_0, 0, 0);
	make_end(tmp+1);
	q->st.instr = tmp;
	q->st.cur_ctx = 0;
	get_frame(q, 0)->chgen = 0;			// below every barrier's
	q->noretry = true;
	q->noretry_cp = q->st.cp;
	q->retry = QUERY_OK;
	q->halt = q->error = false;
	return true;
}

// The first exception a leftover cleanup threw, as SWI ends a thread with it, unless one already ended q.

void raise_cleanup_ball(query *q)
{
	if (q->cleanup_ball && !q->did_unhandled_exception)
		find_exception_handler(q, q->cleanup_ball);

	free_ball_image(q->cleanup_ball);
	q->cleanup_ball = NULL;
}

// The cleanup runs in m, the module its setup_call_cleanup/3 was called in, as SWI's does, and returns to the cutter's.
// Its choice has gone, so it is now or never: short of memory it spends a block of the reserve.

bool do_cleanup(query *q, cell *c, pl_ctx c_ctx, uint32_t mid)
{
	const bool oom = q->oom, error = q->error;
	cell *tmp = prepare_call(q, CALL_NOSKIP, c, c_ctx, 4);

	if (!tmp && release_oom_reserve(q)) {
		q->oom = oom;
		q->error = error;
		tmp = prepare_call(q, CALL_NOSKIP, c, c_ctx, 4);
	}

	CHECKED(tmp);
	pl_idx num_cells = c->num_cells;
	make_instr(tmp+num_cells++, g_cut_s, bif_iso_cut_0, 0, 0);
	make_instr(tmp+num_cells++, g_sys_drop_barrier_s, bif_sys_drop_barrier_1, 1, 1);
	make_uint(tmp+num_cells++, q->st.cp);
	make_call(q, tmp+num_cells);
	q->st.instr = tmp;
	enter_module_by_id(q, mid);
	return true;
}

static bool consultall(query *q, cell *l, pl_ctx l_ctx)
{
	if (is_cyclic_term(q, l, l_ctx))
		return throw_error(q, l, l_ctx, "type_error", "callable");

	PROLOG_LIST_HANDLER(l);

	while (is_list(l)) {
		cell *h = PROLOG_LIST_HEAD(l);
		h = deref(q, h, l_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		if (is_list(h)) {
			if (consultall(q, h, h_ctx) != true)
				return false;
		} else {
			do_load_file(q, h, h_ctx);
		}

		if (q->did_throw)				// the rest of the list can have gone as the error unwound the query
			return true;

		l = PROLOG_LIST_TAIL(l);
		l = deref(q, l, l_ctx);
		l_ctx = q->latest_ctx;
	}

	return true;
}

static pl_thread_local query *g_running;	// what start() is running on this thread, see query_create_()

// Bigints and rationals whose last reference an unwind let go (see unshare_cell_), released once the builtin
// that threw has returned: catch((B is 2^70, _ is B // 0), _, true) freed B under //'s cleanup, which read it

pl_thread_local unsigned g_unwinding;
static pl_thread_local struct deferred_ { bigint *b; bool is_rat; } *g_deferred;
static pl_thread_local size_t g_deferred_cnt, g_deferred_max;

bool defer_bigint(bigint *b, bool is_rat)
{
	if (g_deferred_cnt == g_deferred_max) {
		size_t n = g_deferred_max ? g_deferred_max * 2 : 16;
		struct deferred_ *p = TPL_realloc(g_deferred, sizeof(*p) * n);

		if (!p)
			return false;			// freed at once then, as before

		g_deferred = p;
		g_deferred_max = n;
	}

	g_deferred[g_deferred_cnt].b = b;
	g_deferred[g_deferred_cnt++].is_rat = is_rat;
	return true;
}

static void release_deferred(query *q)
{
	if (g_unwinding)				// a goal run inside an unwind: the builtin that threw is still live
		return;

	q->deferred_frees = false;
	stream_release(q);

	if (q->left_cnt)
		leave_deferred(q);

	for (size_t i = 0; i < g_deferred_cnt; i++) {
		bigint *b = g_deferred[i].b;

		if (--b->refcnt)
			continue;

		if (g_deferred[i].is_rat)
			mp_rat_clear(&b->irat);
		else
			mp_int_clear(&b->ival);

		TPL_free(b);
	}

	TPL_free(g_deferred);
	g_deferred = NULL;
	g_deferred_cnt = g_deferred_max = 0;
}

bool find_exception_handler(query *q, cell *ball)
{
	g_unwinding++;
	const pl_idx qnum = q->st.qnum;
	bool ok = find_exception_handler_(q, ball);

	// The answers so far of each findall/3 left: a findnsols/4 to be retried would add its own to them

	for (pl_idx i = q->st.qnum + 1; i <= qnum; i++)
		clear_queuen(q, i);

	q->stack_over = false;				// making the ball may have set it, before the unwind: what is left is checked as it grows
	g_unwinding--;

	if (g_deferred_cnt)
		q->deferred_frees = true;

	return ok;
}

// The query start() is running on this thread, for a foreign callback to run its goal under: NULL outside one.

query *query_running(void)
{
	return g_running;
}

static bool start_(query *q);

#if TPL_FEATURE_NODES
// A budget pays for this much bigint work a goal: the digit operations of multiplying, about a nanosecond each.

#define WORK_PER_GOAL 32

// The bigint work since the last goal is paid for from the budget, and what is left caps the next goal's, as a
// kill pending stops it: past either it fails, and throw_error() throws for the limit or the kill. Neither where
// a block holds them off, nor on the death path, as the goal trap's aren't.

static void charge_work(query *q)
{
	mp_work *w = mp_work_get();

	if (w->done >= WORK_PER_GOAL) {
		q->total_goals += w->done / WORK_PER_GOAL;
		w->done %= WORK_PER_GOAL;
	}

	const uint64_t left = q->budget_at > q->total_goals ? q->budget_at - q->total_goals : 1;
	w->cap = block_gives_way(q, false) && !q->death_path && !q->actor_down ? w->done + left * WORK_PER_GOAL : 0;
	w->stop = block_gives_way(q, true) ? (const void*)&q->cancel_requested : NULL;
	w->aborted = false;
}

// A builtin about to do work its one goal doesn't show, in a call that can't be stopped, pays for it from the budget
// first: false where the budget can't, when throw_budget() ends the actor as the goal trap does.

bool budget_pays(query *q, uint64_t goals)
{
	if (!q->budget)
		return true;

	q->total_goals += goals;
	return !q->budget_at || (q->total_goals <= q->budget_at) || !block_gives_way(q, false) || q->death_path || q->actor_down;
}

bool throw_budget(query *q)
{
	if (!q->limit_out)
		q->limit_out = LIMIT_BUDGET;

	q->goal_trap = true;
	q->did_throw = true;
	return find_exception_handler_text(q, "error('$abort'(sandbox_limit),sandbox)");
}
#else
static void charge_work(query *q) { (void)q; }
#endif

// A task's slice, or a WASI top-level query's, is up. A task is not preempted inside sig_atomic/1, a
// setup_call_cleanup/3 Setup or a tabled evaluation.

static bool slice_up(query *q)
{
	if (!q->yield_at || q->run_hook || (q->is_task && (q->sig_block || tbl_busy(q))))
		return false;

	return (monotonic_time_in_usec() / 1000) > q->yield_at;
}

// The built-in c walked a term or bound a variable with no room to, so what it made of that doesn't count: raise it, as any
// other built-in short of memory does. If more than that had no room, or it threw or gave way, the query ends.

static void walk_failed(query *q, cell *c, pl_ctx c_ctx)
{
	if (q->did_throw || q->yielded || q->abort)
		return;

	q->retry = QUERY_OK;
	q->st.instr = c;
	throw_error(q, c, c_ctx, "resource_error", "memory");
}

// What a query allocates is charged to its account, if it has one, while it runs, and its bigint work to its budget:
// one without a budget, run inside one with, isn't held to the other's.

bool start(query *q)
{
	query *save = g_running;
	g_running = q;
#if TPL_FEATURE_NODES
	const unsigned account = alloc_account_entered();
	mp_work *w = mp_work_get();
	const mp_work work = *w;
	alloc_account_enter(q->account);
	*w = (mp_work){0};

	if (q->budget)
		charge_work(q);

	bool ok = start_(q);
	*w = work;
	alloc_account_enter(account);
#else
	bool ok = start_(q);
#endif
	g_running = save;
	return ok;
}

static bool start_(query *q)
{
	q->yielded = false;
	bool done = false;
#if USE_THREADS
	thread *sig_t = signal_thread(q);
#endif

	while (!done && !q->error) {
		if ((q->dirty_cnt >= q->purge_at) && !q->pl->is_multithreaded)
			purge_reclaimed(q);

		if (interrupt_pending(q)) {
			switch (check_interrupt(q)) {
				case 1: return true;
				case -1: q->retry = true;
				default: continue;
			}
		}

#if USE_THREADS
		// Not while a retry is pending: retry_choice() below would restore
		// the choicepoint over the handler, and the signal, already taken
		// off the queue, was lost. The next pass delivers it. Nor inside a
		// block, but where a sandbox's gives way to a kill.

		if (sig_t && list_count(&sig_t->signals) && !q->retry && block_gives_way(q, true)) {
			// A cancel is for the thread, not for the task it finds running: back to the scheduler, whose caller ends.

			if (q->is_task && sig_t->cancel_requested) {
				q->total_goals++;				// which it takes off, as this goal isn't counted yet

				if (!do_yield_before(q))
					break;
			}

			q->did_throw = false;
			do_signal(q, sig_t);

			if (q->abort)
				break;

			if (q->st.instr)
				proceed(q);

			if (q->did_throw)				// no memory to run it in
				goto MORE;
		}
#endif

		if (q->retry) {
			switch (retry_choice(q)) {
				case 0: done = true; continue;
				case -1: proceed(q); goto MORE;
				case -2: q->retry = false; break;
			}
		}

		if (!is_callable(q->st.instr)
			&& (q->run_init || !is_list(q->st.instr))) {
			cell *p1 = deref(q, q->st.instr, q->st.cur_ctx);
			pl_ctx p1_ctx = q->latest_ctx;

			if (!bif_call_0(q, p1, p1_ctx)) {
				if (is_var(p1))
					break;

				continue;
			}
		}

		Trace(q, q->st.instr, q->st.cur_ctx, CALL);
		cell *save_cell = q->st.instr;
		pl_ctx save_ctx = q->st.cur_ctx;
		q->cycle_error = q->did_throw = false;
		q->total_goals++;

		// The stack_limit passed, call_with_inference_limit/3's
		// limit reached, or a task cancelled. Each is cleared before its throw, so the handler
		// runs unlimited; call_with_inference_limit/3 puts back the next
		// limit out. One test per goal while none is armed.
		//
		// A sandbox's budget or memory passed ends its actor: limit_out stays, and each goal throws an abort, which
		// catch/3 passes by, so neither a catch nor a cleanup keeps it going. Not inside a library's sig_atomic/1, which
		// would be left half done, though a sandbox's or user's goal there is thrown at, as setup_call_cleanup/3 runs a
		// setup so. The actor's own catcher stops the throws as it takes the ball (begins_death_path() in
		// bif_control.c), so its death path runs.

		if (q->goal_trap) {
			const char *ball = NULL;

			if (q->goal_trap != TRAP_SLICE) {
				if (q->budget)
					charge_work(q);

				if (g_gc_every ? !(q->total_goals % g_gc_every) : q->gc_due)
					gc_at_goal(q);

#if TPL_FEATURE_NODES
				if (q->account && !q->stack_over && !q->limit_out && alloc_account_over(q->account))
					q->stack_over = true;
#endif

				if (q->stack_over) {
					q->stack_over = false;

					if (!q->budget)
						ball = "error(resource_error(stack),stack_limit)";
					else if (!q->limit_out)
						q->limit_out = LIMIT_STACK;
				} else if (q->inference_limit && (q->total_goals > q->inference_limit)) {
					q->inference_limit = 0;
					ball = "'$inference_limit_exceeded'";
				} else if (q->cancel_due && block_gives_way(q, true)) {
					q->cancel_due = false;

					// An actor's is a kill, which catch/3 passes by, as a thread actor's thread_cancel/1 does, so a
					// recovery that loops can't keep it going; cleanups and its death path take it as an abort's.

					ball = q->actor_task ? "error('$abort'(abort),task_cancel/1)" : "error(unwind(abort),task_cancel/1)";
				}

#if TPL_FEATURE_NODES
				if (q->budget_at && (q->total_goals > q->budget_at) && !q->limit_out)
					q->limit_out = LIMIT_BUDGET;

				if (!ball && q->limit_out && !q->actor_down && !q->death_path && block_gives_way(q, false))
					ball = "error('$abort'(sandbox_limit),sandbox)";
#endif

				q->goal_trap = goal_trap_armed(q);
			} else if (!q->yield_at)
				q->goal_trap = 0;

			if (ball) {
				// A redo has popped its choice, which the unwind won't see

				if (q->retry)
					abandon_choice(q, GET_CHOICE(q->st.cp), q->st.cp);

				q->did_throw = true;
				find_exception_handler_text(q, ball);

				if (q->abort)
					break;

				if (q->st.instr)
					proceed(q);

				goto MORE;
			}

			// A slice is up at a user goal too, so a loop that calls no builtin gives way. Not on a redo, which
			// the goal run afresh would lose.

			if (q->yield_at && !q->retry && ((q->total_goals - q->last_check) >= YIELD_INTERVAL)) {
				q->last_check = q->total_goals;
				check_pressure(q);
				check_stack_limit(q);

				if (slice_up(q) && !do_yield_before(q))
					break;
			}
		}

		if (is_builtin(q->st.instr)) {
			q->total_inferences++;
			bool status;

#if USE_FFI
			if (q->st.instr->bif_ptr->ffi) {
				if (q->st.instr->bif_ptr->evaluable)
					status = wrap_ffi_function(q, q->st.instr->bif_ptr);
				else
					status = wrap_ffi_predicate(q, q->st.instr->bif_ptr);
			} else
#endif
				status = q->st.instr->bif_ptr->fn(q);

			if (q->deferred_frees) {
				if (q->walk_oom)
					walk_failed(q, save_cell, save_ctx);

				release_deferred(q);
			}

			if (q->retry == QUERY_NOOP) {
				q->retry = QUERY_OK;
				continue;
			}

			// An unhandled throw has already drained every choicepoint,
			// so there is no goal left to advance past. In an engine the
			// bottom barrier then restores the instruction pointer it
			// captured before the goal was installed - a NULL one, which
			// proceed() dereferenced. MORE handles a NULL instr already.

			if (q->did_throw) {
				// Unhandled, or an abort: stop here, as resuming frames winds the heap back over the ball a thread hands to join.

				if (q->abort)
					break;

				if (q->st.instr)
					proceed(q);

				goto MORE;
			}

			// A threshold, not a modulo: a multiple that lands on a user call skips the check, in some loops every time.

			if ((q->total_goals - q->last_check) >= YIELD_INTERVAL) {
				q->last_check = q->total_goals;
				check_pressure(q);
				check_stack_limit(q);

				if (slice_up(q) && !do_yield_then(q, status))
					break;
			}

			if (!status || q->abort) {
				Trace(q, q->st.instr, q->st.cur_ctx, FAIL);
				q->retry = QUERY_RETRY;

				if (q->yielded)
					break;

				q->total_backtracks++;
				continue;
			}

			if (q->run_hook)
				do_post_unify_hook(q, true);

			Trace(q, save_cell, save_ctx, EXIT);
			proceed(q);
		} else if (!q->run_init && is_list(q->st.instr)) {
			const bool ok = consultall(q, q->st.instr, q->st.cur_ctx);

			if (q->did_throw) {
				if (q->deferred_frees)
					release_deferred(q);

				if (q->abort)
					break;

				if (q->st.instr)
					proceed(q);

				goto MORE;
			}

			if (!ok) {
				Trace(q, q->st.instr, q->st.cur_ctx, FAIL);
				q->retry = QUERY_RETRY;
				q->total_backtracks++;
				continue;
			}

			Trace(q, save_cell, save_ctx, EXIT);
			proceed(q);
		} else {
			q->total_inferences++;

			if (!match_head(q)) {
				Trace(q, q->st.instr, q->st.cur_ctx, FAIL);
				q->retry = QUERY_RETRY;
				q->total_backtracks++;
				continue;
			}

			if (q->did_throw) {
				if (q->deferred_frees)
					release_deferred(q);

				if (q->abort)
					break;

				if (q->st.instr)
					proceed(q);

				goto MORE;
			}

			if (q->run_hook)
				do_post_unify_hook(q, false);
		}

		MORE:

		q->retry = QUERY_OK;

		while (!q->st.instr || is_end(q->st.instr)) {
			if (resume_frame(q)) {
				proceed(q);
				continue;
			}

			// A task runs its goal once, with nobody to ask for more.

			if (q->top && !q->run_init && !q->is_task && any_outstanding_choices(q)) {
				if (!check_redo(q))
					break;

				q->status = true;
				return true;
			}

			done = q->status = true;
			break;
		}

		if (q->oom) {
			q->error = true;
			break;
		}
	}

	if (q->oom && q->error)
		printf("\nresource_error(memory). %%query terminated\n");

	if (q->deferred_frees)
		release_deferred(q);

	if (q->error || q->abort)
		drop_alarms(q);

	if (q->halt)
		q->error = false;
	else if (q->do_dump_vars && !q->abort && q->status && !q->error)
		dump_vars(q, false);

	return true;
}

// Frame 0 is one run from the first page's start, which grows to fit only while nothing else can point into it.

static bool layout_frame0(query *q, unsigned num_vars)
{
	slot_page *a = q->slot_pages;
	size_t size = a->end - a->slots;

	if (num_vars > size) {
		const uintptr_t lo = (uintptr_t)a->slots, hi = (uintptr_t)a->end;
		size_t n = alloc_grow(q, (void**)&a->slots, sizeof(slot), num_vars, (size_t)num_vars * 5 / 4);

		if (!n) {
			q->error = true;
			return false;
		}

		memset(a->slots + size, 0, sizeof(slot) * (n - size));
		a->end = a->slots + n;

		// Frames still pointing at the first page, unused ones included, follow it.

		for (pl_idx i = 0; i < q->frame_pages_size; i++) {
			for (unsigned j = 0; q->frame_pages[i] && (j < FRAME_PAGE_SIZE); j++) {
				frame *f = q->frame_pages[i] + j;

				if (((uintptr_t)f->slots >= lo) && ((uintptr_t)f->slots <= hi))
					f->slots = a->slots + ((uintptr_t)f->slots - lo) / sizeof(slot);

				if (((uintptr_t)f->ovf >= lo) && ((uintptr_t)f->ovf <= hi))
					f->ovf = a->slots + ((uintptr_t)f->ovf - lo) / sizeof(slot);
			}
		}
	}

	frame *f = get_frame(q, 0);
	f->slots = f->ovf = a->slots;
	f->initial_slots = f->actual_slots = num_vars;
	q->st.sp_page = a;
	q->st.sp = a->slots + num_vars;
	return true;
}

// Lets go of what every live slot holds, leaving it unbound: pages before
// sp's hold their used count of live slots, pages after it none. For a
// query run again, as a thread's is for its at_exit goal, whose frame 0
// would otherwise start bound as the last goal left it.

void release_slots(query *q)
{
	for (slot_page *a = q->slot_pages; a; a = a->next) {
		const slot *end = a == q->st.sp_page ? q->st.sp : a->slots + a->used;

		for (slot *e = a->slots; e < end; e++) {
			unshare_cell(&e->c);
			memset(e, 0, sizeof(slot));
		}

		if (a == q->st.sp_page)
			break;
	}
}

bool execute(query *q, cell *cells, unsigned num_vars)
{
	q->retry = q->halt = q->error = q->abort = false;
	q->pl->did_dump_vars = false;
	q->st.instr = cells;
	q->is_redo = q->noretry = false;
	free_ball_image(q->cleanup_ball);
	q->cleanup_ball = NULL;
	q->residue_depth = 0;
	q->residue_sticky = false;
	q->collapse_ctx = 0;
	q->hook_tp = 0;

	// Frame 0 is the query's own and the global store follows it, so the stack starts past both.

	q->st.fp = FIRST_STACK_FRAME;

	frame *f = GET_FRAME(0);

	// engine_create() can leave frame 0 with an overflow run already, and sp above it.

	if (((f->ovf == q->slot_pages->slots) || (f->actual_slots != num_vars)) && !layout_frame0(q, num_vars))
		return false;

	f->dbgen = ++q->pl->dbgen;
	return start(q);
}

// Off live_queries, freeing what this query adopted and what retained no remaining query was alive to touch.

static void leave_live(query *q)
{
	prolog *pl = q->pl;
	list doomed;
	list_init(&doomed);
	acquire_lock(&pl->live_guard);

	if (q->live_prev)
		q->live_prev->live_next = q->live_next;
	else
		pl->live_queries = q->live_next;

	if (q->live_next)
		q->live_next->live_prev = q->live_prev;

	rule *r;

	while ((r = list_pop_front(&q->adopted)) != NULL)
		list_push_back(&doomed, r);

	if (list_count(&pl->retained)) {
		uint64_t oldest = UINT64_MAX;

		for (const query *o = pl->live_queries; o; o = o->live_next) {
			if (o->qid < oldest)
				oldest = o->qid;
		}

		while (((r = list_front(&pl->retained)) != NULL) && (r->touch_at <= oldest))
			list_push_back(&doomed, list_pop_front(&pl->retained));
	}

	release_lock(&pl->live_guard);

	while ((r = list_pop_front(&doomed)) != NULL) {
		clear_clause(&r->cl);
		TPL_free(r);
	}
}

void query_destroy(query *q)
{
	if (!q)
		return;

	if (q->deferred_frees)
		release_deferred(q);

	q->done = true;

	if (q->is_thread)
		oom_reserve_thread(q, false);

	// Off the registry before anything else, so a lookup from another
	// thread can never resolve to a query that is mid-teardown. Safe to
	// call unconditionally: unregister_task()/drain_mailbox() are no-ops
	// for a query that never registered (transient sub-queries, most
	// queries in a single-threaded program), and cheap ones - not worth
	// gating behind is_task when the callee already returns at once for
	// anything that never called task_self/1.

	unregister_task(q);
	drain_mailbox(q);
	free_alarms(q->alarms);
	ws_query_end(q);
	free_captures(q);
	tabling_forget_query(q);
	TPL_free(q->copy_names);
	TPL_free(q->wbuf);

	for (page *a = q->gheap_pages; a;) {
		cell *c = a->cells;

		for (pl_idx i = 0; i < a->idx; i++, c++)
			unshare_cell(c);

		page *save = a;
		a = a->next;
		TPL_free(save->cells);
		TPL_free(save);
	}

	for (page *a = q->heap_pages; a;) {
		cell *c = a->cells;

		for (pl_idx i = 0; i < a->idx; i++, c++)
			unshare_cell(c);

		page *save = a;
		a = a->next;
		TPL_free(save->cells);
		TPL_free(save);
	}

	drop_spare_page(q);
	drop_spare_gpage(q);

	release_slots(q);

	for (unsigned i = 0; i < q->queues_alloc; i++)
		clear_queuen(q, i);

	TPL_free(q->queues);

	// Unlink first, destroy second: the queues are shared now, so a
	// task still sitting in one would be left dangling by the free
	// below. query_destroy() recurses, and each level unlinks its own.

	sched_release(q);

	while (q->tasks) {
		query *task = q->tasks->next;
		query_destroy(q->tasks);
		q->tasks = task;
	}

	// Choicepoints still live at teardown hold undo items of their own.
	// Draining q->undo alone left them behind, so a query that halted -
	// or simply succeeded - with choicepoints outstanding leaked
	// whatever they were holding. Deepest first, the order backtracking
	// would have taken. Each also lets go of the clause prefetch it owns.
	// First they leave the predicates they were reading, which can add to
	// any of the lists.

	leave_deferred(q);

	for (pl_idx i = q->st.cp; i > 0; i--) {
		choice *ch = GET_CHOICE(i - 1);

		if (ch->owns_pr)
			uncount_reader(q, ch->st.pr, ch->st.pr_dbgen);
	}

	for (pl_idx i = q->st.cp; i > 0; i--) {
		choice *ch = GET_CHOICE(i - 1);

		if (ch->undo)
			undo_list_drain(ch->undo);

		release_prefetch(q, ch, i - 1);
	}

	undo_list_drain(&q->undo);
	gvar_store_destroy(&q->gvars);			// after the drain, which can pop its entries

#if USE_THREADS
	if (q->locks_held)
		release_task_locks(q);
#endif

	TPL_free(q->names);
	TPL_free(q->marks);
	TPL_free(q->ignores);
	mp_int_clear(&q->tmp_ival);
	mp_rat_clear(&q->tmp_irat);
	query_purge_dirty_list(q);
	parser_destroy(q->p);
	for (trail_page *a = q->trail_pages; a;) {
		trail_page *save = a;
		a = a->next;
		TPL_free(save->entries);
		TPL_free(save);
	}
	for (choice_page *a = q->choice_pages; a;) {
		choice_page *save = a;
		a = a->next;

		for (pl_idx i = 0; i < save->page_size; i++)
			TPL_free(save->entries[i].undo);

		TPL_free(save->entries);
		TPL_free(save);
	}
	free_slot_pages(q->slot_pages);
	release_globals(q);

	for (unsigned k = 1; k <= MAX_GLOBAL_CHUNKS; k++)
		TPL_free(q->g_chunks[k]);

	TPL_free(q->esc_buf);
	TPL_free(q->esc_frames);

	for (pl_idx i = 0; i < q->frame_pages_size; i++)
		TPL_free(q->frame_pages[i]);
	TPL_free(q->frame_pages);
	TPL_free(q->tmp_heap);
	TPL_free(q->tabs);
	TPL_free(q->unify_seen);
	TPL_free(q->vgens);

	if (q->owns_top) {
		parser_destroy(q->top);
		q->top = NULL;
	}

	release_pl_terms(q);			// the embedding API's term handles
	TPL_free(q->terms);
	free_ball_image(q->engine_ball);
	free_ball_image(q->ffi_image);
	free_traces(q);
	TPL_free(q->ffi_ball);
	free_ball_image(q->cleanup_ball);

	leave_live(q);
	q->pl->q_cnt--;
	const unsigned account = q->owns_account ? q->account : 0;
	TPL_free(q);
	alloc_account_close(account);
}

static query *query_create_(module *m, bool is_task)
{
#ifdef INDEX_PROFILE
	if (!g_index_profile_registered) {
		g_index_profile_registered = true;
		atexit(index_profile_report);
	}
#endif

	query *q = TPL_calloc(1, sizeof(query));

	if (q)
		q->purge_at = PURGE_DIRTY_AT;

	if (!q)
		return NULL;

	q->parser_m = m;
	q->depth_limit = g_max_depth;
	q->goal_trap = g_gc_every != 0;
	q->is_task = is_task;
	q->gc_trigger = gc_least_trigger(q);
	q->out_of = g_running;				// a directive's or an expansion's writes are its caller's output

	q->pl = m->pl;
#if USE_THREADS
	q->thread_ptr = created_thread();
#endif
	acquire_lock(&q->pl->live_guard);
	const bool is_main_root = !g_query_id;
	q->qid = g_query_id++;
	q->live_next = q->pl->live_queries;

	if (q->live_next)
		q->live_next->live_prev = q;

	q->pl->live_queries = q;
	release_lock(&q->pl->live_guard);
	q->pl->q_cnt++;

	if (is_main_root)
		m->pl->main_thread->q = q;

	enter_module(q, m);
	q->trace = m->pl->trace;
	q->flags = m->flags;
	q->get_started = wall_time_in_usec();
	q->cpu_time = q->time_cpu_last_started = q->st.cpu_time = cpu_time_in_usec();
	q->max_depth = m->pl->def_max_depth;
	q->vgen = 1;
	q->double_quotes = false;

#ifndef __wasi__
	q->rand_seed = seed_from(getpid(), q->qid);
#else
	q->rand_seed = seed_from(clock(), q->qid);
#endif

	//if (is_threaded) q->trace = 1;

	mp_int_init(&q->tmp_ival);
	mp_rat_init(&q->tmp_irat);

	// Allocate these now...

	q->frame_pages_size = 1;

	// Undo what the setup above touched in the prolog state, or a failed
	// query would leave a dangling main_thread->q and a bumped q_cnt.

	#define BAIL_OUT() {									\
		if (is_main_root) m->pl->main_thread->q = NULL;		\
		q->pl->q_cnt--;										\
		leave_live(q);										\
		mp_int_clear(&q->tmp_ival);							\
		mp_rat_clear(&q->tmp_irat);							\
		if (q->frame_pages) TPL_free(q->frame_pages[0]);	\
		TPL_free(q->frame_pages);							\
		TPL_free(q);										\
		return NULL;										\
	}

	q->frame_pages = TPL_calloc(q->frame_pages_size, sizeof(frame *));

	if (!q->frame_pages)
		BAIL_OUT();

	q->frame_pages[0] = TPL_calloc(FRAME_PAGE_SIZE, sizeof(frame));

	if (!q->frame_pages[0])
		BAIL_OUT();

	const unsigned nslots = is_task ? TASK_NBR_SLOTS : INITIAL_NBR_SLOTS;
	q->slot_pages = TPL_calloc(1, sizeof(slot_page));
	slot *slots = TPL_calloc(nslots, sizeof(slot));

	if (!q->slot_pages || !slots) {
		TPL_free(q->slot_pages);
		TPL_free(slots);
		BAIL_OUT();
	}

	#undef BAIL_OUT

	q->slot_pages->slots = q->st.sp = slots;
	q->slot_pages->end = slots + nslots;
	q->st.sp_page = q->slot_pages;

	for (unsigned i = 0; i < FRAME_PAGE_SIZE; i++)
		q->frame_pages[0][i].slots = q->frame_pages[0][i].ovf = slots;

	// Allocate these later as needed...

	q->heap_size = INITIAL_NBR_HEAP_CELLS;
	q->tmph_size = INITIAL_NBR_CELLS;


	frame *f = GET_CURR_FRAME();
	f->prev = CTX_NUL;

	rearm_oom_reserve(q);
	clear_write_options(q);
	return q;
}

query *query_create(module *m)
{
	return query_create_(m, false);
}

query *query_create_threaded(module *m)
{
	query *t = query_create_(m, false);

	if (!t)
		return NULL;

	t->is_thread = true;
	oom_reserve_thread(t, true);
	t->depth_limit = THREAD_STACK_SIZE / 1024;	// made here but run on the new thread's stack
	t->out_of = NULL;					// and its output is its own
	return t;
}

#if TPL_FEATURE_NODES
// A sandbox's limits hold in all its actors make: the budget afresh for a new actor or engine, what is left of it for
// a query run inside this one's turn, and the memory limit as it is. Nothing for a query in no sandbox.

void inherit_limits(query *subq, const query *q, bool fresh)
{
	if (!q->budget)
		return;

	uint64_t left = q->budget_at > q->total_goals ? q->budget_at - q->total_goals : 1;
	subq->budget = q->budget;
	subq->budget_at = subq->total_goals + (fresh ? q->budget : left);
	subq->limit_out = fresh ? 0 : q->limit_out;
	subq->stack_limit = q->stack_limit;
	subq->goal_trap = goal_trap_armed(subq);

	// A task opens its own account; a subquery, or a task where none is free, charges its query's.

	if (q->account) {
		subq->account = subq->is_task ? alloc_account_open(q->stack_limit) : 0;
		subq->owns_account = subq->account != 0;

		if (!subq->account)
			subq->account = q->account;
	}
}
#endif

static query *create_subquery(query *q, cell *instr, bool is_task)
{
	query *subq = query_create_(running_module(q), is_task);
	if (!subq) return NULL;
	subq->parent = q;
	subq->out_of = q;
	subq->thread_ptr = q->thread_ptr;
	subq->sig_block = q->sig_block;
	subq->block_held = q->block_held;
	subq->sandbox = q->sandbox;				// a sandbox's tag holds in all it runs
	inherit_limits(subq, q, false);
	subq->st.fp = FIRST_STACK_FRAME;
	subq->top = q->top;

	cell *tmp = prepare_call(subq, false, instr, q->st.cur_ctx, 1);

	if (!tmp) {
		query_destroy(subq);
		return NULL;
	}

	pl_idx num_cells = tmp->num_cells;
	make_end(tmp+num_cells);
	subq->st.instr = tmp;

	frame *fsrc = GET_FRAME(q->st.cur_ctx);
	frame *fdst = get_frame(subq, 0);

	if (!layout_frame0(subq, fsrc->actual_slots)) {
		query_destroy(subq);
		return NULL;
	}

	fdst->dbgen = ++q->pl->dbgen;
	return subq;
}

query *query_create_subquery(query *q, cell *instr)
{
	return create_subquery(q, instr, false);
}

// For a goal that has already been cloned and rebased into a numbering
// of its own. query_create_subquery() copies by reference against the
// caller's context, and a context is just a frame index - meaningless in
// a query with its own frames, which is why a caller's bindings never
// reached the task. Here the cells are taken as they stand and the
// frame is sized from the goal itself, the way execute() does it for a
// thread.

static query *create_subquery_rebased(query *q, cell *instr, pl_idx num_cells, unsigned num_vars, bool is_task)
{
	query *subq = query_create_(running_module(q), is_task);
	if (!subq) return NULL;
	subq->parent = q;
	subq->out_of = q;
	subq->thread_ptr = q->thread_ptr;		// so a task joins the run queue of the thread that spawned it
	subq->sig_block = q->sig_block;
	subq->block_held = q->block_held;
	subq->sandbox = q->sandbox;				// so a sandboxed actor's tasks and actors are its sandbox's too
	inherit_limits(subq, q, is_task);
	subq->st.fp = FIRST_STACK_FRAME;
	subq->top = q->top;

	cell *tmp = alloc_heap(subq, num_cells+1);

	if (!tmp) {
		query_destroy(subq);
		return NULL;
	}

	dup_cells(tmp, instr, num_cells);
	make_end(tmp+num_cells);
	subq->st.instr = tmp;

	if (!layout_frame0(subq, num_vars)) {
		query_destroy(subq);
		return NULL;
	}

	get_frame(subq, 0)->dbgen = ++q->pl->dbgen;
	return subq;
}

query *query_create_subquery_rebased(query *q, cell *instr, unsigned num_vars)
{
	return create_subquery_rebased(q, instr, instr->num_cells, num_vars, false);
}

query *query_create_task_rebased(query *q, cell *instr, unsigned num_vars)
{
	query *t = create_subquery_rebased(q, instr, instr->num_cells, num_vars, true);
	if (!t) return NULL;
	t->sig_block = t->block_held = 0;		// a task runs apart from its spawner
	return t;
}

// As query_create_task_rebased(), for a run of goals rather than one: task_fork/0's continuation.

query *query_create_task_code(query *q, cell *code, pl_idx num_cells, unsigned num_vars)
{
	query *t = create_subquery_rebased(q, code, num_cells, num_vars, true);
	if (!t) return NULL;
	t->sig_block = t->block_held = 0;
	return t;
}

// A query for a foreign callback's goal, run on q's stack in the middle of q's foreign call: instr is numbered from
// 0 as for a task, writes go where q's go, and it stops at its first answer, having no toplevel to ask for more.

query *query_create_callback(query *q, module *m, cell *instr, unsigned num_vars)
{
	query *subq = query_create_(m, false);
	if (!subq) return NULL;
	subq->parent = q;
	subq->out_of = q;
	subq->thread_ptr = q->thread_ptr;
	subq->sig_block = q->sig_block;
	subq->block_held = q->block_held;
	subq->sandbox = q->sandbox;
	inherit_limits(subq, q, false);
	subq->depth_limit = q->depth_limit;
	subq->is_callback = true;
	subq->st.fp = FIRST_STACK_FRAME;

	pl_idx num_cells = instr->num_cells;
	cell *tmp = alloc_heap(subq, num_cells+1);

	if (!tmp) {
		query_destroy(subq);
		return NULL;
	}

	dup_cells(tmp, instr, num_cells);
	make_end(tmp+num_cells);
	subq->st.instr = tmp;

	if (!layout_frame0(subq, num_vars)) {
		query_destroy(subq);
		return NULL;
	}

	get_frame(subq, 0)->dbgen = ++q->pl->dbgen;
	return subq;
}
