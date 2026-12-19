% Sent to node D by tests/misc/nodes/trust_main.pl, which D sandboxes: its dependency boxhelp first, both on D's
% modules(Names). On D it runs in the sandbox, its facts its own, D's out of reach.

:- module(boxed, [run/1, wipe/1, peek/1, spin/1, op(700, xfx, ===>)]).
:- use_module(library(actors)).
:- use_module(library(actors/webnodes)).
:- use_module(boxhelp).
:- node_code(boxed).

run(To) :-
	triple(7, X),
	actor_send(To, ran(X ===> done)).

wipe(To) :-
	retractall(ledger(_)),
	actor_send(To, wiped).

peek(To) :-
	(clause(ledger(X), true) -> R = X ; R = none),
	actor_send(To, peeked(R)).

spin(To) :-
	actor_send(To, spinning),
	spin.

spin :- spin.
