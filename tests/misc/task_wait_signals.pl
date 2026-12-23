% thread_cancel/1 and thread_signal/2 reach a thread in task_wait/0, as they do one in task_recv/2: a cancel was only
% taken once its tasks had ended, or was taken by a busy task, and the thread never ended.
% The same lines come out where there are no threads.

:- initialization(main).

main :-
	(	current_prolog_flag(threads, true) -> run
	;	forall(expected(L), ( write(L), nl ))
	).

expected(L) :- waits(W, _), atom_concat('cancelled, ', W, L0), atom_concat(L0, ': [cleanup,at_exit] in time', L).
expected('signal: [ran,waited] in time').
expected('two signals: [ran,ran,waited] in time').
expected('signal that throws: [caught(stop)] in time').
expected('signal held by sig_atomic/1: [waited,ran] in time').

waits('a task asleep', ( task_call(sleep(20)), task_wait )).
waits('a busy task', ( task_call(( repeat, fail )), task_wait )).
waits('a busy task and one asleep', ( task_call(( repeat, fail )), task_call(sleep(20)), task_wait )).
waits('a task that yields', ( task_call(( repeat, task_yield, fail )), task_wait )).
waits('a task that waits for its own', ( task_call(( task_call(sleep(20)), task_wait )), task_wait )).
waits('a task in task_recv/1', ( task_call(task_recv(_, [timeout(20)])), task_wait )).

run :-
	thread_self(Me),
	forall(waits(W, G), (
		thread_create(setup_call_cleanup(true, G, tell(Me, cleanup)), T, [at_exit(( tell(Me, at_exit), tell(Me, end) ))]),
		sleep(0.3),
		thread_cancel(T),
		report(['cancelled, ', W], 5)
	)),
	Wait = ( task_call(sleep(1)), task_wait, tell(Me, waited) ),
	signals(signal, Wait, [tell(Me, ran)], Me),
	signals('two signals', Wait, [tell(Me, ran), tell(Me, ran)], Me),
	signals('signal that throws', catch(( task_call(sleep(20)), task_wait ), B, tell(Me, caught(B))), [throw(stop)], Me),
	signals('signal held by sig_atomic/1', sig_atomic(Wait), [tell(Me, ran)], Me).

tell(To, X) :- thread_send_message(To, X).

signals(What, G, Signals, Me) :-
	thread_create(( G, true ), T, [at_exit(tell(Me, end))]),
	sleep(0.3),
	forall(member(S, Signals), thread_signal(T, S)),
	report([What], 5),
	thread_join(T, _).

% What the thread said before its end, and whether that came soon

report(What, Limit) :-
	thread_self(Me), get_time(T0), said(Me, Limit, Said, How), get_time(T1),
	forall(member(W, What), write(W)), write(': '), write(Said),
	(	How == ended, T1-T0 < Limit -> write(' in time') ; write(' TOO LATE') ), nl.

said(Me, Limit, Said, How) :-
	(	thread_get_message(Me, X, [timeout(Limit)]) ->
		(	X == end -> Said = [], How = ended
		;	Said = [X|Said1], said(Me, Limit, Said1, How)
		)
	;	Said = [], How = not_ended
	).
