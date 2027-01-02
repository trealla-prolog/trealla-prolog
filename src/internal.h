#pragma once

#include <assert.h>
#include <ctype.h>
#include <limits.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdbool.h>
#include <inttypes.h>

#ifndef USE_FFI
#define USE_FFI 0
#endif

#ifndef USE_OPENSSL
#define USE_OPENSSL 0
#endif

#ifndef USE_MBEDTLS
#define USE_MBEDTLS 0
#endif

#ifndef USE_THREADS
#define USE_THREADS 0
#endif

#include "tpl_features.h"

#if USE_THREADS
#include <pthread.h>
#include <unistd.h>
#endif

// For a result that says whether there was memory: gcc and clang warn where it is not looked at

#if defined(__GNUC__) || defined(__clang__)
#define MUST_CHECK __attribute__((warn_unused_result))
#else
#define MUST_CHECK
#endif

typedef double pl_flt;
typedef intmax_t pl_int;
typedef uintmax_t pl_uint;
typedef uint32_t pl_idx;
typedef uint32_t pl_ctx;

#define PL_INT_MAX INTMAX_MAX
#define PL_INT_MIN INTMAX_MIN

#if (__STDC_VERSION__ >= 201112L) && USE_THREADS
#include <stdatomic.h>
#define pl_atomic _Atomic

// Make a new structure visible before the pointer that reveals it.
// Writer-side only: the reader's address dependency orders its own
// loads. skiplist.c has its own copy, not including this header.

#define pl_publish_barrier() atomic_thread_fence(memory_order_release)

// Read an atomic pointer before what isn't reached through it but was written ahead of it

#define pl_load_acquire(p) atomic_load_explicit(&(p), memory_order_acquire)
#else
#define pl_atomic volatile
#define pl_publish_barrier() ((void)0)
#define pl_load_acquire(p) (p)
#endif

// Aligned as GCC 11 on 32-bit x86 aligns an _Atomic one anyway, which keeps it from noting that change (-Wpsabi)
typedef pl_atomic int64_t pl_refcnt __attribute__((aligned(8)));

#include "list.h"
#include "skiplist.h"
#include "threads.h"
#include "trealla.h"
#include "utf8.h"
#include "stringbuf.h"

#include "imath/imath.h"
#include "imath/imrat.h"

#if defined(_WIN32) || defined(__wasi__)
char *realpath(const char *path, char resolved_path[PATH_MAX]);
#endif

// This MinGW target's errno.h has EAGAIN but not EWOULDBLOCK - on every
// other platform here the two are either the same value or both defined,
// so alias rather than special-case every errno==EAGAIN||EWOULDBLOCK check.
#if defined(_WIN32) && !defined(EWOULDBLOCK)
#include <errno.h>
#define EWOULDBLOCK EAGAIN
#endif

// Sentinel Value
#define ERR_IDX (~(pl_idx)0)

enum { LIMIT_BUDGET = 1, LIMIT_STACK = 2 };		// why a sandbox's actor is ended: query's limit_out
#define IDX_MAX (ERR_IDX-1)
#define CTX_NUL (ERR_IDX-1)

#define MAX_SMALL_STRING ((sizeof(void*)*2)-1)
#define MAX_VAR_POOL_SIZE 16000
#define MAX_ARITY UINT32_MAX
#define MAX_PROCEDURE_ARITY UINT8_MAX
#define MAX_IF_DEPTH 256
#define MAX_VARS 1024
#define MAX_QUEUES 256
#define MAX_MODULES 1024
#define MAX_IGNORES (1024*8)
#define MAX_CYCLE_VARS 64		// named cycle entries in one answer, see cycle_vars
#define MAX_TABS 64000
#define MAX_THREADS 2048
#define MAX_ACTUAL_THREADS MAX_THREADS
#define MAX_STREAM_BUFLEN 1024

#ifndef MAX_STREAMS
#if TPL_FREESTANDING
#define MAX_STREAMS 16
#else
#define MAX_STREAMS 1024
#endif
#endif

#define MAX_OF(a,b) (a) > (b) ? (a) : (b)
#define MIN_OF(a,b) (a) < (b) ? (a) : (b)

// Primary type...

#define is_var(c) ((c)->tag == TAG_VAR)
#define is_interned(c) ((c)->tag == TAG_INTERNED)
#define is_cstring(c) ((c)->tag == TAG_CSTR)
#define is_integer(c) ((c)->tag == TAG_INT)
#define is_float(c) ((c)->tag == TAG_FLOAT)
#define is_rational(c) ((c)->tag == TAG_RATIONAL)
#define is_indirect(c) ((c)->tag == TAG_INDIRECT)
#define is_blob(c) ((c)->tag == TAG_BLOB)
#define is_foreign(c) (is_blob(c) && ((c)->flags & FLAG_BLOB_FOREIGN))
#define is_end(c) ((c)->tag == TAG_END)

// Derived type...

#define is_iso_atom(c) ((is_interned(c) || is_cstring(c)) && !get_arity(c))
#define is_iso_list(c) (is_interned(c) && (get_arity(c) == 2) && ((c)->val_off == g_dot_s))
#define is_smallint(c) (is_integer(c) && !((c)->flags & FLAG_INT_BIG))
#define is_bigint(c) (is_integer(c) && ((c)->flags & FLAG_INT_BIG))
#define is_boolean(c) ((is_interned(c) && !get_arity(c) && (((c)->val_off == g_true_s) || ((c)->val_off == g_false_s))))
#define is_atom(c) ((is_interned(c) && !get_arity(c)) || is_cstring(c))
#define is_string(c) (is_cstring(c) && ((c)->flags & FLAG_CSTR_STRING))
#define is_codes(c) (is_string(c) && ((c)->flags & FLAG_CSTR_CODES))
#define is_bytes(c) (is_string(c) && ((c)->flags & FLAG_CSTR_BYTES))
#define is_managed(c) ((c)->flags & FLAG_MANAGED)
#define is_cstr_blob(c) (is_cstring(c) && ((c)->flags & FLAG_CSTR_BLOB))
#define is_slice(c) (is_cstr_blob(c) && ((c)->flags & FLAG_CSTR_SLICE))
#define is_strbuf(c) (is_cstr_blob(c) && !((c)->flags & FLAG_CSTR_SLICE))
#define is_list(c) (is_iso_list(c) || is_string(c))
#define is_nil(c) (is_interned(c) && !get_arity(c) && ((c)->val_off == g_nil_s))
#define is_anon(c) ((c)->flags & FLAG_VAR_ANON)
#define is_builtin(c) (is_interned(c) && (c)->flags & FLAG_INTERNED_BUILTIN)
#define is_evaluable(c) (is_interned(c) && ((c)->flags & FLAG_INTERNED_EVALUABLE))
#define is_tail_call(c) ((c)->flags & FLAG_INTERNED_TAIL_CALL)
#define is_temporary(c) ((c)->flags & FLAG_VAR_TEMPORARY)
#define is_void(c) ((c)->flags & FLAG_VAR_VOID)
#define is_first_occurrence(c) ((c)->flags & FLAG_VAR_FIRST)
#define is_global(c) ((c)->flags & FLAG_VAR_GLOBAL)
#define is_ground(c) (is_interned(c) && ((c)->flags & FLAG_INTERNED_GROUND))	// the bit is FLAG_VAR_TEMPORARY on a variable
#define is_ref(c) (is_var(c) && ((c)->flags & FLAG_VAR_REF))
#define is_op(c) (((c)->flags & 0xE000) ? true : false)
#define is_callable(c) (is_interned(c) || (is_cstring(c) && !is_string(c)))
#define is_compound(c) (is_interned(c) && get_arity(c))
#define is_structure(c) (is_compound(c) || is_string(c))
#define is_number(c) (is_integer(c) || is_float(c) || is_rational(c))
#define is_atomic(c) (is_atom(c) || is_number(c))
#define is_iso_atomic(c) (is_iso_atom(c) || is_number(c))
#define is_nonvar(c) !is_var(c)

#define get_list_head(c) ((c) + 1)
#define get_list_tail(c) (get_list_head(c) + get_list_head(c)->num_cells)

#define get_float(c) (c)->val_float
#define set_float(c,v) (c)->val_float = (v)
#define set_smallint(c,v) (c)->val_int = (v)

// Only for a cell known to be a small integer: a bigint's gives its pointer, which a DEBUG build stops at. A builtin
// reads an argument with GET_INT(), see builtins.h.

#ifdef DEBUG
#define get_smallint(c) check_smallint(c, __FILE__, __LINE__)->val_int
#define get_smalluint(c) check_smallint(c, __FILE__, __LINE__)->val_uint
#else
#define get_smallint(c) (c)->val_int
#define get_smalluint(c) (c)->val_uint
#endif

#define set_smalluint(c,v) (c)->val_uint = (v)
#define get_voidptr(c) (c)->val_voidptr
#define get_arity(c) (is_interned(c) ? (c)->arity : (uint32_t)(c)->small_arity)
#define set_arity(c,v) do { \
	if (is_interned(c)) { \
		(c)->small_arity = 0; \
		(c)->arity = (uint32_t)(v); \
	} else \
		(c)->small_arity = (uint8_t)(v); \
} while (0)

#define neg_bigint(c) (c)->val_bigint->ival.sign = MP_NEG
#define neg_smallint(c) (c)->val_int = -llabs((c)->val_int)
#define neg_float(c) (c)->val_float = -fabs((c)->val_float)

#define is_zero(c) (is_bigint(c) ?							\
	mp_int_compare_zero(&(c)->val_bigint->ival) == 0 :		\
	is_smallint(c) ? get_smallint(c) == 0 :					\
	is_float(c) ? get_float(c) == 0.0 : false)

#define is_negative(c) (is_bigint(c) ?						\
	(c)->val_bigint->ival.sign == MP_NEG :					\
	is_smallint(c) ? get_smallint(c) < 0 :					\
	is_float(c) ? get_float(c) < 0.0 : false)

#define is_positive(c) (is_bigint(c) ?						\
	mp_int_compare_zero(&(c)->val_bigint->ival) > 0 :		\
	is_smallint(c) ? get_smallint(c) > 0 :					\
	is_float(c) ? get_float(c) > 0.0 : false)

#define is_not_less_than_zero(c) (is_bigint(c) ?			\
	mp_int_compare_zero(&(c)->val_bigint->ival) >= 0 :		\
	is_smallint(c) ? get_smallint(c) >= 0 :					\
	is_float(c) ? get_float(c) >= 0.0 : false)


extern char *g_global_atoms;

typedef struct {
	pl_refcnt refcnt;
	size_t len;
	char cstr[];	// 'len+1' bytes
} strbuf;

typedef struct {
	pl_refcnt refcnt;
	union { mpz_t ival; mpq_t irat; };
} bigint;

// A foreign handle: its object's address in ptr, its type's atom in type, dead once free(Type) freed the object.

typedef struct {
	pl_refcnt refcnt;
	char *ptr, *ptr2;
	pl_idx type;
	bool dead;
} blob;

#define _CSTRING_STR(c) 										\
	( is_strbuf(c) ? ((c)->val_strb->cstr + (c)->strb_off)		\
	: is_slice(c) ? (c)->val_str								\
	: (char*)(c)->val_chr										\
	)

#define _CSTRING_LEN(c) 										\
	( is_strbuf(c) ? (c)->strb_len								\
	: is_slice(c) ? (c)->str_len								\
	: (c)->chr_len												\
	)

#define _C_STR(pl,c) 											\
	( !is_cstring(c) ? (g_global_atoms + (c)->val_off)			\
	: _CSTRING_STR(c) 											\
	)

#define _C_STRLEN(pl,c) 										\
	( !is_cstring(c) ? strlen(g_global_atoms + (c)->val_off)	\
	: _CSTRING_LEN(c)											\
	)

#define C_STR(x,c) _C_STR((x)->pl, c)
#define C_STRLEN(x,c) _C_STRLEN((x)->pl, c)
#define C_STRLEN_UTF8(c) substrlen_utf8(C_STR(q, c), C_STRLEN(q, c))

#define GET_POOL(x,off) (g_global_atoms + (off))

#define _CMP_SLICE(pl,c,str,len) slicecmp(_C_STR(pl, c), _C_STRLEN(pl, c), str, len)
#define _CMP_SLICE2(pl,c,str) slicecmp2(_C_STR(pl, c), _C_STRLEN(pl, c), str)
#define _CMP_SLICES(pl,c1,c2) slicecmp(_C_STR(pl, c1), _C_STRLEN(pl, c1), _C_STR(pl, c2), _C_STRLEN(pl, c2))
#define _DUP_SLICE(pl,c) dup_text(pl, c, NULL)

#define CMP_STRING_TO_CSTRN(x,c,str,len) _CMP_SLICE((x)->pl, c, str, len)
#define CMP_STRING_TO_CSTR(x,c,str) _CMP_SLICE2((x)->pl, c, str)
#define CMP_STRING_TO_STRING(x,c1,c2) _CMP_SLICES((x)->pl, c1, c2)
#define DUP_STRING(x,c) _DUP_SLICE((x)->pl, c)

// If changing the order of these: see unify.c dispatch table

enum {
	TAG_EMPTY=0,
	TAG_VAR=1,
	TAG_INTERNED=2,
	TAG_CSTR=3,
	TAG_INT=4,
	TAG_FLOAT=5,
	TAG_RATIONAL=6,
	TAG_INDIRECT=7,
	TAG_BLOB=8,
	TAG_END=9,
	TAG_POISON=15						// a global region cell the collector found unreachable, in GC_DEBUG builds
};

enum {
	FLAG_INT_HANDLE=1<<0,
	FLAG_INT_STREAM=1<<1,
	FLAG_INT_THREAD=1<<2,
	FLAG_INT_ENGINE=1<<3,
	FLAG_INT_BIG=1<<5,
	FLAG_INT_TABLE=1<<6,

	FLAG_CSTR_BLOB=1<<0,
	FLAG_CSTR_SLICE=1<<1,
	FLAG_CSTR_STRING=1<<2,				// string of chars
	FLAG_CSTR_CODES=1<<3,				// string of codes
	FLAG_CSTR_BYTES=1<<4,				// walk the bytes, don't decode UTF-8

	FLAG_VAR_ANON=1<<0,
	FLAG_VAR_REF=1<<1,
	FLAG_VAR_CYCLIC=1<<2,
	FLAG_VAR_GLOBAL=1<<3,
	FLAG_VAR_TEMPORARY=1<<4,
	FLAG_VAR_FIRST=1<<5,				// first occurrence in the clause, alone in its head or compiled =/2
	FLAG_VAR_VOID=1<<6,

	FLAG_HANDLE_DLL=1<<0,
	FLAG_HANDLE_FUNC=1<<1,

	FLAG_BLOB_SREGEX=1<<0,
	FLAG_BLOB_FOREIGN=1<<1,
	FLAG_BLOB_HASH=1<<2,				// a crypto_context_new/2 context

	FLAG_INTERNED_TAIL_CALL=1<<0,
	FLAG_INTERNED_FIRST_VARS=1<<1,		// a compiled =/2 with FLAG_VAR_FIRST variables
	FLAG_INTERNED_BUILTIN=1<<2,
	FLAG_INTERNED_EVALUABLE=1<<3,
	FLAG_INTERNED_GROUND=1<<4,
	FLAG_INTERNED_CYCLES=1<<5,			// the image of a cyclic term, see cyclic_to_tmp()
	FLAG_INTERNED_CLAUSE_CUT=1<<6,		// a continuation's !/0 that was a clause's own, see close_cont_cuts()

	FLAG_LIVE=1<<10,					// used by bb_b_put/2
	FLAG_MANAGED=1<<11,					// any ref-counted object
	FLAG_END=1<<12						// DO NOT USE
};

// The OP types are stored in the high 4 bits of the flag (12-15)
// and only used during parsing

#define	OP_FX 1
#define	OP_FY 2
#define	OP_XF 3
#define	OP_YF 4
#define	OP_YFX 5
#define	OP_XFX 6
#define	OP_XFY 7

#define IS_PREFIX(op) (((op) == OP_FX) || ((op) == OP_FY))
#define IS_POSTFIX(op) (((op) == OP_XF) || ((op) == OP_YF))
#define IS_INFIX(op) (((op) == OP_XFX) || ((op) == OP_XFY) || ((op) == OP_YFX))
#define IS_XF(op) ((op) == OP_XF)
#define IS_YF(op) ((op) == OP_YF)

#define is_prefix(c) IS_PREFIX(GET_OP(c))
#define is_postfix(c) IS_POSTFIX(GET_OP(c))
#define is_infix(c) IS_INFIX(GET_OP(c))

#define is_fx(c) (GET_OP(c) == OP_FX)
#define is_fy(c) (GET_OP(c) == OP_FY)
#define is_xf(c) (GET_OP(c) == OP_XF)
#define is_yf(c) (GET_OP(c) == OP_YF)
#define is_yfx(c) (GET_OP(c) == OP_YFX)
#define is_xfx(c) (GET_OP(c) == OP_XFX)
#define is_xfy(c) (GET_OP(c) == OP_XFY)

#define SET_OP(c,op) (CLR_OP(c), (c)->flags |= (((uint16_t)(op)) << 12))
#define CLR_OP(c) ((c)->flags &= ~((uint16_t)(0xF) << 12))
#define GET_OP(c) (((c)->flags >> 12) & 0xF)
#define IS_OP(c) (GET_OP(c) != 0)

typedef struct module_ module;
typedef struct modmap_ modmap;
typedef struct query_ query;
typedef struct predicate_ predicate;
typedef struct rule_ rule;
typedef struct cell_ cell;
bool is_named(const cell *c, pl_idx off);
typedef struct clause_ clause;
typedef struct trail_ trail;
typedef struct trail_page_ trail_page;
typedef struct choice_page_ choice_page;
typedef struct slot_page_ slot_page;
typedef struct frame_page_ frame_page;
typedef struct frame_ frame;
typedef struct parser_ parser;
typedef struct load_ load;
typedef struct page_ page;
typedef struct stream_ stream;
typedef struct ws_state_ ws_state;
typedef struct capture_ capture;
typedef struct slot_ slot;
typedef struct choice_ choice;
typedef struct run_state_ run_state;
typedef struct prolog_flags_ prolog_flags;

// A term handed to an embedder through src/trealla.h. Owned by the
// query, invalidated by pl_redo/pl_done - see the header.

struct pl_term_ {
	struct query_ *q;
	cell *c;
	pl_ctx ctx;
};

typedef struct {
	cell *queue;
	pl_idx qp, q_size;
} qbuf;

typedef struct builtins_ builtins;
typedef struct scheduler_ scheduler;

// Using a fixed-size cell allows having arrays of cells, which is
// basically what a Term is. A compound is a variable length array of
// cells, the length specified by 'num_cells' field in the 1st cell.
// A cell is a tagged union.
// The size should be 24 bytes... (1 + 2) * 8

struct cell_ {

	// 1 * 8 = 8 bytes

	uint8_t tag;
	uint8_t small_arity;				// used by strings/CSTR callables
	uint16_t flags;

	union {
		uint32_t num_cells;				// number of cells
		uint32_t mid;					// used with TAG_EMPTY
	};

	// 2 * 8 = 16 bytes.

	union {

		void *val_voidptr;
		pl_uint val_uint;
		pl_int val_int;
		pl_flt val_float;
		bigint *val_bigint;
		blob *val_blob;
		uint16_t priority;				// used during parsing

		struct {
			uint8_t	chr_len;
			char val_chr[MAX_SMALL_STRING];
		};

		struct {
			strbuf *val_strb;			// ref-counted string
			uint32_t strb_off;			// ... offset
			uint32_t strb_len;			// ... length
		};

		struct {
			char *val_str;				// static string
			uint64_t str_len;			// ... length
		};

		struct {
			union {
				predicate *match;		// used with TAG_INTERNED
				builtins *bif_ptr;		// used with TAG_INTERNED
				cell *tmp_attrs;		// used with TAG_VAR in copy_term
				cell *val_ptr;			// used with TAG_INDIRECT
				cell *val_attrs;		// used with TAG_EMPTY in slot
			};

			union {
				uint32_t var_num;		// used with TAG_VAR
				uint32_t arity;			// used with TAG_INTERNED
			};

			union {
				uint32_t val_off;		// used with TAG_INTERNED / TAG_VAR -FLAG_VAR_REF
				pl_ctx val_ctx;			// used with TAG_INDIRECT / TAG_VAR +FLAG_VAR_REF
			};
		};

		struct {
			cell *ret_instr;			// used with TAG_EMPTY in call
			union {
				uint64_t chgen;			// saves choice generation
				const rule *owner;		// with no ret_instr, the clause this ends, if one in the database
			};
		};
	};
};

#ifdef DEBUG
static inline const cell *check_smallint(const cell *c, const char *file, int line)
{
	if (is_smallint(c))
		return c;

	fprintf(stderr, "Error: not a small integer (tag %u), %s:%d\n", (unsigned)c->tag, file, line);
	abort();
}
#endif

// Integer c against bounds, a bigint being past any of them on its own side.

static inline bool int_below(const cell *c, pl_int min)
{
	return is_bigint(c) ? is_negative(c) : get_smallint(c) < min;
}

static inline bool int_above(const cell *c, pl_int max)
{
	return is_bigint(c) ? !is_negative(c) : get_smallint(c) > max;
}

static inline bool is_int_in(const cell *c, pl_int min, pl_int max)
{
	return is_integer(c) && !int_below(c, min) && !int_above(c, max);
}

static inline pl_int clamp_int(const cell *c, pl_int min, pl_int max)
{
	return int_below(c, min) ? min : int_above(c, max) ? max : get_smallint(c);
}

typedef struct {
	uint64_t u1, u2;					// TODO: proper uuid's
} uuid;

struct clause_ {
	cell *pl_atomic alt;				// the body as compiled, set last as other threads can be running the clause
	pl_idx cidx, num_allocated_cells;
	unsigned num_vars;
	uint64_t arg_sig[3];				// summaries of three head arguments (see choose_sig_args); 0 matches anything
	bool is_first_cut:1;
	bool is_unique:1;
	bool is_fact:1;
	bool is_deleted:1;
	bool is_purgeable:1;				// a fact whose head holds no compound: see purge_reclaimed()
	bool is_touch_tracked:1;			// made in a dynamic predicate, so every match marks it: see touch_rule()
	bool is_indexed:1;					// linked into pr's current index: its key chains or overflows
	bool is_after:1;					// came after those of the file being reloaded: see unload_clauses()
	cell cells[];						// 'num_allocated_cells'
};

struct rule_ {
	lnode hdr;							// must be first
	predicate *owner;
	rule *prev, *next;
	rule *kprev[2], *knext[2];			// this clause's key chains in idx1 and idx2, in database order
	const char *filename;
	uint64_t db_id, matched, attempted, tcos;
	uint64_t dbgen_created, dbgen_retracted;
	uint64_t touch_qid, touch_at;		// the query that first bound into its cells (qid+1), and its push clock then;
										// on pl->retained, touch_at is the first qid it need not wait for
	unsigned line_num_start, line_num_end;
	clause cl;
};

// Note: use head/tail as an entry can't be on two intrusive lists

struct predicate_ {
	lnode hdr;							// must be first
	predicate *alias;
	rule *head, *tail;
	module *m;
	skiplist *idx1, *idx2;				// one entry per distinct atomic key, holding its key chain (keyhead)
	skiplist *ovf1, *ovf2;				// the other keys, one entry per clause, as idx1/idx2 were
	skiplist *idx3;					// arg1 and idx2_arg together; built on demand, see find_key()
	skiplist *idx3_old;					// one assert_commit() dropped with readers inside, freed by reclaim_predicate()
	const char *filename;
	cell *meta_args;
	list dirty, delinked;				// retracted but still in the chain; out of the chain, not yet freed
	cell key;
	pl_refcnt refcnt, cnt, db_id;
	uint32_t mid;						// m's id when it was made, for its clauses to run in
	unsigned max_vars, idx2_arg;
	unsigned idx3_want;					// lookups that would have used a composite index
	uint8_t sig_args[3];				// the head arguments clause signatures summarise, if sig_custom
	pl_atomic bool sig_chosen;			// choose_sig_args() has run; set unlocked on the read path, so not in the bitfield word
	uint64_t drain_gen;					// a drain in progress: readers that entered before this generation
	int64_t drain_old;					// and how many of them are still inside
	bool is_reload:1;
	bool is_builtin:1;
	bool is_public:1;
	bool is_dynamic:1;
	bool is_thread_local:1;					// thread_local/1: each thread's clauses are in its own shadow
	bool is_meta_predicate:1;
	bool is_multifile:1;
	bool is_discontiguous:1;
	bool is_abolished:1;
	bool is_revived:1;						// was in a module destroy_module/1 emptied: see match_in_view()
	bool is_noindex:1;
	bool needs_index:1;
	bool has_rules:1;					// a clause has a body, so it waits for the larger index threshold
	bool no_idx3:1;						// a clause has a variable in a key argument
	bool is_check_directive:1;
	bool is_processed:1;
	bool is_var_in_head:1;
	bool is_var_in_first_arg:1;
	bool is_open_first_arg:1;			// a first argument has a variable inside, as in f(_)
	bool is_var_in_idx2_arg:1;
	bool is_iso:1;
	bool is_dirty:1;
	bool is_incremental:1;
	bool sig_custom:1;
	bool is_static_noted:1;				// its static property is recorded
	bool is_bif_override:1;				// consulted clauses that take over a non-ISO C builtin
	bool is_undeclared:1;				// its file was unloaded, and what it declared there isn't declared again yet
	bool has_unique:1;					// check_unique() marked a clause, which an append may make stale
	bool is_tabled:1;					// its clauses are its worker's, tbl_worker (see tbl_worker_of())
	bool tbl_specs:1;					// and its wrapper gives start_tabling/3 the table's modes and options
	bool is_tbl_worker:1;				// a wrapper calls it, from module tabling
	pl_idx tbl_worker;
	uint64_t last_modified;
};

// The tail of a builtins initialiser. Shorter without FFI, because the
// argument-type arrays and libffi handles are not in the struct at all then.

#if USE_FFI
#define BLAH false, false, {0}, {0}, 0, NULL, NULL, NULL, NULL, NULL, NULL, NULL
#else
#define BLAH false, false, NULL, NULL, NULL, NULL
#endif

#define MAX_FFI_ARGS 64

struct builtins_ {
	const char *name;
	unsigned arity;
	bool (*fn)(query*);
	const char *help;
	bool iso;
	bool evaluable;
	bool ffi;
	bool via_directive;

	// FFI argument metadata, and only that. At MAX_FFI_ARGS of 64 these two
	// arrays are 576 bytes - 85% of the whole struct - carried by every
	// builtin in every table whether or not the build has any FFI. Leaving
	// them out where USE_FFI is off takes about 290KB off a freestanding
	// image without removing a single predicate. Nothing outside
	// src/bif_ffi.c reads them.

#if USE_FFI
	uint8_t types[MAX_FFI_ARGS];
	const char *names[MAX_FFI_ARGS];
	uint8_t ret_type;
	void *ffi_ret_type;
	const char *ret_name;
#endif

	module *m;
	char *desc;
	char *help2;
	char *help_alt;

#if USE_FFI
	// Pre-compiled libffi call interface, built once at registration.
	// void* so this header doesn't have to drag in ffi.h. NULL means
	// the signature can't be pre-compiled (it returns a struct) and
	// the cif is built per call as before.

	void *cif;
#endif
};

typedef struct {
	const char *name;
	unsigned specifier;
	unsigned priority;
	bool exported;						// in its module's export list, so seen by importers
	bool changed;						// a standard operator op/3 has redefined, or removed, here
} op_table;

// Where *ctx* is the context of the var
// And *var_num* is the slot within that context

struct trail_ {
	cell *attrs;
	pl_ctx val_ctx;
	uint32_t var_num;
};

// An entry with this bit in var_num records a frame's slot layout, not a binding: its old actual_slots in the other bits, its old overflow run in attrs.
#define TRAIL_FRAME_LAYOUT (1U << 31)
#define is_frame_layout(tr) ((tr)->var_num & TRAIL_FRAME_LAYOUT)

// With this one too it is instead how far a cut in the frame reached: the top of that generation in the other bits, the rest in attrs.
#define TRAIL_FRAME_CHGEN (1U << 30)
#define is_frame_chgen(tr) (((tr)->var_num >> 30) == 3)

// A dead entry, blanked in place as removing it moves the rest: a layout naming no frame, which walkers pass over.
// An entry whose attrs carry this bit records an attributed variable moving to a global slot, not a binding:
// backtracking restores the variable and its attributes, but hooks pass it over.
#define TRAIL_MOVE_BIT ((uintptr_t)1)
#define is_move_trail(tr) ((uintptr_t)(tr)->attrs & TRAIL_MOVE_BIT)
#define trail_attrs(tr) ((cell*)((uintptr_t)(tr)->attrs & ~TRAIL_MOVE_BIT))

#define kill_trail(tr) ((tr)->val_ctx = CTX_NUL, (tr)->var_num = TRAIL_FRAME_LAYOUT, (tr)->attrs = NULL)
#define is_dead_trail(tr) (((tr)->val_ctx == CTX_NUL) && is_frame_layout(tr))

struct trail_page_ {
	trail_page *prev, *next;
	trail *entries;
	pl_idx base, page_size;
};

// Where *c* is the (possibly) instantiated cell in the current frame (visit stamps are kept beside, see get_vgen)

struct slot_ {
	cell c;
};

// Where *prev* is the previous frame
// Where *initial_slots* is the number allocated
// Where *actual_slots* is the number allocated+created
// Where *base* is the offset to first slot in use
// Where *op* is the offset to first overflow slot in use
// Where *chgen* is the choice generation that created this frame

struct frame_ {
	cell *instr;
	uint64_t dbgen, chgen;
	slot *slots, *ovf;					// initial and create_vars() runs, the first page's start standing in for index 0
	uint32_t mid;						// the module to go back to when this call returns, by id as an instruction holds it
	uint32_t hp_num, initial_slots, actual_slots;
	pl_idx hp;
	pl_idx tp;							// the trail's top when this frame's call began: entries naming its slots lie above
	pl_ctx prev;
	bool no_recov:1;
	bool heap_pinned:1;
	bool holds_managed:1;				// a slot was given a counted value: release_frames() reads no other frame's
	uint8_t tail_vetoes:4;				// tail calls in a row head unification vetoed, the last of them this frame's
	uint16_t trails;					// no fewer than the trail entries above tp naming it; sticks at UINT16_MAX
};

// A slot of frame f, at ctx, was given a counted value: release_frames() has to look at it if backtracking discards it
#define note_managed_slot(q, f, ctx) do { (f)->holds_managed = true; if ((ctx) >= (q)->managed_hi) (q)->managed_hi = (ctx) + 1; } while (0)

#define FRAME_PAGE_SHIFT 7
#define FRAME_PAGE_SIZE (1U << FRAME_PAGE_SHIFT)

// The global store: frames 1 to MAX_GLOBAL_CHUNKS, each chunk twice the last, older than every stack frame and reclaimed
// only by backtracking. A term escaping into an older variable moves its variables there (docs/DESIGN-global-vars.md).

#define MAX_GLOBAL_CHUNKS 20
#define GLOBAL_CHUNK_SLOTS 1024
#define FIRST_STACK_FRAME (MAX_GLOBAL_CHUNKS + 1)
#define NO_NAME_CTX ((pl_ctx)~0U)					// a name table entry with no slot to follow
#define GLOBAL_NAME_BASE (1U << 30)				// where a global variable's number starts when printed, as _G<n>
#define KEPT_CTX 1							// what a copied block is paired with: permanent, and not frame 0, whose query variables it would pass for

static inline bool is_permanent_ctx(pl_ctx ctx) { return ctx < FIRST_STACK_FRAME; }
static inline bool is_global_ctx(pl_ctx ctx) { return (ctx - 1) < MAX_GLOBAL_CHUNKS; }	// frames 1 to MAX_GLOBAL_CHUNKS, not frame 0
static inline pl_idx global_index(pl_ctx ctx, unsigned var_num) { return GLOBAL_CHUNK_SLOTS * ((1U << (ctx - 1)) - 1) + var_num; }	// as counted by g_used
static inline pl_idx stack_frames(pl_idx fp) { return fp > MAX_GLOBAL_CHUNKS ? fp - MAX_GLOBAL_CHUNKS : fp; }	// frame 0 and the stack

struct run_state_ {
	predicate *pr;
	uint64_t pr_dbgen;					// the generation pr was entered at, for leave_predicate()'s drains, or 0 if static
	cell *instr;
	rule *dbe;
	sliter *iter;
	module *m;

	union {
		struct {
			cell *key;
			pl_ctx key_ctx;
			bool karg1_is_ground:1, karg2_is_ground:1, karg3_is_ground:1,
			karg1_is_atomic:1, karg2_is_atomic:1, karg3_is_atomic:1,
			key_args_checked:1, iter_single:1,
			kchain:1, kchain2:1;		// dbe walks a key chain (idx2's if kchain2), not pr->head
		};
		struct { uint64_t uv1, uv2; };
		struct { int64_t v1, v2; };
		struct { cell *c; pl_ctx c_ctx; };
		int64_t cnt;
	};

	uint64_t cpu_time;
	slot *sp;
	slot_page *sp_page;
	pl_idx fp, hp, cp, tp, hp_num, qnum;
	pl_idx g_used;						// global store slots in use
	pl_idx ghp, ghp_num;						// the global heap's top, where escaped terms are copied: only backtracking lowers it
	pl_ctx cur_ctx;

	// Which choicepoint owns *iter when it is a multi-hit prefetch.
	// run_state is copied into every choice after find_key(), so several
	// slots alias the same handle; only this one may free it.
	pl_idx iter_owner;
	uint32_t mid;						// m's id as it was entered, which it no longer has once destroyed: see enter_module()
};

typedef struct {
	lnode hdr;							// must be first
	module *m;
	union {
		char *key;
		cell *c;
		rule *r;
		void *addr;						// a mapping, with mmap_len below
	};

	size_t mmap_len;
	void *tptr;
	uint64_t gvar_id;

	bool is_bboard:1;						// key in m, with tptr the value it stored
	bool is_gvar:1;							// key, with tptr and gvar_id below
	bool is_cells:1;
	bool is_rule:1;
	bool is_mmap:1;
} undo_item;

// The items of a choicepoint or a query, and the cells of the terms they hold, which the collector asks for often.

typedef struct {
	list items;
	uint64_t num_cells;
} undo_list;

// A predicate entered, and the generation it was entered at.

typedef struct {
	predicate *pr;
	uint64_t dbgen;
} reader;

struct choice_ {
	run_state st;
	undo_list *undo;						// allocated on first use, then kept with the slot (see choice_undo)
	uint64_t gen, chgen, dbgen;
	uint64_t pushgen;					// the query's push clock when this was pushed, see reclaim_rule()
	slot *slots, *ovf;
	pl_idx initial_slots, actual_slots, skip;
	bool catchme_retry:1;
	bool catchme_exception:1;
	bool barrier:1;
	bool register_cleanup:1;
	bool block_catcher:1;
	bool fail_on_retry:1;
	bool succeed_on_retry:1;
	bool reset:1;
	bool owns_pr:1;						// pushed by a clause matcher, so it holds st.pr's reference
	bool rerun_on_retry:1;				// a task preempted at this goal: run it afresh, see do_yield_before()
	bool is_cut:1;						// cut by a continuation, with newer choices on top: see bif_sys_cut_left_4()
	uint8_t residue_depth;				// q->residue_depth here, restored on retry
	uint8_t capture_depth;				// q's open captures at a reset/3, see bif_shift_1()
	pl_idx hook_tp;						// q->hook_tp here, restored on retry
};

struct choice_page_ {
	choice_page *prev, *next;
	choice *entries;
	pl_idx base, page_size;
};

// A frame's runs of slots each lie within one page, so a slot stays put as the stack grows.
struct slot_page_ {
	slot_page *prev, *next;
	slot *slots, *end;
	pl_idx used;						// live slots here, once sp is on a later page
	pl_idx base;						// live slots on the pages before this one, while sp is here
};

enum { eof_action_eof_code, eof_action_error, eof_action_reset };

// A run of shift/1s, by the push clock at each: see mark_shift()

typedef struct {
	uint64_t from, to;
	bool is_closed;
} shift_mark;

// A with_output_to/2 buffer, on the query that began it so other threads' and tasks' writes stay out (#1174).

struct capture_ {
	capture *prev;
	stream *str;
	unsigned gen;						// str's, so a slot closed and reopened is not captured
	unsigned refs;						// its query's, and each thread's made inside it, see inherit_capture()
	lock guard;							// taken once shared, as only then can another thread reach it
	bool shared, ended;
	bool mid_line;						// as a stream's, for the text captured here
	stringbuf sb_buf;
};

struct stream_ {
	union {
		FILE *fp;
		FILE *fp_in;
		query *engine;
		void *handle;
	};

	FILE *fp_out;
	stringbuf sb_buf;
	char *mode, *filename, *data, *src, *addr;
	skiplist *alias;
	void *sslptr;
	ws_state *ws;						// a WebSocket's state, see bif_websocket.c
	parser *p;

	// srcbuf is read only by sockets in network.c - TLS and non-blocking
	// reads - so a build with no network carries a kilobyte per stream for
	// code that is not in the image. The other arm is what engine streams use.
	union {
#if TPL_FEATURE_NETWORK
		char srcbuf[MAX_STREAM_BUFLEN];
#endif
		struct {
			cell *pattern, *cur_yield, *cur_post;	// cur_post is engine_post/2's, kept apart from what engine_yield/1 hands back
		};
	};

	char *out;							// written to a socket and not yet sent, see sock_write() and ssl_write()
	size_t out_len, out_size;
	const query *data_owner;			// whose partial read str->data is
	char *line_part;					// a task's line cut short by EAGAIN, see tpl_getline_task()
	size_t line_part_len;
	struct chunk_state_ *chunk;			// a chunked HTTP body's decoder, see tpl_set_chunked()
	int timeout_ms;						// a read's limit; 0 times out unless input is waiting, -1 is none
	bool timed_out;						// the last read outlasted timeout_ms, for throw_read_timeout()
	size_t data_len, alloc_nbytes;
	size_t str_pos;						// an open_string/2 stream's read offset into sb
	int unget_ch, srclen, chan, idx, port, fd;	// unget_ch only while has_unget, see stream_unget()
	bool has_unget;						// a plain bool, not a bitfield sharing a word with flags other code writes
	pl_atomic unsigned gen;				// bumped each time the slot is opened, see stream_write()
	unsigned rows, cols;
	uint8_t level, eof_action;
	pl_atomic bool is_closing;			// set before a socket's shutdown, for an accept it wakes
	int busy;							// builtins holding it, see stream_hold(): changed by __atomic builtins alone
	pl_atomic bool close_pending;		// closed, perhaps while another thread's builtin held it, see stream_close()
	bool torn;							// ... and freed now, or claimed for that by the last to let go
	stream *under;						// what a crypto_open_hash_stream/3 stream reads from or writes to
	struct hash_filter_ *filter;		// ... and its hash, see hash_stream_open()
	bool close_under;					// ... whether closing it closes that too
	bool has_over;						// has had a hash stream over it, which closes with it
	bool write_cut;						// a write to a socket gave up waiting for room, so closing it doesn't wait either
	bool want_read;						// what a TLS write waits for is something to read, not room
	pl_atomic bool building;			// given out by new_stream() and not yet a whole stream, see stream_ready()
	bool is_active:1;
	bool at_end_of_file:1;
	bool bom:1;
	bool repo:1;
	bool binary:1;
	bool did_getc:1;
	bool mid_line:1;					// the last byte written was not a newline, for format/2's ~N
	FILE *tty_fp;						// what tty_val was measured on; a reopen re-checks
	bool tty_val:1;
	bool invalid_pending:1;				// a peeked ill-formed sequence, still unread
	bool nodelay:1;
	bool udp:1;
	bool ssl:1;
	bool first_time:1;
	bool is_pipe:1;
	bool is_popen:1;
	bool is_socket:1;
	bool sock_nb:1;						// a non-blocking socket, read by recv() into srcbuf, see tpl_set_nonblocking()
	bool sock_eof:1;					// ... which found end of file, as feof() would
	bool sock_error:1;					// ... or an error, EAGAIN with nothing waiting among them, as ferror() would
	bool chunk_bad:1;					// its chunked body's framing was bad, so reads raise io_error, see chunk_read()
	bool is_string:1;					// reads from sb, has no FILE; a hash stream has neither
	bool str_eof:1;
	bool is_engine:1;
	bool is_file:1;						// a regular file opened to write or append, which sb_flush() leaves to stdio to flush
};

// An open_string/2 stream reads its text from sb and has no FILE, so
// anything that might be handed one asks through these instead.

static inline stream *stream_base(stream *str)
{
	while (str->under)					// a hash stream's, whose socket or FILE is that of the stream beneath
		str = str->under;

	return str;
}

static inline bool stream_eof(stream *str)
{
	return str->is_string ? str->str_eof : (feof(str->fp_in) || str->sock_eof);
}

static inline bool stream_error(stream *str)
{
	return str->is_string ? str->sock_error : (ferror(str->fp_in) || str->sock_error);
}

static inline void stream_clearerr(stream *str)
{
	for (; str->under; str = str->under)
		str->str_eof = str->sock_error = false;

	if (str->is_string)
		str->str_eof = false;
	else {
		clearerr(str->fp_in);
		str->sock_eof = str->sock_error = false;
	}
}

// What a builtin holds while it uses it, as it may wait on it: a socket or a pipe.

static inline bool stream_holdable(const stream *str)
{
	return str->is_socket || str->is_pipe || str->under;
}

// One character read ahead and held back, a byte on a binary stream. Whether there is one is kept apart from
// the character, since 0 is one: with 0 meaning none, a NUL read ahead by a peek or at_end_of_stream/1 was lost.

static inline bool stream_has_unget(const stream *str)
{
	return str->has_unget;
}

static inline int stream_unget_ch(const stream *str)
{
	return str->unget_ch;
}

// The end is not held back: it would hide FEOF(), and the next get_char/2 took -1 for a character.

static inline void stream_unget(stream *str, int ch)
{
	if (ch == EOF)
		return;

	str->unget_ch = ch;
	str->has_unget = true;
}

static inline void stream_clear_unget(stream *str)
{
	str->has_unget = false;
	str->unget_ch = 0;
}

static inline int stream_fileno(stream *str)
{
	str = stream_base(str);
	return str->is_string ? -1 : fileno(str->fp_in);
}

static inline off_t stream_tell(stream *str)
{
	return str->is_string ? (off_t)str->str_pos : ftello(str->fp_out);
}

// Timeouts are a polled monotonic deadline kept per thread object, not
// a signal - see has_expired_alarm(). This used to be the fallback for
// hosts with no usable POSIX per-thread timer (Windows and WASI have no
// such API; on OpenBSD and NetBSD timer_create() is there but a limit
// armed through it never fires), and is now the only path.
//
// It is also the only design that survives a thread becoming a task: a
// SIGALRM handler can only ask which *pthread* it is on, which under a
// worker pool is the worker rather than the thread object that armed
// the timer. The deadline is keyed to the object throughout. A task's
// own timers are swapped onto its thread for its turn, so a limit set
// in one task is raised in that task and not in whichever runs then.

typedef struct alarm_entry_ alarm_entry;
// b_setval/nb_setval's variables: a thread's, or an engine's or task's own (see gvar_home()).

typedef struct {
	skiplist *sl;
	uint64_t seq;
} gvar_store;

typedef struct thread_ thread;

struct thread_ {
	const char *filename;
	char *alias;
	prolog *pl;
	query *q;
	cell *goal, *exit_code, *at_exit_goal, *ball;
	list signals, queue;
	uint64_t msg_seq;					// the last message queued's number, under guard
#if USE_THREADS
    pthread_t id;
    pthread_cond_t cond;
    pthread_mutex_t mutex;
#endif
	lock guard;
	void *tabling_state;
	alarm_entry *alarms;					// polled timers, see has_expired_alarm()
	thread *live_next, *live_prev, *free_next;

	// Tasks are scheduled per thread object, not per query and not per
	// instance. Per query was phase 0's problem: a scheduler that died
	// with whoever spawned into it. Per instance was phase 0's fix and
	// went too far - two real threads each draining their own tasks
	// then drove one set of queues with no lock, which crashed six runs
	// in ten. A thread object is the thing that actually owns a run
	// queue: it outlives any one query, and only ever has one thread in
	// it.

	// Atomic because sched_get() reads it without a lock on the fast
	// path: a thread other than the owner reaches it through task_send/2.

	scheduler *pl_atomic sched;

	// seq -> query* for the tasks this thread owns, and the counter
	// their ids are minted from. Per thread for the same reason the
	// scheduler is: a task belongs to one thread and is created,
	// destroyed and - almost always - addressed by that thread, so its
	// registry lock is uncontended in the case that matters. One
	// skiplist per prolog instance under prolog_lock() was the previous
	// arrangement, and it serialised every task create, destroy and
	// send in the process against every other, and four threads running
	// samples/skynet.pl could not beat one.
	//
	// tasks_guard, not t->guard: the thread guard is held across thread
	// operations that can reach into a task, and a second lock with no
	// overlap cannot join those orderings.

	skiplist *tasks;
	lock tasks_guard;
	uint64_t next_task_seq;
	bool task_seq_wrapped;				// past TASK_SEQ_LIMIT once: a new seq is checked against live ones

	// Tasks parked on this queue waiting for a message. A send walks
	// these and promotes them, which is what makes a receive wake on
	// delivery rather than on its next poll.

	query *msg_waiters;

	unsigned num_vars, at_exit_goal_num_vars, num_locks;
	int chan, locked_by;
	uint64_t locked_by_task;				// with locked_by, the task holding this mutex: 0 for the thread itself
	pl_atomic bool destroy_pending;			// mutex_destroy/1 of a locked mutex: it goes when it is next free
	pl_atomic bool is_active;
	bool is_joining;						// under guard: a join is waiting, so it can't be detached
	pl_atomic bool cancel_requested;		// thread_cancel/1: a blocking wait gives up and the thread exits
	pl_atomic bool alerted;					// thread_signal/2 or thread_cancel/1 sent: a blocking read retries after it
	bool alertable;							// under guard: its OS thread runs, so pthread_kill() can reach it
	gvar_store gvars;						// b_setval/nb_setval, this thread's own
	predicate **tl_shadows, **tl_origs;		// this thread's shadows of thread_local/1 predicates, and theirs
	unsigned tl_shadows_n, tl_shadows_cap;
	load *load_wait;						// what it waits for, while on pl->load_waiters
	thread *load_wait_next;
	bool load_wait_ok;						// it ended well
	module *load_wait_into;					// the module it read a file with none of its own into
	unsigned *in_loads, num_in_loads;		// ids of the loads it was made in, see needs_thread()
	volatile int timedout;   // set by SIGALRM handler s_sigfn(); thread-lived
	alarm_entry *timedout_by;				// the alarm behind timedout, while sig_atomic/1 holds it
	bool is_init:1;
	bool is_queue_only:1;
	bool is_mutex_only:1;

	// Set by the thread as it ends, or by another detaching it, so not bitfields whose byte a write would clobber.

	pl_atomic bool is_finished, is_detached, is_exception, is_failed;
};

struct page_ {
	page *next;
	cell *cells;
	pl_idx idx, page_size;
	pl_idx base;						// cells on the pages below this one
	unsigned num;
};

enum q_retry { QUERY_OK=0, QUERY_NOOP=1, QUERY_RETRY=2, QUERY_EXCEPTION=3, QUERY_ABORT=4 };
enum unknowns { UNK_FAIL=0, UNK_ERROR=1, UNK_WARNING=2, UNK_CHANGEABLE=3 };
enum occurs { OCCURS_CHECK_FALSE=0, OCCURS_CHECK_TRUE=1, OCCURS_CHECK_ERROR = 2 };

struct prolog_flags_ {
	enum occurs occurs_check;
	enum unknowns unknown, syntax_error;
	bool double_quote_codes:1;
	bool double_quote_chars:1;
	bool double_quote_atom:1;
	bool character_escapes:1;
	bool char_conversion:1;
	bool strict_iso:1;
	bool debug:1;
	bool json:1;
	bool var_prefix:1;
	bool empty_args:1;
};

typedef struct {
	pl_ctx ctx;
	pl_idx val_off;
	unsigned var_num, cnt;
	bool is_anon;
} var_item;

// Ephemeral compound-pair memo for one unify() call (keyed by q->vgen).
// Avoids re-walking shared DAG nodes (e.g. issue #855 blam/1).
//
// It GROWS. A fixed table stops memoizing once full, and the walk it
// exists to prevent is exponential - so a capacity is not a slowdown
// threshold, it is the bug returning at the next size up. Held at load
// factor <= 1/2 (which is also what lets the linear probe terminate),
// doubling, and allocated on first use so a query that never unifies a
// compound pair pays nothing.
#define UNIFY_SEEN_SIZE 256		// initial capacity, power of two

typedef struct {
	cell *c1, *c2;
	pl_ctx ctx1, ctx2;
	uint32_t gen;
} unify_seen_pair;

// A name the writer made up for a variable, _A being 0, and where that was when named: NO_NAME_CTX if not a running one.
typedef struct {
	pl_idx slot_num;
	pl_ctx ctx;
	unsigned var_num, name;
} named_var;

// A variable's visit stamp for the walk in progress, beside its slot rather than in it (see get_vgen).
typedef struct {
	const slot *e;
	uint32_t gen, val;
} vgen_entry;

// A goal call_check() resolved at run time, valid while pl->pred_gen is unchanged.
#define LOOKUP_CACHE_SIZE 32

typedef struct {
	module *m;
	union { predicate *match; builtins *bif_ptr; };
	unsigned gen, arity;
	pl_idx val_off;
	bool is_builtin;
} lookup_entry;

struct query_ {
	lnode hdr;							// must be first
	query *prev, *next, *parent;
	module *current_m;
	prolog *pl;
	// `top` is the parser that read the query text, usually borrowed.
	// `p` is a scratch parser for tokenizing text mid-query, built on
	// first use by query_parser() and belonging to parser_m - see there
	// for why it is not built up front.
	parser *top, *p;
	module *parser_m;
	bool owns_top;						// destroy top with the query
	struct pl_term_ **terms;			// arena for the embedding API
	unsigned terms_used, terms_cap;
	cell *tmp_heap, *last_arg, *variable_names, *ball, *cont, *suspect;
	const cell *eval_goal;				// the goal evaluating, in eval_goal_ctx, while eval is set and q->st.instr is an expression
	struct call_trace_ *traces;			// of balls whose cleanups are running, for '$rethrow'/1, the innermost first
	cell *engine_ball;					// an engine's or callback's uncaught ball, an image as make_ball_image() makes, for its caller to rethrow
	cell *ffi_image;					// that of a foreign callback, raised once the foreign call returns
	char *ffi_ball;						// or an error in the callback's answer, as text
	uint8_t ffi_pending;				// what a foreign callback left for the foreign call to raise: FFI_PENDING_*
	cell *clone_root;					// the term copy_term/2 is copying, for cycles back to it
	cell *clone_outer;					// a portray copy's whole printed term, a second root for cycles
	bool cycle_dropped;					// a clone hit a cycle it could not represent and truncated it
	bool clone_whole;					// a clone is to stop, returning NULL, at a cycle rather than cut it
	qbuf *queues;
	unsigned queues_alloc;
	page *heap_pages;
	page *gheap_pages;					// the global heap, see alloc_gheap()
	cell *esc_buf;						// where an escaping term is built before it goes to the global heap
	pl_idx esc_len, esc_cap;
	struct escape_frame_ *esc_frames;			// the compounds that build is inside, innermost last
	pl_idx esc_depth, esc_frames_cap;
	page *spare_page;					// a page trim_heap() let go, for alloc_heap() to take again
	bool spare_taken;					// alloc_heap() took the spare since the last check_pressure()
	page *spare_gpage;					// the same for trim_gheap() and alloc_gheap()
	bool spare_gtaken;
	trail_page *trail_pages, *trail_current;
	trail *trail_next;
	choice_page *choice_pages, *choice_current;
	choice *choice_next;
	slot_page *slot_pages;
	slot *g_chunks[MAX_GLOBAL_CHUNKS+1];		// the global store's runs, by frame index
	frame **frame_pages;
	query *tasks;						// tasks we spawned, our registry of them
	unsigned num_subtasks;				// ... and how many live below us, any depth
	query *sched_next, *sched_prev;		// links in the ready FIFO or the io list, both NULL when on neither
	unsigned heap_idx;					// our slot in the timer heap
	int wait_fd;						// descriptor we parked on, if waiting_io
	ws_state *ws_parked;				// a WebSocket read or write we parked in, see bif_websocket.c
	uint64_t io_deadline;				// ... and for a read on a stream with a timeout(_)
	bool io_ready;						// woken from the io list by input, not by a deadline
	char *wbuf;							// the rest of a write we parked in, see write_out()
	size_t wbuf_len, wbuf_pos;
	unsigned wbuf_gen;					// ... and its stream's gen and index
	int wbuf_n;
	query *wait_next;					// link in a queue's msg_waiters
	thread *waiting_on;					// ... and which queue that is
	short wait_events;					// ... and what we are waiting for
	uint8_t sched_where;				// which of the three we are queued on, or held off them all
	unsigned sig_block;					// above 0: thread signals and time limits wait, as in a setup_call_cleanup/3 Setup
	unsigned block_held;				// above 0: one past the sig_block level of the outermost block that trusted code opened, see block_gives_way()
	uint32_t call_mid;					// the module the latest predicate call was made in, which '$sig_block'/1 takes as its block's opener, and '$tbl_caller'/1 and '$tbl_called'/4 look from
	pl_idx *copy_names;					// a portray subquery's goal is a copy: what each of its variables is written as (_N)
	unsigned num_copy_names;

	skiplist *vars;
	thread *thread_ptr;
	void *tabling_state;				// an engine's own tables (see tbl_home())
	var_item *tabs;
	size_t tabs_size;
	list dirty;
	undo_list undo;
	list adopted;						// clauses other queries reclaimed that only this one touched, freed at its end
	query *live_prev, *live_next;		// on pl->live_queries
	uint32_t dirty_cnt;					// rules on dirty awaiting purge_reclaimed()
	uint32_t purge_at;					// the count at which to try again; rises so a pass that
										// frees nothing cannot make every later goal rescan
	cell accum;
	mpz_t tmp_ival;
	mpq_t tmp_irat;
	run_state st;
	stringbuf sb_buf;
	capture *captures;					// with_output_to/2's begun here, innermost first
	query *out_of;						// whose captures its writes fall through to, see stream_write()
	capture *inherited;					// a thread's creator's, see inherit_capture()

	// Name numbers already spoken for by variables the user wrote as _A,
	// _B1 and so on, so a generated name never collides with a source
	// one - see made_up_name(). Was a flat bool[MAX_IGNORES]: 8KB per
	// query, and an 8KB memset every time the write options were
	// cleared, for a set that is usually a few dozen entries. Grown on
	// demand through ignore_name(), and freed with the query.

	bool *ignores;
	unsigned ignores_alloc;

	// Cycle-entry variables met while dumping an answer (issue #1138).
	// A cyclic term whose cycle starts below the reported variable needs
	// a name of its own for the loop to close on: S = "zabcdef"||_S1 with
	// _S1 = "abcdef"||_S1, not S = "zabcdef"||S, which says something
	// else. Shared so two answers over one cycle name it once.

	struct { uint32_t var_num; pl_ctx ctx; } cycle_vars[MAX_CYCLE_VARS];
	unsigned num_cycle_vars;

	uint64_t total_goals, total_backtracks, total_retries, total_matches, total_inferences;
	uint64_t inference_limit;				// call_with_inference_limit/3's, against total_goals; 0 for none
	uint64_t stack_limit;					// thread_create/3's stack_limit(Bytes) or a sandbox's memory; 0 for the flag's
	unsigned account;						// a sandbox's task's allocator account, against stack_limit: what it holds, see alloc_account_open()
	bool owns_account;						// opened it, so closes it: a subquery shares its query's
	bool stack_over;						// set when growth went past stack_limit, for the engine to throw
	bool cancel_due;						// a task's cancel taken up: its next goal outside sig_block throws unwind(abort), or kills an actor
	uint8_t goal_trap;						// inference_limit, stack_over, cancel_due or a slice armed: one test per goal while none is
	bool gc_due;							// the global heap grew gc_trigger cells since the last collection: collect at a goal
	bool gc_force;							// garbage_collect/0 asked: collect at the next goal, however small the region
	uint64_t gc_alloc;						// global heap cells taken since the last collection
	uint64_t gc_trigger;					// and how many make one due
	pl_idx gc_watch_cp;						// a collection waits for the choices to drop below this, or for more allocation
	uint64_t gc_count, gc_freed, gc_ns, gc_left;	// statistics(garbage_collection, _): bytes freed and left
	uint64_t total_tcos, total_recovs, total_matched, total_no_recovs;
	pl_idx hw_frames, hw_choices, hw_trails, hw_slots, hw_heap;	// highwater marks, for statistics
	pl_ctx managed_hi;					// no frame from here up has holds_managed set
	pl_ctx collapse_ctx;				// a cut on the heap left this frame's collapse to proceed(), or 0
	uint64_t step, qid, tmo_msecs, chgen, cycle_error;
	uint64_t push_clock;				// ticks with every choicepoint pushed
	shift_mark *marks;					// see mark_shift()
	unsigned num_marks, max_marks;
	uint8_t residue_depth;				// marks set and not yet listed: their trail entries may be read back by frame index
	uint64_t task_id;
	thread *task_owner;					// the thread it registered on
	uint64_t get_started, yield_at;
	uint64_t last_check;					// total_goals at the last yield and pressure check
	gvar_store gvars;						// an engine's or task's own globals, see gvar_home()
	unsigned locks_held;					// a task's mutex holds, released when it ends
	uint64_t cpu_time;					// time/1 baseline, kept out of st so it survives backtracking
	uint64_t time_cpu_last_started, future;
	unsigned max_depth, eval_depth, print_idx, tab_idx;
	unsigned name_idx;		// next free generated-name number, see made_up_name()
	unsigned write_priority;	// priority(P), when has_priority
	unsigned depth_limit;	// g_max_depth for the stack it runs on, copied as reading a thread local costs a call on macOS
	uintptr_t eval_floor;	// how far down the stack the current is/2 or comparison may go (DEBUG builds)
	named_var *names;		// those made up so far, print_idx of them
	unsigned names_alloc;
	unsigned varno, tab0_varno, cur_engine, cur_chan, my_chan;

	// A task's own mailbox: list of task_msg nodes (bif_tasks.c),
	// scanned in place by task_recv/1 so a skipped message keeps its
	// position rather than rotating to the back. Guarded by the
	// owning thread's scheduler->guard, since task_send/2 can enqueue into
	// this from any thread. cur_task_qid is the sender of the last
	// message task_recv/1 matched - stored for a reply-to, not yet exposed
	// to Prolog. Separate from cur_chan (a thread chan, unsigned):
	// qid is process-wide and uint64_t, would truncate if shared.

	list mailbox;
	uint64_t mailbox_seq;					// the last message posted's number, under its scheduler's lock
	pl_int *call_refs;						// N of each '$ref'(Me, N) actor_call/4 awaits, under tasks_guard
	unsigned call_refs_n, call_refs_cap;
	uint64_t cur_task_qid;
	pl_atomic bool cancel_requested;
	alarm_entry *alarms, *timedout_by;		// a task's or an engine's own timers, and the one that fired: on its thread while it runs
	int timedout;
	bool cancel_taken;					// its scheduler or '$task_cancel_signal' has armed cancel_due, which is done once
	bool actor_down;					// '$task_actor_down': an actor sending its death notices, no longer '$task_alive'
	bool actor_task;					// '$task_create_actor': a library(actors) task actor, so '$task_actor' while alive
	bool actor_facts;					// '$task_actor_facts': library(actors) may hold facts naming it
	unsigned sandbox;					// '$task_sandbox': 0, or the sandbox whose actors alone it may send to, exit or kill
	uint64_t budget;					// '$task_limits': a sandbox's inferences for each message taken, 0 for none
	uint64_t budget_at;					// and the goal count at which they run out
	uint8_t limit_out;					// LIMIT_BUDGET or LIMIT_STACK once a sandbox's limit is passed, which ends the actor
	bool death_path;					// '$task_death_path': the actor's own catcher has begun its death path, unthrown at
	bool kept_for_tasks;					// a task that ended with its own tasks still running, kept until the last ends
	unsigned retries, rand_seed;
	int autofail_n;
	pl_ctx latest_ctx, variable_names_ctx, ball_ctx, cont_ctx, eval_goal_ctx;
	pl_ctx clone_root_ctx;				// context of clone_root, which alone does not identify a term
	pl_ctx clone_outer_ctx;
	pl_idx tmphp;
	pl_idx frame_pages_size;
	pl_idx before_hook_tp;
	pl_idx try_tp;							// the trail's top at try_me(): the new frame's entries lie above it
	pl_idx heap_size, tmph_size;
	pl_idx undo_lo_tp, undo_hi_tp;
	pl_idx hook_tp, hook_prev_tp;		// entries below are an open post-unify hook's, read back by position; and the outer one's
	pl_idx noretry_cp;					// with noretry, choices below it are dropped unless they hold a cleanup
	cell *cleanup_ball;					// the first exception out of a cleanup noretry ran, an image as make_ball_image() makes, see arm_leftover_cleanups()
	prolog_flags flags;
	enum q_retry retry;
	uint32_t vgen;
	unify_seen_pair *unify_seen;
	vgen_entry *vgens;
	unsigned vgens_size, vgens_used;
	uint32_t vgens_gen;
	unsigned unify_seen_size, unify_seen_used, unify_seen_pairs;
	int8_t halt_code;
	int8_t quoted;
	bool deferred_frees;					// an unwind kept bigints or leaves back, or a builtin holds streams, for the run loop to release
	unsigned left_cnt, left_max;
	reader *left;						// the predicates an unwind has yet to leave, see defer_leave()
	int held_streams[8];					// the streams the builtin running holds, see stream_hold()
	unsigned held_cnt;
	bool oom:1;
	bool walk_oom:1;					// and only for want of room to walk a term: see no_walk_room()
	bool in_throw:1;
	bool done:1;
	bool noskip:1;
	bool in_attvar_print:1;
	bool lists_ok:1;
	bool fail_on_retry:1;
	bool noretry:1;
	bool cleanup_due:1;					// retry_choice() stopped at a cleanup for noretry, for find_exception_handler()
	bool is_redo:1;
	bool run_hook:1;
	bool attrs_used:1;
	bool residue_sticky:1;					// residue_depth overflowed: pin until the query ends
	bool sto_watch:1;					// '$sto_begin'/0 is listening for a binding that closes a cycle
	bool sto_seen:1;					// and one did: the query is subject to occurs check
	bool do_dump_vars:1;
	bool is_dump_vars:1;
	bool portray_vars:1;
	bool print_deep:1;					// the last term written was cut short by the stack, which the user-facing writers raise resource_error(stack) for
	bool ends_in_symbol:1;				// and its text ends in a symbol character, which a full stop would join
	bool ends_in_quote:1;				// or in a quote
	bool status:1;
	bool no_recov:1;
	bool no_tco:1;						// the last unification refers into the current frame: a tail call may not reuse it
	bool has_vars:1;
	bool error:1;
	bool did_throw:1;
	bool trace:1;
	bool creep:1;
	bool eval:1;
	bool yield_after:1;
	bool yielded:1;
	bool engine_done:1;					// an engine whose goal has no more answers
	bool engine_busy:1;					// an engine running, so not one to destroy
	bool is_task:1;
	bool is_timer:1;				// '$task_create_timer': the task of actor_send_after/4's timer to a name or node
	bool set_timers:1;				// a sandbox's task that has set a timer to a Pid
	bool is_thread:1;
	bool is_registered:1;			// lazily added to its thread's registry - see bif_task_self_1
	bool json:1;
	bool nl:1;
	bool fullstop:1;
	bool portrayed:1;
	bool ignore_ops:1;
	bool has_priority:1;
	bool numbervars:1;
	bool halt:1;
	bool abort:1;
	bool spawned:1;
	bool run_init:1;
	bool varnames:1;
	bool listing:1;
	bool is_input:1;
	bool is_engine:1;
	bool is_callback:1;					// runs a foreign callback's goal: an uncaught ball is kept in engine_ball, not printed
	bool noderef:1;
	bool double_quotes:1;
	bool ball_strings:1;				// writing a ball: every chars string in double quotes, which parse_to_heap() reads back
	bool end_wait:1;
	bool waiting_io:1;
	bool did_unhandled_exception:1;
	bool is_rethrow:1;					// '$rethrow'/1 is throwing
	bool unify_too_deep:1;				// unify_deep() ran out of memory; unify() turns it into an error
	lookup_entry lookup_cache[LOOKUP_CACHE_SIZE];
};

// What the parser records about one variable it has seen. These were six
// parallel arrays fixed at MAX_VARS, beside a MAX_VAR_POOL_SIZE name pool -
// 37508 bytes in every parser, for clauses that nearly always have a handful
// of variables. One of the six, vars[], was never read anywhere.
//
// Both the entries and the pool grow on demand now, still capped at MAX_VARS
// and MAX_VAR_POOL_SIZE so the same errors fire at the same limits.

typedef struct {
	unsigned used, depth, in_body, in_head;
	pl_idx off;
} var_entry;

typedef struct {
	const module *m;
	unsigned gen, priority, specifier;
	bool prefer_unifix;
	char name[8];
} op_lookup;

typedef struct {
	pl_idx off;
	char name[8];
} atom_lookup;

struct parser_ {
	struct {
		char *pool;
		var_entry *v;
		unsigned pool_size, alloc, num_vars;
	} vartab;

	prolog *pl;
	FILE *fp;
	stream *strm;						// an open_string/2 stream, which has no fp
	stream *sock;						// the socket stream fp reads, for its timeout(_)
	module *m;
	uint32_t mid;						// m's id as this began, which it no longer has once destroyed
	clause *cl;
	cell v;
	stringbuf token_buf;
	prolog_flags flags;
	query *q;
	char *save_line, *srcptr, *error_desc;
	const char *error_type;				// NULL means syntax_error
	const char *num_line;				// where a digit group's layout went on to, in another line or at the end
	size_t token_size, n_line, pos_start;
	size_t line_len;					// save_line's length as read: a NUL in it is a character, see buffered_left()
	unsigned line_num, line_num_start;
	unsigned comment_line;				// line the comment being skipped started on
	unsigned read_term_slots, num_vars;
	unsigned nesting_parens, nesting_braces, nesting_brackets;
	struct tok_frame_ *frames;			// enclosing terms while tokenize() reads a nested one
	unsigned frames_cnt, frames_max;
	struct reduce_item_ *reduce_items;	// reduce()'s items, operand and operator stacks, and output cells
	unsigned *reduce_stack;
	cell *reduce_cells;
	unsigned reduce_max;
	pl_idx reduce_cells_max;
	int quote_char, entered;
	bool error;
	load *load;							// what it reads the file or text of, if it does
	op_lookup op_lookups[16];			// see parser_search_op()
	atom_lookup atom_lookups[16];		// see parser_new_atom()
	bool was_consing:1;
	bool was_string:1;
	bool was_partial:1;
	bool did_getline:1;
	bool num_getline:1;					// a digit group's layout left the line the number began on
	bool already_loaded_error:1;
	bool is_reconsult:1;				// consult/1 or make/0, not an import, may reload a module's file
	bool v_owned:1;						// v holds a bigint or rational no cell has taken yet
	bool do_read_term:1;
	bool internal:1;
	bool one_shot:1;
	bool start_term:1;
	bool end_of_term:1;
	bool end_of_file:1;
	bool is_directive:1;
	bool is_command:1;
	bool is_comment:1;
	bool is_consulting:1;
	bool expand_dcg:1;			// re-parse of term_expansion/2 output: translate a --> result
	bool expansion_raised:1;		// term_expansion/2 raised on this term, so it is dropped
	bool run_init:1;				// it is running a load's initialization goals
	bool halted:1;					// the last run() was ended by halt/0,1, or with its thread
	bool dyn_incremental:1;			// dynamic/1 is marking incremental too (SWI's options)
	bool is_symbol:1;
	bool is_string:1;
	bool is_quoted:1;
	bool is_var:1;
	bool is_op:1;
	bool skip:1;
	bool last_close:1;
	bool last_empty_arglist:1;		// the arg list just closed was f()
	bool last_neg:1;
	bool no_fp:1;
	bool reuse:1;
	bool interactive:1;
	bool in_body:1;
	bool is_number_chars:1;
	bool double_bar:1;
	bool pending_bar:1;			// single '|' seen after a closing quote, deferred to the next token (issue #1134)
	bool is_socket:1;			// fp is a blocking-mode socket; see tpl_wait_fd_readable()
};

static inline pl_idx vartab_off(const parser *p, unsigned i)
{
	return (i < p->vartab.alloc) ? p->vartab.v[i].off : 0;
}

typedef struct loaded_file_ loaded_file;
typedef struct moved_ moved;

// Predicate indicator...

typedef struct pi_ {
	lnode hdr;							// must be first
	struct pi_ *prev, *next;			// ???
	cell key;
} pi;

typedef struct used_block_ {
	struct used_block_ *prev;
	module *used[];
} used_block;

// One a module declared. It is linked once complete and kept till exit, as others read the list without a lock.

typedef struct attribute_ {
	struct attribute_ *pl_atomic next;
	const char *filename;				// that declared it
	pl_idx name_off;
	unsigned arity;
	pl_atomic bool is_gone;				// with that file or its module, till it is declared again
} attribute;

struct module_ {
	lnode hdr;							// must be first
	module **used;						// the modules in used_blocks->used
	struct used_block_ *used_blocks;	// newest first, the older ones kept as other threads can be reading them
	unsigned used_alloc;
	attribute *pl_atomic attrs;
	module *dead_next;					// on pl->dead_modules once destroy_module/1 has emptied it
	prolog *pl;
	lock guard;							// serializes this module's own predicate mutation; see prolog_lock_mod()
	pi *gex_head, *gex_tail;			// goal expansion ??? (see pi_ above, why not use list?)
	parser *p;
	FILE *fp;
	const char *name;
	char short_name[64];				// where that is, if it fits
	op_table *std_ops;					// what defops lists
	pl_idx name_idx;						// name as an atom, interned once so a meta call qualifying with it takes no atom table lock
	skiplist *index, *ops, *defops, *keyval;
	skiplist *props;					// which name/arity have $predicate_property clauses
	loaded_file *loaded_files;
	list predicates;
	prolog_flags flags, made_flags;		// and as module_create() set them
	pl_atomic unsigned idx_used;		// how many of used are filled in, read first by those without a lock
	pl_atomic uint32_t id;				// its slot in pl->modmap and, above that, a count of the times it was destroyed and made again
	bool user_ops:1;
	bool prebuilt:1;
	bool from_file:1;					// made by a module/2 directive
	bool make_public:1;
	bool loaded_properties:1;
	bool loading:1;
	bool error:1;
	bool ignore_vars:1;
	bool wild_goal_expansion:1;
	bool is_destroyed;					// by destroy_module/1, till another is made of it
	bool is_taken;						// by '$create_module'/1, for one caller to destroy
	bool bif_overrides;					// some predicate here is_bif_override, read unlocked by get_builtin_term()
	bool is_sandbox;					// a sandbox's ('$sandbox_module'/2): database builtins here see its own predicates only
	unsigned sandbox_tag;				// which sandbox's, if is_sandbox
	bool is_library;					// declared by a library's text ('$stateless_library'/1)
};

// A file or text being read into a module. What it needs is kept here and not in the module, as another thread may
// be reading something else into that.

struct load_ {
	load *outer;						// the one on this thread that it is in the middle of
	load *next;							// on pl->loads, or pl->ended
	thread *owner;
	module *m, *module;					// what it is read into, and the one its module/2 directive names
	const char *filename, *module_filename;	// the file the clauses it adds to each are from
	char *path;							// what another thread wanting the same waits for, if anything
	load *init_by;						// the load that runs its initialization goals: itself, or one outside it
	moved *moved;						// predicates with clauses after those of the file being reloaded
	cell *quad_query;					// pending '?- Query' awaiting its answer description
	cell *quad_name;					// its identifier, for 'Name ?- Query', else NULL
	unsigned quad_num_vars;				// number of vars in quad_query
	unsigned quad_line_num;				// line the pending quad query started on
	unsigned id;
	unsigned *needs, num_needs;			// ids of those on pl->loads that it used what they read of, see load_end()
	unsigned mark, seen;				// for all_needed() and needs_thread()
	unsigned failures;					// alloc_failures() as it began, see load_oom()
	int if_depth;
	bool in_quad:1;						// consuming answer-description terms after '?- Query'
	bool quad_recorded:1;				// at least one answer description seen for quad_query
	bool saw_initialization:1;			// there are goals for it to run
	bool ok, ended;						// read to the end, and on pl->ended: others read these
	bool is_needed;						// by one on either list
	bool ifs_blocked[MAX_IF_DEPTH];
	bool ifs_done[MAX_IF_DEPTH];
};

#define OP_NAMES_BITS 8192
#define OP_NAMES_BYTES (OP_NAMES_BITS / 8)

#define OOM_RESERVE_SLOTS 16

struct prolog_ {
	stream streams[MAX_STREAMS];
	skiplist *threads;
	thread *live_head, *live_tail, *free_head, *free_tail, *main_thread;
	unsigned next_thread_id;
	bool thread_ids_wrapped;				// past THREAD_ID_LIMIT once: a new id is checked against the table
	modmap *modmap;					// see module_by_id()
	list modules;
	module *system_m, *user_m, *m, *dcgs;
	module *dead_modules;				// emptied by destroy_module/1, for module_create() to take again
	module *gone_m;						// where code is whose module was destroyed as it ran, made by the first destroyed
	parser *p;
	skiplist *biftab, *help, *fortab, *alias;
	struct ffi_callback_ *ffi_callbacks;	// foreign_callback/4's, freed with the instance; under prolog_lock()
	skiplist *flagtab;					// flag/3 values, keyed by flag_key()
	pl_atomic uint8_t op_names[OP_NAMES_BYTES];	// see note_op_name()
	pl_atomic unsigned ops_gen;			// moved on by every change to any op table, for parser_search_op()
	pl_idx rebase_names[MAX_VARS];		// see rebase_var()
	lock guard;
	lock create_guard;					// held to make a module, see module_need()
	lock load_guard;					// loads, load_waiters and what threads have of them; taken last
	load *loads, *ended;				// every thread's, and those done but for others they need
	thread *load_waiters;				// threads waiting for another's load to end
	unsigned next_load_id, load_mark, load_seen;
	pl_atomic unsigned mods_gen;		// bumped when one has been added or destroyed
	lock live_guard;					// live_queries, every query's adopted and retained
	query *live_queries;
	list retained;						// clauses waiting for every query alive when they came here to end
	uint64_t s_last, s_cnt, seed, thr_cnt;
	pl_refcnt q_cnt, dbgen;
	pl_atomic bool is_multithreaded;
	void *oom_reserve[OOM_RESERVE_SLOTS];	// headroom a memory error spends, for every query: see rearm_oom_reserve()
	unsigned oom_threads;				// threads' queries alive, each wanting a block of the reserve
	unsigned next_mod_id, def_max_depth, my_chan;
	unsigned tbl_max_answer_size, tbl_max_subgoal_size, tbl_max_answers_for_subgoal;
	unsigned task_time_slice;			// ms a task runs before it is preempted, 0 for never
	size_t stack_limit;					// the stack_limit flag, for each query without one of its own
	bool gc;							// the gc flag, on by default; every thread reads it, so not in a bitfield word
	unsigned current_input, current_output, current_error;
	pl_atomic unsigned pred_gen;		// bumped when a module gains or loses a predicate
	int8_t halt_code, opt, limit;
	pl_refcnt rnd_first_time;
	bool halt, status, error, is_redo;	// the main thread's run() sets them as others set flags, so not in their word
	pl_atomic bool did_dump_vars;		// every thread's execute() clears it, so not in the bitfield word with trace and halt
	bool def_quoted:1;
	bool def_double_quotes:1;
	bool is_query:1;
	bool no_dump_vars:1;				// set_dump_vars(pl, 0)
	bool autofail:1;
	bool quiet:1;
	bool noindex:1;
	bool iso_only:1;
	bool trace:1;
	bool global_bb:1;
	bool tabling:1;			// tabling flag: enabled by default
	bool tbl_list_residual:1;	// toplevel_list_wfs_residual_program flag
	bool float_concise:1;		// float_representation_concise flag: 1.0e15, not 1.0e+15
	bool debug_info;			// generate_debug_info flag: kept for SWI code that sets and restores it, means nothing here
	void *tbl_shared;
	pl_atomic unsigned tbl_reloads;	// tables made before the latest are of what a file loaded again has replaced
	bool tbl_incremental;			// an "as incremental" table is declared
	bool tbl_dynamic;				// a tabled predicate is dynamic, so the database goes to its worker

};

// A module by id, or NULL for one that was never registered - which is what
// indexing the old fixed array gave, since it was zeroed. Read with no lock
// on every return, so a grown map is a new block published whole, its size
// travelling with it, and the old one kept until exit for readers still in
// it (#1173).

struct modmap_ {
	modmap *prev;
	unsigned alloc;
	module *slots[];
};

// A module destroyed is made again as another in the same place, with another id, so code still to return to it, which
// has the one it had, doesn't go on in that other but in pl->gone_m, where there is nothing.

#define MODULE_SLOT_BITS 20
#define MODULE_SLOT(id) ((id) & ((1U << MODULE_SLOT_BITS) - 1))
#define MODULE_USES (1U << (32 - MODULE_SLOT_BITS))

static inline module *module_by_id(const prolog *pl, uint32_t id)
{
	const modmap *mm = pl->modmap;
	module *m = mm && (MODULE_SLOT(id) < mm->alloc) ? mm->slots[MODULE_SLOT(id)] : NULL;
	return !m || (m->id == id) ? m : pl->gone_m;
}

static inline void enter_module(query *q, module *m)
{
	q->st.m = m;
	q->st.mid = m->id;
}

static inline void enter_module_by_id(query *q, uint32_t id)
{
	q->st.m = module_by_id(q->pl, id);
	q->st.mid = id;

	if (q->st.m && (q->st.m->id != id))
		enter_module(q, q->pl->gone_m);
}

// Whether m, whose id was mid, has been destroyed

static inline bool is_module_gone(const module *m, uint32_t mid)
{
	return (m->id != mid) || m->is_destroyed;
}

// The module q runs in, which another thread can have destroyed since q entered it

static inline module *running_module(query *q)
{
	if (q->st.m->id != q->st.mid)
		enter_module(q, q->pl->gone_m);

	return q->st.m;
}

extern pl_idx g_empty_s, g_pair_s, g_dot_s, g_cut_s, g_nil_s, g_true_s, g_fail_s;
extern pl_idx g_anon_s, g_neck_s, g_eof_s, g_lt_s, g_false_s, g_once_s;
extern pl_idx g_gt_s, g_eq_s, g_sys_elapsed_s, g_sys_queue_s, g_braces_s;
extern pl_idx g_sys_stream_property_s, g_unify_s, g_on_s, g_off_s, g_sys_var_s;
extern pl_idx g_call_s, g_braces_s, g_plus_s, g_minus_s, g_post_unify_hook_s;
extern pl_idx g_quad_s, g_sys_quad_s;
extern void tabling_destroy(prolog *pl);
extern void tabling_destroy_thread(thread *t);
extern void tabling_forget_query(query *q);
extern void tbl_note_predicate_dep(query *q, predicate *pr, bool called);
extern bool tbl_update_refused(query *q, predicate *pr);
extern bool tbl_answer_undefined(query *q);
extern bool tbl_busy(query *q);
extern void tabling_reloaded(prolog *pl);

extern unsigned g_max_os_threads;
extern unsigned g_cpu_count_performance;

#define share_cell(c) if (is_managed(c)) share_cell_(c)

inline static void share_cell_(const cell *c)
{
	if (is_strbuf(c))
		c->val_strb->refcnt++;
	else if (is_bigint(c))
		c->val_bigint->refcnt++;
	else if (is_rational(c))
		c->val_bigint->refcnt++;
	else if (is_blob(c))
		c->val_blob->refcnt++;
}

#define unshare_cell(c) if (is_managed(c)) unshare_cell_(c)

// While an error unwinds, a builtin can still hold an uncounted copy of a bigint whose binding the unwind undoes,
// and its cleanup reads it after: the last reference is kept, not freed, until the builtin returns (query.c)

extern pl_thread_local unsigned g_unwinding;
bool defer_bigint(bigint *b, bool is_rat);

#if TPL_FEATURE_TLS
typedef struct hash_context_ hash_context;

void hash_context_free(void *ptr);		// what a FLAG_BLOB_HASH blob holds
bool hash_context_add(hash_context *h, const void *data, size_t len);
size_t hash_context_digest(const hash_context *h, unsigned char *out);

int hash_stream_open(query *q, int under, hash_context *h, bool close_under);
size_t hash_stream_digest(stream *str, unsigned char *out);
void hash_stream_free(stream *str);
int hash_stream_getc(stream *str);
size_t hash_stream_read(void *ptr, size_t len, stream *str);
int hash_stream_getline(char **lineptr, size_t *n, query *q, stream *str);
size_t hash_stream_write(const void *ptr, size_t nbytes, stream *str);
#endif

inline static void unshare_cell_(cell *c)
{
	if (is_strbuf(c)) {
		if (--c->val_strb->refcnt == 0) {
			TPL_free(c->val_strb);
			c->tag = TAG_EMPTY;
		}
	} else if (is_bigint(c)) {
		if ((c->val_bigint->refcnt == 1) && g_unwinding && defer_bigint(c->val_bigint, false))
			c->tag = TAG_EMPTY;
		else if (--c->val_bigint->refcnt == 0)	{
			mp_int_clear(&c->val_bigint->ival);
			TPL_free(c->val_bigint);
			c->tag = TAG_EMPTY;
		}
	} else if (is_rational(c)) {
		if ((c->val_bigint->refcnt == 1) && g_unwinding && defer_bigint(c->val_bigint, true))
			c->flags = 0;
		else if (--c->val_bigint->refcnt == 0)	{
			mp_rat_clear(&c->val_bigint->irat);
			TPL_free(c->val_bigint);
			c->flags = 0;
		}
	} else if (is_blob(c)) {
		if (--c->val_blob->refcnt == 0) {
#if TPL_FEATURE_TLS
			if (c->flags & FLAG_BLOB_HASH)
				hash_context_free(c->val_blob->ptr);
			else
#endif
			if (!(c->flags & FLAG_BLOB_FOREIGN)) {
				TPL_free(c->val_blob->ptr2);
				TPL_free(c->val_blob->ptr);
			}

			TPL_free(c->val_blob);
			c->tag = TAG_EMPTY;
		}
	}
}

inline static pl_idx move_cells(cell *dst, const cell *src, pl_idx num_cells)
{
	memmove(dst, src, sizeof(cell)*(num_cells));
	return num_cells;
}

inline static pl_idx copy_cells(cell *dst, const cell *src, pl_idx num_cells)
{
	memcpy(dst, src, sizeof(cell)*(num_cells));
	return num_cells;
}

inline static pl_idx copy_cells_by_ref(cell *dst, const cell *src, pl_ctx src_ctx, pl_idx num_cells)
{
	for (pl_idx i = 0; i < num_cells; i++, src++, dst++) {
		*dst = *src;

		if (is_var(dst) && !is_ref(dst)) {
			dst->flags |= FLAG_VAR_REF;
			dst->val_ctx = src_ctx;
		}
	}

	return num_cells;
}

inline static pl_idx dup_cells(cell *dst, const cell *src, pl_idx num_cells)
{
	for (pl_idx i = 0; i < num_cells; i++, src++, dst++) {
		*dst = *src;
		share_cell(src);
	}

	return num_cells;
}

inline static pl_idx dup_cells_by_ref(cell *dst, const cell *src, pl_ctx src_ctx, pl_idx num_cells)
{
	for (pl_idx i = 0; i < num_cells; i++, src++, dst++) {
		*dst = *src;
		share_cell(src);

		if (is_var(dst) && !is_ref(dst)) {
			dst->flags |= FLAG_VAR_REF;
			dst->val_ctx = src_ctx;
		}
	}

	return num_cells;
}

#define PROLOG_LIST_HANDLER(l) cell l##_h_tmp, l##_t_tmp
#define PROLOG_LIST_HEAD(l) list_head(l, &l##_h_tmp)
#define PROLOG_LIST_TAIL(l) list_tail(l, &l##_t_tmp)

char *dup_text(prolog *pl, const cell *c, size_t *len);
cell *list_head(cell *l, cell *tmp);
cell *list_tail(cell *l, cell *tmp);

enum clause_type { DO_CLAUSE, DO_CLAUSE_STATIC, DO_RETRACT, DO_RETRACTALL };

char *formatted(const char *src, size_t len);
char *slicedup(const char *s, size_t n);
int slicecmp(const char *s1, size_t len1, const char *s2, size_t len2);
uint64_t wall_time_in_usec(void);
uint64_t cpu_time_in_usec(void);
uint64_t monotonic_time_in_usec(void);
char *relative_to(const char *basefile, const char *relfile);
const char *last_dir_sep(const char *s);
bool is_absolute_path(const char *s);
bool source_exists(const char *filename);

// The file this thread is reading, an included one too, while it loads one
extern pl_thread_local const char *g_load_base;

// The last assert on this thread failed for want of memory, not because the db turned the clause away
extern pl_thread_local bool g_assert_oom;

// For prolog_load_context/2: the file being loaded and the one being read, NULL outside loading and, as in SWI, its initialization goals
extern pl_thread_local const char *g_load_source, *g_load_file;
extern pl_thread_local const module *g_load_module;

// What a relative file name in m resolves against: the file being read, else m's own

inline static const char *loading_base(const module *m)
{
	return g_load_base ? g_load_base : m->name;
}
size_t sprint_uint(char *dst, size_t size, pl_uint n, int base);
void format_double(double num, char *res, size_t reslen);
int format_integer(char *dst, cell *c, int grouping, int sep, int decimals, int radix);
const char *dump_key(const void *k, const void *v, const void *p);

extern pl_thread_local unsigned g_max_depth;

#define THREAD_STACK_SIZE (8 * 1024 * 1024)

#define slicecmp2(s1,l1,s2) slicecmp(s1,l1,s2,strlen(s2))

inline static int fake_strcmp(const void *ptr1, const void *ptr2, const void *param, void *l) {
	return strcmp(ptr1, ptr2);
}

void index_unlink_rule(predicate *pr, rule *r);

// A clause leaves its key chains when it leaves the main chain (declared here, not module.h, for this).

inline static void predicate_delink(predicate *pr, rule *r)
{
	if (r->cl.is_indexed)
		index_unlink_rule(pr, r);

	if (r->prev) r->prev->next = r->next;
	if (r->next) r->next->prev = r->prev;
	if (pr->head == r) pr->head = r->next;
	if (pr->tail == r) pr->tail = r->prev;
}

#define ENSURE(cond, ...) if (!(cond)) { printf("Error: no memory %s %d\n", __FILE__, __LINE__); abort(); }

inline static bool is_empty(const cell *c) {
	return c->tag == TAG_EMPTY;
}

#define CHECK_SENTINEL(expr, err_sentinel, ...) CHECK_SENTINEL_((expr), err_sentinel, ## __VA_ARGS__, error=true)
#define CHECK_SENTINEL_(expr, err_sentinel, on_error, ...) do { if((expr) == err_sentinel){on_error;}} while (0)

#define check_error(expr, ...) do { if ((expr) == 0) { __VA_ARGS__; return 0; } } while (0)
