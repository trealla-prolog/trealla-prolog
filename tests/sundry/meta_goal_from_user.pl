% A goal user gave a library's meta-predicate ran in the library's module: what it asserted or declared went there,
% and one built at run time could reach a private predicate of the same name. SWI and Scryer run it in user.

:- use_module(library(freeze)).
:- use_module(library(when)).
:- use_module(library(lambda)).
:- use_module(library(lists)).
:- use_module(library(aggregate)).

:- initialization(main).
:- dynamic(fact/1).

% library(freeze) has a tolist_/2 of its own

tolist_(X, Y) :- Y = mine(X).

facts(L) :- findall(X, clause(fact(X), true), L), retractall(fact(_)).

t(frozen, L) :- freeze(X, assertz(fact(X))), X = a, facts(L).
t(frozen_twice, L) :- freeze(X, assertz(fact(1-X))), freeze(X, (true, assertz(fact(2-X)))), X = a, facts(L).
t(frozen_bound, L) :- freeze(a, assertz(fact(b))), facts(L).
t(frozen_aliased, L) :- freeze(X, assertz(fact(x))), freeze(Y, assertz(fact(y))), X = Y, X = a, facts(L).
t(when, L) :- when(nonvar(X), assertz(fact(X))), X = a, facts(L).
t(lambda, L) :- maplist(\X^assertz(fact(X)), [a,b]), facts(L).
t(aggregate, L) :- aggregate_all(count, (member(X, [a,b]), assertz(fact(X))), N), facts(Fs), L = N-Fs.
t(op, P) :- freeze(X, op(700, xfx, ===>)), X = a, ( current_op(P0, xfx, ===>) -> P = P0 ; P = none ).
t(declared, R) :- freeze(X, dynamic(declared/1)), X = a, ( declared(_) -> R = full ; R = empty ).
t(private, R) :- G =.. [tolist_, (a,b), R], freeze(c, G).
t(other_module, L) :- assertz(mgu:fact(none)), freeze(X, mgu:assertz(fact(X))), X = a, findall(Y, mgu:fact(Y), L).
t(goals, Gs) :- freeze(X, foo(X)), copy_term(X, a, Gs).
t(frozen_goal, G) :- freeze(X, foo), frozen(X, freeze:freeze(_, G)).
t(own, L) :- own(assertz(fact(a)), G), call(G), facts(Fs), L = G-Fs.

% user's own, whose goal needs no module

:- meta_predicate(own(0, -)).
own(G, G).

main :-
	forall(
		member(N, [frozen, frozen_twice, frozen_bound, frozen_aliased, when, lambda, aggregate, op, declared, private, other_module, goals, frozen_goal, own]),
		( catch(t(N, R), error(E, _), R = E) -> format("~w: ~q~n", [N, R]) ; format("~w: failed~n", [N]) )
	).
