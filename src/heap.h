#pragma once

#define CALL_SKIP false
#define CALL_NOSKIP true

size_t alloc_grow(query *q, void **addr, size_t elem_size, size_t min_elements, size_t max_elements);

cell *alloc_tmp(query *q, unsigned num_cells);
cell *append_to_tmp(query *q, cell *c, pl_ctx c_ctx);
cell *clone_term_to_tmp(query *q, cell *c, pl_ctx c_ctx);
cell *clone_whole_to_tmp(query *q, cell *c, pl_ctx c_ctx);
cell *clone_goal_to_tmp(query *q, cell *c, pl_ctx c_ctx);
cell *copy_term_to_tmp(query *q, cell *c, pl_ctx c_ctx, bool copy_attrs);

#define get_tmp_heap_start(q) (q)->tmp_heap
#define get_tmp_heap(q,i) ((q)->tmp_heap + (i))
#define tmp_heap_used(q) (q)->tmphp

void trim_heap(query *q);
void drop_spare_page(query *q);
void drop_spare_gpage(query *q);
bool is_heap_since(const query *q, const frame *f, const cell *c);
bool is_on_heap(const query *q, const cell *c);
cell *alloc_gheap(query *q, unsigned num_cells);
void trim_gheap(query *q);
bool is_kept(const query *q, const cell *c);

const void *var_key(uint64_t *buf, pl_ctx ctx, unsigned var_num);
skiplist *var_map_create(void);
bool var_map_app(skiplist *m, const void *k, const void *v);

cell *alloc_queuen(query *q, unsigned qnum, const cell *c);

void fix_list(cell *c);
unsigned rebase_term(query *q, cell *c, unsigned start_nbr, bool copy_attrs);
unsigned rebase_detached(cell *c);
cell *join_cycles(query *q, cell *c);
void image_to_goal(cell *img);

#define is_image(c) (is_interned(c) && ((c)->flags & FLAG_INTERNED_CYCLES))		// a cyclic term's, see cyclic_to_tmp()

// These allocate on the heap...

cell *allocate_structure(query *q, const char *functor, const cell *c);
cell *append_structure(query *q, const cell *c);
cell *end_structure_heap(query *q);

cell *allocate_list(query *q, const cell *c);
cell *append_list(query *q, const cell *c);
cell *end_list(query *q);
cell *end_list_made(query *q);
void append_text(query *q, const char *s, size_t n, bool as_string);
MUST_CHECK bool append_list_made(query *q, cell *c);
void abandon_list_made(query *q);

cell *init_tmp_heap(query *q);

// Heap space, freed on backtracking or when its frame returns; import_term() mallocs a block only backtracking frees.

cell *alloc_heap(query *q, unsigned num_cells);
bool end_text(query *q, cell **pp);
bool plain_text(query *q, cell **pp);
MUST_CHECK bool pack_text(query *q, cell **pp, pl_ctx p_ctx);
cell *clone_term_to_heap(query *q, cell *c, pl_ctx c_ctx);
cell *copy_term_to_heap(query *q, cell *c, pl_ctx c_ctx, bool copy_attrs);
cell *copy_term_to_heap_with_replacement(query *q, cell *c, pl_ctx c_ctx, bool copy_attrs, cell *from, pl_ctx from_ctx, cell *to, pl_ctx to_ctx);
cell *import_term(query *q, cell *c, pl_ctx c_ctx);
cell *import_term_to_heap(query *q, cell *c, pl_ctx c_ctx);
void unmark_body(cell *c);
void free_detached_term(cell *c);

// The global-region collector, in gc.c (docs/gc-design.md).
extern uint64_t g_gc_cells;
extern unsigned g_gc_every;
void gc_config(void);
void gc_at_goal(query *q);
uint64_t gc_least_trigger(const query *q);

#define GC_UNDO_CELLS 4		// what an undo item and its allocation cost, in cells, for the collector's counts
void gc_poisoned(query *q, const cell *c);

// What start_() checks before a goal: a stack or inference limit, a sandbox's, a cancel, or a collection, and a task's slice. Whatever
// sets q->goal_trap from scratch sets it from this, or a collection that is due waits for the next allocation. Arming
// any of the rest sets it true, so TRAP_SLICE alone, which only counts goals, means nothing else is armed.
#define TRAP_SLICE 2
static inline uint8_t goal_trap_armed(const query *q)
{
	return (q->stack_over || q->inference_limit || q->budget_at || q->limit_out || q->cancel_due || g_gc_every || q->gc_due)
		| (q->yield_at ? TRAP_SLICE : 0);
}

void undo_item_value(query *q, const undo_item *u, void (*fn)(void *arg, cell *c), void *arg);
