% retractall/1 of an imported predicate did nothing, and said nothing: it found the import had no clauses of its own.
% It clears the original's, as retract/1 did, and a static one is refused. What a module declares itself, or user
% imports and it doesn't, still isn't taken for the original.

:- initialization(main).
:- use_module('import_db/facts').
:- use_module('import_db/facts', [fact/1 as renamed]).
:- use_module('import_db/clears').
:- use_module('import_db/importer').
:- use_module('import_db/declares').
:- use_module('import_db/declares_first').
:- use_module(library(dif)).
:- dynamic(own/1).

try(G, Left) :-
	reset,
	\+ \+ ( numbervars(G, 0, _), print(G) ),
	\+ \+ ( catch(( G -> R = yes ; R = no ), error(R, _), true), format(": ~q", [R]) ),
	call(Left, L), format(", ~q left~n", [L]).

but_two(G, X) :- dif(X, 2), retractall(G).

owns(L) :- findall(X, own(X), L).

main :-
	try(retractall(fact(2)), facts),
	try(retractall(fact(_)), facts),
	try(retractall(fact(4)), facts),
	try(retractall(user:fact(2)), facts),
	try(retractall(facts:fact(2)), facts),
	try(retractall(renamed(2)), facts),
	try(but_two(fact(X), X), facts),
	try(but_two(user:fact(Y), Y), facts),
	try(( fact(_), retractall(fact(_)) ), facts),
	try(retractall(ruled(_, _)), ruleds),
	try(retractall(empty(_)), facts),
	try(retractall(fixed(1)), fixeds),
	try(retractall(fixed(3)), fixeds),
	try(importer_clears(2), facts),
	try(clears(fact(2)), facts),
	try(clears(fixed(1)), fixeds),
	try(declares_clears, facts),
	try(declares_clears, ruleds),
	try(declares_first_clears, facts),
	assertz(own(1)), assertz(own(2)),
	try(clears(own(1)), owns).
