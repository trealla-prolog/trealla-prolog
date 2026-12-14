% Peer nodes for tests/misc/nodes_groups.sh: B at port 3471, with no seeds, and C at port 3472, seeded by B. ctl
% makes members for A and reports what this node's groups hold.

:- use_module(library(actors/webnodes)).
:- use_module(library(actors)).
:- use_module(library(lists)).

peer(b) :-
	node_start([port(3471), name('ws://127.0.0.1:3471/node'), cookie(secret), tick(2)]),
	actor_spawn(ctl, _, [name(ctl)]),
	actor_recv(_).
peer(c) :-
	node_start([port(3472), name('ws://127.0.0.1:3472/node'), cookie(secret), tick(2), seeds(['ws://127.0.0.1:3471/node'])]),
	actor_spawn(ctl, _, [name(ctl)]),
	actor_recv(_).

ctl :-
	actor_recv(M),
	catch(ctl(M), E, (print_message(error, E))),
	ctl.

ctl(join(From, Group, Card)) :-
	actor_spawn(member, P),
	pg_join(Group, P, Card),
	actor_send(From, joined(Group, P)).
ctl(leave(From, Group, P)) :-
	pg_leave(Group, P),
	actor_send(From, left(Group)).
ctl(members(From, Group)) :-
	pg_members(Group, Ms),
	actor_send(From, members(Group, Ms)).
ctl(nodes(From)) :-
	nodes(Ns),
	sort(Ns, S),
	actor_send(From, nodes(S)).

member :-
	actor_recv(M),
	(M == stop -> true ; member).
