% An asserted clause gets the marks a consulted one does as it enters the database: each goal a cut follows, a body
% that starts with one, and whether it is a fact. Before, only consulted clauses had them, so a loop asserted with
% `Goal, !` kept a frame an iteration, and one starting with ! kept its clause choice.

:- use_module(library(lists)).
:- use_module(library(freeze)).
:- use_module(library(dif)).
:- initialization(main).

:- dynamic(loop/1).
:- dynamic(ff/1).
:- dynamic(d/1).
:- dynamic(e/1).
:- dynamic(h/1).
:- dynamic(k/1).
:- dynamic(z/0).
:- dynamic(w/1).
:- dynamic(f/1).
:- dynamic(p/1).
:- dynamic(t/2).

ch :- append(_, [x|_], [a,x,b,x]).
step(N) :- N1 is N-1, loop(N1).

% These run first, as max_frames is the most the run has used.

frames(Name) :- statistics(max_frames, F), ( F < 1000 -> write(Name-ok) ; write(Name-F) ), nl.

loops :-
	assertz((loop(0) :- !)), assertz((loop(N) :- ch, !, step(N))),
	loop(100000),
	frames(goal_cut),
	assertz((ff(0) :- !)), assertz((ff(N) :- !, N1 is N-1, ff(N1))), assertz(ff(_)),
	ff(100000),
	frames(first_cut).

l1(L) :- assertz((d(1) :- !)), assertz(d(2)), findall(X, d(X), L).
l2(L) :- retractall(e(_)), assertz(e(1)), assertz(e(2)), assertz(e(3)), findall(X, (e(X), !), L).
l3(L) :-
	retractall(e(_)), assertz(e(1)), assertz(e(2)),
	forall(e(X), (retract(e(X)), Y is X+10, assertz(e(Y)))),
	findall(X, e(X), L).
l4(L) :-
	retractall(e(_)), assertz(e(1)), assertz(e(2)), assertz(e(3)),
	findall(X, (e(X), retract(e(X)), !), L1), findall(X, e(X), L2), L = L1-L2.
l5(L) :-
	retractall(h(_)), assertz((h(X) :- e(X), !)),
	retractall(e(_)), assertz(e(5)), assertz(e(6)),
	findall(X, h(X), L).
l6(L) :- retractall(k(_)), assertz((k(X) :- !, X = 1)), assertz(k(2)), findall(X, (k(X) ; X = 3), L).
l7(L) :-
	retractall(e(_)), assertz(e(1)), assertz(e(2)),
	findall(X, (e(X), asserta(e(0)), !), L1), findall(X, e(X), L2), L = L1-L2.
l8(L) :-
	assertz((z :- true)), assertz((w(1) :- true)), assertz((w(2) :- e(_))),
	predicate_property(w(_), number_of_rules(R)), predicate_property(z, number_of_rules(Z)), L = R/Z.
l9(L) :-
	retractall(k(_)), assertz((k(X) :- e(X), !)), assertz(k(9)),
	retractall(e(_)), assertz(e(1)), assertz(e(2)),
	findall(X, (k(X), retract(k(_))), L).

% A hook woken by the head match still runs before the clause is committed to.

hooks :-
	assertz(f(a)), assertz(f(b)), assertz((p(a) :- !)), assertz(p(b)),
	assertz((t(freeze_fact, X) :- freeze(X, X == b), f(X), !)),
	assertz((t(dif_fact, X) :- dif(X, a), f(X), !)),
	assertz((t(freeze_first_cut, X) :- freeze(X, X == b), p(X))),
	assertz((t(dif_first_cut, X) :- dif(X, a), p(X))).

main :-
	loops,
	forall(member(T, [l1,l2,l3,l4,l5,l6,l7,l8,l9]),
		( catch((call(T, R) -> true ; R = failed), E, R = caught(E)), write(T-R), nl )),
	hooks,
	forall(member(N, [freeze_fact, dif_fact, freeze_first_cut, dif_first_cut]),
		( ( t(N, X) -> write(N-X) ; write(N-false) ), nl )).
