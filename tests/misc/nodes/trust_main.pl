% Node A of tests/misc/nodes_trust.sh, at ws://127.0.0.1:3465/node, with no cookie: B by key k1, C, matched by a
% pattern, by k2, and D by k3. B trusts A; C restricts it and D sandboxes it (nodes/trust_peer.pl). Closing the gaps,
% 1, and The sandboxed level, of docs/web-actors.md.

:- use_module(library(actors/webnodes)).
:- use_module(library(actors)).
:- use_module(library(sockets)).
:- use_module(library(lists)).
:- use_module('sandboxed/boxed', []).
:- use_module('sandboxed/boxoff', []).
:- use_module('sandboxed/boxbad', []).
:- use_module('sandboxed/boxsets', []).

a('ws://127.0.0.1:3465/node').
b('ws://127.0.0.1:3466/node').
c('ws://127.0.0.1:3467/node').
d('ws://127.0.0.1:3469/node').

main :-
	a(A), b(B), c(C), d(D),
	node_start([port(3465), name(A), tick(2), peers([peer(B, k1, trusted), peer('ws://127.0.0.1:3467/*', k2, trusted),
		peer(D, k3, trusted)])]),
	await_node(B, 100),
	await_node(C, 100),
	await_node(D, 100),
	say(keyed, yes),
	trusted(B),
	names(C),
	spawns(C),
	lookups(C),
	links(C),
	signals(C),
	monitors(C),
	calls(C),
	groups(B, C),
	sandboxed(D),
	sandboxed_actors(D),
	sandboxed_limits(B, D),
	sandboxed_code(D),
	insecure,
	rate(C),
	halt.

% B trusts A: any goal spawns there.

trusted(B) :-
	actor_self(Me),
	actor_spawn(actor_send(Me, hello), _, [node(B)]),
	recv(hello, R),
	say(trusted_spawn, R),
	actor_spawn((assertz(trusted_note(1)), actor_send(Me, noted)), _, [node(B)]),
	recv(noted, _),
	facts(B, user, trusted_note/1, F),
	say(trusted_fact_in_user, F).

% Sends reach the names on C's list for A, and nothing else, not even a Pid A was given.

names(C) :-
	actor_self(Me),
	actor_send(echo@C, ping(Me, 1)),
	(actor_recv(pong(P, 1), [timeout(5)]) -> say(allowed_name, got) ; say(allowed_name, timeout)),
	forall(between(1, 3, _), actor_send(secret@C, x)),
	actor_send(nobody@C, x),
	count(C, secret, N),
	say(other_name_dropped, N),
	(	nonvar(P) ->
		actor_send(P, ping(Me, 2)),
		(actor_recv(pong(_, 2), [timeout(1)]) -> say(given_pid_dropped, got) ; say(given_pid_dropped, timeout))
	;	true
	).

count(C, Name, N) :-
	actor_self(Me),
	actor_send(echo@C, count(Me, Name)),
	(actor_recv(count(Name, N0), [timeout(5)]) -> N = N0 ; N = timeout).

% Spawns: only the entry points, with no options but link, monitor and trap_exit, two alive at once. A may reach what
% it spawned by Pid.

spawns(C) :-
	actor_self(Me),
	actor_spawn(lists:length([a, b], _), PL, [node(C), monitor(RL)]),
	(actor_recv(down(RL, PL, WL), [timeout(5)]) -> say(qualified_entry_point, WL) ; say(qualified_entry_point, timeout)),
	actor_spawn(worker(Me), W1, [node(C), monitor(R1)]),
	(actor_recv(started(W1), [timeout(5)]) -> say(entry_point, started) ; say(entry_point, timeout)),
	actor_send(W1, echo(x)),
	recv(echoed(x), RE),
	say(spawned_pid_reachable, RE),
	spawn_error(true, [], E1),
	say(not_entry_point, E1),
	spawn_error(worker(Me), [name(w)], E2),
	say(name_option, E2),
	spawn_error(worker(Me), [thread(true)], E3),
	say(thread_option, E3),
	spawn_error(user:(worker(Me), true), [], E4),
	say(conjunction, E4),
	actor_spawn(worker(Me), W2, [node(C), monitor(R2)]),
	recv(started(W2), _),
	spawn_error(worker(Me), [], E5),
	say(third_alive, E5),
	actor_send(W2, stop),
	(actor_recv(down(R2, W2, D2), [timeout(5)]) -> say(second_stopped, D2) ; say(second_stopped, timeout)),
	actor_spawn(worker(Me), W3, [node(C), link(true), trap_exit(true)]),
	(actor_recv(started(W3), [timeout(5)]) -> say(room_again, started) ; say(room_again, timeout)),
	actor_send(W3, stop),
	actor_send(W1, stop),
	recv(down(R1, W1, _), _),
	actor_unlink(W3).

spawn_error(Goal, Opts, E) :-
	c(C),
	catch((actor_spawn(Goal, _, [node(C)|Opts]), E = none), error(E, _), true).

% Lookups by name: those on the list only.

lookups(C) :-
	(actor_whereis(echo@C, P), nonvar(P), P = _@C -> say(whereis_allowed, yes) ; say(whereis_allowed, no)),
	catch((actor_whereis(secret@C, _), E = none), error(E, _), true),
	say(whereis_other, E),
	catch((actor_link(secret@C), E2 = none), error(E2, _), true),
	say(link_other_by_name, E2).

% A link from A is refused with noproc, and the actor on C goes on.

links(C) :-
	actor_self(Me),
	actor_spawn(linker(Me, C), _, [trap_exit(true)]),
	(actor_recv(link_ended(R), [timeout(5)]) -> say(link_refused, R) ; say(link_refused, timeout)),
	actor_send(echo@C, ping(Me, 3)),
	recv(pong(_, 3), R2),
	say(echo_still_up, R2).

linker(Main, C) :-
	actor_link(echo@C),
	(actor_recv(exit(_, R), [timeout(5)]) -> actor_send(Main, link_ended(R)) ; actor_send(Main, link_ended(none))).

% Exit signals and kills from A are dropped.

signals(C) :-
	actor_self(Me),
	actor_exit(echo@C, shutdown),
	actor_exit(echo@C, kill),
	actor_send(echo@C, ping(Me, 4)),
	recv(pong(_, 4), R),
	say(signals_dropped, R).

% Monitors of the listed names only; others answer noproc.

monitors(C) :-
	actor_monitor(echo@C, R1),
	(actor_recv(down(R1, _, W1), [timeout(1)]) -> say(monitor_allowed, W1) ; say(monitor_allowed, no_down)),
	actor_demonitor(R1),
	actor_monitor(secret@C, R2),
	(actor_recv(down(R2, _, W2), [timeout(5)]) -> say(monitor_other, W2) ; say(monitor_other, no_down)).

% A call to a listed name is answered, as replies go from C to A.

calls(C) :-
	(catch(actor_call(echo@C, hi, R), E, (R = E)) -> say(call_allowed, R) ; say(call_allowed, failed)).

% A's group joins reach B's '$pg', and not C's, as C's list for A doesn't name it.

groups(B, C) :-
	actor_self(Me),
	pg_join(g, Me),
	until_groups(B, [g], 100, GB),
	say(trusted_sees_join, GB),
	\+ actor_recv('$never_sent', [timeout(0.5)]),
	actor_send(echo@C, groups(Me)),
	(actor_recv(groups(GC), [timeout(5)]) -> say(restricted_drops_join, GC) ; say(restricted_drops_join, timeout)),
	pg_leave(g, Me).

until_groups(B, Want, N, Got) :-
	actor_self(Me),
	actor_send(echo@B, groups(Me)),
	(actor_recv(groups(Gs), [timeout(5)]) -> true ; Gs = timeout),
	(	Gs == Want -> Got = Gs
	;	N > 1 -> \+ actor_recv('$never_sent', [timeout(0.05)]), N1 is N - 1, until_groups(B, Want, N1, Got)
	;	Got = Gs
	).

% D sandboxes A. A goal safe_goal/1 passes runs in '$sandbox_1', where its facts go, one of a name D has too
% included; D's own predicates are out of reach, called, read or retracted; an unsafe goal is refused; and an entry
% point runs as D's code, under the sandbox's tag.

sandboxed(D) :-
	run_on(D, (X is 2 + 3, assertz(note(X))), R1),
	say(sandboxed_safe_goal, R1),
	facts(D, '$sandbox_1', note/1, F1),
	say(fact_in_sandbox, F1),
	facts(D, user, note/1, F2),
	say(fact_not_in_user, F2),
	run_on(D, (clause(ledger(Y), true) -> assertz(seen(Y)) ; assertz(seen(none))), R2),
	facts(D, '$sandbox_1', seen/1, F3),
	say(clause_of_user_fact, R2-F3),
	run_on(D, retractall(ledger(_)), R3),
	facts(D, user, ledger/1, F4),
	say(retractall_of_user_fact, R3-F4),
	run_on(D, assertz(ledger(2)), R4),
	facts(D, user, ledger/1, F5),
	facts(D, '$sandbox_1', ledger/1, F6),
	say(same_name_fact, R4-F5-F6),
	run_on(D, halt, E1),
	say(unsafe_refused, E1),
	run_on(D, wipe, E2),
	say(user_predicate_refused, E2),
	run_on(D, user:wipe, E3),
	say(user_qualified_refused, E3),
	run_on(D, (true, user:wipe), E4),
	say(user_qualified_inside_refused, E4),
	facts(D, user, ledger/1, F7),
	say(user_facts_after, F7),
	actor_self(Me),
	actor_spawn(report_tag(Me), _, [node(D)]),
	(actor_recv(tag(T), [timeout(5)]) -> say(entry_point_tag, T) ; say(entry_point_tag, timeout)).

% D's sandbox uses the actor predicates, each checked as it runs. Its peer and the names on its list are reachable;
% another name, a Pid of D's own and a node not its peer are not; no link or exit by name; a spawn is local, with a
% restricted peer's options, under max_spawns, its sandboxed parent counted.

sandboxed_actors(D) :-
	actor_self(Me),
	b(B),
	actor_whereis(echo@D, EchoPid),
	got(D, actor_send(Me, hi), hi, R1),
	say(sandbox_to_peer, R1),
	got(D, actor_send(echo, ping(Me, 7)), pong(_, 7), R2),
	(R2 = pong(_, 7) -> say(sandbox_by_name, got) ; say(sandbox_by_name, R2)),
	got(D, (actor_call(echo, hi, X), actor_send(Me, called(X))), called(_), R3),
	say(sandbox_call_by_name, R3),
	tried(D, actor_monitor(echo, _), R4),
	say(sandbox_monitor_by_name, R4),
	tried(D, actor_send(vault, x), R5),
	say(sandbox_other_name, R5),
	tried(D, actor_send(EchoPid, x), R6),
	say(sandbox_node_pid, R6),
	tried(D, actor_link(echo), R7),
	say(sandbox_link_by_name, R7),
	tried(D, actor_exit(echo, kill), R8),
	say(sandbox_exit_by_name, R8),
	tried(D, actor_send(echo@B, x), R9),
	say(sandbox_other_node, R9),
	got(D, (actor_send_after(0.1, Me, timed, _), actor_recv(never, [timeout(2)])), timed, R10),
	say(sandbox_timer_to_peer, R10),
	tried(D, actor_send_after(0.1, vault, x, _), R11),
	say(sandbox_timer_other_name, R11),
	got(D, actor_spawn((assertz(child_note(1)), actor_send(Me, child)), _), child, R12),
	facts(D, '$sandbox_1', child_note/1, F12),
	say(sandbox_spawn, R12-F12),
	tried(D, actor_spawn(true, _, [thread(true)]), R13),
	say(sandbox_thread_option, R13),
	got(D, (findall(R, (between(1, 4, _), catch((actor_spawn(actor_recv(_), P), R = ok(P)), error(E, _), R = E)), Rs),
		forall(lists:member(ok(P1), Rs), actor_send(P1, stop)),
		findall(S, (lists:member(R0, Rs), (R0 = ok(_) -> S = ok ; S = R0)), Ss),
		actor_send(Me, spawns(Ss))), spawns(_), R14),
	say(sandbox_max_spawns, R14),
	actor_send(echo@D, ping(Me, 8)),
	recv(pong(_, 8), R15),
	say(echo_after_sandbox, R15),
	actor_send(echo@D, safe(Me, user:actor_send(x, y))),
	(	actor_recv(safe(R16), [timeout(5)])
	->	(R16 = permission_error(call, sandboxed, G16), callable(G16) -> functor(G16, N16, A16), R17 = permission_error(call, sandboxed, N16/A16) ; R17 = R16),
		say(actor_send_unsafe_elsewhere, R17)
	;	say(actor_send_unsafe_elsewhere, timeout)
	).

% Goal run in D's sandbox and waited out, so its place under max_spawns is free again: what it sent A matching
% Pattern (got/4), or what it raised, ok if nothing, a Pid of D's as pid (tried/3).

got(D, Goal, Pattern, R) :-
	catch(
		(	actor_spawn(Goal, P, [node(D), monitor(Ref)]),
			(actor_recv(Pattern, [timeout(5)]) -> pidless(Pattern, R) ; R = timeout),
			(actor_recv(down(Ref, P, _), [timeout(5)]) -> true ; true)
		),
		error(E, _),
		R = spawn_refused(E)).

tried(D, Goal, R) :-
	actor_self(Me),
	got(D, (catch(Goal, E, true), (var(E) -> W = ok ; W = E), actor_send(Me, tried(W))), tried(_), R).

pidless(tried(error(permission_error(A, T, P), C)), tried(error(permission_error(A, T, pid), C))) :-
	(integer(P) ; P = I@_, integer(I)),
	!.
pidless(M, M).

% D's sandbox gives each actor 20,000,000 inferences for each message it takes and 10 MB, and runs on a thread of its
% own. A loop ends, a catch-all, a cleanup or a setup loop too, as does a list too long, caught or not; work renewed by
% each message goes on past the budget; and while a sandboxed actor loops, a spawn on D from B, which D trusts, runs.

sandboxed_limits(B, D) :-
	actor_self(Me),
	via_trusted(B, D, Me, warm),
	(actor_recv(trusted_ran(warm), [timeout(5)]) -> true ; true),
	catch(actor_spawn(spin(Me), P, [node(D), monitor(Ref)]), E, true),
	(	nonvar(E) -> T = spawn_refused(E)
	;	actor_recv(spinning, [timeout(5)])
	->	via_trusted(B, D, Me, timed),
		(	actor_recv(trusted_ran(timed), [timeout(10)])
		->	(actor_recv(down(Ref, P, _), [timeout(0)]) -> T = after_the_loop ; T = while_looping)
		;	T = timeout
		)
	;	T = no_spin
	),
	say(trusted_spawn_runs, T),
	(var(E), actor_recv(down(Ref, P, W1), [timeout(10)]) -> true ; W1 = timeout),
	say(entry_point_loop_ends, W1),
	run_on(D, (repeat, fail), W2),
	say(loop_ends, W2),
	run_on(D, catch((repeat, fail), _, (repeat, fail)), W3),
	say(catch_all_loop_ends, W3),
	run_on(D, setup_call_cleanup(true, (repeat, fail), (repeat, fail)), W4),
	say(cleanup_loop_ends, W4),
	run_on(D, setup_call_cleanup((repeat, fail), true, true), W5),
	say(setup_loop_ends, W5),
	run_on(D, (length(L, 2000000), L = [_|_]), W6),
	say(long_list_ends, W6),
	run_on(D, catch((length(L1, 2000000), L1 = [_|_]), _, true), W7),
	say(caught_long_list_ends, W7),
	run_on(D, (findall(X, between(1, 3000000, X), L2), L2 = [_|_]), W8),
	say(findall_list_ends, W8),
	chewed(D, 4000000, 3, W9),
	say(renewed_by_messages, W9).

% D takes code A sends from modules on its list: boxed and its dependency boxhelp load there by safe_load/2 and run
% in the sandbox, their facts apart from D's and under its limits; a module off the list, one with a clause the check
% refuses and one whose directive runs a goal are refused.

sandboxed_code(D) :-
	actor_self(Me),
	sent(D, boxed:run(Me), boxed, ran(X), R1),
	say(sent_code_runs, R1-X),
	sent(D, boxed:wipe(Me), boxed, wiped, R2),
	facts(D, user, ledger/1, Hs),
	say(sent_code_wipes_own, R2-Hs),
	sent(D, boxed:peek(Me), boxed, peeked(Y), R3),
	say(sent_code_reads_own, R3-Y),
	catch(actor_spawn(boxed:spin(Me), P, [node(D), code(boxed), monitor(Ref)]), E4, true),
	(	nonvar(E4) -> W4 = E4
	;	actor_recv(spinning, [timeout(5)]) -> (actor_recv(down(Ref, P, W4), [timeout(10)]) -> true ; W4 = timeout)
	;	W4 = no_spin
	),
	say(sent_code_limited, W4),
	sent(D, boxoff:go(Me), boxoff, went, R5),
	say(off_the_list, R5),
	sent(D, boxbad:go(Me), boxbad, never, R6),
	say(unsafe_clause, R6),
	sent(D, boxsets:go(Me), boxsets, count(_), R7),
	say(goal_directive, R7).

% Goal spawned on D with code(M): got, if Pattern then reaches Me, timeout, or the error the spawn raised, its
% variables named.

sent(D, Goal, M, Pattern, R) :-
	catch(actor_spawn(Goal, _, [node(D), code(M)]), error(E, _), true),
	(	nonvar(E) -> copy_term(E, R), numbervars(R, 0, _)
	;	actor_recv(Pattern, [timeout(5)]) -> R = got
	;	R = timeout
	).

% Goal run on D by an actor of B's, which tells Me as it runs: a trusted peer's spawn.

via_trusted(B, D, Me, Tag) :-
	actor_spawn(actor_spawn(actor_send(Me, trusted_ran(Tag)), _, [node(D)]), _, [node(B)]).

% chew/2 on D, K steps for each of N messages, more than one budget in all: its exit reason.

chewed(D, K, N, Why) :-
	actor_self(Me),
	catch(actor_spawn(chew(Me, K), P, [node(D), monitor(Ref)]), E, true),
	(	nonvar(E) -> Why = spawn_refused(E)
	;	actor_recv(chewing, [timeout(5)])
	->	forall(between(1, N, _), actor_send(P, go)),
		actor_send(P, stop),
		(actor_recv(down(Ref, P, Why), [timeout(20)]) -> true ; Why = timeout)
	;	Why = no_chew
	).

% Goal spawned on N and waited for: its exit reason, or the error its spawn raised.

run_on(N, Goal, R) :-
	catch(
		(	actor_spawn(Goal, P, [node(N), monitor(Ref)]),
			(actor_recv(down(Ref, P, R0), [timeout(5)]) -> R = R0 ; R = timeout)
		),
		error(E, _),
		R = E).

facts(N, M, PI, Hs) :-
	actor_self(Me),
	actor_send(echo@N, facts(Me, M, PI)),
	PI = F/_,
	(actor_recv(facts(M, F, Hs0), [timeout(5)]) -> Hs = Hs0 ; Hs = timeout).

% With peers(...), plain ws:// goes only to loopback and named hosts.

insecure :-
	catch(node_connect('ws://10.255.255.1:3466/node'), error(E, context(_, Why)), true),
	say(insecure, E-Why).

% Past 40 terms a second, A's sends are dropped: of 300 at once, some arrive and not all, as many as the bucket held.

rate(C) :-
	forall(between(1, 300, _), actor_send(counter@C, x)),
	wait(1.5),
	count(C, counter, N),
	(integer(N), N > 0, N < 300 -> say(rate_limited, yes) ; say(rate_limited, N)).

await_node(N, Tries) :-
	(	catch(node_connect(N), _, fail) -> true
	;	Tries > 1 -> sleep(0.1), T1 is Tries - 1, await_node(N, T1)
	;	say(no_node, N), halt(1)
	).

recv(Pattern, R) :-
	(actor_recv(Pattern, [timeout(5)]) -> R = got ; R = timeout).

wait(Secs) :-
	\+ actor_recv('$never_sent', [timeout(Secs)]).

say(Label, X) :-
	format("~w: ~q~n", [Label, X]).
