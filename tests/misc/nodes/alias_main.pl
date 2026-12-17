% Node A for tests/misc/nodes_alias_dials.sh: in each round two dials at once to B, the first through a proxy that
% holds A's bytes back 0.5 s, so it is past its challenge from about 0.5 s to about 1 s, and the second by localhost
% at 0.75 s, which stops at its challenge and waits for the first. B lists the proxy on 3735 as its own, so in round
% one the first connects and the second uses its connection; it doesn't list the one on 3736, so in round two the
% first is refused after its reply and the second dials again. Either way one connection is left on each side with
% no node down. If the dials don't overlap, as on a slow host, the second finds the first's connection in, or none
% where B refused the first, so the output is the same.

:- use_module(library(actors/webnodes)).
:- use_module(library(actors)).
:- use_module(library(lists)).
:- use_module(library(sockets)).

b('ws://127.0.0.1:3734/node').

main :-
	node_start([port(3733), name('ws://127.0.0.1:3733/node'), cookie(secret), tick(2)]),
	proxy_on(3735),
	proxy_on(3736),
	await_port(3734, 100),
	monitor_nodes(true),
	round(listed, 'ws://127.0.0.1:3735/node'),
	b(B),
	node_disconnect(B),
	wait(0.5),
	drain(_),
	round(unlisted, 'ws://127.0.0.1:3736/node'),
	halt.

% Node down counts are since the start, so round two's include the disconnect between the rounds, one on each side.

round(Label, Via) :-
	b(B),
	actor_self(Me),
	actor_spawn(dialler(Me, Via), _),
	wait(0.75),
	actor_spawn(dialler(Me, 'ws://localhost:3734/node'), _),
	dialled(R1),
	dialled(R2),
	msort([R1, R2], Rs),
	say(Label, dials, Rs),
	wait(0.5),
	drain(Es),
	say(Label, events_on_a, Es),
	nodes(Ns),
	say(Label, nodes_on_a, Ns),
	webnodes:downs_of(B, DA),
	say(Label, downs_on_a, DA),
	actor_send(ctl@B, nodes(Me)),
	(actor_recv(nodes(NsB), [timeout(5)]) -> say(Label, nodes_on_b, NsB) ; say(Label, nodes_on_b, timeout)),
	actor_send(ctl@B, downs(Me)),
	(actor_recv(downs(DB), [timeout(5)]) -> say(Label, downs_on_b, DB) ; say(Label, downs_on_b, timeout)).

dialler(Me, U) :-
	catch((node_connect(U), R = ok), error(E, _), R = E),
	actor_send(Me, dialled(R)).

dialled(R) :-
	(actor_recv(dialled(R0), [timeout(15)]) -> R = R0 ; R = timeout).

drain(Es) :-
	(actor_recv(E, [timeout(0)]) -> Es = [E|Es1], drain(Es1) ; Es = []).

% Each connection to a proxy is piped to B; what the client sends is held back 0.5 s, what B sends passes at once.
% Nothing is closed, as a thread may be reading the stream, and halt ends them all.

proxy_on(Port) :-
	socket_server_open('127.0.0.1':Port, S, [type(binary)]),
	thread_create(proxy(S, 3734, 0.5), _, [detached(true)]).

proxy(S, To, Secs) :-
	socket_server_accept(S, _, C, [type(binary)]),
	socket_client_open('127.0.0.1':To, U, [type(binary)]),
	thread_create(pipe(U, C), _, [detached(true)]),
	thread_create(held(U), Held, [detached(true)]),
	thread_create(stamp(C, Held, Secs), _, [detached(true)]),
	proxy(S, To, Secs).

pipe(In, Out) :-
	catch(pipe_(In, Out), _, true).

pipe_(In, Out) :-
	get_byte(In, B),
	(	B == -1 -> true
	;	put_byte(Out, B), flush_output(Out), pipe_(In, Out)
	).

% Each byte is stamped with when it is due as it arrives, and sent when that comes.

stamp(In, Held, Secs) :-
	catch(stamp_(In, Held, Secs), _, true),
	thread_send_message(Held, eof).

stamp_(In, Held, Secs) :-
	get_byte(In, B),
	(	B == -1 -> true
	;	get_time(T), Due is T + Secs, thread_send_message(Held, b(B, Due)), stamp_(In, Held, Secs)
	).

held(Out) :-
	thread_get_message(M),
	(	M = b(B, Due) ->
		get_time(T),
		(Due > T -> Wait is Due - T, sleep(Wait) ; true),
		catch((put_byte(Out, B), flush_output(Out)), _, true),
		held(Out)
	;	true
	).

await_port(Port, Tries) :-
	(	catch(socket_client_open('127.0.0.1':Port, S, []), _, fail) -> close(S)
	;	Tries > 1 -> sleep(0.1), T1 is Tries - 1, await_port(Port, T1)
	;	format("no port ~w~n", [Port]), halt(1)
	).

% Waits while this thread's tasks run, which sleep/1 in the main query doesn't let them.

wait(Secs) :-
	\+ actor_recv('$never_sent', [timeout(Secs)]).

say(Label, What, X) :-
	format("~w ~w: ~q~n", [Label, What, X]).
