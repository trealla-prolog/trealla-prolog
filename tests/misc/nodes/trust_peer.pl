% Peer nodes for tests/misc/nodes_trust.sh. B, at port 3466, knows A by key k1 and trusts it. C, at port 3467, knows A
% by key k2 and restricts it: A may reach echo and counter, spawn worker/1 and lists:length/2, two at once, at 40 terms
% a second. secret counts what reaches it, for echo to report. D, at port 3469, knows A by key k3 and sandboxes it: A
% may reach echo, spawn worker/1, report_tag/1, spin/1 and chew/2, and any goal safe_goal/1 passes in '$sandbox_1',
% three at once, each with 20,000,000 inferences a message and 10 MB, and send boxed, boxhelp, boxbad and boxsets. ledger/1, wipe/0 and vault, a name not on A's
% list, are D's own, for a sandboxed goal not to reach. B and D trust each other by key k4.

:- use_module(library(actors/webnodes)).
:- use_module(library(actors)).
:- use_module(library(lists)).

a('ws://127.0.0.1:3465/node').
b('ws://127.0.0.1:3466/node').
d('ws://127.0.0.1:3469/node').

peer(b) :-
	a(A), d(D),
	node_start([port(3466), name('ws://127.0.0.1:3466/node'), peers([peer(A, k1, trusted), peer(D, k4, trusted)]), tick(2)]),
	actor_spawn(echo, _, [name(echo)]),
	actor_recv(_).
peer(c) :-
	a(A),
	node_start([port(3467), name('ws://127.0.0.1:3467/node'), tick(2),
		peers([peer(A, k2, restricted([names([echo, counter]), entry_points([worker/1, lists:length/2]), max_spawns(2),
			max_rate(40)]))])]),
	actor_spawn(echo, _, [name(echo)]),
	actor_spawn(counter(0), _, [name(counter)]),
	actor_spawn(counter(0), _, [name(secret)]),
	actor_recv(_).
peer(d) :-
	a(A), b(B),
	node_start([port(3469), name('ws://127.0.0.1:3469/node'), tick(2),
		peers([peer(A, k3, sandboxed([names([echo]), entry_points([worker/1, report_tag/1, spin/1, chew/2]), max_spawns(3),
			budget(20000000), memory(10000000), modules([boxed, boxhelp, boxbad, boxsets])])), peer(B, k4, trusted)])]),
	actor_spawn(echo, _, [name(echo)]),
	actor_spawn(counter(0), _, [name(vault)]),
	actor_recv(_).

:- dynamic(ledger/1).
ledger(1).

wipe :- retractall(ledger(_)).

echo :-
	actor_recv(M),
	echo(M),
	echo.

echo(ping(From, X)) :-
	actor_self(Me),
	actor_send(From, pong(Me, X)).
echo(count(From, Name)) :-
	actor_call(Name, get, N),
	actor_send(From, count(Name, N)).
echo('$call'(From, Req)) :-
	actor_reply(From, echoed(Req)).
echo(groups(From)) :-
	pg_groups(Gs),
	actor_send(From, groups(Gs)).
echo(safe(From, G)) :-
	catch((sandbox:safe_goal(G) -> R = safe ; R = failed), error(E, _), R = E),
	actor_send(From, safe(R)).
echo(facts(From, M, F/N)) :-
	functor(H, F, N),
	findall(H, catch(M:H, _, fail), Hs),
	actor_send(From, facts(M, F, Hs)).

counter(N) :-
	actor_recv(M),
	(	M = '$call'(From, get) -> actor_reply(From, N), counter(N)
	;	N1 is N + 1, counter(N1)
	).

worker(From) :-
	actor_self(Me),
	actor_send(From, started(Me)),
	worker_loop(From).

report_tag(From) :-
	'$task_sandbox'(T),
	actor_send(From, tag(T)).

% For D's limits: spin/1 tells From it runs and never stops; chew/2 works K steps for each message till stop.

spin(From) :-
	actor_send(From, spinning),
	spin.

spin :- spin.

chew(From, K) :-
	actor_send(From, chewing),
	chew_loop(K).

chew_loop(K) :-
	actor_recv(M),
	(	M == stop -> true
	;	work(K), chew_loop(K)
	).

work(0) :- !.
work(N) :- N1 is N - 1, work(N1).

worker_loop(From) :-
	actor_recv(M),
	(	M == stop -> true
	;	M = echo(X) -> actor_send(From, echoed(X)), worker_loop(From)
	;	worker_loop(From)
	).
