% Sandbox tags on tasks, steps 2 and 4 of docs/web-actors.md's sandboxed level: an actor put in a sandbox by
% '$task_sandbox'/1 may send to, exit, kill, link to or monitor only its own sandbox's actors, passes its tag on to
% all it makes, and can't leave or change it. With no node it reaches no name, and cancels only its own sandbox's
% timers. Its death path still tells linked and watching actors outside it, and actors outside may send to it. A
% sandboxed actor can't send to main, so it records what it finds with bb_put/2.

:- use_module(library(actors)).
:- use_module(library(lists)).
:- initialization(main).

report(Name, Got, Expect) :-
	(	Got == Expect
	->	format("~w: ok~n", [Name])
	;	format("~w: FAILED got ~q wanted ~q~n", [Name, Got, Expect])
	).

% G's outcome: ok, or its error with any Pid in it as pid.

try(G, R) :-
	catch((G, R = ok), error(E, _), pidless(E, R)).

pidless(permission_error(access, actor, P), permission_error(access, actor, pid)) :- integer(P), !.
pidless(E, E).

waiter :- actor_recv(_), waiter.

ready(Key) :- bb_put(Key, yes).

await(Key) :- (bb_get(Key, _) -> true ; \+ actor_recv('$never', [timeout(0.01)]), await(Key)).

% Sandbox 1's actor: put in the sandbox, it waits for the others' Pids and tries each act on them.

checker :-
	'$task_sandbox'(1),
	ready(checker),
	actor_recv(go(Main, U, T2, MainTimer)),
	'$task_sandbox'(Tag), bb_put(tag_self, Tag),
	try('$task_sandbox'(2), Join), bb_put(join_other, Join),
	try('$task_sandbox'(1), Again), bb_put(set_same_again, Again),
	actor_spawn(('$task_sandbox'(X), bb_put(spawned_tag, X), waiter), C),
	task_create(('$task_sandbox'(Y), bb_put(task_tag, Y)), _),
	await(spawned_tag), await(task_tag),
	try(actor_send(C, hi), S0), bb_put(send_own_child, S0),
	try(actor_send(U, hi), S1), bb_put(send_untagged, S1),
	try(actor_send(T2, hi), S2), bb_put(send_other_sandbox, S2),
	try(actor_send(Main, hi), S3), bb_put(send_main, S3),
	try(actor_send_after(0.01, U, hi, _), S4), bb_put(send_after_untagged, S4),
	try(actor_exit(U, kill), E1), bb_put(kill_untagged, E1),
	try(actor_exit(U, normal), E2), bb_put(normal_exit_untagged, E2),
	try(actor_exit(T2, boom), E3), bb_put(exit_other_sandbox, E3),
	try(task_cancel(U), E4), bb_put(task_cancel_untagged, E4),
	try(actor_link(U), L1), bb_put(link_untagged, L1),
	try(actor_monitor(U, _), M1), bb_put(monitor_untagged, M1),
	try(actor_send(untagged_name, hi), N1), bb_put(send_by_name, N1),
	(actor_cancel_timer(MainTimer) -> bb_put(cancel_untagged_timer, cancelled) ; bb_put(cancel_untagged_timer, refused)),
	actor_self(Me0),
	actor_send_after(60, Me0, never, Own),
	(actor_cancel_timer(Own) -> bb_put(cancel_own_timer, cancelled) ; bb_put(cancel_own_timer, refused)),
	actor_monitor(C, Ref),
	try(actor_exit(C, kill), E5), bb_put(kill_own_child, E5),
	(actor_recv(down(Ref, _, W), [timeout(5)]) -> bb_put(own_child_down, W) ; bb_put(own_child_down, none)),
	actor_self(Me),
	actor_exit(Me, checks_done).

% A sandboxed server, whose reply to main is refused, so main's call times out.

server :-
	'$task_sandbox'(1),
	ready(server),
	actor_recv('$call'(F, Req)),
	try(actor_reply(F, got(Req)), R),
	bb_put(reply_to_main, R),
	waiter.

% Actors outside the sandbox, linked to the checker: one trapping, which is told its exit, and one not, which dies
% with it.

linked(S, Main, Trap) :-
	actor_link(S),
	ready(Trap),
	(	Trap == trapping
	->	actor_recv(exit(_, Why)), actor_send(Main, trapped(Why))
	;	waiter
	).

main :-
	actor_self(Main),
	actor_spawn(waiter, U, [name(untagged_name)]),
	actor_spawn(('$task_sandbox'(2), ready(t2), waiter), T2),
	actor_spawn(checker, S, [monitor(Ref)]),
	actor_spawn(server, Srv),
	await(t2), await(checker), await(server),
	actor_spawn(linked(S, Main, trapping), _, [trap_exit(true)]),
	actor_spawn(linked(S, Main, plain), K, [monitor(KRef)]),
	await(trapping), await(plain),
	actor_send_after(60, Main, never, MainTimer),
	actor_send(S, go(Main, U, T2, MainTimer)),
	(actor_recv(down(Ref, _, R), [timeout(5)]) -> true ; R = none),
	forall(
		member(Key-Want, [
			tag_self-1, join_other-permission_error(modify, sandbox, 2), set_same_again-ok,
			spawned_tag-1, task_tag-1, send_own_child-ok,
			send_untagged-permission_error(access, actor, pid), send_other_sandbox-permission_error(access, actor, pid),
			send_main-permission_error(access, actor, pid), send_after_untagged-permission_error(access, actor, pid),
			kill_untagged-permission_error(access, actor, pid), normal_exit_untagged-permission_error(access, actor, pid),
			exit_other_sandbox-permission_error(access, actor, pid), task_cancel_untagged-permission_error(access, actor, pid),
			link_untagged-permission_error(access, actor, pid), monitor_untagged-permission_error(access, actor, pid),
			send_by_name-permission_error(access, actor, untagged_name), cancel_untagged_timer-refused,
			cancel_own_timer-cancelled, kill_own_child-ok, own_child_down-killed]),
		(bb_get(Key, Got) -> report(Key, Got, Want) ; report(Key, missing, Want))),
	report(checker_down_to_main, R, checks_done),
	(actor_recv(trapped(Why), [timeout(5)]) -> true ; Why = none),
	report(exit_to_trapping_link, Why, checks_done),
	(actor_recv(down(KRef, K, KWhy), [timeout(5)]) -> true ; KWhy = none),
	report(plain_link_dies_with_it, KWhy, checks_done),
	(catch(actor_call(Srv, ping, _, 0.3), error(CE, _), true) -> true ; CE = failed),
	(CE = timeout_error(actor_call, _) -> CallR = timeout ; CallR = CE),
	report(call_to_sandbox_times_out, CallR, timeout),
	(bb_get(reply_to_main, RR) -> true ; RR = missing),
	report(reply_to_main_refused, RR, permission_error(access, actor, pid)),
	actor_send(U, still_here),
	report(untagged_alive, ok, ok),
	(actor_cancel_timer(MainTimer) -> TK = ok ; TK = gone),
	report(untagged_timer_kept, TK, ok).
