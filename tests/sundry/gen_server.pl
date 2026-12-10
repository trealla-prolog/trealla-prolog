% library(gen_server): calls, casts and info, a call answered later, the
% ways a server stops, a start that waits for init, gen_server_stop/1,3,
% start and idle timeouts, a parent's exit, kills, a plain goal, and
% servers as a supervisor's children, restarts that fail included, on task
% actors.

:- initialization(main).
:- use_module(library(actors)).
:- use_module(library(gen_server)).
:- use_module(library(lists)).
:- dynamic(plan/1).

report(Name, Got, Expect) :-
	(	Got == Expect
	->	format("~w: ok~n", [Name])
	;	format("~w: FAILED got ~q wanted ~q~n", [Name,Got,Expect])
	).

recv(M, R) :- ( actor_recv(M, [timeout(5)]) -> R = M ; R = timeout ).
none(M, R) :- ( actor_recv(M, [timeout(0.05)]) -> R = M ; R = none ).
err(G, E) :- catch((G, E = none), E0, (E0 = error(E, _) -> true ; E = E0)).
named(Name, R) :- ( actor_whereis(Name, _) -> R = held ; R = free ).
alive(P, R) :- ( actor_alive(P) -> R = alive ; R = gone ).

% A counter that tells Me of other messages and of its terminate.

h(_, init(fail, _)) :- !, fail.
h(_, init(throw, _)) :- !, throw(no_start).
h(_, init(trap(N), N)) :- !, actor_flag(trap_exit, true).
h(_, init(wait(Secs), 0)) :- !, \+ actor_recv('$never', [timeout(Secs)]).
h(_, init(planned, 0)) :- !, retract(plan([X|Xs])), assertz(plan(Xs)), X == ok.
h(_, init(N, N)).
h(_, call(get, _, N, reply(N, N))).
h(_, call(inc, _, N, reply(N1, N1))) :- N1 is N + 1.
h(_, call(hold, From, N, noreply(held(N, From)))).
h(_, call(stop(R), _, N, stop(R, stopping, N))).
h(_, call(quit(R), _, N, stop(R, N))).
h(_, call(crash, _, _, _)) :- throw(crashed).
h(_, call(fail, _, _, _)) :- fail.
h(_, call(bad, _, N, oops(N))).
h(_, call(unbound, _, _, _)).
h(_, call(idle(T), _, N, reply(ok, N, T))).
h(_, call(bad_idle, _, N, noreply(N, soon))).
h(_, call(block, _, _, _)) :- \+ actor_recv('$never', [timeout(2)]), fail.
h(_, cast(add(K), N, noreply(N1))) :- N1 is N + K.
h(_, cast(release, held(N, From), noreply(N))) :- gen_server_reply(From, released).
h(_, cast(stop(R), N, stop(R, N))).
h(_, cast(idle(T), N, noreply(N, T))).
h(Me, info(M, N, noreply(N))) :- actor_send(Me, info(M)).
h(Me, terminate(R, _)) :- actor_send(Me, terminate(R)).

% One whose terminate takes a while.

slow(_, terminate(_, _)) :- !, \+ actor_recv('$never', [timeout(0.2)]).
slow(Me, E) :- h(Me, E).

client(S, Me) :- gen_server_call(S, hold, R), actor_send(Me, client(R)).

basics :-
	actor_self(Me),
	gen_server_start(h(Me), 1, S),
	gen_server_call(S, get, G), report(call_replies, G, 1),
	gen_server_cast(S, add(2)), gen_server_call(S, inc, I), report(cast_then_call, I, 4),
	actor_send(S, hello), recv(info(M), _), report(other_message_is_info, M, hello),
	actor_spawn(client(S, Me), _),
	none(nothing, _),					% the client's call goes in while main waits
	gen_server_cast(S, release), recv(client(C), _), report(reply_given_later, C, released),
	gen_server_call(S, get, G2), report(state_after_release, G2, 4),
	gen_server_stop(S), recv(terminate(T), _), report(stopped, T, true).

stops :-
	actor_self(Me),
	gen_server_start(h(Me), 1, S1, [monitor(R1)]),
	gen_server_call(S1, stop(true), A1), recv(terminate(T1), _), recv(down(R1, S1, D1), _),
	report(call_stop_replies_then_ends, A1/T1/D1, stopping/true/true),
	gen_server_start(h(Me), 1, S2, [monitor(R2)]),
	gen_server_cast(S2, stop(bye)), recv(terminate(T2), _), recv(down(R2, S2, D2), _),
	report(cast_stop_ends_with_its_reason, T2/D2, bye/bye),
	gen_server_start(h(Me), 1, S3, [monitor(R3)]),
	err(gen_server_call(S3, quit(gone), _), E3), recv(terminate(T3), _), recv(down(R3, S3, D3), _),
	report(call_stop_without_a_reply, E3/T3/D3, actor_error(S3, gone)/gone/gone).

crashes :-
	actor_self(Me),
	gen_server_start(h(Me), 1, S1),
	err(gen_server_call(S1, crash, _), E1), recv(terminate(T1), _),
	report(throwing_handler, E1/T1, actor_error(S1, exception(crashed))/exception(crashed)),
	gen_server_start(h(Me), 1, S2),
	err(gen_server_call(S2, fail, _), E2), recv(terminate(T2), _),
	report(failing_handler, E2/T2, actor_error(S2, false)/false),
	gen_server_start(h(Me), 1, S3),
	err(gen_server_call(S3, bad, _), E3), recv(terminate(T3), _),
	B = error(domain_error(gen_server_result, oops(1)), gen_server/2),
	report(bad_result, E3/T3, actor_error(S3, exception(B))/exception(B)),
	gen_server_start(h(Me), 1, S4),
	err(gen_server_call(S4, unbound, _), E4), recv(terminate(T4), _),
	U = error(instantiation_error, gen_server/2),
	report(unbound_result, E4/T4, actor_error(S4, exception(U))/exception(U)).

starts :-
	actor_self(Me),
	err(gen_server_start(h(Me), throw, _), E1), report(init_throw_is_raised, E1, no_start),
	( gen_server_start(h(Me), fail, _) -> F = started ; F = failed ), report(init_failure_fails, F, failed),
	gen_server_start(h(Me), 5, _, [name(counter)]),
	gen_server_call(counter, get, G), report(named_at_once, G, 5),
	gen_server_stop(counter), recv(terminate(T), _), named(counter, N),
	report(stop_waits_for_the_end, T/N, true/free),
	none(terminate(_), L), report(init_has_no_terminate, L, none).

stopping :-
	actor_self(Me),
	gen_server_start(h(Me), 1, S1),
	gen_server_stop(S1, shutdown, 5), recv(terminate(T1), _), alive(S1, A1),
	report(stop_with_a_reason, T1/A1, shutdown/gone),
	err(gen_server_stop(S1), E2), report(stop_a_dead_server, E2, existence_error(actor, S1)),
	err(gen_server_stop(nobody), E3), report(stop_an_unknown_name, E3, existence_error(actor, nobody)),
	err(gen_server_stop(S1, true, soon), E4), report(stop_checks_the_timeout, E4, type_error(number, soon)),
	gen_server_start(slow(Me), 1, S5, [monitor(R5)]),
	err(gen_server_stop(S5, true, 0.05), E5), report(stop_times_out, E5, timeout_error(gen_server_stop, S5)),
	recv(down(R5, S5, D5), _), report(slow_server_ends_anyway, D5, true),
	gen_server_start(h(Me), 1, S6),
	err(gen_server_stop(S6, x, infinite), E6), recv(terminate(T6), _), report(stop_with_x, E6/T6, none/x).

timeouts :-
	actor_self(Me),
	err(gen_server_start(h(Me), wait(0.5), _, [timeout(0.05), name(late)]), E1),
	( E1 = timeout_error(gen_server_start, P1) -> alive(P1, A1) ; A1 = E1 ), named(late, N1),
	report(start_times_out_and_kills, A1/N1, gone/free),
	gen_server_start(h(Me), wait(0.01), S, [timeout(5)]),
	gen_server_call(S, get, G), report(start_within_its_timeout, G, 0),
	err(gen_server_start(h(Me), 1, _, [timeout(soon)]), E2), report(start_checks_the_timeout, E2, type_error(number, soon)),
	gen_server_call(S, idle(0.05), _), recv(info(I1), _), report(call_idle_timeout, I1, timeout),
	gen_server_cast(S, idle(0.05)), recv(info(I2), _), report(cast_idle_timeout, I2, timeout),
	gen_server_cast(S, idle(0.2)), gen_server_call(S, get, _),
	( actor_recv(info(X), [timeout(0.3)]) -> I3 = X ; I3 = none ), report(a_message_cancels_the_idle_timeout, I3, none),
	err(gen_server_call(S, bad_idle, _), E4), recv(terminate(_), _),
	B = error(domain_error(gen_server_result, noreply(0, soon)), gen_server/2),
	report(bad_idle_timeout, E4, actor_error(S, exception(B))).

kills :-
	actor_self(Me),
	gen_server_start(h(Me), 1, S1, [monitor(R1)]),
	actor_spawn(catch(gen_server_call(S1, block, _), _, true), _),
	none(nothing, _),					% the call is now in its handler
	actor_exit(S1, kill), recv(down(R1, S1, D1), _), none(terminate(_), T1),
	report(kill_in_a_handler_skips_terminate, D1/T1, killed/none),
	gen_server_start(h(Me), 1, S2),
	err(gen_server_stop(S2, kill, 5), E2), recv(terminate(T2), _),
	report(stop_with_kill, E2/T2, none/kill),
	err(gen_server_start(h(Me), 1, _, [timeout(-1)]), E3),
	report(start_refuses_a_negative_timeout, E3, domain_error(not_less_than_zero, -1)),
	err(gen_server_stop(S2, true, -1), E4), report(stop_refuses_a_negative_timeout, E4, domain_error(not_less_than_zero, -1)),
	( gen_server_start(h(Me), fail, _, [link(true)]) -> F5 = started ; F5 = failed ), none(exit(_, _), X5),
	report(failed_linked_start_leaves_no_exit, F5/X5, failed/none),
	err(gen_server_start(h(Me), throw, _, [link(true)]), E6), none(exit(_, _), X6),
	report(throwing_linked_start_leaves_no_exit, E6/X6, no_start/none),
	actor_send(Me, '$gen_cast'(stop(bye))),
	catch(gen_server(h(Me), 1), B7, true), recv(terminate(T7), _),
	report(plain_goal_stop_throws_its_reason, B7/T7, bye/bye).

parents :-
	actor_self(Me),
	gen_server_start(h(Me), trap(1), S, [monitor(R)]),
	actor_spawn(actor_exit(S, other), _),
	recv(info(I), _), ( I = exit(_, W) -> true ; W = I ), report(another_exit_is_info, W, other),
	actor_exit(S, bye), recv(terminate(T), _), recv(down(R, S, D), _),
	report(parent_exit_ends_a_trapping_server, T/D, bye/bye).

supervised :-
	actor_self(Me),
	supervisor_start([child(gen_server(h(Me), 7), [name(sv), trap_exit(true), shutdown(1)])], Sup, [monitor(Ref)]),
	gen_server_call(sv, get, G), report(supervised_named_at_once, G, 7),
	err(gen_server_call(sv, crash, _), _), recv(terminate(_), _),
	supervisor_children(Sup, _), gen_server_call(sv, get, G2), report(supervised_restarted, G2, 7),
	supervisor_stop(Sup), recv(down(Ref, Sup, _), _), recv(terminate(T), _),
	report(supervisor_shutdown_reaches_terminate, T, shutdown),
	err(supervisor_start([child(gen_server(h(Me), 1), [name(sw)]), gen_server(h(Me), throw)], _), E1), named(sw, N1),
	report(supervised_init_throw, E1/N1, no_start/free),
	err(supervisor_start([gen_server(h(Me), fail)], _), E2), ( E2 = actor_error(_, W2) -> true ; W2 = E2 ),
	report(supervised_init_failure, W2, false),
	retractall(plan(_)), assertz(plan([ok, fail, ok])),
	supervisor_start([child(gen_server(h(Me), planned), [name(pl)])], Sup3, [monitor(Ref3)]),
	err(gen_server_call(pl, crash, _), _), recv(terminate(_), _),
	supervisor_children(Sup3, Cs3), length(Cs3, N3), gen_server_call(pl, get, G3),
	report(failed_restart_is_retried, N3/G3, 1/0),
	supervisor_stop(Sup3), recv(down(Ref3, Sup3, _), _),
	retractall(plan(_)), assertz(plan([ok])),
	supervisor_start([child(gen_server(h(Me), 3), [name(sib), trap_exit(true), shutdown(1)]), child(gen_server(h(Me), planned), [name(pl)])], Sup4,
		[monitor(Ref4)]),
	err(gen_server_call(pl, crash, _), _), recv(terminate(exception(crashed)), _),
	recv(down(Ref4, Sup4, D4), _), recv(terminate(T4), _),
	report(failed_restarts_use_the_budget, D4/T4, exception(max_restarts)/shutdown),
	retractall(plan(_)),
	supervisor_start([], Sup5, [monitor(Ref5)]),
	actor_spawn(catch(supervisor_start_child(Sup5, child(gen_server(h(Me), wait(0.3)), [name(late_kid)]), _), _, true), _),
	none(nothing, _),					% the supervisor is now waiting on its init
	actor_exit(Sup5, kill), recv(down(Ref5, Sup5, _), _),
	\+ actor_recv('$never', [timeout(0.5)]),
	named(late_kid, N5), report(killed_supervisor_leaves_no_child, N5, free).

main :-
	basics,
	stops,
	crashes,
	starts,
	stopping,
	timeouts,
	kills,
	parents,
	supervised,
	none(_, Left), report(nothing_left_over, Left, none),
	findall(F, (member(F, ['$actor_thread'/2, '$actor_trap'/1, '$actor_link'/2, '$actor_monitor'/3, '$actor_watch'/3, '$actor_exit_reason'/2, '$actor_name'/2, '$actor_named'/2]), F = N/A, functor(H, N, A), actors:H), Facts),
	report(no_facts_left, Facts, []).
