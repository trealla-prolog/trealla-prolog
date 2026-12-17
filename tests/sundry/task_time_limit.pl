% call_with_time_limit/2 and tasks: a limit is raised in the task or query
% that set it, not in whichever runs when it is due. A task waiting with one
% set wakes to take it, and a thread that ended inside one leaves no timer for
% the next thread given its struct.

:- initialization(main).

report(Name, Got, Expect) :-
	(	Got == Expect
	->	format("~w: ok~n", [Name])
	;	format("~w: FAILED got ~q wanted ~q~n", [Name,Got,Expect])
	).

spin(S) :- get_time(T0), spin_(T0, S).
spin_(T0, S) :- get_time(T), (T - T0 > S -> true ; spin_(T0, S)).

timed(Goal, R) :-
	catch((Goal, R = done), error(time_limit_exceeded(_,_),_), R = timed_out).

limited(Key) :- timed(call_with_time_limit(0.1, task_recv(_, [])), R), bb_put(Key, R).
spinner(Key) :- timed(spin(0.3), R), bb_put(Key, R).

% The first task's limit is due while the second has the thread.

own_task :-
	task_create(limited(a), _),
	task_create(spinner(b), _),
	task_wait,
	bb_get(a, A),
	bb_get(b, B),
	report(own_task, A-B, timed_out-done).

% The query's limit is due while a task it waits for has the thread.

own_query :-
	task_create(spinner(c), _),
	timed(call_with_time_limit(0.1, task_wait), R),
	task_wait,
	bb_get(c, C),
	report(own_query, R-C, timed_out-done).

% Woken when the limit is due, not when the sleep would end.

sleeper(Key) :-
	get_time(T0),
	timed(call_with_time_limit(0.1, sleep(5)), R),
	get_time(T1),
	(T1 - T0 < 2.5 -> W = early ; W = late),
	bb_put(Key, R-W).

woken :-
	task_create(sleeper(d), _),
	task_wait,
	bb_get(d, D),
	report(woken, D, timed_out-early).

exits :- call_with_time_limit(0.1, thread_exit(bye)).

spins :- timed(spin(0.2), R), R == done.

reused :-
	(	current_prolog_flag(threads, true)
	->	forall(between(1, 3, _), (thread_create(exits, T, []), thread_join(T, _))),
		findall(S, (between(1, 3, _), thread_create(spins, T, []), thread_join(T, S)), Ss)
	;	Ss = [true,true,true]
	),
	report(reused, Ss, [true,true,true]).

main :-
	own_task,
	own_query,
	woken,
	reused.
