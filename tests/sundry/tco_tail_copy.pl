% A tail call passing a term built in the caller's clause, or a variable of the caller's, was refused its frame: the
% frame it would reuse held what the call referred to. A loop of them now copies that out and reuses the frame.

:- initialization(main).

acc(0, A, A) :- !.
acc(N, A, R) :- N1 is N-1, acc(N1, [N|A], R).

dl(0, L, L) :- !.
dl(N, [N|L0], L) :- N1 is N-1, dl(N1, L0, L).

pair(0, P, P) :- !.
pair(N, P, R) :- N1 is N-1, pair(N1, f(N, X, P, X), R).

unb(0, T, T) :- !.
unb(N, _, R) :- N1 is N-1, unb(N1, g(Y, Y), R).

check(Name, Goal, Check) :-
	call(Goal),
	statistics(max_frames, F),
	write(Name), write(': '),
	(	call(Check) -> write(right) ; write(wrong) ),
	(	F < 1000 -> write(' ok') ; write(' '), write(frames(F)) ), nl.

main :-
	check(acc, acc(100000, [], R1), (length(R1, 100000), R1 = [1,2,3|_])),
	check(dl, dl(100000, L2, []), (length(L2, 100000), L2 = [100000,99999|_])),
	check(pair, pair(1000, end, R3), (R3 = f(1, X, f(2, Y, _, Y), X), var(X), X \== Y)),
	check(unb, unb(100000, x, R4), (R4 = g(A, B), A == B, var(A))).
