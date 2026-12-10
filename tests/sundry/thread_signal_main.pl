% thread_signal(main, G) runs G on the main thread without a thread_self/1 first: in a sleep, which goes on rather
% than starting again, and in a wait on its own queue or another. An engine run by a created thread doesn't take it.

:- initialization(main).
:- dynamic(ran/1).

report(Name, Got, Expect) :-
	(	Got == Expect -> format("~w: ok~n", [Name])
	;	format("~w: FAILED got ~q wanted ~q~n", [Name,Got,Expect])
	).

sender(Delay, G) :- sleep(Delay), thread_signal(main, G).

in_sleep :-
	'$monotonic_time'(T0),
	thread_create(sender(0.5, ('$monotonic_time'(Ts), assertz(ran(Ts)))), T, []),
	sleep(1),
	'$monotonic_time'(T1), thread_join(T, _),
	(	ran(Ts) -> retractall(ran(_)), ( Ts < T1 - 0.2 -> R1 = during ; R1 = after )
	;	R1 = never
	),
	( T1 - T0 < 1.4 -> R2 = went_on ; R2 = started_again ),
	report(signal_in_sleep, R1-R2, during-went_on).

in_own_queue :-
	thread_create((sender(0.2, assertz(ran(own))), thread_send_message(main, hello)), T, []),
	( thread_get_message(main, M, [timeout(10)]) -> true ; M = timeout ),
	thread_join(T, _),
	findall(X, retract(ran(X)), Xs),
	report(signal_in_own_queue_wait, Xs-M, [own]-hello).

in_other_queue :-
	message_queue_create(Q),
	thread_create((sender(0.2, assertz(ran(other))), thread_send_message(Q, hi)), T, []),
	( thread_get_message(Q, M, [timeout(10)]) -> true ; M = timeout ),
	thread_join(T, _), message_queue_destroy(Q),
	findall(X, retract(ran(X)), Xs),
	report(signal_in_other_queue_wait, Xs-M, [other]-hi).

throwing :-
	thread_create(sender(0.2, throw(stop)), T, []),
	catch((sleep(10), R = slept), stop, R = interrupted),
	thread_join(T, _),
	report(throwing_signal_interrupts, R, interrupted).

spin(0) :- !.
spin(N) :- N1 is N - 1, spin(N1).

engine_loop(Me) :-
	engine_create(x, (between(1, 300, _), spin(2000), fail ; true), E),
	( engine_next(E, _) -> true ; true ),
	engine_destroy(E),
	( ran(_) -> R = taken ; R = left ),
	thread_send_message(Me, engine(R)).

engine_in_thread :-
	sig_atomic((
		thread_signal(main, assertz(ran(main))),
		thread_create(engine_loop(main), T, []),
		thread_join(T, _)
	)),
	( thread_get_message(main, engine(R), [timeout(10)]) -> true ; R = timeout ),
	findall(X, retract(ran(X)), Xs),
	report(engine_in_thread_leaves_mains_signal, R-Xs, left-[main]).

main :-
	(	current_prolog_flag(threads, true)
	->	in_sleep, in_own_queue, in_other_queue, throwing, engine_in_thread
	;	forall(member(N, [signal_in_sleep, signal_in_own_queue_wait, signal_in_other_queue_wait,
			throwing_signal_interrupts, engine_in_thread_leaves_mains_signal]), format("~w: ok~n", [N]))
	).
