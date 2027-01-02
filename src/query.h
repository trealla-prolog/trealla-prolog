#pragma once

#include "parser.h"
#include "builtins.h"

typedef struct {
	int sep, quote;
	unsigned arity;
	bool trim, numbers, use_strings;
	const char *functor;
} csv;

query *query_create(module *m);
query *query_create_threaded(module *m);
query *query_create_subquery(query *q, cell *instr);
void query_destroy(query *q);
bool release_oom_reserve(query *q);

bool push_choice(query *q);
bool push_barrier(query *q);
bool push_succeed_on_retry_with_barrier(query *q, pl_idx skip);
bool push_succeed_on_retry(query *q, pl_idx skip);
bool push_fail_on_retry_with_barrier(query *q);
bool push_reset_handler(query *q);
uint8_t open_captures(const query *q);
bool push_catcher(query *q, enum q_retry type);

bool do_retract(query *q, module *m, cell *p1, pl_ctx p1_ctx, enum clause_type is_retract);
bool do_read_term(query *q, stream *str, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx, char *src);
query *query_create_subquery_rebased(query *q, cell *instr, unsigned num_vars);
query *query_create_task_rebased(query *q, cell *instr, unsigned num_vars);
query *query_create_task_code(query *q, cell *code, pl_idx num_cells, unsigned num_vars);
query *query_create_callback(query *q, module *m, cell *instr, unsigned num_vars);
query *query_running(void);

bool do_yield(query *q, int msecs);
bool do_yield_on_stream(query *q, stream *str, bool is_write);
bool do_yield_on_read(query *q, stream *str);
bool do_yield_now(query *q);
void do_yield_at(query *q, unsigned int time_in_ms);
void sched_destroy(thread *t);
void sched_drop_timers(thread *t);
void sched_wake(thread *t);
void sched_promote(query *task);
void sched_release(query *q);
bool register_task(query *q);
void unregister_task(query *q);
thread *find_task_owner(query *q, uint64_t task_id);
void tasks_destroy(thread *t);
void drain_mailbox(query *q);

bool check_slot(query *q, unsigned cnt);
pl_idx slot_index(const query *q, const slot *e);
bool check_trail(query *q);
trail *get_trail(query *q, pl_idx idx);

// The common backtracking path stays inline and normally only decrements a
// cached pointer; it visits the previous page at a boundary.
static inline trail *pop_trail(query *q)
{
	assert(q->st.tp);
	q->st.tp--;
	trail *tr = --q->trail_next;

	if ((tr == q->trail_current->entries) && q->st.tp) {
		q->trail_current = q->trail_current->prev;
		q->trail_next = q->trail_current->entries + q->trail_current->page_size;
	}

	return tr;
}

char *url_encode(const char *src, int len, char *dstbuf, size_t dstlen);
size_t url_decode(const char *src, size_t len, char *dstbuf);
bool query_redo(query *q);
bool has_next_key(query *q);
bool cut(query *q);
bool execute(query *q, cell *cells, unsigned num_vars);
void undo_me(query *q);
int retry_choice(query *q);
void abandon_choice(query *q, choice *ch, pl_idx cp);
void assign_vars(parser *p, unsigned start, bool rebase);
bool start(query *q);
bool match_rule(query *q, module *m, cell *p1, pl_ctx p1_ctx, enum clause_type is_retract, bool pass_gone);
bool match_clause(query *q, module *m, cell *p1, pl_ctx p1_ctx, cell **body, enum clause_type retract, bool pass_gone);
void call_attrs(query *q, cell *attrs);
bool check_redo(query *q);
const char *cycle_slot_name(query *q, unsigned n, char tmpbuf[256]);
const char *answer_name(query *q, cell *c, pl_ctx c_ctx);
void dump_vars(query *q, bool partial);
int check_interrupt(query *q);
bool has_expired_alarm(query *q);
bool next_alarm_delay(query *q, unsigned *ms);
bool task_alarm_due(const query *task, uint64_t *ms);
void free_alarms(alarm_entry *e);
void drop_alarms(query *q);
void enter_alarms(query *e);
void leave_alarms(query *e);
MUST_CHECK bool copy_text(cell *d, const cell *c, bool as_string);
MUST_CHECK bool make_slice(query *q, cell *d, const cell *orig, size_t off, size_t n);
bool unify_text(query *q, cell *p, pl_ctx p_ctx, const char *s, size_t n, bool as_string);
bool unify_sb(query *q, cell *p, pl_ctx p_ctx, stringbuf *sb, bool as_string);
#define SB_unify(q,p,p_ctx,pr,as_string) unify_sb(q, p, p_ctx, &pr##_buf, as_string)
MUST_CHECK bool make_chars(cell *d, const char *s, size_t n);
bool unify_chars(query *q, cell *p, pl_ctx p_ctx, const char *s, size_t n);
void check_pressure(query *q);
void check_stack_limit(query *q);
#define NO_STACK_LIMIT SIZE_MAX
uint64_t stack_limit(const query *q);

// Whether a sandbox's limits, or a kill of its task, may end what a block holds off: none is open, or trusted code
// opened none of those open, and, for a kill, the task is a sandbox's. A block protects state: one the node's own code
// or a library keeping some opened holds; one a sandbox's code, user's or a library keeping none opened gives way.

static inline bool block_gives_way(const query *q, bool kill)
{
#if TPL_FEATURE_NODES
	return !q->sig_block || ((!kill || q->sandbox) && !q->block_held);
#else
	(void)kill;
	return !q->sig_block;
#endif
}

// A sandbox's database barring, budget and limits; without nodes there are no sandboxes, so none bars or limits.

#if TPL_FEATURE_NODES
bool sandbox_db_barred(query *q, const predicate *pr);
bool budget_pays(query *q, uint64_t goals);
bool throw_budget(query *q);
void inherit_limits(query *subq, const query *q, bool fresh);
#else
static inline bool sandbox_db_barred(query *q, const predicate *pr) { (void)q; (void)pr; return false; }
static inline bool budget_pays(query *q, uint64_t goals) { (void)q; (void)goals; return true; }
static inline bool throw_budget(query *q) { (void)q; return false; }
static inline void inherit_limits(query *subq, const query *q, bool fresh) { (void)subq; (void)q; (void)fresh; }
#endif
cell *prepare_call(query *q, bool noskip, cell *p1, pl_ctx p1_ctx, unsigned extras);
bool leads_to_frame_end(const cell *c, unsigned *barriers);
cell *prepare_goal(query *q, bool noskip, cell *p1, pl_ctx p1_ctx, unsigned extras);
int bind_args_to_vars(query *q, cell *c, pl_ctx c_ctx);
pl_idx shared_args_size(const cell *c);

// A compound argument this big goes into a built goal or term as a variable bound to it: one costs what copying 12 cells does
#define SHARE_ARG_CELLS 16
#define is_shared_arg(a) ((a)->num_cells >= SHARE_ARG_CELLS)
cell *prepare_call_body(query *q, bool noskip, cell *clone, cell *p1, pl_ctx p1_ctx, unsigned extras);
bool is_control_functor(pl_idx val_off, unsigned arity);
bool is_control_pair(const cell *c);
bool is_goal_construct(const cell *c);
const cell *first_goal(const cell *c);
void bind_goal(query *q, module *m, cell *p1);
bool call_check(query *q, cell *tmp2, bool *status, bool calln);
bool goal_arg_ok(query *q, cell *p, pl_ctx p_ctx, bool *status);
bool match_head(query *q);
bool check_frame(query *q, unsigned max_vars);

enum undo_item {UNDO_CELLS, UNDO_RULE};
bool undo_on_backtrack(query *q, void *v, enum undo_item type);
bool undo_bb_on_backtrack(query *q, module *m, const char *key, cell *val);
bool undo_gvar_on_backtrack(query *q, void *t, const char *key, uint64_t id);
void gvar_undo(void *t, const char *key, uint64_t id);
cell *gvar_peek(query *q, const char *key);
bool gvar_b_set(query *q, const char *key, cell *v, pl_ctx v_ctx);
void gvars_destroy(void *t);
void gvar_store_destroy(gvar_store *s);
void release_task_locks(query *task);
bool undo_mmap_on_backtrack(query *q, void *addr, size_t len);
void stream_unmap(void *addr, size_t len);
bool unslice_cells(cell *c, pl_idx num_cells);

bool throw_error(query *q, cell *c, pl_ctx c_ctx, const char *err_type, const char *expected);
bool foreign_usable(const cell *c, pl_idx type);
bool throw_foreign_error(query *q, cell *c, pl_ctx c_ctx, pl_idx type);
bool throw_error3(query *q, cell *c, pl_ctx c_ctx, const char *err_type, const char *expected, cell *goal);
bool throw_error2(query *q, cell *c, pl_ctx c_ctx, const char *err_type, const char *expected, cell *goal);

size_t scan_is_chars_list2(query *q, cell *l, pl_ctx l_ctx, bool allow_codes, bool *has_var, bool *is_partial);
size_t scan_is_chars_list(query *q, cell *l, pl_ctx l_ctx, bool allow_codes);
char *chars_list_to_string(query *q, cell *p_chars, pl_ctx p_chars_ctx);
cell *string_to_chars_list(query *q, cell *p);

int create_vars(query *q, unsigned cnt);
cell *skip_max_list(query *q, cell *head, pl_ctx *head_ctx, pl_int max, pl_int *skip, cell *tmp);
cell *term_next(query *q, cell *c, pl_ctx *c_ctx, bool *done);
bool is_cyclic_term(query *q, cell *p1, pl_ctx p1_ctx);
bool is_cyclic_body(query *q, cell *p1, pl_ctx p1_ctx);
bool is_cyclic_goal(query *q, cell *p1, pl_ctx p1_ctx);
bool control_has_var(const cell *c);
bool body_has_goal_var(const cell *c);
bool rebuild_goal(query *q, cell **p1, pl_ctx *p1_ctx, bool *status);
bool expand_goal(query *q, cell **p1, pl_ctx *p1_ctx, bool *status);
bool throw_cyclic_goal(query *q, cell *p1, pl_ctx p1_ctx);
bool cyclic_goal_ok(query *q, cell *p1, pl_ctx p1_ctx, bool *status);
bool is_cyclic_list(query *q, cell *p1, pl_ctx p1_ctx);
bool is_cyclic_qualified(query *q, cell *p, pl_ctx p_ctx);
bool is_acyclic_term(query *q, cell *p1, pl_ctx p1_ctx);
bool do_format(query *q, cell *str, pl_ctx str_ctx, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx);
size_t slicecpy(char *dst, size_t dstlen, const char *src, size_t len);
int new_stream(prolog *pl);
void stream_ready(stream *str);
int get_stream(query *q, cell *p1);
int get_stream_or_engine(query *q, cell *p1);
int get_input_stream(query *q, cell *p1);
int get_output_stream(query *q, cell *p1);
int get_named_stream(prolog *pl, const cell *c);
bool do_cleanup(query *q, cell *p1, pl_ctx c_ctx, uint32_t mid);
bool arm_leftover_cleanups(query *q);
void release_slots(query *q);
void raise_cleanup_ball(query *q);
bool trail_chgen(query *q, pl_ctx ctx, uint64_t was);
bool drop_barrier(query *q, pl_idx cp);
void unmark_shifts(query *q, uint64_t pushed);
bool collect_vars(query *q, cell *p1, pl_ctx p1_ctx);
void collect_vars_begin(query *q);
void collect_vars_add(query *q, cell *p1, pl_ctx p1_ctx);
void collect_vars_end(query *q);
bool check_list(query *q, cell *p1, pl_ctx p1_ctx, bool *is_partial, pl_int *skip);
bool parse_write_params(query *q, cell *c, pl_ctx c_ctx, cell **vnames, pl_ctx *vnames_ctx);
bool has_vars(query *q, cell *p1, pl_ctx p1_ctx);
bool add_trail(query *q, pl_ctx c_ctx, unsigned c_var_nbr, cell *attrs);
void reset_var(query *q, const cell *c, pl_ctx c_ctx, cell *v, pl_ctx v_ctx);
void pin_frame(query *q, pl_ctx ctx);
bool alloc_global(query *q, pl_ctx *ctx, unsigned *var_num);
void global_slot(pl_idx n, pl_ctx *ctx, unsigned *var_num);
cell *globalize(query *q, cell *v, pl_ctx v_ctx);
bool bind_global(query *q, cell *g, const cell *v);
bool globalize_tail_call(query *q, unsigned num_vars);
bool globalize_collapse(query *q, pl_ctx lo);
void pin_refs(query *q, const cell *c, pl_idx num_cells, pl_ctx from);
bool valid_list(query *q, cell *c, pl_ctx c_ctx);
void make_call(query *q, cell *tmp);
void make_call_redo(query *q, cell *tmp);
void make_call_engine(query *q, cell *tmp, cell* c);
bool do_post_unify_hook(query *q, bool is_builtin);
bool do_post_unify_hook_then(query *q, bool is_builtin, const cell *after);
bool do_post_unify_hook_once_then(query *q, const cell *after);
bool do_catch_hook(query *q, cell *ball, pl_ctx ball_ctx);
bool any_attributed(query *q);
bool do_load_file(query *q, cell *p1, pl_ctx p1_ctx);
bool stream_close(query *q, int n);
void stream_hold(query *q, int n);
void stream_hold_str(query *q, stream *str);
void stream_release(query *q);
bool stream_held_closing(const query *q);
void ws_detach(prolog *pl, stream *str);
void ws_query_end(query *q);
void engine_discard(query *q, int n);

// Release a stream slot handed out by new_stream() but never finished
// being built - see the comment on the definition in bif_streams.c.
void unwind_stream(query *q, int n);
bool add_alias(stream *str, char *name);
bool name_stream(query *q, int n, char *filename, char *mode);
bool is_text_encoding(query *q, const cell *c);
bool throw_stream_gone(query *q, stream *str);
bool begin_capture(query *q, stream *str);
bool end_capture_to_stream(query *q);
int write_out(query *q, stream *str, const char *src, size_t len, bool flush);
bool write_or_throw(query *q, stream *str, const char *src, size_t len, bool flush);

// Whether this is a goal that parked in write_out(), run again: it has only to call that, what it wrote being kept.

static inline bool resuming_write(const query *q)
{
	return q->wbuf && q->retry;
}

void leave_predicate(query *q, predicate *pr, uint64_t dbgen, bool is_final);
void leave_predicate_and_drop(query *q, predicate *pr, bool is_final);
void reclaim_predicate(query *q, predicate *pr);
rule *hold_clause(query *q, predicate *pr, uint64_t ref, reader *in);
void leave_reader(query *q, const reader *in);
void retain_rule(prolog *pl, rule *r);
void release_rule(prolog *pl, rule *r);
void drop_choice(query *q);

#if USE_THREADS
bool do_signal(query *q, void *thread_ptr);
bool send_thread_signal(thread *t, const cell *c);
#endif

int compare(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx);
bool unify(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx);
bool unify_clause(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx);
bool unify_head(query *q, cell *goal, pl_ctx goal_ctx, cell *head, pl_ctx head_ctx);
bool unify_literal(query *q, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx);

bool print_term(query *q, FILE *fp, cell *c, pl_ctx c_ctx, int running);
bool print_term_to_stream(query *q, stream *str, cell *c, pl_ctx c_ctx, int running);
bool find_exception_handler(query *q, cell *ball);
bool find_exception_handler_(query *q, cell *ball);
void free_traces(query *q);
bool find_exception_handler_text(query *q, const char *text);
cell *make_ball_image(query *q, cell *c, pl_ctx c_ctx);
cell *copy_ball_image(const cell *img);
void free_ball_image(cell *img);
char *print_term_to_strbuf(query *q, cell *c, pl_ctx c_ctx, int running);
char *print_term_to_strbufn(query *q, cell *c, pl_ctx c_ctx, int running, size_t *len);
char *print_ball_to_strbuf(query *q, cell *c, pl_ctx c_ctx);
bool portray_hook(query *q, cell *c, pl_ctx c_ctx, cell *outer, pl_ctx outer_ctx, char **text, size_t *len);
size_t stream_write(query *q, const void *ptr, size_t nbytes, stream *str);
bool stream_mid_line(query *q, stream *str);
bool is_captured(query *q, stream *str);
void free_captures(query *q);
capture *inherit_capture(query *q);
void clear_write_options(query *q);

// The query's scratch parser, built on first use; NULL if it cannot be.
parser *query_parser(query *q);

// Reserve a generated-variable name number, and ask whether one is taken.
// Reserving past MAX_IGNORES, or failing to grow, is silently ignored: the
// cost is a generated name that could collide with a source one, which is
// cosmetic, and varunformat() cannot reach that far anyway.
void ignore_name(query *q, unsigned n);
void partial_clear_write_options(query *q);

bool print_canonical(query *q, FILE *fp, cell *c, pl_ctx c_ctx, int running);
char *print_canonical_to_strbuf(query *q, cell *c, pl_ctx c_ctx, int running);
bool print_canonical_to_stream(query *q, stream *str, cell *c, pl_ctx c_ctx, int running);

void dump_term(query *q, const char *s, const cell *c);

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
bool bif_sys_cycles_2(query *q);
bool bif_sys_get_level_1(query *q);
bool bif_sys_set_if_var_2(query *q);
bool bif_sys_jump_1(query *q);
bool bif_sys_jump_if_nil_2(query *q);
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
bool bif_sys_list_iterate_3(query *q);
bool bif_iso_halt_0(query *q);

void save_db(stream *str, query *q);
char *uuid_to_buf(const uuid *u, char *buf, size_t buflen);
bool do_abolish(query *q, cell *c_orig, cell *c_pi, bool hard);


int uuid_from_buf(const char *s, uuid *u);
builtins *get_fn_ptr(void *fn);

#define FEOF(str) (stream_eof(str) && !stream_has_unget(str))

#ifdef _WIN32
#include <io.h>
#endif

#define DUMP_TERM(s,c,c_ctx,running) { \
	q->nl = true; q->quoted = true; \
	print_term(q, stderr, c, c_ctx, running); \
	q->nl = false; q->quoted = false; \
}

// Turning a pending timeout into an exception CONSUMES it. Leaving the
// flag set makes start() raise a SECOND time_limit_exceeded at whatever
// runs next - which is typically the very cleanup the first exception
// was unwinding into. That is how every fired call_with_time_limit/2
// leaked its timer: the '$alarm'(0, Timer) in its recovery goal was
// killed by a spurious second timeout before it could free anything.

bool thread_exit_cancelled(query *q);
bool retry_after_signal(query *q);

// thread_cancel/1 asked this thread to stop: a blocking wait gives up.

inline static bool cancel_pending(const query *q)
{
	return q->thread_ptr && q->thread_ptr->cancel_requested;
}

// A thread_signal/2 is waiting: a blocking wait gives up, for the goal to be
// tried again once the signal has run.

inline static bool alert_pending(const query *q)
{
	thread *self = q->thread_ptr ? q->thread_ptr : q->pl->main_thread;
	return self && self->alerted && !q->sig_block;
}

// A blocking read or wait that came back interrupted: the thread exits if
// cancelled, retries the goal after a signal sent it, else times out.

inline static bool throw_timeout(query *q)
{
	if (cancel_pending(q))
		return thread_exit_cancelled(q);

	thread *self = q->thread_ptr ? q->thread_ptr : q->pl->main_thread;

	if (!self->timedout && self->alerted) {
		self->alerted = false;
		return retry_after_signal(q);
	}

	self->timedout = 0;
	self->timedout_by = NULL;
	return throw_error(q, q->st.instr, q->st.cur_ctx, "time_limit_exceeded", "timed_out");
}

// The same for a read from str, which gives SWI's timeout_error if it outlasted the stream's timeout(_), and its
// io_error if the chunked body it reads was ill-formed (see chunk_read()).

inline static bool throw_read_timeout(query *q, stream *str)
{
	if (!str->chunk_bad && (!str->timed_out || cancel_pending(q)))
		return throw_timeout(q);

	bool bad = str->chunk_bad;
	str->timed_out = false;
	cell tmp;
	make_int(&tmp, str - q->pl->streams);
	tmp.flags |= FLAG_INT_STREAM;
	return throw_error(q, &tmp, q->st.cur_ctx, bad ? "io_error" : "timeout_error", "read");
}

inline static bool interrupt_pending(query *q)
{
	thread *self = q->thread_ptr ? q->thread_ptr : q->pl->main_thread;

	if (!self->timedout && self->alarms && has_expired_alarm(q))
		self->timedout = 1;

	return g_tpl_interrupt || (self->timedout && !q->sig_block);
}

#define CHECK_INTERRUPT() \
	if (interrupt_pending(q)) { \
		if (check_interrupt(q)) \
			break; \
	}

inline static bool is_a_rule(const cell *c)
{
	return is_interned(c) && (get_arity(c) == 2) && (c->val_off == g_neck_s);
}

inline static cell *get_head(cell *c)
{
	return is_a_rule(c) ? c + 1 : c;
}

inline static cell *get_body(cell *c)
{
	if (is_a_rule(c)) {
		cell *h = c + 1;
		cell *b = h + h->num_cells;

		if (is_end(b))
			return NULL;

		return b;
	}

	return NULL;
}

inline static pl_idx get_actual_slot_num(const query *q, const frame *f, unsigned var_num)
{
	return slot_index(q, get_slot(q, f, var_num));
}

#ifdef _WIN32
typedef intptr_t ssize_t;
#endif
