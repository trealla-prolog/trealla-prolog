% library(actors) with thread actors: a Pid is a task id whatever the
% actor runs on, so links, monitors, calls and supervisors cross over.

:- initialization(main).
:- use_module(library(actors)).
:- use_module(library(gen_server)).
:- use_module(library(gen_statem)).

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
ready_then(To, M) :- actor_send(To, ready), actor_recv(M).
thread_leaf_then(G) :- actor_spawn(G, _, [link(true), thread(true)]), actor_recv(_).
started(Me) :- actor_self(P), actor_send(Me, started(P)), actor_recv(_).

server :-
	actor_recv(Msg),
	(	Msg = '$call'(From, add(X, Y)) -> Z is X + Y, actor_reply(From, Z), server
	;	Msg == stop -> true
	;	server
	).

thread_actors :-
	actor_self(Me),
	actor_spawn(pong(Me), P, [thread(true), monitor(Ref)]),
	actor_send(P, ping),
	recv(pong, R1), recv(down(Ref, P, R2), _),
	report(thread_actor_round_trip, P-R1/R2, P-pong/true),
	( integer(P) -> true ; report(pid_is_an_integer, P, integer) ),
	actor_spawn(boom, P3, [thread(true), monitor(Ref3)]),
	recv(down(Ref3, P3, R3), _),
	report(thread_actor_exception, R3, exception(boom)),
	actor_spawn(wait_for(never), P4, [thread(true), monitor(Ref4), trap_exit(true)]),
	actor_exit(P4, kill),
	recv(down(Ref4, P4, R4), _),
	report(thread_actor_killed, R4, killed),
	actor_spawn(leaf_then(boom), P5, [thread(true), monitor(Ref5)]),
	recv(down(Ref5, P5, R5), _),
	report(task_death_kills_thread_actor, R5, exception(boom)),
	actor_spawn(thread_leaf_then(boom), P6, [monitor(Ref6)]),
	recv(down(Ref6, P6, R6), _),
	report(thread_death_kills_task_actor, R6, exception(boom)).

calls :-
	actor_self(Me),
	actor_spawn(server, S, [thread(true)]),
	actor_call(S, add(2, 3), R1),
	report(call_a_thread_actor, R1, 5),
	actor_spawn(server, T),
	thread_create((actor_call(T, add(4, 5), R), actor_send(Me, from_thread(R))), _, [detached(true)]),
	recv(from_thread(R2), _),
	report(call_from_a_thread_root, R2, 9),
	actor_send(S, stop), actor_send(T, stop).

supervisor_of_both :-
	actor_self(Me),
	supervisor_start([child(started(Me), [thread(true)]), started(Me)], Sup, [monitor(Ref)]),
	recv(started(A), _), recv(started(B), _),
	actor_exit(A, kill), recv(started(A2), _),
	actor_exit(B, kill), recv(started(B2), _),
	( A2 \== A, B2 \== B, A2 \== B2 -> R1 = restarted ; R1 = same(A/B/A2/B2) ),
	report(supervisor_restarts_both_kinds, R1, restarted),
	supervisor_stop(Sup),
	recv(down(Ref, Sup, R2), _),
	report(supervisor_of_both_stops, R2, true).

% one_for_all across kinds: the death of either stops and restarts the other.

one_for_all_of_both :-
	actor_self(Me),
	supervisor_start([child(started(Me), [thread(true)]), started(Me)], Sup, [strategy(one_for_all), monitor(Ref)]),
	recv(started(A), _), recv(started(B), _),
	actor_monitor(A, RA),
	actor_exit(B, kill),
	recv(down(RA, A, WA), _),
	recv(started(A2), _), recv(started(B2), _),
	( \+ memberchk(A, [A2, B2]), \+ memberchk(B, [A2, B2]), A2 \== B2 -> R1 = restarted ; R1 = same ),
	report(one_for_all_of_both, WA/R1, shutdown/restarted),
	supervisor_stop(Sup),
	recv(down(Ref, Sup, R2), _),
	report(one_for_all_of_both_stops, R2, true).

spin(N) :- ( between(1, N, _), fail ; true ).

% Linking to and monitoring a thread actor as it ends: one notice, and no facts left, however the two land.
race_once(D0, D, Bad0, Bad) :-
	actor_spawn(true, P, [thread(true)]),
	spin(D0),
	actor_link(P),
	actor_monitor(P, Ref),
	(	recv(exit(P, R), _), memberchk(R, [true, noproc]),
		recv(down(Ref, P, R2), _), memberchk(R2, [true, noproc]),
		none(exit(P, _), none), none(down(Ref, _, _), none),
		\+ actors:'$actor_link'(_, _), \+ actors:'$actor_monitor'(_, _, _)
	->	Bad = Bad0
	;	Bad is Bad0 + 1
	),
	Step is D0 // 8 + 5,
	( R == noproc -> D is max(0, D0 - Step) ; D is D0 + Step ).

races(0, _, Bad, Bad) :- !.
races(N, D0, Bad0, Bad) :- race_once(D0, D, Bad0, Bad1), N1 is N - 1, races(N1, D, Bad1, Bad).

link_and_monitor_race :- races(100, 0, 0, Bad), report(link_and_monitor_race, Bad, 0).

% A thread actor's name is not also its thread's alias, and a name taken on
% one thread is seen on another.

names :-
	actor_self(Me),
	actor_spawn(ready_then(Me, go), P, [thread(true), name(tw), monitor(Ref)]),
	recv(ready, _),					% past its start-up handshake
	actor_send(tw, x),
	actor_send(tw, y),
	actor_property(tw, mailbox_size(N)), report(thread_actor_mailbox_size, N, 2),
	actor_property(P, backend(B)), report(thread_actor_backend, B, thread),
	err(thread_send_message(tw, z), E), report(name_is_not_an_alias, E, existence_error(thread_object, tw)),
	actor_send(tw, go),
	recv(down(Ref, P, _), _),
	( actor_whereis(tw, _) -> R1 = held ; R1 = dropped ), report(thread_actor_death_drops_name, R1, dropped),
	thread_create((actor_spawn(wait_for(go), _, [name(from_thread)]), actor_send(Me, named), actor_recv(_)), T, []),
	recv(named, _),
	( actor_whereis(from_thread, Q) -> actor_monitor(Q, QRef), actor_send(from_thread, go), recv(down(QRef, Q, R2), _) ; R2 = not_found ),
	report(name_seen_across_threads, R2, true),
	thread_signal(T, throw(stop)),
	thread_join(T, _).

% A thread actor's timers are kept by its own thread, so they fire while it
% receives and end with it, and it can cancel them exactly, as another thread
% can; a name is looked up on firing.

own_timer(Me) :-
	actor_self(S),
	actor_send_after(0.02, S, tick, _),
	( actor_recv(tick, [timeout(5)]) -> R1 = tick ; R1 = timeout ),
	actor_send_after(0.05, S, late, T),
	( actor_cancel_timer(T) -> C = cancelled ; C = failed ),
	( actor_recv(late, [timeout(0.1)]) -> R2 = late ; R2 = none ),
	actor_send(Me, own(R1, C/R2)).

set_and_end(Me) :- actor_send_after(0.1, Me, from_ended_thread, _).

cancel_for(Me, T) :- ( actor_cancel_timer(T) -> R = cancelled ; R = failed ), actor_send(Me, cancelled_for(R)).

timers :-
	actor_self(Me),
	actor_spawn(own_timer(Me), _, [thread(true)]),
	recv(own(R1, R2), _),
	report(thread_actor_own_timer, R1, tick),
	report(thread_actor_cancels_own_timer, R2, cancelled/none),
	actor_send_after(0.05, late_name, go, _),
	actor_spawn(wait_for(go), P, [thread(true), name(late_name), monitor(Ref)]),
	recv(down(Ref, P, R3), _),
	report(timer_name_looked_up_on_firing, R3, true),
	actor_spawn(set_and_end(Me), P4, [thread(true), monitor(Ref4)]),
	recv(down(Ref4, P4, _), _),
	( actor_recv(from_ended_thread, [timeout(0.3)]) -> R4 = arrived ; R4 = none ),
	report(timer_ends_with_its_thread, R4, none),
	actor_send_after(10, Me, crossed, T5),
	actor_spawn(cancel_for(Me, T5), _, [thread(true)]),
	recv(cancelled_for(C5), _),
	( actor_recv(crossed, [timeout(0.2)]) -> R5 = crossed ; R5 = none ),
	report(timer_cancelled_from_another_thread, C5/R5, cancelled/none).

% A library(gen_server) counter on a thread of its own, alone and under a
% supervisor that shuts it down with a grace period.

ctr(_, init(N, N)).
ctr(_, call(inc, _, N, reply(N1, N1))) :- N1 is N + 1.
ctr(_, cast(add(K), N, noreply(N1))) :- N1 is N + K.
ctr(Me, terminate(R, N)) :- actor_send(Me, terminate(R, N)).

gen_servers :-
	actor_self(Me),
	gen_server_start(ctr(Me), 1, S, [thread(true), name(tctr)]),
	actor_property(S, backend(B)), report(thread_server_backend, B, thread),
	gen_server_cast(tctr, add(2)), gen_server_call(tctr, inc, N), report(thread_server_calls, N, 4),
	gen_server_stop(tctr), recv(terminate(T, N2), _), report(thread_server_stops, T/N2, true/4),
	supervisor_start([child(gen_server(ctr(Me), 10), [thread(true), name(tsv), trap_exit(true), shutdown(1)])], Sup,
		[monitor(Ref)]),
	gen_server_call(tsv, inc, M), report(supervised_thread_server, M, 11),
	supervisor_stop(Sup), recv(down(Ref, Sup, _), _), recv(terminate(T2, _), _),
	report(supervised_thread_server_shutdown, T2, shutdown).

% A library(gen_statem) door on a thread of its own: a call postponed while
% it is shut, a state timeout that shuts it again, and a supervisor's
% shutdown.

door(_, init(_, ok(shut, 0))).
door(_, event(cast, open, shut, N, next_state(open, N1, [state_timeout(0.05, shut)]))) :- N1 is N + 1.
door(Me, event(state_timeout, shut, open, N, next_state(shut, N))) :- actor_send(Me, shut_again).
door(_, event(call(From), pass, open, N, keep_state_and_data([reply(From, N)]))).
door(_, event(call(_), pass, shut, _, keep_state_and_data(postpone))).
door(_, event(call(From), state, S, _, keep_state_and_data([reply(From, S)]))).
door(Me, terminate(R, S, _)) :- actor_send(Me, terminate(R, S)).

passer(Me) :- gen_statem_call(tdoor, pass, N), actor_send(Me, passed(N)).

gen_statems :-
	actor_self(Me),
	gen_statem_start(door(Me), [], P, [thread(true), name(tdoor)]),
	actor_property(P, backend(B)), report(thread_machine_backend, B, thread),
	actor_spawn(passer(Me), _),
	( actor_recv(passed(_), [timeout(0.05)]) -> W = early ; W = waiting ),
	gen_statem_cast(tdoor, open), recv(passed(N), _), report(thread_machine_postpones, W/N, waiting/1),
	recv(Shut, _), gen_statem_call(tdoor, state, St), report(thread_machine_state_timeout, Shut/St, shut_again/shut),
	gen_statem_stop(tdoor), recv(terminate(T, S1), _), report(thread_machine_stops, T/S1, true/shut),
	supervisor_start([child(gen_statem(door(Me), []), [thread(true), name(tsm), trap_exit(true), shutdown(1)])], Sup,
		[monitor(Ref)]),
	gen_statem_call(tsm, state, St2), report(supervised_thread_machine, St2, shut),
	supervisor_stop(Sup), recv(down(Ref, Sup, _), _), recv(terminate(T2, _), _),
	report(supervised_thread_machine_shutdown, T2, shutdown).

% A thread_cancel/1 of a thread actor's thread gives cancelled, at once or
% once it waits in actor_recv/1; its own thread_exit/1 gives exited(T).

waiter(Me) :- thread_self(T), actor_send(Me, thread(T)), actor_recv(never).

thread_cancelled(Pause, R) :-
	actor_self(Me),
	actor_spawn(waiter(Me), P, [link(true), thread(true)]),
	recv(thread(T), _),
	sleep(Pause),
	thread_cancel(T),
	( actor_recv(exit(P, R), [timeout(2)]) -> true ; R = timeout ).

thread_exited(G, R) :-
	actor_spawn(G, P, [link(true), thread(true)]),
	( actor_recv(exit(P, R), [timeout(2)]) -> true ; R = timeout ).

thread_ends :-
	thread_cancelled(0, R1), report(cancel_reports_cancelled, R1, cancelled),
	thread_cancelled(0.1, R2), report(cancel_while_waiting, R2, cancelled),
	thread_exited(thread_exit(bye), R3), report(exit_reports_exited, R3, exited(bye)),
	thread_exited(thread_exit(cancelled), R4), report(own_exit_is_not_a_cancel, R4, exited(cancelled)).

main :-
	thread_actors,
	names,
	timers,
	calls,
	supervisor_of_both,
	one_for_all_of_both,
	link_and_monitor_race,
	thread_ends,
	gen_servers,
	gen_statems,
	sleep(0.2),
	findall(F, (member(F, ['$actor_thread'/2, '$actor_trap'/1, '$actor_link'/2, '$actor_monitor'/3, '$actor_watch'/3, '$actor_exit_reason'/2, '$actor_reason'/2, '$actor_name'/2, '$actor_named'/2]), F = N/A, functor(H, N, A), actors:H), Left),
	report(no_facts_left, Left, []).
