% A loop binding the variable it made last step to a term holding a new one moves each to the global store. Below a
% choicepoint every such binding was trailed, though the choicepoint's backtracking discards those slots anyway.

:- initialization(main).

q(_).

chain(0, T, T) :- !.
chain(N, [X|T0], T) :- q(Y), X = s(Y), N1 is N-1, chain(N1, [Y|T0], T).

pick(0, T, T) :- !.
pick(N, [X|T0], T) :- q(Y), member(C, [a,b]), X = s(C, Y), N1 is N-1, pick(N1, [Y|T0], T).

depth(T, N) :- depth(T, 0, N).
depth(T, N0, N) :- ( var(T) -> N = N0 ; T = s(T1), N1 is N0+1, depth(T1, N1, N) ).

check(Name, Goal) :-
	(	call(Goal) -> R = right ; R = wrong ),
	statistics(max_trails, T),
	statistics(max_frames, F),
	write(Name), write(': '), write(R),
	(	T < 1000 -> true ; write(' '), write(trails(T)) ),
	(	F < 1000 -> true ; write(' '), write(frames(F)) ), nl.

main :-
	check(chain, (chain(100000, [A], [Z]), depth(A, 100000), var(Z))),
	check(chain_choice, ((chain(100000, [B], _), fail ; true), var(B))),
	check(chain_retry, (member(_, [1,2]), chain(100000, [C], [_]), depth(C, 100000))),
	findall(D, pick(3, [D], _), Ds),
	length(Ds, Len), write(Len), nl,
	Ds = [D1, D2|_], last(Ds, D8),
	\+ \+ ( numbervars(Ds, 0, _), write(D1), nl, write(D2), nl, write(D8), nl ).
