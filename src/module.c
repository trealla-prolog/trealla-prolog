#include <ctype.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>

#include "history.h"
#include "files.h"
#include "library.h"
#include "module.h"
#include "network.h"
#include "parser.h"
#include "prolog.h"
#include "query.h"

struct loaded_file_ {
	loaded_file *next;
	char *filename;
	char *orig_filename;
	const char *parent;					// the file that includes it
	module *module;						// the one it made, if not only read into this
	time_t mtime;						// the file's when last loaded, 0 if never loaded into this module
	predicate **others;					// not its own in this module, but it gave them clauses: under load_guard, can repeat
	unsigned num_others, max_others;
	bool is_loaded:1;
	bool is_scan_needed;				// others hasn't all that has a clause of it, for want of memory
};

static const op_table g_ops[] =
{
	{":-", OP_XFX, 1200, false, false},
	{":-", OP_FX, 1200, false, false},
	{"-->", OP_XFX, 1200, false, false},
	{"?-", OP_FX, 1200, false, false},
	{"?-", OP_XFX, 1200, false, false},				// a quad labelled by a ground term
	{"|", OP_XFY, 1105, false, false},
	{";", OP_XFY, 1100, false, false},
	{"->", OP_XFY, 1050, false, false},
	{"*->", OP_XFY, 1050, false, false},
	{",", OP_XFY, 1000, false, false},

	{"public", OP_FX, 1150, false, false},
	{"discontiguous", OP_FX, 1150, false, false},
	{"multifile", OP_FX, 1150, false, false},
	{"dynamic", OP_FX, 1150, false, false},
	{"ensure_loaded", OP_FX, 1150, false, false},
	{"meta_predicate", OP_FX, 1150, false, false},

	//{"op", OP_FX, 1150},
	//{"initialization", OP_FX, 1150},
	//{"set_prolog_flag", OP_FX, 1150},
	//{"module", OP_FX, 1150},
	//{"use_module", OP_FX, 1150},

	{"\\+", OP_FY, 900, false, false},
	{"as", OP_XFX, 700, false, false},
	{"is", OP_XFX, 700, false, false},
	{"=", OP_XFX, 700, false, false},
	{"\\=", OP_XFX, 700, false, false},
	{"==", OP_XFX, 700, false, false},
	{"\\==", OP_XFX, 700, false, false},
	{"=@=", OP_XFX, 700, false, false},
	{"\\=@=", OP_XFX, 700, false, false},
	{"=:=", OP_XFX, 700, false, false},
	{"=\\=", OP_XFX, 700, false, false},
	{"<", OP_XFX, 700, false, false},
	{"=<", OP_XFX, 700, false, false},
	{">", OP_XFX, 700, false, false},
	{">=", OP_XFX, 700, false, false},
	{"@<", OP_XFX, 700, false, false},
	{"@=<", OP_XFX, 700, false, false},
	{"@>", OP_XFX, 700, false, false},
	{"@>=", OP_XFX, 700, false, false},
	{"=..", OP_XFX, 700, false, false},
	{":", OP_XFY, 600, false, false},
	{"+", OP_YFX, 500, false, false},
	{"-", OP_YFX, 500, false, false},
	{"?", OP_FX, 500, false, false},
	{"/\\", OP_YFX, 500, false, false},
	{"\\/", OP_YFX, 500, false, false},
	{"*", OP_YFX, 400, false, false},
	{"/", OP_YFX, 400, false, false},
	{"//", OP_YFX, 400, false, false},
	{"div", OP_YFX, 400, false, false},
	{"rdiv", OP_YFX, 400, false, false},
	{"rem", OP_YFX, 400, false, false},
	{"mod", OP_YFX, 400, false, false},
	{"<<", OP_YFX, 400, false, false},
	{">>", OP_YFX, 400, false, false},
	{"**", OP_XFX, 200, false, false},
	{"^", OP_XFY, 200, false, false},
	{"\\", OP_FY, 200, false, false},
	{"-", OP_FY, 200, false, false},
	{"+", OP_FY, 200, false, false},

	{"++", OP_FY, 100, false, false},			// used in mode declarations
	{"--", OP_FY, 100, false, false},			// used in mode declarations
	{"@", OP_FY, 100, false, false},			// used in mode declarations
	{":", OP_FY, 100, false, false},			// used in mode declarations

	{DOUBLE_BAR, OP_XFY, 1, false, false},

	//{"$", OP_FX, 1},

	{0,0,0,false,false}
};

builtins *get_module_help(module *m, const char *name, unsigned arity, bool *found, bool *evaluable)
{
	sliter space, *iter = sl_find_key(m->pl->help, name, &space);
	builtins *ptr;

	while (sl_next_key(iter, (void**)&ptr)) {
		if (ptr->m != m)
			continue;

		if (ptr->arity == arity) {
			if (found) *found = true;
			if (evaluable) *evaluable = ptr->evaluable;
			sl_done(iter);
			return ptr;
		}
	}

	if (found) *found = false;
	if (evaluable) *evaluable = false;
	sl_done(iter);
	return NULL;
}

static pl_thread_local load *g_load;			// what this thread is reading into a module

// The file that clauses this thread adds to m are from: the one it is reading into it, else m's name

const char *load_filename(const module *m)
{
	for (const load *l = g_load; l; l = l->outer) {
		if (l->module == m)
			return l->module_filename;

		if (l->m == m)
			return l->filename;
	}

	return m->name;
}

static loaded_file *find_file(const module *m, const char *filename)
{
	for (loaded_file *ptr = m->loaded_files; ptr; ptr = ptr->next) {
		if (!strcmp(ptr->filename, filename))
			return ptr;
	}

	return NULL;
}

// The list only grows, at the front, and is read without the lock

// NULL if out of memory

static loaded_file *need_file(module *m, const char *filename, const char *orig_filename)
{
	prolog_lock_mod(m->pl, m);
	loaded_file *ptr = find_file(m, filename);

	if (!ptr && ((ptr = TPL_calloc(1, sizeof(loaded_file))) != NULL)) {
		ptr->next = m->loaded_files;
		ptr->orig_filename = TPL_strdup(orig_filename);
		ptr->filename = TPL_strdup(filename);

		if (ptr->orig_filename && ptr->filename) {
			pl_publish_barrier();
			m->loaded_files = ptr;
		} else {
			TPL_free(ptr->orig_filename);
			TPL_free(ptr->filename);
			TPL_free(ptr);
			ptr = NULL;
		}
	}

	prolog_unlock_mod(m->pl, m);
	return ptr;
}

static const char *set_known(module *m, const char *filename)
{
	const loaded_file *ptr = need_file(m, filename, filename);
	return ptr ? ptr->filename : NULL;
}

static const char *set_loaded(module *m, const char *filename, const char *orig_filename, time_t mtime)
{
	loaded_file *ptr = need_file(m, filename, orig_filename);

	if (!ptr)
		return NULL;

	ptr->mtime = mtime;						// a reload, or make/0 sees it as changed ever after
	ptr->is_loaded = true;
	return ptr->filename;
}

static void set_unloaded(module *m, const char *filename)
{
	loaded_file *ptr = find_file(m, filename);

	if (ptr)
		ptr->is_loaded = false;
}

bool is_loaded(const module *m, const char *filename)
{
	const loaded_file *ptr = find_file(m, filename);
	return ptr && ptr->is_loaded;
}

const char *get_loaded(const module *m, const char *filename)
{
	const loaded_file *ptr = find_file(m, filename);
	return ptr && ptr->is_loaded ? ptr->orig_filename : filename;
}

static void clear_loaded(const module *m)
{
	loaded_file *ptr = m->loaded_files;

	while (ptr) {
		loaded_file *save = ptr;
		ptr = ptr->next;
		if (save->orig_filename) TPL_free(save->orig_filename);
		if (save->filename) TPL_free(save->filename);
		TPL_free(save->others);
		TPL_free(save);
	}
}

void make(module *m)
{
	loaded_file *ptr = m->loaded_files;

	while (ptr) {
		struct stat st = {0};
		loaded_file *save = ptr->next;

		// One only known, as a module's own source is, was never loaded into m. One whose load
		// failed is retried, and any change counts: a file put back to an older copy changed too.

		if (ptr->mtime && (stat(ptr->filename, &st) == 0)) {
			if (st.st_mtime != ptr->mtime) {
				printf("%% %s changed\n", ptr->filename);

				if (ptr->is_loaded && ptr->parent) {
					set_unloaded(m, ptr->filename);
					reload_file(m, ptr->parent);
				} else
					reload_file(m, ptr->filename);
			}
		}

		ptr = save;
	}
}

predicate *find_predicate(module *m, cell *c)
{
	uint32_t arity = get_arity(c);
	cell tmp = *c;
	tmp.tag = TAG_INTERNED;
	tmp.flags = 0;
	tmp.num_cells = 1;
	tmp.match = NULL;

	if (is_cstring(c) && ((tmp.val_off = get_atom_idx(m->pl, c)) == ERR_IDX))
		return NULL;		// a name never interned names no predicate, and looking doesn't intern it

	set_arity(&tmp, arity);
	predicate *pr = NULL;

	// The first entry under the key is nearly always live, and sl_get() takes no iterator lock.

	if (!sl_get(m->index, &tmp, (const void**)&pr))
		return NULL;

	if (pr && !pr->is_abolished)
		return pr;

	sliter space, *iter = sl_find_key(m->index, &tmp, &space);

	while (sl_next_key(iter, (void*)&pr)) {
		if (!pr || pr->is_abolished)
			continue;

		sl_done(iter);
		return pr;
	}

	sl_done(iter);
	return NULL;
}

predicate *search_predicate(module *m, cell *c)
{
	predicate *pr = find_predicate(m, c);

	if (pr)
		return pr;

	if (m->pl->user_m && (m != m->pl->user_m)) {
		pr = find_predicate(m->pl->user_m, c);

		if (pr)
			return pr;
	}

	return NULL;
}

// What a database builtin acts on: in a sandbox's module its own predicate only, so a sandboxed goal can't reach user's.

predicate *search_db_predicate(module *m, cell *c)
{
	return m->is_sandbox ? find_predicate(m, c) : search_predicate(m, c);
}

// Exporting a builtin leaves an empty entry (and its importers' aliases) that must not hide it

builtins *builtin_behind(const predicate *pr)
{
	if (pr->alias)
		pr = pr->alias;

	if (pr->head || pr->is_dynamic || pr->is_multifile || pr->is_discontiguous || pr->is_builtin)
		return NULL;

	// An entry with no clauses has nothing to prefer over the builtin of that name, C or foreign (#1183).

	bool found = false, evaluable = false;
	builtins *b = get_builtin_by_atom(pr->m->pl, pr->key.val_off, get_arity(&pr->key), &found, &evaluable);
	return found && !evaluable ? b : NULL;
}

// The current thread's own predicate behind a thread_local/1 one: dynamic,
// named for the thread and the original, made on first use. Its clauses
// keep the original head, so they match the goal as it is.

predicate *thread_local_shadow(predicate *pr)
{
	if (!pr->is_thread_local)
		return pr;

	module *m = pr->m;
	thread *t = current_thread(m->pl);

	// Its own, seen before and not since abolished: only this thread
	// touches its list.

	for (unsigned i = 0; i < t->tl_shadows_n; i++) {
		if ((t->tl_origs[i] == pr) && !t->tl_shadows[i]->is_abolished)
			return t->tl_shadows[i];
	}

	char name[1024];
	snprintf(name, sizeof(name), "$tl:%u:%s", (unsigned)t->chan, C_STR(m, &pr->key));
	cell key = (cell){0};
	key.tag = TAG_INTERNED;
	key.val_off = new_atom(m->pl, name);

	if (key.val_off == ERR_IDX)
		return NULL;

	set_arity(&key, get_arity(&pr->key));
	prolog_lock_mod(m->pl, m);
	predicate *sh = find_predicate(m, &key);

	if (!sh && (sh = create_predicate(m, &key, NULL)) != NULL)
		sh->is_dynamic = true;

	if (sh) {
		if (t->tl_shadows_n == t->tl_shadows_cap) {
			unsigned cap = t->tl_shadows_cap ? t->tl_shadows_cap * 2 : 8;
			predicate **a = TPL_realloc(t->tl_shadows, sizeof(predicate*) * cap);
			predicate **b = a ? TPL_realloc(t->tl_origs, sizeof(predicate*) * cap) : NULL;

			if (a) t->tl_shadows = a;
			if (b) t->tl_origs = b;

			if (!a || !b) {
				prolog_unlock_mod(m->pl, m);
				return NULL;
			}

			t->tl_shadows_cap = cap;
		}

		t->tl_origs[t->tl_shadows_n] = pr;
		t->tl_shadows[t->tl_shadows_n++] = sh;
	}

	prolog_unlock_mod(m->pl, m);
	return sh;
}

// The one whose clauses a database builtin reads or changes, for pr as it was looked up: an import's original, and the
// thread's own of a thread-local one

predicate *db_predicate(predicate *pr)
{
	predicate *alias = pr->alias;
	return thread_local_shadow(alias ? alias : pr);
}

// An abolished header for c made like new once nothing reads or waits in it, so lookups don't walk past one per abolish; last_modified and db_id carry on.

static predicate *revive_abolished(module *m, const cell *c, bool is_dynamic)
{
	cell tmp = *c;
	tmp.tag = TAG_INTERNED;
	tmp.flags = 0;
	tmp.num_cells = 1;
	tmp.match = NULL;
	set_arity(&tmp, get_arity(c));
	sliter space, *iter = sl_find_key(m->index, &tmp, &space);
	predicate *pr = NULL;

	while (sl_next_key(iter, (void*)&pr)) {
		if (pr && pr->is_abolished && !pr->refcnt && !pr->head
			&& !list_count(&pr->dirty) && !list_count(&pr->delinked))
			break;

		pr = NULL;
	}

	sl_done(iter);

	if (!pr)
		return NULL;

	index_free(pr);

	if (pr->meta_args) {
		unshare_cells(pr->meta_args, pr->meta_args->num_cells);
		TPL_free(pr->meta_args);
	}

	const bool is_revived = pr->is_revived;
	pr->mid = m->id;
	pr->alias = NULL;
	pr->meta_args = NULL;
	pr->cnt = 0;
	pr->max_vars = pr->idx2_arg = pr->idx3_want = 0;
	pr->sig_args[0] = pr->sig_args[1] = pr->sig_args[2] = 0;
	pr->drain_gen = 0;
	pr->drain_old = 0;
	pr->is_reload = pr->is_builtin = pr->is_public = pr->is_dynamic = pr->is_thread_local = false;
	pr->is_meta_predicate = pr->is_multifile = pr->is_discontiguous = false;
	pr->needs_index = pr->has_rules = pr->no_idx3 = pr->is_check_directive = pr->is_processed = false;
	pr->is_var_in_head = pr->is_var_in_first_arg = pr->is_open_first_arg = pr->is_var_in_idx2_arg = false;
	pr->is_iso = pr->is_dirty = pr->is_incremental = pr->sig_custom = pr->is_static_noted = pr->is_bif_override = false;
	pr->sig_chosen = pr->has_unique = pr->is_tabled = pr->tbl_specs = pr->is_tbl_worker = pr->is_undeclared = false;
	pr->tbl_worker = 0;
	pr->is_revived = is_revived;
	pr->is_dynamic = is_dynamic;
	pr->filename = load_filename(m);
	pr->is_noindex = m->pl->noindex || !get_arity(&pr->key);
	list_remove(&m->predicates, pr);
	list_push_back(&m->predicates, pr);		// where a new one would go
	pl_publish_barrier();
	pr->is_abolished = false;
	m->pl->pred_gen++;
	return pr;
}

static predicate *create_predicate_(module *m, cell *c, bool *created, bool is_dynamic)
{
	if (created) *created = false;
	bool found, evaluable;

	if (is_named(c, g_neck_s) || is_var(c) || (get_arity(c) > MAX_PROCEDURE_ARITY))
		return NULL;

	builtins *b;

	if (b = get_builtin_term(m, c, &found, &evaluable),
		!evaluable && found && b->iso) {
		if (m->p->is_consulting)
			fprintf(stderr, "Error: permission error modifying %s/%u\n", C_STR(m, c), get_arity(c));

		return NULL;
	}

	predicate *pr = revive_abolished(m, c, is_dynamic);

	if (pr) {
		if (created)
			*created = true;

		return pr;
	}

	if (!(pr = TPL_calloc(1, sizeof(predicate)))) {
		g_assert_oom = true;
		return NULL;
	}

	pr->filename = load_filename(m);
	pr->m = m;
	pr->mid = m->id;
	pr->key = *c;
	pr->key.tag = TAG_INTERNED;
	pr->key.num_cells = 1;
	pr->key.match = NULL;
	set_arity(&pr->key, get_arity(c));
	pr->is_noindex = m->pl->noindex || !get_arity(&pr->key);
	pr->is_dynamic = is_dynamic;
	pl_publish_barrier();

	if (!sl_app(m->index, &pr->key, pr)) {
		TPL_free(pr);
		g_assert_oom = true;
		return NULL;
	}

	list_push_back(&m->predicates, pr);
	m->pl->pred_gen++;

	if (created)
		*created = true;

	return pr;
}

predicate *create_predicate(module *m, cell *c, bool *created)
{
	return create_predicate_(m, c, created, false);
}

// The one c names, made if there is none, under one lock, or two threads could each make one.

predicate *need_predicate(module *m, cell *c)
{
	prolog_lock_mod(m->pl, m);
	predicate *pr = find_predicate(m, c);
	if (!pr && !m->is_destroyed) pr = create_predicate(m, c, NULL);
	prolog_unlock_mod(m->pl, m);
	return pr;
}

// Dynamic from the moment another thread can find it, or a lock-free reader sees it static (private_procedure).

predicate *create_dynamic_predicate(module *m, cell *c, bool *created)
{
	return create_predicate_(m, c, created, true);
}

bool is_bif_overridden(module *m, cell *c)
{
	predicate *pr = find_predicate(m, c);
	return pr && pr->is_bif_override;
}

// Every clause out of pr: a dynamic one goes unless a live query touched it, a static one, whose readers nothing counts, waits for every live query.

void detach_clauses(predicate *pr)
{
	prolog *pl = pr->m->pl;
	list gone;
	list_init(&gone);
	rule *r;

	list_init(&pr->dirty);			// its clauses are still in the chain

	while ((r = list_pop_front(&pr->delinked)) != NULL)
		list_push_back(&gone, r);

	for (r = pr->head; r; r = r->next) {
		if (!r->dbgen_retracted)
			pr->last_modified = r->dbgen_retracted = ++pl->dbgen;

		list_push_back(&gone, r);
	}

	pr->head = pr->tail = NULL;
	pr->cnt = 0;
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

	if (pr->meta_args) {
		unshare_cells(pr->meta_args, pr->meta_args->num_cells);
		TPL_free(pr->meta_args);
		pr->meta_args = NULL;
	}

	pr->is_meta_predicate = false;			// so a reload can declare it again
	pr->is_tabled = pr->tbl_specs = false;		// its wrapper went too

	// Only now the index has gone, as it borrows keys from the clauses' cells.

	while ((r = list_pop_front(&gone)) != NULL) {
		if (pr->is_dynamic)
			release_rule(pl, r);
		else
			retain_rule(pl, r);
	}
}

static void destroy_predicate(module *m, predicate *pr)
{
	// This header's own entry: an abolished one can share its key, and its entry would outlive it

	sl_rem(m->index, &pr->key, pr);
	m->pl->pred_gen++;

	while (pr->head) {
		rule *tmp = pr->head;
		pr->head = pr->head->next;
		clear_clause(&tmp->cl);
		TPL_free(tmp);
	}

	// Out of the chain by a drain, so not reached above.

	rule *r;

	while ((r = list_pop_front(&pr->delinked)) != NULL) {
		clear_clause(&r->cl);
		TPL_free(r);
	}

	pr->head = pr->tail = NULL;
	index_free(pr);
	pr->needs_index = false;
	pr->has_rules = false;
	pr->is_var_in_head = false;
	pr->is_var_in_first_arg = false;
	pr->is_open_first_arg = false;
	pr->is_var_in_idx2_arg = false;
	pr->idx2_arg = 0;

	if (pr->meta_args) {
		unshare_cells(pr->meta_args, pr->meta_args->num_cells);
		TPL_free(pr->meta_args);
	}

	list_remove(&m->predicates, pr);
	TPL_free(pr);
}

// By the name's offset, from get_atom_idx(): a goal's name may be text, and ERR_IDX matches no hook

static inline bool find_goal_expansion_idx(const module *m, pl_idx off, unsigned arity)
{
	if (m->wild_goal_expansion)
		return true;

	for (const pi *g = m->gex_head; g; g = g->next) {
		if ((g->key.val_off == off) && !is_empty(&g->key) && (get_arity(&g->key) == arity))
			return true;
	}

	return false;
}

bool find_goal_expansion(module *m, cell *c)
{
	return find_goal_expansion_idx(m, get_atom_idx(m->pl, c), get_arity(c));
}

// Like find_goal_expansion but ignores a module's wildcard (var-headed)
// goal_expansion. Used to decide whether to run the expansion query in
// user_m: only redirect when user has a SPECIFIC hook for this functor,
// so a wildcard user:goal_expansion (eg. clpz) does not hijack every goal.

bool find_goal_expansion_specific(module *m, cell *c)
{
	if (!m->gex_head)
		return false;

	pl_idx off = get_atom_idx(m->pl, c);

	for (pi *g = m->gex_head; g; g = g->next) {
		if ((g->key.val_off == off) && !is_empty(&g->key) && (get_arity(&g->key) == get_arity(c)))
			return true;
	}

	return false;
}

bool search_goal_expansion(module *m, cell *c)
{
	const pl_idx off = get_atom_idx(m->pl, c);
	const unsigned arity = get_arity(c);

	if (find_goal_expansion_idx(m, off, arity))
		return true;

	if (m->pl->user_m) {
		if (find_goal_expansion_idx(m->pl->user_m, off, arity))
			return true;
	}

	for (unsigned i = 0; i < m->idx_used; i++) {
		module *tmp_m = m->used[i];

		if (find_goal_expansion_idx(tmp_m, off, arity))
			return true;
	}


	for (module *tmp_m = list_front(&m->pl->modules);
		tmp_m; tmp_m = list_next(tmp_m)) {
		if (m == tmp_m)
			continue;

		if (find_goal_expansion_idx(tmp_m, off, arity))
			return true;
	}

	return false;
}

void create_goal_expansion(module *m, cell *c)
{
	if (find_goal_expansion(m, c))
		return;

	// The list is read without a lock, so module_empty() leaves its entries, for no goal

	for (pi *g = m->gex_head; g; g = g->next) {
		if (is_empty(&g->key)) {
			g->key = *c;
			return;
		}
	}

	pi *g = TPL_calloc(1, sizeof(pi));

	if (!g)
		return;

	g->prev = m->gex_tail;

	if (m->gex_tail)
		m->gex_tail->next = g;

	m->gex_tail = g;

	if (!m->gex_head)
		m->gex_head = g;

	g->key = *c;
}

static int predicate_cmpkey(const void *ptr1, const void *ptr2, const void *param, void *l)
{
	const cell *p1 = (const cell*)ptr1;
	const cell *p2 = (const cell*)ptr2;

	if (get_arity(p1) < get_arity(p2))
		return -1;

	if (get_arity(p1) > get_arity(p2))
		return 1;

	if (p1->val_off == p2->val_off)
		return 0;

	// Atoms are interned, so unequal offsets are already unequal names: the skiplist wants a
	// consistent order, not a lexicographic one, and comparing offsets skips the strcmp.

	return p1->val_off < p2->val_off ? -1 : 1;
}

// How '.'/2 orders against c, a term that is not a list, as the compound branch below would.

static int index_cmpdot(cell *c)
{
	if (!is_compound(c))
		return 1;

	if (get_arity(c) != 2)
		return get_arity(c) > 2 ? -1 : 1;

	return strcmp(".", C_STR(m, c));
}

// How many bytes two texts of at least len bytes start alike

static size_t index_alike(const char *s1, const char *s2, size_t len)
{
	size_t n = 0;

	while (((n + 8) <= len) && !memcmp(s1 + n, s2 + n, 8))
		n += 8;

	while ((n < len) && (s1[n] == s2[n]))
		n++;

	return n;
}

// The start of the character that s[n] continues, or n if it continues none

static size_t index_charstart(const char *s, size_t n)
{
	for (size_t i = 1; (i <= n) && (i <= 5) && (s[n-i] & 0x80); i++) {
		const unsigned char ch = s[n-i];

		if (ch >= 0xC0)
			return i <= (ch >= 0xFC ? 5 : ch >= 0xF8 ? 4 : ch >= 0xF0 ? 3 : ch >= 0xE0 ? 2 : 1) ? n - i : n;
	}

	return n;
}

#define IS_CONT(ch) (((ch) & 0xC0) == 0x80)

// Two strings of chars, by element as each goes against a list. That is as their bytes go, but where text is ill-formed, such
// as a Latin-1 file's, one character can end where the other goes on, and then the one that ends is first.

static int index_cmpchars(cell *p1, cell *p2)
{
	const char *s1 = C_STR(m, p1), *s2 = C_STR(m, p2);
	const size_t len1 = C_STRLEN(m, p1), len2 = C_STRLEN(m, p2), len = len1 < len2 ? len1 : len2;
	const size_t n = index_alike(s1, s2, len);

	if (n == len)
		return (len1 > len2) - (len1 < len2);

	const unsigned char ch1 = s1[n], ch2 = s2[n];

	if ((ch1 & ch2 & 0x80) && (IS_CONT(ch1) != IS_CONT(ch2)) && (index_charstart(s1, n) != n))
		return IS_CONT(ch1) ? 1 : -1;

	return ch1 < ch2 ? -1 : 1;
}

// Two strings of codes likewise. Only the character where they first differ is decoded. Ill-formed text can have different
// bytes for the same code, and then this goes on after them.

static int index_cmpcodes(cell *p1, cell *p2)
{
	const char *s1 = C_STR(m, p1), *s2 = C_STR(m, p2);
	const char *end1 = s1 + C_STRLEN(m, p1), *end2 = s2 + C_STRLEN(m, p2);

	while (true) {
		const size_t len1 = end1 - s1, len2 = end2 - s2;
		size_t n = index_alike(s1, s2, len1 < len2 ? len1 : len2);

		if (((n < len1) && IS_CONT(s1[n])) || ((n < len2) && IS_CONT(s2[n])))
			n = index_charstart(s1, n);

		s1 += n; s2 += n;

		if ((s1 == end1) || (s2 == end2))
			return (s1 < end1) - (s2 < end2);

		if (!((*s1 | *s2) & 0x80))
			return *s1 < *s2 ? -1 : 1;

		const int ch1 = get_char_utf8_to(&s1, end1), ch2 = get_char_utf8_to(&s2, end2);

		if (ch1 != ch2)
			return ch1 < ch2 ? -1 : 1;
	}
}

// A byte string, each byte of it a character, and a string of text

static int index_cmpbytes(cell *p1, cell *p2)
{
	const char *s1 = C_STR(m, p1), *s2 = C_STR(m, p2);
	const char *end1 = s1 + C_STRLEN(m, p1), *end2 = s2 + C_STRLEN(m, p2);

	for (; (s1 < end1) && (s2 < end2); s1++) {
		const char *save_s2 = s2;
		const int ch1 = (unsigned char)*s1, ch2 = get_char_utf8_to(&s2, end2);
		char tmp[MAX_BYTES_PER_CODEPOINT+1];
		int ok = is_codes(p1) ? (ch1 > ch2) - (ch1 < ch2) : slicecmp(tmp, put_char_utf8(tmp, ch1), save_s2, s2 - save_s2);

		if (ok != 0)
			return ok;
	}

	return (s1 < end1) - (s2 < end2);
}

// Two strings, by element as each goes against a list

static int index_cmpstrings(cell *p1, cell *p2)
{
	if (is_codes(p1) != is_codes(p2))
		return is_codes(p1) ? -1 : 1;			// a number and an atom

	if (is_bytes(p1) != is_bytes(p2))
		return is_bytes(p1) ? index_cmpbytes(p1, p2) : -index_cmpbytes(p2, p1);

	if (is_bytes(p1))
		return _CMP_SLICES(m, p1, p2);

	return is_codes(p1) ? index_cmpcodes(p1, p2) : index_cmpchars(p1, p2);
}

// A search can place a goal's f(_,b) among the clauses only as far as the variable: past it they are in no order, as in
// f(1,a), f(1,b), f(2,a). So the comparison ends there, and every term the variable is inside returns this too.

#define INDEX_CMP_OPEN INT_MIN

static int index_cmplist(cell *p1, cell *p2, void *l);

// Compare any two terms but compounds of the same name and arity, which index_cmpkey_() goes into

static int index_cmpcell(cell *p1, cell *p2, void *l)
{
	if (is_var(p1) || is_var(p2)) {
		if (!l)
			return 0;

		if (sl_is_find(l))
			return INDEX_CMP_OPEN;

		sl_set_wild_card(l);
		return 0;
	}

	// A string is a list, so it orders as one and never as the atom of the same text.

	if (is_string(p1) && !is_list(p2))
		return index_cmpdot(p2);

	if (is_string(p2) && !is_list(p1))
		return -index_cmpdot(p1);

	if (is_smallint(p1)) {
		if (is_smallint(p2)) {
			if (get_smallint(p1) < get_smallint(p2))
				return -1;
			else if (get_smallint(p1) > get_smallint(p2))
				return 1;
			else
				return 0;
		} else if (is_bigint(p2)) {
			return -mp_int_compare_value(&p2->val_bigint->ival, p1->val_int);
		} else if (is_rational(p2)) {
			return -mp_rat_compare_value(&p2->val_bigint->irat, p1->val_int);
		} else
			return -1;
	} else if (is_bigint(p1)) {
		if (is_bigint(p2)) {
			return mp_int_compare(&p1->val_bigint->ival, &p2->val_bigint->ival);
		} else if (is_smallint(p2)) {
			return mp_int_compare_value(&p1->val_bigint->ival, p2->val_int);
		} else if (is_rational(p2)) {
			return -index_cmpcell(p2, p1, l);	// by value, as rational against bigint is
		} else
			return -1;
	} else if (is_rational(p1)) {
		if (is_rational(p2)) {
			return mp_rat_compare(&p1->val_bigint->irat, &p2->val_bigint->irat);
		} else if (is_bigint(p2)) {
			return mp_rat_compare_int(&p1->val_bigint->irat, &p2->val_bigint->ival);
		} else if (is_smallint(p2)) {
			return mp_rat_compare_value(&p1->val_bigint->irat, p2->val_int);
		} else
			return -1;
	} else if (is_float(p1)) {
		if (is_float(p2)) {
			if (get_float(p1) < get_float(p2))
				return -1;
			else if (get_float(p1) > get_float(p2))
				return 1;
			else
				return !!isnan(get_float(p2)) - !!isnan(get_float(p1));	// first, as compare() has it
		} else if (is_integer(p2) || is_rational(p2))
			return 1;					// floats order after every exact number, as those branches say
		else
			return -1;
	} else if (is_string(p1) && is_string(p2)) {
		if (!((p1->flags | p2->flags) & (FLAG_CSTR_CODES | FLAG_CSTR_BYTES)))
			return index_cmpchars(p1, p2);		// the commonest strings

		return index_cmpstrings(p1, p2);
	} else if (is_list(p1) && is_list(p2)) {
		return index_cmplist(p1, p2, l);
	} else if (is_interned(p1) && !get_arity(p1)) {
		if (is_interned(p2) && !get_arity(p2)) {
			if (p1->val_off == p2->val_off)
				return 0;

			return strcmp(C_STR(m, p1), C_STR(m, p2));
		} else if (is_atom(p2))
			return strcmp(C_STR(m, p1), C_STR(m, p2));
		else if (is_number(p2))
			return 1;
		else
			return -1;
	} else if (is_atom(p1)) {
		if (is_atom(p2))
			return strcmp(C_STR(m, p1), C_STR(m, p2));
		else if (is_number(p2))
			return 1;
		else
			return -1;
	} else if (is_compound(p1)) {
		if (is_compound(p2)) {
			if (get_arity(p1) < get_arity(p2))
				return -1;

			if (get_arity(p1) > get_arity(p2))
				return 1;

			return strcmp(C_STR(m, p1), C_STR(m, p2));
		} else
			return 1;
	} else if (is_blob(p1) && !is_blob(p2))
		return is_atomic(p2) ? 1 : -1;		// between the atoms and the compounds, as those branches say

	return 0;
}

// A string and a list, by element. A string's are atomic, so no two compounds of one name and arity meet here

static int index_cmplist(cell *p1, cell *p2, void *l)
{
	PROLOG_LIST_HANDLER(p1);
	PROLOG_LIST_HANDLER(p2);

	while (is_list(p1) && is_list(p2) && !(is_string(p1) && is_string(p2))) {
		int ok = index_cmpcell(PROLOG_LIST_HEAD(p1), PROLOG_LIST_HEAD(p2), l);

		if (ok != 0)
			return ok;

		p1 = PROLOG_LIST_TAIL(p1);
		p2 = PROLOG_LIST_TAIL(p2);
	}

	return index_cmpcell(p1, p2, l);
}

// While two terms are alike their cells lie in step, so they are compared cell by cell, at any depth and with no stack.

static int index_cmpkey_(const void *ptr1, const void *ptr2, void *l)
{
	cell *p1 = (cell*)ptr1, *p2 = (cell*)ptr2;

	for (pl_idx todo = 1; todo; todo--) {
		if (is_compound(p1) && is_compound(p2) && (p1->val_off == p2->val_off) && (get_arity(p1) == get_arity(p2))) {
			todo += get_arity(p1);
			p1++; p2++;
			continue;
		}

		int ok = index_cmpcell(p1, p2, l);

		if (ok != 0)
			return ok;

		p1 += p1->num_cells;
		p2 += p2->num_cells;
	}

	return 0;
}

int index_cmpkey(const void *ptr1, const void *ptr2, const void *param, void *l)
{
	const cell *p1 = ptr1, *p2 = ptr2;

	if (is_smallint(p1) && is_smallint(p2))		// the commonest keys
		return (get_smallint(p1) > get_smallint(p2)) - (get_smallint(p1) < get_smallint(p2));

	int ok = index_cmpkey_(ptr1, ptr2, l);
	return ok == INDEX_CMP_OPEN ? 0 : ok;
}

// Orders whole clause heads by the first argument and idx2_arg together, so a goal with both
// bound lands on the few clauses that match both rather than every clause sharing the first.
// The keys are whole heads, but only these two components are compared: everything else
// is left to the candidate filter. param is the predicate, which carries idx2_arg.

int index_cmpkey2(const void *ptr1, const void *ptr2, const void *param, void *l)
{
	const predicate *pr = (const predicate*)param;
	cell *p1 = (cell*)ptr1, *p2 = (cell*)ptr2;

	if (!get_arity(p1) || !get_arity(p2))
		return index_cmpkey(ptr1, ptr2, pr->m, l);

	int ok = index_cmpkey_(FIRST_ARG(p1), FIRST_ARG(p2), l);

	if (ok != 0)
		return ok == INDEX_CMP_OPEN ? 0 : ok;

	return index_cmpkey(get_nth_arg(p1, pr->idx2_arg), get_nth_arg(p2, pr->idx2_arg), pr->m, l);
}

// Build the composite index from the clauses the predicate has now. Called from the read path
// once enough lookups have wanted one, so a predicate nobody queries on two arguments never
// pays for it. Publishes only when complete, like build_predicate_index(); callers hold the lock.

void build_predicate_composite_index(predicate *pr)
{
	if (pr->idx3 || pr->no_idx3 || !pr->idx1 || !pr->idx2_arg)
		return;

	if (pr->is_var_in_first_arg || pr->is_open_first_arg || pr->is_var_in_idx2_arg)
		return;

	skiplist *idx3 = sl_create(index_cmpkey2, NULL, pr);

	if (!idx3)
		return;

	for (rule *r = pr->head; r; r = r->next) {
		if (r->dbgen_retracted)
			continue;

		if (!sl_app(idx3, get_head(r->cl.cells), r)) {
			sl_destroy(idx3);
			return;
		}
	}

	pl_publish_barrier();				// complete before any reader can see it

	pr->idx3 = idx3;
}

// --- key chains (docs/DESIGN-key-chains.md, and module.h) ---

// Keys for which "equal under index_cmpkey()" is an equivalence. A compound (f(X) is equal to f(a) and
// to f(b)) and a string (it unifies with a list) keep one overflow entry per clause instead.

bool key_chainable(const cell *c)
{
	return is_atomic(c) && !is_string(c);
}

// A key with a variable in it (f(_) equal to both f(1) and f(2)) has no place in a skiplist order.

bool key_unorderable(const cell *c)
{
	for (pl_idx i = 0; i < c->num_cells; i++) {
		if (is_var(c+i))
			return true;
	}

	return false;
}

static void keyhead_del(void *k, void *v, const void *p)
{
	if (kval_single(v))
		return;

	keyhead *kh = v;
	unshare_cell(&kh->key);
	TPL_free(kh);
}

// The key a clause head files under in idx1 (k = 0) or idx2 (k = 1).

static cell *chain_key(const predicate *pr, cell *head, unsigned k)
{
	if (k)
		return get_nth_arg(head, pr->idx2_arg);

	return get_arity(head) ? FIRST_ARG(head) : head;
}

// File a clause under key, at the head or tail of its chain or in the overflow. As on the main chain,
// a rule's own links are set before anything that reaches it is.

static bool chain_link(skiplist *idx, skiplist *ovf, cell *key, rule *r, unsigned k, bool append)
{
	// An unorderable key would leave its neighbours out of order even once retracted, so it stays out:
	// lookups that could match it walk the clauses instead.

	if (key_unorderable(key))
		return true;

	if (!key_chainable(key))
		return append ? sl_app(ovf, key, r) : sl_set(ovf, key, r);

	void *v = NULL;

	if (!sl_get(idx, key, (const void**)&v)) {
		r->kprev[k] = r->knext[k] = NULL;
		return sl_set(idx, key, kval_tag(r));
	}

	keyhead *kh = v, *made = NULL;

	if (kval_single(v)) {
		rule *r0 = kval_rule(v);

		if (!r0->cl.is_indexed) {
			r->kprev[k] = r->knext[k] = NULL;
			return sl_replace(idx, key, v, key, kval_tag(r));
		}

		// A second clause: a keyhead, swapped into the entry once this one is linked on.

		if (!(kh = made = TPL_calloc(1, sizeof(keyhead))))
			return false;

		kh->key = *key;
		kh->key.num_cells = 1;
		share_cell(&kh->key);
		kh->first = kh->last = r0;
		kh->count = 1;
	}

	kh->count++;

	if (append) {
		r->knext[k] = NULL;
		r->kprev[k] = kh->last;
		pl_publish_barrier();

		if (kh->last)
			kh->last->knext[k] = r;
		else
			kh->first = r;

		kh->last = r;
	} else {
		r->kprev[k] = NULL;
		r->knext[k] = kh->first;
		pl_publish_barrier();

		if (kh->first)
			kh->first->kprev[k] = r;
		else
			kh->last = r;

		kh->first = r;
	}

	if (made && !sl_replace(idx, key, v, &made->key, made)) {
		keyhead_del(NULL, made, NULL);
		return false;
	}

	return true;
}

// Link a clause into both indexes. It is marked first, so whatever part a failure leaves linked is
// unlinked with it later. idx1 is passed apart because a build publishes it last.

static bool index_link_rule(predicate *pr, skiplist *idx1, rule *r, bool append)
{
	cell *head = get_head(r->cl.cells);
	r->cl.is_indexed = true;

	if (!chain_link(idx1, pr->ovf1, chain_key(pr, head, 0), r, 0, append)) {
		r->cl.is_indexed = false;		// on no chain, so nothing to take it off
		return false;
	}

	return !pr->idx2 || chain_link(pr->idx2, pr->ovf2, chain_key(pr, head, 1), r, 1, append);
}

// Off its key chains, from predicate_delink(). Its own knext stays, as its next does, so a reader
// parked on it walks on from there.

void index_unlink_rule(predicate *pr, rule *r)
{
	cell *head = get_head(r->cl.cells);

	for (unsigned k = 0; k < 2; k++) {
		skiplist *idx = k ? pr->idx2 : pr->idx1;

		if (!idx)
			continue;

		cell *key = chain_key(pr, head, k);

		if (!key_chainable(key))
			continue;

		rule *prev = r->kprev[k], *next = r->knext[k];

		if (prev)
			prev->knext[k] = next;

		if (next)
			next->kprev[k] = prev;

		void *v = NULL;

		if (sl_get(idx, key, (const void**)&v) && !kval_single(v)) {
			keyhead *kh = v;

			if (kh->first == r)
				kh->first = next;

			if (kh->last == r)
				kh->last = prev;

			kh->count--;
		}
	}

	r->cl.is_indexed = false;
}

// Withdraw a reclaimed clause from the index: off its chains if it is still on them, out of the
// overflows and the composite index, and its key's entry freed once that holds nothing. Reclaiming
// happens with no reader inside the predicate, which is what makes freeing an entry safe.
//
// Overflow and single-clause entries borrow their keys from the clause's own cells, so callers must
// withdraw every doomed clause BEFORE freeing any of them: sl_rem() descends by comparing against
// other entries' keys, and freeing as you go walks the comparator into released memory.

void index_remove_clause(predicate *pr, rule *r)
{
	if (!pr || !pr->idx1)
		return;

	if (r->cl.is_indexed)
		index_unlink_rule(pr, r);

	cell *c = get_head(r->cl.cells);

	for (unsigned k = 0; k < 2; k++) {
		skiplist *idx = k ? pr->idx2 : pr->idx1;

		if (!idx)
			continue;

		cell *key = chain_key(pr, c, k);
		void *v = NULL;

		if (key_unorderable(key))
			continue;

		if (!key_chainable(key))
			sl_rem(k ? pr->ovf2 : pr->ovf1, key, r);
		else if (sl_get(idx, key, (const void**)&v)
			&& (kval_single(v) ? (kval_rule(v) == r) : !((keyhead*)v)->first))
			sl_rem(idx, key, v);	// a single clause's entry goes with it, a keyhead once empty
	}

	if (pr->idx3)
		sl_rem(pr->idx3, c, r);
}

// $predicate_property holds a clause per property per predicate, so asking it whether a
// predicate has any properties by walking it made creating the Nth predicate cost O(N) and
// consulting a file quadratic in the predicates it defines - 4.6s for 40,000 of them where
// SWI took 0.33s. Almost every one of those walks finds nothing, because the predicate is
// being created for the first time. This set answers that question directly.

static uint64_t property_key(module *m, const char *name, unsigned arity)
{
	return ((uint64_t)new_atom(m->pl, name) << 32) | arity;
}

// The keys are boxed: cast to a pointer, a 32-bit build kept only the arity, and a reconsult purged the properties of
// every predicate of that arity

static int cmp_property_key(const void *k1, const void *k2, const void *p, void *l)
{
	const uint64_t a = *(const uint64_t*)k1, b = *(const uint64_t*)k2;
	return a < b ? -1 : a > b ? 1 : 0;
}

static void free_property_key(void *k, void *v, const void *p)
{
	TPL_free(k);
}

static skiplist *create_key_set(void)
{
	return sl_create(cmp_property_key, free_property_key, NULL);
}

static void add_key(skiplist *s, uint64_t k)
{
	if (sl_get(s, &k, NULL))
		return;

	uint64_t *box = TPL_malloc(sizeof(uint64_t));

	if (!box)
		return;

	*box = k;

	if (!sl_set(s, box, NULL))
		TPL_free(box);
}

static void note_property(module *m, const char *name, unsigned arity)
{
	prolog_lock_mod(m->pl, m);

	if (!m->props)
		m->props = create_key_set();

	if (m->props)
		add_key(m->props, property_key(m, name, arity));

	prolog_unlock_mod(m->pl, m);
}

static bool any_property(module *m, const char *name, unsigned arity)
{
	const void *v;

	if (!m->props)
		return false;

	const uint64_t k = property_key(m, name, arity);
	return sl_get(m->props, &k, &v);
}

// Sized to the name, escaped, and the type: in 1024 bytes a long name was cut short, and the clause a syntax error

// False if out of memory

bool push_property(module *m, const char *name, unsigned arity, const char *type)
{
	//printf("*** PUSH %s/%u\n", name, arity);
	const unsigned failures = alloc_failures();
	note_property(m, name, arity);			// first, as clear_property() finds no other

	if (alloc_failures() != failures)
		return false;

	size_t len = (strlen(name) * 6) + strlen(type) + 80;
	char *tmpbuf = TPL_malloc(len);

	if (!tmpbuf)
		return false;

	format_property(m, tmpbuf, len, name, arity, type, false);
	parser *p = parser_create(m);

	if (!p) {
		TPL_free(tmpbuf);
		return false;
	}

	p->srcptr = tmpbuf;
	p->is_consulting = true;
	p->internal = true;
	tokenize(p, false, false);
	parser_destroy(p);
	TPL_free(tmpbuf);
	return alloc_failures() == failures;
}

static bool property_matches(module *m, const rule *r, pl_idx name_off, const char *name, unsigned arity)
{
	const cell *key = r->cl.cells + 1;		// Name/Arity, see format_property()

	if (!is_compound(key) || (get_arity(key) != 2))
		return false;

	const cell *n = key + 1;
	const cell *a = n + n->num_cells;

	if (!is_smallint(a) || ((unsigned)get_smallint(a) != arity))
		return false;

	return is_interned(n) ? (n->val_off == name_off) : !strcmp(C_STR(m, n), name);
}

void clear_property(module *m, const char *name, unsigned arity)
{
	if (!any_property(m, name, arity))
		return;

	cell tmp;
	make_atom(&tmp, new_atom(m->pl, "$predicate_property"));
	set_arity(&tmp, 3);
	predicate *pr = find_predicate(m, &tmp);
	if (!pr) return;
	const pl_idx name_off = new_atom(m->pl, name);	// a compare per clause, not a strcmp

	// One already retracted is on dirty, for the last reader out to reclaim.

	if (pr->idx1 && !pr->refcnt) {
		for (rule *r = pr->head; r; r = r->next) {
			if (!r->dbgen_retracted && property_matches(m, r, name_off, name, arity))
				index_remove_clause(pr, r);
		}
	}

	bool removed = false;

	for (rule *r = pr->head; r;) {
		if (r->dbgen_retracted || !property_matches(m, r, name_off, name, arity)) {
			r = r->next;
			continue;
		}

		rule *save = r;
		r = r->next;

		if (pr->refcnt)
			retract_from_db(save);
		else {
			predicate_delink(pr, save);
			clear_clause(&save->cl);
			TPL_free(save);
			pr->cnt--;
			removed = true;
		}
	}

	if (removed && (pr->is_var_in_head || pr->is_var_in_first_arg || pr->is_var_in_idx2_arg))
		recheck_var_in_indexed_args(pr);

	const uint64_t k = property_key(m, name, arity);
	sl_del(m->props, &k);
}

void push_template(module *m, const char *name, unsigned arity, const builtins *ptr)
{
	char tmpbuf[1024];
	format_template(m, tmpbuf, sizeof(tmpbuf), name, arity, ptr, false, NULL);
	parser *p = parser_create(m);

	if (!p)
		return;

	p->srcptr = tmpbuf;
	p->is_consulting = true;
	p->internal = true;
	tokenize(p, false, false);
	parser_destroy(p);
	note_property(m, name, arity);
}

static pl_thread_local unsigned g_library_loads;		// library code being loaded on this thread

bool module_library_loading(void) { return g_library_loads > 0; }

static void rerecord_properties(predicate *pr);

// What a module defines or declares itself takes the place of one of that name it imports, whichever comes first, as in
// SWI. Said as in user, but not of a library's. The caller holds the module's lock. False if out of memory.

static bool drop_import(predicate *pr)
{
	if (pr->is_undeclared)
		pr->is_undeclared = false;

	if (!pr->alias)
		return true;

	module *m = pr->m;
	char *name = TPL_strdup(C_STR(m, &pr->key));			// clear_property() can move the atom table

	if (!name)
		return false;

	if (!g_library_loads)
		fprintf(stderr, "Warning: overwriting %s:'%s'/%u\n", m->name, name, get_arity(&pr->key));

	pr->alias = NULL;
	pr->is_bif_override = false;
	clear_property(m, name, get_arity(&pr->key));
	TPL_free(name);
	rerecord_properties(pr);
	return true;
}

// c names a predicate that is to be declared in m, whose lock the caller holds: made if there is none. Not being able to
// make it is an error of the module's, but for want of memory, which is the load's or the goal's.

static predicate *declare_predicate(module *m, const char *name, unsigned arity, bool *created)
{
	const unsigned failures = alloc_failures();
	cell tmp = (cell){0};
	tmp.tag = TAG_INTERNED;
	tmp.val_off = new_atom(m->pl, name);

	if (tmp.val_off == ERR_IDX)
		return NULL;

	set_arity(&tmp, arity);
	predicate *pr = find_predicate(m, &tmp);

	if (!pr)
		pr = created ? create_dynamic_predicate(m, &tmp, created) : create_predicate(m, &tmp, NULL);
	else if (!drop_import(pr))
		return NULL;

	if (!pr && (alloc_failures() == failures))
		m->error = true;

	return pr;
}

predicate *set_discontiguous_in_db(module *m, const char *name, unsigned arity)
{
	if (arity > MAX_PROCEDURE_ARITY) {
		m->error = true;
		return NULL;
	}

	prolog_lock_mod(m->pl, m);
	predicate *pr = declare_predicate(m, name, arity, NULL);

	if (pr && !pr->is_discontiguous) {
		pr->is_discontiguous = push_property(m, name, arity, "discontiguous");
	}

	prolog_unlock_mod(m->pl, m);
	return pr;
}

predicate *set_multifile_in_db(module *m, const char *name, pl_idx arity)
{
	if (arity > MAX_PROCEDURE_ARITY) {
		m->error = true;
		return NULL;
	}

	prolog_lock_mod(m->pl, m);
	predicate *pr = declare_predicate(m, name, arity, NULL);

	if (pr && !pr->is_multifile) {
		pr->is_multifile = push_property(m, name, arity, "multifile");
	}

	predicate *w = pr ? tbl_worker_of(pr) : NULL;

	if (w && !w->is_multifile)
		set_multifile_in_db(w->m, C_STR(w->m, &w->key), arity);

	prolog_unlock_mod(m->pl, m);
	return pr;
}

predicate *set_dynamic_in_db(module *m, const char *name, unsigned arity)
{
	if (arity > MAX_PROCEDURE_ARITY) {
		m->error = true;
		return NULL;
	}

	prolog_lock_mod(m->pl, m);
	bool created = false;
	predicate *pr = declare_predicate(m, name, arity, &created);

	if (pr && (created || !pr->is_dynamic)) {
		pr->is_dynamic = push_property(m, name, arity, "dynamic");
	}

	predicate *w = pr ? tbl_worker_of(pr) : NULL;

	if (w) {
		if (!w->is_dynamic) {
			push_property(w->m, C_STR(w->m, &w->key), arity, "dynamic");
			w->is_dynamic = true;
		}

		m->pl->tbl_dynamic = true;
	}

	prolog_unlock_mod(m->pl, m);
	return pr;
}

// A tabled predicate's clauses are its worker's, Name+" tabled", which
// library(tabling) renames them to as they load, the predicate's own one
// being its wrapper. A dynamic or incremental tabled predicate makes its
// worker so, and the database operations on it go there (see bif_database.c).

predicate *tbl_worker_of(predicate *pr)
{
	if (!pr->is_tabled)
		return NULL;

	cell tmp = (cell){0};
	tmp.tag = TAG_INTERNED;
	tmp.val_off = pr->tbl_worker;
	set_arity(&tmp, get_arity(&pr->key));
	return need_predicate(pr->m, &tmp);
}

void set_incremental_in_db(predicate *pr)
{
	prolog_lock_mod(pr->m->pl, pr->m);
	pr->is_incremental = true;
	predicate *w = tbl_worker_of(pr);
	if (w) w->is_incremental = true;
	prolog_unlock_mod(pr->m->pl, pr->m);
}

// The tabled predicate c names in m, imported or user's as a call would find it, or NULL. Its tables go by its own
// name, so an import under another isn't found, as in SWI.

predicate *tabled_predicate(module *m, cell *c)
{
	predicate *pr = search_predicate(m, c);

	if (pr && pr->alias)
		pr = pr->alias->key.val_off == pr->key.val_off ? pr->alias : NULL;

	if (pr)
		pr = thread_local_shadow(pr);			// where a thread-local's wrapper is

	return pr && pr->is_tabled ? pr : NULL;
}

// The goal of a table's wrapper: tabling:start_tabling(Head, Worker), or (Head, Worker, Specs), in library(tabling)

static bool is_table_goal(const module *m, const cell *c)
{
	const cell *cm = c + 1, *goal = cm + 1;
	return (get_arity(c) == 2) && is_atom(cm) && is_interned(goal) && ((get_arity(goal) == 2) || (get_arity(goal) == 3))
		&& !CMP_STRING_TO_CSTR(m, goal, "start_tabling") && !CMP_STRING_TO_CSTR(m, cm, "tabling");
}

// That start_tabling goal if body is a wrapper's, else NULL. A moded table's comes after a check of its arguments, and
// a term_expansion/2 can have put goals round it.

const cell *table_goal(const module *m, const cell *body)
{
	const cell *end = body ? body + body->num_cells : NULL;

	while (body != end) {
		if (is_named(body, g_conjunction_s) && (get_arity(body) == 2)) {
			body++;
			continue;
		}

		if (is_named(body, g_colon_s) && is_table_goal(m, body))
			return body + 2;

		body += body->num_cells;
	}

	return NULL;
}

// pr is tabled from when its wrapper, whose goal this is, enters the database. A call can come as soon as that, so its
// worker is made now, for process_clause() to bind the wrapper to: the wrapper runs in module tabling, and would look there.

static void set_tabled_in_db(predicate *pr, const cell *goal)
{
	module *m = pr->m;
	const cell *worker = goal + 1 + goal[1].num_cells;
	const cell *specs = get_arity(goal) == 3 ? worker + worker->num_cells : NULL;

	if (!is_interned(worker) || (get_arity(worker) != get_arity(&pr->key)))
		return;

	pr->is_tabled = true;
	pr->tbl_worker = worker->val_off;
	pr->tbl_specs = specs != NULL;

	if (specs && is_structure(specs) && is_named(specs + 1, g_true_s))
		m->pl->tbl_incremental = true;

	predicate *w = tbl_worker_of(pr);

	if (w)
		w->is_tbl_worker = true;

	if (pr->is_multifile)
		set_multifile_in_db(m, C_STR(m, &pr->key), get_arity(&pr->key));

	if (pr->is_dynamic)
		set_dynamic_in_db(m, C_STR(m, &pr->key), get_arity(&pr->key));

	if (pr->is_incremental)
		set_incremental_in_db(pr);
}

// What is wrong with a meta-argument specifier, as SWI says, else NULL: 0..9, :, ^, //, +, -, ? and * were not
// checked, so meta_predicate(foo(x)) was taken. *type is the error's kind.

const char *meta_spec_error(module *m, const cell *a, const char **type)
{
	if (is_var(a)) {
		*type = "instantiation_error";
		return "args_not_sufficiently_instantiated";
	}

	if (is_smallint(a) && (get_smallint(a) >= 0) && (get_smallint(a) <= 9))
		return NULL;

	if (is_atom(a)) {
		static const char *ok[] = {":", "^", "//", "+", "-", "?", "*", NULL};

		for (const char **s = ok; *s; s++) {
			if (!strcmp(C_STR(m, a), *s))
				return NULL;
		}
	}

	*type = is_integer(a) || is_atom(a) ? "domain_error" : "type_error";
	return "meta_argument_specifier";
}

static bool note_meta_predicate(module *m, cell *c)
{
	query q = (query){0};
	q.pl = m->pl;
	enter_module(&q, m);
	q.depth_limit = g_max_depth;
	char *dst = print_canonical_to_strbuf(&q, c, 0, 0);
	size_t len = dst ? strlen(dst) + 20 : 0;
	char *tmpbuf = dst ? TPL_malloc(len) : NULL;
	char *name = tmpbuf ? TPL_strdup(C_STR(m, c)) : NULL;	// push_property() can move the atom table
	bool ok = false;

	if (name) {
		snprintf(tmpbuf, len, "meta_predicate(%s)", dst);
		ok = push_property(m, name, get_arity(c), tmpbuf);
	}

	TPL_free(dst);
	TPL_free(name);
	TPL_free(tmpbuf);
	return ok;
}

// An import stays one: these are for the module's own, if it goes on to define it

void set_meta_predicate_in_db(module *m, cell *c)
{
	const char *name = C_STR(m, c);
	unsigned arity = get_arity(c);

	if (arity > MAX_PROCEDURE_ARITY) {
		m->error = true;
		return;
	}

	const unsigned failures = alloc_failures();
	cell tmp = (cell){0};
	tmp.tag = TAG_INTERNED;
	tmp.val_off = new_atom(m->pl, name);

	if (tmp.val_off == ERR_IDX)
		return;

	set_arity(&tmp, arity);
	prolog_lock_mod(m->pl, m);
	predicate *pr = find_predicate(m, &tmp);
	if (!pr) pr = create_predicate(m, &tmp, NULL);
	cell *meta_args = pr && !pr->is_meta_predicate ? TPL_malloc(sizeof(cell)*c->num_cells) : NULL;

	if (meta_args && !note_meta_predicate(m, c))
		TPL_free(meta_args);
	else if (meta_args) {
		if (pr->meta_args) {
			unshare_cells(pr->meta_args, pr->meta_args->num_cells);
			TPL_free(pr->meta_args);
		}

		pr->is_meta_predicate = true;
		pr->meta_args = meta_args;
		dup_cells(pr->meta_args, c, c->num_cells);
	} else if (!pr && (alloc_failures() == failures))
		m->error = true;

	prolog_unlock_mod(m->pl, m);
}

static bool is_check_directive(const cell *c)
{
	if (is_interned(c) && (c->val_off == g_neck_s) && (get_arity(c) == 1))
		return true;

	return false;
}

#if TPL_FEATURE_NODES
// A library's module with no dynamic predicate but the expansion hooks, '$directive'/2 and '$predicate_property'/3
// every module is given.

bool module_keeps_no_state(const module *m)
{
	if (!m->is_library)
		return false;

	for (predicate *pr = list_front((list*)&m->predicates); pr; pr = list_next(pr)) {
		if (!pr->is_dynamic || pr->is_abolished)
			continue;

		const char *name = C_STR(m, &pr->key);
		unsigned arity = get_arity(&pr->key);

		if (((arity == 2) && (!strcmp(name, "term_expansion") || !strcmp(name, "goal_expansion") || !strcmp(name, "$directive")))
			|| ((arity == 3) && !strcmp(name, "$predicate_property")))
			continue;

		return false;
	}

	return true;
}
#endif

static void unload_realfile(module *m, const char *filename, load *l);
static load *load_begin(module *m, const char *path, bool init, bool *waited);
static void load_undo(load *l, const char *filename);
static void load_end(load *l);
static module *load_source_text(load *l, const char *src, const char *filename);
static void load_wait_module(module *m);

// library(builtins) and library(iso_ext) have no module of their own and load into m: loading one there again would add
// every clause twice. NULL if out of memory.

module *load_library(module *m, const library *lib)
{
	char *src = TPL_malloc(*lib->len+1);

	if (!src)
		return NULL;

	memcpy(src, lib->start, *lib->len);
	src[*lib->len] = '\0';
	SB(s1);
	SB_sprintf(s1, "library/%s", lib->name);
	load *l = SB_oom(s1) ? NULL : load_begin(m, SB_cstr(s1), true, NULL);

	if (!l) {
		SB_free(s1);
		TPL_free(src);
		return NULL;
	}

	module *m2 = m;

	if (!is_loaded(m, SB_cstr(s1))) {
		g_library_loads++;
		m2 = load_source_text(l, src, SB_cstr(s1));
		g_library_loads--;

		if ((m2 == m) && !m2->error && !load_oom(l))
			set_loaded(m, SB_cstr(s1), SB_cstr(s1), 0);		// mtime 0: make/0 has no file to check

		if (load_oom(l)) {
			load_undo(l, SB_cstr(s1));
			m2 = NULL;
		}
	}

	load_end(l);
	SB_free(s1);
	TPL_free(src);
	return m2;
}

// module_add_use(), unless cur_m, whose id was mid, has been destroyed, as it can be while the other is read

static void add_use(module *cur_m, uint32_t mid, module *m)
{
	prolog_lock_mod(cur_m->pl, cur_m);

	if (cur_m->id == mid)
		module_add_use(cur_m, m);

	prolog_unlock_mod(cur_m->pl, cur_m);
}

// *again if it is a file's module that cur_m uses already

static bool do_use_module(module *cur_m, uint32_t mid, cell *c, module **mptr, bool *again)
{
	*mptr = NULL;
	*again = false;
	cell *p1 = c + 1;

	if (is_slice(p1) || is_bytes(p1)) {	// its text has no NUL after it, or isn't UTF-8
		cell tmp[2] = {*c};

		if (!copy_text(tmp+1, p1, is_string(p1)))
			return false;

		bool ok = do_use_module(cur_m, mid, tmp, mptr, again);
		unshare_cell(tmp+1);
		return ok;
	}

	const char *name = C_STR(cur_m, p1);
	char dstbuf[1024*4];
	bool is_library = false;

	if (is_compound(p1) && !strcmp(name, "library")) {
		is_library = true;
		p1 = p1 + 1;
		if (!is_interned(p1) && (!is_cstring(p1) || is_string(p1))) return false;	// an atom read at run time is text
		snprintf(dstbuf, sizeof(dstbuf), "%s", g_tpl_lib);
		name = C_STR(cur_m, p1);
		int cnt = 1;

		while ((get_arity(p1) == 2) && !strcmp(name, "/")) {
			cnt++;
			p1++;
		}

		// A path too long for the buffer is cut short, and so not found: it overflowed the stack before
		size_t used = strlen(dstbuf);

		while (cnt-- && ((is_interned(p1) && !get_arity(p1) && (p1->val_off != g_nil_s)) || (is_cstring(p1) && !is_string(p1)))) {
			name = C_STR(cur_m, p1);

			if (used < sizeof(dstbuf))
				used += snprintf(dstbuf + used, sizeof(dstbuf) - used, "/%s", name);

			p1++;
		}

		module *m;

		if (((m = find_module(cur_m->pl, name)) != NULL) && !module_is_implicit(cur_m->pl, m)) {
			load_wait_module(m);

			if (m != cur_m) {
				bool found = false;

				for (unsigned i = 0; i < cur_m->idx_used; i++) {
					if (cur_m->used[i] == m) {
						found = true;
						break;
					}
				}

				if (!found)
					add_use(cur_m, mid, m);
			}

			*mptr = m;
			return true;
		}

		// These are some modules that don't exist in Trealla
		// but the predicates probably pop up somewhere else.

		if (!strcmp(name, "between")
		    || !strcmp(name, "cont")
		    || !strcmp(name, "dcgs")
		    || !strcmp(name, "ffi")
		    || !strcmp(name, "files")
		    || !strcmp(name, "loader")
		    || !strcmp(name, "os")
		    || !strcmp(name, "process")
		    || !strcmp(name, "readutil")
		    || !strcmp(name, "sha")
		    || !strcmp(name, "terms")
		    ) {
			// Made real but empty on first use, so M:G finds them (clpz expands X in 1..9 to between:between/3)
			if (strcmp(name, "loader") && !m && !module_need(cur_m->pl, name))
				return false;

			return true;
		}

		for (library *lib = g_libs; lib->name; lib++) {
			if (strcmp(lib->name, name))
				continue;

			m = load_library(cur_m, lib);

			if (!m)
				return false;

			if (m != cur_m)
				add_use(cur_m, mid, m);

			*mptr = m;
			return !m->error;
		}
	}

	module *m;

	if (((m = find_module(cur_m->pl, name)) != NULL) && !module_is_implicit(cur_m->pl, m)) {
		load_wait_module(m);

		if (m != cur_m)
			add_use(cur_m, mid, m);

		*mptr = m;
		return true;
	}

	for (library *lib = g_libs; lib->name; lib++) {
		if (strcmp(lib->name, name))
			continue;

		m = load_library(cur_m, lib);

		if (!m)
			return false;

		if (m != cur_m)
			add_use(cur_m, mid, m);

		*mptr = m;
		return !m->error;
	}

	const unsigned failures = alloc_failures();
	char *filename = is_library ? TPL_strdup(dstbuf) : relative_to(loading_base(cur_m), name);

	if (!filename)
		return false;

	const unsigned num_used = cur_m->idx_used;		// before the module/2 directive adds it
	g_library_loads += is_library;
	m = load_file(cur_m, filename, false, true);
	g_library_loads -= is_library;

	if (!m) {
		if (alloc_failures() == failures)
			fprintf(stderr, "Warning: module file not found: %s\n", filename);

		TPL_free(filename);
		return false;
	}

	TPL_free(filename);

	for (unsigned i = 0; (i < num_used) && !*again; i++)
		*again = cur_m->used[i] == m;

	if ((m != cur_m) && !*again)
		add_use(cur_m, mid, m);

	*mptr = m;
	return !m->error;
}

// One that its module defines or declares itself, which an import leaves as it is: see drop_import()

static bool is_own(const predicate *pr)
{
	return !pr->alias && !pr->is_builtin
		&& (pr->cnt || (!pr->is_undeclared && (pr->is_dynamic || pr->is_multifile || pr->is_discontiguous)));
}

// False if out of memory, or if cur_m, whose id was mid, has been destroyed

// Out of memory, an import that lacks a property is gone, for another load to make again. Call with cur_m locked.

static bool drop_half_import(module *cur_m, predicate *pr, const char *name, unsigned arity)
{
	clear_property(cur_m, name, arity);
	pr->is_abolished = true;
	cur_m->pl->pred_gen++;
	prolog_unlock_mod(cur_m->pl, cur_m);
	return false;
}

static bool do_import_predicate(module *cur_m, uint32_t mid, module *m, predicate *pr, cell *as, bool again)
{
	prolog_lock_mod(cur_m->pl, cur_m);		// another thread could be making or declaring predicates in it

	if (cur_m->id != mid) {
		prolog_unlock_mod(cur_m->pl, cur_m);
		return false;
	}

	predicate *pr2 = find_predicate(cur_m, as);

	if (pr2 && ((pr2 == pr) || is_own(pr2))) {
		if ((pr2 != pr) && !again && !g_library_loads)
			fprintf(stderr, "Warning: %s:'%s'/%u not imported, as %s has its own\n", m->name, C_STR(m, as), get_arity(as), cur_m->name);

		prolog_unlock_mod(cur_m->pl, cur_m);
		return true;
	}

	if (pr2)
		clear_property(cur_m, C_STR(m, as), get_arity(as));
	else
		pr2 = create_predicate(cur_m, as, NULL);

	if (!pr2) {
		prolog_unlock_mod(cur_m->pl, cur_m);
		return false;
	}

	pr2->is_dynamic = pr2->is_thread_local = pr2->is_multifile = pr2->is_discontiguous = false;
	pr2->is_static_noted = pr2->is_undeclared = false;
	pr2->alias = pr->alias ? pr->alias : pr;

	if (pr->is_bif_override)
		pr2->is_bif_override = cur_m->bif_overrides = true;
	char *mname = formatted(m->name, strlen(m->name));
	SB(imp);
	SB_sprintf(imp, "imported_from('%s')", mname ? mname : "");
	const bool ok = mname && !SB_oom(imp) && push_property(cur_m, C_STR(m, as), get_arity(as), SB_cstr(imp));
	TPL_free(mname);
	SB_free(imp);

	if (!ok || (pr->is_dynamic && !push_property(cur_m, C_STR(m, as), get_arity(as), "dynamic")))
		return drop_half_import(cur_m, pr2, C_STR(m, as), get_arity(as));

	if (!pr->meta_args) {
		prolog_unlock_mod(cur_m->pl, cur_m);
		return true;
	}

	SB(pr);
	char *qname = formatted(C_STR(m, as), C_STRLEN(m, as));
	SB_sprintf(pr, "meta_predicate('%s'(", qname ? qname : "");		// quoted, or 't not' reads as an operator
	cell *key = pr->meta_args + 1;

	for (unsigned i = 0; i < get_arity(&pr->key); i++, key++) {
		if (i != 0)
			SB_strcat(pr, ",");

		if (is_smallint(key)) {
			SB_sprintf(pr, "%d", (int)get_smallint(key));
		} else {
			SB_strcat(pr, C_STR(cur_m, key));
		}
	}

	SB_strcat(pr, "))");
	const bool made = qname && !SB_oom(pr) && push_property(cur_m, C_STR(m, as), get_arity(as), SB_cstr(pr));
	TPL_free(qname);
	SB_free(pr);

	if (!made)
		return drop_half_import(cur_m, pr2, C_STR(m, as), get_arity(as));

	prolog_unlock_mod(cur_m->pl, cur_m);
	return true;
}

// Import lists may write a DCG non-terminal as Name//Arity, meaning
// Name/(Arity+2), just as module/2 export lists do.

static bool get_import_pi(module *m, const cell *pi, cell *tmp)
{
	if (!is_compound(pi) || (get_arity(pi) != 2))
		return false;

	bool dcg = !strcmp(C_STR(m, pi), "//");

	if (!dcg && strcmp(C_STR(m, pi), "/"))
		return false;

	const cell *c_name = pi + 1, *c_arity = c_name + c_name->num_cells;

	if (!is_atom(c_name) || !is_int_in(c_arity, 0, MAX_PROCEDURE_ARITY - (dcg ? 2 : 0)))
		return false;

	// An atom read at run time is text, not interned: as a key it found nothing, and dummy/N was made

	pl_idx off = intern_text(m->pl, c_name);

	if (off == ERR_IDX)
		return false;

	make_atom(tmp, off);
	set_arity(tmp, get_smalluint(c_arity) + (dcg ? 2 : 0));
	return true;
}

bool do_use_module_1(module *cur_m, uint32_t mid, cell *c)
{
	module *m;
	bool again;

	if (!do_use_module(cur_m, mid, c, &m, &again))
		return false;

	if (!m || (again && (m == cur_m)))
		return true;

	for (predicate *pr = list_front(&m->predicates);
		pr; pr = list_next(pr)) {
		if (!pr->is_public)
			continue;

		if (!do_import_predicate(cur_m, mid, m, pr, &pr->key, again))
			return false;
	}

	return true;
}

// After a module's file is read again, what it now exports and the importer neither imports nor defines

void module_import_new_exports(module *into, uint32_t mid, module *from)
{
	for (predicate *pr = list_front(&from->predicates); pr; pr = list_next(pr)) {
		if (pr->is_public && !find_predicate(into, &pr->key))
			do_import_predicate(into, mid, from, pr, &pr->key, true);
	}
}

// A module file read by consult/1 or ensure_loaded/1 gives the loader its exports, as in SWI and Scryer, but not over its own

void import_module_file(module *into, uint32_t mid, module *m)
{
	if (!m || (m == into) || m->error)
		return;

	bool found = false;

	for (unsigned i = 0; i < into->idx_used; i++) {
		if (into->used[i] == m) {
			found = true;
			break;
		}
	}

	if (!found)
		add_use(into, mid, m);

	module_import_new_exports(into, mid, m);
}

bool do_use_module_2(module *cur_m, uint32_t mid, cell *c)
{
	module *m;
	bool again;

	if (!do_use_module(cur_m, mid, c, &m, &again))
		return false;

	if (!m)
		return true;

	cell *p1 = c + 1;
	cell *p2 = p1 + p1->num_cells;
	PROLOG_LIST_HANDLER(p2);

	while (is_iso_list(p2)) {
		cell *head = PROLOG_LIST_HEAD(p2);

		if (is_interned(head) && (get_arity(head) == 2)
			&& ((head->val_off == g_as_s) || (head->val_off == g_colon_s))) {
			cell *lhs = head + 1;
			cell *rhs = lhs + lhs->num_cells;

			cell tmp;

			if (get_import_pi(m, lhs, &tmp) && is_atom(rhs)) {
				predicate *pr = find_predicate(m, &tmp);
				if (!pr) return false;
				tmp.val_off = intern_text(m->pl, rhs);	// it names a predicate
				if (tmp.val_off == ERR_IDX) return false;
				do_import_predicate(cur_m, mid, m, pr, &tmp, again);
			} else if (get_import_pi(m, lhs, &tmp)
				&& is_structure(rhs) && (get_arity(rhs) == 2) && is_atom(rhs+1)) {
				predicate *pr = find_predicate(m, &tmp);
				if (!pr) return false;
				tmp.val_off = intern_text(m->pl, rhs+1);
				if (tmp.val_off == ERR_IDX) return false;
				do_import_predicate(cur_m, mid, m, pr, &tmp, again);
			}
		} else {
			cell tmp;

			if (get_import_pi(m, head, &tmp)) {
				predicate *pr = find_predicate(m, &tmp);
				if (!pr) return false;

				do_import_predicate(cur_m, mid, m, pr, &pr->key, again);
			}
		}

		p2 = PROLOG_LIST_TAIL(p2);
	}

	return true;
}

#if USE_FFI
bool do_foreign_struct(module *m, cell *p)
{
	cell *p1 = p + 1;
	cell *p2 = p1 + p1->num_cells;
	char *symbol = dup_text(m->pl, p1, NULL);
	cell *l = p2;

	if (!symbol)
		return false;

	void *handle = NULL;
	do_register_struct(m, NULL, handle, symbol, l, 0, "invalid");
	TPL_free(symbol);
	return true;
}

// A load-time directive prints why a library won't open; a goal leaves it to the caller, which raises shared_object(open, Why).

bool do_use_foreign_module(module *m, cell *p, bool report)
{
	cell *p1 = p + 1;
	cell *p2 = p1 + p1->num_cells;
	PROLOG_LIST_HANDLER(p2);

	char *name = dup_text(m->pl, p1, NULL);

	if (!name)
		return false;

	void *handle = do_dlopen(name, 0);

	if (!handle) {
		if (report) {
			fprintf(stderr, "Error: foreign module creation failed: %s, %s: %s\n", name, get_loaded(m, load_filename(m)), do_dlopen_error());
			m->error = true;
		}

		TPL_free(name);
		return false;
	}

	while (is_iso_list(p2)) {
		cell *h = PROLOG_LIST_HEAD(p2);
		const char *symbol = C_STR(m, h);
		cell *l = h + 1;
		cell *r = l + l->num_cells;
		do_register_predicate(m, NULL, handle, symbol, l, 0, r);
		p2 = PROLOG_LIST_TAIL(p2);
	}

	TPL_free(name);
	return true;
}
#endif

// False, leaving c as it was, if out of memory

bool convert_to_literal(module *m, cell *c)
{
	uint32_t arity = is_string(c) ? 0 : get_arity(c);
	pl_idx off = intern_text(m->pl, c);

	if (off == ERR_IDX)
		return false;

	c->tag = TAG_INTERNED;
	c->val_off = off;
	c->match = NULL;
	c->flags = 0;
	set_arity(c, arity);
	return true;
}

// For a cell that owns a reference to its text, as a heap, frame or clause cell does; a tmp copy owns none.

bool convert_owned_to_literal(module *m, cell *c)
{
	cell save = *c;

	if (!convert_to_literal(m, c))
		return false;

	unshare_cell(&save);
	return true;
}

predicate *find_functor(module *m, const char *name, unsigned arity)
{
	cell tmp = (cell){0};
	tmp.tag = TAG_INTERNED;
	tmp.val_off = new_atom(m->pl, name);
	set_arity(&tmp, arity);
	return find_predicate(m, &tmp);
}

#define DUMP_KEYS 0

#if DUMP_KEYS
static const char *dump_key(const void *k, const void *v, const void *p)
{
	(void)p; (void)k;
	const op_table *op = (const op_table*)v;
	static char tmpbuf[1024];
	snprintf(tmpbuf, sizeof(tmpbuf), "'%s:%u:%u'", op->name, op->specifier, op->priority);
	return tmpbuf;
}
#endif

// Only ever added to, so it can answer yes too often but never a wrong no.

static void op_name_bits(const char *name, unsigned *h1, unsigned *h2)
{
	unsigned a = 5381, b = 0;

	for (const unsigned char *s = (const unsigned char*)name; *s; s++) {
		a = (a * 33) ^ *s;
		b = (b * 31) + *s;
	}

	*h1 = a % OP_NAMES_BITS;
	*h2 = b % OP_NAMES_BITS;
}

static void note_op_bit(prolog *pl, unsigned h)
{
	const uint8_t bit = 1 << (h%8);

	if (!(pl->op_names[h/8] & bit))
		pl->op_names[h/8] |= bit;		// atomic, as threads can be adding operators to other modules
}

static void note_op_name(prolog *pl, const char *name)
{
	unsigned h1, h2;
	op_name_bits(name, &h1, &h2);
	note_op_bit(pl, h1);
	note_op_bit(pl, h2);
	pl_publish_barrier();		// the bits before the entry they describe
}

// The tokenizer asks this of nearly every token, and the writer of nearly every term, and nearly none is an operator.

static bool any_op_name(const prolog *pl, const char *name)
{
	unsigned h1, h2;
	op_name_bits(name, &h1, &h2);

	if (!(pl->op_names[h1/8] & (1 << (h1%8))))
		return false;

	return pl->op_names[h2/8] & (1 << (h2%8));
}

// A module sees its own operators first, those exported to it having been
// copied in when it imported them, then, as in SWI, those of the user
// module, then the standard ones. Each module has its own copy of those,
// so its own, and user's, are the ones op/3 has changed there.

typedef enum { OPS_ALL, OPS_CHANGED, OPS_DEFAULTS } op_mode;

static bool op_visible(const op_table *ptr, op_mode mode, bool is_default)
{
	if (mode == OPS_ALL)
		return true;

	bool changed = !is_default || ptr->changed;
	return mode == OPS_CHANGED ? changed : !changed;
}

static bool set_op_locked(module *m, const char *name, unsigned specifier, unsigned priority)
{
	sliter space, *iter = sl_find_key(m->ops, name, &space);
	op_table *ptr;

	while (sl_next_key(iter, (void**)&ptr)) {
		if (IS_INFIX(ptr->specifier) != IS_INFIX(specifier))
			continue;

		if (IS_POSTFIX(ptr->specifier) != IS_POSTFIX(specifier))
			continue;

		if (!ptr->priority)
			continue;

		if (!priority) {
			ptr->specifier = 0;
			ptr->priority = 0;
			sl_done(iter);
			return true;
		}

		ptr->priority = priority;
		ptr->specifier = specifier;
		sl_done(iter);
		m->user_ops = true;
		return true;
	}

	sl_done(iter);
	iter = sl_find_key(m->defops, name, &space);

	while (sl_next_key(iter, (void**)&ptr)) {
		if (IS_INFIX(ptr->specifier) != IS_INFIX(specifier))
			continue;

		if (IS_POSTFIX(ptr->specifier) != IS_POSTFIX(specifier))
			continue;

		if (!ptr->priority)
			continue;

		ptr->changed = true;
		m->user_ops = true;

		if (!priority) {
			ptr->specifier = 0;
			ptr->priority = 0;
			sl_done(iter);
			return true;
		}

		ptr->priority = priority;
		ptr->specifier = specifier;
		sl_done(iter);
		return true;
	}

	sl_done(iter);
	m->user_ops = true;

	// One that is no operator any more is taken again, if where a new one would go

	op_table *last = NULL;
	iter = sl_find_key(m->ops, name, &space);

	while (sl_next_key(iter, (void**)&ptr))
		last = ptr;

	sl_done(iter);

	if (last && !last->priority) {
		last->specifier = specifier;
		last->exported = false;
		pl_publish_barrier();
		last->priority = priority;
		return true;
	}

	op_table *tmp = TPL_malloc(sizeof(op_table));
	const char *known = tmp ? set_known(m, name) : NULL;

	if (!known) {
		TPL_free(tmp);
		return false;
	}

	tmp->name = known;
	tmp->priority = priority;
	tmp->specifier = specifier;
	tmp->exported = tmp->changed = false;
	note_op_name(m->pl, tmp->name);

	if (sl_app(m->ops, tmp->name, tmp))
		return true;

	TPL_free(tmp);
	return false;
}

static bool set_op_internal(module *m, const char *name, unsigned specifier, unsigned priority)
{
	prolog_lock_mod(m->pl, m);
	const bool ok = set_op_locked(m, name, specifier, priority);
	m->pl->ops_gen++;						// after it, or another thread could keep the old one as current
	prolog_unlock_mod(m->pl, m);
	return ok;
}

bool set_op(module *m, const char *name, unsigned specifier, unsigned priority)
{
	return set_op_internal(m, name, specifier, priority);
}

// Calls fn for each operator m sees, or only those called name if given,
// in the order a lookup tries them, a name in the same class as one
// already seen being shadowed by it.

static bool visit_ops_table(skiplist *seen, skiplist *table, op_mode mode, bool is_default, const char *name, void (*fn)(void*, const op_table*), void *ctx)
{
	sliter space, *iter = name ? sl_find_key(table, name, &space) : sl_first(table, &space);
	op_table *ptr;

	while (name ? sl_next_key(iter, (void**)&ptr) : sl_next(iter, (void**)&ptr)) {
		if (!ptr->priority || !ptr->specifier || !op_visible(ptr, mode, is_default))
			continue;

		char key[1024];
		snprintf(key, sizeof(key), "%c%s", IS_INFIX(ptr->specifier) ? 'i' : IS_POSTFIX(ptr->specifier) ? 's' : 'p', ptr->name);
		const void *v;

		if (sl_get(seen, key, &v))
			continue;

		char *k = TPL_strdup(key);

		if (!k || !sl_set(seen, k, NULL)) {
			TPL_free(k);
			sl_done(iter);
			return false;
		}

		fn(ctx, ptr);
	}

	sl_done(iter);
	return true;
}

static void seen_free(const void *key, const void *val, const void *p)
{
	TPL_free((void*)key);
}

bool visit_ops(module *m, const char *name, void (*fn)(void*, const op_table*), void *ctx)
{
	skiplist *seen = sl_create((void*)fake_strcmp, (void*)seen_free, NULL);

	if (!seen)
		return false;

	module *user_m = m->pl->user_m;
	bool ok;

	if (!user_m || (m == user_m)) {
		ok = visit_ops_table(seen, m->defops, OPS_ALL, true, name, fn, ctx)
			&& visit_ops_table(seen, m->ops, OPS_ALL, false, name, fn, ctx);
	} else {
		ok = visit_ops_table(seen, m->defops, OPS_CHANGED, true, name, fn, ctx)
			&& visit_ops_table(seen, m->ops, OPS_CHANGED, false, name, fn, ctx)
			&& visit_ops_table(seen, user_m->defops, OPS_CHANGED, true, name, fn, ctx)
			&& visit_ops_table(seen, user_m->ops, OPS_CHANGED, false, name, fn, ctx)
			&& visit_ops_table(seen, m->defops, OPS_DEFAULTS, true, name, fn, ctx);
	}

	sl_destroy(seen);
	return ok;
}

// An op(P,T,Name) in a module's export list: marked, for a module that
// imports this one later, and copied to those that already have, as SWI
// does, overriding even a standard operator there.

void export_op(module *m, const char *name, unsigned specifier)
{
	unsigned priority = 0;

	for (unsigned k = 0; k < 2; k++) {
		sliter space, *iter = sl_find_key(k ? m->defops : m->ops, name, &space);
		op_table *ptr;

		while (sl_next_key(iter, (void**)&ptr)) {
			if (ptr->priority && (IS_INFIX(ptr->specifier) == IS_INFIX(specifier))
				&& (IS_POSTFIX(ptr->specifier) == IS_POSTFIX(specifier))) {
				ptr->exported = true;
				priority = ptr->priority;
			}
		}

		sl_done(iter);
	}

	if (!priority)
		return;

	for (module *tmp = list_front(&m->pl->modules); tmp; tmp = list_next(tmp)) {
		for (unsigned i = 0; (i < tmp->idx_used) && (tmp != m); i++) {
			if (tmp->used[i] == m) {
				set_op_internal(tmp, name, specifier, priority);
				break;
			}
		}
	}
}

// What used exports, into m, which has just imported it.

static void import_ops(module *m, module *used)
{
	for (unsigned k = 0; k < 2; k++) {
		sliter space, *iter = sl_first(k ? used->defops : used->ops, &space);
		op_table *ptr;

		while (sl_next(iter, (void**)&ptr)) {
			if (ptr->exported && ptr->priority)
				set_op_internal(m, ptr->name, ptr->specifier, ptr->priority);
		}

		sl_done(iter);
	}
}

// One class of operator, infix, prefix or postfix, in one module's tables.

enum { OP_CLASS_INFIX, OP_CLASS_PREFIX, OP_CLASS_POSTFIX };

static bool op_in_class(unsigned specifier, int cls)
{
	return cls == OP_CLASS_INFIX ? IS_INFIX(specifier) : cls == OP_CLASS_PREFIX ? IS_PREFIX(specifier) : IS_POSTFIX(specifier);
}

static unsigned search_op_internal(const module *m, const char *name, unsigned *specifier, int cls, op_mode mode)
{
	for (unsigned k = 0; k < 2; k++) {
		sliter space, *iter = sl_find_key(k ? m->ops : m->defops, name, &space);
		const op_table *ptr;

		while (sl_next_key(iter, (void**)&ptr)) {
			if (!ptr->priority || !op_visible(ptr, mode, !k))
				continue;

			if (!op_in_class(ptr->specifier, cls))
				continue;

			if (specifier) *specifier = ptr->specifier;
			unsigned n = ptr->priority;
			sl_done(iter);
			return n;
		}

		sl_done(iter);
	}

	return 0;
}

unsigned search_op(module *m, const char *name, unsigned *specifier, bool prefer_unifix)
{
	if (!any_op_name(m->pl, name)) {
		if (specifier) *specifier = 0;
		return 0;
	}

	// The preferred class across every table before the others, so a prefix
	// op of the module's own, say, doesn't hide the standard infix one. Where
	// an operand is expected a prefix op comes first, and after one an infix
	// then a postfix op, so a name that is both prefix and postfix is read
	// as whichever fits.

	module *user_m = m->pl->user_m;
	bool inherit = user_m && (m != user_m);
	static const int unifix_order[] = { OP_CLASS_PREFIX, OP_CLASS_POSTFIX, OP_CLASS_INFIX };
	static const int infix_order[] = { OP_CLASS_INFIX, OP_CLASS_POSTFIX, OP_CLASS_PREFIX };

	for (unsigned pass = 0; pass < 3; pass++) {
		int cls = prefer_unifix ? unifix_order[pass] : infix_order[pass];
		unsigned priority;

		if (!inherit)
			priority = search_op_internal(m, name, specifier, cls, OPS_ALL);
		else if (!(priority = search_op_internal(m, name, specifier, cls, OPS_CHANGED))
			&& !(user_m->user_ops && (priority = search_op_internal(user_m, name, specifier, cls, OPS_CHANGED))))
			priority = search_op_internal(m, name, specifier, cls, OPS_DEFAULTS);

		if (priority)
			return priority;
	}

	if (specifier)
		*specifier = 0;

	return 0;
}

static unsigned match_op_internal(const module *m, const char *name, unsigned *specifier, unsigned arity, op_mode mode)
{
	const op_table *ptr;
	sliter space, *iter = sl_find_key(m->defops, name, &space);

	while (sl_next_key(iter, (void**)&ptr)) {
		if (!ptr->priority)
			continue;

		if (!op_visible(ptr, mode, true))
			continue;

		if ((arity == 2) && !IS_INFIX(ptr->specifier))
			continue;

		if ((arity == 1) && IS_INFIX(ptr->specifier))
			continue;

		if (specifier) *specifier = ptr->specifier;
		unsigned n = ptr->priority;
		sl_done(iter);
		return n;
	}

	sl_done(iter);
	iter = sl_find_key(m->ops, name, &space);

	while (sl_next_key(iter, (void**)&ptr)) {
		if (!ptr->priority)
			continue;

		if (!op_visible(ptr, mode, false))
			continue;

		if ((arity == 2) && !IS_INFIX(ptr->specifier))
			continue;

		if ((arity == 1) && IS_INFIX(ptr->specifier))
			continue;

		if (specifier) *specifier = ptr->specifier;
		unsigned n = ptr->priority;
		sl_done(iter);
		return n;
	}

	sl_done(iter);
	iter = sl_find_key(m->defops, name, &space);

	while (sl_next_key(iter, (void**)&ptr)) {
		if (!ptr->priority)
			continue;

		if (!op_visible(ptr, mode, true))
			continue;

		if ((arity == 2) && !IS_INFIX(ptr->specifier))
			continue;

		if ((arity == 1) && IS_INFIX(ptr->specifier))
			continue;

		if (specifier) *specifier = ptr->specifier;
		unsigned n = ptr->priority;
		sl_done(iter);
		return n;
	}

	sl_done(iter);
	iter = sl_find_key(m->ops, name, &space);

	while (sl_next_key(iter, (void**)&ptr)) {
		if (!ptr->priority)
			continue;

		if (!op_visible(ptr, mode, false))
			continue;

		if ((arity == 2) && !IS_INFIX(ptr->specifier))
			continue;

		if ((arity == 1) && IS_INFIX(ptr->specifier))
			continue;

		if (specifier) *specifier = ptr->specifier;
		unsigned n = ptr->priority;
		sl_done(iter);
		return n;
	}

	sl_done(iter);
	return 0;
}

unsigned match_op(module *m, const char *name, unsigned *specifier, unsigned arity)
{
	if (!any_op_name(m->pl, name)) {
		if (specifier) *specifier = 0;
		return 0;
	}

	module *user_m = m->pl->user_m;

	if (!user_m || (m == user_m))
		return match_op_internal(m, name, specifier, arity, OPS_ALL);

	unsigned priority = match_op_internal(m, name, specifier, arity, OPS_CHANGED);

	if (!priority && user_m->user_ops)
		priority = match_op_internal(user_m, name, specifier, arity, OPS_CHANGED);

	if (!priority)
		priority = match_op_internal(m, name, specifier, arity, OPS_DEFAULTS);

	if (priority)
		return priority;

	if (specifier)
		*specifier = 0;

	return 0;
}

static unsigned get_op_internal(const module *m, const char *name, unsigned specifier, op_mode mode)
{
	const op_table *ptr;
	sliter space, *iter = sl_find_key(m->defops, name, &space);

	while (sl_next_key(iter, (void**)&ptr)) {
		if (!ptr->priority)
			continue;

		if (!op_visible(ptr, mode, true))
			continue;

		if (specifier != ptr->specifier)
			continue;

		unsigned n = ptr->priority;
		sl_done(iter);
		return n;
	}

	sl_done(iter);
	iter = sl_find_key(m->ops, name, &space);

	while (sl_next_key(iter, (void**)&ptr)) {
		if (!ptr->priority)
			continue;

		if (!op_visible(ptr, mode, false))
			continue;

		if (specifier != ptr->specifier)
			continue;

		unsigned n = ptr->priority;
		sl_done(iter);
		return n;
	}

	sl_done(iter);
	return 0;
}

unsigned get_op(module *m, const char *name, unsigned specifier)
{
	module *user_m = m->pl->user_m;

	if (!user_m || (m == user_m))
		return get_op_internal(m, name, specifier, OPS_ALL);

	unsigned priority = get_op_internal(m, name, specifier, OPS_CHANGED);

	if (!priority && user_m->user_ops)
		priority = get_op_internal(user_m, name, specifier, OPS_CHANGED);

	if (!priority)
		priority = get_op_internal(m, name, specifier, OPS_DEFAULTS);

	if (priority)
		return priority;

	return 0;
}

static bool check_not_multifile(module *m, predicate *pr, rule *r)
{
	if (pr->head
		&& !pr->is_multifile && !pr->is_dynamic
		&& (C_STR(m, &pr->key)[0] != '$')
		) {
		if ((r->filename != pr->head->filename) || pr->is_reload) {
			if (pr->head->filename)
				fprintf(stderr, "Warning: overwriting '%s'/%u\n", C_STR(m, &pr->key), get_arity(&pr->key));

			detach_clauses(pr);			// code from the old file may still be running
			tabling_reloaded(m->pl);
			pr->is_processed = false;
			pr->is_reload = false;
			TPL_free(r);
			return false;
		}
	}

	return true;
}

static void check_goal_expansion(module *m, cell *p1)
{
	cell *h = get_head(p1);

	if (!is_named(h, g_goal_expansion_s))
		return;

	cell *arg1 = h + 1;

	if (is_var(arg1)) {
		m->wild_goal_expansion = true;
		return;
	}

	create_goal_expansion(m, arg1);
}

// Unless a later clause is like it. One taken out counts, as a query that was there before can be on its way to it.

static void check_unique(module *m, rule *r_orig)
{
	cell *head = get_head(r_orig->cl.cells);
	bool matched = false;
	r_orig->cl.is_unique = false;

	for (rule *r = r_orig->next; r; r = r->next) {
		cell *head2 = get_head(r->cl.cells);

		if (!index_cmpkey(head, head2, m, NULL)) {
			matched = true;
			break;
		}
	}

	if (!matched)
		r_orig->cl.is_unique = true;
}

// What process_cell() looks up for a name and arity, kept for the rest of the clause: a big term
// read as data, a list of pairs say, repeats a few, and each was a table search a cell.

typedef struct {
	pl_idx val_off;
	unsigned arity, specifier;
	builtins *bif;
	predicate *match;
	bool valid, op_done, is_op, bif_done, found, evaluable, match_done;
} cell_lookup;

#define CELL_LOOKUPS 16

static void process_cell(module *m, clause *cl, cell *c, bool qualified, bool is_directive, pl_idx *next_var, cell_lookup *lookups)
{
	cell *body = cl->cells;
	unsigned arity = get_arity(c);
	cell_lookup *e = &lookups[(c->val_off + arity) % CELL_LOOKUPS];

	if (!e->valid || (e->val_off != c->val_off) || (e->arity != arity))
		*e = (cell_lookup){ .valid = true, .val_off = c->val_off, .arity = arity };

	if ((arity == 2)
		&& !GET_OP(c)
		&& !is_named(c, g_braces_s)) {
		if (!e->op_done) {
			e->is_op = search_op(m, C_STR(m, c), &e->specifier, false);
			e->op_done = true;
		}

		if (e->is_op && IS_INFIX(e->specifier))
			SET_OP(c, e->specifier);
	}

	if (!e->bif_done) {
		e->bif = get_builtin_term(m, c, &e->found, &e->evaluable);
		e->bif_done = true;
	}

	c->bif_ptr = e->bif;

	if (e->found) {
		if (e->evaluable)
			c->flags |= FLAG_INTERNED_EVALUABLE;
		else
			c->flags |= FLAG_INTERNED_BUILTIN;

		if (!is_named(c, g_call_s))
			return;
	} else {
		c->flags &= ~FLAG_INTERNED_BUILTIN;		// bound before a user definition overrode it

		if (!qualified) {
			if (!e->match_done) {
				e->match = search_predicate(m, c);
				e->match_done = true;
			}

			c->match = e->match;
		}
	}

	if (!is_directive && ((c+c->num_cells) >= (body + cl->cidx-1)))
		c->flags |= FLAG_INTERNED_TAIL_CALL;

	if (!is_compound(c))
		return;

	// next_var only moves forward, so the ground checks over a clause are linear

	pl_idx idx = c - cl->cells;

	if (*next_var <= idx) {
		for (*next_var = idx + 1; (*next_var < cl->cidx) && !is_var(cl->cells + *next_var); (*next_var)++)
			;
	}

	if (*next_var >= (idx + c->num_cells))
		c->flags |= FLAG_INTERNED_GROUND;
}

// Mark a goal that ends the clause. Mirrors the tail of process_cell():
// builtins are left alone.

static void mark_tail_call(cell *c)
{
	if (!is_interned(c) || is_builtin(c) || is_evaluable(c))
		return;

	c->flags |= FLAG_INTERNED_TAIL_CALL;
}

void mark_tail_positions(cell *body)
{
	// One pass over the body's cells. A construct's goals that aren't tails come before those that are, so a tail goal
	// is followed by the next one or by the end of its construct: nothing is recursed, however the constructs nest.

	const cell *end = body + body->num_cells;
	cell *c = body;

	while (c < end) {
		if (!is_interned(c) || !get_arity(c)) {
			mark_tail_call(c);
			c += c->num_cells;
			continue;
		}

		cell *arg1 = c + 1;
		cell *arg2 = arg1 + arg1->num_cells;

		if ((is_named(c, g_conjunction_s) || is_named(c, g_if_then_s) || is_named(c, g_soft_cut_s)
			|| is_named(c, g_colon_s)) && (get_arity(c) == 2)) {
			c = arg2;								// (_ , Tail), (_ -> Tail), _:Tail
			continue;
		}

		if (is_named(c, g_disjunction_s) && (get_arity(c) == 2)) {
			c = arg1;								// (Tail ; Tail)
			continue;
		}

		if (is_named(c, g_if_s) && (get_arity(c) == 3)) {
			c = arg2;								// if(_, Tail, Tail)
			continue;
		}

		// call/N run at run time hands its own mark on to the goal it builds (bif_iso_call_n())

		if (is_named(c, g_call_s)) {
			c->flags |= FLAG_INTERNED_TAIL_CALL;

			if (get_arity(c) == 1) {
				c = arg1;							// call(Tail)
				continue;
			}

			c += c->num_cells;
			continue;
		}

		mark_tail_call(c);
		c += c->num_cells;
	}
}

// Is c a construct whose arguments are all goals, and compiled in place as such?

static bool is_goals_construct(const cell *c)
{
	switch (get_arity(c)) {
	case 1:
		return is_named(c, g_call_s) || is_named(c, g_negation_s) || is_named(c, g_once_s) || is_named(c, g_ignore_s);
	case 2:
		return is_named(c, g_conjunction_s) || is_named(c, g_disjunction_s) || is_named(c, g_if_then_s)
			|| is_named(c, g_soft_cut_s) || is_named(c, g_forall_s);
	case 3:
		return is_named(c, g_if_s);
	default:
		return false;
	}
}

// A goal asserted into another module than it was bound in is found again there. Only goals: a list made at run time leaves
// match unset in its cells. What a library bound to its own is left, as in match_in_view().

static void unbind_goals(const module *m, clause *cl)
{
	cell *c = get_body(cl->cells);

	for (const cell *end = c ? c + c->num_cells : NULL; c < end;) {
		if (is_interned(c) && is_goals_construct(c)) {
			c++;
			continue;
		}

		if (is_interned(c) && !is_builtin(c) && !is_evaluable(c) && (c->val_off != g_dot_s)
			&& c->match && (c->match->m != m) && !c->match->is_builtin && !c->match->is_tbl_worker)
			c->match = NULL;

		c += c->num_cells;
	}
}

// The tail calls process_cell() and mark_tail_positions() mark, for a clause entering the database with its marks
// cleared: asserted, it is not processed again unless it has text goals. The cells that reach the clause's end are
// the body and each last argument down from it.

static void mark_tail_cells(clause *cl)
{
	cell *body = get_body(cl->cells);

	if (!body)
		return;

	for (cell *c = body; is_interned(c); ) {
		if ((!is_builtin(c) && !is_evaluable(c)) || is_named(c, g_call_s))
			c->flags |= FLAG_INTERNED_TAIL_CALL;

		unsigned arity = get_arity(c);

		if (!arity)
			break;

		for (c++; --arity; )
			c += c->num_cells;
	}

	mark_tail_positions(body);
}

void process_clause(module *m, clause *cl)
{
	cl->is_unique = false;
	cell *c = cl->cells;

	if (is_interned(c) && (c->val_off == g_sys_record_key_s))
		return;

	bool is_directive = is_check_directive(c);
	pl_idx qualified_end = 0;
	pl_idx next_var = 0;	// first var after the cell last checked for groundness
	cell_lookup lookups[CELL_LOOKUPS] = {0};

	for (pl_idx i = 0; i < cl->cidx; i++, c++) {
		if (!is_interned(c))
			continue;

		// What is inside M:Goal is M's to find, however deep, as in m:(foo, bar) or m:retract(foo(X)), unless M is this module

		if (is_named(c, g_colon_s) && ((i + c->num_cells) > qualified_end)) {
			process_cell(m, cl, c, false, is_directive, &next_var, lookups);
			const cell *cm = c + 1;

			if (is_table_goal(m, c))
				qualified_end = i + 3;			// up to start_tabling itself, which is library(tabling)'s: the worker is m's
			else if ((get_arity(c) != 2) || !is_interned(cm) || get_arity(cm) || (cm->val_off != m->name_idx))
				qualified_end = i + c->num_cells;
		} else
			process_cell(m, cl, c, i < qualified_end, is_directive, &next_var, lookups);
	}

	if (!is_directive) {
		cell *body = get_body(cl->cells);

		if (body)
			mark_tail_positions(body);
	}
}

static void process_predicate(predicate *pr)
{
	if (pr->is_processed)
		return;

	prolog_lock_mod(pr->m->pl, pr->m);		// another thread could free a clause under the walk
	pr->is_processed = true;

	for (rule *r = pr->head; r; r = r->next) {
		process_clause(pr->m, &r->cl);
	}

	// A deferred index counts as indexed: check_unique() below is quadratic, and the
	// predicates that want an index are exactly the ones big enough for that to hurt. Bodies compile all the same.

	const bool indexed = pr->idx1 || pr->needs_index;

	for (rule *r = pr->head; r; r = r->next) {
		if (!indexed) {
			check_unique(pr->m, r);
			pr->has_unique |= r->cl.is_unique;
		}

		cell *body = get_body(r->cl.cells);

		if (body)
			compile_clause(pr, &r->cl, body);
	}

	prolog_unlock_mod(pr->m->pl, pr->m);
}

void process_module(module *m)
{
	for (predicate *pr = list_front(&m->predicates);
		pr; pr = list_next(pr)) {
		process_predicate(pr);
	}
}

bool module_dump_term(module* m, cell *p1)
{
	cell *tmp = p1;

	for (unsigned i = 0; i <p1->num_cells; i++, tmp++) {
		printf("[%02u] tag=%10s, num_cells=%u, arity=%u",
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
			printf(", %lld", (long long)tmp->val_int);

		if (tmp->tag == TAG_INTERNED)
			printf(", '%s'", C_STR(q, tmp));

		if (is_var(tmp))
			printf(", temp=%d, anon=%d", is_temporary(tmp), is_anon(tmp));

		if (is_ref(tmp))
			printf(", slot=%u, ctx=%u", tmp->var_num, tmp->val_ctx);
		else if (is_var(tmp))
			printf(", slot=%u, %s", tmp->var_num, C_STR(q, tmp));

		printf("\n");
	}

	return true;
}

// Whether a retracted copy of this clause could be freed without waiting for the query to end.
// Two things can reach a clause that nothing is iterating: a variable bound into its cells, and
// code running out of them. A head argument that is a compound can be bound to by matching, and
// the binding outlives the call - so every argument has to be atomic, and then nothing can point
// in. (retract/1 matches a copy of such a clause, so one no call has matched, as is_touch_tracked
// can show, qualifies too.)
// A body means both a cell range to run and a compiled block (cl->alt) whose length is not
// recorded, so only a fact qualifies; what remains to check is whether any live instruction
// pointer is inside it, which purge_reclaimed() does.

static bool clause_is_purgeable(cell *cells)
{
	if (get_logical_body(cells))
		return false;

	const cell *head = cells;
	const unsigned n = head->num_cells;

	for (unsigned i = 1; i <= n; i++) {
		const cell *c = head + i;

		if (is_compound(c) || is_managed(c) || is_var(c))
			return false;
	}

	return true;
}

pl_thread_local bool g_assert_oom;

// Intern each goal named by a text atom as the clause enters the database, as a head is: process_clause() marks only
// interned goals, and an unmarked last goal loses last-call optimisation. Arguments are data. True if any goal was.

static inline bool is_body_construct(const cell *c)
{
	if (!is_interned(c))
		return false;

	const unsigned arity = get_arity(c);

	if (arity == 2)
		return (is_named(c, g_conjunction_s)) || is_named(c, g_disjunction_s) || is_named(c, g_if_then_s)
			|| is_named(c, g_soft_cut_s) || is_named(c, g_colon_s);

	return (arity == 3) && is_named(c, g_if_s);
}

static bool intern_body_goals(module *m, cell *body)
{
	// One pass over the body's cells, a construct's goals following it, so nothing is recursed however they nest

	const cell *end = body + body->num_cells;
	bool any = false;

	for (cell *c = body; c < end;) {
		if (is_cstring(c) && !is_string(c)) {
			any |= convert_owned_to_literal(m, c);		// left as text, a call of it will
			c += c->num_cells;
		} else if (is_body_construct(c))
			c = is_named(c, g_colon_s) ? c + 1 + c[1].num_cells : c + 1;	// M:Goal's M is no goal
		else
			c += c->num_cells;
	}

	return any;
}

static pl_thread_local const char *g_moved;		// the file of the clause put_copy() is adding, still its own

// What m asserts is of the file being read into it, if consulted, though it may be M:Clause, else into where it goes

static const char *clause_filename(const module *m, const module *lm, bool consulting)
{
	return g_moved ? g_moved : load_filename(consulting ? m : lm);
}

// The file of m that has this very name, as another module's record of the file has its own

static loaded_file *file_named(const module *m, const char *filename)
{
	loaded_file *file = m->loaded_files;

	while (file && (file->filename != filename))
		file = file->next;

	return file;
}

static int cmp_others(const void *p1, const void *p2)
{
	const predicate *pr1 = *(predicate*const*)p1, *pr2 = *(predicate*const*)p2;
	const uintptr_t m1 = (uintptr_t)pr1->m, m2 = (uintptr_t)pr2->m;

	if (m1 != m2)
		return m1 < m2 ? -1 : 1;

	return (uintptr_t)pr1 < (uintptr_t)pr2 ? -1 : (uintptr_t)pr1 > (uintptr_t)pr2;
}

// Each once, those of a module together

static void sort_others(loaded_file *file)
{
	unsigned num = 0;

	if (file->num_others)
		qsort(file->others, file->num_others, sizeof(predicate*), cmp_others);

	for (unsigned i = 0; i < file->num_others; i++) {
		if (!i || (file->others[i] != file->others[num-1]))
			file->others[num++] = file->others[i];
	}

	file->num_others = num;
}

// The file a consulted clause is from is to find it when unloaded, if the predicate isn't its own in its own module

static void note_clause(module *m, predicate *pr, const rule *r)
{
	const rule *near = r->prev ? r->prev : r->next;

	if ((!g_moved && (pr->m == m) && (pr->filename == r->filename)) || pr->is_thread_local
		|| (near && (near->filename == r->filename)))
		return;

	prolog *pl = m->pl;
	module *of = m;
	loaded_file *file = file_named(m, r->filename);

	for (module *m2 = list_front(&pl->modules); m2 && !file; m2 = list_next(m2))
		file = file_named(of = m2, r->filename);

	if (!file || ((pr->m == of) && (pr->filename == r->filename)))
		return;

	acquire_lock(&pl->load_guard);

	if (file->num_others == file->max_others) {
		sort_others(file);

		if (file->num_others >= (file->max_others / 2)) {
			const unsigned max = file->max_others ? file->max_others * 2 : 4;
			predicate **others = TPL_realloc(file->others, sizeof(predicate*) * max);

			if (others) {
				file->others = others;
				file->max_others = max;
			}
		}
	}

	if (file->num_others < file->max_others)
		file->others[file->num_others++] = pr;
	else
		file->is_scan_needed = true;

	release_lock(&pl->load_guard);
}

typedef struct {
	cell *cells;
	rule *room;								// for put_copy(), which comes too late to run out of memory
	const char *filename;
	unsigned num_vars, line_num_start, line_num_end;
	bool is_after;
} clause_copy;

static pl_thread_local clause_copy *g_moving;	// the one put_copy() is adding, whose room assert_begin() is to use

static size_t rule_size(unsigned num_cells)
{
	return sizeof(rule) + (sizeof(cell) * (num_cells + 1));
}

static void free_copy(clause_copy *c)
{
	unshare_cells(c->cells, c->cells->num_cells);
	TPL_free(c->cells);
	TPL_free(c->room);
}

// False if out of memory

static bool copy_clause(clause_copy *c, const rule *r)
{
	const pl_idx num_cells = r->cl.cells->num_cells;
	cell *p1 = TPL_malloc(sizeof(cell) * num_cells);
	rule *room = TPL_calloc(1, rule_size(num_cells));

	if (!p1 || !room) {
		TPL_free(p1);
		TPL_free(room);
		return false;
	}

	dup_cells(p1, r->cl.cells, num_cells);

	*c = (clause_copy){
		.cells = p1, .room = room, .filename = r->filename, .num_vars = r->cl.num_vars,
		.line_num_start = r->line_num_start, .line_num_end = r->line_num_end, .is_after = r->cl.is_after
	};

	return true;
}

// A copy of each clause of pr that is wanted, which are put back once all there are have been copied. False, with none
// kept, if out of memory.

typedef struct {
	clause_copy *v;
	unsigned num, max;
} clause_copies;

static bool add_copy(clause_copies *cc, const rule *r)
{
	if (cc->num == cc->max) {
		const unsigned max = cc->max ? cc->max * 2 : 16;
		clause_copy *v = TPL_realloc(cc->v, sizeof(clause_copy) * max);

		if (v) {
			cc->v = v;
			cc->max = max;
		}
	}

	if ((cc->num < cc->max) && copy_clause(&cc->v[cc->num], r)) {
		cc->num++;
		return true;
	}

	for (unsigned i = 0; i < cc->num; i++)
		free_copy(&cc->v[i]);

	TPL_free(cc->v);
	*cc = (clause_copies){0};
	return false;
}

// It goes at the end of pr, which is in the module the clause was in but can be of another name. False if it couldn't.

static bool put_copy(clause_copy *c, predicate *pr, bool consulting)
{
	const pl_idx num_cells = c->cells->num_cells;
	cell *h = get_head(c->cells);
	h->val_off = pr->key.val_off;
	h->match = NULL;
	const char *save_moved = g_moved;
	clause_copy *save_moving = g_moving;
	g_moved = c->filename;
	g_moving = c;
	rule *r = clause_to_db(pr->m, pr->m, c->num_vars, c->cells, consulting, false);
	TPL_free(c->room);
	g_moved = save_moved;
	g_moving = save_moving;

	if (r) {
		r->line_num_start = c->line_num_start;
		r->line_num_end = c->line_num_end;
		r->cl.is_after = c->is_after;
	} else
		unshare_cells(c->cells, num_cells);

	TPL_free(c->cells);
	return r != NULL;
}

// Every clause out of pr, which is still declared what it was

static void detach_all(predicate *pr)
{
	cell *meta_args = pr->meta_args;
	const bool is_meta_predicate = pr->is_meta_predicate;
	pr->meta_args = NULL;
	detach_clauses(pr);
	pr->meta_args = meta_args;
	pr->is_meta_predicate = is_meta_predicate;
}

// A predicate that is now tabled or no longer: its clauses are put in its worker, or its worker's in it, their own files'
// still. With process they are of a module that isn't being loaded, which would do it. False if out of memory, and they
// stay where they are.

static bool move_clauses(predicate *from, predicate *to, bool process)
{
	module *m = from->m;
	clause_copies cc = {0};

	for (const rule *r = from->head; r; r = r->next) {
		if (!r->dbgen_retracted && !table_goal(m, get_body((cell*)r->cl.cells)) && !add_copy(&cc, r))
			return false;
	}

	if (!to->head)
		to->filename = from->filename;

	if (from->is_multifile)
		set_multifile_in_db(m, C_STR(m, &to->key), get_arity(&to->key));

	if (from->is_dynamic)
		set_dynamic_in_db(m, C_STR(m, &to->key), get_arity(&to->key));

	for (unsigned i = 0; i < cc.num; i++)
		put_copy(&cc.v[i], to, true);

	TPL_free(cc.v);

	if (from->is_dynamic) {
		for (rule *r = from->head; r; r = r->next)
			retract_from_db(r);
	} else
		detach_all(from);

	if (!cc.num)
		return true;

	to->is_processed = false;

	if (process) {
		process_predicate(to);
		to->is_processed = false;
	}

	return true;
}

// lm is the module the clause goes in, see lock_clause_module()

static rule *assert_begin(module *m, module *lm, unsigned num_vars, cell *p1, bool consulting, const char *filename)
{
	bool is_dirty = false;
	const module *from_m = m;
	cell *c = p1;
	g_assert_oom = false;

	if (!is_check_directive(c)) {
		c = get_head(p1);

		if (is_named(c, g_neck_s) && (get_arity(c) == 1)) {
			if (consulting)
				fprintf(stderr, "Error: permission error modifying %s:(%s)/%u\n", m->name, C_STR(m, c), get_arity(c));

			return NULL;
		}

		// Remove module from head if present...

		if (is_named(p1, g_neck_s) && is_named(c, g_colon_s) && (get_arity(c) == 2) && is_atom(FIRST_ARG(c))) {
			module *save_m = m;
			m = lm;

			// The module name is overwritten here, so let go of the string it may hold
			unshare_cell(FIRST_ARG(c));

			cell *head = p1 + 3;
			pl_idx head_num_cells = head->num_cells;
			cell *body = head + head_num_cells;
			move_cells(p1+1, head, head_num_cells);
			cell *new_body = p1 + 1 + head_num_cells;

			if (table_goal(m, body)) {			// of no module but library(tabling)'s, and to be seen as its wrapper's
				move_cells(new_body, body, body->num_cells);
				p1->num_cells -= 2;
				p1[p1->num_cells].tag = p1[p1->num_cells+1].tag = TAG_EMPTY;		// moved, so not the reader's to release
			} else {
				make_instr(new_body, g_colon_s, bif_iso_qualify_2, 2, 1+body->num_cells);
				SET_OP(new_body, OP_XFY);
				make_atom(new_body+1, save_m->name_idx);
			}

			is_dirty = true;
			//module_dump_term(save_m, p1);
			c = get_head(p1);

			if (!is_callable(c) || is_iso_list(c)) {
				if (consulting)
					fprintf(stderr, "Error: not callable %s:(%s)/%u\n", m->name, C_STR(m, c), get_arity(c));

				return NULL;
			}

		} else if (is_named(c, g_colon_s) && (get_arity(c) == 2) && is_atom(FIRST_ARG(c))) {
			m = lm;

			if (!is_callable(p1+2) || is_iso_list(p1+2)) {
				if (consulting)
					fprintf(stderr, "Error: not callable %s:(%s)/%u\n", m->name, C_STR(m, c), get_arity(c));

				return NULL;
			}

			unshare_cell(FIRST_ARG(c));
			move_cells(p1, p1+2, p1->num_cells-2);
			c = get_head(p1);
		}
	}

	if (!c || !m)
		return NULL;

	if (is_cstring(c) && !convert_owned_to_literal(m, c)) {
		g_assert_oom = true;
		return NULL;
	}

	// A text goal never had what process_clause() looks up, so such a clause is processed again once it is in

	cell *body = get_body(p1);
	bool reprocess = body && intern_body_goals(m, body) && !consulting;

	predicate *pr = find_predicate(m, c);

	if (pr && pr->is_thread_local && !(pr = thread_local_shadow(pr))) {
		g_assert_oom = true;
		return NULL;
	}

	if (pr && !consulting && !pr->is_dynamic)
		return NULL;

	check_goal_expansion(m, c);

	if (pr) {
		if (!drop_import(pr)) {
			g_assert_oom = true;
			return NULL;
		}
	} else {
		bool created = false;
		pr = consulting ? create_predicate(m, c, &created) : create_dynamic_predicate(m, c, &created);

		if (!pr && consulting && !g_assert_oom)
			fprintf(stderr, "Error: permission error modifying %s:(%s)/%u\n", m->name, C_STR(m, c), get_arity(c));

		check_error(pr);

		if (created) {
			if (is_check_directive(p1))
				pr->is_check_directive = true;

			clear_property(m, C_STR(m, c), get_arity(c));

			if (!consulting) {
				push_property(m, C_STR(m, c), get_arity(c), "dynamic");
				pr->is_dynamic = true;
			} else {
				if (m->prebuilt)
					push_property(m, C_STR(m, c), get_arity(c), "built_in");

				push_property(m, C_STR(m, c), get_arity(c), "static");
				pr->is_static_noted = true;
			}

			if (consulting && m->make_public) {
				push_property(m, C_STR(m, c), get_arity(c), "public");
				pr->is_public = true;
			}
		}
	}

	if (is_dirty)
		pr->is_dirty = true;

	// A table's wrapper takes the place of the one before, as when :- table gives it an option it didn't have, and the
	// clauses there already become its worker's

	cell *wrapper = (cell*)table_goal(m, body);

	if (wrapper) {
		cell *worker = wrapper + 1 + wrapper[1].num_cells;

		if (is_cstring(worker) && !convert_owned_to_literal(m, worker)) {
			g_assert_oom = true;
			return NULL;
		}
	}

	if (wrapper && pr->head) {
		predicate *w = need_predicate(m, wrapper + 1 + wrapper[1].num_cells);

		if (!w || !move_clauses(pr, w, m != from_m)) {
			g_assert_oom = true;
			return NULL;
		}
	}

	// The file a static predicate's first clause is from is its own, not one that only declared it or named it a table

	if (consulting && !pr->head && !pr->is_dynamic && !pr->is_multifile)
		pr->filename = filename;

	// Consulted clauses for a non-ISO builtin take it over, as in SWI and Scryer, but not in library code

	if (consulting && !pr->head && !pr->is_bif_override
		&& !m->prebuilt && m->pl->user_m && !m->pl->user_m->prebuilt && !g_library_loads) {
		bool found, evaluable;
		get_builtin_by_atom(m->pl, pr->key.val_off, get_arity(&pr->key), &found, &evaluable);

		if (found && !evaluable) {
			fprintf(stderr, "Warning: overwriting '%s'/%u\n", C_STR(m, &pr->key), get_arity(&pr->key));
			pr->is_bif_override = m->bif_overrides = true;
		}
	}

	// Declared before its first clause, or kept through a reconsult, it was never noted static.

	if (consulting && !pr->is_dynamic && !pr->is_static_noted && (C_STR(m, &pr->key)[0] != '$')) {
		pr->is_static_noted = true;			// first: push_property() consults a clause too
		char name[1024];
		snprintf(name, sizeof(name), "%s", C_STR(m, &pr->key));
		push_property(m, name, get_arity(&pr->key), "static");
	}

	if (m->prebuilt)
		pr->is_builtin = true;

	if (num_vars > pr->max_vars)
		pr->max_vars = num_vars;

	rule *r;

	if (g_moving && (g_moving->cells == p1)) {		// not one for push_property() on the way
		r = g_moving->room;
		g_moving->room = NULL;
	} else
		r = TPL_calloc(1, rule_size(p1->num_cells));

	if (!r) {
		g_assert_oom = true;
		return NULL;
	}

	copy_cells(r->cl.cells, p1, p1->num_cells);
	r->cl.cells[p1->num_cells] = (cell){0};
	r->cl.cells[p1->num_cells].tag = TAG_END;
	r->cl.cells[p1->num_cells].owner = r;
	r->cl.num_vars = num_vars;
	reset_clause_marks(&r->cl);
	unbind_goals(m, &r->cl);
	mark_tail_cells(&r->cl);
	mark_clause_cuts(&r->cl);
	r->cl.is_fact = !get_logical_body(r->cl.cells);
	head_signatures(pr, get_head(r->cl.cells), r->cl.arg_sig);
	r->cl.is_purgeable = clause_is_purgeable(r->cl.cells);
	r->cl.is_touch_tracked = pr->is_dynamic;
	r->cl.num_allocated_cells = p1->num_cells;
	r->cl.cidx = p1->num_cells+1;
	r->dbgen_created = ++m->pl->dbgen;
	pr->last_modified = r->dbgen_created;	// incremental tabling (item 3)
	r->filename = filename;
	r->owner = pr;

	if (wrapper)
		set_tabled_in_db(pr, r->cl.cells + (wrapper - p1));

	if (reprocess || wrapper)
		process_clause(m, &r->cl);

	// Compiled now, as consult compiles later: run off the heap, a then-branch loop past a cut kept a frame a turn.

	cell *body_cells = get_body(r->cl.cells);

	if (!consulting && body_cells)
		compile_clause(pr, &r->cl, body_cells);

	return r;
}

// A cheap summary of a head's first argument, for throwing out a clause without unifying it.
// Zero means "could be anything" - an unbound argument, or a kind not summarised here - and
// always matches, so a clause whose summary was never computed is simply always tried.
//
// Equal arguments must always give equal summaries, or a clause that could match would be
// skipped. The reverse does not matter: two different arguments sharing a summary only costs
// a unification that was going to fail. Strings are left at zero because an interned atom and
// a cstring holding the same text unify.

uint64_t cell_signature(const cell *a)
{
	if (is_interned(a))
		return ((uint64_t)get_arity(a) << 48) | ((uint64_t)a->val_off << 2) | 1;

	if (is_smallint(a))
		return ((uint64_t)a->val_int << 2) | 2;

	return 0;
}

void head_signatures(const predicate *pr, const cell *head, uint64_t *sig)
{
	const uint32_t arity = get_arity(head);

	if (pr->sig_custom) {
		for (unsigned i = 0; i < 3; i++)
			sig[i] = pr->sig_args[i] < arity ? cell_signature(get_nth_arg((cell*)head, pr->sig_args[i])) : 0;

		return;
	}

	const cell *a = head + 1;

	for (unsigned i = 0; i < 3; i++) {
		if (i >= arity) {
			sig[i] = 0;
			continue;
		}

		sig[i] = cell_signature(a);
		a += a->num_cells;
	}
}

#define SIG_SCAN_ARGS 16				// arguments considered
#define SIG_SAMPLE 256					// clauses looked at
#define SIG_DISTINCT 32					// distinct summaries counted per argument

// At a predicate's first call, summarise the three head arguments that best tell its clauses apart; fixed from then on.
// Dynamic predicates, and any first called once threads exist, keep the first three: rewriting summaries would race.

void choose_sig_args(predicate *pr, bool mt)
{
	pr->sig_chosen = true;
	const unsigned arity = get_arity(&pr->key);

	if ((arity <= 3) || pr->is_dynamic || mt)
		return;

	const unsigned num_args = arity < SIG_SCAN_ARGS ? arity : SIG_SCAN_ARGS;
	unsigned score[SIG_SCAN_ARGS] = {0};

	for (unsigned n = 0; n < num_args; n++) {
		uint64_t seen[SIG_DISTINCT];
		unsigned num_seen = 0, sampled = 0;

		for (rule *r = pr->head; r && (sampled < SIG_SAMPLE) && (num_seen < SIG_DISTINCT); r = r->next, sampled++) {
			const uint64_t s = cell_signature(get_nth_arg(get_head(r->cl.cells), n));

			if (!s)
				continue;

			unsigned j = 0;

			while ((j < num_seen) && (seen[j] != s))
				j++;

			if (j == num_seen)
				seen[num_seen++] = s;
		}

		score[n] = num_seen;
	}

	// The three highest scores, the lower argument winning a tie, then back into argument order.

	bool taken[SIG_SCAN_ARGS] = {0};
	unsigned best[3];

	for (unsigned i = 0; i < 3; i++) {
		unsigned b = num_args;

		for (unsigned n = 0; n < num_args; n++) {
			if (!taken[n] && ((b == num_args) || (score[n] > score[b])))
				b = n;
		}

		taken[b] = true;
		best[i] = b;
	}

	unsigned k = 0;

	for (unsigned n = 0; n < num_args; n++) {
		if (taken[n])
			best[k++] = n;
	}

	if ((best[0] == 0) && (best[1] == 1) && (best[2] == 2))
		return;

	for (unsigned i = 0; i < 3; i++)
		pr->sig_args[i] = best[i];

	pr->sig_custom = true;

	for (rule *r = pr->head; r; r = r->next)
		head_signatures(pr, get_head(r->cl.cells), r->cl.arg_sig);
}

// Recompute the indexed-argument variable flags from the live clause chain.
// assert_commit() only ever sets them, so retracting the last var-headed
// clause would otherwise leave the predicate permanently barred from its
// own index. Call after clauses have been delinked, never while a query
// holds the predicate.

void recheck_var_in_indexed_args(predicate *pr)
{
	pr->is_var_in_head = false;
	pr->is_var_in_first_arg = false;
	pr->is_open_first_arg = false;
	pr->is_var_in_idx2_arg = false;

	for (rule *r = pr->head; r; r = r->next) {
		if (r->dbgen_retracted || r->cl.is_deleted)
			continue;

		cell *c = get_head(r->cl.cells);
		bool ground = !is_var(c) && (!is_compound(c) || is_ground(c));

		if (!ground)
			pr->is_var_in_head = true;

		if (!get_arity(c))
			return;

		cell *arg1 = FIRST_ARG(c);

		if (is_var(arg1))
			pr->is_var_in_first_arg = true;
		else if (key_unorderable(arg1))
			pr->is_open_first_arg = true;

		if (pr->idx2 && key_unorderable(get_nth_arg(c, pr->idx2_arg)))
			pr->is_var_in_idx2_arg = true;

		if (pr->is_var_in_head && pr->is_var_in_first_arg && pr->is_open_first_arg && pr->is_var_in_idx2_arg)
			return;
	}
}

// Build the index a predicate has been flagged as wanting, from the clauses it has now. Called
// from the first lookup that would use it, so a load that asserts and never queries pays nothing,
// and one pass over the chain replaces clause-by-clause maintenance.
//
// Readers that are already walking the chain must see either no index or a complete one, so
// nothing is published until it is fully built. Callers hold the module lock.

int g_no_jit_index = 0;

// Drop a predicate's indexes. Rules keep their links, since a reader parked on one may still walk
// on, but are no longer on any index's chains; a later build links them afresh.

void index_free(predicate *pr)
{
	for (rule *r = pr->head; r; r = r->next)
		r->cl.is_indexed = false;

	sl_destroy(pr->idx2);
	sl_destroy(pr->idx1);
	sl_destroy(pr->ovf1);
	sl_destroy(pr->ovf2);
	sl_destroy(pr->idx3);
	sl_destroy(pr->idx3_old);
	pr->idx1 = pr->idx2 = pr->idx3 = pr->idx3_old = pr->ovf1 = pr->ovf2 = NULL;
}

void build_predicate_index(predicate *pr)
{
	module *m = pr->m;

	if (pr->idx1 || pr->is_noindex) {
		pr->needs_index = false;
		return;
	}

	// Indexing is an optimisation, so a failure here leaves the
	// predicate unindexed rather than killing the process.

	skiplist *idx1 = sl_create(index_cmpkey, keyhead_del, m), *ovf1 = sl_create(index_cmpkey, NULL, m);

	if (!idx1 || !ovf1) {
		sl_destroy(idx1);
		sl_destroy(ovf1);
		return;
	}

	skiplist *idx2 = NULL, *ovf2 = NULL;
	unsigned idx2_arg = 0;

	// Pick the first later argument with no variable-headed clauses.
	// A variable key cannot be ordered in the skiplist, so an index on
	// that argument would force every lookup back to the clause walk.
	for (unsigned n = 1; n < get_arity(&pr->key); n++) {
		bool has_var = false;

		for (rule *cl2 = pr->head; cl2; cl2 = cl2->next) {
			if (!cl2->dbgen_retracted && key_unorderable(get_nth_arg(get_head(cl2->cl.cells), n))) {
				has_var = true;
				break;
			}
		}

		if (!has_var) {
			idx2 = sl_create(index_cmpkey, keyhead_del, m);
			ovf2 = sl_create(index_cmpkey, NULL, m);

			// The secondary index is optional; without it lookups
			// just fall back to idx1.

			if (!idx2 || !ovf2) {
				sl_destroy(idx2);
				sl_destroy(ovf2);
				idx2 = ovf2 = NULL;
			} else
				idx2_arg = n;

			break;
		}
	}

	// Everything but idx1 can go in place now: readers test idx1, published last.

	pr->idx2_arg = idx2_arg;
	pr->idx2 = idx2;
	pr->ovf1 = ovf1;
	pr->ovf2 = ovf2;

	bool var_in_head = false, var_in_first_arg = false, open_first_arg = false;

	for (rule *cl2 = pr->head; cl2; cl2 = cl2->next) {
		if (cl2->dbgen_retracted)
			continue;

		cell *c = get_head(cl2->cl.cells);
		bool ground = !is_var(c) && (!is_compound(c) || is_ground(c));

		if (!ground)
			var_in_head = true;

		if (get_arity(c) && is_var(FIRST_ARG(c)))
			var_in_first_arg = true;
		else if (get_arity(c) && key_unorderable(FIRST_ARG(c)))
			open_first_arg = true;

		// An index missing a clause would lose answers, so a failure leaves none at all.

		if (!index_link_rule(pr, idx1, cl2, true)) {
			sl_destroy(idx1);
			index_free(pr);
			pr->idx2_arg = 0;
			return;
		}
	}

	pr->is_var_in_head = var_in_head;
	pr->is_var_in_first_arg = var_in_first_arg;
	pr->is_open_first_arg = open_first_arg;
	pr->is_var_in_idx2_arg = false;		// idx2_arg was picked to have none

	pl_publish_barrier();				// idx1 is the gate readers test, so it goes last

	pr->idx1 = idx1;
	pr->needs_index = false;
}

static void drop_composite_index(predicate *pr)
{
	if (pr->refcnt)
		pr->idx3_old = pr->idx3;	// a reader inside may be iterating it
	else
		sl_destroy(pr->idx3);

	pr->idx3 = NULL;
	pr->no_idx3 = true;
}

// False if there was no memory to index r, which is then for not_committed()

static bool assert_commit(module *m, rule *r, predicate *pr, bool append)
{
	if (pr->db_id)
		r->db_id = append ? pr->db_id : -pr->db_id;

	pr->db_id++;
	pr->cnt++;

	if (get_body(r->cl.cells))
		pr->has_rules = true;

	// Note: indexing here refers to the dynamic index...

	if (pr->is_noindex)
		return true;

	if (!pr->idx1) {
		// Rules wait longer, as wanting an index stops process_predicate() compiling their bodies.

		const unsigned INDEX_THRESHOLD = pr->has_rules ? 500 : 50;

		if (pr->cnt < INDEX_THRESHOLD) {
			pr->needs_index = false;	// facts may have asked for one before a rule came
			return true;
		}

		// Past the threshold this predicate wants an index, but building it here charges
		// every assert for one nobody may ever look up. find_key() builds it on demand,
		// unless --nojitindex asks for the old eager behaviour.

		pr->needs_index = true;

		if (g_no_jit_index)
			build_predicate_index(pr);

		return true;
	}

	cell *c = get_head(r->cl.cells);
	cell *arg1 = get_arity(c) ? FIRST_ARG(c) : NULL;
	cell *k1 = arg1 ? arg1 : c;
	bool ground = !is_var(c) && (!is_compound(c) || is_ground(c));

	if (!ground)
		pr->is_var_in_head = true;

	if (arg1 && is_var(arg1))
		pr->is_var_in_first_arg = true;
	else if (arg1 && key_unorderable(arg1))
		pr->is_open_first_arg = true;

	if (pr->idx2 && key_unorderable(get_nth_arg(c, pr->idx2_arg)))
		pr->is_var_in_idx2_arg = true;

	// A variable in either key argument cannot be ordered, so the composite index goes and
	// does not come back: the shape it answers no longer holds for this predicate.

	if (pr->idx3 && (key_unorderable(k1) || (pr->idx2_arg && key_unorderable(get_nth_arg(c, pr->idx2_arg)))))
		drop_composite_index(pr);

	if (!index_link_rule(pr, pr->idx1, r, append))
		return false;

	if (pr->idx3 && !(append ? sl_app(pr->idx3, c, r) : sl_set(pr->idx3, c, r)))
		drop_composite_index(pr);		// it can be done without

	return true;
}

// A clause there was no memory to index: retracted, as a reader may be on it, its cells its own and the caller's still to free

static rule *not_committed(rule *r)
{
	share_cells(r->cl.cells, r->cl.cidx);
	retract_from_db(r);
	g_assert_oom = true;
	return NULL;
}

// The module atom c names, made if there is none, locked. NULL if out of memory.

module *lock_module(module *m, const cell *c)
{
	for (;;) {
		module *lm = module_need_of(m->pl, c);

		if (!lm || (lm == m->pl->gone_m)) {
			g_assert_oom = !lm;
			return NULL;
		}

		prolog_lock_mod(m->pl, lm);

		// It could have been destroyed before we had its lock. The name is read again, as the atom table can have moved.

		if (!lm->is_destroyed && (!strcmp(lm->name, C_STR(m, c)) || (find_module_of(m->pl, c) == lm)))
			return lm;

		prolog_unlock_mod(m->pl, lm);
	}
}

// The id of m, just found by the name c. It could have been destroyed since, and even made again, so the name is read
// after the id: module_create() gives it one before it is no longer destroyed.

uint32_t named_module_id(prolog *pl, const module *m, const cell *c)
{
	const uint32_t id = m->id;
	pl_publish_barrier();
	bool same = !m->is_destroyed;

	if (same)
		same = is_interned(c) ? c->val_off == m->name_idx : find_module_of(pl, c) == m;

	return same ? id : pl->gone_m->id;
}

// The module q runs in, locked for a change to it, or NULL if it was destroyed

module *lock_running_module(query *q)
{
	module *m = q->st.m;
	prolog_lock_mod(q->pl, m);

	if (!is_module_gone(m, q->st.mid))
		return m;

	prolog_unlock_mod(q->pl, m);
	running_module(q);
	g_assert_oom = false;
	return NULL;
}

bool throw_module_gone(query *q)
{
	cell tmp;
	make_atom(&tmp, q->pl->gone_m->name_idx);
	return throw_error(q, &tmp, q->st.cur_ctx, "existence_error", "module");
}

// What loading or importing into m, whose id was mid, came to: it can have been destroyed as the other was read. Memory
// ran out if failures isn't the alloc_failures() there are.

bool loaded_into(query *q, const module *m, uint32_t mid, unsigned failures, bool ok)
{
	if (alloc_failures() != failures)
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

	return is_module_gone(m, mid) ? throw_module_gone(q) : ok;
}

// As what c names gave no module

bool throw_not_loaded(query *q, cell *c, pl_ctx c_ctx, unsigned failures)
{
	if (alloc_failures() != failures)
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

	return throw_error(q, c, c_ctx, "existence_error", "source_sink");
}

// As lock_module() or lock_running_module() came back with NULL

bool throw_no_module(query *q)
{
	return g_assert_oom ? throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory") : throw_module_gone(q);
}

// The module clause p1 goes in, locked: its head's M: if it has one, made if there is none, as in SWI, else m. NULL if
// out of memory, or if m's id is no longer mid, as it was destroyed. The caller holds the lock while it uses the clause,
// which another thread could retract and free.

module *lock_clause_module(module *m, uint32_t mid, cell *p1)
{
	const cell *c = is_check_directive(p1) ? NULL : get_head(p1);

	if (c && is_named(c, g_colon_s) && (get_arity(c) == 2) && is_atom(FIRST_ARG(c)))
		return lock_module(m, FIRST_ARG(c));

	prolog_lock_mod(m->pl, m);

	if (!is_module_gone(m, mid))
		return m;

	prolog_unlock_mod(m->pl, m);
	g_assert_oom = false;
	return NULL;
}

static rule *asserta_to_db_(module *m, module *lm, unsigned num_vars, cell *p1, bool consulting)
{
	const char *filename = clause_filename(m, lm, consulting);
	module *from_m = m;
	predicate *pr;
	rule *r;

	for (;;) {
		if (!(r = assert_begin(m, lm, num_vars, p1, consulting, filename)))
			return NULL;

		pr = r->owner;

		if (check_not_multifile(m, pr, r))
			break;

		m = lm;							// the first pass took any M: off p1
	}

	if (pr->head)
		pr->head->prev = r;

	r->next = pr->head;

	pl_publish_barrier();		// before r is reachable
	pr->head = r;

	if (!pr->tail)
		pr->tail = r;

	const bool is_committed = assert_commit(m, r, pr, false);

	if (!consulting && !pr->idx1 && !pr->needs_index)
		pr->is_processed = false;

	if (pr->is_multifile && !pr->is_dynamic) {
		pr->is_processed = false;

		if (pr->is_dirty)
			process_predicate(pr);

		pr->is_dirty = false;
	}

	if (!is_committed)
		return not_committed(r);

	if (consulting)
		note_clause(from_m, pr, r);

	return r;
}

static rule *assertz_to_db_(module *m, module *lm, unsigned num_vars, cell *p1, bool consulting)
{
	const char *filename = clause_filename(m, lm, consulting);
	module *from_m = m;
	predicate *pr;
	rule *r;

	for (;;) {
		if (!(r = assert_begin(m, lm, num_vars, p1, consulting, filename)))
			return NULL;

		pr = r->owner;

		if (check_not_multifile(m, pr, r))
			break;

		m = lm;							// the first pass took any M: off p1
	}

	r->prev = pr->tail;

	// check_unique() compared each clause only with those after it, and
	// ran at load: r may match one marked unique, which a call would then
	// take as its last and leave no choicepoint for r.

	if (pr->has_unique) {
		for (rule *r2 = pr->head; r2; r2 = r2->next)
			r2->cl.is_unique = false;

		pr->has_unique = false;
	}

	pl_publish_barrier();		// before r is reachable

	if (pr->tail)
		pr->tail->next = r;

	pr->tail = r;

	if (!pr->head)
		pr->head = r;

	const bool is_committed = assert_commit(m, r, pr, true);

	if (!consulting && !pr->idx1 && !pr->needs_index)
		pr->is_processed = false;

	if (pr->is_multifile && !pr->is_dynamic) {
		pr->is_processed = false;

		if (pr->is_dirty)
			process_predicate(pr);

		pr->is_dirty = false;
	}

	if (!is_committed)
		return not_committed(r);

	if (consulting)
		note_clause(from_m, pr, r);

	return r;
}

// m is the module asserting it, and lm the one it goes in, which lock_clause_module() gave and has locked: with m's lock
// instead, threads in two modules could break a predicate's chain.

rule *clause_to_db(module *m, module *lm, unsigned num_vars, cell *p1, bool consulting, bool at_front)
{
	return at_front ? asserta_to_db_(m, lm, num_vars, p1, consulting) : assertz_to_db_(m, lm, num_vars, p1, consulting);
}

// False if it couldn't be. Its clause isn't returned, as another thread could have freed it.

bool assertz_to_db(module *m, uint32_t mid, unsigned num_vars, cell *p1, bool consulting)
{
	module *lm = lock_clause_module(m, mid, p1);

	if (!lm)
		return false;

	const bool ok = clause_to_db(m, lm, num_vars, p1, consulting, false) != NULL;
	prolog_unlock_mod(m->pl, lm);
	return ok;
}

static bool remove_from_predicate(module *m, predicate *pr, rule *r)
{
	if (r->dbgen_retracted)
		return false;

	r->dbgen_retracted = ++m->pl->dbgen;
	pr->last_modified = r->dbgen_retracted;	// incremental tabling (item 3)
	r->filename = NULL;
	pr->cnt--;
	return true;
}

// False if it had gone already: under its own module's lock, so of two threads only one takes it.

bool retract_from_db(rule *r)
{
	predicate *pr = r->owner;
	module *m = pr->m;
	prolog_lock_mod(m->pl, m);
	const bool ok = remove_from_predicate(m, pr, r);

	if (ok)
		list_push_back(&pr->dirty, r);

	prolog_unlock_mod(m->pl, m);
	return ok;
}

#if USE_THREADS

static bool made_in(const thread *t, const load *l)
{
	for (unsigned i = 0; i < t->num_in_loads; i++) {
		if (t->in_loads[i] == l->id)
			return true;
	}

	return false;
}

// l if it is going on, what it needs, and what that does. NULL if out of memory, when there's no telling.

static load **all_needed(prolog *pl, load *l, unsigned *num)
{
	const unsigned mark = ++pl->load_mark;
	unsigned max = 0;

	for (const load *l2 = pl->loads; l2; l2 = l2->next)
		max++;

	load **all = TPL_malloc(sizeof(load*) * (max + 1));
	*num = 0;

	if (!all)
		return NULL;

	if (!l->ended) {
		l->mark = mark;
		all[(*num)++] = l;
	}

	for (unsigned i = 0; l; l = i < *num ? all[i++] : NULL) {
		for (load *l2 = pl->loads; l2 && l->num_needs; l2 = l2->next) {
			for (unsigned j = 0; (l2->mark != mark) && (j < l->num_needs); j++) {
				if (l->needs[j] == l2->id) {
					l2->mark = mark;
					all[(*num)++] = l2;
				}
			}
		}
	}

	return all;
}

// Whether l may not end till this thread goes on: it is this thread's, or this was made by a directive or initialization
// goal of it, which may be joining it, or the thread of l, or one so made in it, waits for a load of which that is so.

static bool needs_thread(prolog *pl, const thread *me, load *l)
{
	if ((l->owner == me) || made_in(me, l))
		return true;

	if (l->seen == pl->load_seen)
		return false;

	l->seen = pl->load_seen;
	bool found = false;

	for (const thread *t = pl->load_waiters; t && !found; t = t->load_wait_next) {
		if (!t->load_wait || ((t != l->owner) && !made_in(t, l)))		// it is over, but t has yet to wake
			continue;

		unsigned num;
		load **all = all_needed(pl, t->load_wait, &num);

		for (unsigned i = 0; (i < num) && !found; i++)
			found = (all[i]->owner != t) && !made_in(t, all[i]) && needs_thread(pl, me, all[i]);

		TPL_free(all);
	}

	return found;
}

// Whether l, or a load it needs, is still going on and can end without this thread. As in SWI a thread doesn't wait for
// what may be waiting for it, but goes on with what there is so far, as one does when two files load each other. Only
// waits for a load or in one are known of: a directive that wants a mutex this thread has, say, is waited for for ever,
// as it is there. Nor does one out of memory, which is the end of what it is reading too.

static bool should_wait(prolog *pl, const thread *me, load *l)
{
	unsigned num;
	load **all = all_needed(pl, l, &num);
	bool wait = false;

	for (unsigned i = 0; (i < num) && !wait; i++) {
		pl->load_seen++;
		wait = !needs_thread(pl, me, all[i]);
	}

	TPL_free(all);
	return wait;
}

// l is not done until l2, which is going on, is

static void add_need(load *l, load *l2)
{
	if (l == l2)
		return;

	for (unsigned i = 0; i < l->num_needs; i++) {
		if (l->needs[i] == l2->id)
			return;
	}

	unsigned *needs = TPL_realloc(l->needs, sizeof(unsigned) * (l->num_needs + 1));

	if (!needs)
		return;

	l->needs = needs;
	l->needs[l->num_needs++] = l2->id;
	l2->is_needed = true;
}

// Nor until what l2 needs is

static void add_needs_of(prolog *pl, load *l, const load *l2)
{
	for (load *l3 = pl->loads; l3 && l2->num_needs; l3 = l3->next) {
		for (unsigned i = 0; i < l2->num_needs; i++) {
			if (l2->needs[i] == l3->id)
				add_need(l, l3);
		}
	}
}

// A load of path, or into m by its module/2 directive, to wait for. This thread's own needs any there's no waiting for.

static load *load_to_wait(prolog *pl, const char *path, const module *m)
{
	for (int ended = 0; ended <= 1; ended++) {
		for (load *l = ended ? pl->ended : pl->loads; l; l = l->next) {
			if (path ? !l->path || strcmp(l->path, path) : l->module != m)
				continue;

			if (should_wait(pl, current_thread(pl), l))
				return l;

			if (g_load && ended)
				add_needs_of(pl, g_load, l);
			else if (g_load)
				add_need(g_load, l);
		}
	}

	return NULL;
}

// For t, which waits for l

static void load_result(thread *t, const load *l)
{
	t->load_wait_ok = l->ok;
	t->load_wait_into = l->module ? NULL : l->m;
}

// Under load_guard, which it lets go of meanwhile. True if l ended well. As in SWI, signals are for after it.

static bool load_wait(prolog *pl, load *l)
{
	thread *me = current_thread(pl);
	me->load_wait = l;
	me->load_wait_next = pl->load_waiters;
	pl->load_waiters = me;

	while (me->load_wait && !g_tpl_interrupt && should_wait(pl, me, l)) {
		release_lock(&pl->load_guard);
		suspend_thread(me, 10);
		acquire_lock(&pl->load_guard);
	}

	thread **tp = &pl->load_waiters;

	while (*tp != me)
		tp = &(*tp)->load_wait_next;

	*tp = me->load_wait_next;

	if (me->load_wait)
		load_result(me, l);

	me->load_wait = NULL;
	return me->load_wait_ok;
}

// For a thread about to be made by this one, the loads going on that this is in, or was made in. False if out of memory.

bool load_inherit(thread *t)
{
	prolog *pl = t->pl;
	const thread *me = current_thread(pl);
	acquire_lock(&pl->load_guard);
	TPL_free(t->in_loads);
	t->in_loads = NULL;
	t->num_in_loads = 0;
	unsigned n = 0;

	for (const load *l = pl->loads; l; l = l->next)
		n += (l->owner == me) || made_in(me, l);

	if (n) {
		t->in_loads = TPL_malloc(sizeof(unsigned) * n);

		if (!t->in_loads) {
			release_lock(&pl->load_guard);
			return false;
		}
	}

	for (const load *l = pl->loads; n && l; l = l->next) {
		if ((l->owner == me) || made_in(me, l))
			t->in_loads[t->num_in_loads++] = l->id;
	}

	release_lock(&pl->load_guard);
	return true;
}
#endif

// Waits for another thread reading m, as its module/2 directive names it

static void load_wait_module(module *m)
{
#if USE_THREADS
	load *l;
	acquire_lock(&m->pl->load_guard);

	while (!g_tpl_interrupt && ((l = load_to_wait(m->pl, NULL, m)) != NULL))
		load_wait(m->pl, l);

	release_lock(&m->pl->load_guard);
#endif
}

// With a path, waits for another thread's load of the same, *waited if there was one that will do for m and ended well.
// NULL if out of memory.

static load *load_begin(module *m, const char *path, bool init, bool *waited)
{
	prolog *pl = m->pl;
	const unsigned failures = alloc_failures();
	load *l = TPL_calloc(1, sizeof(load));
	char *dup = l && path ? TPL_strdup(path) : NULL;

	if (!l || (path && !dup)) {
		TPL_free(l);
		return NULL;
	}

	l->failures = failures;
	l->owner = current_thread(pl);
	l->m = m;
	l->filename = load_filename(m);
	l->outer = g_load;
	l->path = dup;
	l->init_by = init || !g_load ? l : g_load->module ? g_load : g_load->init_by;
	acquire_lock(&pl->load_guard);

#if USE_THREADS
	load *l2;

	while (path && !g_tpl_interrupt && ((l2 = load_to_wait(pl, path, NULL)) != NULL)) {
		const bool ok = load_wait(pl, l2);
		const module *into = l->owner->load_wait_into;

		if (waited)
			*waited = ok && (!into || (into == m));
	}
#endif

	l->id = ++pl->next_load_id;
	l->next = pl->loads;
	pl->loads = l;
	release_lock(&pl->load_guard);
	g_load = l;
	return l;
}

// Whether memory ran out in l, but not in a goal it ran, which was told of it. Something of the file is then missing,
// however little, so none of it is kept.

bool load_oom(const load *l) { return alloc_failures() != l->failures; }

static void load_free(load *l)
{
	TPL_free(l->needs);
	TPL_free(l->path);
	TPL_free(l);
}

static void load_unlink(load **lp, load *l)
{
	while (*lp != l)
		lp = &(*lp)->next;

	*lp = l->next;
}

#if USE_THREADS
// One no more is needed for, under load_guard

static void load_done(prolog *pl, load *l)
{
	load_unlink(&pl->ended, l);

	for (thread *t = pl->load_waiters; t; t = t->load_wait_next) {
		if (t->load_wait == l) {
			load_result(t, l);
			t->load_wait = NULL;
		}
	}

	load_free(l);
}

static void wake_waiters(prolog *pl)
{
	for (thread *t = pl->load_waiters; t; t = t->load_wait_next)
		resume_thread(t);
}

// What needed l, which has ended, now needs what that does

static void pass_on_needs(prolog *pl, const load *l)
{
	for (int ended = 0; l->is_needed && (ended <= 1); ended++) {
		for (load *l2 = ended ? pl->ended : pl->loads, *next; l2; l2 = next) {
			next = l2->next;
			unsigned i = 0;

			while ((i < l2->num_needs) && (l2->needs[i] != l->id))
				i++;

			if (i == l2->num_needs)
				continue;

			l2->needs[i] = l2->needs[--l2->num_needs];
			add_needs_of(pl, l2, l);

			if (ended && !l2->num_needs && (l2 != l))
				load_done(pl, l2);
		}
	}
}
#endif

// One that needs others still going on is kept, for other threads to wait for: files that load each other are done
// together. So this waits for that too, if it can. The load it is in then needs them as well.

static void load_end(load *l)
{
	prolog *pl = l->m->pl;
	quad_reset(l);
	g_load = l->outer;
	acquire_lock(&pl->load_guard);
	load_unlink(&pl->loads, l);

#if USE_THREADS
	const unsigned id = l->id;
	l->next = pl->ended;
	pl->ended = l;
	l->ended = true;
	pass_on_needs(pl, l);

	if (g_load)
		add_needs_of(pl, g_load, l);

	// All there is to need, with but one thread, is what any other would be made in

	if (!l->num_needs || !pl->is_multithreaded)
		load_done(pl, l);
	else {
		for (load *l2 = l->next, *next; l2 && l->path; l2 = next) {
			next = l2->next;

			if (l2->path && !strcmp(l2->path, l->path) && (l2->m == l->m) && (l2->module == l->module)) {
				add_needs_of(pl, l, l2);
				load_done(pl, l2);		// read again since, so one will do
			}
		}

		wake_waiters(pl);

		if (should_wait(pl, current_thread(pl), l))
			load_wait(pl, l);

		// Nothing can look for a text without a module

		for (l = pl->ended; l && (l->id != id); l = l->next)
			;

		if (l && !l->path && !l->module)
			load_done(pl, l);
	}

	wake_waiters(pl);
#else
	load_free(l);
#endif

	release_lock(&pl->load_guard);
}

// The module a module/2 directive names, for the load to read the rest into. If it is one already then *is_loaded, or
// *is_reload if this is its own file read again, by make/0 or consult/1, not an import (#1176) nor from within itself.
// Found and taken under one lock, or two threads could each make it, and what another is reading is waited for.

module *load_module(parser *p, const char *name, bool *is_loaded, bool *is_reload)
{
	prolog *pl = p->pl;
	load *l = p->load;
	const char *file = load_filename(p->m);		// not an included one, for the module's clauses to be from
	module *m;
	*is_loaded = *is_reload = false;

	for (;;) {
		acquire_lock(&pl->create_guard);
		prolog_lock(pl);
		m = find_module(pl, name);
		prolog_unlock(pl);

#if USE_THREADS
		if (m) {
			acquire_lock(&pl->load_guard);
			const bool wait = !g_tpl_interrupt && load_to_wait(pl, NULL, m);
			release_lock(&pl->load_guard);

			if (wait) {
				release_lock(&pl->create_guard);
				load_wait_module(m);
				continue;
			}
		}
#endif

		break;
	}

	const bool is_new = !m || module_is_implicit(pl, m);

	if (!is_new) {
		bool reading = false;

		for (const load *l2 = g_load; l2; l2 = l2->outer)
			reading |= l2->module == m;

		*is_reload = p->is_reconsult && !reading && find_file(m, file);
		*is_loaded = !*is_reload;
	} else if (!m)
		m = module_create(pl, name);

	const char *filename = m && !*is_loaded ? set_known(m, file) : NULL;

	if (filename) {
		if (is_new) {
			m->from_file = true;
			m->is_library = module_library_loading();
		}

		acquire_lock(&pl->load_guard);
		l->module = m;
		l->module_filename = filename;
		release_lock(&pl->load_guard);
	} else if (!*is_loaded)
		m = NULL;

	release_lock(&pl->create_guard);

	if (m && *is_reload)
		unload_realfile(m, file, l);			// what the old copy put there, not what was asserted since

	return m;
}

// Retract and run the initialization goals the load recorded, in the
// order they were seen. Each is kept with the id of the load that is to
// run it, as library(builtins) and library(iso_ext) have no module of
// their own, so they load into whatever module is consulting them, and
// another thread may be loading a file into it as well. A file that
// recorded a goal and then used one of those would have it run at the
// end of *that* nested load - before the rest of the file defining it
// had been read:
//
//     :- initialization(main).
//     :- use_module(library(iso_ext)).
//     main :- write(ran), nl.
//
//         Warning: Initialization goal exception:
//             error(existence_error(procedure,main/0),main/0).

// Those before a module/2 directive are in the module the file is read into. One that throws, which is reported, ends
// but its own run.

static unsigned count_initialization_goals(module *m, unsigned id)
{
	cell tmp;
	make_atom(&tmp, new_atom(m->pl, "$directive"));
	set_arity(&tmp, 2);
	unsigned n = 0;
	prolog_lock_mod(m->pl, m);
	const predicate *pr = find_predicate(m, &tmp);

	for (const rule *r = pr ? pr->head : NULL; r; r = r->next) {
		const cell *c = r->cl.cells + 1;
		n += !r->dbgen_retracted && is_smallint(c) && (get_smalluint(c) == id);
	}

	prolog_unlock_mod(m->pl, m);
	return n;
}

static void run_initialization_goals(parser *p)
{
	p->is_consulting = false;
	p->is_command = p->run_init = true;
	char *name = formatted(p->m->name, strlen(p->m->name));
	SB(src);
	SB_sprintf(src, "sys_forall('%s':retract('$directive'(%u, __G_)), (once(__G_); format('Error: ~w~n', [__G_])))", name ? name : "", p->load->id);
	const bool made = name && !SB_oom(src);
	TPL_free(name);

	if (!made) {
		SB_free(src);
		p->run_init = false;
		return;
	}

	const char *save_source = g_load_source, *save_file = g_load_file;
	const module *save_module = g_load_module;
	g_load_source = g_load_file = NULL;
	g_load_module = NULL;
	const unsigned failures = alloc_failures();
	unsigned n = count_initialization_goals(p->m, p->load->id), before;

	do {
		before = n;

		if (n && run(p, SB_cstr(src), false, NULL, 0) && !created_thread())
			p->pl->status = false;

		n = count_initialization_goals(p->m, p->load->id);
	}
	 while (n && (n < before) && !p->halted && !p->pl->halt && !g_tpl_interrupt);

	if (!n)									// else one is left, as there wasn't the memory to run it
		alloc_failures_forget(failures);

	g_load_source = save_source;
	g_load_file = save_file;
	g_load_module = save_module;
	SB_free(src);
	p->run_init = false;
}

// All of it read, or as far as an error

static void load_finish(parser *p)
{
	load *l = p->load;

	if (!p->error && !p->already_loaded_error && !p->end_of_term && p->cl->cidx) {
		if (!p->do_read_term)
			fprintf(stderr, "Error: syntax error, incomplete statement, %s:%d\n", g_load_file, p->line_num);

		p->error = true;
	}

	// An if left open blocked all that was loaded into the module after this file: as in SWI, reported

	if (!p->already_loaded_error && l->if_depth && !load_oom(l))
		fprintf(stderr, "Error: unterminated conditional compilation, %s:%d\n", g_load_file, p->line_num);

	if (!p->error && !load_oom(l))
		process_module(p->m);

	if (!p->error && !load_oom(l)) {
		p->is_directive = true;

		if (l->saw_initialization) {
			module *m = p->m;
			const uint32_t mid = p->mid;

			if (m != l->m) {
				p->m = l->m;
				p->mid = l->m->id;
				run_initialization_goals(p);
				p->m = m;
				p->mid = mid;
			}

			if (!load_oom(l))
				run_initialization_goals(p);
		}

		p->is_command = p->is_directive = false;
	}

	p->error |= load_oom(l);
	l->ok = !p->error;
}

static module *load_source_text(load *l, const char *src, const char *filename)
{
	const char *known = set_known(l->m, filename);
	parser *p = known ? parser_create(l->m) : NULL;
	check_error(p);
	p->load = l;
	const char *save_base = g_load_base, *save_source = g_load_source, *save_file = g_load_file;
	g_load_base = g_load_source = g_load_file = l->filename = known;
	p->is_consulting = true;
	p->srcptr = (char*)src;
	tokenize(p, false, false);

	if (!created_thread())
		p->pl->halt = false;

	load_finish(p);
	module *save_m = p->m;
	g_load_base = save_base;
	g_load_source = save_source;
	g_load_file = save_file;
	parser_destroy(p);
	return save_m;
}

// NULL if out of memory

module *load_text(module *m, const char *src, const char *filename)
{
	const bool is_new = !find_file(m, filename);	// else what is there can be from before, with no telling which is which
	load *l = load_begin(m, NULL, true, NULL);
	check_error(l);
	module *save_m = load_source_text(l, src, filename);

	if (load_oom(l)) {
		if (is_new)
			load_undo(l, filename);

		save_m = NULL;
	}

	load_end(l);
	return save_m;
}

// The recorded properties of every predicate in keys, in one walk of the table: one walk each made
// reconsulting a file quadratic in the predicates it defines. Freed only once all are out of the index.

static void purge_properties(module *m, skiplist *keys)
{
	cell tmp;
	make_atom(&tmp, new_atom(m->pl, "$predicate_property"));
	set_arity(&tmp, 3);
	predicate *pr = find_predicate(m, &tmp);

	if (!pr)
		return;

	list doomed;
	list_init(&doomed);

	for (rule *r = pr->head; r; r = r->next) {
		const cell *key = r->cl.cells + 1;		// Name/Arity, see format_property()

		if (r->dbgen_retracted || !is_compound(key) || (get_arity(key) != 2))
			continue;

		const cell *n = key + 1;
		const cell *a = n + n->num_cells;

		if (!is_smallint(a))
			continue;

		const unsigned arity = get_smallint(a);
		uint64_t k = is_interned(n) ? (((uint64_t)n->val_off << 32) | arity) : property_key(m, C_STR(m, n), arity);

		if (!sl_get(keys, &k, NULL))
			continue;

		if (pr->refcnt)
			retract_from_db(r);				// on dirty, for the last reader out to reclaim
		else {
			if (pr->idx1)
				index_remove_clause(pr, r);

			list_push_back(&doomed, r);
		}
	}

	rule *r;
	bool removed = false;

	while ((r = list_pop_front(&doomed)) != NULL) {
		predicate_delink(pr, r);
		clear_clause(&r->cl);
		TPL_free(r);
		pr->cnt--;
		removed = true;
	}

	if (removed && (pr->is_var_in_head || pr->is_var_in_first_arg || pr->is_var_in_idx2_arg))
		recheck_var_in_indexed_args(pr);
}

// Those its declarations still imply come back, as declarations outlive a reconsult (as in Scryer);
// static is noted again with its next clause.

static void rerecord_properties(predicate *pr)
{
	module *m = pr->m;
	char name[1024];
	snprintf(name, sizeof(name), "%s", C_STR(m, &pr->key));	// push_property() can move the atom table
	const unsigned arity = get_arity(&pr->key);

	if (pr->is_dynamic) push_property(m, name, arity, "dynamic");
	if (pr->is_thread_local) push_property(m, name, arity, "thread_local");
	if (pr->is_discontiguous) push_property(m, name, arity, "discontiguous");
	if (pr->is_multifile) push_property(m, name, arity, "multifile");
	if (pr->is_public) push_property(m, name, arity, "public");
	if (pr->is_meta_predicate) note_meta_predicate(m, pr->meta_args);
}

// ERR_IDX, which names no predicate, if out of memory

static pl_idx tabled_name(module *m, const predicate *worker)
{
	const char *name = C_STR(m, &worker->key);
	const size_t len = strlen(name) - strlen(" tabled");
	char *tmpbuf = TPL_strdup(name);

	if (!tmpbuf)
		return ERR_IDX;

	tmpbuf[len] = 0;
	const pl_idx off = new_atom(m->pl, tmpbuf);
	TPL_free(tmpbuf);
	return off;
}

// One clause out of a dynamic predicate, whose lock is held

static void remove_clause(predicate *pr, rule *r)
{
	if (pr->refcnt) {
		retract_from_db(r);						// on dirty, for the last reader out to reclaim
		return;
	}

	remove_from_predicate(pr->m, pr, r);
	index_remove_clause(pr, r);
	predicate_delink(pr, r);

	if (r->cl.is_touch_tracked)
		release_rule(pr->m->pl, r);
	else
		retain_rule(pr->m->pl, r);
}

// A static one's readers aren't counted, so they are left the chain it had, and it is given another: without the file's
// clauses, or with those marked put after the others. False if out of memory, and it is as it was.

static bool rebuild_clauses(predicate *pr, const char *without)
{
	clause_copies cc = {0};

	for (unsigned marked = 0; marked <= (without ? 0 : 1); marked++) {
		for (rule *r = pr->head; r; r = r->next) {
			if (r->dbgen_retracted || (without ? r->filename == without : r->cl.is_after != marked))
				continue;

			if (!add_copy(&cc, r))
				return false;

			cc.v[cc.num-1].is_after &= without != NULL;
		}
	}

	detach_all(pr);

	for (unsigned i = 0; i < cc.num; i++)
		put_copy(&cc.v[i], pr, true);

	TPL_free(cc.v);
	pr->is_processed = false;
	process_predicate(pr);
	return true;
}

struct moved_ {
	moved *next;
	predicate *pr;
	const char *filename;
};

// The clauses of pr that are from the file go. False if that is all it had and the file is its own, so it all goes. With
// l, a reload, those after the file's are marked, to be after what takes its place too.

static bool unload_clauses(predicate *pr, const char *filename, load *l, bool *any)
{
	bool others = false, own = false, after = false;

	for (rule *r = pr->head; r; r = r->next) {
		if (r->dbgen_retracted)
			continue;

		if (r->filename == filename)
			own = true;
		else {
			others = true;
			r->cl.is_after = own && l;
			after |= r->cl.is_after;
		}
	}

	*any |= own;

	if (!others && (pr->filename == filename))
		return false;

	if (own && !pr->is_dynamic)
		rebuild_clauses(pr, filename);

	for (rule *r = pr->head, *next; own && r && pr->is_dynamic; r = next) {
		next = r->next;

		if (r->dbgen_retracted || (r->filename != filename))
			continue;

		if (table_goal(pr->m, get_body(r->cl.cells)))
			pr->is_tabled = pr->tbl_specs = false;

		remove_clause(pr, r);
		pr->is_processed = false;
	}

	if (own && pr->is_dynamic && !pr->refcnt && (pr->is_var_in_head || pr->is_var_in_first_arg || pr->is_var_in_idx2_arg))
		recheck_var_in_indexed_args(pr);

	if (after) {
		moved *mv = TPL_malloc(sizeof(moved));

		if (mv) {
			*mv = (moved){ .next = l->moved, .pr = pr, .filename = filename };
			l->moved = mv;
		}
	}

	return true;
}

// Those marked go to the end, if the file has a clause for them to be after

static void move_after(predicate *pr, const char *filename)
{
	rule *last = pr->tail;
	bool marked = false, move = false;

	for (rule *r = pr->head; r && !move; r = r->next) {
		if (!r->dbgen_retracted) {
			marked |= r->cl.is_after;
			move = marked && (r->filename == filename);
		}
	}

	if (move && !pr->is_dynamic) {
		rebuild_clauses(pr, NULL);
		return;
	}

	for (rule *r = marked ? pr->head : NULL, *next; r; r = next) {
		next = r != last ? r->next : NULL;

		if (r->dbgen_retracted || !r->cl.is_after)
			continue;

		r->cl.is_after = false;

		if (move) {
			clause_copy c;

			if (copy_clause(&c, r) && put_copy(&c, pr, false))
				remove_clause(pr, r);
		}
	}
}

// The file is read, so what came after its clauses does again, as in SWI. They can now be a table's worker's, or be back
// from one.

static void restore_order(load *l)
{
	moved *mv;

	while ((mv = l->moved) != NULL) {
		l->moved = mv->next;
		predicate *pr = mv->pr;
		module *m = pr->m;
		prolog_lock_mod(m->pl, m);
		cell key = pr->key;

		if (pr->is_tbl_worker)
			key.val_off = tabled_name(m, pr);

		predicate *pr2 = find_predicate(m, &key);

		if (pr2 && pr2->is_tabled) {
			key.val_off = pr2->tbl_worker;
			pr2 = find_predicate(m, &key);
		}

		if (pr2)
			move_after(pr2, mv->filename);

		prolog_unlock_mod(m->pl, m);
		TPL_free(mv);
	}
}

static bool has_clause_from(const predicate *pr, const char *filename)
{
	for (const rule *r = pr->head; r; r = r->next) {
		if (!r->dbgen_retracted && (r->filename == filename))
			return true;
	}

	return false;
}

// What the file put in m: its own predicates and, in others, clauses. With is_scan it isn't known which others, so all
// of m's are looked at. True if there was anything.

static bool unload_from(module *m, const char *filename, bool is_own, bool is_scan, predicate **others, unsigned num_others, load *l)
{
	skiplist *keys = create_key_set();
	predicate **kept = NULL;
	unsigned num_kept = 0, max_kept = 0, i = 0;
	bool any = false;
	prolog_lock_mod(m->pl, m);				// a reader enters under it, so none comes in once a predicate is found to have none
	predicate *pr = is_own || is_scan ? list_front(&m->predicates) : NULL;

	for (;;) {
		if (pr && (!is_own || (pr->filename != filename)) && !(is_scan && has_clause_from(pr, filename))) {
			pr = list_next(pr);
			continue;
		}

		predicate *pr2 = pr;

		if (pr2)
			pr = list_next(pr);
		else {
			while ((i < num_others) && ((others[i]->m != m) || (is_own && (others[i]->filename == filename))))
				i++;

			if (i == num_others)
				break;

			pr2 = others[i++];
		}

		if (unload_clauses(pr2, filename, l, &any))
			continue;

		any |= pr2->head != NULL;

		const uint64_t k = property_key(m, C_STR(m, &pr2->key), get_arity(&pr2->key));

		if (keys)
			add_key(keys, k);

		if (m->props)
			sl_del(m->props, &k);

		pr2->is_static_noted = false;

		// A query still inside it keeps its clauses until the last such query leaves.

		if (pr2->refcnt) {
			for (rule *r = pr2->head; r; r = r->next)
				retract_from_db(r);

			pr2->is_tabled = pr2->tbl_specs = false;
			pr2->is_abolished = true;
			m->pl->pred_gen++;
			continue;
		}

		detach_clauses(pr2);
		pr2->is_processed = false;
		pr2->is_undeclared = true;

		if (num_kept == max_kept) {
			const unsigned want = max_kept ? max_kept * 2 : 64;
			predicate **tmp = TPL_realloc(kept, want * sizeof(*kept));

			if (!tmp)
				continue;

			kept = tmp;
			max_kept = want;
		}

		kept[num_kept++] = pr2;
	}

	if (keys) {
		purge_properties(m, keys);
		sl_destroy(keys);
	}

	for (unsigned i = 0; i < num_kept; i++)
		rerecord_properties(kept[i]);

	// One this file tabled, but not its clauses, has them back, if only until this file tables it again

	for (predicate *w = any ? list_front(&m->predicates) : NULL; w; w = list_next(w)) {
		if (!w->is_tbl_worker || w->is_abolished || !w->head)
			continue;

		cell key = w->key;
		key.val_off = tabled_name(m, w);
		predicate *pr = key.val_off != ERR_IDX ? need_predicate(m, &key) : NULL;

		if (pr && !pr->is_tabled && !pr->is_thread_local)
			move_clauses(w, pr, false);
	}

	prolog_unlock_mod(m->pl, m);
	TPL_free(kept);
	return any;
}

static void unload_attributes(prolog *pl, const char *filename)
{
	prolog_lock(pl);

	for (module *m = list_front(&pl->modules); m; m = list_next(m)) {
		for (attribute *a = m->attrs; a; a = a->next) {
			if (!strcmp(a->filename, filename))
				a->is_gone = true;
		}
	}

	prolog_unlock(pl);
}

// With l, a reload

static void unload_realfile(module *m, const char *filename, load *l)
{
	loaded_file *file = find_file(m, filename);

	if (!file)
		return;

	prolog *pl = m->pl;
	const unsigned failures = alloc_failures();
	acquire_lock(&pl->load_guard);
	sort_others(file);
	predicate **others = file->others;
	const unsigned num_others = file->num_others;
	const bool is_scan = file->is_scan_needed;
	file->others = NULL;
	file->num_others = file->max_others = 0;
	file->is_scan_needed = false;
	release_lock(&pl->load_guard);
	bool any = unload_from(m, file->filename, true, is_scan, others, num_others, l);

	for (unsigned i = 0; !is_scan && (i < num_others); i++) {
		module *m2 = others[i]->m;

		if ((m2 != m) && (!i || (others[i-1]->m != m2)))
			any |= unload_from(m2, file->filename, false, false, others, num_others, l);
	}

	for (module *m2 = is_scan ? list_front(&pl->modules) : NULL; m2; m2 = list_next(m2)) {
		if (m2 != m)
			any |= unload_from(m2, file->filename, false, true, NULL, 0, l);
	}

	// Some of it can have been left for want of memory, for the next time to find

	if (alloc_failures() != failures)
		file->is_scan_needed = true;

	TPL_free(others);
	unload_attributes(pl, file->filename);
	set_unloaded(m, filename);

	if (any)
		tabling_reloaded(pl);
}

// A load that ran out of memory leaves nothing of the file, as if it was never read. Nor is the module it made, or read
// again, taken for loaded, as it would be for ever after.

static void load_undo(load *l, const char *filename)
{
	unload_realfile(l->m, filename, NULL);

	if (!l->module)
		return;

	if (l->module != l->m)
		unload_realfile(l->module, l->module_filename, NULL);

	l->module->from_file = false;
}

// Search order for a consulted name that may or may not carry an
// extension. ".pl" leads and the bare name follows it.

static const char *g_src_suffixes[] = {
	".pl", "", ".pro", ".prolog", ".p", ".P"
};

pl_thread_local const char *g_load_base;
pl_thread_local const char *g_load_source, *g_load_file;
pl_thread_local const module *g_load_module;		// whose directive or expansion hook is being run

#if TPL_FEATURE_FILESYSTEM
// The real path of the source file a consulted name means, ~ expanded and the suffixes tried in order, or NULL, if out
// of memory too

static char *find_source(const char *filename)
{
	const char *home = filename[0] == '~' ? getenv("HOME") : NULL;
	size_t size = (home ? strlen(home) : 0) + strlen(filename) + 20;
	char *tmpbuf = TPL_malloc(size);
	char *savebuf = tmpbuf ? TPL_malloc(size) : NULL;

	if (!savebuf) {
		TPL_free(tmpbuf);
		return NULL;
	}

	snprintf(savebuf, size, "%s%s", home ? home : "", home ? filename+1 : filename);
	char *realbuf = NULL;

	// ".pl" is tried before the bare name. Quintus and SICStus both
	// specified it that way and every system since has followed, so
	// consulting `f` where both `f.pl` and an executable `f` exist must
	// pick the source file - see issue #1114.
	//
	// The empty suffix in the middle is the bare name; the rest are ours.

	for (unsigned i = 0; i < (sizeof(g_src_suffixes) / sizeof(g_src_suffixes[0])); i++) {
		snprintf(tmpbuf, size, "%s%s", savebuf, g_src_suffixes[i]);

		if ((realbuf = tpl_realpath(tmpbuf)))
			break;
	}

	TPL_free(savebuf);
	TPL_free(tmpbuf);
	return realbuf;
}
#endif

bool source_exists(const char *filename)
{
#if !TPL_FEATURE_FILESYSTEM
	(void)filename;
	return false;
#else
	char *realbuf = find_source(filename);
	TPL_free(realbuf);
	return realbuf != NULL;
#endif
}

// Taken out by unload_files/1: make/0 is not to bring it back, as SWI's does not, until it is loaded again.

void forget_file(module *m, const char *filename)
{
#if !TPL_FEATURE_FILESYSTEM
	(void)m;
	(void)filename;
#else
	char *realbuf = find_source(filename);

	if (!realbuf)
		return;

	for (loaded_file *ptr = m->loaded_files; ptr; ptr = ptr->next) {
		if (!strcmp(ptr->filename, realbuf))
			ptr->mtime = 0;
	}

	TPL_free(realbuf);
#endif
}

bool unload_file(module *m, const char *filename)
{
#if !TPL_FEATURE_FILESYSTEM
	(void)m;
	(void)filename;
	return false;
#else
	// Found as load_file finds it, or unloading `f` would miss the `f.pl` that consulting `f` loaded

	char *realbuf = is_loaded(m, filename) ? TPL_strdup(filename) : find_source(filename);

	if (!realbuf)
		return false;

	const loaded_file *file = find_file(m, realbuf);
	module *into = file ? file->module : NULL;
	unload_realfile(m, realbuf, NULL);

	if (into)								// the module it made is emptied of it too, as in SWI
		unload_realfile(into, realbuf, NULL);

	TPL_free(realbuf);
	return true;
#endif
}

// Read from fp, or else from all of the text src. NULL, with nothing of it loaded, if out of memory.

static module *load_source_fp(load *l, FILE *fp, const char *src, const char *filename, bool including, bool reload)
{
	const char *known = including ? NULL : set_known(l->m, filename);
	parser *p = including || known ? parser_create(l->m) : NULL;

	if (!p) {
		load_undo(l, filename);
		return NULL;
	}

	p->load = l;
	p->is_reconsult = reload;
	const char *save_base = g_load_base, *save_source = g_load_source, *save_file = g_load_file;
	if (!including) l->filename = g_load_source = known;
	g_load_base = g_load_file = filename;
	p->is_consulting = true;
	p->fp = fp;
	bool ok = false;

	virtual_term(p, "begin_of_file.");
	tokenize(p, false, false);

	if (src) {
		p->srcptr = (char*)src;
		const bool more = tokenize(p, false, false);

		if (p->is_comment && !p->error) {
			fprintf(stderr, "Error: syntax error, unterminated comment, %s:%u\n", filename, p->comment_line);
			p->error = true;
		}

		if (more && !p->error && !p->already_loaded_error && !g_tpl_interrupt)
			virtual_term(p, "end_of_file.");
	} else do {
		if (tpl_getline_fp(&p->save_line, &p->n_line, p->fp) == -1) {
			virtual_term(p, "end_of_file.");
			break;
		}

		p->srcptr = p->save_line;

		if (!tokenize(p, false, false))
			break;

		ok = !p->error;
	}
	 while (ok && !p->already_loaded_error && !g_tpl_interrupt && !load_oom(l));

	module *save_m = NULL;

	if (!g_tpl_interrupt) {
		load_finish(p);
		save_m = p->m;
		parser_destroy(p);

		if (load_oom(l)) {
			load_undo(l, filename);
			save_m = NULL;
		} else if (!l->ok)
			unload_realfile(l->m, filename, NULL);
	}

	g_load_base = save_base;
	g_load_source = save_source;
	g_load_file = save_file;
	return save_m;
}

module *load_fp(module *m, FILE *fp, const char *filename, bool including, bool init)
{
	load *l = load_begin(m, NULL, init, NULL);
	check_error(l);
	module *save_m = load_source_fp(l, fp, NULL, filename, including, false);
	load_end(l);
	return save_m;
}

#if TPL_FEATURE_FILESYSTEM

// What was typed after [user]. on its line, then the lines of standard input

static module *load_user(module *m, bool including, bool init)
{
	for (int i = 0; i < MAX_STREAMS; i++) {
		stream *str = &m->pl->streams[i];
		const char *filename = set_loaded(m, "user", "user", 0);

		prolog_lock(m->pl);
		bool is_input = sl_get(str->alias, "user_input", NULL);
		prolog_unlock(m->pl);

		if (!is_input)
			continue;

		for (predicate *pr = list_front(&m->predicates); pr; pr = list_next(pr))
			pr->is_reload = true;

		load *l = filename ? load_begin(m, NULL, init, NULL) : NULL;
		check_error(l);
		l->filename = filename;
		parser *top = m->pl->p;

		while (top && top->srcptr && *top->srcptr) {
			parser *p = parser_create(m);

			if (!p) {
				load_end(l);
				return NULL;
			}

			p->load = l;
			p->srcptr = top->srcptr;
			p->is_consulting = true;
			const bool ok = tokenize(p, false, false);

			if (!ok && (p->end_of_file || p->error)) {
				top->srcptr = p->end_of_file ? p->srcptr : NULL;
				parser_destroy(p);
				load_end(l);
				return m;
			}

			top->srcptr = p->srcptr;
			parser_destroy(p);
		}

		module *save_m = load_source_fp(l, str->fp, NULL, filename, including, false);
		load_end(l);
		clearerr(str->fp);
		return save_m;
	}

	return NULL;
}

static module *load_realfile(load *l, const char *filename, const char *orig_filename, bool including, bool reload)
{
	module *m = l->m;
	struct stat st = {0};
	stat(filename, &st);
	filename = set_loaded(m, filename, orig_filename, st.st_mtime);
	FILE *fp = filename ? tpl_fopen(filename, "r") : NULL;

	if (!fp)
		return NULL;

	if (including)
		find_file(m, filename)->parent = l->filename;

	// Check for a BOM

	int ch = getc_utf8(fp);

	if ((unsigned)ch != 0xFEFF)
		fseek(fp, 0, SEEK_SET);

	clearerr(fp);
	module *save_m = load_source_fp(l, fp, NULL, filename, including, reload);
	fclose(fp);

	if (!including && l->ok && save_m && (save_m != m))
		find_file(m, filename)->module = save_m;

	return save_m;
}
#endif

static module *load_source(module *m, const char *filename, bool including, bool init, bool reload)
{
#if !TPL_FEATURE_FILESYSTEM
	(void)m;
	(void)filename;
	(void)including;
	(void)init;
	(void)reload;
	return NULL;
#else
	if (!strcmp(filename, "user")) {
		module *save_m = load_user(m->pl->user_m, including, init);

		if (save_m)
			return save_m;
	}

	char *realbuf = find_source(filename);

	if (!realbuf)
		return NULL;

	struct stat st = {0};
	stat(filename, &st);

	if ((st.st_mode & S_IFMT) == S_IFDIR) {
		size_t size = strlen(filename) + 20;
		char *tmpbuf = TPL_malloc(size);
		check_error(tmpbuf, TPL_free(realbuf));
		snprintf(tmpbuf, size, "%s.pl", filename);
		m = load_source(m, tmpbuf, including, init, reload);
		TPL_free(tmpbuf);
		TPL_free(realbuf);
		return m;
	}

	bool waited = false;
	load *l = load_begin(m, including ? NULL : realbuf, init, &waited);
	check_error(l, TPL_free(realbuf));
	const unsigned reloads = m->pl->tbl_reloads;
	module *save_m = m;

	// Another thread has just read it, so it is loaded, as in SWI, even for consult/1

	if (waited)
		reload = false;

	if (including)
		set_unloaded(m, realbuf);
	else if (reload)
		unload_realfile(m, realbuf, l);

	if (is_loaded(m, realbuf)) {
		module *into = find_file(m, realbuf)->module;

		if (into)						// for its exports to be imported, as in SWI
			save_m = into;
	} else
		save_m = load_realfile(l, realbuf, filename, including, reload);

	restore_order(l);

	if (reloads != m->pl->tbl_reloads)
		tabling_reloaded(m->pl);				// again, as a table made meanwhile, on another thread too, is of half the file

	load_end(l);
	TPL_free(realbuf);
	return save_m;
#endif
}

module *load_file(module *m, const char *filename, bool including, bool init)
{
	return load_source(m, filename, including, init, false);
}

// As consult/1 and make/0 do, re-reading a module's own file into it. What was asserted into its dynamic predicates
// since is put back.

module *reload_file(module *m, const char *filename)
{
	return load_source(m, filename, false, true, true);
}

// The text of a stream as the source called id, for load_files/2: read again, it takes the place of what it was. A path
// is as consult/1 has it, so the text can stand for the file, which make/0 then reads once it has changed.

module *load_stream(module *m, const char *src, const char *id)
{
	char *path = is_absolute_path(id) ? tpl_realpath(id) : NULL;
	struct stat st = {0};

	if (!path || stat(path, &st))
		st.st_mtime = 0;

	if (!path)
		path = TPL_strdup(id);

	load *l = path ? load_begin(m, path, true, NULL) : NULL;
	check_error(l, TPL_free(path));
	const unsigned reloads = m->pl->tbl_reloads;
	unload_realfile(m, path, l);
	const char *filename = set_loaded(m, path, path, st.st_mtime);
	module *save_m = filename ? load_source_fp(l, NULL, src, filename, false, true) : NULL;

	if (l->ok && save_m && (save_m != m))
		find_file(m, filename)->module = save_m;

	restore_order(l);

	if (reloads != m->pl->tbl_reloads)
		tabling_reloaded(m->pl);

	const bool oom = load_oom(l);
	load_end(l);
	TPL_free(path);
	return save_m || oom ? save_m : m;
}

static void module_save_fp(module *m, FILE *fp, int canonical, int dq)
{
	(void) dq;
	pl_ctx ctx = 0;
	query q = (query){0};
	q.pl = m->pl;
	enter_module(&q, m);
	q.depth_limit = g_max_depth;

	for (predicate *pr = list_front(&m->predicates);
		pr; pr = list_next(pr)) {
		if (pr->is_builtin)
			continue;

		for (rule *r = pr->head; r; r = r->next) {
			if (r->dbgen_retracted)
				continue;

			if (canonical)
				print_canonical(&q, fp, r->cl.cells, ctx, 0);
			else
				print_term(&q, fp, r->cl.cells, ctx, 0);

			fprintf(fp, "\n");
		}
	}
}

bool save_file(module *m, const char *filename)
{
	FILE *fp = tpl_fopen(filename, "w");

	if (!fp) {
		fprintf(stderr, "Error: file '%s' cannot be created\n", filename);
		return false;
	}

	module_save_fp(m, fp, 0, 0);
	fclose(fp);
	return true;
}

void module_destroy(module *m)
{
	m->pl->ops_gen++;
	sl_destroy(m->props);
	sl_destroy(m->defops);
	TPL_free(m->std_ops);
	sliter space, *iter = sl_first(m->ops, &space);
	op_table *opptr;

	while (sl_next(iter, (void**)&opptr))
		TPL_free(opptr);

	sl_done(iter);
	sl_destroy(m->ops);
	predicate *pr;

	while ((pr = list_front(&m->predicates)) != NULL)
		destroy_predicate(m, pr);

	while (m->gex_head) {
		pi *save = m->gex_head;
		m->gex_head = m->gex_head->next;
		TPL_free(save);
	}

	while (m->attrs) {
		attribute *save = m->attrs;
		m->attrs = save->next;
		TPL_free(save);
	}

	if (m->fp)
		fclose(m->fp);

	sl_destroy(m->index);
	sl_destroy(m->keyval);
	parser_destroy(m->p);

	while (m->used_blocks) {
		used_block *save = m->used_blocks;
		m->used_blocks = save->prev;
		TPL_free(save);
	}

	clear_loaded(m);

	// module_create() links the module only once it is fully built, so a
	// failure part-way through leaves an unlinked node here.

	prolog_lock(m->pl);					// as module_create() links and maps, or a grow could copy the slot back

	if (!m->is_destroyed && ((m->pl->modules.front == &m->hdr) || m->hdr.prev || m->hdr.next))
		list_remove(&m->pl->modules, m);

	modmap *mm = m->pl->modmap;

	const unsigned slot = MODULE_SLOT(m->id);

	if (mm && (slot < mm->alloc) && (mm->slots[slot] == m))
		mm->slots[slot] = NULL;

	prolog_unlock(m->pl);
	deinit_lock(&m->guard);
	TPL_free(m);
}

static void keyval_free(const void *key, const void *val, const void *p);

// For destroy_module/1: all but m's clauses, which have gone. Other threads
// can still be running in it, and its predicates, operators, files and
// goal expansions are looked up without a lock, so none of that is freed
// (module_destroy() does at exit) but left as no use, for the module that
// next takes m's place: what one holds is bounded by what it has had, not
// the times it was reused. A pointer still cached to a predicate finds it
// abolished, and so searches again (see match_head()), and once it is
// revived it is in m again, which a pointer cached for m's old name isn't,
// so match_head() checks that too. The blackboard is swapped under the
// lock it is always used under.

void module_empty(module *m)
{
	for (predicate *pr = list_front(&m->predicates); pr; pr = list_next(pr)) {
		pr->filename = "";
		pr->is_revived = true;
	}

	for (attribute *a = m->attrs; a; a = a->next)
		a->is_gone = true;

	m->pl->ops_gen++;
	sliter space, *iter = sl_first(m->ops, &space);
	op_table *opptr;

	while (sl_next(iter, (void**)&opptr)) {
		opptr->priority = 0;
		opptr->exported = false;
	}

	sl_done(iter);

	if (m->std_ops)
		memcpy(m->std_ops, g_ops, sizeof(g_ops));

	for (pi *g = m->gex_head; g; g = g->next)
		g->key.tag = TAG_EMPTY;

	m->wild_goal_expansion = false;

	for (loaded_file *ptr = m->loaded_files; ptr; ptr = ptr->next) {
		ptr->is_loaded = false;
		ptr->mtime = 0;
		ptr->parent = NULL;
		ptr->module = NULL;
	}

	skiplist *keyval = sl_create((void*)fake_strcmp, (void*)keyval_free, NULL);
	prolog_lock(m->pl);
	sl_destroy(m->keyval);
	m->keyval = keyval;
	m->idx_used = 0;						// under it too, as destroying another module rewrites this one's
	prolog_unlock(m->pl);
	sl_destroy(m->props);
	m->props = NULL;
}

// False if out of memory. Call with m's lock held.

bool module_declare_attribute(module *m, const char *name, unsigned arity)
{
	pl_idx name_off = new_atom(m->pl, name);

	if (name_off == ERR_IDX)
		return false;

	attribute *pl_atomic *last = &m->attrs, *a;

	while ((a = *last) != NULL) {
		if ((a->name_off == name_off) && (a->arity == arity)) {
			a->filename = load_filename(m);
			a->is_gone = false;
			return true;
		}

		last = &a->next;
	}

	if (!(a = TPL_calloc(1, sizeof(attribute))))
		return false;

	a->filename = load_filename(m);
	a->name_off = name_off;
	a->arity = arity;
	*last = a;
	return true;
}

bool module_declares(const module *m, const cell *attr, unsigned arity)
{
	for (const attribute *a = m->attrs; a; a = a->next) {
		if ((a->arity == arity) && is_named(attr, a->name_off) && !a->is_gone)
			return true;
	}

	return false;
}

bool module_has_attributes(const module *m)
{
	for (const attribute *a = m->attrs; a; a = a->next) {
		if (!a->is_gone)
			return true;
	}

	return false;
}

static void keyval_free(const void *key, const void *val, const void *p)
{
	TPL_free((void*)key);
	cell *c = (cell*)val;
	unshare_cells(c, c->num_cells);
	TPL_free((void*)val);
}

// A module uses a handful of others, so this doubles from small rather than
// reserving room for every module that could ever exist. Refusing at
// MAX_MODULES is new: the flat array was appended to with no check.

bool module_add_use(module *m, module *used)
{
	prolog_lock(m->pl);						// destroy_module/1 changes them under it
	unsigned n = 0;

	while ((n < m->idx_used) && (m->used[n] != used))
		n++;

	if ((n == m->idx_used) && (n >= m->used_alloc)) {
		const unsigned wanted = !n ? 8 : (n * 2) > MAX_MODULES ? MAX_MODULES : n * 2;
		used_block *tmp = n < wanted ? TPL_malloc(sizeof(used_block) + (wanted * sizeof(module*))) : NULL;

		if (!tmp) {
			prolog_unlock(m->pl);
			return false;
		}

		for (unsigned i = 0; i < n; i++)
			tmp->used[i] = m->used[i];

		tmp->prev = m->used_blocks;
		m->used_blocks = tmp;
		m->used_alloc = wanted;
		pl_publish_barrier();
		m->used = tmp->used;
	}

	if (n == m->idx_used) {
		m->used[n] = used;
		m->idx_used = n + 1;
	}

	prolog_unlock(m->pl);

	if (used != m)
		import_ops(m, used);

	return true;
}

// Slots are handed out monotonically, a reused module keeping its own, so
// the map only ever grows at the end, as far as the modules made need.
// Called under the prolog lock; see module_by_id() for why it never
// reallocs in place.

static bool modmap_set(prolog *pl, unsigned id, module *m)
{
	modmap *mm = pl->modmap;

	if (id >= (1U << MODULE_SLOT_BITS))
		return false;

	if (!mm || (id >= mm->alloc)) {
		unsigned wanted = mm ? mm->alloc * 2 : 16;

		while (wanted <= id)
			wanted *= 2;

		modmap *tmp = TPL_calloc(1, sizeof(modmap) + wanted * sizeof(module*));

		if (!tmp)
			return false;

		if (mm)
			memcpy(tmp->slots, mm->slots, mm->alloc * sizeof(module*));

		tmp->prev = mm;
		tmp->alloc = wanted;
		tmp->slots[id] = m;
		pl_publish_barrier();
		pl->modmap = tmp;
		return true;
	}

	mm->slots[id] = m;
	return true;
}

// Another id for m, as it is destroyed or made again. Those of a slot used up, it gets another slot, the old one's left
// to pl->gone_m, till half of them have gone. After that, 2 billion ids on, its own come round again. Call under the
// prolog lock.

void module_next_id(module *m)
{
	prolog *pl = m->pl;
	const uint32_t slot = MODULE_SLOT(m->id), next = pl->next_mod_id + 1;

	if (((m->id >> MODULE_SLOT_BITS) == (MODULE_USES - 1)) && (next < (1U << (MODULE_SLOT_BITS - 1)))
		&& modmap_set(pl, next, m)) {
		m->id = pl->next_mod_id = next;
		modmap_set(pl, slot, pl->gone_m);
	} else
		m->id += 1U << MODULE_SLOT_BITS;
}

// A module destroy_module/1 emptied, taken again rather than a new one
// made, so a program that makes and destroys modules, one a request say,
// holds as many as it has at once, not as many as it has ever made. It
// keeps its slot in the map and what module_empty() left in it.

static module *module_reuse(prolog *pl)
{
	prolog_lock(pl);
	module *m = pl->dead_modules;

	if (m) {
		pl->dead_modules = m->dead_next;
		module_next_id(m);				// again, for code that entered it as it was dead
	}

	prolog_unlock(pl);

	if (!m)
		return NULL;

	// Kept till module_create() is done with it, as another thread that found it before may yet wait for the lock

	prolog_lock_mod(pl, m);
	m->hdr.prev = m->hdr.next = NULL;
	m->dead_next = NULL;
	m->user_ops = m->prebuilt = m->from_file = false;
	m->make_public = m->loaded_properties = m->loading = m->error = false;
	m->ignore_vars = false;
	m->is_sandbox = m->is_library = m->is_taken = false;
	m->sandbox_tag = 0;
	return m;
}

// Made only by a call or assert to M:G, so a file declaring M takes it over (#3507 asserts clpz:monotonic first)

bool module_is_implicit(prolog *pl, const module *m)
{
	return !m->from_file && !m->prebuilt && (m != pl->user_m) && (m != pl->system_m);
}

// The module of that name, made if there is none, under a lock of its own, or two threads could each make one. Not
// called with a module's lock held, as making one takes the new one's.

module *module_need(prolog *pl, const char *name)
{
	if (pl->gone_m && !strcmp(name, pl->gone_m->name))
		return pl->gone_m;					// what code left in it names as its module, so not one to make

	const unsigned gen = pl->mods_gen;
	module *m = find_module(pl, name);

	if (m)
		return m;

	char *tmp = TPL_strdup(name);			// the atom table can move while we wait

	if (!tmp)
		return NULL;

	acquire_lock(&pl->create_guard);
	prolog_lock(pl);						// the list changes under it, so none is missed

	if (pl->mods_gen != gen)
		m = find_module(pl, tmp);

	prolog_unlock(pl);

	if (!m)
		m = module_create(pl, tmp);

	release_lock(&pl->create_guard);
	TPL_free(tmp);
	return m;
}

module *module_need_of(prolog *pl, const cell *c)
{
	if (!is_slice(c) && !is_bytes(c))
		return module_need(pl, _C_STR(pl, c));

	char *name = _DUP_SLICE(pl, c);
	module *m = name ? module_need(pl, name) : NULL;
	TPL_free(name);
	return m;
}

// Out of memory, one that was made before is buried again, as others can still point to it

static module *module_drop(module *m, bool is_reused)
{
	prolog *pl = m->pl;
	prolog_unlock_mod(pl, m);

	if (!is_reused) {
		module_destroy(m);
		return NULL;
	}

	prolog_lock(pl);
	m->is_destroyed = true;
	m->dead_next = pl->dead_modules;
	pl->dead_modules = m;
	prolog_unlock(pl);
	return NULL;
}

// NULL if out of memory

module *module_create(prolog *pl, const char *name)
{
	pl->ops_gen++;
	const unsigned failures = alloc_failures();
	module *m = module_reuse(pl);
	const bool is_reused = m != NULL;

	if (!m) {
		if (!(m = TPL_calloc(1, sizeof(module))))
			return NULL;

		init_lock(&m->guard);
		m->pl = pl;
		prolog_lock(pl);
		m->id = ++pl->next_mod_id;
		bool mapped = modmap_set(pl, m->id, m);
		prolog_unlock(pl);

		if (!mapped) {					// unmapped, its code would find no module on return
			deinit_lock(&m->guard);
			TPL_free(m);
			return NULL;
		}

		prolog_lock_mod(pl, m);			// as module_reuse() does
	}

	// In place, so a thread still reading the old name of a reused one finds text there

	if (strlen(name) < sizeof(m->short_name))
		m->name = strcpy(m->short_name, name);
	else
		m->name = set_known(m, name);

	m->name_idx = new_atom(pl, name);
	pl_publish_barrier();				// see named_module_id()
	m->is_destroyed = false;
	m->flags = (prolog_flags){.unknown = UNK_ERROR, .syntax_error = UNK_ERROR, .double_quote_chars = true, .character_escapes = true};
	m->error = false;

	if (!m->index) {
		m->keyval = sl_create((void*)fake_strcmp, (void*)keyval_free, NULL);
		m->ops = sl_create((void*)fake_strcmp, NULL, NULL);
		m->defops = sl_create((void*)fake_strcmp, NULL, NULL);

		if (strcmp(name, "system")) {
			m->std_ops = TPL_malloc(sizeof(g_ops));

			if (!m->std_ops)
				return module_drop(m, is_reused);

			memcpy(m->std_ops, g_ops, sizeof(g_ops));

			for (op_table *ptr = m->std_ops; ptr->name; ptr++) {
				note_op_name(pl, ptr->name);
				sl_app(m->defops, ptr->name, ptr);
			}
		}

		m->index = sl_create(predicate_cmpkey, NULL, m);
		m->p = parser_create(m);
	}

	if (alloc_failures() != failures)
		return module_drop(m, is_reused);

	m->p->flags = m->flags;
	set_multifile_in_db(m, "$predicate_property", 3);
	set_dynamic_in_db(m, "$predicate_property", 3);		// as in user: a reader holds it, so purging a property waits

	parser *p = parser_create(m);
	if (p) {
		p->is_consulting = true;
		process_module(p->m);
		parser_destroy(p);
	}

	if (!m->name || (m->name_idx == ERR_IDX) || !m->p || m->error || !p)
		return module_drop(m, is_reused);

	set_discontiguous_in_db(m, "term_expansion", 2);
	set_discontiguous_in_db(m, "goal_expansion", 2);
	set_discontiguous_in_db(m, "$directive", 2);

	set_multifile_in_db(m, "term_expansion", 2);
	set_multifile_in_db(m, "goal_expansion", 2);
	set_multifile_in_db(m, "$directive", 2);

	set_dynamic_in_db(m, "term_expansion", 2);
	set_dynamic_in_db(m, "goal_expansion", 2);
	set_dynamic_in_db(m, "$directive", 2);

	if (alloc_failures() != failures)
		return module_drop(m, is_reused);

	memcpy(&m->made_flags, &m->flags, sizeof(prolog_flags));
	pl_publish_barrier();				// find_module() walks the list unlocked
	prolog_lock(pl);
	list_push_back(&pl->modules, m);
	pl->mods_gen++;
	prolog_unlock(pl);
	prolog_unlock_mod(pl, m);
	return m;
}
