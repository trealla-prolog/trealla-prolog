// Issue #801: an allocation failure while printing must become a
// catchable resource_error(memory), not an abort and not a silently
// truncated answer.
//
// Injecting the failure by size keeps this deterministic: the first run
// learns how big the printed text is, the second fails the buffer that
// text needs, which nothing else in the goal asks for. An overall memory
// cap would instead fail whatever allocation happened to come first.

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "trealla.h"

#define TMPFILE "samples/oom.tmp"
// Every character of this atom escapes to \x1\, so printing it costs
// five times what holding it does and the print buffer stands alone by
// size. Control characters escape in any locale.

#define ATOM "length(L,60000), maplist(=(1),L), atom_codes(A,L), "

// The writers that hand back text as well, which once crashed on the NULL a failed print gives them

static const char *g_goals[] = {
	ATOM "catch((writeq(A),nl),_,(write(oom),nl)).",
	ATOM "catch((write_term_to_atom(B,A,[quoted(true)]),write(B),nl),_,(write(oom),nl)).",
	ATOM "catch((format(atom(B),\"~q\",[A]),write(B),nl),_,(write(oom),nl)).",
	ATOM "catch((term_to_atom(A,B),write(B),nl),_,(write(oom),nl)).",
	ATOM "catch((write_canonical_to_atom(B,A,[]),write(B),nl),_,(write(oom),nl)).",
};

static size_t g_lo, g_hi, g_cap;
static int g_errno;		// what a malloc that works leaves in errno, as it may
static int g_resize;		// whether a realloc may work where a malloc of its size fails

// By size, or past a cap on everything held, which only the reserve leaves room under for building the error

static bool fails(size_t size)
{
	if (g_cap) {
		pl_allocator_stats st;
		pl_get_allocator_stats(&st);
		return st.current_bytes + size > g_cap;
	}

	return g_hi && (size >= g_lo) && (size <= g_hi);
}

static void *lim_malloc(void *ctx, size_t size)
{
	(void)ctx;
	void *ptr = fails(size) ? NULL : malloc(size);

	if (g_errno)
		errno = g_errno;

	return ptr;
}

static void *lim_realloc(void *ctx, void *ptr, size_t size)
{
	(void)ctx;
	return !g_resize && fails(size) ? NULL : realloc(ptr, size);
}

static void lim_free(void *ctx, void *ptr)
{
	(void)ctx;
	free(ptr);
}

// Copying a large attribute builds it in a scratch buffer of its own. If
// that copy ran out of memory, the outer scratch buffer it had swapped out
// was never put back, so it leaked. The attribute is bound after put_atts/2
// so that copying it is the biggest allocation in the goal, and every cap
// that fails part of that copy must still leave nothing behind.

#define ATTR_SRC ":- use_module(library(atts)).\n" \
	":- attribute big/1.\n" \
	"mk(0, []) :- !.\n" \
	"mk(N, [N|T]) :- N1 is N-1, mk(N1, T).\n" \
	"t :- put_atts(X, +big(V)), mk(100000, V), duplicate_term(f(X), _).\n"

static size_t attr_leak(size_t cap)
{
	pl_allocator_stats before, after;
	pl_get_allocator_stats(&before);
	prolog *pl = pl_create();

	if (!pl || !pl_consult_text(pl, ATTR_SRC, strlen(ATTR_SRC), "attr_leak"))
		return (size_t)-1;

	set_dump_vars(pl, 0);
	int saved = dup(1);		// an uncatchable failure reports on stdout

	if ((saved < 0) || !freopen("/dev/null", "w", stdout))
		return (size_t)-1;

	pl_sub_query *subq = NULL;
	g_lo = cap; g_hi = (size_t)-1;
	pl_query(pl, "catch(t, _, true)", &subq, 0);
	g_lo = g_hi = 0;

	if (subq)
		pl_done(subq);

	fflush(stdout);
	dup2(saved, 1);
	close(saved);
	clearerr(stdout);
	pl_destroy(pl);
	pl_get_allocator_stats(&after);
	return after.current_bytes - before.current_bytes;
}

// Run the goal with stdout on a file, and hand back what it wrote. A cap is that much over what loading src left held.

static char *run_in(const char *src, const char *goal, size_t lo, size_t hi, size_t cap, size_t *len)
{
	prolog *pl = pl_create();
	int saved = dup(1);

	if (!pl || (saved < 0) || (src && !pl_consult_text(pl, src, strlen(src), "oom")) || !freopen(TMPFILE, "w+", stdout)) {
		if (saved >= 0) { dup2(saved, 1); close(saved); }
		if (pl) pl_destroy(pl);
		return NULL;
	}

	set_dump_vars(pl, 0);		// the goal writes what we check

	pl_sub_query *subq = NULL;
	pl_allocator_stats st;
	pl_get_allocator_stats(&st);
	g_lo = lo; g_hi = hi; g_cap = cap ? st.current_bytes + cap : 0;
	pl_query(pl, goal, &subq, 0);
	g_lo = g_hi = g_cap = 0;

	if (subq)
		pl_done(subq);

	fflush(stdout);
	long size = ftell(stdout);
	rewind(stdout);
	char *buf = size >= 0 ? malloc(size+1) : NULL;
	size_t got = buf ? fread(buf, 1, size, stdout) : 0;

	if (buf)
		buf[got] = '\0';

	dup2(saved, 1);
	close(saved);
	clearerr(stdout);
	pl_destroy(pl);
	*len = got;
	return buf;
}

static char *run(const char *goal, size_t lo, size_t hi, size_t *len)
{
	return run_in(NULL, goal, lo, hi, 0, len);
}

// Asserting until nothing is left, then catching the memory error: a cleanup's rethrow needs a second block of the
// reserve, and the assert that ran out must say memory, not that the predicate is static.

#define FILL_SRC ":- dynamic(blob/1).\n" \
	"fill :- between(1, 100000000, N), assertz(blob(N-\"0123456789012345678901234567890123456789\")), fail.\n"

static const char *g_filled[] = {
	"catch(fill, error(E, _), true), write(E), nl.",
	"catch(call_cleanup(fill, true), error(E, _), true), write(E), nl.",
};

// A product is made of smaller ones, each with a buffer of its own. One whose buffer failed was ignored, so the product
// was wrong, with no error. In the first goal the half-size products' buffers are of the size that fails, at any digit
// size, as is the result, which is resized to it. Nor is errno a sign of failure: a power that worked was taken for one where malloc had left it set.

static const struct { const char *goal; size_t lo, hi; int err; const char *right, *want; } g_bigints[] = {
	{ "A is (1<<25000)-12345, B is (1<<14400)-6789, catch((X is A*B, Y is X mod 1000000007), error(Y,_), true), write(Y), nl.",
		6250, 6360, 0, "791481126\n", "resource_error(memory)\n" },
	{ "catch((X is 3^20000, Y is X mod 1000000007), error(Y,_), true), write(Y), nl.",
		0, 0, ENOMEM, "883496652\n", "883496652\n" },
};

int main(void)
{
	pl_allocator a = { sizeof(a), NULL, lim_malloc, lim_realloc, lim_free };

	if (!pl_set_allocator(&a))
		return 1;

	for (size_t i = 0; i < sizeof(g_goals)/sizeof(g_goals[0]); i++) {
		size_t len = 0;
		char *out = run(g_goals[i], 0, 0, &len);

		if (!out || (len < 100*1024) || (out[0] != '\'') || (out[len-1] != '\n')) {
			fprintf(stderr, "oom: goal %zu: expected the quoted atom, got %zu bytes\n", i, len);
			return 1;
		}

		free(out);
		// Wide enough to catch a growth step, narrow enough to miss the
		// engine's own allocations.

		out = run(g_goals[i], len-1500, len+1500, &len);

		// Anything else means it printed part of an answer it could not
		// finish, or the error never reached the catcher.

		if (!out || strcmp(out, "oom\n")) {
			fprintf(stderr, "oom: goal %zu: expected a caught resource_error, got \"%.40s\"\n",
				i, out ? out : "(null)");
			return 1;
		}

		free(out);
	}

	for (size_t i = 0; i < sizeof(g_filled)/sizeof(g_filled[0]); i++) {
		size_t len = 0;
		char *out = run_in(FILL_SRC, g_filled[i], 0, 0, 4*1024*1024, &len);

		if (!out || strcmp(out, "resource_error(memory)\n")) {
			fprintf(stderr, "oom: filled %zu: expected a caught resource_error, got \"%.60s\"\n",
				i, out ? out : "(null)");
			return 1;
		}

		free(out);
	}

	for (size_t i = 0; i < sizeof(g_bigints)/sizeof(g_bigints[0]); i++) {
		for (int armed = 0; armed <= 1; armed++) {
			const char *want = armed ? g_bigints[i].want : g_bigints[i].right;
			size_t len = 0;
			g_errno = armed ? g_bigints[i].err : 0;
			g_resize = 1;
			char *out = run(g_bigints[i].goal, armed ? g_bigints[i].lo : 0, armed ? g_bigints[i].hi : 0, &len);
			g_errno = g_resize = 0;

			if (!out || strcmp(out, want)) {
				fprintf(stderr, "oom: bigint %zu: expected %.40s, got \"%.60s\"\n", i, want, out ? out : "(null)");
				return 1;
			}

			free(out);
		}
	}

	remove(TMPFILE);

	for (size_t cap = 1000000; cap <= 8000000; cap += 500000) {
		size_t leaked = attr_leak(cap);

		if (leaked) {
			fprintf(stderr, "oom: attribute copy capped at %zu leaked %zu bytes\n",
				cap, leaked);
			return 1;
		}
	}

	return 0;
}
