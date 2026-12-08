% library(thread_actors): links and death notices on top of threads.
%
% Needs real threads, so tests/misc rather than tests/sundry.
%
% Pids are not printed - they are thread ids and depend on what else the
% run has created.

:- use_module(library(actors/threads)).

:- initialization(main).

report(Name, Got, Expect) :-
	(	Got == Expect
	->	format("~w: ok~n", [Name])
	;	format("~w: FAILED got ~q wanted ~q~n", [Name,Got,Expect])
	).

% A message sent to an actor comes back to the sender.

echo :-
	actor_recv(M),
	(	M = stop
	->	true
	;	actor_self(Me), actor_send(M, pong(Me)), echo
	).

roundtrip :-
	actor_self(Me),
	actor_spawn(echo, P),
	actor_send(P, Me),
	( actor_recv(pong(_), [timeout(2)]) -> R = pong ; R = timeout ),
	actor_send(P, stop),
	report(roundtrip, R, pong).

% A linked actor's death is delivered as exit(Pid, Reason), and the
% reason distinguishes all three ways a goal can end.

died(Goal, Reason) :-
	actor_spawn(Goal, P, [link(true)]),
	( actor_recv(exit(P, R), [timeout(2)]) -> Reason = R ; Reason = timeout ),
	catch(thread_join(P, _), _, true).

link_reports_success   :- died(true,        R), report(link_reports_success,   R, true).
link_reports_exception :- died(throw(oops), R), report(link_reports_exception, R, exception(oops)).
link_reports_failure   :- died(fail,        R), report(link_reports_failure,   R, false).

% Without a link there is no notice.

unlinked_is_silent :-
	actor_spawn(true, P, []),
	( actor_recv(exit(_,_), [timeout(0.3)]) -> R = notified ; R = silent ),
	catch(thread_join(P, _), _, true),
	report(unlinked_is_silent, R, silent).

% actor_unlink/1 takes it back.

unlink_stops_notice :-
	message_queue_create(Gate),
	actor_spawn(thread_get_message(Gate, go), P, [link(true)]),
	actor_unlink(P),
	thread_send_message(Gate, go),
	( actor_recv(exit(_,_), [timeout(0.3)]) -> R = notified ; R = silent ),
	catch(thread_join(P, _), _, true),
	report(unlink_stops_notice, R, silent).

% Supervision: one_for_one with a restart budget.

:- dynamic(runs/1).

% Dies immediately, so the budget is what stops the restarting.

flaky :- assertz(runs(x)), fail.

% Restarts are bounded by max_restarts: one initial start plus three
% restarts, then the supervisor gives up rather than spinning.

restart_budget_is_respected :-
	retractall(runs(_)),
	supervisor_start([flaky], _, [max_restarts(3), period(5)]),
	sleep(0.6),
	findall(1, runs(_), L),
	length(L, N),
	report(restart_budget_is_respected, N, 4).

% A child that stays alive is started once and left alone.

steady :- assertz(runs(y)), actor_self(Me), thread_get_message(Me, never).

steady_child_not_restarted :-
	retractall(runs(_)),
	supervisor_start([steady], Sup),
	sleep(0.3),
	findall(1, runs(_), L),
	length(L, N),
	supervisor_stop(Sup),
	sleep(0.2),
	report(steady_child_not_restarted, N, 1).

% A cancel or a thread_exit/1 cuts the goal short, and the notice says which.

waiter :- actor_recv(never).

cancel_reports_cancelled :-
	actor_spawn(waiter, P, [link(true)]),
	thread_cancel(P),
	( actor_recv(exit(P, R), [timeout(2)]) -> true ; R = timeout ),
	report(cancel_reports_cancelled, R, cancelled).

% The same once it waits in actor_recv/1, where a cancel used to fail the receive and give false.

cancel_while_waiting :-
	actor_spawn(waiter, P, [link(true)]),
	sleep(0.1),
	thread_cancel(P),
	( actor_recv(exit(P, R), [timeout(2)]) -> true ; R = timeout ),
	report(cancel_while_waiting, R, cancelled).

exit_reports_exited :- died(thread_exit(bye), R), report(exit_reports_exited, R, exited(bye)).

own_exit_is_not_a_cancel :- died(thread_exit(cancelled), R), report(own_exit_is_not_a_cancel, R, exited(cancelled)).

% Links are a set: linking again, or from both ends, still gives one notice.

notices(P, N) :-
	findall(R, actor_recv(exit(P, R), [timeout(0.3)]), Rs),
	length(Rs, N).

links_are_a_set :-
	actor_spawn(waiter, P, [link(true)]),
	actor_link(P),
	thread_cancel(P),
	notices(P, N),
	report(links_are_a_set, N, 1).

link_back(Main) :-
	actor_recv(link(O)),
	actor_link(O),
	actor_send(Main, linked),
	actor_recv(exit(O, _)),
	notices(O, N0),
	N is N0 + 1,
	actor_send(Main, got(N)).

mutual_link_is_one :-
	actor_self(Me),
	actor_spawn(link_back(Me), A),
	actor_spawn(link_back(Me), B),
	actor_send(A, link(B)),
	actor_send(B, link(A)),
	actor_recv(linked),
	actor_recv(linked),
	thread_cancel(B),
	( actor_recv(got(N), [timeout(2)]) -> true ; N = timeout ),
	report(mutual_link_is_one, N, 1).

% An actor already gone: a link gets noproc and leaves nothing behind, and a send is dropped.

wait_down(P) :-
	between(1, 200, _),
	( catch(thread_property(P, status(running)), _, fail) -> sleep(0.01), fail ; true ),
	!.

link_to_dead_gets_noproc :-
	actor_spawn(true, P),
	wait_down(P),
	actor_link(P),
	( actor_recv(exit(P, R), [timeout(2)]) -> true ; R = timeout ),
	( threads:'$actor_link'(_, _) -> L = left ; L = none ),
	report(link_to_dead_gets_noproc, R/L, noproc/none).

send_to_dead_is_dropped :-
	actor_spawn(true, P),
	wait_down(P),
	catch((actor_send(P, hi), R = ok), E, R = E),
	report(send_to_dead_is_dropped, R, ok).

% An alias nothing has is an error, unlike an ended actor's id.

send_to_unknown_alias_raises :-
	catch((actor_send(no_such_actor, hi), R = sent), error(existence_error(thread_object, no_such_actor), _), R = raised),
	report(send_to_unknown_alias_raises, R, raised).

% Linking while the actor dies: one notice, true or noproc, and no links
% left, every time. The delay before the link grows after a true and
% shrinks after a noproc, so the link keeps landing about when the actor
% ends, on a fast host or a slow one, and each way actor_link/1 can go runs.

spin(N) :- ( between(1, N, _), fail ; true ).

link_race_once(D0, D, Bad0, Bad) :-
	actor_spawn(true, P),
	spin(D0),
	actor_link(P),
	(	actor_recv(exit(P, R), [timeout(2)]), memberchk(R, [true, noproc]),
		\+ actor_recv(exit(P, _), [timeout(0.01)]),
		\+ threads:'$actor_link'(_, _)
	->	Bad = Bad0
	;	Bad is Bad0 + 1
	),
	Step is D0 // 8 + 5,
	( R == noproc -> D is max(0, D0 - Step) ; D is D0 + Step ).

link_races(0, _, Bad, Bad) :- !.
link_races(N, D0, Bad0, Bad) :- link_race_once(D0, D, Bad0, Bad1), N1 is N - 1, link_races(N1, D, Bad1, Bad).

link_race :- link_races(200, 0, 0, Bad), report(link_race, Bad, 0).

% A supervisor that runs out of restarts says so to whoever is linked to
% it. The child waits for the link, which it could otherwise outrun.

:- dynamic(sup_linked/0).

linked_flaky :- ( sup_linked -> fail ; sleep(0.005), linked_flaky ).

supervisor_reports_giving_up :-
	retractall(sup_linked),
	supervisor_start([linked_flaky], Sup, [max_restarts(2), period(5)]),
	actor_link(Sup),
	assertz(sup_linked),
	( actor_recv(exit(Sup, R), [timeout(3)]) -> true ; R = timeout ),
	report(supervisor_reports_giving_up, R, exception(max_restarts)).

main :-
	roundtrip,
	link_reports_success,
	link_reports_exception,
	link_reports_failure,
	unlinked_is_silent,
	unlink_stops_notice,
	restart_budget_is_respected,
	steady_child_not_restarted,
	cancel_reports_cancelled,
	cancel_while_waiting,
	exit_reports_exited,
	own_exit_is_not_a_cancel,
	links_are_a_set,
	mutual_link_is_one,
	link_to_dead_gets_noproc,
	send_to_dead_is_dropped,
	send_to_unknown_alias_raises,
	link_race,
	supervisor_reports_giving_up.
