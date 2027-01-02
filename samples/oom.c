// Issue #801: an allocation failure while printing must become a
// catchable resource_error(memory), not an abort and not a silently
// truncated answer.
//
// Injecting the failure by size keeps this deterministic: the first run
// learns how big the printed text is, the second fails the buffer that
// text needs, which nothing else in the goal asks for. An overall memory
// cap would instead fail whatever allocation happened to come first.

#include <errno.h>
#include <limits.h>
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
static int g_kth;		// fail only this allocation of g_least bytes up, counted from an allocation of KTH_ON bytes to one of KTH_OFF
static size_t g_least = 1000;
static bool g_counting;
static long g_nth, g_seen;	// fail only the g_nth allocation of any size, with g_seen the count so far

#define KTH_ON 2000000
#define KTH_OFF 4000000

// By size, or past a cap on everything held, which only the reserve leaves room under for building the error

static bool fails(size_t size)
{
	if (g_nth)
		return ++g_seen == g_nth;

	if (g_cap) {
		pl_allocator_stats st;
		pl_get_allocator_stats(&st);
		return st.current_bytes + size > g_cap;
	}

	if (g_kth) {
		if (size >= KTH_ON) {
			g_counting = size < KTH_OFF;
			return false;
		}

		return g_counting && (size >= g_least) && !--g_kth;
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

// Each goal with big integers or long text has every allocation of their size fail in turn: the answer must be the right
// one, y, or a memory error, m. Many took a failed step's leavings for its result, and reading one ended the program, or
// a text came back empty or cut short, and copying one ended the program.

#define KTH_SRC ":- dynamic([n/5, x/3, w/2, i/2]).\n" \
	":- use_module(library(tabling)).\n" \
	":- table(path/2).\n" \
	"path(X, Y) :- edge(X, Y).\n" \
	"path(X, Y) :- path(X, Z), edge(Z, Y).\n" \
	"edge(1, 2). edge(2, 3). edge(3, 1).\n" \
	"on :- _ is 1<<16000080.\n" \
	"off :- _ is 1<<32000080.\n" \
	":- A is 7^8000, B is 3^7000, R is A rdiv 3^14000, S is R + 1 rdiv 5^900, number_codes(A, T), assertz(n(A,B,R,S,T)).\n" \
	":- findall(C, (between(1, 3000, I), J is I mod 26 + 0'a, char_code(C, J)), L), atom_chars(A, L), atom_codes(A, K), assertz(x(A,L,K)).\n" \
	"g(1, V) :- n(A,B,_,_,_), V is -A div B.\n" \
	"g(2, V) :- n(A,B,_,_,_), V is -A mod B.\n" \
	"g(3, V) :- n(A,B,_,_,_), divmod(A, B, Q, V), Q > 0.\n" \
	"g(4, V) :- n(A,B,_,_,_), V is powm(B, 5, A).\n" \
	"g(5, V) :- n(A,_,_,_,_), V is -A >> 100.\n" \
	"g(6, V) :- n(_,_,R,_,_), V is float(R).\n" \
	"g(7, V) :- n(_,_,R,_,_), V is round(R) + floor(-R).\n" \
	"g(8, V) :- n(_,B,R,_,_), V is R + B.\n" \
	"g(9, V) :- n(_,_,R,S,_), ( R < S, R @< S, R \\= S -> V = less ; V = wrong ).\n" \
	"g(10, V) :- n(A,_,_,_,_), format(atom(V), \"~d ~D\", [A,A]).\n" \
	"g(11, V) :- n(_,_,_,_,T), number_codes(V, T).\n" \
	"g(12, V) :- n(_,_,_,_,T), append(T, [0'r,0'3,0'0], T2), number_codes(V, T2).\n" \
	"g(13, V) :- n(A,_,_,_,_), hex_chars(A, Cs), hex_chars(V, Cs).\n" \
	"g(14, V) :- n(A,_,_,_,_), B is A+2, between(A, B, V), V > A, !.\n" \
	"g(15, V) :- x(_,L,_), atom_chars(V, L).\n" \
	"g(16, V) :- x(A,_,_), atom_chars(A, V).\n" \
	"g(17, V) :- x(_,_,K), atom_codes(V, K).\n" \
	"g(18, V) :- x(A,_,_), atom_codes(A, V).\n" \
	"g(19, V) :- x(A,_,_), atom_concat(A, A, V).\n" \
	"g(20, V) :- x(A,_,_), sub_atom(A, 1, 2500, _, V).\n" \
	"g(21, V) :- x(A,_,_), atomic_list_concat([A,1,A], V).\n" \
	"g(22, V) :- x(A,_,_), atomic_list_concat(V, m, A).\n" \
	"g(23, V) :- x(A,_,_), split_string(A, \"m\", \"\", V).\n" \
	"g(24, V) :- x(A,_,_), string_concat(A, 12, V).\n" \
	"g(25, V) :- x(A,_,_), string_upper(A, V).\n" \
	"g(26, V) :- x(A,_,_), atom_string(A, V).\n" \
	"g(27, V) :- x(A,_,_), term_to_atom(f(A,b), V).\n" \
	"g(28, V) :- x(A,_,_), atom_concat(A, '(b)', T), term_to_atom(V, T).\n" \
	"g(29, V) :- x(A,_,_), format(atom(V), \"~w~a~q\", [A,A,A]).\n" \
	"g(30, V) :- x(A,_,_), with_output_to(string(V), (write(A), write(A))).\n" \
	"g(31, V) :- x(A,_,_), urlenc(A, V, []).\n" \
	"g(32, V) :- x(A,_,_), parse_csv_line(A, V).\n" \
	"g(33, V) :- x(A,_,_), atom_concat('\"', A, T), atom_concat(T, '\",b', T2), parse_csv_line(T2, V).\n" \
	"g(34, V) :- x(A,_,_), open_string(A, S), read_line_to_string(S, V), close(S).\n" \
	"g(35, V) :- x(A,_,_), open_string(A, S), read_line_to_codes(S, V), close(S).\n" \
	"g(36, V) :- x(A,_,_), open_string(A, S), getlines(S, V), close(S).\n" \
	"g(37, V) :- x(A,_,_), atom_concat('f(', A, T), atom_concat(T, ').', T2), open_string(T2, S), read(S, V), close(S).\n" \
	"g(38, V) :- x(A,_,_), open_string(A, S), read_string(S, 2000, V), close(S).\n" \
	"g(39, V) :- x(A,_,_), absolute_file_name(A, V).\n" \
	"g(40, V) :- x(A,_,_), setenv(oom_env, A), getenv(oom_env, V), unsetenv(oom_env).\n" \
	"g(41, V) :- x(_,L,_), sort(L, V).\n" \
	"g(42, V) :- x(A,_,_), catch(atom_length(f(A), _), error(_, _), V = ok).\n" \
	"g(43, V) :- x(A,_,_), catch(open(A, read, _), error(_, _), V = ok).\n" \
	"g(44, V) :- retractall(i(_,_)), forall(between(1, 60, I), (J is I mod 7, assertz(i(I,J)))), i(30, _),\n" \
	"  forall(between(61, 70, I), (J is I mod 9, assertz(i(I,J)))), findall(I-J, ((I = 65 ; J = 3), i(I,J)), V).\n" \
	"g(45, V) :- abolish_all_tables, findall(Y, path(1, Y), L), sort(L, V).\n" \
	"g(46, A-B) :- engine_create(X, member(X, [1,2]), E), engine_next(E, A), engine_next(E, B), engine_destroy(E).\n" \
	"g(47, V) :- bb_put(oom_key, one), bb_put(oom_key, two), bb_get(oom_key, V).\n" \
	"g(48, V) :- findall(X, catch(member(X, [a,b]), _, fail), L), length(L, N), V = N-L.\n" \
	"g(49, V) :- vars(T), ( acyclic_term(T), \\+ cyclic_term(T) -> V = yes ; V = no ).\n" \
	"g(50, V) :- T = f(_, T, _), ( cyclic_term(T), \\+ acyclic_term(T), \\+ ground(T) -> V = yes ; V = no ).\n" \
	"g(51, V) :- vars(T), copy_term(T, T2), term_variables(T2, Vs), length(Vs, V).\n" \
	"g(52, V) :- vars(T), vars(T2), ( T == T2 -> V = same ; T = T2, T == T2 -> V = unified ; V = no ).\n" \
	"g(53, V) :- vars(T), T = f(L), ( member(99, L) -> true ; true ), ( is_list(L), ground(L) -> V = ground ; V = no ).\n" \
	"g(54, V) :- T = f(X, Y, T), vars(f(L)), X = Y, Y = L, duplicate_term(T, T2), ( T2 = f(A, B, _), A == B -> length(A, V) ; V = no ).\n" \
	"g(55, V) :- two(L, M), kept(L = M, free(L), V).\n" \
	"g(56, V) :- two(L, M), task_self(Me), ( task_recv(_) -> true ; true ), task_send(Me, M), kept(task_recv(L), ( task_recv(_), free(L) ), V).\n" \
	"g(57, V) :- two(L, M), bb_put(oom_key, M), kept(bb_update(oom_key, L, new), ( \\+ bb_get(oom_key, new), free(L) ), V).\n" \
	"g(58, V) :- two(L, M), kept(memberchk(f(L), [a,f(b),f(M)]), free(L), V).\n" \
	"g(59, V) :- two(L, M), kept(catch(throw(ball(M)), ball(L), true), free(L), V).\n" \
	"g(60, V) :- length(L, 40), length(M, 40), unifiable(L, M, U), length(U, N), current_prolog_flag(answer_write_options, F), length(F, K), V = N-K.\n" \
	"g(61, V) :- two(L, M), kept(same(f(L,A,A), M, x), free(L), V).\n" \
	"same(f(M,x,A), M, A).\n" \
	"two(L, M) :- off, mk(1100, L, M), member(_, [a,b]), on.\n" \
	"mk(0, [], []) :- !.\n" \
	"mk(N, [_|L], [X|M]) :- ( N > 20 -> X = N ; X = g(_) ), N1 is N-1, mk(N1, L, M).\n" \
	"kept(G, K, V) :- catch(( G -> V = yes ; V = no ), E, true), ( var(E) -> true ; off, call(K) -> throw(E) ; V = lost ).\n" \
	"free(L) :- term_variables(L, Vs), length(Vs, N), length(L, N).\n" \
	"vars(f(L)) :- length(L, 300), fill(L).\n" \
	"fill([]).\n" \
	"fill([X|L]) :- ( X = g(Y), Y = a ; true ), !, fill(L).\n" \
	"right(I) :- g(I, V), assertz(w(I, V)).\n" \
	"t(I) :- catch(( on, g(I, V), off, w(I, W), ( V == W -> write(y) ; write(wrong) ) ), error(E, _),\n" \
	"  ( off, ( E == resource_error(memory) -> write(m) ; write(E) ) )).\n"

#define KTH_GOALS 61
#define KTH_SMALL 44		// from this goal on an allocation of any size fails

static bool each_fails(int goal)
{
	pl_allocator_stats before, after;
	pl_get_allocator_stats(&before);
	prolog *pl = pl_create();
	int saved = dup(1), tries = 0;

	if (!pl || (saved < 0) || !pl_consult_text(pl, KTH_SRC, strlen(KTH_SRC), "oom") || !freopen(TMPFILE, "w+", stdout))
		return false;

	set_dump_vars(pl, 0);
	g_least = goal >= KTH_SMALL ? 1 : 1000;

	for (bool tripped = true; tripped && (tries < 1000); tries++) {
		pl_sub_query *subq = NULL;
		char text[40];
		snprintf(text, sizeof(text), "%s(%d).", tries ? "t" : "right", goal);

		g_kth = tries;
		pl_query(pl, text, &subq, 0);
		tripped = !g_kth;
		g_kth = 0;
		g_counting = false;

		if (subq)
			pl_done(subq);
	}

	fflush(stdout);
	char out[1001];
	rewind(stdout);
	out[fread(out, 1, sizeof(out)-1, stdout)] = '\0';
	dup2(saved, 1);
	close(saved);
	clearerr(stdout);
	pl_destroy(pl);
	pl_get_allocator_stats(&after);
	const size_t len = strlen(out), leaked = after.current_bytes - before.current_bytes;

	// The last try ran out of allocations to fail

	if ((len == (size_t)tries - 1) && (strspn(out, "my") == len) && len && (out[len-1] == 'y') && !leaked)
		return true;

	fprintf(stderr, "oom: goal %d: expected y or m each time in %d, got %zu then \"%.100s\", %zu bytes leaked\n",
		goal, tries - 1, strspn(out, "my"), out + strspn(out, "my"), leaked);
	return false;
}

// A program loaded, or an instance created, with an allocation of any size failing: it works, or says it failed and then
// works when done again. Loading could end the program, or leave clauses out.

#define LOAD_SRC ":- module(oom_load, [load_check/0]).\n" \
	":- use_module(library(lists)).\n" \
	":- op(700, xfx, ===>).\n" \
	":- dynamic(seen/1).\n" \
	":- discontiguous(p/1).\n" \
	":- initialization(assertz(seen(init))).\n" \
	"term_expansion(gen(N), [q(N), q(M)]) :- M is N+1.\n" \
	"gen(1). gen(3).\n" \
	"p(1).\n" \
	"r(a ===> b, \"text\", 'an atom longer than a cell has room for').\n" \
	"p(2) :- \\+ fail, ( true -> true ; fail ).\n" \
	"ab --> [a], ab.\n" \
	"ab --> [b].\n" \
	"load_check :- findall(X, p(X), [1,2]), findall(X, q(X), [1,2,3,4]), findall(X, seen(X), [init]), phrase(ab, [a,a,b]),\n" \
	"  r(a ===> B, T, A), B == b, length(T, 4), atom_length(A, 39), append([1], [2], [1,2]).\n"

#define LOAD_TRIES 300
#define CREATE_TRIES 30

static bool load_works(prolog *pl)
{
	pl_sub_query *subq = NULL;
	const bool ok = pl_query(pl, "oom_load:load_check.", &subq, 0) && get_status(pl);

	if (subq)
		pl_done(subq);

	return ok;
}

static bool load(prolog *pl, long nth)
{
	g_seen = 0;
	g_nth = nth;
	const bool ok = pl_consult_text(pl, LOAD_SRC, strlen(LOAD_SRC), "oom_load");
	g_nth = 0;
	return ok;
}

static prolog *create(long nth)
{
	g_seen = 0;
	g_nth = nth;
	prolog *pl = pl_create();
	g_nth = 0;
	return pl;
}

static const char *load_fails(long *at)
{
	prolog *pl = create(LONG_MAX);
	const long creating = g_seen;

	if (!pl)
		return "no instance";

	set_dump_vars(pl, 0);

	if (!load(pl, LONG_MAX) || !load_works(pl))
		return "the program doesn't load";

	const long loading = g_seen;

	for (long nth = *at = 1; nth <= loading; *at = nth += loading / LOAD_TRIES + 1) {
		const bool ok = load(pl, nth);

		if (ok && !load_works(pl))
			return "loaded with no error, but not all there";

		if (!ok && (!load(pl, 0) || !load_works(pl)))
			return "couldn't be loaded after a failed load";
	}

	pl_destroy(pl);

	for (long nth = *at = 1; nth <= creating; *at = nth += creating / CREATE_TRIES + 1) {
		if ((pl = create(nth)) != NULL)
			return "an instance short of memory was given";
	}

	return NULL;
}

static bool load_survives(void)
{
	pl_allocator_stats before, after;
	pl_get_allocator_stats(&before);
	int saved = dup(1), saved_err = dup(2);

	if ((saved < 0) || (saved_err < 0) || !freopen(TMPFILE, "w+", stdout))
		return false;

	dup2(fileno(stdout), 2);		// each failure is reported, on stderr
	long at = 0;
	const char *wrong = load_fails(&at);
	fflush(stdout);
	dup2(saved, 1);
	close(saved);
	dup2(saved_err, 2);
	close(saved_err);
	clearerr(stdout);
	pl_get_allocator_stats(&after);

	if (!wrong && (after.current_bytes == before.current_bytes))
		return true;

	fprintf(stderr, "oom: loading, allocation %ld: %s, %zu bytes leaked\n", at, wrong ? wrong : "done", after.current_bytes - before.current_bytes);
	return false;
}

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

	for (int i = 1; i <= KTH_GOALS; i++) {
		if (!each_fails(i))
			return 1;
	}

	if (!load_survives())
		return 1;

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
