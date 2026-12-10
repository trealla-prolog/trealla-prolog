% library(gen_statem): calls, casts and info in states, postponing, the
% state, event and named timeouts, next_event, enter events, the ways a
% machine stops, a start that waits for init and no more, kills, a plain
% goal, a parent's exit, and a machine as a supervisor's child, on task
% actors.

:- initialization(main).
:- use_module(library(actors)).
:- use_module(library(gen_statem)).
:- use_module(library(lists)).

report(Name, Got, Expect) :-
	(	Got == Expect
	->	format("~w: ok~n", [Name])
	;	format("~w: FAILED got ~q wanted ~q~n", [Name,Got,Expect])
	).

recv(M, R) :- ( actor_recv(M, [timeout(5)]) -> R = M ; R = timeout ).
quiet(M, Secs, R) :- ( actor_recv(M, [timeout(Secs)]) -> R = M ; R = none ).
err(G, E) :- catch((G, E = none), E0, (E0 = error(E, _) -> true ; E = E0)).
named(Name, R) :- ( actor_whereis(Name, _) -> R = held ; R = free ).
alive(P, R) :- ( actor_alive(P) -> R = alive ; R = gone ).

% A machine with a number for data, which tells Me of info, timeouts,
% internal events and its terminate.

m(_, init(fail, _)) :- !, fail.
m(_, init(throw, _)) :- !, throw(no_start).
m(_, init(bad, nope)) :- !.
m(_, init(wait(T), ok(idle, 0))) :- !, \+ actor_recv('$never', [timeout(T)]).
m(_, init(timed, ok(idle, 0, [state_timeout(0.05, wake)]))) :- !.
m(_, init(unbound, _)) :- !.
m(_, init(deferred, ok(idle, 0, [next_event(internal, slow)]))) :- !.
m(_, init(halting, ok(halt_now, 0))) :- !.
m(_, init(trap(N), ok(idle, N))) :- !, actor_flag(trap_exit, true).
m(_, init(N, ok(idle, N))).
m(_, event(call(From), get, S, D, keep_state_and_data([reply(From, S-D)]))).
m(_, event(cast, go(S1), _, D, next_state(S1, D))).
m(_, event(cast, add(K), _, D, keep_state(D1))) :- D1 is D + K.
m(_, event(call(From), job, idle, D, keep_state_and_data([reply(From, done(D))]))).
m(_, event(call(_), job, busy, _, keep_state_and_data(postpone))).
m(_, event(cast, arm(T), _, _, keep_state_and_data([state_timeout(T, wake)]))).
m(Me, event(state_timeout, wake, S, _, keep_state_and_data)) :- actor_send(Me, woke(S)).
m(_, event(call(From), twice, _, _, keep_state_and_data([next_event(internal, a), next_event(internal, b), reply(From, ok)]))).
m(Me, event(internal, slow, _, _, keep_state_and_data)) :- !, \+ actor_recv('$never', [timeout(0.1)]), actor_send(Me, slow_done).
m(Me, event(internal, X, _, _, keep_state_and_data)) :- actor_send(Me, internal(X)).
m(_, event(call(From), idle(T), _, _, keep_state_and_data([reply(From, ok), timeout(T, quiet)]))).
m(Me, event(timeout, quiet, _, _, keep_state_and_data)) :- actor_send(Me, quiet).
m(_, event(cast, tick(T), _, _, keep_state_and_data([timeout(tick, T, ding)]))).
m(Me, event(timeout(tick), ding, _, _, keep_state_and_data)) :- actor_send(Me, ding).
m(_, event(call(From), stop, _, _, stop_and_reply(true, [reply(From, bye)]))).
m(_, event(call(From), stop1, _, _, stop_and_reply(true, reply(From, bye)))).
m(_, event(call(_), block, _, _, _)) :- \+ actor_recv('$never', [timeout(2)]), fail.
m(_, event(call(_), loose, _, _, keep_state_and_data(_))).
m(_, event(cast, quit(R), _, _, stop(R))).
m(_, event(call(_), crash, _, _, _)) :- throw(crashed).
m(_, event(call(_), bad, _, _, foo)).
m(_, event(call(_), bad_action, _, _, keep_state_and_data([oops]))).
m(Me, event(info, M, _, _, keep_state_and_data)) :- actor_send(Me, info(M)).
m(Me, terminate(R, S, D)) :- actor_send(Me, terminate(R, S, D)).

% The same with enter events: an enter into jump tries to change the
% state, one into pp to postpone, and one into alarm sets a state timeout.

e(_, state_enter).
e(_, event(enter, _, jump, D, next_state(other, D))) :- !.
e(_, event(enter, _, pp, _, keep_state_and_data(postpone))) :- !.
e(_, event(enter, _, alarm, _, keep_state_and_data([state_timeout(0.05, wake)]))) :- !.
e(_, event(enter, _, halt_now, _, stop(true))) :- !.
e(Me, event(enter, Old, S, _, keep_state_and_data)) :- !, actor_send(Me, enter(Old, S)).
e(Me, E) :- m(Me, E).

client(P, Me) :- gen_statem_call(P, job, R), actor_send(Me, client(R)).

basics :-
	actor_self(Me),
	gen_statem_start(m(Me), 1, P),
	gen_statem_call(P, get, G1), report(call_in_a_state, G1, idle-1),
	gen_statem_cast(P, add(2)), gen_statem_call(P, get, G2), report(keep_state_new_data, G2, idle-3),
	gen_statem_cast(P, go(busy)), gen_statem_call(P, get, G3), report(next_state, G3, busy-3),
	actor_spawn(client(P, Me), _),
	quiet(nothing, 0.05, _),				% the client's call goes in, and is postponed
	gen_statem_cast(P, go(idle)), recv(client(C), _), report(postponed_until_the_state_changes, C, done(3)),
	actor_send(P, hello), recv(info(I), _), report(other_message_is_info, I, hello),
	gen_statem_call(P, twice, _), recv(internal(A), _), recv(internal(B), _), report(next_events_in_order, A/B, a/b),
	gen_statem_call(P, stop, R), recv(terminate(T, S, D), _),
	report(stop_and_reply, R/T/S/D, bye/true/idle/3).

timeouts :-
	actor_self(Me),
	gen_statem_start(m(Me), 0, P),
	gen_statem_cast(P, arm(0.05)), recv(woke(S1), _), report(state_timeout_fires, S1, idle),
	gen_statem_cast(P, arm(0.1)), gen_statem_cast(P, go(busy)), quiet(woke(_), 0.2, W2),
	report(state_change_cancels_the_state_timeout, W2, none),
	gen_statem_cast(P, arm(0.3)), gen_statem_cast(P, arm(0.05)), recv(woke(_), _), quiet(woke(_), 0.4, W3),
	report(state_timeout_set_again_replaces_it, W3, none),
	gen_statem_cast(P, arm(0.05)), gen_statem_cast(P, arm(infinite)), quiet(woke(_), 0.15, W4),
	report(state_timeout_cancelled_by_infinite, W4, none),
	gen_statem_call(P, idle(0.05), _), recv(Q1, _), report(event_timeout_fires, Q1, quiet),
	gen_statem_call(P, idle(0.2), _), gen_statem_call(P, get, _), quiet(quiet, 0.3, Q2),
	report(an_event_cancels_the_event_timeout, Q2, none),
	gen_statem_cast(P, tick(0.05)), gen_statem_call(P, get, _), recv(K1, _), report(named_timeout_outlives_events, K1, ding),
	gen_statem_cast(P, tick(0.1)), gen_statem_cast(P, tick(infinite)), quiet(ding, 0.2, K2),
	report(named_timeout_cancelled, K2, none),
	gen_statem_stop(P), recv(terminate(T, _, _), _), report(stopped, T, true).

crashes :-
	actor_self(Me),
	gen_statem_start(m(Me), 1, P1),
	err(gen_statem_call(P1, crash, _), E1), recv(terminate(T1, _, _), _),
	report(throwing_handler, E1/T1, actor_error(P1, exception(crashed))/exception(crashed)),
	gen_statem_start(m(Me), 1, P2),
	err(gen_statem_call(P2, bad, _), E2), recv(terminate(_, _, _), _),
	B2 = error(domain_error(gen_statem_result, foo), gen_statem/2),
	report(bad_result, E2, actor_error(P2, exception(B2))),
	gen_statem_start(m(Me), 1, P3),
	err(gen_statem_call(P3, bad_action, _), E3), recv(terminate(_, _, _), _),
	B3 = error(domain_error(gen_statem_action, oops), gen_statem/2),
	report(bad_action, E3, actor_error(P3, exception(B3))),
	gen_statem_start(m(Me), 1, P4, [monitor(R4)]),
	gen_statem_cast(P4, quit(bye)), recv(terminate(T4, S4, _), _), recv(down(R4, P4, D4), _),
	report(stop_with_a_reason, T4/S4/D4, bye/idle/bye).

enters :-
	actor_self(Me),
	gen_statem_start(e(Me), 1, P),
	recv(enter(O1, S1), _), report(first_enter_is_from_itself, O1/S1, idle/idle),
	gen_statem_cast(P, go(busy)), recv(enter(O2, S2), _), report(enter_on_a_state_change, O2/S2, idle/busy),
	gen_statem_cast(P, add(1)), gen_statem_cast(P, go(busy)), quiet(enter(_, _), 0.05, N3),
	report(no_enter_without_a_change, N3, none),
	actor_spawn(client(P, Me), _),
	quiet(nothing, 0.05, _),
	gen_statem_cast(P, go(idle)), recv(enter(O4, S4), _), recv(client(C4), _),
	report(postponed_retried_after_the_enter, O4/S4/C4, busy/idle/done(2)),
	gen_statem_cast(P, go(alarm)), recv(woke(S5), _), report(enter_sets_a_state_timeout, S5, alarm),
	gen_statem_cast(P, go(jump)), recv(terminate(T6, S6, _), _),
	B6 = error(domain_error(gen_statem_enter_result, next_state(other, 2)), gen_statem/2),
	report(enter_cannot_change_the_state, T6/S6, exception(B6)/jump),
	gen_statem_start(e(Me), 1, P7), recv(enter(_, _), _),
	gen_statem_cast(P7, go(pp)), recv(terminate(T7, _, _), _),
	B7 = error(domain_error(gen_statem_action, postpone), gen_statem/2),
	report(enter_cannot_postpone, T7, exception(B7)).

starts :-
	actor_self(Me),
	err(gen_statem_start(m(Me), throw, _), E1), report(init_throw_is_raised, E1, no_start),
	( gen_statem_start(m(Me), fail, _) -> F2 = started ; F2 = failed ), report(init_failure_fails, F2, failed),
	err(gen_statem_start(m(Me), bad, _), E3), report(bad_init_result, E3, domain_error(gen_statem_init, nope)),
	err(gen_statem_start(m(Me), wait(0.5), _, [timeout(0.05), name(late)]), E4),
	( E4 = timeout_error(gen_statem_start, P4) -> alive(P4, A4) ; A4 = E4 ), named(late, N4),
	report(start_times_out_and_kills, A4/N4, gone/free),
	gen_statem_start(m(Me), timed, P5), recv(woke(S5), _), report(init_actions, S5, idle),
	gen_statem_start(m(Me), 9, _, [name(sm)]), gen_statem_call(sm, get, G6), report(named_at_once, G6, idle-9),
	gen_statem_stop(sm, done, 5), recv(terminate(T6, _, _), _), named(sm, N6),
	report(stop_waits_for_the_end, T6/N6, done/free),
	gen_statem_stop(P5), recv(terminate(_, _, _), _).

kills :-
	actor_self(Me),
	err(gen_statem_start(m(Me), unbound, _), E1), report(unbound_init_result, E1, instantiation_error),
	gen_statem_start(m(Me), deferred, P2),
	( actor_recv(slow_done, [timeout(0)]) -> W2 = after ; W2 = before ), recv(slow_done, _),
	report(start_returns_before_init_events, W2, before),
	err(gen_statem_start(e(Me), halting, P3, [monitor(R3)]), E3), recv(terminate(T3, S3, _), _), recv(down(R3, P3, D3), _),
	report(start_returns_before_the_enter_event, E3/T3/S3/D3, none/true/halt_now/true),
	gen_statem_call(P2, stop1, B4), recv(terminate(T4, _, _), _),
	report(stop_and_reply_with_one_reply, B4/T4, bye/true),
	gen_statem_start(m(Me), 1, P5),
	err(gen_statem_call(P5, loose, _), E5), recv(terminate(_, _, _), _),
	U5 = error(instantiation_error, gen_statem/2),
	report(unbound_actions, E5, actor_error(P5, exception(U5))),
	gen_statem_start(m(Me), 1, P6, [monitor(R6)]),
	actor_spawn(catch(gen_statem_call(P6, block, _), _, true), _),
	quiet(nothing, 0.05, _),			% the call is now in its handler
	actor_exit(P6, kill), recv(down(R6, P6, D6), _), quiet(terminate(_, _, _), 0.05, T6),
	report(kill_in_a_handler_skips_terminate, D6/T6, killed/none),
	gen_statem_start(m(Me), 1, P7),
	err(gen_statem_stop(P7, kill, 5), E7), recv(terminate(T7, _, _), _),
	report(stop_with_kill, E7/T7, none/kill),
	err(gen_statem_start(m(Me), 1, _, [timeout(-1)]), E8),
	report(start_refuses_a_negative_timeout, E8, domain_error(not_less_than_zero, -1)),
	( gen_statem_start(m(Me), fail, _, [link(true)]) -> F9 = started ; F9 = failed ), quiet(exit(_, _), 0.05, X9),
	report(failed_linked_start_leaves_no_exit, F9/X9, failed/none),
	actor_send(Me, '$gen_cast'(quit(bye))),
	catch(gen_statem(m(Me), 1), B10, true), recv(terminate(T10, _, _), _),
	report(plain_goal_stop_throws_its_reason, B10/T10, bye/bye).

parents :-
	actor_self(Me),
	gen_statem_start(m(Me), trap(1), P, [monitor(R)]),
	actor_spawn(actor_exit(P, other), _),
	recv(info(I), _), ( I = exit(_, W) -> true ; W = I ), report(another_exit_is_info, W, other),
	actor_exit(P, bye), recv(terminate(T, _, _), _), recv(down(R, P, D), _),
	report(parent_exit_ends_a_trapping_machine, T/D, bye/bye),
	supervisor_start([child(gen_statem(m(Me), 7), [name(sv), trap_exit(true), shutdown(1)])], Sup, [monitor(SRef)]),
	gen_statem_call(sv, get, G), report(supervised_named_at_once, G, idle-7),
	supervisor_stop(Sup), recv(down(SRef, Sup, _), _), recv(terminate(T2, _, _), _),
	report(supervisor_shutdown_reaches_terminate, T2, shutdown).

main :-
	basics,
	timeouts,
	crashes,
	enters,
	starts,
	kills,
	parents,
	quiet(_, 0.05, Left), report(nothing_left_over, Left, none),
	findall(F, (member(F, ['$actor_thread'/2, '$actor_trap'/1, '$actor_link'/2, '$actor_monitor'/3, '$actor_watch'/3, '$actor_exit_reason'/2, '$actor_name'/2, '$actor_named'/2]), F = N/A, functor(H, N, A), actors:H), Facts),
	report(no_facts_left, Facts, []).
