% library(clpb) solving in tasks that take turns: its counters are globals of each task's own, where Scryer's file has
% them on the blackboard all share, and so gave wrong answers here. A copy of that file needs our three changes.

:- initialization(main).
:- use_module(library(clpb)).
:- dynamic(wrong/2).

work(0, B, B) :- !.
work(N, B0, B) :-
	(	catch(right(N), _, fail) -> B1 = B0
	;	B1 is B0+1
	),
	N1 is N-1, work(N1, B1, B).

% Atoms are clpb's universally quantified variables, numbered as they are met.

right(N) :-
	K is N mod 7, atomic_concat(a, K, A), atomic_concat(b, K, C),
	taut((A*C) =< A, T), T == 1,
	findall(X-Y, (sat(X+Y), sat(X =< Y), labeling([X,Y])), L), L == [0-1,1-1],
	\+ (sat(A+Z), Z = 0),
	length(Q, 5), sat(card([2], Q)),
	findall(Q, labeling(Q), Qs), length(Qs, 10).

main :-
	set_prolog_flag(task_time_slice, 50),
	forall(between(1, 4, I), task_create((work(40, 0, B), assertz(wrong(I, B))), _)),
	task_wait,
	forall(between(1, 4, I), (wrong(I, B), write(task(I)), write(' wrong: '), write(B), nl)).
