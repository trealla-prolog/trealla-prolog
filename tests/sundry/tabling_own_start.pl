% A table's wrapper calls tabling:start_tabling/2, not one the program has, and its clauses are found in the program's module.

:- module(tabling_own_start, []).
:- use_module(library(tabling), []).

:- initialization(main).

start_tabling(_, _) :- fail.

:- table path/2.
path(X, Y) :- edge(X, Y).
path(X, Y) :- path(X, Z), edge(Z, Y).

edge(1, 2).
edge(2, 1).

:- table least(_, min).
least(X, Y) :- path(X, Y).

main :-
	findall(X-Y, path(X, Y), L), sort(L, L1), writeq(L1), nl,
	findall(X-Y, least(X, Y), M), sort(M, M1), writeq(M1), nl.
