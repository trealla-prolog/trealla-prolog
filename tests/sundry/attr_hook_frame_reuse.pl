% A clause binding its own attributed variable kept its frame when the hooks copied out a goal naming it, so a dif/2
% loop held a frame a turn. The variable is unbound in a global slot while its hooks run, and the frame is reused.

:- initialization(main).
:- use_module(library(dif)).
:- use_module(library(freeze)).
:- use_module(library(when)).
:- use_module(library(atts)).
:- use_module(library(lists)).

:- attribute seen/1.

verify_attributes(Var, Value, Goals) :-
	(	get_atts(Var, +seen(K)) -> Goals = [chk(K, Var, Value)]
	;	Goals = []
	).

chk(K, Var, Value) :- Var == Value, K \== no.

ld(0) :- !.
ld(N) :- dif(X, a), X = b, N1 is N-1, ld(N1).

lw(0) :- !.
lw(N) :- when(nonvar(X), true), X = b, N1 is N-1, lw(N1).

lf(0) :- !.
lf(N) :- freeze(X, X == b), X = b, N1 is N-1, lf(N1).

lh(0) :- !.
lh(N) :- put_atts(X, +seen(N)), X = f(N), N1 is N-1, lh(N1).

lr(0) :- !.
lr(N) :- dif(X, a), \+ X = a, X = b, N1 is N-1, lr(N1).

check(Name, Goal) :-
	(	call(Goal) -> R = right ; R = wrong ),
	statistics(max_frames, F),
	write(Name), write(': '), write(R),
	(	F < 1000 -> true ; write(' '), write(frames(F)) ), nl.

escaped(T) :- dif(X, a), T = f(X), X = b.
kept(T) :- dif(X, a), T = f(X), \+ X = a.
nested(Y) :- dif(X, a), freeze(X, Y = X), dif(Y, c), X = b.

main :-
	check(dif_loop, ld(20000)),
	check(when_loop, lw(20000)),
	check(freeze_loop, lf(20000)),
	check(hook_goal_loop, lh(20000)),
	check(refused_then_bound_loop, lr(20000)),
	check(escaped_bound, (escaped(T1), T1 == f(b))),
	check(kept_unbound, (kept(f(X2)), var(X2), \+ X2 = a, copy_term(X2, C2, [G2]), G2 == dif:dif(C2, a))),
	check(nested_hooks, (nested(Y3), Y3 == b)),
	check(refused_restores, (dif(X4, a), \+ X4 = a, var(X4), X4 = c)),
	check(hook_choices, findall(X5, (dif(X5, a), member(X5, [a, b, c])), [b, c])),
	check(when_choices, findall(Y6, (when(nonvar(X6), member(Y6, [1, 2])), X6 = x), [1, 2])),
	check(after_refusal_choice, findall(X7, (dif(X7, b), (X7 = b ; X7 = c)), [c])),
	check(same_variable, (dif(X8, a), Y8 = X8, X8 = b, Y8 == b)),
	check(var_var, (dif(X9, a), freeze(Y9, true), X9 = Y9, \+ Y9 = a, Y9 = b)).
