% ":- table (p/1, q/1) as Options" gives every spec the options, as in
% SWI. They went to ','/2, so no table was incremental and each kept its
% old answers after an assertz. The last part is SWI's #1606 program
% (with variant tables), whose answers were stale for that reason.

:- use_module(library(tabling)).
:- use_module(library(lists)).

:- initialization(main).

:- dynamic e/1 as incremental.

:- table (a/1, b/1) as incremental.
:- table (c/1, (d/1, f(_,max))) as incremental.
:- table (g/1, h/1) as shared.

a(X) :- e(X).
b(X) :- e(X).
c(X) :- e(X).
d(X) :- e(X).
f(x, N) :- e(N).
g(1).
h(1).

e(1).

:- dynamic([stance/3, premise/3, withdrawn/1], [incremental(true)]).
:- table (whole/2, says/2, stands/2, lacks/1) as incremental.

whole(Q, V) :- says(Q, V).
says(Q, V) :- stance(S, Q, V), \+ withdrawn(S), tnot(lacks(S)).
stands(Q, V) :- says(Q, V).
lacks(S) :- premise(S, Q, V), tnot(stands(Q, V)).

modes(P, Ms) :-
	findall(M, (predicate_property(P, M), memberchk(M, [tabled(_), incremental])), Ms).

main :-
	forall(member(P, [a(_), b(_), c(_), d(_), f(_,_), g(_), h(_)]),
		( modes(P, Ms), functor(P, N, _), write(N-Ms), nl )),
	Gs = [a(X), b(X), c(X), d(X), f(x,X)],
	forall(member(G, Gs), findall(X, G, _)),
	assertz(e(2)),
	forall(member(G, Gs), ( findall(X, G, L), functor(G, N, _), write(N-L), nl )),
	assertz(stance(s1, holds, true)),
	assertz(stance(s2, ends, jan)),
	assertz(premise(s2, holds, true)),
	findall(Q-V, whole(Q, V), B0), msort(B0, Before),
	write(before-Before), nl,
	assertz(withdrawn(s1)),
	findall(Q-V, whole(Q, V), A0), msort(A0, After),
	write(after-After), nl.
