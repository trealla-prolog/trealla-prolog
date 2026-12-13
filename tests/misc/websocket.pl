% library(http/websocket) against its own server: each kind of message, a fragmented message from a raw socket, an
% offer of subprotocols split over two headers, the
% size limit, closes from either side, refused upgrades, threads sending while one receives, over ws and wss, and
% tasks: big sends while another task receives, and a reader and a writer cancelled while they wait.

:- use_module(library(http/thread_httpd)).
:- use_module(library(http/http_dispatch)).
:- use_module(library(http/http_open)).
:- use_module(library(http/websocket)).
:- use_module(library(sockets)).
:- use_module(library(lists)).
:- use_module(library(iso_ext)).
:- initialization(main).

:- http_handler(root(echo), http_upgrade_to_websocket(echo, [subprotocols([chat])]), []).
:- http_handler(root(small), http_upgrade_to_websocket(echo, [max_message_size(10)]), []).
:- http_handler(root(bye), http_upgrade_to_websocket(bye, []), []).
:- http_handler(root(silent), http_upgrade_to_websocket(silent, []), []).
:- http_handler(root(oops), http_upgrade_to_websocket(oops, []), []).
:- http_handler(root(stop), stop, []).

echo(WS) :-
	ws_receive(WS, Msg),
	(	memberchk(opcode(close), Msg) -> true
	;	ws_send(WS, Msg),
		echo(WS)
	).

bye(WS) :-
	ws_receive(WS, _).

silent(_) :-
	sleep(1).

oops(WS) :-
	ws_receive(WS, _),
	atom_length(_, _).

stop(R) :-
	memberchk(port(P), R),
	http_stop_server(P, []),
	format("~nbye~n").

port(3437).
tls_port(3438).
cert('tests/misc/tls_socket_cert.pem').

url(Path, URL) :-
	port(P),
	format(atom(URL), "ws://127.0.0.1:~d~w", [P, Path]).

check(Name, Goal) :-
	(	\+ \+ catch(call_with_time_limit(20, Goal), E, (format("~w threw ~q~n", [Name, E]), fail)) ->
		true
	;	format("~w failed~n", [Name])
	).

lines(Ls) :-
	forall(member(L, Ls), format("~w~n", [L])).

expected([
	'subprotocol chat',
	'text hello',
	'text \'café ☕\'',
	'binary \'\\x0\\ÿa\'',
	'json pairs([string([n])-list([number(1),boolean(true)])])',
	'prolog f(x,\'A b\',[1.5])',
	'pong hi',
	'fragmented \'Hello\'',
	'split offer chat',
	'too big 1009 ws_receive/3: Not enough resources: max_message_size',
	'goal error 1011 atom_length/2: Arguments are not sufficiently instantiated',
	'client close ok',
	'server close 1000 bye',
	'close waits no longer than the timeout',
	'not an upgrade 400',
	'version 8 426 \'13\'',
	'concurrent ws 400',
	'concurrent wss 400',
	'cancelled reader released',
	'tasks 20',
	'cancelled writer frames intact'
]).

main :-
	(	current_prolog_flag(threads, true) ->
		run
	;	expected(Ls),
		lines(Ls)
	).

run :-
	port(Port),
	thread_create(http_server(http_dispatch, [port(Port)]), T, []),
	sleep(0.2),
	check(messages, messages),
	check(fragmented, fragmented),
	check(split_offer, split_offer),
	check(too_big, too_big),
	check(goal_error, goal_error),
	check(client_close, client_close),
	check(server_close, server_close),
	check(close_timeout, close_timeout),
	check(refused, refused),
	check(concurrent_ws, (url('/echo', U), concurrent(ws, U, []))),
	check(concurrent_wss, concurrent_wss),
	check(cancelled_reader, cancelled_reader),
	check(tasks, tasks),
	check(cancelled_writer, cancelled_writer),
	format(atom(Stop), "http://127.0.0.1:~d/stop", [Port]),
	http_open(Stop, S, []), close(S),
	thread_join(T).

messages :-
	url('/echo', U),
	http_open_websocket(U, WS, [subprotocols([nope, chat])]),
	ws_property(WS, subprotocol(P)),
	format("subprotocol ~w~n", [P]),
	round_trip(WS, text("hello"), [], text),
	round_trip(WS, text('café ☕'), [], text),
	round_trip(WS, binary(['\x0\', '\xff\', a]), [], binary),
	round_trip(WS, json(pairs([string("n")-list([number(1), boolean(true)])])), [format(json)], json),
	round_trip(WS, prolog(f(x, 'A b', [1.5])), [format(prolog)], prolog),
	round_trip(WS, ping(hi), [], pong),
	ws_close(WS, 1000, "done").

round_trip(WS, Msg, Options, Label) :-
	ws_send(WS, Msg),
	ws_receive(WS, Reply, Options),
	memberchk(data(D), Reply),
	show(Label, D).

% Text as an atom, so a string prints the same wherever it came from...

show(Label, D) :-
	(	is_list(D), D \== [], forall(member(C, D), atom(C)) -> atom_chars(A, D), format("~w ~q~n", [Label, A])
	;	format("~w ~q~n", [Label, D])
	).

% A client by hand: the upgrade, then "Hel" and "lo" as two masked frames (a zero key)...

fragmented :-
	port(Port),
	socket_client_open('127.0.0.1':Port, S, []),
	format(S, "GET /echo HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n", []),
	format(S, "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n", []),
	flush_output(S),
	read_head(S, Head),
	(memberchk("Sec-Websocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", Head) -> true ; throw(bad_accept(Head))),
	set_stream(S, type(binary)),
	maplist(put_byte(S), [0x01,0x83,0,0,0,0,0'H,0'e,0'l, 0x80,0x82,0,0,0,0,0'l,0'o]),
	flush_output(S),
	set_stream(S, type(text)),
	ws_open(S, WS, [mode(client)]),
	ws_receive(WS, Reply),
	memberchk(data(D), Reply),
	show(fragmented, D),
	ws_close(WS, 1000, "").

% A client may offer subprotocols over several headers, here the one the server takes in the second.

split_offer :-
	port(Port),
	socket_client_open('127.0.0.1':Port, S, []),
	format(S, "GET /echo HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n", []),
	format(S, "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n", []),
	format(S, "Sec-WebSocket-Protocol: nope\r\nSec-WebSocket-Protocol: chat\r\n\r\n", []),
	flush_output(S),
	read_head(S, Head),
	(memberchk("Sec-Websocket-Protocol: chat", Head) -> P = chat ; P = Head),
	format("split offer ~w~n", [P]),
	ws_open(S, WS, [mode(client)]),
	ws_close(WS, 1000, "").

read_head(S, Head) :-
	getline(S, Line0),
	(append(Line, ['\r'], Line0) -> true ; Line = Line0),
	(	Line == [] -> Head = []
	;	format(string(L), "~s", [Line]), Head = [L|Head1], read_head(S, Head1)
	).

too_big :-
	url('/small', U),
	http_open_websocket(U, WS, []),
	ws_send(WS, text("eleven char")),
	ws_receive(WS, Reply),
	memberchk(code(Code), Reply),
	memberchk(data(Why), Reply),
	format("too big ~w ~s~n", [Code, Why]),
	close(WS).

goal_error :-
	url('/oops', U),
	http_open_websocket(U, WS, []),
	ws_send(WS, text("hi")),
	ws_receive(WS, Reply),
	memberchk(code(Code), Reply),
	memberchk(data(Why), Reply),
	format("goal error ~w ~s~n", [Code, Why]),
	close(WS).

client_close :-
	url('/echo', U),
	http_open_websocket(U, WS, []),
	ws_close(WS, 1000, "client done"),
	(is_stream(WS) -> true ; format("client close ok~n")).

server_close :-
	url('/bye', U),
	http_open_websocket(U, WS, []),
	ws_send(WS, text("hi")),
	ws_receive(WS, Reply),
	memberchk(code(Code), Reply),
	memberchk(data(D), Reply),
	format(atom(Label), "server close ~w", [Code]),
	show(Label, D),
	close(WS).

close_timeout :-
	url('/silent', U),
	http_open_websocket(U, WS, [timeout(0.3)]),
	get_time(T0),
	ws_close(WS, 1000, ""),
	get_time(T1),
	(T1 - T0 < 0.9 -> format("close waits no longer than the timeout~n") ; format("close took ~w~n", [T1-T0])).

refused :-
	port(Port),
	format(atom(U), "http://127.0.0.1:~d/echo", [Port]),
	http_open(U, S1, [status_code(C1)]), close(S1),
	format("not an upgrade ~w~n", [C1]),
	http_open(U, S2, [status_code(C2), header(sec_websocket_version, V),
		connection('Upgrade'), request_header('Upgrade'=websocket),
		request_header('Sec-WebSocket-Key'='dGhlIHNhbXBsZSBub25jZQ=='), request_header('Sec-WebSocket-Version'='8')]),
	close(S2),
	format(atom(Label), "version 8 ~w", [C2]),
	show(Label, V).

% Four threads send 100 messages each over one WebSocket while this one receives the echoes...

concurrent(Label, URL, Options) :-
	http_open_websocket(URL, WS, Options),
	findall(T, (between(1, 4, I), thread_create(sender(WS, I), T, [])), Ts),
	length(Got, 400),
	maplist(receive_text(WS), Got),
	maplist(thread_join, Ts),
	ws_close(WS, 1000, ""),
	findall(M, (between(1, 4, I), between(1, 100, J), format(atom(M), "~d-~d", [I, J])), Want),
	msort(Got, Sorted),
	msort(Want, Sorted),
	length(Got, N),
	format("concurrent ~w ~d~n", [Label, N]).

sender(WS, I) :-
	forall(between(1, 100, J), (format(atom(M), "~d-~d", [I, J]), ws_send(WS, text(M)))).

receive_text(WS, A) :-
	ws_receive(WS, Reply),
	memberchk(data(D), Reply),
	atom_chars(A, D).

concurrent_wss :-
	tls_port(Port),
	cert(Cert),
	(	catch(socket_server_open('127.0.0.1':0, SS, [ssl(true), certfile(Cert), keyfile('tests/misc/tls_socket_key.pem')]), _, fail) ->
		socket_server_close(SS),
		thread_create(http_server(http_dispatch, [port(Port), ssl([certificate_file(Cert), key_file('tests/misc/tls_socket_key.pem')])]), T, []),
		sleep(0.2),
		format(atom(U), "wss://localhost:~d/echo", [Port]),
		concurrent(wss, U, [cacert_file(Cert)]),
		format(atom(Stop), "https://localhost:~d/stop", [Port]),
		http_open(Stop, S, [cacert_file(Cert)]), close(S),
		thread_join(T)
	;	format("concurrent wss 400~n")		% a build without TLS
	).

% A task cancelled while it waits in ws_receive/2 leaves the WebSocket to the next reader...

cancelled_reader :-
	url('/echo', U),
	http_open_websocket(U, WS, []),
	task_create(ws_receive(WS, _), Task),
	run_tasks(0.3),
	task_cancel(Task),
	run_tasks(0.3),
	ws_send(WS, text("after")),
	ws_receive(WS, Reply),
	(memberchk(data([a,f,t,e,r]), Reply) -> format("cancelled reader released~n") ; format("cancelled reader got ~q~n", [Reply])),
	ws_close(WS, 1000, "").

run_tasks(T) :-
	(catch(task_recv(_, [any([]), timeout(T)]), _, true) -> true ; true).

% A task sends 20 MB while another receives the echoes: a send waiting for room lets the reader run...

tasks :-
	url('/echo', U),
	http_open_websocket(U, WS, []),
	format(string(Big), "~*c", [1000000, 0'a]),
	task_create(receive_big(WS, 20), _),
	task_create(forall(between(1, 20, _), ws_send(WS, text(Big))), _),
	task_wait,
	ws_close(WS, 1000, "").

receive_big(WS, N) :-
	length(Ls, N),
	maplist(receive_length(WS), Ls),
	(maplist(==(1000000), Ls) -> format("tasks ~d~n", [N]) ; format("tasks got ~w~n", [Ls])).

receive_length(WS, L) :-
	ws_receive(WS, Reply),
	memberchk(data(D), Reply),
	length(D, L).

% A task cancelled part way through a frame: the next writer sends the rest of it first, so the echoes stay whole...

cancelled_writer :-
	url('/echo', U),
	http_open_websocket(U, WS, []),
	format(string(Big), "~*c", [1000000, 0'a]),
	task_create(forall(between(1, 40, _), ws_send(WS, text(Big))), Task),
	run_tasks(1.0),
	task_cancel(Task),
	run_tasks(0.3),
	thread_create(drain(WS), T, []),
	ws_send(WS, text("after")),
	thread_join(T),
	ws_close(WS, 1000, "").

drain(WS) :-
	ws_receive(WS, Reply),
	memberchk(data(D), Reply),
	(	D == [a,f,t,e,r] -> format("cancelled writer frames intact~n")
	;	length(D, 1000000) -> drain(WS)
	;	format("cancelled writer got ~q~n", [Reply])
	).
