% Products, squares and powers of large integers, checked by identities.
%
%   Past 800 digits (of 64 bits, or 32) imath multiplies by transforms modulo three
%   primes, and a value twice as long as the other or more goes a piece at a time. The
%   sizes here, in bits, fall on both sides of each at both widths. All-ones values have
%   the largest coefficients there are.

:- initialization(main).
:- use_module(library(lists)).

sizes([1000, 4100, 25599, 25601, 32768, 51199, 51201, 65536, 65600, 140001, 300000]).

prime(1000000007).
prime(P) :- P is 2^127 - 1.

% Reproducible values of about N bits: mixed, all ones, one bit, and with long runs of zeros
val(N, mixed, X) :- E is N * 1000 // 1585, X is 3^E.
val(N, ones, X) :- X is -((1 << N) - 1).
val(N, bit, X) :- X is 1 << N.
val(N, runs, X) :- M is N // 5, X is (((7^40 << M) + 1) << (3 * M)) + 5^30.

same(What, G) :- ( call(G) -> true ; format("wrong: ~q~n", [What]) ).

product(NA, KA, NB, KB) :-
	val(NA, KA, A), val(NB, KB, B), X is A * B,
	forall(prime(P), same(product(NA, KA, NB, KB), X mod P =:= (A mod P) * (B mod P) mod P)),
	same(top(NA, KA, NB, KB), abs(msb(abs(X)) - msb(abs(A)) - msb(abs(B))) =< 1),
	same(commutes(NA, KA, NB, KB), X =:= B * A),
	same(shares(NA, KA, NB, KB), X + A =:= A * (B + 1)).

square(N) :-
	forall(member(K, [mixed, ones, bit, runs]), (val(N, K, A), X is A * A, B is A + 1, same(square(N, K), X + A =:= A * B))),
	same(ones(N), ((1 << N) - 1)^2 =:= (1 << (2 * N)) - (1 << (N + 1)) + 1).

power(B, E) :-
	X is B^E,
	forall(prime(P), (M is powm(B mod P, E, P), same(power(E), X mod P =:= M))),
	same(step(E), X * B =:= B^(E + 1)),
	same(sign(E), sign(X) =:= sign(B)^(E mod 2)).

main :-
	sizes(Ns),
	forall((member(NA, Ns), member(NB, Ns)), product(NA, mixed, NB, runs)),
	forall((member(NA, Ns), member(KA-KB, [ones-ones, bit-mixed, runs-ones])), product(NA, KA, 51201, KB)),
	forall(member(N, [65536, 65568, 65600]), product(65536, ones, N, ones)),	% one digit past a power of 2
	forall(member(N, Ns), square(N)),
	forall(member(B, [2, 3, 6, 10, -1, -2, -3, -12, 1 << 63, -(1 << 63), 3 << 70, 10^40, -(6^500), 7^5000]),
		( V is B, forall(member(E, [1, 2, 3, 7, 64, 101]), power(V, E)) )),
	forall(member(B-E, [3-300001, -10-200000, 1024-70001, (10^19)-5003, -(7^90)-1023]), (V is B, power(V, E))),
	same(shift, (1 << 100)^1000 =:= 1 << 100000),
	write(done), nl.
