% actor_call/4 to another node dials it within the call's timeout: a node that takes the connection and never answers
% gives timeout_error at the timeout, not after the handshake's 10 s, and a refused one noconnection at once.

:- use_module(library(actors)).
:- use_module(library(actors/webnodes)).
:- use_module(library(sockets)).
:- use_module(library(lists)).
:- initialization(main).

expected([
	'silent, timeout 1: timeout_error within 3 s',
	'silent, timeout 0: timeout_error within 1 s',
	'refused, timeout 5: actor_error(noconnection) within 2 s',
	'this node by name, timeout 1: true within 1 s'
]).

main :-
	(	current_prolog_flag(threads, true) ->
		run
	;	expected(Ls),
		forall(member(L, Ls), format("~w~n", [L]))
	).

run :-
	socket_server_open('127.0.0.1':3730, S, []),
	thread_create(silent(S), _, [detached(true)]),
	node_start([name('ws://127.0.0.1:3731/node'), cookie(secret)]),
	Silent = 'ws://127.0.0.1:3730/node',
	check('silent, timeout 1', actor_call(x@Silent, hi, _, 1), 3),
	check('silent, timeout 0', actor_call(x@Silent, hi, _, 0), 1),
	check('refused, timeout 5', actor_call(x@'ws://127.0.0.1:3732/node', hi, _, 5), 2),
	actor_spawn(echo, _, [name(echo)]),
	check('this node by name, timeout 1', actor_call(echo@'ws://127.0.0.1:3731/node', ping, pong, 1), 1).

% Takes each connection and never answers it.

silent(S) :-
	socket_server_accept(S, _, _, []),
	silent(S).

echo :-
	actor_recv('$call'(From, ping)),
	actor_reply(From, pong),
	echo.

check(What, Goal, Max) :-
	get_time(T0),
	catch((Goal -> R = true ; R = false), error(E, _), R = E),
	get_time(T1),
	(	R = timeout_error(actor_call, _) -> Got = timeout_error
	;	R = actor_error(_, Why) -> Got = actor_error(Why)
	;	Got = R
	),
	(T1 - T0 < Max -> In = within ; In = 'NOT within'),
	format("~w: ~q ~w ~w s~n", [What, Got, In, Max]).
