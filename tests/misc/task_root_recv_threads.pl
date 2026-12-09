% A thread's own goal blocked in task_recv/2 sleeps on its scheduler's wake pipe, so a send from another thread is seen at once: it napped 5 ms at a time.

:- initialization(main).

report(Name, Got, Expect) :-
	(	Got == Expect
	->	format("~w: ok~n", [Name])
	;	format("~w: FAILED got ~q wanted ~q~n", [Name,Got,Expect])
	).

echo :- task_recv(M, []), ( M == stop -> true ; M = m(From, X), task_send(From, r(X)), echo ).

% 100 round trips took about 0.7 s; they take about 1 ms now.
round_trips :-
	task_self(Me),
	thread_create((task_self(T), task_send(Me, pid(T)), echo), Th, []),
	task_recv(pid(T), [timeout(5)]),
	get_time(T0),
	forall(between(1, 100, I), (task_send(T, m(Me, I)), task_recv(r(I), [timeout(5)]))),
	get_time(T1),
	task_send(T, stop),
	thread_join(Th, S),
	D is T1 - T0, ( D < 0.3 -> R = fast ; R = slow(D) ),
	report(round_trips, R-S, fast-true).

% A created thread's receive runs its own tasks too.
thread_root_runs_its_tasks :-
	task_self(Me),
	thread_create((task_self(T), task_create(task_send(T, hi), _), task_recv(M, [timeout(5)]), task_send(Me, got(M))), Th, []),
	( task_recv(got(M), [timeout(5)]) -> true ; M = timeout ),
	thread_join(Th, _),
	report(thread_root_runs_its_tasks, M, hi).

% A thread's goal that never called task_self/1 gets an id at its first send, which from(F) hands to the receiver.
answer_unregistered_thread :-
	task_self(Me),
	thread_create((task_send(Me, ping), task_recv(R, [timeout(5)]), task_send(Me, thread_got(R))), Th, []),
	task_recv(ping, [from(F), timeout(5)]),
	task_send(F, pong),
	( task_recv(thread_got(R), [timeout(5)]) -> true ; R = timeout ),
	thread_join(Th, _),
	report(answer_unregistered_thread, R, pong).

main :-
	round_trips,
	thread_root_runs_its_tasks,
	answer_unregistered_thread.
