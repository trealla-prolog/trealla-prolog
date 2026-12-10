% library(actors): timers, and a supervisor's restart types.

:- initialization(main).
:- use_module(library(actors)).
:- dynamic(runs/1).

report(Name, Got, Expect) :-
	(	Got == Expect
	->	format("~w: ok~n", [Name])
	;	format("~w: FAILED got ~q wanted ~q~n", [Name,Got,Expect])
	).

recv(M, R) :- ( actor_recv(M, [timeout(5)]) -> R = M ; R = timeout ).
none(M, R) :- ( actor_recv(M, [timeout(0.1)]) -> R = M ; R = none ).
err(G, E) :- catch((G, E = none), E0, (E0 = error(E, _) -> true ; E = E0)).

setter(To) :- actor_send_after(0.05, To, from_ended_setter, _).

% A zero delay is due at the call, so the step that resumes a yielding task has sent it.

zero_delay(To) :-
	actor_self(Me), actor_send_after(0, Me, z, _), task_yield,
	( actor_recv(z, [timeout(0)]) -> R = sent ; R = not_yet ),
	actor_send(To, zero(R)).
spin_until(Until) :- '$monotonic_time'(T), ( T >= Until -> true ; spin_until(Until) ).

timers :-
	actor_self(Me),
	actor_send_after(0.02, Me, tick, _),
	recv(tick, R1), none(tick, R1b),
	report(fires_once, R1/R1b, tick/none),
	actor_spawn(setter(Me), S, [monitor(Ref)]),
	recv(down(Ref, S, _), _),
	recv(from_ended_setter, R2),
	report(outlives_its_setter, R2, from_ended_setter),
	actor_send_after(0.05, Me, cancelled_tick, T3),
	( actor_cancel_timer(T3) -> C3 = cancelled ; C3 = not_cancelled ),
	none(cancelled_tick, R3),
	report(cancelled_before_firing, C3/R3, cancelled/none),
	actor_send_after(0.01, Me, early, T4),
	recv(early, _),
	( actor_cancel_timer(T4) -> C4 = cancelled ; C4 = failed ),
	report(cancel_after_firing_fails, C4, failed),
	actor_spawn(true, Dead, [monitor(DRef)]), recv(down(DRef, Dead, _), _),
	actor_send_after(0.01, Dead, lost, _),
	actor_send_after(0.01, nobody, lost, _),
	none(lost, R5),
	report(to_the_dead_dropped, R5, none),
	% Set last first, planned 3 ms apart from one start. Each is due between its delay plus the clock before
	% its call (Lo) and after it (Hi), so a slow call can let it pass a neighbour, but never past one's Hi.
	'$monotonic_time'(T6),
	findall(I-Lo-Hi, (between(1, 500, I0), I is 501 - I0, '$monotonic_time'(Tp),
		D is max(0, T6 + 0.25 + I * 0.003 - Tp), actor_send_after(D, Me, t(I), _),
		'$monotonic_time'(Tq), Lo is Tp + D, Hi is Tq + D + 0.000002), Ws),
	findall(X, (between(1, 500, _), actor_recv(t(X), [timeout(10)])), Xs),
	(	append(_, [X6,Y6|_], Xs), memberchk(X6-Lo6-_, Ws), memberchk(Y6-_-Hi6, Ws), Lo6 > Hi6
	->	R6 = X6/Y6
	;	msort(Xs, Got), numlist(1, 500, Got) -> R6 = in_order
	;	R6 = Xs
	),
	report(deadline_order, R6, in_order),
	'$monotonic_time'(T9), U9 is T9 + 0.2,
	actor_send_after(0.2, Me, from_the_call, _),
	spin_until(U9),					% runs no tasks, so the timer has not started
	( actor_recv(from_the_call, [timeout(0.15)]) -> R9 = in_time ; R9 = late ),
	report(delay_counts_from_the_call, R9, in_time),
	err(actor_send_after(soon, Me, x, _), E7), report(delay_not_a_number, E7, type_error(number, soon)),
	err(actor_send_after(-1, Me, x, _), E7b), report(delay_negative, E7b, domain_error(not_less_than_zero, -1)),
	err(actor_cancel_timer(_), E8), report(cancel_unbound, E8, instantiation_error),
	'$monotonic_time'(M1), actor_send_after(0.05, Me, mono, _), recv(mono, _), '$monotonic_time'(M2),
	( float(M1), M2 - M1 >= 0.045 -> R10 = after_the_delay ; R10 = M1/M2 ),
	report(monotonic_clock_times_a_timer, R10, after_the_delay),
	actor_send_after(0, Me, int_delay, _), recv(int_delay, R11),
	report(integer_delay, R11, int_delay),
	Big is 10^30, actor_send_after(Big, Me, never, T12),
	( actor_cancel_timer(T12) -> R12 = cancelled ; R12 = not_cancelled ),
	report(huge_delay_cancelled, R12, cancelled),
	err(actor_send_after(1, f(x), Me, _), E13), report(target_not_a_pid_or_name, E13, type_error(integer, f(x))),
	err(actor_send_after(1, Me, _, _), E13b), report(message_unbound, E13b, instantiation_error),
	err(actor_send_after(1, Me, x, 5), E13c), report(ref_bound, E13c, uninstantiation_error(5)),
	Big13 is 10^30, err(actor_send_after(0, Big13, lost, _), E13d), report(bigint_pid_dropped, E13d, none),
	actor_spawn(zero_delay(Me), _), recv(zero(R13e), _),
	report(zero_delay_sent_by_the_next_step, R13e, sent),
	actor_send_after(0.02, no_such_name, named_tick, T14),
	( actor_cancel_timer(T14) -> C14 = cancelled ; C14 = not_cancelled ),
	report(cancel_timer_to_a_name, C14, cancelled),
	findall(T, (between(1, 20000, _), actor_send_after(0.05, Me, many, T)), Ts),
	( forall(member(T, Ts), actor_cancel_timer(T)) -> C15 = all_cancelled ; C15 = some_failed ),
	none(many, R15), report(many_cancelled, C15/R15, all_cancelled/none),
	'$monotonic_time'(T16), U16 is T16 + 0.05,
	actor_send_after(0.03, Me, due(2), _), actor_send_after(0.01, Me, due(1), _),
	spin_until(U16),
	recv(due(X1), _), recv(due(X2), _),
	report(due_timers_go_in_deadline_order, X1/X2, 1/2).

ends(Me, How) :-
	actor_self(P), actor_send(Me, started(P)),
	retract(runs(N)), N1 is N + 1, assertz(runs(N1)),
	(	How == normal -> true
	;	How == crash -> throw(crash)
	;	How == crash_once -> ( N1 == 1 -> throw(crash) ; true )
	;	How == wait -> actor_recv(_)
	).

starts(N) :- starts(0, N).
starts(N0, N) :- ( actor_recv(started(_), [timeout(0.2)]) -> N1 is N0 + 1, starts(N1, N) ; N = N0 ).

restart(Type, How, Starts) :-
	actor_self(Me),
	retractall(runs(_)), assertz(runs(0)),
	supervisor_start([child(ends(Me, How), [restart(Type)])], Sup, [monitor(Ref)]),
	starts(Starts),
	supervisor_stop(Sup),
	recv(down(Ref, Sup, _), _).

restart_types :-
	restart(transient, normal, N1), report(transient_normal_end_not_restarted, N1, 1),
	restart(transient, crash_once, N2), report(transient_crash_restarted, N2, 2),
	restart(temporary, crash, N3), report(temporary_never_restarted, N3, 1),
	actor_self(Me),
	retractall(runs(_)), assertz(runs(0)),
	supervisor_start([child(ends(Me, normal), [restart(permanent)])], Sup, [max_restarts(2), period(10), monitor(Ref)]),
	recv(down(Ref, Sup, R4), _),
	starts(N4),
	report(permanent_normal_end_restarted, N4/R4, 3/exception(max_restarts)),
	retractall(runs(_)), assertz(runs(0)),
	supervisor_start([child(ends(Me, wait), [restart(transient)])], Sup6, [monitor(Ref6)]),
	recv(started(C6), _),
	actor_exit(C6, shutdown),
	starts(N6),
	report(transient_shutdown_not_restarted, N6, 0),
	supervisor_stop(Sup6), recv(down(Ref6, Sup6, _), _),
	err(supervisor_start([child(true, [restart(sometimes)])], _), E5),
	report(bad_restart_type, E5, domain_error(restart_type, sometimes)),
	err(supervisor_start([child(true, [restart(_)])], _), E7),
	report(unbound_restart_type, E7, instantiation_error).

serve(Me) :- actor_self(P), actor_send(Me, started(P)), actor_recv(crash), throw(crash).

named_children :-
	actor_self(Me),
	supervisor_start([child(serve(Me), [name(worker)])], Sup, [monitor(Ref)]),
	recv(started(P1), _),
	( actor_whereis(worker, W1) -> true ; W1 = none ),
	report(named_child_registered, W1, P1),
	actor_send(worker, crash),
	recv(started(P2), _),
	( actor_whereis(worker, W2) -> true ; W2 = none ),
	( P2 \== P1 -> New = new ; New = same ),
	report(named_child_reregistered, W2/New, P2/new),
	actor_monitor(P2, Ref2),
	supervisor_stop(Sup),
	recv(down(Ref, Sup, _), _),
	recv(down(Ref2, P2, _), _),
	( actor_whereis(worker, _) -> W3 = still ; W3 = gone ),
	report(name_gone_after_stop, W3, gone).

main :-
	timers,
	restart_types,
	named_children,
	task_wait,
	findall(F, (member(F, ['$actor_thread'/2, '$actor_trap'/1, '$actor_link'/2, '$actor_monitor'/3, '$actor_watch'/3, '$actor_exit_reason'/2, '$actor_name'/2, '$actor_named'/2]), F = N/A, functor(H, N, A), actors:H), Left),
	report(no_facts_left, Left, []).
