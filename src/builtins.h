#include <ctype.h>
#include <errno.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

#include "internal.h"
#include "heap.h"

#if USE_FFI
bool wrap_ffi_function(query *q, builtins *bif_ptr);
bool wrap_ffi_predicate(query *q, builtins *bif_ptr);
builtins *ffi_evaluable_twin(const builtins *bif_ptr);
#endif

#define is_callable_or_var(c) (is_callable(c) || is_var(c))
#define is_list_or_nil(c) (is_list(c) || is_nil(c))
#define is_list_or_atom_or_var(c) (is_list(c) || is_atom(c) || is_var(c))
#define is_list_or_nil_or_var(c) (is_list_or_nil(c) || is_var(c))
#define is_list_or_var(c) (is_list(c) || is_var(c))
#define is_nil_or_var(c) (is_nil(c) || is_var(c))
#define is_compound_or_atom(c) (is_compound(c) || is_atom(c))
#define is_compound_or_var(c) (is_compound(c) || is_var(c))
#define is_atomic_or_var(c) (is_atomic(c) || is_var(c))
#define is_atom_or_var(c) (is_atom(c) || is_var(c))
#define is_atom_or_integer(c) (is_atom(c) || is_integer(c))
#define is_atom_or_list_or_nil(c) (is_atom(c) || is_list_or_nil(c))
#define is_atom_or_compound(c) (is_atom(c) || is_compound(c))
#define is_number_or_var(c) (is_number(c) || is_var(c))
#define is_float_or_var(c) (is_float(c) || is_var(c))
#define is_integer_or_var(c) (is_integer(c) || is_var(c))
#define is_integer_or_atom(c) (is_integer(c) || is_atom(c))
#define is_smallint_or_var(c) (is_smallint(c) || is_var(c))
#define is_smallint_or_atom(c) (is_smallint(c) || is_atom(c))
#define is_stream(c) (get_stream(q,c) >= 0)
#define is_stream_or_alias(c) (get_stream(q,c) >= 0)
#define is_input_stream_or_alias(c) (get_input_stream(q,c) >= 0)
#define is_output_stream_or_alias(c) (get_output_stream(q,c) >= 0)
#define is_stream_or_var(c) (is_stream(c) || is_var(c))
#define is_stream_or_compound(c) (is_stream(c) || is_compound(c))
#define is_list_or_atom(c) (is_atom(c) || is_iso_list(c))
#define is_atom_or_list(c) (is_atom(c) || is_iso_list(c))
#define is_atom_or_list_or_var(c) (is_atom(c) || is_iso_list(c) || is_var(c))
// Not a string: "a" is the list [a], which as an atom took char_code("a", C) to 97
#define is_character(c) (is_iso_atom(c) && (C_STRLEN_UTF8(c) == 1))
#define is_character_or_var(c) (is_in_character(c) || is_var(c))
#define is_in_character(c) (is_iso_atom(c) && ((strlen_utf8(C_STR(q, c)) <= 1) || !CMP_STRING_TO_CSTR(q, c, "end_of_file")))
#define is_in_character_or_var(c) (is_in_character(c) || is_var(c))
#define is_in_byte(c) is_int_in(c, -1, 255)
#define is_in_byte_or_var(c) (is_in_byte(c) || is_var(c))
#define is_byte(c) is_int_in(c, 0, 255)
#define is_chars(q,c,ctx) (is_nil(c) || is_string(c) || scan_is_chars_list(q, c, ctx, false) || (is_cstring(c) && !CMP_STRING_TO_CSTR(q, c, "[]")))
#define is_sregex(c) (is_blob(c) && ((c)->flags & FLAG_BLOB_SREGEX))
#define is_hash_context(c) (is_blob(c) && ((c)->flags & FLAG_BLOB_HASH))
#define is_string_or_var(c) (is_string(c) || is_var(c))
#define is_source_sink(c) (is_atom(c) || is_compound(c))
#define is_any(c) true

#define is_iso_list_or_nil(c) (is_iso_list(c) || is_nil(c))
#define is_iso_list_or_nil_or_var(c) (is_iso_list_or_nil(c) || is_var(c))
#define is_iso_list_or_var(c) (is_iso_list(c) || is_var(c))
#define is_iso_atom_or_var(c) (is_iso_atom(c) || is_var(c))
#define is_iso_atomic_or_var(c) (is_iso_atom(c) || is_number(c) || is_var(c))

// A copy of p's text, which may be a list of characters or codes: the clean-up is for an error, a 'type' expected or no memory

#define GET_TEXT_COPY(p, type, dst, ...) { \
	if (is_iso_list(p) && !scan_is_chars_list(q, p, p##_ctx, true)) { \
		__VA_ARGS__; \
		return throw_error(q, p, p##_ctx, "type_error", type); \
	} \
	dst = is_iso_list(p) ? chars_list_to_string(q, p, p##_ctx) : DUP_STRING(q, p); \
	CHECKED(dst, __VA_ARGS__); \
}

bool call_builtin(query *q, cell *c, pl_ctx c_ctx);
void clr_accum(cell *p);

// An evaluated result frees its fresh bigint or rational when it goes out of scope
#define CLEANUP __attribute__((cleanup (clr_accum)))
bool num_to_double(cell *c, pl_flt *d);
pl_flt wait_seconds(cell *c);
cell pi_key(query *q, cell *pn, unsigned arity);
bool check_name_arity(query *q, cell *pn, pl_ctx pn_ctx, cell *pa, pl_ctx pa_ctx, bool dcg, cell **name, unsigned *arity);
bool call_userfun(query *q, cell *c, pl_ctx c_ctx);
void out_printf(query *q, const char *fmt, ...);

#define eval(q,c)														\
	is_evaluable(c) || is_builtin(c) ? (call_builtin(q,c,c##_ctx), q->accum) : \
	is_callable(c) ? (call_userfun(q, c, c##_ctx), q->accum) : *c;		\
	q->accum.flags = 0;													\
	q->accum.num_cells = 1;											\
	if (q->did_throw)													\
		return true; 												\
	if (is_var(c))													\
		return throw_error(q, c, q->st.cur_ctx, "instantiation_error", "number");

bool bif_iso_add_2(query *q);
bool bif_iso_float_1(query *q);
bool bif_iso_integer_1(query *q);
bool bif_rational_1(query *q);

bool do_yield(query *q, int msecs);
bool do_yield_on_stream(query *q, stream *str, bool is_write);
bool do_yield_on_read(query *q, stream *str);
bool do_yield_now(query *q);
bool do_yield_then(query *q, bool status);
bool do_yield_before(query *q);
void do_yield_at(query *q, unsigned int time_in_ms);

// Makes sure a queue depth exists, growing the array if it does not.
bool ensure_queuen(query *q, unsigned qnum);

// findall/3 and findnsols/4 rebuild their result list from the queue
// with end_list(), which dup_cells() - i.e. takes its OWN reference to
// every managed blob. The queue's references (alloc_queuen ->
// dup_cells) are then redundant and must be released, or the blob
// outlives the query. Order matters: unshare only AFTER end_list() has
// taken its refs, or the last one drops to zero and the list gets
// built over freed strbufs.

inline static void free_solns(cell *solns, pl_idx num_cells)
{
	for (cell *c = solns; num_cells--; c++)
		unshare_cell(c);

	TPL_free(solns);
}

inline static void clear_queuen(query *q, pl_idx qnum)
{
	qbuf *b = &q->queues[qnum];
	free_solns(b->queue, b->qp);
	b->queue = NULL;
	b->qp = 0;
}

// Returns false when the nesting limit is reached or the array cannot grow;
// the caller raises resource_error(max_queues) either way. It used to step
// q->st.qnum first and let the caller notice afterwards, which wrote one
// past the end of every one of those arrays before the check was reached.

inline static bool grab_queuen(query *q)
{
	if (((q->st.qnum + 1) >= MAX_QUEUES) || !ensure_queuen(q, q->st.qnum + 1))
		return false;

	q->st.qnum++;
	clear_queuen(q, q->st.qnum);
	return true;
}

inline static void drop_queuen(query *q)
{
	clear_queuen(q, q->st.qnum);
	q->st.qnum--;
}

inline static pl_idx queuen_used(const query *q)
{
	return q->queues[q->st.qnum].qp;
}

inline static cell *get_queuen(query *q)
{
	return q->queues[q->st.qnum].queue;
}

inline static cell *take_queuen(query *q)
{
	qbuf *b = &q->queues[q->st.qnum];
	cell *save = b->queue;
	b->queue = NULL;
	b->qp = 0;
	return save;
}

static inline choice *get_choice(const query *q, pl_idx idx)
{
	choice_page *a = q->choice_current;

	while (a && (idx < a->base))
		a = a->prev;

	while (a && (idx >= (a->base + a->page_size)))
		a = a->next;

	assert(a);
	return a->entries + (idx - a->base);
}
#define GET_CHOICE(i) get_choice(q, (i))
#define GET_CURR_CHOICE() (q->choice_next - 1)
#define GET_PREV_CHOICE() GET_CHOICE(q->st.cp-2)

static inline void pop_choice(query *q)
{
	assert(q->st.cp);
	q->st.cp--;

	if (q->st.cp < q->gc_watch_cp)			// the choice that held a waiting collection's region small is gone
		q->gc_due = q->goal_trap = true;

	// choice_current owns the top live choice.  At a page boundary the
	// decremented cp is the next free slot, so its predecessor is already
	// on the previous page.
	q->choice_next--;

	if (q->choice_next == q->choice_current->entries && q->st.cp)
	{
		q->choice_current = q->choice_current->prev;
		q->choice_next = q->choice_current->entries + q->choice_current->page_size;
	}
}

static inline frame *get_frame(const query *q, pl_idx idx)
{
	return q->frame_pages[idx >> FRAME_PAGE_SHIFT] + (idx & (FRAME_PAGE_SIZE - 1));
}
#define GET_FRAME(i) get_frame(q, (i))
#define GET_CURR_FRAME() GET_FRAME(q->st.cur_ctx)
#define GET_NEW_FRAME() GET_FRAME(q->st.fp)

inline static slot *get_slot(const query *q, const frame *f, unsigned var_num)
{
	return var_num < f->initial_slots
		? f->slots + var_num
		: f->ovf + (var_num - f->initial_slots);
}

// Only what a reference or pointer reaches: whole-store sweeps such as any_attributed() read dead slots as well.

#ifdef GC_DEBUG
#define GC_CHECK(q, c) do { if ((c)->tag == TAG_POISON) gc_poisoned((q), (c)); } while (0)
#else
#define GC_CHECK(q, c)
#endif

__attribute__((always_inline))
inline static cell *deref_from_slot(query *q, cell *c, pl_ctx c_ctx, slot *e)
{
	const frame *f;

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

	if (is_indirect(&e->c)) {
		q->latest_ctx = e->c.val_ctx;
		GC_CHECK(q, e->c.val_ptr);
		return e->c.val_ptr;
	}

	q->latest_ctx = c_ctx;

	if (is_empty(&e->c))
		return c;

	GC_CHECK(q, &e->c);
	return &e->c;
}

__attribute__((always_inline))
inline static cell *deref(query *q, cell *c, pl_ctx c_ctx)
{
	if (!is_var(c)) {
		if (is_indirect(c)) {
			q->latest_ctx = c->val_ctx;
			GC_CHECK(q, c->val_ptr);
			return c->val_ptr;
		}

		q->latest_ctx = c_ctx;
		return c;
	}

	if (is_ref(c))
		c_ctx = c->val_ctx;

	const frame *f = GET_FRAME(c_ctx);
	slot *e = get_slot(q, f, c->var_num);
	return deref_from_slot(q, c, c_ctx, e);
}

#define FIRST_ARG(c) ((c)+1)
#define NEXT_ARG(c) ((c)+(c)->num_cells)

inline static cell *get_nth_arg(cell *c, unsigned n)
{
	c = FIRST_ARG(c);

	while (n--)
		c = NEXT_ARG(c);

	return c;
}

#define GET_RAW_ARG(n,p) \
	cell *p = get_raw_arg(q,n); \
	pl_ctx p##_ctx = q->latest_ctx

#define GET_FIRST_ARG(p,vt) \
	cell *p = get_first_arg(q); \
	pl_ctx p##_ctx = q->latest_ctx; \
	if (!is_##vt(p)) { return q->did_throw ? false : throw_error(q, p, p##_ctx, "type_error", #vt); }

#define GET_FIRST_ARG0(p,vt,p0) \
	cell *p = get_first_arg0(q,p0); \
	pl_ctx p##_ctx = q->latest_ctx; \
	if (!is_##vt(p)) { return q->did_throw ? false : throw_error(q, p, p##_ctx, "type_error", #vt); }

#define GET_FIRST_RAW_ARG(p,vt) \
	cell *p = get_first_raw_arg(q); \
	pl_ctx p##_ctx = q->latest_ctx; \
	if (!is_##vt(p)) { return q->did_throw ? false : throw_error(q, p, p##_ctx, "type_error", #vt); }

#define GET_FIRST_RAW_ARG0(p,vt,p0) \
	cell *p = get_first_raw_arg0(q,p0); \
	pl_ctx p##_ctx = q->latest_ctx; \
	if (!is_##vt(p)) { return q->did_throw ? false : throw_error(q, p, p##_ctx, "type_error", #vt); }

#define GET_NEXT_ARG(p,vt) \
	cell *p = get_next_arg(q); \
	pl_ctx p##_ctx = q->latest_ctx; \
	if (!is_##vt(p)) { return q->did_throw ? false : throw_error(q, p, p##_ctx, "type_error", #vt); }

// As these, for text: a list of characters is taken as the string it equals

#define GET_FIRST_CHARS(p,vt) \
	cell *p = get_first_arg(q); \
	pl_ctx p##_ctx = q->latest_ctx; \
	CHECKED(pack_text(q, &p, p##_ctx)); \
	if (!is_##vt(p)) { return q->did_throw ? false : throw_error(q, p, p##_ctx, "type_error", #vt); }

#define GET_NEXT_CHARS(p,vt) \
	cell *p = get_next_arg(q); \
	pl_ctx p##_ctx = q->latest_ctx; \
	CHECKED(pack_text(q, &p, p##_ctx)); \
	if (!is_##vt(p)) { return q->did_throw ? false : throw_error(q, p, p##_ctx, "type_error", #vt); }

// And for text that is then read up to its NUL

#define GET_FIRST_TEXT(p,vt) \
	GET_FIRST_CHARS(p,vt); \
	CHECKED(end_text(q, &p))

#define GET_NEXT_TEXT(p,vt) \
	GET_NEXT_CHARS(p,vt); \
	CHECKED(end_text(q, &p))

#define GET_NEXT_RAW_ARG(p,vt) \
	cell *p = get_next_raw_arg(q); \
	pl_ctx p##_ctx = q->latest_ctx; \
	if (!is_##vt(p)) { return q->did_throw ? false : throw_error(q, p, p##_ctx, "type_error", #vt); }

// The value v of integer argument p, from min to max: below raises the first error, above the second. Read one with this,
// or with is_int_in() or clamp_int() where nothing is raised, so a bigint isn't taken for its pointer nor a value cut.

#define GET_INT(v,p,min,max,below_type,below_what,above_type,above_what) \
	if (int_below(p, min)) return throw_error(q, p, p##_ctx, below_type, below_what); \
	if (int_above(p, max)) return throw_error(q, p, p##_ctx, above_type, above_what); \
	const pl_int v = get_smallint(p)

inline static cell *get_first_arg(query *q)
{
	q->last_arg = q->st.instr + 1;
	return deref(q, q->last_arg, q->st.cur_ctx);
}

inline static cell *get_first_arg0(query *q, cell *p0)
{
	q->last_arg = p0 + 1;
	return deref(q, q->last_arg, q->st.cur_ctx);
}

inline static cell *get_first_raw_arg(query *q)
{
	q->last_arg = q->st.instr + 1;

	if (is_ref(q->last_arg))
		q->latest_ctx = q->last_arg->val_ctx;
	else
		q->latest_ctx = q->st.cur_ctx;

	return q->last_arg;
}

inline static cell *get_first_raw_arg0(query *q, cell *p0)
{
	q->last_arg = p0 + 1;

	if (is_ref(q->last_arg))
		q->latest_ctx = q->last_arg->val_ctx;
	else
		q->latest_ctx = q->st.cur_ctx;

	return q->last_arg;
}

inline static cell *get_next_arg(query *q)
{
	q->last_arg += q->last_arg->num_cells;
	return deref(q, q->last_arg, q->st.cur_ctx);
}

inline static cell *get_next_raw_arg(query *q)
{
	q->last_arg += q->last_arg->num_cells;

	if (is_ref(q->last_arg))
		q->latest_ctx = q->last_arg->val_ctx;
	else
		q->latest_ctx = q->st.cur_ctx;

	return q->last_arg;
}

inline static cell *get_raw_arg(query *q, int n)
{
	cell *c = q->st.instr + 1;

	for (int i = 1; i < n; i++)
		c += c->num_cells;

	if (is_ref(c))
		q->latest_ctx = c->val_ctx;
	else
		q->latest_ctx = q->st.cur_ctx;

	return c;
}

#define CHECKED(expr, ...) do { if ((expr) == 0) { __VA_ARGS__; \
	return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory"); } } while (0)

// Visit stamps for the walk in progress, in a table beside the slots so a slot is just its cell. An entry counts only
// while q->vgen is its generation, so a bump empties the table as it used to retire every slot's stamp.

void no_walk_room(query *q);
void add_vgen(query *q, const slot *e, uint32_t val);

inline static unsigned vgen_hash(const slot *e, unsigned mask)
{
	return (unsigned)((((uintptr_t)e >> 3) * 0x9E3779B97F4A7C15ULL) >> 40) & mask;
}

inline static uint32_t get_vgen(const query *q, const slot *e)
{
	if ((q->vgens_gen != q->vgen) || !q->vgens_used)
		return 0;

	const unsigned mask = q->vgens_size - 1;

	for (unsigned i = vgen_hash(e, mask); ; i = (i + 1) & mask) {
		const vgen_entry *v = &q->vgens[i];

		if (v->gen != q->vgen)
			return 0;

		if (v->e == e)
			return v->val;
	}
}

inline static void set_vgen(query *q, const slot *e, uint32_t val)
{
	if (q->vgens_gen != q->vgen) {
		q->vgens_gen = q->vgen;
		q->vgens_used = 0;
	}

	if (q->vgens_used) {
		const unsigned mask = q->vgens_size - 1;

		for (unsigned i = vgen_hash(e, mask); ; i = (i + 1) & mask) {
			vgen_entry *v = &q->vgens[i];

			if (v->gen != q->vgen)
				break;

			if (v->e == e) {
				v->val = val;
				return;
			}
		}
	}

	if (val)
		add_vgen(q, e, val);
}

// Stamp e with val and return what it was: one probe for the read and write a walk does at every variable.

inline static uint32_t swap_vgen(query *q, const slot *e, uint32_t val)
{
	if (q->vgens_gen != q->vgen) {
		q->vgens_gen = q->vgen;
		q->vgens_used = 0;
	}

	if (((q->vgens_used + 1) * 2) <= q->vgens_size) {
		const unsigned mask = q->vgens_size - 1;

		for (unsigned i = vgen_hash(e, mask); ; i = (i + 1) & mask) {
			vgen_entry *v = &q->vgens[i];

			if (v->gen != q->vgen) {
				*v = (vgen_entry){ e, q->vgen, val };
				q->vgens_used++;
				return 0;
			}

			if (v->e == e) {
				const uint32_t old = v->val;
				v->val = val;
				return old;
			}
		}
	}

	const uint32_t old = get_vgen(q, e);
	set_vgen(q, e, val);
	return old;
}

// This one leaves original state if a cycle detected...

#define DEREF_CHECKED(any, both, svg, e, c, c_ctx, qvgen)			\
	if (is_var(c)) {												\
		pl_ctx tmp_c_ctx = c_ctx;									\
		any = true;													\
																	\
		if (is_ref(c))												\
			tmp_c_ctx = c->val_ctx;									\
																	\
		const frame *f = GET_FRAME(tmp_c_ctx);						\
		e = get_slot(q, f, c->var_num);								\
		svg = swap_vgen(q, e, qvgen);								\
																	\
		if (svg == qvgen) {											\
			both++;													\
		} else {													\
			c = deref(q, c, tmp_c_ctx);								\
			c_ctx = q->latest_ctx;									\
		}															\
	}

// This one always derefs...

#define DEREF_VAR(any, both, svg, e, c, c_ctx, qvgen)				\
	if (is_var(c)) {												\
		pl_ctx tmp_c_ctx = c_ctx;									\
		any = true;													\
																	\
		if (is_ref(c))												\
			tmp_c_ctx = c->val_ctx;									\
																	\
		const frame *f = GET_FRAME(tmp_c_ctx);						\
		e = get_slot(q, f, c->var_num);								\
		svg = swap_vgen(q, e, qvgen);								\
																	\
		if (svg == qvgen)											\
			both++;													\
																	\
		c = deref_from_slot(q, c, tmp_c_ctx, e);						\
		c_ctx = q->latest_ctx;										\
	}

#define RESTORE_VAR(c, c_ctx, p, p_ctx, qvgen)						\
	if (is_var(c)) {												\
		if (is_ref(c))												\
			c_ctx = c->val_ctx;										\
																	\
		const frame *f = GET_FRAME(c_ctx);							\
		slot *e = get_slot(q, f, c->var_num);						\
		set_vgen(q, e, 0);											\
		p = deref(q, c, c_ctx);										\
		p_ctx = q->latest_ctx;										\
	}

#define START_FUNCTION(q) { \
	errno = 0; \
	if (!q->eval) { \
		if (!q->st.m->flags.unknown) \
			return throw_error(q, q->st.instr, q->st.cur_ctx, "existence_error", "procedure"); \
		else \
			return false; \
	} \
}

bool bif_iso_close_1(query *q);
bool bif_iso_true_0(query *q);
bool bif_iso_fail_0(query *q);
bool bif_iso_call_1(query *q);
bool bif_iso_conjunction_2(query *q);
bool bif_iso_qualify_2(query *q);
bool bif_iso_cut_0(query *q);
bool bif_iso_unify_2(query *q);
bool bif_iso_if_then_2(query *q);
bool bif_soft_if_then_2(query *q);
bool bif_sys_call_check_1(query *q);
bool bif_sys_call_check_2(query *q);
bool bif_sys_succeed_on_retry_1(query *q);
bool bif_sys_succeed_on_retry_2(query *q);
bool bif_sys_fail_on_retry_1(query *q);
bool bif_sys_drop_barrier_1(query *q);
bool bif_sys_block_catcher_1(query *q);
bool bif_sys_catch_3(query *q);
bool bif_sys_catch_exit_1(query *q);
bool bif_sys_reset_handler_1(query *q);
bool bif_sys_call_cleanup_3(query *q);
bool bif_sys_queue_1(query *q);
bool bif_sys_get_level_1(query *q);
bool bif_sys_set_if_var_2(query *q);
bool bif_sys_jump_1(query *q);
bool bif_sys_jump_if_nil_2(query *q);
bool bif_sys_member_3(query *q);
bool bif_sys_cut_1(query *q);
bool bif_parse_csv_file_2(query *q);
bool bif_parse_csv_line_3(query *q);
bool bif_parse_csv_line_2(query *q);
bool bif_sre_compile_2(query *q);
bool bif_sre_matchp_4(query *q);
bool bif_sre_match_4(query *q);
bool bif_sre_substp_4(query *q);
bool bif_sre_subst_4(query *q);
bool bif_call_0(query *q, cell *p1, pl_ctx p1_ctx);
bool bif_statistics_0(query *q);
bool bif_sys_module_1(query *q);
