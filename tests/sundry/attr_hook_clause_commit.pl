% A head match that bound an attributed variable committed to its clause before the hook ran, when the clause starts
% with ! or is a fact matched by a goal just before a !. A failing hook then left no clause to try.

:- use_module(library(freeze)).
:- use_module(library(dif)).
:- use_module(library(when)).
:- initialization(main).

f(a).
f(b).

p(a) :- !.
p(b).

g(a).
g(b).
g(c).

t(freeze_fact, X) :- freeze(X, X == b), f(X), !.
t(dif_fact, X) :- dif(X, a), f(X), !.
t(when_fact, X) :- when(nonvar(X), X == b), f(X), !.
t(freeze_first_cut, X) :- freeze(X, X == b), p(X).
t(dif_first_cut, X) :- dif(X, a), p(X).
t(freeze_once, X) :- freeze(X, X == b), once(f(X)).
t(skip_two, X) :- freeze(X, X == c), g(X), !.
t(cut_after_hook, X) :- freeze(X, X \== a), g(X), !.
t(none_left, X) :- freeze(X, X == z), f(X), !.
t(hook_ok_first_cut, X) :- freeze(X, true), p(X).

all(dif_all, L) :- findall(X, (dif(X, b), g(X)), L).
all(first_cut_all, L) :- findall(X, (freeze(X, true), p(X)), L).
all(fact_cut_all, L) :- findall(X, (freeze(X, X \== a), g(X), !), L).

main :-
	forall(
		member(Name, [freeze_fact, dif_fact, when_fact, freeze_first_cut, dif_first_cut, freeze_once,
			skip_two, cut_after_hook, none_left, hook_ok_first_cut]),
		( ( t(Name, X) -> writeq(Name-X) ; writeq(Name-false) ), nl )),
	forall(
		member(Name, [dif_all, first_cut_all, fact_cut_all]),
		( all(Name, L), writeq(Name-L), nl )).
