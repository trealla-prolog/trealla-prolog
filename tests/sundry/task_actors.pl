% library(actors/tasks): actors on tasks rather than threads. See its
% header for why it exists alongside library(actors/threads) rather
% than replacing it, and docs/DESIGN-GUSTTO.md phase 5.
%
% Two things this file cannot cover single-threaded, both noted in
% library/actors/tasks.pl itself:
%
%   - a task-based supervisor only makes progress while its owning
%     thread drives the scheduler, unlike a thread-based one, which
%     runs in the background just by existing. What is testable here
%     is a supervisor that terminates on its own (restart budget
%     exhausted) - see restart_budget_exhausted below. A supervisor
%     that keeps running and gets stopped mid-flight needs hosting on
%     a thread of its own (the library's own documented pattern), and
%     belongs in tests/misc.
%   - cross-thread task_send/task_recv and cancellation, for the same reason as
%     task_messaging.pl and task_cancel.pl.

:- initialization(main).
:- use_module(library(actors/tasks)).

report(Name, Got, Expect) :-
	(	Got == Expect
	->	format("~w: ok~n", [Name])
	;	format("~w: FAILED got ~q wanted ~q~n", [Name,Got,Expect])
	).

% Ping-pong: spawn an actor, tell it who to reply to, wait for the
% reply. Basic spawn + send + blocking recv round trip.

pong(ParentQid) :-
	task_actor_recv(ping),
	task_actor_send(ParentQid, pong).

spawn_send_recv :-
	task_actor_self(Me),
	task_actor_spawn(pong(Me), Pid),
	task_actor_send(Pid, ping),
	task_wait,
	( task_actor_recv(pong) -> R = ok ; R = failed ),
	report(spawn_send_recv, R, ok).

% Links deliver a death notice, exactly once, carrying why: true for
% plain success, false for plain failure, exception(E) for a thrown E.
% All three run linked and unwaited-for; task_wait/0 (via task's own
% num_subtasks accounting, unrelated to the link mechanism) still
% blocks until all three have reported, since it tracks the whole
% subtree regardless of linking.

dies_ok :- true.
dies_fail :- fail.
dies_throw :- throw(boom).

link_exit_reasons :-
	task_actor_spawn(dies_ok, P1, [link(true)]),
	task_actor_spawn(dies_fail, P2, [link(true)]),
	task_actor_spawn(dies_throw, P3, [link(true)]),
	task_wait,
	findall(Pid-Reason, (
		between(1, 3, _),
		task_actor_recv(exit(Pid, Reason))
	), Results),
	msort(Results, Sorted),
	report(link_exit_reasons, Sorted, [P1-true, P2-false, P3-exception(boom)]).

% task_actor_recv/2's timeout(T) option is task_recv/2's, unmodified - a
% waiting actor with nothing arriving must time out, not hang or
% vacuously succeed.

waits_actor(ParentQid) :-
	( task_actor_recv(never, [timeout(0.15)]) -> R = matched ; R = timed_out ),
	task_actor_send(ParentQid, done(R)).

recv_timeout_option :-
	task_actor_self(Me),
	task_actor_spawn(waits_actor(Me), _),
	task_wait,
	( task_actor_recv(done(R)) -> true ; R = no_message ),
	report(recv_timeout_option, R, timed_out).

% A supervisor whose only child dies immediately, every time, restarts
% it up to the budget and then stops itself - the one supervisor
% scenario testable without a dedicated host thread, since the
% supervisor's own task terminates on its own once the budget is
% blown (see library/actors/tasks.pl's supervisor comment).

:- dynamic(run_count/1).

flaky :-
	retract(run_count(N)),
	N1 is N + 1,
	assertz(run_count(N1)),
	throw(boom).

restart_budget_exhausted :-
	retractall(run_count(_)),
	assertz(run_count(0)),
	task_supervisor_start([flaky], _Sup, [max_restarts(3), period(5)]),
	task_wait,
	run_count(Count),
	% max_restarts(3) means the original run plus 3 retries = 4 runs
	% before the budget is called exhausted and the supervisor stops.
	report(restart_budget_exhausted, Count, 4).

% A cancel sends cancelled to the links and leaves none behind, even
% when it lands before the actor has run a goal.

spinner :- bb_put(in, true), spin.
spin :- task_yield, spin.

wait_in(0) :- !.
wait_in(N) :- ( bb_get(in, true) -> true ; task_yield, N1 is N - 1, wait_in(N1) ).

no_links(L) :- ( tasks:'$task_actor_link'(_, _) -> L = left ; L = none ).

cancel_started(R) :-
	bb_put(in, false),
	task_actor_spawn(spinner, P, [link(true)]),
	wait_in(1000),
	task_cancel(P),
	( task_actor_recv(exit(P, R), [timeout(2)]) -> true ; R = timeout ).

cancel_unstarted(R) :-
	task_actor_spawn(spinner, P, [link(true)]),
	task_cancel(P),
	( task_actor_recv(exit(P, R), [timeout(2)]) -> true ; R = timeout ).

cancel_notifies :-
	task_create((cancel_started(R1), bb_put(r1, R1)), _),
	task_create((cancel_unstarted(R2), bb_put(r2, R2)), _),
	task_wait,
	bb_get(r1, R1), bb_get(r2, R2), no_links(L),
	report(cancel_notifies, R1/R2/L, cancelled/cancelled/none).

% A goal with its own catch/3 around the work still reports a cancel,
% and still stops: what follows its catch/3 does not run.

catches :- catch(spinner, _, true), bb_put(after, ran).

cancel_caught_by_goal(R) :-
	bb_put(in, false),
	task_actor_spawn(catches, P, [link(true)]),
	wait_in(1000),
	task_cancel(P),
	( task_actor_recv(exit(P, R), [timeout(2)]) -> true ; R = timeout ).

cancel_through_goal_catch :-
	bb_put(after, no),
	task_create((cancel_caught_by_goal(R), bb_put(r3, R)), _),
	task_wait,
	bb_get(r3, R), bb_get(after, A), no_links(L),
	report(cancel_through_goal_catch, R/A/L, cancelled/no/none).

% A ball of the goal's own with variables in it is an exception, not a cancel.

open_ball :-
	task_actor_spawn(throw(error(_, _)), P, [link(true)]),
	task_wait,
	( task_actor_recv(exit(P, R), [timeout(2)]) -> true ; R = timeout ),
	( R = exception(error(F, C)), var(F), var(C) -> G = exception ; G = R ),
	report(open_ball, G, exception).

% An actor already gone: a link gets noproc and leaves nothing behind, and a send is dropped.

link_to_dead_gets_noproc :-
	task_actor_spawn(true, P),
	task_wait,
	task_actor_link(P),
	( task_actor_recv(exit(P, R), [timeout(2)]) -> true ; R = timeout ),
	no_links(L),
	report(link_to_dead_gets_noproc, R/L, noproc/none).

send_to_dead_is_dropped :-
	task_actor_spawn(true, P),
	task_wait,
	catch((task_actor_send(P, hi), R = ok), E, R = E),
	report(send_to_dead_is_dropped, R, ok).

% Links are a set: linking again, or from both ends, still gives one notice.

notices(P, N) :-
	findall(R, task_actor_recv(exit(P, R), [timeout(0.05)]), Rs),
	length(Rs, N).

links_are_a_set :-
	task_actor_spawn(task_actor_recv(go), P, [link(true)]),
	task_actor_link(P),
	task_actor_send(P, go),
	task_wait,
	notices(P, N),
	report(links_are_a_set, N, 1).

link_back(Main) :-
	task_actor_recv(link(O)),
	task_actor_link(O),
	task_actor_send(Main, linked),
	task_actor_recv(exit(O, _)),
	notices(O, N0),
	N is N0 + 1,
	task_actor_send(Main, got(N)).

mutual_link(N) :-
	task_actor_self(Me),
	task_actor_spawn(link_back(Me), A),
	task_actor_spawn(link_back(Me), B),
	task_actor_send(A, link(B)),
	task_actor_send(B, link(A)),
	task_actor_recv(linked),
	task_actor_recv(linked),
	task_cancel(B),
	( task_actor_recv(got(N), [timeout(2)]) -> true ; N = timeout ).

mutual_link_is_one :-
	task_create((mutual_link(N), bb_put(mutual, N)), _),
	task_wait,
	bb_get(mutual, N),
	report(mutual_link_is_one, N, 1).

% A Pid that is not a task id is an error, and links nothing.

link_bad_pid :-
	catch((task_actor_link(foo), R = linked), error(type_error(integer, foo), task_actor_link/1), R = raised),
	no_links(L),
	report(link_bad_pid, R/L, raised/none).

% A supervisor that runs out of restarts says so to whoever is linked to it.

supervisor_reports_giving_up :-
	retractall(run_count(_)),
	assertz(run_count(0)),
	task_supervisor_start([flaky], Sup, [max_restarts(2), period(5)]),
	task_actor_link(Sup),
	task_wait,
	( task_actor_recv(exit(Sup, R), [timeout(2)]) -> true ; R = timeout ),
	report(supervisor_reports_giving_up, R, exception(max_restarts)).

% A task made by an actor outlives it: the actor's task is kept until its own tasks end. They used to be
% destroyed with it, mid-run, so an actor spawned by an actor that then ended never sent its death notices.

spawner(Root) :- task_actor_spawn(grandchild(Root), _).

grandchild(Root) :- task_actor_link(Root), task_yield, task_self(G), task_actor_send(Root, alive(G)).

outlives_spawner :-
	task_actor_self(Me),
	task_actor_spawn(spawner(Me), _),
	task_wait,
	( task_actor_recv(alive(G), [timeout(1)]) -> true ; G = none ),
	( task_actor_recv(exit(G, R), [timeout(1)]) -> true ; R = none ),
	no_links(L),
	report(outlives_spawner, R/L, true/none).

timer_maker(Root) :- task_create((task_yield, task_send(Root, fired)), _).

timer_outlives_maker :-
	task_actor_self(Me),
	task_actor_spawn(timer_maker(Me), _),
	task_wait,
	( task_actor_recv(fired, [timeout(1)]) -> R = fired ; R = none ),
	report(timer_outlives_maker, R, fired).

% The cancel lands when the spawner resumes from its yield, and it is reaped a turn later, while the child
% still has yields to go.

self_cancelling(Root) :-
	task_actor_spawn((forall(between(1, 5, _), task_yield), task_actor_send(Root, child_ran)), _),
	task_self(S),
	task_cancel(S),
	task_yield,
	task_actor_recv(never).

cancelled_spawner :-
	task_actor_self(Me),
	task_actor_spawn(self_cancelling(Me), _),
	task_wait,
	( task_actor_recv(child_ran, [timeout(1)]) -> R = ran ; R = none ),
	report(cancelled_spawner, R, ran).

main :-
	spawn_send_recv,
	link_exit_reasons,
	recv_timeout_option,
	restart_budget_exhausted,
	cancel_notifies,
	cancel_through_goal_catch,
	open_ball,
	link_to_dead_gets_noproc,
	send_to_dead_is_dropped,
	links_are_a_set,
	mutual_link_is_one,
	link_bad_pid,
	supervisor_reports_giving_up,
	outlives_spawner,
	timer_outlives_maker,
	cancelled_spawner.
