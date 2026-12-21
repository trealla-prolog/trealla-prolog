% A tabled answer is rebuilt from its path in the answer trie, and that recursed a C frame per cell: a list of 200000
% elements overflowed the C stack (a segfault).

:- use_module(library(tabling)).
:- use_module(library(lists)).
:- initialization(main).
:- table big/2.

big(N, L) :- numlist(1, N, L).

main :-
	big(200000, L), length(L, Len), last(L, X), writeq(Len-X), nl,
	big(200000, L2), length(L2, Len2), writeq(Len2), nl,
	big(3, L3), writeq(L3), nl.
