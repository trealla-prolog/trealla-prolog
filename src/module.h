#pragma once

#include "internal.h"
#include "library.h"
#include "prolog.h"

int index_cmpkey(const void *ptr1, const void *ptr2, const void *param, void *l);
module *module_create(prolog *pl, const char *name);
module *module_need(prolog *pl, const char *name);
module *module_need_of(prolog *pl, const cell *c);
bool module_is_implicit(prolog *pl, const module *m);
bool module_library_loading(void);
#if TPL_FEATURE_NODES
bool module_keeps_no_state(const module *m);
#endif
bool module_declare_attribute(module *m, const char *name, unsigned arity);
bool module_declares(const module *m, const cell *attr, unsigned arity);
bool module_has_attributes(const module *m);
void module_destroy(module *m);
void module_next_id(module *m);

uint32_t named_module_id(prolog *pl, const module *m, const cell *c);
module *lock_running_module(query *q);
bool throw_module_gone(query *q);
bool loaded_into(query *q, const module *m, uint32_t mid, unsigned failures, bool ok);
bool throw_not_loaded(query *q, cell *c, pl_ctx c_ctx, unsigned failures);
bool throw_no_module(query *q);

// Records that `m` uses `used`, growing the list. False if it cannot, which
// is the MAX_MODULES ceiling the flat array used to run straight past.
bool module_add_use(module *m, module *used);
bool module_dump_term(module* m, cell *p1);

bool save_file(module *m, const char *filename);
module *load_file(module *m, const char *filename, bool including, bool init);
module *load_fp(module *m, FILE *fp, const char *filename, bool including, bool init);
module *reload_file(module *m, const char *filename);
module *load_text(module *m, const char *src, const char *filename);
module *load_stream(module *m, const char *src, const char *id);
module *load_library(module *m, const library *lib);
bool unload_file(module *m, const char *filename);
void forget_file(module *m, const char *filename);
const char *load_filename(const module *m);
module *load_module(parser *p, const char *name, bool *is_loaded, bool *is_reload);
bool load_inherit(thread *t);
bool load_oom(const load *l);
void module_import_new_exports(module *into, uint32_t mid, module *from);
void import_module_file(module *into, uint32_t mid, module *m);
const char *get_loaded(const module *m, const char *filename);
bool is_loaded(const module *m, const char *filename);
bool convert_to_literal(module *m, cell *c);
bool convert_owned_to_literal(module *m, cell *c);
unsigned search_op(module *m, const char *name, unsigned *specifier, bool prefer_unifix);
unsigned match_op(module *m, const char *name, unsigned *specifier, unsigned arity);
unsigned get_op(module *m, const char *name, unsigned specifier);
bool set_op(module *m, const char *name, unsigned specifier, unsigned priority);
void export_op(module *m, const char *name, unsigned specifier);
bool visit_ops(module *m, const char *name, void (*fn)(void*, const op_table*), void *ctx);
predicate *find_functor(module *m, const char *name, unsigned arity);
predicate *find_predicate(module *m, cell *c);
predicate *search_predicate(module *m, cell *c);
predicate *search_db_predicate(module *m, cell *c);
builtins *builtin_behind(const predicate *pr);
predicate *create_predicate(module *m, cell *c, bool *created);
predicate *need_predicate(module *m, cell *c);
predicate *create_dynamic_predicate(module *m, cell *c, bool *created);
predicate *thread_local_shadow(predicate *pr);
predicate *db_predicate(predicate *pr);
void module_empty(module *m);
bool find_goal_expansion(module *m, cell *c);
bool find_goal_expansion_specific(module *m, cell *c);
bool search_goal_expansion(module *m, cell *c);
void create_goal_expansion(module *m, cell *c);
bool needs_quoting(const char *src, size_t len);
void process_clause(module *m, clause *cl);
void process_module(module *m);
void mark_tail_positions(cell *body);
void recheck_var_in_indexed_args(predicate *pr);
void index_remove_clause(predicate *pr, rule *r);
builtins *get_module_help(module *m, const char *name, unsigned arity, bool *found, bool *evaluable);
void format_property(module *m, char *tmpbuf, size_t buflen, const char *name, unsigned arity, const char *type, bool function);
void format_template(module *m, char *tmpbuf, size_t buflen, const char *name, unsigned arity, const builtins *ptr, bool function, bool alt);
bool push_property(module *m, const char *name, unsigned arity, const char *type);
void push_template(module *m, const char *name, unsigned arity, const builtins *ptr);
bool retract_from_db(rule *r);
void clear_property(module *m, const char *name, unsigned arity);
void detach_clauses(predicate *pr);
bool do_use_module_1(module *m, uint32_t mid, cell *p);
bool do_use_module_2(module *m, uint32_t mid, cell *p);
extern int g_no_jit_index;
uint64_t cell_signature(const cell *a);
void head_signatures(const predicate *pr, const cell *head, uint64_t *sig);
void choose_sig_args(predicate *pr, bool mt);
void build_predicate_index(predicate *pr);
void build_predicate_composite_index(predicate *pr);
void index_free(predicate *pr);
int index_cmpkey2(const void *ptr1, const void *ptr2, const void *param, void *l);
module *lock_module(module *m, const cell *c);
module *lock_clause_module(module *m, uint32_t mid, cell *p1);
rule *clause_to_db(module *m, module *lm, unsigned num_vars, cell *p1, bool consulting, bool at_front);
bool assertz_to_db(module *m, uint32_t mid, unsigned num_vars, cell *p1, bool consulting);
void set_meta_predicate_in_db(module *m, cell *c);
const char *meta_spec_error(module *m, const cell *a, const char **type);
predicate *set_discontiguous_in_db(module *m, const char *name, unsigned arity);
predicate *set_dynamic_in_db(module *m, const char *name, unsigned arity);
predicate *tbl_worker_of(predicate *pr);
void set_incremental_in_db(predicate *pr);
const cell *table_goal(const module *m, const cell *body);
predicate *tabled_predicate(module *m, cell *c);
predicate *set_multifile_in_db(module *m, const char *name, pl_idx arity);
void set_det_in_db(module *m, const char *name, pl_idx arity);
void make(module *m);

#if USE_FFI
bool do_foreign_struct(module *m, cell *p);
bool do_use_foreign_module(module *m, cell *p, bool report);
#endif

bool is_bif_overridden(module *m, cell *c);

inline static void enter_named_module(query *q, module *m, const cell *c)
{
	enter_module_by_id(q, named_module_id(q->pl, m, c));
}

inline static builtins *get_builtin_term(module *m, cell *c, bool *found, bool *evaluable)
{
	builtins *b = get_builtin_by_atom(m->pl, get_atom_idx(m->pl, c), get_arity(c), found, evaluable);

	if (b && !b->evaluable && m->bif_overrides && is_bif_overridden(m, c)) {
		if (found) *found = false;
		if (evaluable) *evaluable = false;
		return NULL;
	}

	return b;
}

// The (-->)/2 clause in iso_ext.pl only stops grammar rules being asserted: calling it is an existence error, and looking finds nothing.

inline static bool is_dcg_guard(const predicate *pr)
{
	return pr->is_builtin && (pr->key.val_off == g_dcg_s) && (get_arity(&pr->key) == 2);
}

// Key chains (docs/DESIGN-key-chains.md). An idx1/idx2 entry holds one chainable key's clauses, in
// database order through rule->kprev/knext. For a single clause the value is that rule, tagged in its
// low bit, and the entry's key is in the clause's cells; for more it is a keyhead with its own copy of
// the key. A single-clause entry whose rule has left the chains stays until the rule is reclaimed or
// the next clause with its key takes it over; an emptied keyhead stays until its last rule is reclaimed.

typedef struct keyhead_ {
	cell key;
	rule *first, *last;
	unsigned count;						// clauses on the chain, to pick the shorter of two
} keyhead;

bool key_chainable(const cell *c);
bool key_unorderable(const cell *c);

static inline bool kval_single(const void *v) { return (uintptr_t)v & 1; }
static inline rule *kval_rule(const void *v) { return (rule*)((uintptr_t)v & ~(uintptr_t)1); }
static inline void *kval_tag(const rule *r) { return (void*)((uintptr_t)r | 1); }
static inline rule *kchain_first(const void *v) { return kval_single(v) ? kval_rule(v) : ((const keyhead*)v)->first; }
static inline unsigned kchain_count(const void *v) { return kval_single(v) ? 1 : ((const keyhead*)v)->count; }
