:- module(facts, [fact/1, fixed/1, ruled/2, empty/1, reset/0, facts/1, fixeds/1, ruleds/1]).

:- dynamic(fact/1).
:- dynamic(ruled/2).
:- dynamic(empty/1).

fixed(1).
fixed(2).

reset :-
	retractall(fact(_)), assertz(fact(1)), assertz(fact(2)), assertz(fact(3)),
	retractall(ruled(_,_)), assertz((ruled(X,Y) :- Y = X)), assertz(ruled(9,9)).

facts(L) :- findall(X, fact(X), L).
fixeds(L) :- findall(X, fixed(X), L).
ruleds(N) :- findall(x, clause(ruled(_,_), _), L), length(L, N).
