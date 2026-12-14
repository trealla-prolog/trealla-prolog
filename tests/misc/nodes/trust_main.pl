% Node A of tests/misc/nodes_trust.sh, at ws://127.0.0.1:3465/node, with no cookie: B by key k1, and C, matched by a
% pattern, by k2. B trusts A; C restricts it (nodes/trust_peer.pl). Closing the gaps, 1, of docs/web-actors.md.

:- use_module(library(actors/webnodes)).
:- use_module(library(actors)).
:- use_module(library(sockets)).
:- use_module(library(lists)).

a('ws://127.0.0.1:3465/node').
b('ws://127.0.0.1:3466/node').
c('ws://127.0.0.1:3467/node').

main :-
	a(A), b(B), c(C),
	node_start([port(3465), name(A), tick(2), peers([peer(B, k1, trusted), peer('ws://127.0.0.1:3467/*', k2, trusted)])]),
	await_node(B, 100),
	await_node(C, 100),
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
	insecure,
	rate(C),
	halt.

% B trusts A: any goal spawns there.

trusted(B) :-
	actor_self(Me),
	actor_spawn(actor_send(Me, hello), _, [node(B)]),
	recv(hello, R),
	say(trusted_spawn, R).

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
