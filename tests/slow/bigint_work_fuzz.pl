% Self-checking fuzz for bigint arithmetic, run plain and in a sandboxed actor whose budget pays for its bigint work
% (charge_work() in query.c, mp_work in imath.c): the counting changes no result. Seeded pairs, biased to digit
% boundaries and trailing zero digits, are checked by identities: products against division, squares against
% products, gcd against both remainders, powm against repeated multiplication, and text round trips. A mismatch
% prints the seed, pair and identity.

:- initialization(main).
:- use_module(library(random)).
:- use_module(library(lists)).
:- use_module(library(actors)).

pairs(1000).

pick(X, Xs) :- length(Xs, N), random_between(1, N, I), nth1(I, Xs, X).

% A random number of at most Bits bits, 30 at a time.
bits(Bits, V) :- Bits =< 30, !, Top is (1 << Bits) - 1, random_between(0, Top, V).
bits(Bits, V) :- random_between(0, 1073741823, Lo), Bits1 is Bits - 30, bits(Bits1, Hi), V is Hi << 30 \/ Lo.

num(V) :-
	random(R),
	(	R < 0.3 ->
		pick(K, [63, 64, 65, 127, 128, 129, 2047, 2048, 2049, 4095, 4096, 8191, 8192, 16384, 30000]),
		pick(D, [-1, 0, 1, 3, -3]),
		V0 is (1 << K) + D
	;	R < 0.45 ->
		random_between(1, 4000, B), random_between(0, 40, Z),
		bits(B, V1), V0 is (V1 + 1) << (64 * Z)
	;	pick(M, [200, 3000, 12000, 40000]),
		random_between(1, M, B),
		bits(B, V1), V0 is V1 + 1
	),
	random(S),
	( S < 0.4 -> V is -V0 ; V = V0 ).

check(Seed, A, B) :-
	num(M0), M is max(abs(M0), 5),
	random_between(1, 40, X),
	E is abs(B) mod 50 + 1,
	P is A * B,
	ok(Seed, A, B, product, (P // B =:= A, P rem B =:= 0)),
	S is A^2,
	ok(Seed, A, B, square, S =:= A * A),
	ok(Seed, A, B, power, (msb(abs(A)) * X > 200000 -> true ; Y is A^X, Y =:= A^(X-1) * A)),
	Q is A // B, R is A rem B,
	ok(Seed, A, B, division, (Q * B + R =:= A, abs(R) < abs(B), (R =:= 0 ; sign(R) =:= sign(A)))),
	Mo is A mod B, D is A div B,
	ok(Seed, A, B, floor_division, (D * B + Mo =:= A, (Mo =:= 0 ; sign(Mo) =:= sign(B)))),
	G is gcd(A, B),
	ok(Seed, A, B, gcd, (G > 0, A rem G =:= 0, B rem G =:= 0, gcd(A // G, B // G) =:= 1)),
	AA is abs(A), PM is powm(AA, E, M),
	ok(Seed, A, B, powm, (powm_slow(AA, E, M, 1, PS), PS =:= PM)),
	format(atom(T), "~d", [A]), atom_number(T, A2),
	ok(Seed, A, B, text, A2 =:= A).

powm_slow(_, 0, _, R, R) :- !.
powm_slow(A, E, M, R0, R) :- R1 is R0 * A mod M, E1 is E - 1, powm_slow(A, E1, M, R1, R).

ok(_, _, _, _, G) :- call(G), !.
ok(Seed, A, B, What, _) :-
	format("mismatch: seed ~w ~w~n~d~n~d~n", [Seed, What, A, B]),
	nb_setval(bigint_mismatch, true).

run :-
	pairs(N),
	forall(between(1, N, Seed), (set_random(seed(Seed)), num(A), num(B0), (B0 =:= 0 -> B = 7 ; B = B0), check(Seed, A, B))).

main :-
	nb_setval(bigint_mismatch, false),
	run,
	actor_spawn(('$task_sandbox'(1), L is 10^15, '$task_limits'(L, 0), nb_setval(bigint_mismatch, false), run, (nb_getval(bigint_mismatch, true) -> fail ; true)), P),
	actor_monitor(P, Ref),
	actor_recv(down(Ref, _, Why)),
	nb_getval(bigint_mismatch, Bad),
	( Bad == false, Why == true -> format("bigint_work_fuzz: same~n") ; format("bigint_work_fuzz: differs (~q)~n", [Why]) ).
