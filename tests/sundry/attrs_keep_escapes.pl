% One attributed variable kept every frame for the rest of the query. Now only an attributed variable stays in its
% frame: an escape copies the rest of a term, and a tail call over the current frame's own one is not made.

:- initialization(main).
:- use_module(library(dif)).
:- use_module(library(freeze)).
:- use_module(library(clpz)).
:- use_module(library(lists)).

acc(0, A, A) :- !.
acc(N, A, R) :- N1 is N-1, acc(N1, [N|A], R).

younger_dif(X) :- dif(Y, a), X = g(Y, h(Y)).
younger_plain(X) :- X = g(Y, Y).

lp(0, X, X) :- !.
lp(N, A, R) :- dif(V, N), N1 is N-1, lp(N1, [V|A], R).

lf(0, L, L) :- !.
lf(N, A, R) :- freeze(V, V > 0), N1 is N-1, lf(N1, [V|A], R).

check(Name, Goal) :-
	(	call(Goal) -> R = right ; R = wrong ),
	statistics(max_frames, F),
	write(Name), write(': '), write(R),
	(	F < 1000 -> true ; write(' '), write(frames(F)) ), nl.

main :-
	check(after_dif, (dif(X1, Y1), X1 = 1, acc(100000, [], R1), length(R1, 100000), \+ Y1 = 1)),
	check(after_freeze, (freeze(V2, true), acc(100000, [], _), V2 = 1)),
	check(after_clpz, (X3 #> 3, acc(100000, [], _), X3 #< 5, X3 == 4)),
	check(escape_keeps_attributed, (younger_dif(T4), T4 = g(Y4, h(Z4)), Z4 == Y4, \+ Y4 = a, Y4 = b)),
	check(moved_then_attributed, (younger_plain(T5), T5 = g(Y5, Z5), dif(Y5, a), \+ Z5 = a)),
	check(tail_over_attributed, (lp(500, [], R6), nth1(1, R6, V61), \+ V61 = 1, nth1(250, R6, V6), \+ V6 = 250, V6 = 7)),
	check(freeze_after_return, (lf(300, [], R7), maplist(=(1), R7), \+ (lf(10, [], R8), nth1(5, R8, 0)))).
