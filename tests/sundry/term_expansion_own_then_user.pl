% A module's own term_expansion/2 is followed by user's on what it made, as in SWI-Prolog. It was instead of it, so a
% module with one had none of library(tabling)'s, which is user's: :- table was an unknown directive.

:- use_module(library(tabling)).
:- use_module('tabling_modules/own', []).
:- initialization(main).

main :-
	findall(X, tm_own:three(X), L), writeq(L), nl,
	findall(X-Y, tm_own:pair(X, Y), L2), writeq(L2), nl,
	findall(X, tm_own:reach(X), L3), writeq(L3), nl,
	findall(X, tm_own:one(X), L4), writeq(L4), nl.
