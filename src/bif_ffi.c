#include <errno.h>
#include <limits.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#if USE_FFI
#include <dlfcn.h>
#include <ffi.h>
#endif

#include "module.h"
#include "query.h"

#define MAX_FFI_STRUCT_FIELDS UINT8_MAX

// These are pseudo tags just used here...

enum {
	FFI_TAG_VOID=TAG_END+1,
	FFI_TAG_SINT8,
	FFI_TAG_SINT16,
	FFI_TAG_SINT32,
	FFI_TAG_SINT64,
	FFI_TAG_UINT8,
	FFI_TAG_UINT16,
	FFI_TAG_UINT32,
	FFI_TAG_UINT64,
	FFI_TAG_USHORT,
	FFI_TAG_SHORT,
	FFI_TAG_UINT,
	FFI_TAG_SINT,
	FFI_TAG_ULONG,
	FFI_TAG_LONG,
	FFI_TAG_FP32,
	FFI_TAG_FP64,
	FFI_TAG_PTR,
	FFI_TAG_C_STR,
	FFI_TAG_C_CSTR,
	FFI_TAG_VAR,
	FFI_TAG_STRUCT,
	FFI_TAG_BOOL,		// a predicate's bool return, a test rather than an argument; elsewhere bool is uint8
	FFI_TAG_HANDLE,		// ptr(Type): a foreign handle of Type, made from a return and unwrapped from an argument
	FFI_TAG_HANDLE_FREE	// free(Type): a handle of Type that the call frees, dead after it
};

#define FFI_TAG_LAST FFI_TAG_HANDLE_FREE

// A predicate return that takes no argument of its own.

#define FFI_RET_DROPPED(t) (((t) == FFI_TAG_VOID) || ((t) == FFI_TAG_BOOL))

#define MARK_OUT(t) (((unsigned)(t) << 2) | 1)

// Two byte budgets, deliberately separate from MAX_FFI_ARGS. That one is
// a count of arguments; these are sizes in bytes, and the two have
// nothing to do with each other. They used to share it: the struct
// arguments of a call were packed end to end into a uint8_t
// bytes[MAX_FFI_ARGS], so all of them together had to fit in 64 bytes,
// and the packing loop had no bounds check - going over wrote past the
// array rather than failing. 64 bytes is less than one raylib Model (136)
// or Mesh (120), so the whole 3D model API was unreachable.
//
// Both buffers are stack-allocated per call, and both are now checked.

#define MAX_FFI_STRUCT_BYTES 4096	// all struct args of one call, together
#define MAX_FFI_RET_BYTES 4096		// one returned struct

typedef union result_ {
	float val_ffi_float;
	double val_ffi_double;
	uint8_t val_ffi_uint8;
	uint16_t val_ffi_uint16;
	uint32_t val_ffi_uint32;
	uint64_t val_ffi_uint64;
	int8_t val_ffi_sint8;
	int16_t val_ffi_sint16;
	int32_t val_ffi_sint32;
	int64_t val_ffi_sint64;
	unsigned short val_ffi_ushort;
	signed short val_ffi_sshort;
	unsigned int val_ffi_uint;
	signed int val_ffi_sint;
	unsigned long val_ffi_ulong;
	signed long val_ffi_slong;
	void *val_ffi_pointer;
} result;

// Where ffi_call() writes the return value. Separate from result so that
// the per-argument cells[] array stays one word per entry: only the
// single return needs room for a whole struct. Union alignment comes
// from result's members (8), which covers every struct we can describe.

typedef union ffi_ret_ {
	result val;
	uint8_t bytes[MAX_FFI_RET_BYTES];
} ffi_ret;

// Owns its name and field names, copied in after it: C_STR() pointers into the atom pool went stale when it grew.

typedef struct foreign_struct_ {
	const char *name;
	unsigned arity;
	uint8_t types[MAX_FFI_STRUCT_FIELDS];
	const char *names[MAX_FFI_STRUCT_FIELDS];
} foreign_struct;

#if USE_FFI
typedef struct nested_elements {
	ffi_type *elements[MAX_FFI_ARGS];
} nested_elements;
#endif

#if USE_FFI
// Prolog code names a shared library the Unix way - 'libfoo.so' - and
// every library/*.pl that uses the FFI is written that way. Two of the
// three platforms we build for want a different suffix, so map it here
// rather than making each of those files carry a platform switch.
//
// Windows was missing until now: dlopen there comes from the dlfcn-win32
// shim the CI installs, and it resolves through LoadLibrary, which will
// not find a .so under any circumstances. So library(gsl), library(curl),
// library(sqlite3) and library(raylib) could not load on Windows at all.

#if defined(__APPLE__)
#define SO_SUFFIX ".dylib"
#elif defined(_WIN32)
#define SO_SUFFIX ".dll"
#endif

#ifdef SO_SUFFIX
// The ".so" that starts the *extension*, not merely the first one in the
// string: a path like /opt/my.software/plugin.so has an earlier match,
// and rewriting that one produced a nonsense filename. Accepts a version
// suffix too, so libfoo.so.1 is still recognised.

static const char *find_so_ext(const char *filename)
{
	const char *found = NULL;

	for (const char *p = filename; (p = strstr(p, ".so")); p += 3) {
		const char *after = p + 3;

		if (!*after || (*after == '.'))
			found = p;
	}

	return found;
}

static char *swap_so_suffix(const char *filename, const char *ptr)
{
	size_t head = ptr - filename;
	size_t size = strlen(filename) - strlen(".so") + strlen(SO_SUFFIX) + 1;
	char *out = TPL_malloc(size);

	if (!out)
		return NULL;

	memcpy(out, filename, head);
	snprintf(out + head, size - head, "%s%s", SO_SUFFIX, ptr + strlen(".so"));
	return out;
}
#endif

// Why the last do_dlopen() failed: its first attempt's error, or a later one's about a file that is there, which
// says more than "not found" for another name or place, as "not a Mach-O file" for a .so on macOS does.

static pl_thread_local char s_dlopen_error[1024];
static pl_thread_local bool s_dlopen_found;

const char *do_dlopen_error(void)
{
	return s_dlopen_error;
}

static void *dlopen_try(const char *path, int mode)
{
	void *handle = dlopen(path, mode);
	const char *err;

	if (!handle && (err = dlerror())) {
		bool found = !access(path, F_OK);

		if (!s_dlopen_error[0] || (found && !s_dlopen_found)) {
			snprintf(s_dlopen_error, sizeof(s_dlopen_error), "%s", err);
			s_dlopen_found = found;
		}
	}

	return handle;
}

// dyld's default search misses Apple Silicon Homebrew and MacPorts, so a bare name also tries their lib dirs, and
// then a keg-only formula's, which Homebrew doesn't link into lib: libpq.dylib in opt/libpq/lib or opt/pq/lib.

static void *dlopen_search(const char *filename, int mode)
{
	void *handle = dlopen_try(filename, mode);

#ifdef __APPLE__
	static const char *dirs[] = {"/opt/homebrew/lib", "/opt/local/lib"};

	for (unsigned i = 0; !handle && !strchr(filename, '/') && (i < sizeof(dirs)/sizeof(*dirs)); i++) {
		char path[1024];

		if (snprintf(path, sizeof(path), "%s/%s", dirs[i], filename) < (int)sizeof(path))
			handle = dlopen_try(path, mode);
	}

	static const char *kegs[] = {"/opt/homebrew/opt", "/usr/local/opt"};
	size_t stem = strcspn(filename, ".");

	for (unsigned i = 0; !handle && !strchr(filename, '/') && (i < sizeof(kegs)/sizeof(*kegs)); i++) {
		for (unsigned skip = 0; !handle && (skip <= 3); skip += 3) {
			char path[1024];

			if (skip && strncmp(filename, "lib", 3))
				break;

			if ((stem > skip) && (snprintf(path, sizeof(path), "%s/%.*s/lib/%s", kegs[i], (int)(stem - skip), filename + skip, filename) < (int)sizeof(path)))
				handle = dlopen_try(path, mode);
		}
	}
#endif

	return handle;
}

void *do_dlopen(const char *filename, int flag)
{
	int mode = !flag ? RTLD_LAZY | RTLD_GLOBAL : flag;
	s_dlopen_error[0] = '\0';
	s_dlopen_found = false;

#ifdef SO_SUFFIX
	const char *ptr = find_so_ext(filename);

	if (ptr) {
		char *filename2 = swap_so_suffix(filename, ptr);

		if (filename2) {
			void *handle = dlopen_search(filename2, mode);
			TPL_free(filename2);

			// Fall through to the name as written if that missed: a
			// platform may genuinely carry a .so, and reporting the
			// error against the name the user gave is friendlier.

			if (handle)
				return handle;
		}
	}
#endif

	return dlopen_search(filename, mode);
}

static bool bif_sys_dlopen_3(query *q)
{
	GET_FIRST_TEXT(p1,atom);
	GET_NEXT_ARG(p2,integer);
	GET_NEXT_ARG(p3,var);
	GET_INT(flags, p2, INT_MIN, INT_MAX, "representation_error", "int", "representation_error", "int");
	void *handle = do_dlopen(C_STR(q, p1), (int)flags);
	if (!handle) return false;
	cell tmp;
	make_uint(&tmp, (pl_int)(size_t)handle);
	tmp.flags |= FLAG_INT_HANDLE | FLAG_HANDLE_DLL;
	return unify(q, p3, p3_ctx, &tmp, q->st.cur_ctx);
}

static bool bif_sys_dlsym_3(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_TEXT(p2,atom);
	GET_NEXT_ARG(p3,var);
	size_t handle = get_smalluint(p1);
	const char *symbol = C_STR(q, p2);

	if (!(p1->flags & FLAG_INT_HANDLE) && !(p1->flags & FLAG_HANDLE_DLL))
		return throw_error(q, p1, p1_ctx, "existence_error", "handle");

	void *ptr = dlsym((void*)handle, symbol);
	if (!ptr) return false;
	cell tmp;
	make_uint(&tmp, (pl_int)(size_t)ptr);
	tmp.flags |= FLAG_INT_HANDLE;
	return unify(q, p3, p3_ctx, &tmp, q->st.cur_ctx);
}

// The pointer held in a pointer-typed global, which $dlsym only gives the address
// of. GSL hands out its interpolation types this way, as do other libraries their
// singletons, and a library with no accessor for one is otherwise out of reach.

static bool bif_sys_dlsym_deref_3(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_TEXT(p2,atom);
	GET_NEXT_ARG(p3,var);
	size_t handle = get_smalluint(p1);
	const char *symbol = C_STR(q, p2);

	if (!(p1->flags & FLAG_INT_HANDLE) && !(p1->flags & FLAG_HANDLE_DLL))
		return throw_error(q, p1, p1_ctx, "existence_error", "handle");

	void **ptr = dlsym((void*)handle, symbol);
	if (!ptr || !*ptr) return false;
	cell tmp;
	make_uint(&tmp, (pl_int)(size_t)*ptr);
	tmp.flags |= FLAG_INT_HANDLE;
	return unify(q, p3, p3_ctx, &tmp, q->st.cur_ctx);
}

int do_dlclose(void *handle)
{
	return dlclose(handle);
}

static bool bif_sys_dlclose_1(query *q)
{
	GET_FIRST_ARG(p1,integer);
	size_t handle = get_smalluint(p1);

	if (!(p1->flags & FLAG_INT_HANDLE) && !(p1->flags & FLAG_HANDLE_DLL))
		return throw_error(q, p1, p1_ctx, "existence_error", "handle");

	return do_dlclose((void*)handle) ? false : true;
}

// Only fortab holds a struct, everything else looking it up by name, so declaring one again swaps in a new one.

static bool register_struct(prolog *pl, const char *name, unsigned arity, const uint8_t *types, const char **names)
{
	size_t len = strlen(name) + 1;

	for (unsigned i = 0; i < arity; i++)
		len += strlen(names[i]) + 1;

	foreign_struct *ptr = TPL_calloc(1, sizeof(foreign_struct) + len);

	if (!ptr)
		return false;

	char *dst = (char*)(ptr + 1);
	size_t n = strlen(name) + 1;
	memcpy(dst, name, n);
	ptr->name = dst;
	dst += n;
	ptr->arity = arity;
	memcpy(ptr->types, types, arity);

	for (unsigned i = 0; i < arity; i++) {
		n = strlen(names[i]) + 1;
		memcpy(dst, names[i], n);
		ptr->names[i] = dst;
		dst += n;
	}

	foreign_struct *old;

	if (!sl_get(pl->fortab, name, (void*)&old)) {
		if (!sl_app(pl->fortab, ptr->name, ptr)) {
			TPL_free(ptr);
			return false;
		}
	} else if (sl_replace(pl->fortab, name, old, ptr->name, ptr))
		TPL_free(old);
	else {
		TPL_free(ptr);
		return false;
	}

	return true;
}

// An out-param tag is MARK_OUT(t) = 4t+1, which is always larger than
// the largest plain tag, so this test is exact rather than a bit trick.
// FFI_TAG_LAST is the largest; tested against STRUCT, a bool return went to libffi as a pointer.

#define IS_OUT(t) ((t) > FFI_TAG_LAST)

_Static_assert(MARK_OUT(FFI_TAG_VOID) > FFI_TAG_LAST, "an output tag must sit above every plain one");
_Static_assert(MARK_OUT(FFI_TAG_LAST) <= UINT8_MAX, "an output tag must fit the uint8_t it is kept in");

// One row per FFI type. Everything the rest of this file needs to know
// about a type lives here: the name it is written as in a signature,
// its libffi type, and the culprit reported by a type_error. Aliases
// (uchar/bool for uint8, schar for sint8) are extra rows sharing a tag;
// the first row for a tag is its canonical one.
//
// This replaces twelve hand-written if-else chains over the same 22
// values. Two of those chains had drifted: sint64 arguments were being
// described to libffi as sint32, and a -sint8 out-param was read back
// through a 32-bit union member. Both were single wrong tokens in the
// middle of forty near-identical lines.

typedef struct {
	const char *name;
	uint8_t tag;
	ffi_type *type;
	const char *err;
} ffi_typeinfo;

static const ffi_typeinfo g_ffi_typeinfo[] = {
	{"void",   FFI_TAG_VOID,   &ffi_type_void,    "void"},
	{"uint8",  FFI_TAG_UINT8,  &ffi_type_uint8,   "integer"},
	{"uchar",  FFI_TAG_UINT8,  &ffi_type_uint8,   "integer"},
	{"bool",   FFI_TAG_UINT8,  &ffi_type_uint8,   "integer"},
	{"uint16", FFI_TAG_UINT16, &ffi_type_uint16,  "integer"},
	{"uint32", FFI_TAG_UINT32, &ffi_type_uint32,  "integer"},
	{"uint64", FFI_TAG_UINT64, &ffi_type_uint64,  "integer"},
	{"uint",   FFI_TAG_UINT,   &ffi_type_uint,    "integer"},
	{"ushort", FFI_TAG_USHORT, &ffi_type_ushort,  "integer"},
	{"ulong",  FFI_TAG_ULONG,  &ffi_type_ulong,   "integer"},
	{"sint8",  FFI_TAG_SINT8,  &ffi_type_sint8,   "integer"},
	{"schar",  FFI_TAG_SINT8,  &ffi_type_sint8,   "integer"},
	{"sint16", FFI_TAG_SINT16, &ffi_type_sint16,  "integer"},
	{"sint32", FFI_TAG_SINT32, &ffi_type_sint32,  "integer"},
	{"sint64", FFI_TAG_SINT64, &ffi_type_sint64,  "integer"},
	{"sint",   FFI_TAG_SINT,   &ffi_type_sint,    "integer"},
	{"int",    FFI_TAG_SINT,   &ffi_type_sint,    "integer"},
	{"sshort", FFI_TAG_SHORT,  &ffi_type_sshort,  "integer"},
	{"short",  FFI_TAG_SHORT,  &ffi_type_sshort,  "integer"},
	{"slong",  FFI_TAG_LONG,   &ffi_type_slong,   "integer"},
	{"long",   FFI_TAG_LONG,   &ffi_type_slong,   "integer"},
	{"float",  FFI_TAG_FP32,   &ffi_type_float,   "float"},
	{"double", FFI_TAG_FP64,   &ffi_type_double,  "float"},
	{"ptr",    FFI_TAG_PTR,    &ffi_type_pointer, "stream"},
	{"cstr",   FFI_TAG_C_STR,  &ffi_type_pointer, "atom"},
	{"ccstr",  FFI_TAG_C_CSTR, &ffi_type_pointer, "atom"},
	// Scryer's spellings, after the canonical rows so ffi_info() never picks one
	{"longlong",  FFI_TAG_SINT64, &ffi_type_sint64, "integer"},
	{"ulonglong", FFI_TAG_UINT64, &ffi_type_uint64, "integer"},
#if CHAR_MIN < 0
	{"char",   FFI_TAG_SINT8,  &ffi_type_sint8,   "integer"},
#else
	{"char",   FFI_TAG_UINT8,  &ffi_type_uint8,   "integer"},
#endif
	{"i8",     FFI_TAG_SINT8,  &ffi_type_sint8,   "integer"},
	{"i16",    FFI_TAG_SINT16, &ffi_type_sint16,  "integer"},
	{"i32",    FFI_TAG_SINT32, &ffi_type_sint32,  "integer"},
	{"i64",    FFI_TAG_SINT64, &ffi_type_sint64,  "integer"},
	{"u8",     FFI_TAG_UINT8,  &ffi_type_uint8,   "integer"},
	{"u16",    FFI_TAG_UINT16, &ffi_type_uint16,  "integer"},
	{"u32",    FFI_TAG_UINT32, &ffi_type_uint32,  "integer"},
	{"u64",    FFI_TAG_UINT64, &ffi_type_uint64,  "integer"},
	{"f32",    FFI_TAG_FP32,   &ffi_type_float,   "float"},
	{"f64",    FFI_TAG_FP64,   &ffi_type_double,  "float"},
	{NULL,     0,              NULL,              NULL}
};

// The canonical row for a tag, or NULL for a tag with no fixed libffi
// type (struct) or no C type at all (var).

static const ffi_typeinfo *ffi_info(uint8_t tag)
{
	for (const ffi_typeinfo *p = g_ffi_typeinfo; p->name; p++) {
		if (p->tag == tag)
			return p;
	}

	return NULL;
}

// Name as written in a signature -> tag. False if it isn't a known
// type name, which the callers treat as naming a struct.

static bool parse_ffi_type(const char *name, uint8_t *tag)
{
	for (const ffi_typeinfo *p = g_ffi_typeinfo; p->name; p++) {
		if (!strcmp(p->name, name)) {
			*tag = p->tag;
			return true;
		}
	}

	return false;
}

// The type_error culprit for a tag.

static const char *ffi_err_of(uint8_t tag)
{
	const ffi_typeinfo *p = ffi_info(IS_OUT(tag) ? (uint8_t)(tag >> 2) : tag);
	return p ? p->err : (tag == FFI_TAG_VAR ? "var" : "invalid");
}

// The libffi type for a tag. NULL for anything whose ffi_type can only
// be built at call time - that is, structs - and for tags that aren't
// real C types.

static ffi_type *ffi_type_of(uint8_t tag)
{
	if (IS_OUT(tag))
		return &ffi_type_pointer;	// out-params are passed by pointer

	if (tag == FFI_TAG_BOOL)
		return &ffi_type_uint8;

	if ((tag == FFI_TAG_HANDLE) || (tag == FFI_TAG_HANDLE_FREE))
		return &ffi_type_pointer;

	const ffi_typeinfo *p = ffi_info(tag);
	return p ? p->type : NULL;
}

// The base type of an output argument's tag: MARK_OUT() puts every output tag above every input one.

#define OUT_BASE(t) ((uint8_t)((t) >> 2))

// A type passed as one value: a scalar, a pointer or a string, the run of the enum from sint8 to ccstr.

static inline bool ffi_scalar(uint8_t tag)
{
	return (tag >= FFI_TAG_SINT8) && (tag <= FFI_TAG_C_CSTR);
}

// An unsigned 64-bit C value past a smallint travels as a bigint: false for a cell that is no bigint in range.

static bool ffi_bigint_u64(const cell *c, uint64_t *out)
{
	mp_usmall u;

	if (!is_bigint(c) || (mp_int_to_uint(&c->val_bigint->ival, &u) != MP_OK))
		return false;

	*out = (uint64_t)u;
	return true;
}

// The bigint for one, made in tmp for the caller to unshare: 1, or -1 for no memory.

__attribute__((noinline, cold))
static int ffi_make_big_u64(cell *tmp, uint64_t v)
{
	*tmp = (cell){0};
	tmp->tag = TAG_INT;
	tmp->num_cells = 1;

	if (!(tmp->val_bigint = TPL_malloc(sizeof(bigint))))
		return -1;

	tmp->val_bigint->refcnt = 1;

	if (mp_int_init_uvalue(&tmp->val_bigint->ival, v) != MP_OK) {
		TPL_free(tmp->val_bigint);
		return -1;
	}

	tmp->flags = FLAG_INT_BIG | FLAG_MANAGED;
	return 1;
}

// Puts an argument where libffi reads it, once it has checked c can be passed as tag: an input's value in its slot
// at the C type's width, an output as a pointer to its slot for the callee to write through. result is a union, so
// every member is at the slot's own address. Checking and marshalling in one switch reads the tag once.
//
// An unbound variable always passes the check: an output takes one, and the chain this replaced ended by comparing
// an FFI tag with a cell tag, which never match, so it let any variable through. Only a predicate takes a pointer
// as an atom. FFI_ARG_TYPE is a c that does not fit, FFI_ARG_RANGE an integer outside the C type's range, FFI_ARG_NONE
// a type with nothing to marshal here: void, var, or a struct, which the caller checks and packs itself.
//
// It and ffi_to_term() are kept inline, being on every call: out of line they cost about sixty instructions a
// foreign call more than the chains they replaced.

// Part of a mapped file for C, copied to the heap as it has no NUL after it, or NULL if there was no memory. Bytes stay
// as they are, for C to have.

static const char *ffi_slice(query *q, const cell *c)
{
	cell *tmp = alloc_heap(q, 1);
	return tmp && make_stringn(tmp, C_STR(q, c), C_STRLEN(q, c)) ? C_STR(q, tmp) : NULL;
}

// An atom's text for C, with [] as "": "" reads as [], so C never gets "[]" for an empty string.

static inline const char *ffi_text(query *q, cell *c)
{
	return is_nil(c) ? "" : is_slice(c) ? ffi_slice(q, c) : C_STR(q, c);
}

static inline size_t ffi_text_len(query *q, cell *c)
{
	return is_nil(c) ? 0 : C_STRLEN(q, c);
}

enum { FFI_ARG_OK, FFI_ARG_TYPE, FFI_ARG_NONE, FFI_ARG_RANGE, FFI_ARG_MEMORY };

#define FFI_FITS(test) if (!(test) && !is_var(c)) return FFI_ARG_TYPE

// An integer out of a C type's range is domain_error(fixed_sized_int, N), as in Scryer; it was cut to the width.

#define FFI_INT_DOMAIN "fixed_sized_int"

// Whether v is in [lo, hi], hi unsigned so that one test serves every C integer type up to uint64.

static inline bool ffi_int_fits(pl_int v, pl_int lo, uint64_t hi)
{
	return (v >= lo) && ((v < 0) || ((uint64_t)v <= hi));
}

#define FFI_INT(lo, hi) \
	if (!is_var(c) && (!is_smallint(c) || !ffi_int_fits(c->val_int, lo, hi))) return is_integer(c) ? FFI_ARG_RANGE : FFI_ARG_TYPE

__attribute__((always_inline))
inline static int ffi_marshal(query *q, uint8_t tag, cell *c, bool predicate, result *slot, void **s_arg, void **arg_value)
{
	switch (tag) {
	case FFI_TAG_UINT8:  FFI_INT(0, UINT8_MAX); slot->val_ffi_uint8 = c->val_uint; break;
	case FFI_TAG_UINT16: FFI_INT(0, UINT16_MAX); slot->val_ffi_uint16 = c->val_uint; break;
	case FFI_TAG_UINT32: FFI_INT(0, UINT32_MAX); slot->val_ffi_uint32 = c->val_uint; break;
	case FFI_TAG_UINT64:
		if (is_bigint(c) && ffi_bigint_u64(c, &slot->val_ffi_uint64)) break;
		FFI_INT(0, UINT64_MAX); slot->val_ffi_uint64 = c->val_uint; break;
	case FFI_TAG_UINT:   FFI_INT(0, UINT_MAX); slot->val_ffi_uint = c->val_uint; break;
	case FFI_TAG_USHORT: FFI_INT(0, USHRT_MAX); slot->val_ffi_ushort = c->val_uint; break;
	case FFI_TAG_ULONG: {
		uint64_t u;
		if ((sizeof(unsigned long) == sizeof(u)) && is_bigint(c) && ffi_bigint_u64(c, &u)) { slot->val_ffi_ulong = u; break; }
		FFI_INT(0, ULONG_MAX); slot->val_ffi_ulong = c->val_uint; break;
	}
	case FFI_TAG_SINT8:  FFI_INT(INT8_MIN, INT8_MAX); slot->val_ffi_sint8 = c->val_int; break;
	case FFI_TAG_SINT16: FFI_INT(INT16_MIN, INT16_MAX); slot->val_ffi_sint16 = c->val_int; break;
	case FFI_TAG_SINT32: FFI_INT(INT32_MIN, INT32_MAX); slot->val_ffi_sint32 = c->val_int; break;
	case FFI_TAG_SINT64: FFI_INT(INT64_MIN, INT64_MAX); slot->val_ffi_sint64 = c->val_int; break;
	case FFI_TAG_SINT:   FFI_INT(INT_MIN, INT_MAX); slot->val_ffi_sint = c->val_int; break;
	case FFI_TAG_SHORT:  FFI_INT(SHRT_MIN, SHRT_MAX); slot->val_ffi_sshort = c->val_int; break;
	case FFI_TAG_LONG:   FFI_INT(LONG_MIN, LONG_MAX); slot->val_ffi_slong = c->val_int; break;
	case FFI_TAG_FP32:   FFI_FITS(is_float(c)); slot->val_ffi_float = c->val_float; break;
	case FFI_TAG_FP64:   FFI_FITS(is_float(c)); slot->val_ffi_double = c->val_float; break;

	case FFI_TAG_PTR:
		FFI_FITS(is_smallint(c) || (predicate && is_atom(c)));
		slot->val_ffi_pointer = is_atom(c) ? (void*)ffi_text(q, c) : (void*)c->val_ptr;
		if (!slot->val_ffi_pointer && is_slice(c)) return FFI_ARG_MEMORY;
		break;

	case FFI_TAG_C_STR:
		FFI_FITS(is_atom(c));
		slot->val_ffi_pointer = is_atom(c) ? (void*)ffi_text(q, c) : (void*)c->val_ptr;
		if (!slot->val_ffi_pointer && is_slice(c)) return FFI_ARG_MEMORY;
		break;

	case FFI_TAG_C_CSTR:
		FFI_FITS(is_atom(c));
		slot->val_ffi_pointer = (void*)ffi_text(q, c);
		if (!slot->val_ffi_pointer) return FFI_ARG_MEMORY;
		break;

	default:
		// An output, or void, var or struct: only an unbound variable fits any of them.

		if (!is_var(c))
			return FFI_ARG_TYPE;

		if (!IS_OUT(tag) || (!ffi_scalar(OUT_BASE(tag)) && (OUT_BASE(tag) != FFI_TAG_HANDLE)))
			return FFI_ARG_NONE;

		// A string or handle output starts NULL, as a callee that leaves it alone gives none: it was the variable's name.

		if ((OUT_BASE(tag) == FFI_TAG_C_STR) || (OUT_BASE(tag) == FFI_TAG_C_CSTR) || (OUT_BASE(tag) == FFI_TAG_HANDLE))
			slot->val_ffi_pointer = NULL;

		*s_arg = slot;
		*arg_value = s_arg;
		return FFI_ARG_OK;
	}

	*arg_value = slot;
	return FFI_ARG_OK;
}

#undef FFI_FITS
#undef FFI_INT

// The error for an argument ffi_marshal() refused as FFI_ARG_TYPE, FFI_ARG_RANGE or FFI_ARG_MEMORY.

static bool ffi_arg_error(query *q, int st, uint8_t tag, cell *c, pl_ctx c_ctx)
{
	CHECKED(st != FFI_ARG_MEMORY);

	if (st == FFI_ARG_RANGE)
		return throw_error(q, c, c_ctx, "domain_error", FFI_INT_DOMAIN);

	return throw_error(q, c, c_ctx, "type_error", ffi_err_of(tag));
}

// An argument of ptr(Type) or free(Type), or a handle where a ptr is wanted: OK with its address in the slot, BAD for
// ffi_handle_error() to raise, NONE for ffi_marshal(). A bare address is still taken, as a view's is.

enum { FFI_HANDLE_OK, FFI_HANDLE_BAD, FFI_HANDLE_NONE };

static int ffi_handle_arg(uint8_t tag, pl_idx type, const cell *c, result *slot, void **arg_value)
{
	if ((tag != FFI_TAG_HANDLE) && (tag != FFI_TAG_HANDLE_FREE) && !((tag == FFI_TAG_PTR) && is_foreign(c)))
		return FFI_HANDLE_NONE;

	if (is_foreign(c)) {
		if (!foreign_usable(c, tag == FFI_TAG_PTR ? 0 : type))
			return FFI_HANDLE_BAD;

		slot->val_ffi_pointer = c->val_blob->ptr;
	} else if (is_smallint(c))
		slot->val_ffi_pointer = (void*)c->val_ptr;
	else
		return FFI_HANDLE_BAD;

	*arg_value = slot;
	return FFI_HANDLE_OK;
}

// The error for an argument ffi_handle_arg() found BAD, returned as any throw is; the name is copied for the same reason.

static bool ffi_handle_error(query *q, uint8_t tag, pl_idx type, cell *c, pl_ctx c_ctx)
{
	if (is_foreign(c))
		return throw_foreign_error(q, c, c_ctx, tag == FFI_TAG_PTR ? 0 : type);

	char name[256];
	snprintf(name, sizeof(name), "%s", GET_POOL(q, type));
	return throw_error(q, c, c_ctx, is_var(c) ? "instantiation_error" : "type_error", name);
}

// The term for a value of C type tag, read at the C type's width: 1, or 0 for a NULL string, which is how a
// C function says "none" and is no atom, or -1 for a string that could not be made.
//
// A return is widened: libffi hands back an integer narrower than ffi_arg as a whole ffi_arg, which on a
// big-endian machine leaves it at the far end of the slot, so it is read whole and cut down. An output is not.

#define FFI_NARROW(type, member) (widened ? (type)w : v->member)

__attribute__((always_inline))
inline static int ffi_to_term(uint8_t tag, const result *v, bool widened, cell *tmp)
{
	ffi_arg w;
	memcpy(&w, v, sizeof(w));

	switch (tag) {
	case FFI_TAG_UINT8:  make_int(tmp, FFI_NARROW(uint8_t, val_ffi_uint8)); break;
	case FFI_TAG_UINT16: make_int(tmp, FFI_NARROW(uint16_t, val_ffi_uint16)); break;
	case FFI_TAG_UINT32: make_int(tmp, FFI_NARROW(uint32_t, val_ffi_uint32)); break;
	case FFI_TAG_UINT64:
		if (v->val_ffi_uint64 > (uint64_t)PL_INT_MAX) return ffi_make_big_u64(tmp, v->val_ffi_uint64);
		make_int(tmp, v->val_ffi_uint64); break;
	case FFI_TAG_UINT:   make_int(tmp, FFI_NARROW(unsigned int, val_ffi_uint)); break;
	case FFI_TAG_USHORT: make_int(tmp, FFI_NARROW(unsigned short, val_ffi_ushort)); break;
	case FFI_TAG_ULONG: {
		uint64_t u = FFI_NARROW(unsigned long, val_ffi_ulong);
		if (u > (uint64_t)PL_INT_MAX) return ffi_make_big_u64(tmp, u);
		make_int(tmp, u); break;
	}
	case FFI_TAG_SINT8:  make_int(tmp, FFI_NARROW(int8_t, val_ffi_sint8)); break;
	case FFI_TAG_SINT16: make_int(tmp, FFI_NARROW(int16_t, val_ffi_sint16)); break;
	case FFI_TAG_SINT32: make_int(tmp, FFI_NARROW(int32_t, val_ffi_sint32)); break;
	case FFI_TAG_SINT64: make_int(tmp, v->val_ffi_sint64); break;
	case FFI_TAG_SINT:   make_int(tmp, FFI_NARROW(signed int, val_ffi_sint)); break;
	case FFI_TAG_SHORT:  make_int(tmp, FFI_NARROW(signed short, val_ffi_sshort)); break;
	case FFI_TAG_LONG:   make_int(tmp, FFI_NARROW(signed long, val_ffi_slong)); break;
	case FFI_TAG_FP32:   make_float(tmp, v->val_ffi_float); break;
	case FFI_TAG_FP64:   make_float(tmp, v->val_ffi_double); break;
	case FFI_TAG_PTR:    make_ptr(tmp, v->val_ffi_pointer); break;
	case FFI_TAG_C_STR:
	case FFI_TAG_C_CSTR:
		if (!v->val_ffi_pointer)
			return 0;

		return make_cstring(tmp, v->val_ffi_pointer) ? 1 : -1;
	default:
		return 0;
	}

	return 1;
}

#undef FFI_NARROW

// One scalar field of a struct, put at dst at the width libffi describes it with: its size, or 0 for a field
// that is itself a struct. ffi_type_uint, _ushort, _ulong and the rest are aliases of the fixed widths.

// Whether h can be packed as a scalar field of type t, checked as ffi_marshal() checks an argument: an integer in
// the field's range, a bigint only for uint64, in an integer field and a float in a float field. Else *expected names
// the type for the type error, is ffi_out_of_range for an integer out of range, or is NULL for an unbound h.

static const char ffi_out_of_range[] = FFI_INT_DOMAIN;

static bool ffi_field_fits(const ffi_type *t, const cell *h, const char **expected)
{
	uint64_t u, hi;
	pl_int lo;
	*expected = NULL;

	if (is_var(h))
		return false;

	switch (t->type) {
	case FFI_TYPE_FLOAT:
	case FFI_TYPE_DOUBLE:
		*expected = "float";
		return is_float(h);
	case FFI_TYPE_UINT64:
		if (is_bigint(h) && ffi_bigint_u64(h, &u)) return true;
		lo = 0; hi = UINT64_MAX; break;
	case FFI_TYPE_UINT8:  lo = 0; hi = UINT8_MAX; break;
	case FFI_TYPE_UINT16: lo = 0; hi = UINT16_MAX; break;
	case FFI_TYPE_UINT32: lo = 0; hi = UINT32_MAX; break;
	case FFI_TYPE_SINT8:  lo = INT8_MIN; hi = INT8_MAX; break;
	case FFI_TYPE_SINT16: lo = INT16_MIN; hi = INT16_MAX; break;
	case FFI_TYPE_SINT32: lo = INT32_MIN; hi = INT32_MAX; break;
	case FFI_TYPE_SINT64: lo = INT64_MIN; hi = INT64_MAX; break;
	case FFI_TYPE_INT:    lo = INT_MIN; hi = INT_MAX; break;
	default:
		return true;
	}

	*expected = is_integer(h) ? ffi_out_of_range : "integer";
	return is_smallint(h) && ffi_int_fits(h->val_int, lo, hi);
}

// Raises the error for a field ffi_field_fits() refused.

static void ffi_field_error(query *q, cell *h, pl_ctx h_ctx, const char *expected)
{
	if (expected == ffi_out_of_range)
		throw_error(q, h, h_ctx, "domain_error", expected);
	else if (expected)
		throw_error(q, h, h_ctx, "type_error", expected);
	else
		throw_error(q, h, h_ctx, "instantiation_error", "not_sufficiently_instantiated");
}

static size_t ffi_pack_field(const ffi_type *t, cell *h, uint8_t *dst)
{
	result r;

	switch (t->type) {
	case FFI_TYPE_UINT8:   r.val_ffi_uint8 = h->val_uint; break;
	case FFI_TYPE_UINT16:  r.val_ffi_uint16 = h->val_uint; break;
	case FFI_TYPE_UINT32:  r.val_ffi_uint32 = h->val_uint; break;
	case FFI_TYPE_UINT64:
		if (!is_bigint(h)) r.val_ffi_uint64 = h->val_uint;
		else if (!ffi_bigint_u64(h, &r.val_ffi_uint64)) r.val_ffi_uint64 = 0;
		break;
	case FFI_TYPE_SINT8:   r.val_ffi_sint8 = h->val_int; break;
	case FFI_TYPE_SINT16:  r.val_ffi_sint16 = h->val_int; break;
	case FFI_TYPE_SINT32:  r.val_ffi_sint32 = h->val_int; break;
	case FFI_TYPE_SINT64:  r.val_ffi_sint64 = h->val_int; break;
	case FFI_TYPE_INT:     r.val_ffi_sint = h->val_int; break;
	case FFI_TYPE_FLOAT:   r.val_ffi_float = h->val_float; break;
	case FFI_TYPE_DOUBLE:  r.val_ffi_double = h->val_float; break;
	case FFI_TYPE_POINTER: r.val_ffi_pointer = is_foreign(h) ? h->val_blob->ptr : (void*)(size_t)h->val_uint; break;
	default: return 0;
	}

	memcpy(dst, &r, t->size);
	return t->size;
}

// The term for one scalar field of a returned struct, read at src: its size, or 0 for a field it can't read.

static size_t ffi_unpack_field(const ffi_type *t, const uint8_t *src, cell *tmp)
{
	switch (t->type) {
	case FFI_TYPE_UINT8:   make_uint(tmp, *(const uint8_t*)src); break;
	case FFI_TYPE_UINT16:  make_uint(tmp, *(const uint16_t*)src); break;
	case FFI_TYPE_UINT32:  make_uint(tmp, *(const uint32_t*)src); break;
	case FFI_TYPE_UINT64: {
		uint64_t u = *(const uint64_t*)src;
		if (u <= (uint64_t)PL_INT_MAX) make_int(tmp, (pl_int)u);
		else if (ffi_make_big_u64(tmp, u) < 0) return 0;
		break;
	}
	case FFI_TYPE_SINT8:   make_int(tmp, *(const int8_t*)src); break;
	case FFI_TYPE_SINT16:  make_int(tmp, *(const int16_t*)src); break;
	case FFI_TYPE_SINT32:  make_int(tmp, *(const int32_t*)src); break;
	case FFI_TYPE_SINT64:  make_int(tmp, *(const int64_t*)src); break;
	case FFI_TYPE_INT:     make_int(tmp, *(const int*)src); break;
	case FFI_TYPE_FLOAT:   make_float(tmp, *(const float*)src); break;
	case FFI_TYPE_DOUBLE:  make_float(tmp, *(const double*)src); break;
	case FFI_TYPE_POINTER: make_uint(tmp, *(const size_t*)src); break;
	default: return 0;
	}

	return t->size;
}

// A registered predicate or evaluable, never moved or freed as biftab and compiled calls hold it, so registering
// it again updates it in place. Owns its name and its struct return's name, as foreign_struct does.

typedef struct ffi_entry_ {
	builtins b;							// first, so an entry is its builtins
	struct ffi_entry_ *next;
	ffi_cif cif;
	ffi_type **args;
	unsigned args_cap;
	unsigned nfixed;					// C arguments before a '...', or MAX_FFI_ARGS for none
	builtins *pl_atomic twin;			// a predicate's evaluable of the same name and arity, for an expression
	pl_idx type_atoms[MAX_FFI_ARGS];	// the type atom of each ptr(Type), free(Type) or struct slot, the return's last
	char name[];
} ffi_entry;

// The evaluable of a foreign predicate's name and arity, which an expression tagged with the predicate wants.

builtins *ffi_evaluable_twin(const builtins *bif_ptr)
{
	return bif_ptr->ffi && !bif_ptr->evaluable ? ((const ffi_entry*)bif_ptr)->twin : NULL;
}

// A variadic function's cif says where its fixed arguments end, as Apple's arm64 ABI passes the rest on the stack.

static ffi_status ffi_prep(ffi_cif *cif, const ffi_entry *e, unsigned nargs, ffi_type *ret, ffi_type **args)
{
	if (e->nfixed < nargs)
		return ffi_prep_cif_var(cif, FFI_DEFAULT_ABI, e->nfixed, nargs, ret, args);

	return ffi_prep_cif(cif, FFI_DEFAULT_ABI, nargs, ret, args);
}

// A variadic argument takes C's default promotions, which libffi insists on: float to double, narrower than int to int.

static uint8_t ffi_promote(uint8_t tag)
{
	switch (tag) {
	case FFI_TAG_FP32:
		return FFI_TAG_FP64;
	case FFI_TAG_SINT8: case FFI_TAG_SINT16: case FFI_TAG_SHORT:
	case FFI_TAG_UINT8: case FFI_TAG_UINT16: case FFI_TAG_USHORT:
		return FFI_TAG_SINT;
	default:
		return tag;
	}
}

static ffi_entry *g_ffi_entries = NULL;

// Build the cif once, at registration. Everything it needs - the arg
// types and the return type - is fixed by the signature, so the only
// reason to defer it is a struct, whose ffi_type is assembled per call
// from the foreign_struct table.

static void precompile_cif(ffi_entry *e)
{
	builtins *ptr = &e->b;
	ptr->cif = NULL;

	// A predicate carries the return as a trailing argument, so its own arity is one
	// more than the C function's; an evaluable returns through q->accum and does not.

	unsigned nargs = (ptr->evaluable || FFI_RET_DROPPED(ptr->ret_type)) ? ptr->arity : ptr->arity - 1;
	ffi_type *ret = ffi_type_of(ptr->ret_type);

	if (!ret || (nargs > MAX_FFI_ARGS))
		return;

	if (nargs > e->args_cap) {
		ffi_type **at = TPL_realloc(e->args, nargs * sizeof(*at));

		if (!at)
			return;

		e->args = at;
		e->args_cap = nargs;
	}

	for (unsigned i = 0; i < nargs; i++) {
		ffi_type *t = ffi_type_of(ptr->types[i]);

		if (!t)
			return;				// a struct arg: leave it per-call

		e->args[i] = t;
	}

	if (ffi_prep(&e->cif, e, nargs, ret, e->args) != FFI_OK)
		return;

	ptr->cif = &e->cif;
}

// The entry registered as name/arity, predicate or evaluable, in this instance, if any.

static ffi_entry *find_ffi_entry(prolog *pl, pl_idx key, unsigned arity, bool evaluable)
{
	sliter space, *iter = sl_find_key(pl->biftab, (void*)(size_t)key, &space);
	builtins *ptr;

	while (sl_next_key(iter, (void**)&ptr)) {
		if (ptr->ffi && (ptr->arity == arity) && (ptr->evaluable == evaluable)) {
			sl_done(iter);
			return (ffi_entry*)ptr;
		}
	}

	sl_done(iter);
	return NULL;
}

// types holds arity tags; a predicate's last is its return slot, which a void function drops from its own arity.
// nfixed is how many arguments come before a '...' in the signature, or negative for none. type_atoms, if given,
// holds arity type atoms for the ptr(Type), free(Type) and struct slots.

static bool register_ffi(prolog *pl, const char *name, unsigned arity, void *fn, uint8_t *types, uint8_t ret_type, const char *ret_name, bool evaluable, int nfixed, const pl_idx *type_atoms)
{
	unsigned own_arity = (!evaluable && FFI_RET_DROPPED(ret_type)) ? arity - 1 : arity;
	pl_idx key = new_atom(pl, name);

	if (key == ERR_IDX)
		return false;

	ffi_entry *e = find_ffi_entry(pl, key, own_arity, evaluable);
	const bool fresh = !e;
	char *ret_copy = NULL;

	if ((ret_type == FFI_TAG_STRUCT) && ret_name && !(ret_copy = TPL_strdup(ret_name)))
		return false;

	if (fresh) {
		size_t len = strlen(name) + 1;

		if (!(e = TPL_calloc(1, sizeof(ffi_entry) + len))) {
			TPL_free(ret_copy);
			return false;
		}

		memcpy(e->name, name, len);
		e->b.name = e->name;
		e->b.arity = own_arity;
		e->b.evaluable = evaluable;
		e->b.ffi = true;
	}

	builtins *ptr = &e->b;
	ptr->fn = fn;
	memcpy(ptr->types, types, arity);
	memset(e->type_atoms, 0, sizeof(e->type_atoms));

	if (type_atoms)
		memcpy(e->type_atoms, type_atoms, arity * sizeof(*type_atoms));
	e->nfixed = nfixed < 0 ? MAX_FFI_ARGS : (unsigned)nfixed;
	unsigned nargs = (evaluable || FFI_RET_DROPPED(ret_type)) ? own_arity : own_arity - 1;

	for (unsigned i = e->nfixed; i < nargs; i++)
		ptr->types[i] = ffi_promote(ptr->types[i]);

	ptr->ret_type = ret_type;
	TPL_free((void*)ptr->ret_name);
	ptr->ret_name = ret_copy;
	precompile_cif(e);

	if (fresh) {
		// A goal takes the first entry of its name and arity and an expression the first evaluable, so a predicate
		// goes in ahead of an evaluable of the same name and arity, and one behind a builtin of its own kind is hidden

		bool found, found_evaluable;
		builtins *first = get_builtin_by_atom(pl, key, own_arity, &found, &found_evaluable);
		const builtins *same = evaluable ? get_evaluable_by_atom(pl, key, own_arity) : found && !found_evaluable ? first : NULL;

		if (same)
			fprintf(stderr, "Warning: foreign %s %s/%u: the builtin of that name and arity is called instead\n",
				evaluable ? "function" : "predicate", name, own_arity);

		const bool ahead = !evaluable && found && found_evaluable;

		if (!(ahead ? sl_set(pl->biftab, (void*)(size_t)key, ptr) : sl_app(pl->biftab, (void*)(size_t)key, ptr))) {
			TPL_free(e->args);
			TPL_free((void*)ptr->ret_name);
			TPL_free(e);
			return false;
		}

		e->next = g_ffi_entries;
		g_ffi_entries = e;

		if (ahead)
			e->twin = first;
		else if (evaluable && !same && found && !found_evaluable && first->ffi)
			((ffi_entry*)first)->twin = ptr;
	}

	return true;
}

// Registered names for completion: the first entry, then each entry's name, stepping *cursor on to the next.

const void *ffi_registered_first(void)
{
	return g_ffi_entries;
}

const char *ffi_registered_next(const void **cursor)
{
	const ffi_entry *e = *cursor;

	if (!e)
		return NULL;

	*cursor = e->next;
	return e->b.name;
}

 bool bif_sys_register_function_4(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_ARG(p2,atom);
	GET_NEXT_ARG(p3,iso_list);
	GET_NEXT_ARG(p4,atom);

	if (!(p1->flags & FLAG_INT_HANDLE) && !(p1->flags & FLAG_HANDLE_DLL))
		return throw_error(q, p1, p1_ctx, "existence_error", "handle");

	size_t handle = get_smalluint(p1);
	const char *symbol = C_STR(q, p2);
	void *func = dlsym((void*)handle, symbol);
	if (!func) return false;

	uint8_t arg_types[MAX_FFI_ARGS], ret_type = 0;
	PROLOG_LIST_HANDLER(l);
	cell *l = p3;
	pl_ctx l_ctx = p3_ctx;
	int idx = 0, nfixed = -1;

	while (is_iso_list(l) && (idx < MAX_FFI_ARGS)) {
		cell *h = PROLOG_LIST_HEAD(l);
		h = deref(q, h, l_ctx);

		if (is_interned(h)) {
			const char *src = C_STR(q, h);

			uint8_t t;

			if (!strcmp(src, "...") && (nfixed < 0))
				nfixed = idx;
			else if (parse_ffi_type(src, &t))
				arg_types[idx++] = t;
			else {
				fprintf(stderr, "Error: foreign function %s: %s is no C type\n", symbol, src);
				return false;
			}
		}

		l = PROLOG_LIST_TAIL(l);
		l = deref(q, l, l_ctx);
		l_ctx = q->latest_ctx;
	}

	const char *src = C_STR(q, p4);

	uint8_t t;

	if (parse_ffi_type(src, &t))
		ret_type = t;
	else {
		fprintf(stderr, "Error: foreign function %s: %s is no C type\n", symbol, src);
		return false;
	}

	return register_ffi(q->pl, symbol, idx, (void*)func, arg_types, ret_type, NULL, true, nfixed, NULL);
}

// A struct's field count has nothing to do with MAX_FFI_ARGS either. The
// storage in foreign_struct is 8-bit limited, but this loop used to stop
// at MAX_FFI_ARGS (64) and silently drop every field past it - so an
// over-long foreign_struct produced a quietly wrong layout rather than an
// error. Structs get big when they are declared flattened, which is the
// only way to declare a nested one at all.

bool do_register_struct(module *m, query *q, void *handle, const char *symbol, cell *l, pl_ctx l_ctx, const char *ret)
{
	uint8_t arg_types[MAX_FFI_STRUCT_FIELDS];
	const char *arg_names[MAX_FFI_STRUCT_FIELDS];
	PROLOG_LIST_HANDLER(l);
	int idx = 0;

	while (is_iso_list(l)) {
		if (idx >= MAX_FFI_STRUCT_FIELDS) {
			printf("Error: foreign_struct %s: over %u fields\n", symbol, (unsigned)MAX_FFI_STRUCT_FIELDS);
			return false;
		}

		cell *h = PROLOG_LIST_HEAD(l);
		h = q ? deref(q, h, l_ctx) : h;

		if (is_interned(h)) {
			const char *src = C_STR(m, h);
			arg_names[idx] = src;

			uint8_t t;

			if (!strcmp(src, "-") && parse_ffi_type(C_STR(m, h+1), &t))
				arg_types[idx++] = MARK_OUT(t);
			else if (parse_ffi_type(src, &t))
				arg_types[idx++] = t;
			else
				arg_types[idx++] = FFI_TAG_STRUCT;
		} else {
			printf("Warning: register struct\n");
			return false;
		}

		l = PROLOG_LIST_TAIL(l);
		l = q ? deref(q, l, l_ctx) : l;
		l_ctx = q ? q->latest_ctx : 0;
	}

	return register_struct(m->pl, symbol, idx, arg_types, arg_names);
}

// A signature's name that is no C type is taken for a struct's, so one not declared yet is most likely a slip.

static void ffi_check_struct_name(prolog *pl, const char *symbol, const char *name)
{
	const void *sptr;

	if (!sl_get(pl->fortab, name, &sptr))
		fprintf(stderr, "Warning: foreign predicate %s: %s is no C type and no foreign_struct declared before it\n", symbol, name);
}

// ptr(Type) or free(Type) in a signature: its tag and Type's atom, which new_atom() finds rather than grows the pool for.

static bool parse_ffi_handle(module *m, cell *h, uint8_t *tag, pl_idx *type)
{
	if (!is_compound(h) || (get_arity(h) != 1) || !is_atom(h+1))
		return false;

	const char *src = C_STR(m, h);

	if (!strcmp(src, "ptr"))
		*tag = FFI_TAG_HANDLE;
	else if (!strcmp(src, "free"))
		*tag = FFI_TAG_HANDLE_FREE;
	else
		return false;

	return (*type = intern_text(m->pl, h+1)) != ERR_IDX;
}

bool do_register_predicate(module *m, query *q, void *handle, const char *symbol, cell *l, pl_ctx l_ctx, cell *ret)
{
	void *func = dlsym(handle, symbol);
	if (!func) return false;

	uint8_t arg_types[MAX_FFI_ARGS], ret_type = 0;
	pl_idx type_atoms[MAX_FFI_ARGS] = {0};
	PROLOG_LIST_HANDLER(l);
	int idx = 0, nfixed = -1;

	// The return takes the last slot, which this loop stopping at MAX_FFI_ARGS used to put one past the end.

	while (is_iso_list(l)) {
		if (idx >= (MAX_FFI_ARGS - 1)) {
			printf("Error: foreign predicate %s: over %u arguments\n", symbol, (unsigned)(MAX_FFI_ARGS - 1));
			return false;
		}

		cell *h = PROLOG_LIST_HEAD(l);
		h = q ? deref(q, h, l_ctx) : h;

		if (is_interned(h)) {
			const char *src = C_STR(m, h);

			uint8_t t;

			if (!strcmp(src, "...")) {
				if (nfixed >= 0) {
					printf("Error: foreign predicate %s: more than one ...\n", symbol);
					return false;
				}

				nfixed = idx;
			} else if (parse_ffi_handle(m, h, &t, &type_atoms[idx]))
				arg_types[idx++] = t;
			else if (!strcmp(src, "-") && parse_ffi_handle(m, h+1, &t, &type_atoms[idx]) && (t == FFI_TAG_HANDLE))
				arg_types[idx++] = MARK_OUT(t);
			else if (!strcmp(src, "-") && parse_ffi_type(C_STR(m, h+1), &t))
				arg_types[idx++] = MARK_OUT(t);
			else if (parse_ffi_type(src, &t))
				arg_types[idx++] = t;
			else {
				ffi_check_struct_name(m->pl, symbol, src);

				if ((type_atoms[idx] = new_atom(m->pl, src)) == ERR_IDX)
					return false;

				arg_types[idx++] = FFI_TAG_STRUCT;
			}
		}

		l = PROLOG_LIST_TAIL(l);
		l = q ? deref(q, l, l_ctx) : l;
		l_ctx = q ? q->latest_ctx : 0;
	}

	const char *src = C_STR(m, ret);

	// An unrecognised name is the name of a registered struct.

	uint8_t t;

	if (parse_ffi_handle(m, ret, &t, &type_atoms[idx])) {
		if (t == FFI_TAG_HANDLE_FREE) {
			fprintf(stderr, "Error: foreign predicate %s: free(Type) is an argument's type, not a return's\n", symbol);
			return false;
		}
	} else if (!parse_ffi_type(src, &t)) {
		ffi_check_struct_name(m->pl, symbol, src);
		t = FFI_TAG_STRUCT;
	} else if (!strcmp(src, "bool"))
		t = FFI_TAG_BOOL;				// as in Scryer, the call succeeds or fails on it

	arg_types[idx++] = MARK_OUT(t);
	ret_type = t;

	return register_ffi(m->pl, symbol, idx, (void*)func, arg_types, ret_type, src, false, nfixed, type_atoms);
}

bool bif_sys_register_predicate_4(query *q)
{
	GET_FIRST_ARG(p1,integer);
	GET_NEXT_TEXT(p2,atom);

	// [] is an atom, not an iso_list, so demanding iso_list here made a
	// zero-argument function impossible to register - Py_Finalize and
	// Py_GetVersion among them. use_foreign_module/2 has always accepted
	// it; see the 'CloseWindow'([], void) entries in library/raylib.pl.

	GET_NEXT_ARG(p3,iso_list_or_nil);
	GET_NEXT_TEXT(p4,atom);

	if (!(p1->flags & FLAG_INT_HANDLE) && !(p1->flags & FLAG_HANDLE_DLL))
		return throw_error(q, p1, p1_ctx, "existence_error", "handle");

	if (running_module(q) == q->pl->gone_m)
		return throw_module_gone(q);

	return do_register_predicate(q->st.m, q, (void*)(size_t)get_smallint(p1), C_STR(q, p2), p3, p3_ctx, p4);
}

// What a foreign callback left for its foreign call to raise once it returned, the C side having been given zero.

enum { FFI_PENDING_NONE, FFI_PENDING_BALL, FFI_PENDING_FAIL, FFI_PENDING_HALT, FFI_PENDING_ABORT };

__attribute__((noinline, cold))
static bool ffi_raise_pending(query *q)
{
	uint8_t pending = q->ffi_pending;
	q->ffi_pending = FFI_PENDING_NONE;

	switch (pending) {
	case FFI_PENDING_BALL: {
		char *text = q->ffi_ball;
		cell *image = q->ffi_image;
		q->ffi_ball = NULL;
		q->ffi_image = NULL;
		q->did_throw = true;
		bool ok = image ? find_exception_handler(q, image) : find_exception_handler_text(q, text);
		free_ball_image(image);
		TPL_free(text);
		return ok;
	}
	case FFI_PENDING_HALT:
		q->halt = q->error = true;
		return false;
	case FFI_PENDING_ABORT: {
		cell tmp;
		make_atom(&tmp, new_atom(q->pl, "abort"));
		return throw_error(q, &tmp, q->st.cur_ctx, "unwind", "abort");
	}
	default:
		return false;
	}
}

bool wrap_ffi_function(query *q, builtins *ptr)
{
	START_FUNCTION(q);
	GET_FIRST_ARG(p1, any);
	cell *c = p1;
	pl_ctx c_ctx = p1_ctx;

	ffi_type *arg_types[MAX_FFI_ARGS];
	void *arg_values[MAX_FFI_ARGS];
	void *s_args[MAX_FFI_ARGS];
	result cells[MAX_FFI_ARGS];

	// Every argument is the C function's: an evaluable's result goes to q->accum.

	unsigned arity = ptr->arity;
	const bool prepped = ptr->cif != NULL;

	memset(arg_values, 0, arity * sizeof(*arg_values));
	memset(s_args, 0, arity * sizeof(*s_args));
	memset(cells, 0, arity * sizeof(*cells));

	for (unsigned i = 0; i < arity; i++) {
		// A number's argument is evaluated, as any evaluable's is, an integer for a float becoming one; text is not.

		uint8_t tag = ptr->types[i];
		const bool numeric = (tag >= FFI_TAG_SINT8) && (tag <= FFI_TAG_FP64);
		cell *arg = c, v = {0};

		if (numeric) {
			cell e = eval(q, c);
			v = e;

			if (((tag == FFI_TAG_FP32) || (tag == FFI_TAG_FP64)) && is_smallint(&v))
				make_float(&v, (double)v.val_int);

			arg = &v;
		}

		int h = ffi_handle_arg(tag, 0, arg, &cells[i], &arg_values[i]);

		if (h == FFI_HANDLE_BAD)
			return ffi_handle_error(q, tag, 0, arg, c_ctx);

		int st = h == FFI_HANDLE_OK ? FFI_ARG_OK : ffi_marshal(q, tag, arg, false, &cells[i], &s_args[i], &arg_values[i]);

		if ((st != FFI_ARG_OK) && (st != FFI_ARG_NONE)) {
			bool ok = ffi_arg_error(q, st, tag, arg, c_ctx);
			clr_accum(&v);
			return ok;
		}

		clr_accum(&v);						// an evaluated bigint, its value now in cells[i]

		// Nothing to marshal is a void, var or struct type, which no evaluable takes.

		if (st == FFI_ARG_NONE)
			return false;

		if (!prepped && (ptr->types[i] != FFI_TAG_STRUCT))
			arg_types[i] = ffi_type_of(ptr->types[i]);

		GET_NEXT_ARG(p2, any);
		c = p2;
		c_ctx = p2_ctx;
	}

	ffi_cif cif = {0};
	ffi_cif *cifp = (ffi_cif*)ptr->cif;

	if (!cifp) {
		ffi_type *ffi_ret_type = ffi_type_of(ptr->ret_type);
		ffi_status ok;

		// Not NULL, which ffi_prep_cif dereferences: a signature it cannot describe
		// has to be refused here instead.

		if (!ffi_ret_type)
			return throw_error(q, q->st.instr, q->st.cur_ctx, "type_error", ffi_err_of(ptr->ret_type));

		if ((ok = ffi_prep(&cif, (const ffi_entry*)ptr, arity, ffi_ret_type, arg_types)) != FFI_OK) {
			printf("Error: ffi_prep_cif status=%d\n", ok);
			return false;
		}

		cifp = &cif;
	}

	ffi_ret r;
	ffi_call(cifp, FFI_FN(ptr->fn), &r, arg_values);

	if (q->ffi_pending) {
		if (ptr->ret_type == FFI_TAG_C_STR)
			free(r.val.val_ffi_pointer);

		return ffi_raise_pending(q);
	}

	cell tmp;
	int made = ffi_scalar(ptr->ret_type) ? ffi_to_term(ptr->ret_type, &r.val, true, &tmp) : 0;

	if (ptr->ret_type == FFI_TAG_C_STR)
		free(r.val.val_ffi_pointer);			// copied, for is/2 to refuse as no number

	if (made < 0)
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

	if (!made)
		return false;

	if (is_bigint(&tmp))
		tmp.val_bigint->refcnt = 0;			// an accumulator's bigint is nobody's yet: see accum_int()

	q->accum = tmp;
	return true;
}

// Where a field or struct of alignment a starts, at or after offset n.

#define FFI_ALIGN_UP(n, a) (((n) + (a) - 1) / (a) * (a))

// Lays out struct type st as libffi does on its first call with it: each field at its own alignment, the whole
// padded to the widest. Packing a struct argument needs the layout before then, and libffi keeps what it finds.

static void ffi_layout(ffi_type *st)
{
	size_t size = 0;
	unsigned short align = 1;

	for (ffi_type **e = st->elements; *e; e++) {
		size = FFI_ALIGN_UP(size, (*e)->alignment) + (*e)->size;

		if ((*e)->alignment > align)
			align = (*e)->alignment;
	}

	st->size = FFI_ALIGN_UP(size, align);

#ifdef FFI_AGGREGATE_ALIGNMENT
	if (FFI_AGGREGATE_ALIGNMENT > align)
		align = FFI_AGGREGATE_ALIGNMENT;
#endif

	st->alignment = align;
}

// The ffi_type of struct sptr, built at the next free entry of types[] with each struct it nests after it, and
// laid out. *pdepth is left at the last entry used. NULL for an unknown nested struct, a field of no C type, or
// more fields or nesting than the arrays hold.

static ffi_type *build_struct_type(query *q, foreign_struct *sptr, nested_elements *nested, ffi_type *types, unsigned *pdepth)
{
	unsigned sarity = sptr->arity, depth = *pdepth + 1;

	if ((depth >= MAX_FFI_ARGS) || (sarity >= MAX_FFI_ARGS))
		return NULL;

	*pdepth = depth;
	ffi_type *st = &types[depth];
	ffi_type **elements = nested[depth].elements;
	st->size = st->alignment = 0;
	st->type = FFI_TYPE_STRUCT;
	st->elements = elements;

	for (unsigned cnt = 0; cnt < sarity; cnt++) {
		uint8_t tag = sptr->types[cnt];

		if (tag == FFI_TAG_STRUCT) {
			foreign_struct *inner = NULL;

			if (!sl_get(q->pl->fortab, sptr->names[cnt], (void*)&inner)) {
				printf("wrapper: not found struct: %s\n", sptr->names[cnt]);
				return NULL;
			}

			if (!(elements[cnt] = build_struct_type(q, inner, nested, types, pdepth)))
				return NULL;
		} else if (ffi_scalar(tag))
			elements[cnt] = ffi_type_of(tag);
		else {
			printf("wrapper: struct %s: field %u is no C type\n", sptr->name, cnt + 1);
			return NULL;
		}
	}

	elements[sarity] = NULL;
	ffi_layout(st);
	return st;
}

// Whether structs a and b have the same field types, a nested struct's compared in turn when named differently.

static bool same_struct_fields(prolog *pl, const foreign_struct *a, const foreign_struct *b, unsigned depth)
{
	if (a == b)
		return true;

	if ((a->arity != b->arity) || (depth >= MAX_FFI_ARGS))
		return false;

	for (unsigned k = 0; k < a->arity; k++) {
		if (a->types[k] != b->types[k])
			return false;

		if ((a->types[k] != FFI_TAG_STRUCT) || !strcmp(a->names[k], b->names[k]))
			continue;

		foreign_struct *ia = NULL, *ib = NULL;

		if (!sl_get(pl->fortab, a->names[k], (void*)&ia) || !sl_get(pl->fortab, b->names[k], (void*)&ib)
			|| !same_struct_fields(pl, ia, ib, depth + 1))
			return false;
	}

	return true;
}

// Packs list l, a struct's name then its fields, into bytes at *off as C lays out st: each field at its own
// alignment, and a nested struct given as a list of the same form. A pointer or string field takes an address
// given as an integer, or text, pointed at where it is since it lasts the call, and is NULL for anything else,
// such as an unbound variable, whose cell is no address. Fields left out are zero. *off is left past the struct's
// tail padding. False once it has thrown: a scalar field that doesn't fit its type, a nested struct that is no list,
// more values than fields, or a struct too big.

static bool ffi_pack_struct(query *q, const ffi_type *st, cell *l, pl_ctx l_ctx, uint8_t *bytes, size_t *off)
{
	size_t at = FFI_ALIGN_UP(*off, st->alignment), end = at + st->size;

	if (end > MAX_FFI_STRUCT_BYTES) {
		throw_error(q, l, l_ctx, "resource_error", "ffi_struct_bytes");
		return false;
	}

	*off = end;
	PROLOG_LIST_HANDLER(l);

	if (!is_iso_list(l)) {
		throw_error(q, l, l_ctx, is_var(l) ? "instantiation_error" : "type_error", "list");
		return false;
	}

	l = PROLOG_LIST_TAIL(l);
	l = deref(q, l, l_ctx);
	l_ctx = q->latest_ctx;

	for (ffi_type **e = st->elements; *e && is_iso_list(l); e++) {
		cell *h = PROLOG_LIST_HEAD(l);
		h = deref(q, h, l_ctx);
		pl_ctx h_ctx = q->latest_ctx;
		at = FFI_ALIGN_UP(at, (*e)->alignment);

		// A nested struct lies inside this one, so it fits.

		if ((*e)->type == FFI_TYPE_STRUCT) {
			size_t inner = at;

			if (!ffi_pack_struct(q, *e, h, h_ctx, bytes, &inner))
				return false;
		} else if ((*e)->type == FFI_TYPE_POINTER) {
			if (is_foreign(h) && !foreign_usable(h, 0)) {
				throw_foreign_error(q, h, h_ctx, 0);
				return false;
			}

			const void *ptr = is_smallint(h) ? (const void*)(size_t)get_smalluint(h)
				: is_foreign(h) ? (const void*)h->val_blob->ptr
				: (is_atom(h) || is_string(h)) ? (const void*)ffi_text(q, h)
				: NULL;

			if (!ptr && is_slice(h)) {
				throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");
				return false;
			}

			memcpy(bytes + at, &ptr, sizeof(ptr));
		} else {
			const char *expected;

			if (!ffi_field_fits(*e, h, &expected)) {
				ffi_field_error(q, h, h_ctx, expected);
				return false;
			}

			ffi_pack_field(*e, h, bytes + at);
		}

		at += (*e)->size;
		l = PROLOG_LIST_TAIL(l);
		l = deref(q, l, l_ctx);
		l_ctx = q->latest_ctx;
	}

	if (is_iso_list(l)) {
		throw_error(q, l, l_ctx, "representation_error", "ffi_struct_fields");
		return false;
	}

	return true;
}

// Frees each cstr field of struct sptr, of type st, read from src, a nested struct's too: C gave them away.

static void ffi_struct_free_text(query *q, const foreign_struct *sptr, const ffi_type *st, const uint8_t *src)
{
	size_t at = 0;

	for (unsigned k = 0; st->elements[k]; k++) {
		const ffi_type *e = st->elements[k];
		at = FFI_ALIGN_UP(at, e->alignment);

		if (e->type == FFI_TYPE_STRUCT) {
			foreign_struct *inner = NULL;

			if (sl_get(q->pl->fortab, sptr->names[k], (void*)&inner))
				ffi_struct_free_text(q, inner, e, src + at);
		} else if (sptr->types[k] == FFI_TAG_C_STR) {
			void *text;
			memcpy(&text, src + at, sizeof(text));
			free(text);
		}

		at += e->size;
	}
}

// The term [Name, Field, ...] for struct sptr, of type st, read from src at the offsets C lays its fields out at,
// a nested struct as a list of the same form and a cstr or ccstr field as text, or 0 for NULL, written at out: the
// number of cells, or 0 for a field it can't read. With out NULL it only counts them.

static unsigned ffi_struct_term(query *q, const foreign_struct *sptr, const char *name, const ffi_type *st, const uint8_t *src, cell *out)
{
	unsigned n = 0;
	size_t at = 0;

	// Each element is a '.' cell then its own; fix_list() sets each '.' to span the rest once all are written.

	if (out) make_instr(out+n, g_dot_s, NULL, 2, 0);
	n++;

	if (out && !make_cstring(out+n, name))
		return 0;

	n++;

	for (unsigned k = 0; st->elements[k]; k++) {
		const ffi_type *e = st->elements[k];
		at = FFI_ALIGN_UP(at, e->alignment);
		if (out) make_instr(out+n, g_dot_s, NULL, 2, 0);
		n++;

		if (e->type == FFI_TYPE_STRUCT) {
			foreign_struct *inner = NULL;

			if (!sl_get(q->pl->fortab, sptr->names[k], (void*)&inner))
				return 0;

			unsigned m = ffi_struct_term(q, inner, sptr->names[k], e, src + at, out ? out+n : NULL);

			if (!m)
				return 0;

			n += m;
		} else if ((sptr->types[k] == FFI_TAG_C_STR) || (sptr->types[k] == FFI_TAG_C_CSTR)) {
			const char *text;
			memcpy(&text, src + at, sizeof(text));

			if (out && !text)
				make_int(out+n, 0);
			else if (out && !make_cstring(out+n, text))
				return 0;

			n++;
		} else {
			cell tmp;

			if (!ffi_unpack_field(e, src + at, &tmp))
				return 0;

			if (out) out[n] = tmp;
			else unshare_cell(&tmp);			// counting: a bigint is made again for real
			n++;
		}

		at += e->size;
	}

	if (out) make_atom(out+n, g_nil_s);
	n++;

	if (out) {
		out->num_cells = n;
		fix_list(out);
	}

	return n;
}

// '$struct_to_pointer'/2's layout, worked from foreign_struct as libffi's is from ffi_type, since its structs may
// have more fields than an ffi_type is built with here. The size and alignment C gives a field, or a whole struct:
// its fields at their alignment, the whole padded to the widest. False for a field of no C type, an unknown nested
// struct, or nesting past MAX_FFI_ARGS.

static bool fs_layout(query *q, const foreign_struct *sptr, unsigned depth, size_t *size, unsigned short *align);

static bool fs_field_layout(query *q, const foreign_struct *sptr, unsigned k, unsigned depth, size_t *size, unsigned short *align)
{
	uint8_t tag = sptr->types[k];

	if (tag == FFI_TAG_STRUCT) {
		foreign_struct *inner = NULL;

		if (!sl_get(q->pl->fortab, sptr->names[k], (void*)&inner)) {
			printf("wrapper: not found struct: %s\n", sptr->names[k]);
			return false;
		}

		return fs_layout(q, inner, depth + 1, size, align);
	}

	if (!ffi_scalar(tag)) {
		printf("wrapper: struct %s: field %u is no C type\n", sptr->name, k + 1);
		return false;
	}

	const ffi_type *t = ffi_type_of(tag);
	*size = t->size;
	*align = t->alignment;
	return true;
}

static bool fs_layout(query *q, const foreign_struct *sptr, unsigned depth, size_t *size, unsigned short *align)
{
	if (depth >= MAX_FFI_ARGS)
		return false;

	size_t at = 0;
	unsigned short widest = 1;

	for (unsigned k = 0; k < sptr->arity; k++) {
		size_t fsize;
		unsigned short falign;

		if (!fs_field_layout(q, sptr, k, depth, &fsize, &falign))
			return false;

		at = FFI_ALIGN_UP(at, falign) + fsize;

		if (falign > widest)
			widest = falign;
	}

	*size = FFI_ALIGN_UP(at, widest);

#ifdef FFI_AGGREGATE_ALIGNMENT
	if (FFI_AGGREGATE_ALIGNMENT > widest)
		widest = FFI_AGGREGATE_ALIGNMENT;
#endif

	*align = widest;
	return true;
}

enum { FS_OK, FS_TOO_MANY, FS_NO_TYPE, FS_THREW };

// Puts the values in list l, struct sptr's fields in order and perhaps fewer of them, into blk at base as C lays
// them out: each field at its own alignment, and a nested struct as a list [Name, Field, ...] of its own. A pointer
// or string field takes an address given as an integer, or text, copied to *strs so the one block holds both, and
// is NULL for anything else. *end is left past the last field and *align raised to the widest. With blk NULL it
// only measures, *strs counting the text, and checks each scalar field as an argument is checked and each nested
// struct is a list: FS_THREW once it has raised the error.

static int fs_pack(query *q, const foreign_struct *sptr, cell *l, pl_ctx l_ctx, unsigned depth, uint8_t *blk, size_t base, size_t *end, size_t *strs, unsigned short *align)
{
	PROLOG_LIST_HANDLER(l);
	size_t at = base;
	unsigned k = 0;

	for (; is_iso_list(l); k++) {
		if (k >= sptr->arity)
			return FS_TOO_MANY;

		cell *h = PROLOG_LIST_HEAD(l);
		h = deref(q, h, l_ctx);
		pl_ctx h_ctx = q->latest_ctx;
		uint8_t tag = sptr->types[k];
		size_t fsize;
		unsigned short falign;

		if (!fs_field_layout(q, sptr, k, depth, &fsize, &falign))
			return FS_NO_TYPE;

		at = FFI_ALIGN_UP(at, falign);

		if (tag == FFI_TAG_STRUCT) {
			foreign_struct *inner = NULL;
			sl_get(q->pl->fortab, sptr->names[k], (void*)&inner);
			cell il_tmp, *il = h;
			pl_ctx il_ctx = h_ctx;

			if (is_iso_list(il)) {
				il = deref(q, list_tail(il, &il_tmp), il_ctx);
				il_ctx = q->latest_ctx;
			} else {
				throw_error(q, h, h_ctx, is_var(h) ? "instantiation_error" : "type_error", "list");
				return FS_THREW;
			}

			size_t inner_end;
			int rc = fs_pack(q, inner, il, il_ctx, depth + 1, blk, at, &inner_end, strs, align);

			if (rc != FS_OK)
				return rc;
		} else if ((tag == FFI_TAG_PTR) || (tag == FFI_TAG_C_STR) || (tag == FFI_TAG_C_CSTR)) {
			if (is_atom(h) || is_string(h)) {
				size_t len = ffi_text_len(q, h);

				if (blk) {
					char *text = (char*)blk + *strs;
					memcpy(text, len ? C_STR(q, h) : "", len);
					text[len] = '\0';
					memcpy(blk + at, &text, sizeof(text));
				}

				*strs += len + 1;
			} else if (is_foreign(h) && !foreign_usable(h, 0)) {
				throw_foreign_error(q, h, h_ctx, 0);
				return FS_THREW;
			} else if (blk && (is_smallint(h) || is_foreign(h))) {
				const void *ptr = is_foreign(h) ? (const void*)h->val_blob->ptr : (const void*)(size_t)get_smalluint(h);
				memcpy(blk + at, &ptr, sizeof(ptr));
			}
		} else {
			const char *expected;

			if (!blk && !ffi_field_fits(ffi_type_of(tag), h, &expected)) {
				ffi_field_error(q, h, h_ctx, expected);
				return FS_THREW;
			}

			if (blk)
				ffi_pack_field(ffi_type_of(tag), h, blk + at);
		}

		at += fsize;

		if (falign > *align)
			*align = falign;

		l = PROLOG_LIST_TAIL(l);
		l = deref(q, l, l_ctx);
		l_ctx = q->latest_ctx;
	}

	*end = at;
	return FS_OK;
}

// Each output and the return turned into terms and unified, once the call is made. Frees none of the text C gave away.

static bool ffi_take_results(query *q, builtins *ptr, unsigned arity, result *cells, ffi_ret *r, foreign_struct *ret_sptr, ffi_type *ffi_ret_type)
{
	GET_FIRST_ARG(p11, any);
	cell *c = p11;
	pl_ctx c_ctx = p11_ctx;

	for (unsigned i = 0; i < arity; i++) {
		// A -ptr(Type) output is a new handle, left unbound for NULL so the call's status still comes back.

		if (is_var(c) && IS_OUT(ptr->types[i]) && (OUT_BASE(ptr->types[i]) == FFI_TAG_HANDLE) && cells[i].val_ffi_pointer) {
			cell tmp;

			if (!make_foreign(&tmp, cells[i].val_ffi_pointer, ((const ffi_entry*)ptr)->type_atoms[i]))
				return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

			bool ok = unify(q, c, c_ctx, &tmp, q->st.cur_ctx);
			unshare_cell(&tmp);

			if (ok != true) return ok;
		}

		// An output read back at its own C type.

		if (is_var(c) && IS_OUT(ptr->types[i]) && ffi_scalar(OUT_BASE(ptr->types[i]))) {
			uint8_t tag = OUT_BASE(ptr->types[i]);
			cell tmp;
			int made = ffi_to_term(tag, &cells[i], false, &tmp);

			if (made < 0)
				return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

			if (!made)
				return false;

			bool ok = unify(q, c, c_ctx, &tmp, q->st.cur_ctx);
			unshare_cell(&tmp);					// a string or bigint, which unify() took its own hold on

			if (ok != true) return ok;
		}

		GET_NEXT_ARG(p2, any);
		c = p2;
		c_ctx = p2_ctx;
	}

	// Read at uint8 width as any narrow return is, which on a big-endian machine is not the slot's first byte.

	if (ptr->ret_type == FFI_TAG_BOOL) {
		cell tmp;
		ffi_to_term(FFI_TAG_UINT8, &r->val, true, &tmp);
		return get_smallint(&tmp) != 0;
	}

	// A ptr(Type) return is a new handle, left unbound for NULL as an output is: failing undid the outputs with it.

	if (ptr->ret_type == FFI_TAG_HANDLE) {
		if (!r->val.val_ffi_pointer)
			return true;

		cell tmp;

		if (!make_foreign(&tmp, r->val.val_ffi_pointer, ((const ffi_entry*)ptr)->type_atoms[arity]))
			return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

		bool ok = unify(q, c, c_ctx, &tmp, q->st.cur_ctx);
		unshare_cell(&tmp);
		return ok;
	}

	if (ffi_scalar(ptr->ret_type)) {
		cell tmp;
		int made = ffi_to_term(ptr->ret_type, &r->val, true, &tmp);

		if (made < 0)
			return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

		if (!made)
			return false;

		bool ok = unify(q, c, c_ctx, &tmp, q->st.cur_ctx);
		unshare_cell(&tmp);						// a string or bigint, which unify() took its own hold on

		if (ok != true) return ok;
	} else if (ptr->ret_type == FFI_TAG_STRUCT) {
		unsigned n = ffi_struct_term(q, ret_sptr, ptr->ret_name, ffi_ret_type, r->bytes, NULL);

		if (!n)
			return false;

		// Zeroed first, so that a name it ran out of memory for leaves no half-made term behind.

		cell *tmp = alloc_heap(q, n);
		CHECKED(tmp);
		memset(tmp, 0, sizeof(cell) * n);

		if (!ffi_struct_term(q, ret_sptr, ptr->ret_name, ffi_ret_type, r->bytes, tmp)) {
			for (unsigned i = 0; i < n; i++)
				unshare_cell(tmp + i);

			memset(tmp, 0, sizeof(cell) * n);
			return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");
		}

		if (!unify(q, c, c_ctx, tmp, q->st.cur_ctx))
			return false;
	}

	return true;
}

// Frees the text C gave away, copied or dropped, whatever became of the call: each -cstr output, a cstr return and a
// returned struct's cstr fields. It came from C's malloc(), so libc's free() releases it, not TPL_free(); ccstr is C's.

static void ffi_free_given(query *q, const builtins *ptr, unsigned arity, const result *cells, const ffi_ret *r, const foreign_struct *ret_sptr, const ffi_type *ret_st)
{
	for (unsigned i = 0; i < arity; i++) {
		if (IS_OUT(ptr->types[i]) && (OUT_BASE(ptr->types[i]) == FFI_TAG_C_STR))
			free(cells[i].val_ffi_pointer);
	}

	if (ptr->ret_type == FFI_TAG_C_STR)
		free(r->val.val_ffi_pointer);
	else if (ptr->ret_type == FFI_TAG_STRUCT)
		ffi_struct_free_text(q, ret_sptr, ret_st, r->bytes);
}

bool wrap_ffi_predicate(query *q, builtins *ptr)
{
	GET_FIRST_ARG(p1, any);
	cell *c = p1;
	pl_ctx c_ctx = p1_ctx;

	// nested[] (64 x 64 pointers) and types[] (64 ffi_types) are 34 KB, never zeroed as build_struct_type()
	// writes each entry it hands out: zeroing them cost a struct call 145ns.

	nested_elements nested[MAX_FFI_ARGS];
	ffi_type types[MAX_FFI_ARGS];

	// Same again for these five, which came to 6 KB of zeroing per call: only the
	// first `arity` entries of the four arrays are ever read, and bytes[] only by a
	// struct argument.

	ffi_type *arg_types[MAX_FFI_ARGS];
	void *arg_values[MAX_FFI_ARGS];
	void *s_args[MAX_FFI_ARGS];
	result cells[MAX_FFI_ARGS];
	_Alignas(16) uint8_t bytes[MAX_FFI_STRUCT_BYTES];

	ffi_type *ffi_ret_type = NULL;
	foreign_struct *ret_sptr = NULL;
	blob *freed[MAX_FFI_ARGS];					// the handles of free(Type) arguments, dead once the call returns
	unsigned arity = ptr->arity - 1, pdepth = 0, nfreed = 0;
	size_t bytes_offset = 0;

	if (FFI_RET_DROPPED(ptr->ret_type))
		arity++;

	bool uses_struct = ptr->ret_type == FFI_TAG_STRUCT;

	for (unsigned i = 0; !uses_struct && (i < arity); i++)
		uses_struct = ptr->types[i] == FFI_TAG_STRUCT;

	if (uses_struct)
		memset(bytes, 0, sizeof(bytes));			// a struct's padding and the fields a value leaves out

	memset(arg_values, 0, arity * sizeof(*arg_values));
	memset(s_args, 0, arity * sizeof(*s_args));
	memset(cells, 0, arity * sizeof(*cells));

	// With the cif built at registration, nothing reads arg_types[] at all.

	const bool prepped = ptr->cif != NULL;

	for (unsigned i = 0; i < arity; i++) {
		// A struct is checked here; anything else is checked as it is marshalled.

		if ((ptr->types[i] == FFI_TAG_STRUCT) && !is_iso_list(c) && !is_var(c))
			return throw_error(q, c, c_ctx, "type_error", ffi_err_of(ptr->types[i]));

		if (ptr->types[i] == FFI_TAG_STRUCT) {
			// Laid out as the signature's struct; the value may name another of the same fields, as a C typedef does.

			if (is_var(c))
				return throw_error(q, c, c_ctx, "instantiation_error", "list");

			cell h_tmp, *h = deref(q, list_head(c, &h_tmp), c_ctx);
			pl_ctx h_ctx = q->latest_ctx;

			if (is_var(h))
				return throw_error(q, h, h_ctx, "instantiation_error", "atom");

			if (!is_atom(h))
				return throw_error(q, h, h_ctx, "type_error", "atom");

			pl_idx want = ((const ffi_entry*)ptr)->type_atoms[i];
			const char *name = C_STR(q, h), *want_name = GET_POOL(q, want);
			foreign_struct *sptr = NULL, *vptr = NULL;

			if (!sl_get(q->pl->fortab, want_name, (void*)&sptr)) {
				cell tmp;
				make_atom(&tmp, want);
				return throw_error(q, &tmp, q->st.cur_ctx, "existence_error", "foreign_struct");
			}

			if (strcmp(name, want_name) && !sl_get(q->pl->fortab, name, (void*)&vptr))
				return throw_error(q, h, h_ctx, "existence_error", "foreign_struct");

			if (vptr && !same_struct_fields(q->pl, sptr, vptr, 0))
				return throw_error(q, h, h_ctx, "domain_error", want_name);

			if (!(arg_types[i] = build_struct_type(q, sptr, nested, types, &pdepth)))
				return false;

			bytes_offset = FFI_ALIGN_UP(bytes_offset, arg_types[i]->alignment);
			arg_values[i] = &bytes[bytes_offset];

			if (!ffi_pack_struct(q, arg_types[i], c, c_ctx, bytes, &bytes_offset))
				return true;					// it threw
		} else {
			if (!prepped && !(arg_types[i] = ffi_type_of(ptr->types[i]))) {
				printf("Warning: struct ptr->type=%u\n", ptr->types[i]);
				return false;
			}

			pl_idx type = ((const ffi_entry*)ptr)->type_atoms[i];
			int h = ffi_handle_arg(ptr->types[i], type, c, &cells[i], &arg_values[i]);

			if (h == FFI_HANDLE_BAD)
				return ffi_handle_error(q, ptr->types[i], type, c, c_ctx);

			if ((h == FFI_HANDLE_OK) && (ptr->types[i] == FFI_TAG_HANDLE_FREE) && is_foreign(c))
				freed[nfreed++] = c->val_blob;

			int st = h == FFI_HANDLE_OK ? FFI_ARG_OK : ffi_marshal(q, ptr->types[i], c, true, &cells[i], &s_args[i], &arg_values[i]);

			if ((st != FFI_ARG_OK) && (st != FFI_ARG_NONE))
				return ffi_arg_error(q, st, ptr->types[i], c, c_ctx);

			if (st == FFI_ARG_NONE) {
				printf("Warning: struct ptr->type=%u\n", ptr->types[i]);
				return false;
			}
		}

		GET_NEXT_ARG(p2, any);
		c = p2;
		c_ctx = p2_ctx;
	}

	// The return type, for a cif that still has to be built. A struct return is the
	// only one whose ffi_type has to be assembled here; everything else is a lookup.

	if (prepped) {
		;
	} else if (ptr->ret_type == FFI_TAG_STRUCT) {
		if (!sl_get(q->pl->fortab, ptr->ret_name, (void*)&ret_sptr)) {
			printf("wrapper: not found struct: %s\n", ptr->ret_name);
			return false;
		}

		if (!(ffi_ret_type = build_struct_type(q, ret_sptr, nested, types, &pdepth)))
			return false;

		if (ffi_ret_type->size > MAX_FFI_RET_BYTES)
			return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "ffi_struct_bytes");
	} else if (!(ffi_ret_type = ffi_type_of(ptr->ret_type))) {
		printf("Warning: struct ptr->ret_type=%u\n", ptr->ret_type);
		return false;
	}

	// Pre-compiled at registration unless the signature returns a
	// struct, in which case ffi_ret_type was just built above and the
	// cif has to be prepared here as before.

	ffi_cif cif = {0};
	ffi_cif *cifp = (ffi_cif*)ptr->cif;

	if (!cifp) {
		ffi_status ok;

		if ((ok = ffi_prep(&cif, (const ffi_entry*)ptr, arity, ffi_ret_type, arg_types)) != FFI_OK) {
			printf("Error: ffi_prep_cif status=%d\n", ok);
			return false;
		}

		cifp = &cif;
	}

	ffi_ret r;
	ffi_call(cifp, FFI_FN(ptr->fn), &r, arg_values);

	for (unsigned i = 0; i < nfreed; i++)
		freed[i]->dead = true;

	// A callback raised, failed or halted: what C handed back is dropped, a string of its own freed.

	if (q->ffi_pending) {
		ffi_free_given(q, ptr, arity, cells, &r, ret_sptr, ffi_ret_type);
		return ffi_raise_pending(q);
	}

	bool ok = ffi_take_results(q, ptr, arity, cells, &r, ret_sptr, ffi_ret_type);
	ffi_free_given(q, ptr, arity, cells, &r, ret_sptr, ffi_ret_type);
	return ok;
}

// A C function pointer that runs a Prolog goal: foreign_callback(:Closure, +ArgTypes, +RetType, -Ptr) makes one with
// libffi's closures. Called from C in the middle of a foreign call, it runs call(Closure, A1, ..., An, R) once, as a
// subquery of the query making that call, and gives C the value R is bound to; a void one has no R. An error, a
// failure or a halt in the goal is held, C getting zero from this and every later call of a callback until the
// foreign call returns, and then raised in Prolog. The goal is kept as a detached copy, so it outlives the query
// that made it, until foreign_callback_free/1.

typedef struct ffi_callback_ {
	struct ffi_callback_ *next;
	ffi_closure *closure;
	void *code;							// what C calls
	cell *goal;							// M:Closure, its variables numbered from 0
	unsigned num_vars, nargs;
	unsigned state;						// 2 per call running, plus 1 once freed: the last one out destroys it
	uint8_t ret_type;
	uint8_t types[MAX_FFI_ARGS];
	ffi_type *args[MAX_FFI_ARGS];
	ffi_cif cif;
} ffi_callback;

static void ffi_callback_destroy(ffi_callback *cb)
{
	ffi_closure_free(cb->closure);
	free_detached_term(cb->goal);
	TPL_free(cb);
	g_atom_pins--;
}

void ffi_callbacks_destroy(prolog *pl)
{
	ffi_callback *cb;

	while ((cb = pl->ffi_callbacks) != NULL) {
		pl->ffi_callbacks = cb->next;
		ffi_callback_destroy(cb);
	}
}

// The ball for an error the callback's answer makes: error(Kind(Type, Culprit), Name/Arity), or error(Kind, Name/Arity)
// for no culprit, naming the goal as called. Left for the foreign call to raise.

__attribute__((noinline, cold))
static void ffi_callback_error(query *q, query *subq, const char *kind, const char *type, cell *c, pl_ctx c_ctx, const cell *g, unsigned arity)
{
	cell pi[3];
	make_struct(pi, g_slash_s, 2, 2);

	if (is_interned(g))
		make_atom(pi+1, g->val_off);
	else {
		pi[1] = *g;			// a text name: only printed, while g still holds it
		pi[1].num_cells = 1;
	}

	make_int(pi+2, arity);
	char *ctx = print_ball_to_strbuf(subq, pi, 0);
	char *culprit = c ? print_ball_to_strbuf(subq, c, c_ctx) : NULL;
	SB(s);

	if (c) {
		SB_sprintf(s, "error(%s(%s,%s),%s)", kind, type, culprit ? culprit : "_", ctx ? ctx : "foreign_callback/4");
	} else {
		SB_sprintf(s, "error(%s,%s)", kind, ctx ? ctx : "foreign_callback/4");
	}

	TPL_free(ctx);
	TPL_free(culprit);
	q->ffi_ball = SB_detach(s);
	q->ffi_pending = q->ffi_ball ? FFI_PENDING_BALL : FFI_PENDING_FAIL;
}

__attribute__((noinline, cold))
static void ffi_callback_no_memory(query *q)
{
	q->ffi_ball = TPL_strdup("error(resource_error(memory),foreign_callback/4)");
	q->ffi_pending = q->ffi_ball ? FFI_PENDING_BALL : FFI_PENDING_FAIL;
}

// One of the goal's extra variables, numbered for the callback query's frame 0.

static void ffi_callback_var(cell *c, unsigned var_num)
{
	*c = (cell){0};
	c->tag = TAG_VAR;
	c->num_cells = 1;
	c->var_num = var_num;
	c->val_off = g_anon_s;
}

// The C value at tag that c, what the goal bound an output or the return to, stands for: an integer is taken for a
// float. False, the error left for the foreign call, for anything else.

static bool ffi_callback_value(query *q, query *subq, uint8_t tag, cell *c, pl_ctx c_ctx, result *out, const cell *g, unsigned arity)
{
	if (is_var(c)) {
		ffi_callback_error(q, subq, "instantiation_error", NULL, NULL, 0, g, arity);
		return false;
	}

	cell f;

	if (((tag == FFI_TAG_FP32) || (tag == FFI_TAG_FP64)) && is_smallint(c)) {
		make_float(&f, (double)c->val_int);
		c = &f;
	}

	void *s_arg = NULL, *arg_value = NULL;

	int st = ffi_marshal(subq, tag, c, false, out, &s_arg, &arg_value);

	if (st == FFI_ARG_RANGE) {
		ffi_callback_error(q, subq, "domain_error", FFI_INT_DOMAIN, c, c_ctx, g, arity);
		return false;
	}

	if (st != FFI_ARG_OK) {
		ffi_callback_error(q, subq, "type_error", tag == FFI_TAG_PTR ? "integer" : ffi_err_of(tag), c, c_ctx, g, arity);
		return false;
	}

	return true;
}

// Puts a return where libffi reads it: an integer narrower than ffi_arg as a whole one, widened as C would.

static void ffi_callback_return(uint8_t tag, const result *v, void *ret)
{
	switch (tag) {
	case FFI_TAG_UINT8:  *(ffi_arg*)ret = v->val_ffi_uint8; return;
	case FFI_TAG_UINT16: *(ffi_arg*)ret = v->val_ffi_uint16; return;
	case FFI_TAG_USHORT: *(ffi_arg*)ret = v->val_ffi_ushort; return;
	case FFI_TAG_SINT8:  *(ffi_sarg*)ret = v->val_ffi_sint8; return;
	case FFI_TAG_SINT16: *(ffi_sarg*)ret = v->val_ffi_sint16; return;
	case FFI_TAG_SHORT:  *(ffi_sarg*)ret = v->val_ffi_sshort; return;
	case FFI_TAG_UINT32: if (sizeof(uint32_t) < sizeof(ffi_arg)) { *(ffi_arg*)ret = v->val_ffi_uint32; return; } break;
	case FFI_TAG_UINT:   if (sizeof(unsigned) < sizeof(ffi_arg)) { *(ffi_arg*)ret = v->val_ffi_uint; return; } break;
	case FFI_TAG_SINT32: if (sizeof(int32_t) < sizeof(ffi_arg)) { *(ffi_sarg*)ret = v->val_ffi_sint32; return; } break;
	case FFI_TAG_SINT:   if (sizeof(int) < sizeof(ffi_arg)) { *(ffi_sarg*)ret = v->val_ffi_sint; return; } break;
	case FFI_TAG_ULONG:  if (sizeof(unsigned long) < sizeof(ffi_arg)) { *(ffi_arg*)ret = v->val_ffi_ulong; return; } break;
	case FFI_TAG_LONG:   if (sizeof(long) < sizeof(ffi_arg)) { *(ffi_sarg*)ret = v->val_ffi_slong; return; } break;
	default: break;
	}

	memcpy(ret, v, ffi_type_of(tag)->size);
}

// After the goal ran: its error, failure or halt left for the foreign call, else its outputs written through the
// pointers C passed, an unbound one left alone, and its answer put in ret.

static void ffi_callback_answer(query *q, const ffi_callback *cb, query *subq, void *ret, void **args, const cell *g, unsigned arity)
{
	if (subq->halt) {
		q->halt_code = subq->halt_code;
		q->ffi_pending = FFI_PENDING_HALT;
		return;
	}

	if (subq->engine_ball) {
		q->ffi_image = subq->engine_ball;
		subq->engine_ball = NULL;
		q->ffi_pending = FFI_PENDING_BALL;
		return;
	}

	if (subq->oom) {
		ffi_callback_no_memory(q);
		return;
	}

	if (subq->abort || subq->error) {
		q->ffi_pending = FFI_PENDING_ABORT;
		return;
	}

	if (!subq->status) {
		q->ffi_pending = FFI_PENDING_FAIL;
		return;
	}

	unsigned var_num = cb->num_vars;
	cell v;

	for (unsigned i = 0; i < cb->nargs; i++) {
		if (!IS_OUT(cb->types[i]))
			continue;

		ffi_callback_var(&v, var_num++);
		cell *c = deref(subq, &v, 0);
		pl_ctx c_ctx = subq->latest_ctx;
		void *dst = *(void**)args[i];
		result r = {0};

		if (is_var(c) || !dst)
			continue;

		if (!ffi_callback_value(q, subq, OUT_BASE(cb->types[i]), c, c_ctx, &r, g, arity))
			return;

		memcpy(dst, &r, ffi_type_of(OUT_BASE(cb->types[i]))->size);
	}

	if (cb->ret_type == FFI_TAG_VOID)
		return;

	ffi_callback_var(&v, var_num);
	cell *c = deref(subq, &v, 0);
	pl_ctx c_ctx = subq->latest_ctx;
	result r = {0};

	if (ffi_callback_value(q, subq, cb->ret_type, c, c_ctx, &r, g, arity))
		ffi_callback_return(cb->ret_type, &r, ret);
}

// Builds call(M:G') for G' the closure with the C arguments and fresh variables for the outputs and the return
// added, and runs it in a query of its own.

static void ffi_callback_run(query *q, const ffi_callback *cb, void *ret, void **args)
{
	const bool has_ret = cb->ret_type != FFI_TAG_VOID;
	const cell *g = cb->goal + 2;
	pl_idx gn = g->num_cells;
	unsigned extra = cb->nargs + has_ret, arity = get_arity(g) + extra;
	pl_idx total = 3 + gn + extra;
	cell stackbuf[64], *goal = total <= 64 ? stackbuf : TPL_malloc(sizeof(cell) * total);

	if (!goal) {
		ffi_callback_no_memory(q);
		return;
	}

	make_instr(goal, g_call_s, bif_iso_call_1, 1, total-1);
	make_struct(goal+1, g_colon_s, 2, total-2);
	copy_cells(goal+2, cb->goal+1, 1);
	copy_cells(goal+3, g, gn);
	pl_idx name = intern_text(q->pl, g);	// it names the predicate called

	if (name == ERR_IDX) {
		if (goal != stackbuf)
			TPL_free(goal);

		ffi_callback_no_memory(q);
		return;
	}

	make_struct(goal+3, name, arity, gn-1+extra);
	pl_idx first = 3 + gn, at = first;
	unsigned var_num = cb->num_vars;
	bool ok = true;

	for (unsigned i = 0; i < cb->nargs; i++, at++) {
		uint8_t tag = cb->types[i];

		if (IS_OUT(tag)) {
			ffi_callback_var(goal+at, var_num++);
			continue;
		}

		// At the C type's width, wherever libffi put it; a NULL string is [].

		result v = {0};
		memcpy(&v, args[i], ffi_type_of(tag)->size);
		int made = ffi_to_term(tag, &v, false, goal+at);

		if (!made)
			make_atom(goal+at, g_nil_s);
		else if (made < 0) {
			ok = false;
			break;
		}
	}

	if (ok && has_ret)
		ffi_callback_var(goal+at++, var_num++);

	query *subq = ok ? query_create_callback(q, q->pl->user_m, goal, var_num) : NULL;
	unshare_cells(goal+first, at-first);		// strings and bigints made here, which the query has its own hold on

	if (goal != stackbuf)
		TPL_free(goal);

	if (!subq) {
		ffi_callback_no_memory(q);
		return;
	}

	start(subq);
	ffi_callback_answer(q, cb, subq, ret, args, g, arity);
	query_destroy(subq);
}

__attribute__((noinline, cold))
static void ffi_callback_stray(void)
{
	static pl_atomic bool s_warned = false;

	if (!s_warned) {
		s_warned = true;
		fprintf(stderr, "Warning: foreign callback called outside a foreign call, as from another thread: C gets zero\n");
	}
}

static void ffi_callback_handler(ffi_cif *cif, void *ret, void **args, void *user)
{
	ffi_callback *cb = user;

	if (cb->ret_type != FFI_TAG_VOID)
		memset(ret, 0, cif->rtype->size > sizeof(ffi_arg) ? cif->rtype->size : sizeof(ffi_arg));

	query *q = query_running();

	if (!q) {
		ffi_callback_stray();
		return;
	}

	if (q->ffi_pending || q->halt)
		return;

	__atomic_add_fetch(&cb->state, 2, __ATOMIC_ACQ_REL);
	ffi_callback_run(q, cb, ret, args);

	if (__atomic_sub_fetch(&cb->state, 2, __ATOMIC_ACQ_REL) == 1)
		ffi_callback_destroy(cb);
}

// A callback's argument or return type: a number, a pointer, or for an argument a string, which C still owns, or an
// output -T of a number or pointer, which C passes a pointer to. False once it has thrown.

static bool ffi_callback_type(query *q, cell *h, pl_ctx h_ctx, bool is_ret, uint8_t *tag)
{
	if (is_var(h))
		return throw_error(q, h, h_ctx, "instantiation_error", "not_sufficiently_instantiated"), false;

	bool out = false;
	cell *t = h;
	pl_ctx t_ctx = h_ctx;

	if (!is_ret && is_compound(h) && (get_arity(h) == 1) && !CMP_STRING_TO_CSTR(q, h, "-")) {
		t = deref(q, h+1, h_ctx);
		t_ctx = q->latest_ctx;
		out = true;

		if (is_var(t))
			return throw_error(q, t, t_ctx, "instantiation_error", "not_sufficiently_instantiated"), false;
	}

	uint8_t base;

	if (!is_atom(t) || !end_text(q, &t) || !parse_ffi_type(C_STR(q, t), &base))
		return throw_error(q, h, h_ctx, "domain_error", "foreign_type"), false;

	const bool text = (base == FFI_TAG_C_STR) || (base == FFI_TAG_C_CSTR);

	if ((base == FFI_TAG_VOID) ? !is_ret || out : (text && (is_ret || out)))
		return throw_error(q, h, h_ctx, "domain_error", "foreign_type"), false;

	*tag = out ? MARK_OUT(base) : base;
	return true;
}

static bool bif_foreign_callback_4(query *q)
{
	GET_FIRST_ARG(p1,callable);
	GET_NEXT_ARG(p2,list_or_nil);
	GET_NEXT_ARG(p3,atom);
	GET_NEXT_ARG(p4,var);

	// M:Closure, the module the innermost qualification names or the caller's, and an atom closure interned so
	// that it can take arguments.

	pl_idx mod = q->st.m->name_idx;
	cell *g = p1;
	pl_ctx g_ctx = p1_ctx;

	if (is_cyclic_qualified(q, g, g_ctx))
		return throw_error(q, g, g_ctx, "type_error", "acyclic_term");

	while (is_compound(g) && (get_arity(g) == 2) && is_named(g, g_colon_s)) {
		cell *cm = deref(q, g+1, g_ctx);
		pl_ctx cm_ctx = q->latest_ctx;

		if (is_var(cm))
			return throw_error(q, cm, cm_ctx, "instantiation_error", "not_sufficiently_instantiated");

		if (!is_atom(cm))
			return throw_error(q, cm, cm_ctx, "type_error", "atom");

		mod = intern_text(q->pl, cm);
		CHECKED(mod != ERR_IDX);
		g = deref(q, g+2, g_ctx);
		g_ctx = q->latest_ctx;
	}

	if (is_var(g))
		return throw_error(q, g, g_ctx, "instantiation_error", "not_sufficiently_instantiated");

	if (!is_callable(g))
		return throw_error(q, g, g_ctx, "type_error", "callable");

	ffi_callback *cb = TPL_calloc(1, sizeof(ffi_callback));
	CHECKED(cb);
	cell *l = p2;
	pl_ctx l_ctx = p2_ctx;
	PROLOG_LIST_HANDLER(l);

	while (is_iso_list(l)) {
		cell *h = PROLOG_LIST_HEAD(l);
		h = deref(q, h, l_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		if (cb->nargs == MAX_FFI_ARGS) {
			TPL_free(cb);
			return throw_error(q, p2, p2_ctx, "representation_error", "ffi_args");
		}

		if (!ffi_callback_type(q, h, h_ctx, false, &cb->types[cb->nargs])) {
			TPL_free(cb);
			return true;
		}

		cb->args[cb->nargs] = ffi_type_of(cb->types[cb->nargs]);
		cb->nargs++;
		l = PROLOG_LIST_TAIL(l);
		l = deref(q, l, l_ctx);
		l_ctx = q->latest_ctx;
	}

	if (is_var(l)) {
		TPL_free(cb);
		return throw_error(q, l, l_ctx, "instantiation_error", "not_sufficiently_instantiated");
	}

	if (!is_nil(l)) {
		TPL_free(cb);
		return throw_error(q, p2, p2_ctx, "type_error", "list");
	}

	if (!ffi_callback_type(q, p3, p3_ctx, true, &cb->ret_type)) {
		TPL_free(cb);
		return true;
	}

	// The closure, copied whole with its variables numbered from 0: a context is a frame index, meaningless once the
	// query that made it is gone.

	pl_idx nc = g->num_cells;
	cell *staged = TPL_malloc(sizeof(cell) * (2 + nc));

	if (!staged || !init_tmp_heap(q)) {
		TPL_free(staged);
		TPL_free(cb);
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");
	}

	make_struct(staged, g_colon_s, 2, 1 + nc);
	make_atom(staged+1, mod);
	copy_cells_by_ref(staged+2, g, g_ctx, nc);

	if (is_cstring(g)) {
		const pl_idx name = intern_text(q->pl, g);
		CHECKED(name != ERR_IDX, TPL_free(staged));
		make_atom(staged+2, name);
	}

	cell *tmp = clone_term_to_tmp(q, staged, q->st.cur_ctx);
	TPL_free(staged);

	if (q->cycle_dropped) {
		TPL_free(cb);
		return throw_error(q, g, g_ctx, "representation_error", "cyclic_term");
	}

	if (tmp && ((cb->num_vars = rebase_term(q, tmp, 0, false)) != UINT_MAX))
		cb->goal = TPL_malloc(sizeof(cell) * tmp->num_cells);

	if (!cb->goal) {
		TPL_free(cb);
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");
	}

	dup_cells(cb->goal, tmp, tmp->num_cells);

	if ((ffi_prep_cif(&cb->cif, FFI_DEFAULT_ABI, cb->nargs, ffi_type_of(cb->ret_type), cb->args) != FFI_OK)
		|| !(cb->closure = ffi_closure_alloc(sizeof(ffi_closure), &cb->code))
		|| (ffi_prep_closure_loc(cb->closure, &cb->cif, ffi_callback_handler, cb, cb->code) != FFI_OK)) {
		if (cb->closure) ffi_closure_free(cb->closure);
		free_detached_term(cb->goal);
		TPL_free(cb);
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "ffi_closure");
	}

	g_atom_pins++;
	prolog_lock(q->pl);
	cb->next = q->pl->ffi_callbacks;
	q->pl->ffi_callbacks = cb;
	prolog_unlock(q->pl);
	cell ptr;
	make_ptr(&ptr, cb->code);
	return unify(q, p4, p4_ctx, &ptr, q->st.cur_ctx);
}

// The callback is unlinked at once and destroyed once no call of it is running, so one can free itself.

static bool bif_foreign_callback_free_1(query *q)
{
	GET_FIRST_ARG(p1,smallint);
	void *code = (void*)(size_t)get_smalluint(p1);
	ffi_callback *cb = NULL;
	prolog_lock(q->pl);

	for (ffi_callback **pp = &q->pl->ffi_callbacks; *pp; pp = &(*pp)->next) {
		if ((*pp)->code == code) {
			cb = *pp;
			*pp = cb->next;
			break;
		}
	}

	prolog_unlock(q->pl);

	if (!cb)
		return throw_error(q, p1, p1_ctx, "existence_error", "foreign_callback");

	if (!__atomic_fetch_or(&cb->state, 1, __ATOMIC_ACQ_REL))
		ffi_callback_destroy(cb);

	return true;
}

// foreign_handle(@Handle, ?Type): Handle is a handle a ptr(Type) return made, freed or not.

static bool bif_foreign_handle_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,atom_or_var);

	if (!is_foreign(p1))
		return false;

	cell tmp;
	make_atom(&tmp, p1->val_blob->type);
	return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
}

// '$foreign_live'(@Handle): Handle is a handle whose object nothing has freed, for a library's own argument checks.

static bool bif_sys_foreign_live_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	return is_foreign(p1) && foreign_usable(p1, 0);
}

// '$foreign_wrap'(+Address, +Type, -Handle): a handle of Type for memory a library got some other way than a return.

static bool bif_sys_foreign_wrap_3(query *q)
{
	GET_FIRST_ARG(p1,smallint);
	GET_NEXT_ARG(p2,atom);
	GET_NEXT_ARG(p3,var);
	pl_idx type = intern_text(q->pl, p2);
	cell tmp;

	if ((type == ERR_IDX) || !make_foreign(&tmp, (void*)(size_t)get_smalluint(p1), type))
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

	bool ok = unify(q, p3, p3_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

// '$foreign_release'(+Handle, -Address): Handle dead, for a destructor that takes its address some other way than
// as a free(Type) argument, as DuckDB's take a pointer to it. Releasing it again raises, as freeing it twice would.

static bool bif_sys_foreign_release_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,var);

	if (!is_foreign(p1))
		return throw_error(q, p1, p1_ctx, is_var(p1) ? "instantiation_error" : "type_error", "foreign_handle");

	if (!foreign_usable(p1, 0))
		return throw_foreign_error(q, p1, p1_ctx, 0);

	p1->val_blob->dead = true;
	cell tmp;
	make_ptr(&tmp, p1->val_blob->ptr);
	return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
}

// The directive code reads cells as written, so a goal hands it a copy with its variables' values in.

static bool bif_foreign_struct_2(query *q)
{
	GET_FIRST_ARG(p1,atom);
	GET_NEXT_ARG(p2,list_or_nil);

	if (running_module(q) == q->pl->gone_m)
		return throw_module_gone(q);

	CHECKED(init_tmp_heap(q));
	cell *tmp = copy_term_to_tmp(q, q->st.instr, q->st.cur_ctx, false);
	CHECKED(tmp);
	const unsigned failures = alloc_failures();
	const bool ok = do_foreign_struct(q->st.m, tmp);
	CHECKED(alloc_failures() == failures);
	return ok;
}

static bool bif_use_foreign_module_2(query *q)
{
	GET_FIRST_ARG(p1,atom);
	GET_NEXT_ARG(p2,list_or_nil);

	if (running_module(q) == q->pl->gone_m)
		return throw_module_gone(q);

	CHECKED(init_tmp_heap(q));
	cell *tmp = copy_term_to_tmp(q, q->st.instr, q->st.cur_ctx, false);
	CHECKED(tmp);

	const unsigned failures = alloc_failures();
	const bool ok = do_use_foreign_module(q->st.m, tmp, false);
	CHECKED(alloc_failures() == failures);

	if (!ok) {
		pl_idx why = new_atom(q->pl, do_dlopen_error());

		if (why == ERR_IDX)
			return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

		cell reason;
		make_atom(&reason, why);
		return throw_error(q, &reason, q->st.cur_ctx, "shared_object", "open");
	}

	return true;
}

static bool bif_sys_struct_to_pointer_2(query *q)
{
	GET_FIRST_ARG(p1,list);
	GET_NEXT_ARG(p2,var);
	PROLOG_LIST_HANDLER(p1);

	// The name, every field and each tail are deref'd: a list built through variables holds var cells there, which
	// were read as they were, so library(plplot) copied its lists with findall/3 first to get round it.

	cell *c = PROLOG_LIST_HEAD(p1);
	c = deref(q, c, p1_ctx);
	pl_ctx c_ctx = q->latest_ctx;

	if (is_var(c))
		return throw_error(q, c, c_ctx, "instantiation_error", "atom");

	if (!is_atom(c))
		return throw_error(q, c, c_ctx, "type_error", "atom");

	CHECKED(end_text(q, &c));
	const char *name = C_STR(q, c);
	foreign_struct *sptr = NULL;

	if (!sl_get(q->pl->fortab, name, (void*)&sptr))
		return throw_error(q, c, c_ctx, "existence_error", "foreign_struct");

	p1 = PROLOG_LIST_TAIL(p1);
	p1 = deref(q, p1, p1_ctx);
	p1_ctx = q->latest_ctx;

	// Measured first, since a string field's text goes after the struct, in the same block.

	size_t end = 0, strs = 0;
	unsigned short align = 1;
	int rc = fs_pack(q, sptr, p1, p1_ctx, 0, NULL, 0, &end, &strs, &align);

	if (rc == FS_TOO_MANY)
		return throw_error(q, p1, p1_ctx, "representation_error", "ffi_struct_fields");

	if (rc == FS_THREW)
		return true;

	if (rc != FS_OK)
		return false;

	// The whole struct, padded at the end as C pads it, even given fewer fields, so a C side that reads all of it
	// stays inside what it was given, and zeroed, as the padding and fields left out are.

	size_t size = FFI_ALIGN_UP(end, align), full;
	unsigned short full_align;

	if (fs_layout(q, sptr, 0, &full, &full_align) && (full > size))
		size = full;

	size_t total = size + strs;
	uint8_t *ptr = TPL_calloc(1, total ? total : 1);

	if (!ptr)
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

	strs = size;
	fs_pack(q, sptr, p1, p1_ctx, 0, ptr, 0, &end, &strs, &align);

	cell tmp;
	make_uint(&tmp, (size_t)(void*)ptr);
	return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
}

// A char* array of List's atoms and strings, with 0 for NULL, the text after the pointers in the same block; [] is
// "", as "" reads as [].

static bool cstr_array_to_pointer(query *q, cell *p2, pl_ctx p2_ctx, cell *p3, pl_ctx p3_ctx)
{
	size_t n = 0, text = 0;
	cell *l = p2;
	pl_ctx l_ctx = p2_ctx;
	PROLOG_LIST_HANDLER(l);

	while (is_iso_list(l)) {
		cell *h = PROLOG_LIST_HEAD(l);
		h = deref(q, h, l_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		if (is_var(h))
			return throw_error(q, h, h_ctx, "instantiation_error", "not_sufficiently_instantiated");

		if (is_nil(h))
			text += 1;
		else if (is_atom(h))
			text += C_STRLEN(q, h) + 1;
		else if (!is_smallint(h) || get_smallint(h))
			return throw_error(q, h, h_ctx, "type_error", "atom");

		n++;
		l = PROLOG_LIST_TAIL(l);
		l = deref(q, l, l_ctx);
		l_ctx = q->latest_ctx;
	}

	if (is_var(l))
		return throw_error(q, l, l_ctx, "instantiation_error", "not_sufficiently_instantiated");

	if (!is_nil(l))
		return throw_error(q, p2, p2_ctx, "type_error", "list");

	char **blk = TPL_calloc(1, (n ? n : 1) * sizeof(char*) + text);

	if (!blk)
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

	char *dst = (char*)(blk + (n ? n : 1));
	l = p2;
	l_ctx = p2_ctx;

	for (size_t i = 0; i < n; i++) {
		cell *h = PROLOG_LIST_HEAD(l);
		h = deref(q, h, l_ctx);

		if (is_atom(h)) {
			size_t len = is_nil(h) ? 0 : C_STRLEN(q, h);
			memcpy(dst, C_STR(q, h), len);
			dst[len] = '\0';
			blk[i] = dst;
			dst += len + 1;
		}

		l = PROLOG_LIST_TAIL(l);
		l = deref(q, l, l_ctx);
		l_ctx = q->latest_ctx;
	}

	cell tmp;
	make_uint(&tmp, (size_t)(void*)blk);
	return unify(q, p3, p3_ctx, &tmp, q->st.cur_ctx);
}

// A C array of List's values at Type, a number or pointer type or cstr, each checked as a struct field is, in a
// block '$free_struct_pointer'/1 frees: '$struct_to_pointer'/2 stops at 255 fields, too few for most arrays.

// Checks each of List's values fits Type, as a struct field is checked, and counts them: false once it has raised
// the error. A pointer takes only an integer or a live foreign handle here.

static bool array_check(query *q, uint8_t tag, const ffi_type *t, cell *p2, pl_ctx p2_ctx, size_t *count)
{
	size_t n = 0;
	cell *l = p2;
	pl_ctx l_ctx = p2_ctx;
	PROLOG_LIST_HANDLER(l);

	while (is_iso_list(l)) {
		cell *h = PROLOG_LIST_HEAD(l);
		h = deref(q, h, l_ctx);
		pl_ctx h_ctx = q->latest_ctx;
		const char *expected;

		if ((tag == FFI_TAG_PTR) && is_foreign(h)) {
			if (!foreign_usable(h, 0)) {
				throw_foreign_error(q, h, h_ctx, 0);
				return false;
			}
		} else if (!ffi_field_fits(t, h, &expected) || ((tag == FFI_TAG_PTR) && !is_smallint(h))) {
			if (is_var(h)) expected = NULL;
			else if (tag == FFI_TAG_PTR) expected = "integer";
			ffi_field_error(q, h, h_ctx, expected);
			return false;
		}

		n++;
		l = PROLOG_LIST_TAIL(l);
		l = deref(q, l, l_ctx);
		l_ctx = q->latest_ctx;
	}

	if (is_var(l))
		return throw_error(q, l, l_ctx, "instantiation_error", "not_sufficiently_instantiated"), false;

	if (!is_nil(l))
		return throw_error(q, p2, p2_ctx, "type_error", "list"), false;

	*count = n;
	return true;
}

static void array_pack(query *q, const ffi_type *t, cell *p2, pl_ctx p2_ctx, size_t n, uint8_t *dst)
{
	cell *l = p2;
	pl_ctx l_ctx = p2_ctx;
	PROLOG_LIST_HANDLER(l);

	for (size_t i = 0; i < n; i++) {
		cell *h = PROLOG_LIST_HEAD(l);
		h = deref(q, h, l_ctx);
		ffi_pack_field(t, h, dst + i * t->size);
		l = PROLOG_LIST_TAIL(l);
		l = deref(q, l, l_ctx);
		l_ctx = q->latest_ctx;
	}
}

static bool bif_sys_array_to_pointer_3(query *q)
{
	GET_FIRST_TEXT(p1,atom);
	GET_NEXT_ARG(p2,list_or_nil);
	GET_NEXT_ARG(p3,var);
	uint8_t tag;

	if (parse_ffi_type(C_STR(q, p1), &tag) && ((tag == FFI_TAG_C_STR) || (tag == FFI_TAG_C_CSTR)))
		return cstr_array_to_pointer(q, p2, p2_ctx, p3, p3_ctx);

	if (!parse_ffi_type(C_STR(q, p1), &tag) || !ffi_scalar(tag))
		return throw_error(q, p1, p1_ctx, "domain_error", "foreign_type");

	const ffi_type *t = ffi_type_of(tag);
	size_t n;

	if (!array_check(q, tag, t, p2, p2_ctx, &n))
		return false;

	uint8_t *blk = TPL_calloc(n ? n : 1, t->size);

	if (!blk)
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

	array_pack(q, t, p2, p2_ctx, n, blk);
	cell tmp;
	make_uint(&tmp, (size_t)(void*)blk);
	return unify(q, p3, p3_ctx, &tmp, q->st.cur_ctx);
}

// List's values written at Type into memory C owns at Pointer, for a callback that fills a buffer C passed it, as
// a gradient or a result array. Nothing checks the buffer is that long.

// An address argument: an integer, or a live foreign handle, whose object can be read or written as any C memory.

#define is_address(c) (is_smallint(c) || is_foreign(c))

static inline void *cell_address(const cell *c)
{
	return is_foreign(c) ? (void*)c->val_blob->ptr : (void*)(size_t)get_smalluint(c);
}

static bool bif_sys_array_into_pointer_3(query *q)
{
	GET_FIRST_TEXT(p1,atom);
	GET_NEXT_ARG(p2,list_or_nil);
	GET_NEXT_ARG(p3,address);

	if (is_foreign(p3) && !foreign_usable(p3, 0))
		return throw_foreign_error(q, p3, p3_ctx, 0);

	uint8_t tag;

	if (!parse_ffi_type(C_STR(q, p1), &tag) || !ffi_scalar(tag) || (tag == FFI_TAG_C_STR) || (tag == FFI_TAG_C_CSTR))
		return throw_error(q, p1, p1_ctx, "domain_error", "foreign_type");

	const ffi_type *t = ffi_type_of(tag);
	size_t n;

	if (!array_check(q, tag, t, p2, p2_ctx, &n))
		return false;

	uint8_t *dst = cell_address(p3);

	if (n && !dst)
		return throw_error(q, p3, p3_ctx, "domain_error", "non_null_pointer");

	array_pack(q, t, p2, p2_ctx, n, dst);
	return true;
}

// List, the N values of Type, a number, pointer or text type, in the C array at Pointer: the other way to
// '$array_to_pointer'/3, for what C writes into an array or hands back in one, such as a char** of rows.

static bool bif_sys_pointer_to_array_4(query *q)
{
	GET_FIRST_TEXT(p1,atom);
	GET_NEXT_ARG(p2,address);
	GET_NEXT_ARG(p3,integer);
	GET_NEXT_ARG(p4,any);

	if (is_foreign(p2) && !foreign_usable(p2, 0))
		return throw_foreign_error(q, p2, p2_ctx, 0);

	uint8_t tag;

	if (!parse_ffi_type(C_STR(q, p1), &tag) || !ffi_scalar(tag))
		return throw_error(q, p1, p1_ctx, "domain_error", "foreign_type");

	bool text = (tag == FFI_TAG_C_STR) || (tag == FFI_TAG_C_CSTR);

	GET_INT(len, p3, 0, PL_INT_MAX, "domain_error", "not_less_than_zero", "representation_error", "max_array_length");
	const ffi_type *t = ffi_type_of(tag);
	const uint8_t *src = cell_address(p2);
	size_t n = (size_t)len;
	cell tmp;

	if (!n) {
		make_atom(&tmp, g_nil_s);
		return unify(q, p4, p4_ctx, &tmp, q->st.cur_ctx);
	}

	if (!src)
		return throw_error(q, p2, p2_ctx, "domain_error", "non_null_pointer");

	// A uint64 past a smallint is a bigint made here, as is the text of a char*, which the list takes its own hold
	// on once made. The text is C's, so isn't freed, and NULL is 0.

	cell *held = NULL;
	size_t nheld = 0;
	bool ok = true;

	for (size_t i = 0; ok && (i < n); i++) {
		if (text) {
			const char *s;
			memcpy(&s, src + i * sizeof(s), sizeof(s));

			if (!s)
				make_int(&tmp, 0);
			else if (!make_cstring(&tmp, s)) {
				ok = false;
				break;
			}
		} else if (!ffi_unpack_field(t, src + i * t->size, &tmp)) {
			ok = false;
			break;
		}

		if (is_managed(&tmp)) {
			cell *b = TPL_realloc(held, sizeof(cell) * (nheld + 1));
			if (!b) { unshare_cell(&tmp); ok = false; break; }
			held = b;
			held[nheld++] = tmp;
		}

		if (!(i ? append_list(q, &tmp) : allocate_list(q, &tmp)))
			ok = false;
	}

	cell *l = ok ? end_list(q) : NULL;

	for (size_t i = 0; i < nheld; i++)
		unshare_cell(&held[i]);

	TPL_free(held);

	if (!l)
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

	return unify(q, p4, p4_ctx, l, q->st.cur_ctx);
}

// [Name, Field, ...], the struct Name declares read from C's memory at Pointer, each field where C lays it out, the
// inverse of '$struct_to_pointer'/2: a pointer as an integer, a cstr or ccstr as text, or 0 for NULL. A nested
// struct field isn't read.

static bool bif_sys_pointer_to_struct_3(query *q)
{
	GET_FIRST_TEXT(p1,atom);
	GET_NEXT_ARG(p2,address);
	GET_NEXT_ARG(p3,any);

	if (is_foreign(p2) && !foreign_usable(p2, 0))
		return throw_foreign_error(q, p2, p2_ctx, 0);

	foreign_struct *sptr = NULL;

	if (!sl_get(q->pl->fortab, C_STR(q, p1), (void*)&sptr))
		return throw_error(q, p1, p1_ctx, "existence_error", "foreign_struct");

	const uint8_t *src = cell_address(p2);

	if (!src)
		return throw_error(q, p2, p2_ctx, "domain_error", "non_null_pointer");

	for (unsigned k = 0; k < sptr->arity; k++) {
		if (sptr->types[k] == FFI_TAG_STRUCT)
			return throw_error(q, p1, p1_ctx, "domain_error", "flat_foreign_struct");
	}

	// Text and big numbers made here are held by the list once in it, so this side's holds go after.

	cell *held = TPL_malloc(sizeof(cell) * (sptr->arity + 1));

	if (!held)
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

	size_t nheld = 0, at = 0;
	cell tmp;
	make_atom(&tmp, new_atom(q->pl, sptr->name));
	CHECKED(tmp.val_off != ERR_IDX, TPL_free(held));
	bool ok = allocate_list(q, &tmp);

	for (unsigned k = 0; ok && (k < sptr->arity); k++) {
		uint8_t tag = sptr->types[k];
		size_t fsize;
		unsigned short falign;

		if (!fs_field_layout(q, sptr, k, 0, &fsize, &falign)) {
			ok = false;
			break;
		}

		at = FFI_ALIGN_UP(at, falign);

		if ((tag == FFI_TAG_C_STR) || (tag == FFI_TAG_C_CSTR)) {
			const char *s;
			memcpy(&s, src + at, sizeof(s));

			if (!s)
				make_int(&tmp, 0);
			else if (!make_cstring(&tmp, s)) {
				ok = false;
				break;
			}
		} else if (!ffi_unpack_field(ffi_type_of(tag), src + at, &tmp)) {
			ok = false;
			break;
		}

		if (is_managed(&tmp))
			held[nheld++] = tmp;

		ok = append_list(q, &tmp);
		at += fsize;
	}

	cell *l = ok ? end_list(q) : NULL;

	for (size_t i = 0; i < nheld; i++)
		unshare_cell(&held[i]);

	TPL_free(held);

	if (!l)
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

	return unify(q, p3, p3_ctx, l, q->st.cur_ctx);
}

// A copy of Text's UTF-8 bytes ([] being ""), NUL-terminated past Length, in a block '$free_struct_pointer'/1
// frees: for C that takes a buffer and its length, as text with a NUL in it can't go as a cstr.

static bool bif_sys_text_to_pointer_3(query *q)
{
	GET_FIRST_ARG(p1,atom);
	GET_NEXT_ARG(p2,var);
	GET_NEXT_ARG(p3,var);
	size_t len = is_nil(p1) ? 0 : C_STRLEN(q, p1);
	char *blk = TPL_malloc(len + 1);

	if (!blk)
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

	memcpy(blk, C_STR(q, p1), len);
	blk[len] = '\0';
	cell tmp;
	make_uint(&tmp, (size_t)(void*)blk);

	if (!unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx)) {
		TPL_free(blk);
		return false;
	}

	make_uint(&tmp, len);
	return unify(q, p3, p3_ctx, &tmp, q->st.cur_ctx);
}

// String, the Length bytes at Pointer read as UTF-8, NULs and all.

static bool bif_sys_pointer_to_text_3(query *q)
{
	GET_FIRST_ARG(p1,address);
	GET_NEXT_ARG(p2,integer);
	GET_NEXT_ARG(p3,any);

	if (is_foreign(p1) && !foreign_usable(p1, 0))
		return throw_foreign_error(q, p1, p1_ctx, 0);

	GET_INT(len, p2, 0, PL_INT_MAX, "domain_error", "not_less_than_zero", "representation_error", "max_array_length");
	const char *src = cell_address(p1);
	size_t n = (size_t)len;
	cell tmp;

	if (n && !src)
		return throw_error(q, p1, p1_ctx, "domain_error", "non_null_pointer");

	if (!n)
		make_atom(&tmp, g_nil_s);
	else if (!make_stringn(&tmp, src, n))
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

	bool ok = unify(q, p3, p3_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

// Only for what $struct_to_pointer returned: that carries an allocator header, so libc free() can't take it.

static bool bif_sys_free_struct_pointer_1(query *q)
{
	GET_FIRST_ARG(p1,smallint);
	TPL_free((void*)(size_t)get_smalluint(p1));
	return true;
}
#endif

builtins g_ffi_bifs[] =
{
#if USE_FFI
	{"$dlopen", 3, bif_sys_dlopen_3, "+atom,+atom,-term", false, false, BLAH},
	{"$dlsym", 3, bif_sys_dlsym_3, "+atom,+symbol,-term", false, false, BLAH},
	{"$dlsym_deref", 3, bif_sys_dlsym_deref_3, "+atom,+symbol,-term", false, false, BLAH},
	{"$dlclose", 1, bif_sys_dlclose_1, "+term", false, false, BLAH},
	{"$register_function", 4, bif_sys_register_function_4, "+term,+atom,+list,+atom", false, false, BLAH},
	{"$register_predicate", 4, bif_sys_register_predicate_4, "+term,+atom,+list,+atom", false, false, BLAH},
	{"$struct_to_pointer", 2, bif_sys_struct_to_pointer_2, "+list,-integer", false, false, BLAH},
	{"$array_to_pointer", 3, bif_sys_array_to_pointer_3, "+atom,+list,-integer", false, false, BLAH},
	{"$pointer_to_array", 4, bif_sys_pointer_to_array_4, "+atom,+integer,+integer,?list", false, false, BLAH},
	{"$array_into_pointer", 3, bif_sys_array_into_pointer_3, "+atom,+list,+integer", false, false, BLAH},
	{"$pointer_to_struct", 3, bif_sys_pointer_to_struct_3, "+atom,+integer,?list", false, false, BLAH},
	{"$text_to_pointer", 3, bif_sys_text_to_pointer_3, "+atom,-integer,-integer", false, false, BLAH},
	{"$pointer_to_text", 3, bif_sys_pointer_to_text_3, "+integer,+integer,?string", false, false, BLAH},
	{"$free_struct_pointer", 1, bif_sys_free_struct_pointer_1, "+integer", false, false, BLAH},
	{"foreign_callback", 4, bif_foreign_callback_4, ":callable,+list,+atom,-integer", false, false, BLAH},
	{"foreign_callback_free", 1, bif_foreign_callback_free_1, "+integer", false, false, BLAH},
	{"foreign_handle", 2, bif_foreign_handle_2, "@term,?atom", false, false, BLAH},
	{"$foreign_live", 1, bif_sys_foreign_live_1, "@term", false, false, BLAH},
	{"$foreign_wrap", 3, bif_sys_foreign_wrap_3, "+integer,+atom,-term", false, false, BLAH},
	{"$foreign_release", 2, bif_sys_foreign_release_2, "+term,-integer", false, false, BLAH},

	{"foreign_struct", 2, bif_foreign_struct_2, "+atom,+list", false, false, BLAH},
	{"use_foreign_module", 2, bif_use_foreign_module_2, "+atom,+list", false, false, BLAH},
#endif

	{0}
};
