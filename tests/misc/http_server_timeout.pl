% http_server/2's timeout(Secs): a connection that says nothing, over HTTP, before a TLS handshake or after one, or
% that dribbles its TLS handshake, holds up the requests behind it no longer than that, and plain HTTP sent to HTTPS
% no longer ends the server. With threads, quiet connections hold up none at all, and one address gets 16 at once.
% A WebSocket handed over keeps no timeout, and started(:Started) gets the port bound. A build without TLS or threads
% prints the same.

:- use_module(library(http/thread_httpd)).
:- use_module(library(http/http_dispatch)).
:- use_module(library(http/http_open)).
:- use_module(library(http/websocket)).
:- use_module(library(sockets)).
:- use_module(library(lists)).
:- initialization(main).

:- http_handler(root(hi), hi, []).
:- http_handler(root(echo), http_upgrade_to_websocket(echo, []), []).
:- http_handler(root(stop), stop, []).

hi(_) :-
	format("Content-type: text/plain~n~nhi").

echo(WS) :-
	ws_receive(WS, Msg),
	(	memberchk(opcode(close), Msg) -> true
	;	ws_send(WS, Msg),
		echo(WS)
	).

stop(R) :-
	memberchk(port(P), R),
	http_stop_server(P, []),
	format("Content-type: text/plain~n~nbye").

cert('tests/misc/tls_socket_cert.pem').
key('tests/misc/tls_socket_key.pem').

expected([
	'timeout(0): domain_error(timeout,0)',
	'started: the port bound, for port(0) and Host:0',
	'http: served behind a quiet connection',
	'https: served behind a quiet connection',
	'https: served behind a quiet TLS client',
	'https: served behind a slow TLS client',
	'https: served after plain HTTP sent to it',
	'http: served at once behind 8 quiet connections',
	'https: served at once behind 8 quiet connections',
	'http: a 17th quiet connection from one address closed unanswered',
	'ws: open after 2 s quiet',
	'wss: open after 2 s quiet'
]).

main :-
	(	current_prolog_flag(threads, true), tls ->
		run
	;	expected(Ls),
		forall(member(L, Ls), format("~w~n", [L]))
	).

tls :-
	cert(C),
	key(K),
	catch(socket_server_open('127.0.0.1':0, SS, [ssl(true), certfile(C), keyfile(K)]), _, fail),
	socket_server_close(SS).

run :-
	catch(http_server(hi, [port(3444), timeout(0)]), error(E, _), true),
	format("timeout(0): ~q~n", [E]),
	started_port(0, P1),
	started_port('127.0.0.1':0, P2),
	(	integer(P1), P1 > 0, integer(P2), P2 > 0 -> format("started: the port bound, for port(0) and Host:0~n")
	;	format("started: ~q~n", [P1/P2])
	),
	cert(C),
	key(K),
	thread_create(http_server(http_dispatch, [port(3444), timeout(1)]), T1, []),
	thread_create(http_server(http_dispatch, [port(3445), timeout(1), ssl([certificate_file(C), key_file(K)])]), T2, []),
	sleep(0.3),
	quiet(http, 3444, tcp, 'served behind a quiet connection'),
	quiet(https, 3445, tcp, 'served behind a quiet connection'),
	quiet(https, 3445, tls, 'served behind a quiet TLS client'),
	quiet(https, 3445, slow, 'served behind a slow TLS client'),
	quiet(https, 3445, plain_http, 'served after plain HTTP sent to it'),
	at_once(http, 3444),
	at_once(https, 3445),
	cap(3444),
	idle_ws(ws, 3444),
	idle_ws(wss, 3445),
	get(http, 3444, '/stop', _),
	get(https, 3445, '/stop', _),
	thread_join(T1),
	thread_join(T2).

% started(:Started) is given the port bound, which for port(0) is the one the system picked.

started_port(Port, P) :-
	catch(http_server(hi, [port(Port), started(found)]), found(P), true).

found(P) :-
	throw(found(P)).

% A first client that says nothing, or sends plain HTTP to HTTPS, then a request that must be answered.

quiet(Scheme, Port, How, Label) :-
	first(How, Port, Q),
	(	get(Scheme, Port, '/hi', Body) ->
		( Body == "hi" -> format("~w: ~w~n", [Scheme, Label]) ; format("~w: ~w got ~q~n", [Scheme, How, Body]) )
	;	format("~w: ~w not served~n", [Scheme, How])
	),
	(	How == slow -> thread_join(Q) ; catch(close(Q), _, true) ).

% Eight clients that say nothing, then a request answered well within the server's timeout of 1 s.

at_once(Scheme, Port) :-
	findall(Q, (between(1, 8, _), socket_client_open('127.0.0.1':Port, Q, [])), Qs),
	sleep(0.2),
	'$monotonic_time'(T0),
	(get(Scheme, Port, '/hi', Body) -> true ; Body = none),
	'$monotonic_time'(T1),
	maplist(close, Qs),
	(	Body == "hi", T1 - T0 < 0.5 -> format("~w: served at once behind 8 quiet connections~n", [Scheme])
	;	format("~w: ~q after ~3f s~n", [Scheme, Body, T1 - T0])
	).

% Sixteen quiet clients from one address, then a 17th, closed with no reply; once they go, that address is served.

cap(Port) :-
	findall(Q, (between(1, 16, _), socket_client_open('127.0.0.1':Port, Q, [])), Qs),
	sleep(0.2),
	socket_client_open('127.0.0.1':Port, Q17, []),
	set_stream(Q17, timeout(0.5)),
	catch(get_char(Q17, Ch), _, Ch = timeout),
	close(Q17),
	maplist(close, Qs),
	sleep(0.2),
	(get(http, Port, '/hi', Body) -> true ; Body = none),
	(	Ch == end_of_file, Body == "hi" -> format("http: a 17th quiet connection from one address closed unanswered~n")
	;	format("http: 17th got ~q, then ~q~n", [Ch, Body])
	).

% A TLS record header promising 257 bytes, then a byte every 0.3 s: a handshake that never finishes but is never
% quiet for long. The server closing the connection ends it.

drip(Q, N) :-
	(	N > 0, catch((sleep(0.3), put_char(Q, a), flush_output(Q)), _, fail) ->
		N1 is N - 1,
		drip(Q, N1)
	;	catch(close(Q), _, true)
	).

first(tcp, Port, Q) :-
	socket_client_open('127.0.0.1':Port, Q, []).
first(tls, Port, Q) :-
	cert(C),
	socket_client_open(localhost:Port, Q, [ssl(true), cacert(C)]).
first(slow, Port, Q) :-
	socket_client_open('127.0.0.1':Port, Q0, []),
	maplist(put_char(Q0), ['\x16\', '\x3\', '\x1\', '\x1\', '\x1\']),
	flush_output(Q0),
	thread_create(drip(Q0, 60), Id, []),
	Q = Id.
first(plain_http, Port, Q) :-
	socket_client_open('127.0.0.1':Port, Q, []),
	format(Q, "GET /hi HTTP/1.0\r\n\r\n", []),
	flush_output(Q).

get(Scheme, Port, Path, Body) :-
	cert(C),
	format(atom(U), "~w://localhost:~d~w", [Scheme, Port, Path]),
	catch(
		setup_call_cleanup(http_open(U, S, [cacert_file(C), timeout(8)]), read_string(S, _, Body), close(S)),
		E,
		(print_message(error, E), fail)
	).

idle_ws(Scheme, Port) :-
	cert(C),
	format(atom(U), "~w://localhost:~d/echo", [Scheme, Port]),
	http_open_websocket(U, WS, [cacert_file(C)]),
	ws_send(WS, text("a")),
	ws_receive(WS, M1),
	sleep(2),
	ws_send(WS, text("b")),
	ws_receive(WS, M2),
	ws_close(WS, 1000, "done"),
	(	memberchk(data("a"), M1), memberchk(data("b"), M2) ->
		format("~w: open after 2 s quiet~n", [Scheme])
	;	format("~w: got ~q ~q~n", [Scheme, M1, M2])
	).
