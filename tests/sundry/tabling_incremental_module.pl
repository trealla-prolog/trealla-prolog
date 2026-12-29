% An incremental table in a module file is made again when what it is over changes. incremental/1 there marked user's
% predicate of that name, and the table read the old answers.

:- use_module(library(tabling)).
:- use_module('tabling_modules/inc').
:- initialization(main).

show :- findall(X, tm_inc:r(X), L), findall(X, tm_inc:s(a, X), L2), writeq(L-L2), nl.

main :-
	show, assertz(tm_inc:e(3)), show, change, show, retract(tm_inc:e(1)), show,
	findall(P, ( member(P, [tabled(incremental),incremental]), member(H, [r(_),e(_)]), predicate_property(tm_inc:H, P) ), Ps), writeq(Ps), nl.
