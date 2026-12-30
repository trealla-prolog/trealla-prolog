% The clauses of a tabled predicate are its worker's and those of a thread-local one are the thread's own, which
% retract/1, retractall/1 and clause/2 missed once it was imported. retract((memo(_) :- _)) took the wrapper of the
% table, which had no answers from then on, and clause/2 showed it.

:- initialization(main).
:- use_module('import_db/tabled').
:- use_module('import_db/tabled', [memo/1 as memo_as]).
:- use_module('import_db/local').
:- use_module('import_db/local', [loc/1 as loc_as]).
:- use_module('import_db/clears').
:- use_module(library(dif)).

try(G, Left) :-
	memo_reset, loc_reset,
	\+ \+ ( numbervars(G, 0, _), print(G) ),
	\+ \+ ( catch(( G -> R = yes ; R = no ), error(R, _), true), format(": ~q", [R]) ),
	call(Left, L), format(", ~q left~n", [L]).

but_two(G, X) :- dif(X, 2), retractall(G).

shown(H) :-
	findall(H-B, clause(H, B), L), findall(H-B, clause(H, B, _), L2), format("~q~n~q~n", [L, L2]).

both(G, X, Left) :-
	X = 2,
	try(retract(G), Left), try(retract((G :- _)), Left), try(retract((G :- true)), Left), try(retract(user:G), Left),
	try(retractall(G), Left), try(retractall(user:G), Left).

main :-
	both(memo(X1), X1, memos), both(memo_as(X2), X2, memos),
	both(loc(X3), X3, locs), both(loc_as(X4), X4, locs),
	try(retractall(memo(_)), memos), try(retractall(loc(_)), locs),
	try(but_two(memo(X5), X5), memos), try(but_two(loc(X6), X6), locs),
	try(clears(memo(2)), memos), try(clears(loc(2)), locs),
	memo_reset, loc_reset,
	shown(memo(_)), shown(memo_as(_)), shown(clears:memo(_)), shown(loc(_)), shown(loc_as(_)).
