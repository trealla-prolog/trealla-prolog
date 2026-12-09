% A query that ends with tasks still queued takes them off the scheduler's queues, each in constant time: it was a walk of the ready list per task.

:- initialization(main).
:- dynamic(ran/1).

% Sleepers park on the timer heap and the rest wait unrun on the ready list when the end-waiter lets the directive end.
:- forall(between(1, 50, _), task_create(sleep(60), _)),
	task_create(task_end_wait, _),
	forall(between(1, 2000, I), task_create(assertz(ran(I)), _)),
	task_wait.

% Each parent makes a spinner and then spins, so parents and spinners alternate on the ready list: taking the parents off leaves gaps to bridge.
spinner :- forall(between(1, 100000, _), task_yield).
parent :- task_create(spinner, _), spinner.
ender :- task_yield, task_end_wait.

:- forall(between(1, 100, _), task_create(parent, _)), task_create(ender, _), task_wait.

report(Name, Got, Expect) :-
	(	Got == Expect
	->	format("~w: ok~n", [Name])
	;	format("~w: FAILED got ~q wanted ~q~n", [Name,Got,Expect])
	).

main :-
	findall(I, ran(I), Ran), length(Ran, N), report(unrun_released, N, 0),
	task_create(assertz(ran(a)), _), task_create(assertz(ran(b)), _), task_wait,
	findall(X, ran(X), L), msort(L, L1), report(queues_after, L1, [a,b]).
