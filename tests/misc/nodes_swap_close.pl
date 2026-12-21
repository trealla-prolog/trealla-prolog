% A duplicate close that beats this node's side of the connection the peer kept: A dials F, which holds its ack back,
% and F dials A and closes that one as a duplicate. A waits for its dial, which swaps the closed one out with no node
% down; if F refuses the dial instead, or closes its own for another reason, the closed one goes down at once.

:- use_module(library(actors/webnodes)).
:- use_module(library(actors)).
:- use_module(library(http/thread_httpd)).
:- use_module(library(http/http_dispatch)).
:- use_module(library(http/http_open)).
:- use_module(library(http/websocket)).
:- use_module(library(sockets)).

:- initialization(main).

:- dynamic(main_thread/1).
:- dynamic(f_inc/1).

:- http_handler(root(f), f_upgrade, []).

a('ws://127.0.0.1:3738/node').		% greater than F's name, so both sides keep the connection A dialled
f('ws://127.0.0.1:3737/f').

main :-
	(	current_prolog_flag(threads, true) -> run
	;	forall(want(L), writeln(L))
	).

want('held_dial_downs: 0').
want('held_dial_connect: ok').
want('held_dial_after: []').
want('held_dial_kept: dialled_by_a').
want('held_dial_closed: [nodedown]').
want('other_close_downs: 1').
want('other_close_connect: ok').
want('other_close_after: [nodedown,nodeup]').
want('other_close_kept: dialled_by_a').
want('other_close_closed: [nodedown]').
want('refused_dial_connect: refused').
want('refused_dial_downs: 1').
want('refused_dial_after: [nodedown]').
want('refused_dial_prompt: yes').

run :-
	thread_self(Me),
	assertz(main_thread(Me)),
	a(A),
	f(F),
	node_start([port(3738), name(A), cookie(secret)]),
	thread_create(http_server(http_dispatch, [port(3737)]), _, [detached(true)]),
	await_port(3737, 100),
	webnodes:incarnation(Inc),
	assertz(f_inc(Inc)),
	monitor_nodes(true),
	held_dial(F, "duplicate", held_dial),
	held_dial(F, "bye", other_close),
	refused_dial(F),
	node_stop.

% F acks A's dial after closing its own with Text: as a duplicate, A keeps its dial's connection with no node down and
% no second nodeup; otherwise the closed one goes down at once.

held_dial(F, Text, L) :-
	webnodes:downs_of(F, D0),
	start(F, FA, WS),
	catch(ws_send(WS, close(1000, Text)), _, true),
	sleep(0.5),
	webnodes:downs_of(F, D1),
	Downs is D1 - D0,
	say(L-downs, Downs),
	thread_send_message(FA, acked),
	from_f(dialled(R)),
	say(L-connect, R),
	sleep(0.3),
	node_msgs(Ms),
	say(L-after, Ms),
	(webnodes:conn(F, _, _, _, _, true) -> Kept = dialled_by_a ; Kept = other),
	say(L-kept, Kept),
	thread_send_message(FA, close),
	(actor_recv(nodedown(_), [timeout(5)]) -> Ms2 = [nodedown] ; Ms2 = []),
	say(L-closed, Ms2).

% F refuses A's dial after closing its own: the closed one goes down as the dial ends, not after a wait.

refused_dial(F) :-
	webnodes:downs_of(F, D0),
	start(F, FA, WS),
	catch(ws_send(WS, close(1000, "duplicate")), _, true),
	sleep(0.5),
	get_time(T0),
	thread_send_message(FA, refused),
	from_f(dialled(R)),
	(R = refused(_) -> R1 = refused ; R1 = R),
	say(refused_dial_connect, R1),
	(actor_recv(nodedown(_), [timeout(25)]) -> Ms = [nodedown] ; Ms = []),
	get_time(T1),
	webnodes:downs_of(F, D1),
	Downs is D1 - D0,
	say(refused_dial_downs, Downs),
	node_msgs(Ms1),
	append(Ms, Ms1, Ms2),
	say(refused_dial_after, Ms2),
	(T1 - T0 < 5 -> Prompt = yes ; Prompt = no),
	say(refused_dial_prompt, Prompt).

% A dials F, which answers its reply with nothing yet (FA, its handler's thread); then F dials A, which registers it.

start(F, FA, WS) :-
	thread_create(dial_f(F), _, [detached(true)]),
	from_f(reply(FA)),
	f_dial(F, WS),
	(actor_recv(nodeup(_), [timeout(5)]) -> true ; say(nodeup, none)).

dial_f(F) :-
	catch(node_connect(F), E, true),
	(	var(E) -> R = ok
	;	E = error(_, context(_, Why)) -> R = refused(Why)
	;	R = E
	),
	tell_main(dialled(R)).

f_dial(F, WS) :-
	a(A),
	f_inc(Inc),
	webnodes:dialects(Ds),
	http_open_websocket(A, WS, [subprotocols(Ds)]),
	webnodes:read_frame(WS, term(challenge(AName, AInc, AMax, Na))),
	webnodes:incarnation(Nc),
	webnodes:mac(secret, connect, data(AName, AInc, AMax, F, Inc, 16777216, A, Na, Nc), MacC),
	webnodes:write_frame(WS, infinite, reply(F, Inc, 16777216, A, Nc, MacC), test),
	webnodes:read_frame(WS, term(ack(_))).

% F's accepting side: the challenge, then the ack or a refusal as main says; an acked one ticks and closes when told.

f_upgrade(Request) :-
	webnodes:dialects(Ds),
	http_upgrade_to_websocket(f_accept, [subprotocols(Ds), guarded(false)], Request).

f_accept(WS) :-
	f(F),
	f_inc(Inc),
	webnodes:incarnation(Na),
	webnodes:write_frame(WS, infinite, challenge(F, Inc, 16777216, Na), test),
	webnodes:read_frame(WS, term(reply(AName, AInc, AMax, U, Nc, _))),
	thread_self(Me),
	tell_main(reply(Me)),
	thread_get_message(How),
	(	How == acked ->
		webnodes:mac(secret, accept, data(F, Inc, 16777216, AName, AInc, AMax, U, Na, Nc), MacA),
		webnodes:write_frame(WS, infinite, ack(MacA), test),
		webnodes:write_frame(WS, infinite, tick(60000), test),
		thread_get_message(close),
		catch(ws_send(WS, close(1000, "bye")), _, true)
	;	catch(ws_send(WS, close(1008, "refused")), _, true)
	),
	catch(close(WS), _, true).

node_msgs(Ms) :-
	(	actor_recv(M, [timeout(0)]) ->
		functor(M, N, _),
		Ms = [N|Ms1],
		node_msgs(Ms1)
	;	Ms = []
	).

tell_main(T) :-
	main_thread(Main),
	thread_send_message(Main, T).

from_f(T) :-
	main_thread(Main),
	(thread_get_message(Main, T, [timeout(10)]) -> true ; say(from_f, timed_out(T))).

await_port(P, N) :-
	(	catch((socket_client_open(localhost:P, S, []), close(S)), _, fail) -> true
	;	N > 0 -> sleep(0.05), N1 is N - 1, await_port(P, N1)
	;	true
	).

say(L-Part, T) :-
	!,
	format("~w_~w: ~q~n", [L, Part, T]).
say(Label, T) :-
	format("~w: ~q~n", [Label, T]).
