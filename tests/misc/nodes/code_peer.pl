% Peer nodes for tests/misc/nodes_code.sh. B, at port 3476, trusts A by key k1 and holds its own clash and mine. C, at
% port 3477, restricts A by key k2 to spawning shipped:ping/1. D, at port 3478, trusts A by key k3 and speaks only
% tpl-node.1.

:- use_module(library(actors/webnodes)).
:- use_module(library(actors)).
:- use_module(library(lists)).
:- use_module('code_b/clash').
:- use_module('code_b/mine').

:- dynamic(loaded/1).

a('ws://127.0.0.1:3475/node').

peer(b) :-
	a(A),
	node_start([port(3476), name('ws://127.0.0.1:3476/node'), peers([peer(A, k1, trusted)]), tick(2)]),
	actor_recv(_).
peer(c) :-
	a(A),
	node_start([port(3477), name('ws://127.0.0.1:3477/node'), tick(2),
		peers([peer(A, k2, restricted([entry_points([shipped:ping/1])]))])]),
	actor_recv(_).
peer(d) :-
	a(A),
	retract(webnodes:dialect('tpl-node.2')),
	node_start([port(3478), name('ws://127.0.0.1:3478/node'), peers([peer(A, k3, trusted)]), tick(2)]),
	actor_recv(_).

% What B loaded from A, each once, and whether its user module sees it.

report(To) :-
	findall(M, loaded(M), L),
	(catch(twice(1, _), _, fail) -> I = imported ; I = not_imported),
	actor_send(To, report(L, I)).
