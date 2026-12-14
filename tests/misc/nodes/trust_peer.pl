% Peer nodes for tests/misc/nodes_trust.sh. B, at port 3466, knows A by key k1 and trusts it. C, at port 3467, knows A
% by key k2 and restricts it: A may reach echo and counter, spawn worker/1 and lists:length/2, two at once, at 40 terms
% a second. secret counts what reaches it, for echo to report.

:- use_module(library(actors/webnodes)).
:- use_module(library(actors)).
:- use_module(library(lists)).

a('ws://127.0.0.1:3465/node').

peer(b) :-
	a(A),
	node_start([port(3466), name('ws://127.0.0.1:3466/node'), peers([peer(A, k1, trusted)]), tick(2)]),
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

counter(N) :-
	actor_recv(M),
	(	M = '$call'(From, get) -> actor_reply(From, N), counter(N)
	;	N1 is N + 1, counter(N1)
	).

worker(From) :-
	actor_self(Me),
	actor_send(From, started(Me)),
	worker_loop(From).

worker_loop(From) :-
	actor_recv(M),
	(	M == stop -> true
	;	M = echo(X) -> actor_send(From, echoed(X)), worker_loop(From)
	;	worker_loop(From)
	).
