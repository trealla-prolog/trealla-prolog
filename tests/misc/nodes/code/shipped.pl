% Sent to node B by tests/misc/nodes/code_main.pl, its dependency helper first; libraries aren't sent.

:- module(shipped, [worker/1, ping/1]).
:- use_module(library(actors)).
:- use_module(library(actors/webnodes)).
:- use_module(library(lists)).
:- use_module(helper).
:- node_code(shipped).
:- op(700, xfx, ===>).
:- assertz(user:loaded(shipped)).

worker(To) :-
	twice(21, X),
	sum_list([X, 0], Y),
	actor_send(To, worked(Y ===> done)).

ping(To) :- actor_send(To, pong).
