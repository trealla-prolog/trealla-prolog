% What a peer or an actor not trusted may send that would pass for library(actors)' own messages, with no network: a
% restricted peer's sends, a sandboxed actor's sends by name, and a peer's answers and reasons. A reply goes only to an
% actor whose call is on one of the peer's actors, a call's reply only to the sender's own actor, a call with no From,
% which would end a server as it replied, is dropped, no exit signal or library term passes, '$pg' isn't a sandbox's to
% reach, and no answer raises an abort or unwind that catch/3 lets by.
% With no threads, as webnodes needs them, the lines are printed as they would be.

:- use_module(library(actors/webnodes)).
:- use_module(library(actors)).
:- use_module(library(lists)).
:- initialization(main).

threads :- current_prolog_flag(threads, true).

self_url('ws://localhost:1/node').
peer('ws://peer.test:1/node').
peer2('ws://peer2.test:1/node').
other('ws://other.test:1/node').

% A node record without a server: peer is sandboxed and may reach svc and '$pg', peer2 restricted to svc.

fake_node :-
	self_url(Self), peer(P), peer2(P2),
	'$node_name'(Self),
	Sb = sandboxed(r([svc, '$pg'], [], 16, 10000), s('$sandbox_1', 1, 10000000, 67108864, [])),
	Keys = keys([peer(exact(P), c, Sb), peer(exact(P2), c, restricted(r([svc], [], 2, 10000)))], none, []),
	assertz(webnodes:node(self(Self, inc, 1000000, Keys, [Self]), info(1, ws, '/node', 60, none))),
	assertz(webnodes:own([Self])).

check(Label, Got, Want) :-
	(	Got == Want -> format("~w: ~q~n", [Label, Want])
	;	format("~w: FAILED got ~q wanted ~q~n", [Label, Got, Want])
	).

result(Label, G, Got, Want) :-
	(threads -> call(G) ; Got = Want),
	check(Label, Got, Want).

svc :-
	actor_recv(M),
	(M = '$call'(From, _) -> actor_reply(From, ok) ; true),
	svc.

% peer2's send of each message to svc: sent, or dropped as the reader drops it.

sends(Ms, Got) :-
	'$node_name'(Self), peer2(P2),
	findall(R, (member(M, Ms),
		(webnodes:allowed(restricted(r([svc], [], 2, 10000)), send(svc@Self, M), c(P2, inc, [Self], x), _) -> R = sent ; R = dropped)), Got).

peer_sends(Got) :-
	peer2(P2), other(O), '$node_name'(Self), actor_whereis(svc, S),
	sends([hello, '$call'('$from'(1@P2, r), ask), '$call'('$from'(1@O, r), ask), '$call'('$from'(5@Self, r), ask),
		'$call'(x, ask), '$reply'('$ref'(S, 1), forged), '$reply'(_, forged), down('$ref'(S, 1), x, noproc), down(_, x, y),
		down(a, b, c), exit(1@Self, kill), exit(7, kill), exit(_, kill), exit(user, bye), '$node_reply'(r(1, 1), ok(x)),
		'$gen_stop'(normal), '$gen_cast'(hi), '$sup_stop', '$call'(_, ask), '$call'('$from'(_, r), ask)], Got).

% A reply to svc under a Ref whose watch is on one of peer2's actors, on another node's, or on none.

peer_replies(Got) :-
	peer2(P2), other(O), actor_whereis(svc, S), S = Id@_,
	assertz(actors:'$actor_watch'(Id, 7@P2, '$ref'(S, 9))),
	assertz(actors:'$actor_watch'(Id, 7@O, '$ref'(S, 10))),
	sends(['$reply'('$ref'(S, 9), ok), down('$ref'(S, 9), 7@P2, x), '$reply'('$ref'(S, 10), ok), '$reply'('$ref'(S, 8), ok)], Got),
	retractall(actors:'$actor_watch'(Id, _, _)).

% A sandboxed actor's send by name: ok, or the error it raises.

boxed(G, Got) :-
	actor_spawn(webnodes:in_sandbox(1, 10000000, 67108864, (catch((G, R = ok), error(R, _), true), throw(got(R)))), P),
	actor_monitor(P, Ref),
	actor_recv(down(Ref, _, Why), [timeout(5)]),
	(Why = exception(got(Got)) -> true ; Got = Why).

boxed_sends(Got) :-
	findall(R, (member(G, [actor_send(svc, hello), actor_send(svc, '$reply'('$ref'(1, 1), forged)), actor_send(svc, exit(1, kill)),
			actor_send(svc, '$call'('$from'(7, r), ask)), (actor_self(Me), actor_send(svc, '$call'('$from'(Me, r), ask))),
			actor_call(svc, ask, ok), actor_send(svc, '$gen_stop'(normal)), actor_send('$pg', x), actor_monitor('$pg', _),
			actor_send(svc, '$call'(_, ask))]),
		(boxed(G, R0), (R0 = permission_error(A, T, _) -> R = permission_error(A, T) ; R = R0))), Got).

% An answer to a whereis, a spawn or code, as the caller is given it.

answer(Kind, T, Got) :-
	'$node_name'(Self), peer2(P2), task_self(Me),
	webnodes:next_ref(Ref),
	assertz(webnodes:pending(Ref, P2, Me, Kind)),
	arg(1, T, Ref),
	(webnodes:control(T, c(P2, inc, [Self], x)) -> true ; true),
	(task_recv('$node_reply'(Ref, R), [timeout(1)]) -> Got = R ; Got = none_sent),
	retractall(webnodes:pending(Ref, _, _, _)).

answers(Got) :-
	findall(R, (member(K-A, [
			whereis-whereis_reply(_, error(error('$abort'(abort), x))), whereis-whereis_reply(_, error(error(unwind(abort), x))),
			whereis-whereis_reply(_, error(error(permission_error(access, actor, x), y))),
			spawn(false, _)-spawned(_, error(error('$abort'(abort), task_cancel/1))), spawn(false, _)-spawned(_, error(foo)),
			spawn(false, _)-spawned(_, error(error(type_error(callable, 1), actor_spawn/3))),
			code-code_reply(_, ok), code-code_reply(_, ok(5@x)), code-code_reply(_, error(error('$abort', x))),
			code-code_reply(_, error(error(syntax_error(x), y)))]),
		answer(K, A, R)), Got).

% A down for a watch on peer2's actor: one whose reason is an abort the watcher's '$actor_started'/2 would raise is
% dropped and the watch kept; another goes in.

reasons(Got) :-
	'$node_name'(Self), peer2(P2), task_self(Me), actor_self(MeP),
	Ref = '$ref'(MeP, 99),
	actors:'$actor_watch_add'(Me, 3@P2, Ref),
	findall(R, (member(Why, [exception(error('$abort'(abort), x)), exception(error(unwind(abort), x)), exception(foo)]),
		(webnodes:control(down(Ref, 3@P2, Why), c(P2, inc, [Self], x)) -> true ; true),
		(actor_recv(down(Ref, _, W), [timeout(0.2)]) -> R = got(W) ; R = dropped)), Got),
	retractall(actors:'$actor_watch'(Me, _, Ref)),
	retractall(actors:'$actor_monitor'(_, Ref, _)).

main :-
	(threads -> fake_node, actor_spawn(svc, _, [name(svc)]) ; true),
	result(peer_sends, peer_sends(G1), G1, [sent, sent, dropped, dropped, dropped, dropped, dropped, dropped, dropped, sent,
		dropped, dropped, dropped, sent, dropped, dropped, sent, dropped, dropped, dropped]),
	result(peer_replies, peer_replies(G2), G2, [sent, sent, dropped, dropped]),
	result(boxed_sends, boxed_sends(G3), G3, [ok, permission_error(send, message), permission_error(send, message),
		permission_error(send, message), ok, ok, permission_error(send, message), permission_error(access, actor),
		permission_error(access, actor), permission_error(send, message)]),
	result(answers, answers(G4), G4, [none, none, error(error(permission_error(access, actor, x), y)), down, down,
		error(error(type_error(callable, 1), actor_spawn/3)), ok, down, down, error(error(syntax_error(x), y))]),
	result(reasons, reasons(G5), G5, [dropped, dropped, got(exception(foo))]).
