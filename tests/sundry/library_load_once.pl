% library(iso_ext) and library(builtins) have no module of their own and
% load into user at startup: loading either again appended every clause a
% second time, which tests/slow/test0360 felt once stale uniqueness marks
% stopped hiding the copies.

:- use_module(library(iso_ext)).
:- use_module(library(builtins)).

:- initialization(main).

main :-
	findall(X, succ(1, X), L1), write(L1), nl,
	findall(x, phrase([a], [a]), L2), write(L2), nl,
	findall(T, read_from_chars("a.", T), L3), write(L3), nl,
	predicate_property(succ(_,_), number_of_clauses(N)), write(N), nl.
