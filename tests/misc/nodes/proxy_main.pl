% Node A of tests/misc/nodes_proxy.sh, at ws://127.0.0.1:3458/node with tick(2): it reaches B (nodes/peer.pl), which
% listens at 127.0.0.1:3456/node, only through nginx at ws://127.0.0.1:3457/b/node, B's name. nginx closes a WebSocket
% idle for 4 s. A is given nginx's command line, to stop and start it. Pids are printed as pid@Node, as task ids vary.

:- use_module(library(actors/webnodes)).
:- use_module(library(actors)).
:- use_module(library(sockets)).
:- use_module(library(http/http_open)).
:- use_module(library(lists)).

a('ws://127.0.0.1:3458/node').
b('ws://127.0.0.1:3457/b/node').

main(Nginx) :-
	a(A), b(B),
	node_start([port(3458), name(A), cookie(secret), tick(2)]),
	actor_spawn(served, _, [name(asrv)]),
	await_node(B, 100),
	nodes(Ns),
	say(connected, Ns),
	sends(B),
	calls(A, B),
	spawns(B),
	idle(B),
	direct,
	origin,
	proxy_restart(B, Nginx).

% Sends both ways, and one that nginx passes on in pieces.

sends(B) :-
	actor_self(Me),
	actor_send(ctl@B, ping(Me, 1)),
	(actor_recv(pong(P, 1), [timeout(5)]) -> abstract(P, P1), say(pong, P1) ; say(pong, timeout)),
	big(60000, Big),
	actor_send(ctl@B, len(Me, Big)),
	(actor_recv(len(N), [timeout(5)]) -> say(big_send, N) ; say(big_send, timeout)).

calls(A, B) :-
	actor_self(Me),
	(catch(actor_call(srv@B, hi, R1, 5), error(E, _), R1 = E) -> true ; R1 = failed),
	say(call_b, R1),
	actor_send(ctl@B, call(Me, asrv@A, ping)),
	(actor_recv(b_called(R2), [timeout(5)]) -> say(call_from_b, R2) ; say(call_from_b, timeout)).

spawns(B) :-
	actor_self(Me),
	actor_spawn(actor_send(Me, hello), P, [node(B)]),
	abstract(P, P1),
	say(spawn_pid, P1),
	(actor_recv(hello, [timeout(5)]) -> say(spawned_sends, got) ; say(spawned_sends, timeout)).

% Ten seconds with nothing to send, longer than nginx keeps an idle WebSocket: the ticks keep it open.

idle(B) :-
	actor_self(Me),
	node_monitor(B),
	(actor_recv(nodedown(B), [timeout(10)]) -> say(idle_10s, nodedown) ; say(idle_10s, kept)),
	actor_send(ctl@B, ping(Me, 2)),
	(actor_recv(pong(_, 2), [timeout(5)]) -> say(idle_then_pong, got) ; say(idle_then_pong, timeout)).

% B's own address behind nginx is one of its URLs too, as 127.0.0.1 at the port it listens on, so a dial there
% reaches B, and A keeps the one connection it has.

direct :-
	catch((node_connect('ws://127.0.0.1:3456/node'), R = connected), error(F, _), R = F),
	say(direct_dial, R),
	nodes(Ns),
	say(nodes_after_direct, Ns).

% A browser's upgrade through nginx still carries its Origin, which B refuses.

origin :-
	http_open('http://127.0.0.1:3457/b/node', S, [status_code(Status), connection('Upgrade'),
		request_header('Upgrade'=websocket), request_header('Sec-WebSocket-Key'='dGhlIHNhbXBsZSBub25jZQ=='),
		request_header('Sec-WebSocket-Version'='13'), request_header('Sec-WebSocket-Protocol'='tpl-node.2'),
		request_header('Origin'='http://example.com')]),
	close(S),
	say(origin_via_proxy, Status).

% nginx stopped: B is down. Started again: the next send dials B through it.

proxy_restart(B, Nginx) :-
	actor_self(Me),
	format(atom(Stop), "~w -s stop", [Nginx]),
	shell(Stop),
	(actor_recv(nodedown(B), [timeout(10)]) -> say(proxy_stopped, nodedown) ; say(proxy_stopped, timeout)),
	await_closed(3457, 100),
	shell(Nginx),
	actor_send(ctl@B, ping(Me, 3)),
	(actor_recv(pong(_, 3), [timeout(15)]) -> say(proxy_restarted_pong, got) ; say(proxy_restarted_pong, timeout)),
	nodes(Ns),
	say(nodes_after_restart, Ns).

served :-
	actor_recv(M),
	(M = '$call'(F, Req) -> actor_reply(F, got(Req)) ; true),
	served.

% Helpers...

await_node(N, Tries) :-
	(	catch(node_connect(N), _, fail) -> true
	;	Tries > 1 -> sleep(0.1), T1 is Tries - 1, await_node(N, T1)
	;	say(no_node, N), halt(1)
	).

await_closed(Port, Tries) :-
	(	\+ catch(socket_client_open('127.0.0.1':Port, S, []), _, fail) -> true
	;	close(S), Tries > 1 -> wait(0.1), T1 is Tries - 1, await_closed(Port, T1)
	;	say(still_open, Port), halt(1)
	).

% Waits while this thread's tasks run, which sleep/1 in the main query doesn't let them.

wait(Secs) :-
	\+ actor_recv('$never_sent', [timeout(Secs)]).

big(N, Big) :-
	length(L, N),
	maplist(=(a), L),
	atom_chars(Big, L).

abstract(T0, T) :-
	(	var(T0) -> T = T0
	;	T0 = X@N, integer(X) -> T = pid@N
	;	compound(T0) -> T0 =.. [F|As0], maplist(abstract, As0, As), T =.. [F|As]
	;	T = T0
	).

say(Label, X) :-
	format("~w: ~q~n", [Label, X]).
