% Peers for tests/misc/a2a_groups.sh: B (port 3705) and A trust each other, B taking messages of at most 2000 bytes,
% C (3706) trusts A, which restricts it, and D (3707) restricts A, which trusts it. ctl on each makes members for A.

:- use_module(library(actors/webnodes)).
:- use_module(library(actors)).
:- use_module(library(lists)).
:- consult(groups_members).

a('ws://127.0.0.1:3700/node').

peer(b) :-
	a(A),
	node_start([port(3705), name('ws://127.0.0.1:3705/node'), tick(2), max_message_size(2000), peers([peer(A, k1, trusted)])]),
	ctl_loop.
peer(c) :- a(A), node_start([port(3706), name('ws://127.0.0.1:3706/node'), tick(2), peers([peer(A, k2, trusted)])]), ctl_loop.
peer(d) :-
	a(A),
	node_start([port(3707), name('ws://127.0.0.1:3707/node'), tick(2), peers([peer(A, k3, restricted([names(['$pg', ctl])]))])]),
	ctl_loop.

ctl_loop :-
	actor_spawn(ctl, _, [name(ctl)]),
	actor_recv(_).

ctl :-
	actor_recv(M),
	catch(ctl(M), E, print_message(error, E)),
	ctl.

ctl(join(Group, Name, Mode)) :-
	actor_spawn(worker(Name, Mode), P),
	pg_join(Group, P, []),
	a(A),
	actor_send('@'(test, A), joined(Name)).
