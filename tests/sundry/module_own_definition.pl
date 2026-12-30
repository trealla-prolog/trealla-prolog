% Outside user, what a module defined or declared itself lost to an import of that name, and nothing was said: its own
% clauses were never run. They take the import's place, as in SWI-Prolog, whichever comes first.

:- initialization(main).
:- use_module('module_own_definition/after').
:- use_module('module_own_definition/before').
:- use_module('module_own_definition/declared').
:- use_module('module_own_definition/declared_first').
:- use_module('module_own_definition/meta').
:- use_module('module_own_definition/again').
:- use_module('module_own_definition/renames').
:- use_module('module_own_definition/outside').
:- use_module('module_own_definition/runtime').
:- use_module('module_own_definition/exports', [s/1 as exports_s, d/1 as exports_d]).

outside:s(given).

% user's own, before what it imports

s(user).
:- dynamic(d/1).
:- use_module('module_own_definition/lib').
:- use_module(library(lists)).
:- meta_predicate(exclude(1, ?, ?)).
exclude(G, _, G).

user(L) :- findall(X, s(X), L).
user(L) :- findall(X, d(X), L).
user(X) :- exclude(foo, [], X).

show(N) :-
	write(N), write(:), G =.. [N,X],
	forall(catch(G, error(E,_), X = E), ( write(' '), writeq(X) )), nl.

main :-
	forall(member(N, [after,before,declared,declared_first,meta,again,renames,outside,exports_s,exports_d,runtime,user]), show(N)).
