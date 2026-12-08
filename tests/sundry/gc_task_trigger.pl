% A task collects at its own share of the trigger, as a thread can run hundreds and each would otherwise keep a million
% cells of garbage before its first collection. A loop receiving messages, or reading a global variable, keeps flat:
% the copies go on the heap, not into blocks that only backtracking frees. What its last collection left stays small.

:- initialization(main).
:- dynamic(seen/1).

echo(0, S, S) :- !.
echo(N, S0, S) :-
	task_self(Me),
	task_send(Me, m(N, [a,b,c])),
	task_recv(m(_, L)),
	length(L, Len),
	S1 is S0+Len,
	N1 is N-1,
	echo(N1, S1, S).

% The callee's list escapes to the caller's variable, so goes to the global heap: about 200,000 cells in all.

step(L) :- length(L, 50).

escapes(0) :- !.
escapes(N) :- step(L), L = [_|_], N1 is N-1, escapes(N1).

reads(0, S, S) :- !.
reads(N, S0, S) :- nb_getval(gc_task_k, f(X)), S1 is S0+X, N1 is N-1, reads(N1, S1, S).

worker :-
	echo(20000, 0, S),
	escapes(4000),
	statistics(garbage_collection, [C, _, _, Left]),
	assertz(seen(S-C-Left)).

main :-
	task_create(worker, _),
	task_wait,
	seen(S-C-Left),
	( S =:= 60000 -> R1 = right ; R1 = wrong ),
	write(echo_sum: R1), nl,
	( C > 0 -> R2 = right ; R2 = wrong ),
	write(task_collected: R2), nl,
	( Left < 100000 -> R4 = right ; R4 = wrong ),
	write(task_left_small: R4), nl,
	nb_setval(gc_task_k, f(2)),
	reads(20000, 0, T),
	( T =:= 40000 -> R3 = right ; R3 = wrong ),
	write(reads_sum: R3), nl.
