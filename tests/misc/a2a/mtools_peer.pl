% Peers for tests/misc/a2a_member_tools.sh: B (port 3725) and A trust each other, and C (3726) trusts A, which
% restricts it. ctl on each makes members for A.

:- use_module(library(actors/webnodes)).
:- use_module(library(actors)).
:- use_module(library(lists)).
:- consult(mtools_members).

a('ws://127.0.0.1:3720/node').

peer(b) :- a(A), node_start([port(3725), name('ws://127.0.0.1:3725/node'), tick(2), peers([peer(A, k1, trusted)])]), ctl_loop.
peer(c) :- a(A), node_start([port(3726), name('ws://127.0.0.1:3726/node'), tick(2), peers([peer(A, k2, trusted)])]), ctl_loop.

ctl_loop :-
	actor_spawn(ctl, _, [name(ctl)]),
	actor_recv(_).

ctl :-
	actor_recv(M),
	catch(ctl(M), E, print_message(error, E)),
	ctl.

ctl(join(Group, Name, Mode, Card)) :-
	actor_spawn(tworker(Name, Mode), P),
	pg_join(Group, P, Card),
	a(A),
	actor_send('@'(test, A), joined(Name)).
