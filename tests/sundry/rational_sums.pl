% A sum of rationals was reduced by the gcd of the whole of it, twice, so 1+1/2+...+1/20000 took 8 s; now only
% the gcd of the denominators, and that of the numerator with it, are worked out, and a product cancels crosswise.

:- initialization(main).

sum(0, S, S) :- !.
sum(N, S0, S) :- S1 is S0 + 1 rdiv N, N1 is N-1, sum(N1, S1, S).

% the same sum in halves, and each term times and over something that cancels
halves(A, A, S) :- !, S is (A+1) rdiv (A*(A+1)).
halves(A, B, S) :- M is (A+B)//2, M1 is M+1, halves(A, M, X), halves(M1, B, Y), S is X+Y.

telescope(0, S, S) :- !.
telescope(N, S0, S) :- S1 is S0 - 1 rdiv (N*(N+1)), N1 is N-1, telescope(N1, S1, S).

lowest(X) :- 1 =:= gcd(numerator(X), denominator(X)), denominator(X) > 0.

t(A0, B0) :-
	A is A0, B is B0, S is A+B, D is A-B, P is A*B, Q is A rdiv B,
	( forall(member(X, [S, D, P, Q]), lowest(X)), A =:= S-B, B =:= A-D, A =:= Q*B, B =:= P rdiv A -> true ; write(wrong), nl ),
	writeq([S, D, P, Q]), nl.

main :-
	sum(20000, 0, X), halves(1, 20000, Y), ( X == Y, lowest(X) -> writeq(same) ; writeq(differ) ), nl,
	telescope(5000, 1, Z), writeq(Z), nl,
	t(1 rdiv 6, 1 rdiv 10), t(1 rdiv 6, -1 rdiv 3), t(5 rdiv 6, 1 rdiv 6), t(-3 rdiv 4, -3 rdiv 4), t(7, 2 rdiv 7), t(-2 rdiv 9, 3),
	t(2^64 rdiv 3, 9 rdiv 2^63), t(1 rdiv 2^64, 1 rdiv 2^65), t(2^70, 1 rdiv 2^70), t(10^20 rdiv 7, -10^21 rdiv 49), t(3^50 rdiv 2^80, 2^81 rdiv 3^49),
	t(6, 4), t(-(2^64), 6), t(6, -(2^64)), t(2^64, -(2^66)),
	U is 0 rdiv -5, V is (1 rdiv 3) * 0, W is 0 rdiv (-2 rdiv 3), writeq([U, V, W]), nl,
	catch(_ is (1 rdiv 3) rdiv 0, error(E, _), ( writeq(E), nl )).
