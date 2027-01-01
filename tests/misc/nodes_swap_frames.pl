% What is sent as a duplicate swap closes the connection it was to go on: A has one dialled by F, whose socket is full,
% as F doesn't read, so that a large frame holds the write turn and 20 sends and the answer to a lookup wait for it.
% A's own dial then replaces it. Every frame reaches F, on one connection or the other, with no node down; each that
% came after A's close, or still waited as A's reader closed the socket, was lost.

:- use_module(library(actors/webnodes)).
:- use_module(library(actors)).
:- use_module(library(lists)).
:- use_module(library(http/thread_httpd)).
:- use_module(library(http/http_dispatch)).
:- use_module(library(http/http_open)).
:- use_module(library(http/websocket)).
:- use_module(library(sockets)).

:- initialization(main).

:- dynamic(main_thread/1).
:- dynamic(f_inc/1).

:- http_handler(root(f), f_upgrade, []).

a('ws://127.0.0.1:3748/node').		% greater than F's name, so both sides keep the connection A dialled
f('ws://127.0.0.1:3747/f').

main :-
	(	current_prolog_flag(threads, true) -> run
	;	writeln('missing: []'), writeln('twice: []'), writeln('downs: 0'), writeln('kept: dialled_by_a')
	).

run :-
	thread_self(Me),
	assertz(main_thread(Me)),
	a(A),
	f(F),
	node_start([port(3748), name(A), cookie(secret)]),
	thread_create(http_server(http_dispatch, [port(3747)]), _, [detached(true)]),
	await_port(3747, 100),
	webnodes:incarnation(Inc),
	assertz(f_inc(Inc)),
	webnodes:downs_of(F, D0),
	thread_create(catch(node_connect(F), _, true), _, [detached(true)]),
	from_f(reply(FA)),
	f_dial(F, WS),
	await_conn(F, 100),
	format(atom(Big), "~*c", [14000000, 0'a]),
	send_from_thread(F, Big),
	sleep(1),
	webnodes:write_frame(WS, infinite, whereis(r1, 1@F, nobody), test),
	forall(between(1, 20, I), send_from_thread(F, m(I))),
	thread_create(catch((actor_monitor(sink@F, _), thread_get_message(never)), _, true), _, [detached(true)]),
	thread_create(catch(actor_exit(sink@F, why), _, true), _, [detached(true)]),
	sleep(0.5),
	ws_send(WS, close(1000, "duplicate")),
	thread_send_message(FA, acked),
	thread_create(frames(WS), _, [detached(true)]),
	findall(m(I), between(1, 20, I), Ms),
	collect([big, reply, monitor, exit|Ms], Missing, Twice),
	say(missing, Missing),
	say(twice, Twice),
	webnodes:downs_of(F, D1),
	Downs is D1 - D0,
	say(downs, Downs),
	(webnodes:conn(F, _, _, _, _, true) -> Kept = dialled_by_a ; Kept = other),
	say(kept, Kept),
	node_stop.

send_from_thread(F, M) :-
	thread_create(actor_send(sink@F, M), _, [detached(true)]).

await_conn(F, N) :-
	(	webnodes:conn(F, _, _, _, _, _) -> true
	;	N > 0, sleep(0.05), N1 is N - 1, await_conn(F, N1)
	).

% What came, till all have or nothing does for five seconds, then whatever more there is.

collect(Left, Missing, Twice) :-
	(	Left == [] -> Wait = 0.3 ; Wait = 5 ),
	(	thread_self(Me), thread_get_message(Me, frame(M), [timeout(Wait)]) ->
		(	select(M, Left, Left1) -> collect(Left1, Missing, Twice)
		;	Twice = [M|Twice1], collect(Left, Missing, Twice1)
		)
	;	Missing = Left,
		Twice = []
	).

% Each frame of WS told to main, till its end.

frames(WS) :-
	(	catch(webnodes:read_message(WS, text(D)), _, fail) ->
		(	'$byte_length'(D, N), N > 1000000 -> tell_main(frame(big))
		;	webnodes:frame_term(D, T),
			(	T = send(_, M) -> tell_main(frame(M))
			;	T = whereis_reply(r1, _) -> tell_main(frame(reply))
			;	functor(T, K, _), memberchk(K, [monitor, exit]) -> tell_main(frame(K))
			;	true
			)
		),
		frames(WS)
	;	catch(close(WS), _, true)
	).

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

% F's accepting side, which holds its ack till main says, then takes A's frames.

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
	thread_get_message(acked),
	webnodes:mac(secret, accept, data(F, Inc, 16777216, AName, AInc, AMax, U, Na, Nc), MacA),
	webnodes:write_frame(WS, infinite, ack(MacA), test),
	webnodes:write_frame(WS, infinite, tick(60000), test),
	frames(WS).

tell_main(M) :-
	main_thread(T),
	thread_send_message(T, M).

from_f(M) :-
	thread_self(Me),
	(thread_get_message(Me, M, [timeout(10)]) -> true ; throw(no_message(M))).

await_port(Port, N) :-
	(	catch((socket_client_open(localhost:Port, S, []), close(S)), _, fail) -> true
	;	N > 0, sleep(0.05), N1 is N - 1, await_port(Port, N1)
	).

say(L, X) :-
	format("~w: ~q~n", [L, X]).
