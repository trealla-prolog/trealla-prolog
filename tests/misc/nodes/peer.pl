% A peer node for tests/misc/nodes.sh, at ws://127.0.0.1:Port/node with tick(2) and a 100000-byte limit: ctl answers
% node A's requests, and sink counts what it is sent.

:- use_module(library(actors/webnodes)).
:- use_module(library(actors)).
:- use_module(library(lists)).

peer(Port, Cookie) :-
	format(atom(Name), "ws://127.0.0.1:~d/node", [Port]),
	node_start([port(Port), name(Name), cookie(Cookie), tick(2), max_message_size(100000)]),
	actor_spawn(ctl, _, [name(ctl)]),
	actor_spawn(sink(0), _, [name(sink)]),
	actor_recv(_).

ctl :-
	actor_recv(M),
	ctl(M),
	ctl.

ctl(ping(From, X)) :-
	actor_self(Me),
	actor_send(From, pong(Me, X)).
ctl(len(From, A)) :-
	atom_length(A, N),
	actor_send(From, len(N)).
ctl(flood(From, N)) :-
	forall(between(1, N, I), actor_send(From, flood(I))),
	actor_send(From, flood_done).
ctl(busy(Secs, From)) :-		% the thread's tasks aren't time-sliced, so nothing else of this thread runs meanwhile
	get_time(T0),
	End is T0 + Secs,
	busy_until(End),
	actor_send(From, busy_done).

busy_until(End) :-
	get_time(Now),
	(Now >= End -> true ; busy_until(End)).

sink(N) :-
	actor_recv(M),
	(	M = item(_) -> N1 is N + 1, sink(N1)
	;	M = count(From) -> actor_send(From, count(N)), sink(N)
	;	sink(N)
	).
