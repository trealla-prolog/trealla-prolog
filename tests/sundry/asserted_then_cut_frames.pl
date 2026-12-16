% A cut in an if-then-else's then-branch of an asserted clause, run off the heap as an uncompiled body is, could not
% move its frame down over the caller's: an asserted loop kept a frame a turn. The move waits for the branch to end.

:- initialization(main).
:- use_module(library(lists)).

:- dynamic(l1/1).
:- dynamic(l2/1).
:- dynamic(l3/2).
:- dynamic(l4/3).
:- dynamic(l5/2).
:- dynamic(l6/1).
:- dynamic(l8/2).
:- dynamic(l9/1).
:- dynamic(q9/1).

setup :-
	assertz((l1(N) :- ( N > 0 -> ! ; fail ), N1 is N-1, l1(N1))), assertz(l1(_)),
	assertz((l2(N) :- ( N > 0, ! ; fail ), N1 is N-1, l2(N1))), assertz(l2(_)),
	assertz((l3(N, R) :- ( N > 0 -> !, T = f(N) ; fail ), N1 is N-1, l3(N1, T0), R = [T|T0])), assertz(l3(_, [])),
	assertz((l4(N, A, R) :- ( N > 0 -> ( N > 1 -> ! ; ! ) ; fail ), N1 is N-1, l4(N1, [g(N)|A], R))),
	assertz(l4(_, A, A)),
	assertz((l5(N, R) :- ( N > 0 -> !, member(R, [a, b]) ; fail ))), assertz(l5(_, z)),
	assertz((l6(N) :- ( N > 0 -> !, catch(N1 is N-1, _, fail) ; fail ), l6(N1))), assertz(l6(_)),
	assertz((l8(N, S) :- ( N > 0 -> !, S0 is N*2, N1 is N-1, l8(N1, S1), S is S0+S1 ; S = 0 ))),
	assertz((l9(N) :- ( N > 0 -> !, q9(N) ; fail ), N1 is N-1, l9(N1))), assertz(l9(_)),
	assertz((q9(N) :- ( N > 5 -> true ; true ))).

check(Name, Goal) :-
	(	call(Goal) -> R = right ; R = wrong ),
	statistics(max_frames, F),
	write(Name), write(': '), write(R),
	(	F < 1000 -> true ; write(' '), write(frames(F)) ), nl.

main :-
	setup,
	check(non_tail, (l3(300, R3), length(R3, 300), R3 = [f(300)|_], last(R3, f(1)))),
	check(non_tail_sum, (l8(300, S8), S8 =:= 300*301)),
	check(then_cut, l1(20000)),
	check(disjunct_cut, l2(20000)),
	check(term_after_cut, (l4(20000, [], A4), length(A4, 20000), A4 = [g(1)|_], last(A4, g(20000)))),
	check(choices_after_cut, findall(N-R, (member(N, [0, 1, 2]), l5(N, R)), [0-z, 1-a, 1-b, 2-a, 2-b])),
	check(catch_after_cut, l6(20000)),
	check(uncompiled_callee, l9(20000)),
	check(fails_back, \+ (l1(5), fail)).
