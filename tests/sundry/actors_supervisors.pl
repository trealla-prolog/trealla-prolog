% library(actors)' supervisors: strategies, children started and stopped
% while running, shutdown with a grace period, nesting, and a start that waits
% for the children, on task actors.

:- initialization(main).
:- use_module(library(actors)).
:- use_module(library(lists)).

report(Name, Got, Expect) :-
	(	Got == Expect
	->	format("~w: ok~n", [Name])
	;	format("~w: FAILED got ~q wanted ~q~n", [Name,Got,Expect])
	).

recv(M, R) :- ( actor_recv(M, [timeout(5)]) -> R = M ; R = timeout ).
none(M, R) :- ( actor_recv(M, [timeout(0.05)]) -> R = M ; R = none ).
err(G, E) :- catch((G, E = none), E0, (E0 = error(E, _) -> true ; E = E0)).

% A worker says it has started, crashes on crash and ends on quit.

worker(Me, Tag) :- actor_self(P), actor_send(Me, started(Tag, P)), work.
work :- actor_recv(M), ( M == crash -> throw(crashed) ; M == quit -> true ; work ).

% A trapper traps exits; on a shutdown a clean one says so and ends, a
% stubborn one carries on.

trapper(Me, Tag, Mode) :-
	actor_flag(trap_exit, true),
	actor_self(P),
	actor_send(Me, started(Tag, P)),
	trap_loop(Me, Tag, Mode).
trap_loop(Me, Tag, Mode) :-
	actor_recv(M),
	( M = exit(_, shutdown), Mode == clean -> actor_send(Me, cleaned(Tag)) ; trap_loop(Me, Tag, Mode) ).

flaky :- throw(flaky).

starts(0, []) :- !.
starts(N, [Tag-P|Ts]) :- recv(started(Tag, P), _), N1 is N - 1, starts(N1, Ts).

tags([], []).
tags([T-_|Ps], [T|Ts]) :- tags(Ps, Ts).

pids([], []).
pids([P-_|Cs], [P|Ps]) :- pids(Cs, Ps).

started_pids([], []).
started_pids([_-P|Ts], [P|Ps]) :- started_pids(Ts, Ps).

three(Me, S, Sup, Ref, Pids) :-
	supervisor_start([worker(Me, a), worker(Me, b), worker(Me, c)], Sup, [strategy(S), monitor(Ref)]),
	starts(3, Pids).

stop(Sup, Ref, R) :- supervisor_stop(Sup), recv(down(Ref, Sup, R), _).

strategies :-
	actor_self(Me),
	three(Me, one_for_all, Sup1, Ref1, [a-A1, b-B1, c-C1]),
	actor_monitor(A1, RA), actor_monitor(C1, RC),
	actor_send(B1, crash),
	recv(down(RA, A1, WA), _), recv(down(RC, C1, WC), _),
	report(one_for_all_stops_the_others, WA/WC, shutdown/shutdown),
	starts(3, New1), tags(New1, T1),
	report(one_for_all_restarts_all_in_order, T1, [a, b, c]),
	supervisor_children(Sup1, Ch1), pids(Ch1, P1), started_pids(New1, NP1),
	report(one_for_all_children_are_the_new_ones, P1, NP1),
	stop(Sup1, Ref1, R1), report(one_for_all_stops, R1, true),
	three(Me, rest_for_one, Sup2, Ref2, [a-A2, b-B2, c-C2]),
	actor_monitor(C2, RC2),
	actor_send(B2, crash),
	recv(down(RC2, C2, WC2), _), report(rest_for_one_stops_those_after, WC2, shutdown),
	starts(2, New2), tags(New2, T2),
	report(rest_for_one_restarts_it_and_those_after, T2, [b, c]),
	supervisor_children(Sup2, [A2b-_|_]),
	report(rest_for_one_leaves_those_before, A2b, A2),
	stop(Sup2, Ref2, _),
	three(Me, one_for_one, Sup3, Ref3, [a-A3, b-B3, c-C3]),
	actor_send(B3, crash),
	starts(1, New3), tags(New3, T3),
	report(one_for_one_restarts_only_it, T3, [b]),
	none(started(_, _), N3), report(one_for_one_no_more_starts, N3, none),
	( actor_alive(A3), actor_alive(C3) -> L3 = alive ; L3 = gone ), report(one_for_one_others_alive, L3, alive),
	stop(Sup3, Ref3, _).

restart_types :-
	actor_self(Me),
	supervisor_start([worker(Me, a), worker(Me, b), child(worker(Me, c), [restart(temporary)])], Sup,
		[strategy(one_for_all), monitor(Ref)]),
	starts(3, [_, b-B, _]),
	actor_send(B, crash),
	starts(2, New), tags(New, T),
	report(one_for_all_drops_a_temporary_sibling, T, [a, b]),
	supervisor_children(Sup, Ch), length(Ch, N),
	report(one_for_all_children_without_it, N, 2),
	stop(Sup, Ref, _),
	supervisor_start([worker(Me, a), child(worker(Me, b), [restart(transient)])], Sup2,
		[strategy(one_for_all), monitor(Ref2)]),
	starts(2, [a-A2, b-B2]),
	actor_send(B2, quit),
	none(started(_, _), N2), report(normal_transient_end_touches_no_other, N2, none),
	supervisor_children(Sup2, Ch2), pids(Ch2, P2),
	report(normal_transient_end_leaves_the_rest, P2, [A2]),
	stop(Sup2, Ref2, _).

% A restart of all is one restart for the budget.

budget :-
	actor_self(Me),
	supervisor_start([worker(Me, a), worker(Me, b), worker(Me, c)], Sup,
		[strategy(one_for_all), max_restarts(2), period(10), monitor(Ref)]),
	starts(3, [_, b-B1, _]),
	actor_send(B1, crash), starts(3, [_, b-B2, _]),
	actor_send(B2, crash), starts(3, [_, b-B3, _]),
	( actor_alive(Sup) -> R1 = alive ; R1 = gone ), report(two_restarts_of_all_within_budget, R1, alive),
	actor_send(B3, crash),
	recv(down(Ref, Sup, R2), _), report(third_gives_up, R2, exception(max_restarts)).

shutdown :-
	actor_self(Me),
	supervisor_start([child(trapper(Me, a, clean), [shutdown(1)]), child(trapper(Me, b, clean), [shutdown(1)]),
		child(trapper(Me, c, clean), [shutdown(1)])], Sup, [monitor(Ref)]),
	starts(3, [a-A|_]),
	actor_monitor(A, RA),
	stop(Sup, Ref, R),
	findall(T, (between(1, 3, _), recv(cleaned(T), _)), Ts),
	report(graceful_shutdown_last_first, Ts, [c, b, a]),
	recv(down(RA, A, WA), _), report(graceful_shutdown_ends_as_it_chose, WA/R, true/true),
	supervisor_start([child(trapper(Me, s, stubborn), [shutdown(0.1)])], Sup2, [monitor(Ref2)]),
	starts(1, [s-S]),
	actor_monitor(S, RS),
	stop(Sup2, Ref2, R2),
	recv(down(RS, S, WS), _), report(grace_runs_out_then_killed, WS/R2, killed/true),
	supervisor_start([trapper(Me, d, clean)], Sup3, [monitor(Ref3)]),
	starts(1, [d-D]),
	actor_monitor(D, RD),
	stop(Sup3, Ref3, _),
	recv(down(RD, D, WD), _),
	none(cleaned(_), C3), report(no_grace_ends_a_trapper_at_once, WD/C3, shutdown/none).

dynamic_children :-
	actor_self(Me),
	supervisor_start([worker(Me, a)], Sup, [monitor(Ref)]),
	starts(1, [a-A]),
	supervisor_start_child(Sup, child(worker(Me, x), [name(xw)]), X),
	starts(1, [x-X1]), report(start_child_gives_its_pid, X1, X),
	supervisor_children(Sup, Ch), pids(Ch, P),
	report(started_child_is_last, P, [A, X]),
	actor_send(xw, crash),
	starts(1, [x-X2]), ( X2 \== X -> RX2 = new ; RX2 = same ), report(started_child_is_restarted, RX2, new),
	actor_monitor(X2, RX),
	supervisor_terminate_child(Sup, xw),
	recv(down(RX, X2, WX), _), report(terminate_child_ends_it, WX, shutdown),
	none(started(_, _), N), report(terminated_child_not_restarted, N, none),
	supervisor_children(Sup, Ch2), pids(Ch2, P2), report(terminated_child_gone, P2, [A]),
	err(supervisor_terminate_child(Sup, X2), E1), report(terminate_a_non_child, E1, existence_error(supervisor_child, X2)),
	err(supervisor_start_child(Sup, child(true, [restart(sometimes)]), _), E2),
	report(start_child_checks_restart, E2, domain_error(restart_type, sometimes)),
	err(supervisor_start_child(Sup, child(true, [shutdown(-1)]), _), E3),
	report(start_child_checks_shutdown, E3, domain_error(shutdown, -1)),
	actor_register(taken, A),
	err(supervisor_start_child(Sup, child(worker(Me, y), [name(taken)]), _), E4),
	report(start_child_name_taken, E4, permission_error(create, actor_name, taken)),
	( actor_alive(Sup) -> L = alive ; L = gone ), report(supervisor_survives_a_failed_start, L, alive),
	err(supervisor_start([true], _, [strategy(sometimes)]), E5), report(strategy_checked, E5, domain_error(strategy, sometimes)),
	stop(Sup, Ref, _).

% A supervisor as a child: stopping the one above stops its children in
% turn, and one that gives up is restarted, until the one above gives up.

nested :-
	actor_self(Me),
	Inner = supervisor([child(trapper(Me, i1, clean), [shutdown(1)]), child(trapper(Me, i2, clean), [shutdown(1)])], []),
	supervisor_start([child(trapper(Me, o, clean), [shutdown(1)]), child(Inner, [name(inner), shutdown(infinite)])], Sup,
		[monitor(Ref)]),
	starts(3, _),
	actor_whereis(inner, I),
	actor_monitor(I, RI),
	stop(Sup, Ref, R),
	findall(T, (between(1, 3, _), recv(cleaned(T), _)), Ts),
	report(nested_shutdown_in_turn, Ts, [i2, i1, o]),
	recv(down(RI, I, WI), _), report(nested_supervisor_ends_as_shutdown, WI/R, shutdown/true),
	supervisor_start([supervisor([flaky], [max_restarts(1)])], Sup2, [max_restarts(1), monitor(Ref2)]),
	recv(down(Ref2, Sup2, R2), _), report(nested_failure_reaches_the_top, R2, exception(max_restarts)).

% supervisor_start/2,3 returns once the children have started, a nested
% supervisor's own included, and raises the error of one that cannot start,
% having stopped those started before it.

idle :- actor_recv(M), ( M == quit -> true ; idle ).

named(Name, R) :- ( actor_whereis(Name, _) -> R = held ; R = free ).

start_waits :-
	supervisor_start([child(idle, [name(s1)]), child(supervisor([child(idle, [name(s2)])], []), [shutdown(infinite)])], Sup,
		[monitor(Ref)]),
	named(s1, N1), named(s2, N2), report(start_waits_for_children, N1/N2, held/held),
	stop(Sup, Ref, _),
	actor_spawn(idle, H, [monitor(RH)]), actor_register(held, H),
	err(supervisor_start([child(idle, [name(s3)]), child(idle, [name(held)])], _), E1), named(s3, N3),
	report(start_raises_a_failed_child, E1/N3, permission_error(create, actor_name, held)/free),
	err(supervisor_start([child(idle, [name(s4)]), child(supervisor([child(idle, [name(held)])], []), [shutdown(infinite)])], _), E2),
	named(s4, N4),
	report(start_raises_a_failed_nested_child, E2/N4, permission_error(create, actor_name, held)/free),
	supervisor_start([child(idle, [name(s5)])], Sup5, [monitor(Ref5)]),
	err(supervisor_start_child(Sup5, child(supervisor([child(idle, [name(held)])], []), [shutdown(infinite)]), _), E5),
	supervisor_children(Sup5, Ch5), length(Ch5, L5),
	report(failed_nested_start_child_leaves_the_rest, E5/L5, permission_error(create, actor_name, held)/1),
	stop(Sup5, Ref5, R5), report(failed_nested_start_child_stops_cleanly, R5, true),
	actor_send(H, quit), recv(down(RH, H, _), _).

main :-
	strategies,
	restart_types,
	budget,
	shutdown,
	dynamic_children,
	nested,
	start_waits,
	findall(F, (member(F, ['$actor_thread'/2, '$actor_trap'/1, '$actor_link'/2, '$actor_monitor'/3, '$actor_watch'/3, '$actor_exit_reason'/2, '$actor_name'/2, '$actor_named'/2]), F = N/A, functor(H, N, A), actors:H), Left),
	report(no_facts_left, Left, []).
