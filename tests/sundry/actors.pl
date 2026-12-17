% library(actors): monitors, exit propagation and calls, on task actors.
% tests/misc/actors_threads.pl has the thread actors.

:- initialization(main).
:- use_module(library(actors)).

report(Name, Got, Expect) :-
	(	Got == Expect
	->	format("~w: ok~n", [Name])
	;	format("~w: FAILED got ~q wanted ~q~n", [Name,Got,Expect])
	).

recv(M, R) :- ( actor_recv(M, [timeout(5)]) -> R = M ; R = timeout ).
none(M, R) :- ( actor_recv(M, [timeout(0.05)]) -> R = M ; R = none ).
err(G, E) :- catch((G, E = none), E0, (E0 = error(E, _) -> true ; E = E0)).

pong(To) :- actor_recv(ping), actor_send(To, pong).
wait_for(M) :- actor_recv(M).
boom :- throw(boom).
leaf_then(G) :- actor_spawn(G, _, [link(true)]), actor_recv(_).
alive_check(Pid, R) :- actor_send(Pid, ping), actor_self(Me), ( recv(pong, X), X == pong -> R = alive ; R = gone ), ignore(Me = Me).

% A non-task receive runs the actor it waits for, with no task_wait.
spawn_and_recv :-
	actor_self(Me),
	actor_spawn(pong(Me), P),
	actor_send(P, ping),
	recv(pong, R),
	report(spawn_and_recv, R, pong).

monitors :-
	actor_spawn(wait_for(go), P),
	actor_monitor(P, Ref1),
	actor_monitor(P, Ref2),
	actor_send(P, go),
	recv(down(Ref1, P, R1), _), recv(down(Ref2, P, R2), _),
	report(two_monitors_two_downs, R1/R2, true/true),
	actor_monitor(P, Ref3),
	recv(down(Ref3, P, R3), _),
	report(monitor_dead_gives_noproc, R3, noproc),
	actor_spawn(wait_for(go), Q),
	actor_monitor(Q, Ref4),
	actor_demonitor(Ref4),
	actor_send(Q, go),
	none(down(Ref4, _, _), R4),
	report(demonitor_before_death, R4, none),
	actor_spawn(wait_for(go), Q2),
	actor_monitor(Q2, Ref5),
	actor_send(Q2, go),
	task_wait,
	actor_demonitor(Ref5, [flush]),
	none(down(Ref5, _, _), R5),
	report(demonitor_flush, R5, none),
	actor_spawn(wait_for(go), Target),
	actor_spawn((actor_monitor(Target, _), actor_recv(go)), Watcher),
	task_yield,
	actor_send(Watcher, go),
	actor_monitor(Watcher, RefW),
	recv(down(RefW, Watcher, _), _),
	findall(x, actors:'$actor_monitor'(Target, _, Watcher), L6),
	findall(x, actors:'$actor_watch'(Watcher, _, _), L7),
	report(watcher_death_leaves_no_facts, L6/L7, []/[]),
	actor_exit(Target, kill),
	err(actor_monitor(_, _), E8), report(monitor_unbound, E8, instantiation_error),
	err(actor_monitor(f(x), _), E9), report(monitor_not_a_pid, E9, type_error(integer, f(x))),
	err(actor_monitor(foo, _), E10), report(monitor_unknown_name, E10, existence_error(actor, foo)).

% A chain dies as one, with the leaf's reason.
propagation :-
	actor_spawn(leaf_then(boom), Mid, [monitor(Ref1)]),
	( nonvar(Ref1) -> true ; report(monitor_option_binds_ref, Ref1, bound) ),
	recv(down(Ref1, Mid, R1), _),
	report(chain_dies_with_leaf_reason, R1, exception(boom)),
	actor_spawn(leaf_then(fail), Mid2, [monitor(Ref2)]),
	recv(down(Ref2, Mid2, R2), _),
	report(failure_is_abnormal, R2, false),
	actor_self(Me),
	actor_spawn((actor_flag(trap_exit, true), actor_spawn(boom, L, [link(true)]), actor_recv(exit(L, Why)), actor_send(Me, trapped(Why))), Mid3),
	recv(trapped(W3), _),
	report(trapping_middle_gets_message, W3, exception(boom)),
	ignore(Mid3 = Mid3),
	actor_spawn(leaf_then(true), Mid4, [monitor(Ref4)]),
	none(down(Ref4, Mid4, _), R4),
	report(normal_end_does_not_propagate, R4, none),
	actor_exit(Mid4, kill),
	recv(down(Ref4, Mid4, R4b), _),
	report(kill_ends_as_killed, R4b, killed),
	actor_spawn(wait_for(go), P5, [trap_exit(true), monitor(Ref5)]),
	actor_exit(P5, kill),
	recv(down(Ref5, P5, R5), _),
	report(kill_gets_through_a_trap, R5, killed),
	actor_spawn(wait_for(go), P6, [monitor(Ref6)]),
	actor_exit(P6, true),
	none(down(Ref6, P6, _), R6),
	report(exit_true_is_ignored, R6, none),
	actor_exit(P6, stop_now),
	recv(down(Ref6, P6, R6b), _),
	report(exit_reason_kills, R6b, stop_now),
	actor_spawn(wait_for(go), P7, [trap_exit(true)]),
	actor_link(P7),
	actor_exit(P7, kill),
	recv(exit(P7, R7), _),
	report(root_hears_linked_death, R7, killed),
	actor_spawn(true, P8), task_wait,
	actor_spawn((catch(actor_link(P8), error(E, _), true), actor_send(Me, linked(E))), _),
	recv(linked(E8), _),
	report(link_to_dead_raises, E8, existence_error(actor, P8)),
	err(actor_flag(trap_exit, maybe), E9), report(flag_not_boolean, E9, type_error(boolean, maybe)),
	err(actor_flag(colour, true), E10), report(flag_unknown, E10, domain_error(actor_flag, colour)),
	actor_flag(trap_exit, T11), report(root_always_traps, T11, true).

server :-
	actor_recv(Msg),
	(	Msg = '$call'(From, add(X, Y)) -> Z is X + Y, actor_reply(From, Z), server
	;	Msg = '$call'(_, die) -> throw(boom)
	;	Msg = '$call'(_, ignore) -> server
	;	Msg = '$call'(From, ask(S2, Q)) -> actor_call(S2, Q, A), actor_reply(From, A), server
	;	Msg == stop -> true
	;	server
	).

calls :-
	actor_spawn(server, S),
	actor_call(S, add(1, 2), R1),
	report(call_answered, R1, 3),
	actor_spawn(server, S2),
	actor_call(S, ask(S2, add(3, 4)), R2),
	report(nested_call, R2, 7),
	err(actor_call(S, ignore, _, 0.05), E3),
	report(call_times_out, E3, timeout_error(actor_call, S)),
	none(_, R3b),
	report(timeout_leaves_nothing, R3b, none),
	err(actor_call(S, die, _), E4),
	report(callee_dies_mid_call, E4, actor_error(S, exception(boom))),
	err(actor_call(S, add(1, 1), _), E5),
	report(callee_already_dead, E5, existence_error(actor, S)),
	( actor_call(S2, add(1, 1), 3) -> R6 = matched ; R6 = failed ),
	report(reply_not_unifying_fails, R6, failed),
	actor_send(S2, stop).

flaky :- throw(flaky).
steady(Me) :- actor_send(Me, started), actor_recv(_).
steady_pid(Me) :- actor_self(P), actor_send(Me, started(P)), actor_recv(_).

supervisors :-
	actor_self(Me),
	supervisor_start([flaky], Sup, [max_restarts(3), period(10), monitor(Ref)]),
	( nonvar(Ref) -> true ; report(monitor_option_binds_ref, Ref, bound) ),
	recv(down(Ref, Sup, R1), _),
	report(supervisor_gives_up, R1, exception(max_restarts)),
	supervisor_start([steady(Me), child(steady(Me), [])], Sup2, [monitor(Ref2)]),
	recv(started, _), recv(started, _),
	supervisor_stop(Sup2),
	recv(down(Ref2, Sup2, R2), _),
	report(supervisor_stops, R2, true),
	supervisor_start([steady_pid(Me)], Sup3),
	recv(started(Child), _),
	actor_monitor(Child, Ref3),
	actor_exit(Sup3, kill),
	recv(down(Ref3, Child, R3), _),
	report(children_die_with_supervisor, R3, killed).

% A cancel gives cancelled to the links, even before the actor has run a
% goal, and through a catch/3 of the goal's own, after which nothing runs.
% A ball of the goal's own with variables in it is an exception, not a cancel.

spinner :- bb_put(in, true), spinning.
spinning :- task_yield, spinning.
catches :- catch(spinner, _, true), bb_put(after, ran).

wait_in(0) :- !.
wait_in(N) :- ( bb_get(in, true) -> true ; task_yield, N1 is N - 1, wait_in(N1) ).

cancelled_exit(G, Started, R) :-
	bb_put(in, false),
	actor_spawn(G, P, [link(true)]),
	( Started == true -> wait_in(1000) ; true ),
	task_cancel(P),
	( actor_recv(exit(P, R), [timeout(2)]) -> true ; R = timeout ).

open_ball(G) :-
	actor_spawn(throw(error(_, _)), P, [link(true)]),
	( actor_recv(exit(P, R), [timeout(2)]) -> true ; R = timeout ),
	( R = exception(error(F, C)), var(F), var(C) -> G = exception ; G = R ).

% Links are a set: linking again, or from both ends, still gives one notice.

notices(P, N) :-
	findall(R, actor_recv(exit(P, R), [timeout(0.05)]), Rs),
	length(Rs, N).

link_twice(N) :-
	actor_spawn(actor_recv(go), P, [link(true)]),
	actor_link(P),
	actor_send(P, go),
	task_wait,
	notices(P, N).

link_back(Main) :-
	actor_recv(link(O)),
	actor_link(O),
	actor_send(Main, linked),
	actor_recv(exit(O, _)),
	notices(O, N0),
	N is N0 + 1,
	actor_send(Main, got(N)).

mutual_link(N) :-
	actor_self(Me),
	actor_spawn(link_back(Me), A, [trap_exit(true)]),
	actor_spawn(link_back(Me), B, [trap_exit(true)]),
	actor_send(A, link(B)),
	actor_send(B, link(A)),
	actor_recv(linked),
	actor_recv(linked),
	task_cancel(B),
	( actor_recv(got(N), [timeout(2)]) -> true ; N = timeout ).

% Each runs as a task of its own, as a task actor runs only when its spawner yields.

as_task(G, R) :-
	task_create((G, bb_put(as_task, R)), _),
	task_wait,
	bb_get(as_task, R).

cancels_and_links :-
	as_task(cancelled_exit(spinner, true, R1), R1), report(cancel_started, R1, cancelled),
	as_task(cancelled_exit(spinner, false, R2), R2), report(cancel_unstarted, R2, cancelled),
	bb_put(after, no),
	as_task(cancelled_exit(catches, true, R3), R3), bb_get(after, A),
	report(cancel_through_goal_catch, R3/A, cancelled/no),
	as_task(open_ball(G), G), report(open_ball, G, exception),
	as_task(link_twice(N1), N1), report(links_are_a_set, N1, 1),
	as_task(mutual_link(N2), N2), report(mutual_link_is_one, N2, 1).

main :-
	spawn_and_recv,
	monitors,
	propagation,
	calls,
	supervisors,
	cancels_and_links,
	task_wait,
	findall(F, (member(F, ['$actor_thread'/2, '$actor_trap'/1, '$actor_link'/2, '$actor_monitor'/3, '$actor_watch'/3, '$actor_exit_reason'/2, '$actor_name'/2, '$actor_named'/2]), F = N/A, functor(H, N, A), actors:H), Left),
	report(no_facts_left, Left, []).
