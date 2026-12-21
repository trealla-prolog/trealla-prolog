% Not on D's modules(Names), so D refuses it.

:- module(boxoff, [go/1]).
:- use_module(library(actors)).
:- use_module(library(actors/webnodes)).
:- node_code(boxoff).

go(To) :- actor_send(To, went).
