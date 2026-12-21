% On D's list, but its directive runs a goal, which a sandboxed text may not, so D refuses it.

:- module(boxsets, [go/1]).
:- use_module(library(actors)).
:- use_module(library(actors/webnodes)).
:- node_code(boxsets).
:- dynamic(count/1).
:- assertz(count(0)).

go(To) :- count(N), actor_send(To, count(N)).
