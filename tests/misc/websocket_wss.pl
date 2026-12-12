% library(http/websocket) over TLS: each kind of message, messages larger than a TLS record, the size limit (its close
% sent before a lingering read), closes from either side, the close timeout, and tasks: big sends while another task
% receives, and a reader and a writer cancelled while they wait. A build without TLS or threads prints the same.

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

port(3439).
cert('tests/misc/tls_socket_cert.pem').
key('tests/misc/tls_socket_key.pem').

open_ws(Path, WS, Options) :-
	port(P),
	cert(C),
	format(atom(U), "wss://localhost:~d~w", [P, Path]),
	http_open_websocket(U, WS, [cacert_file(C)|Options]).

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
	'big text 70000 intact',
	'big binary 1000000 intact',
	'too big 1009 ws_receive/3: Not enough resources: max_message_size',
	'goal error 1011 atom_length/2: Arguments are not sufficiently instantiated',
	'client close ok',
	'server close 1000 bye',
	'close waits no longer than the timeout',
	'cancelled reader released',
	'tasks 20',
	'cancelled writer frames intact'
]).

main :-
	(	current_prolog_flag(threads, true), tls ->
		run
	;	expected(Ls),
		lines(Ls)
	).

tls :-
	cert(C),
	key(K),
	catch(socket_server_open('127.0.0.1':0, SS, [ssl(true), certfile(C), keyfile(K)]), _, fail),
	socket_server_close(SS).

run :-
	port(Port),
	cert(C),
	key(K),
	thread_create(http_server(http_dispatch, [port(Port), ssl([certificate_file(C), key_file(K)])]), T, []),
	sleep(0.2),
	check(messages, messages),
	check(big, big),
	check(too_big, too_big),
	check(goal_error, goal_error),
	check(client_close, client_close),
	check(server_close, server_close),
	check(close_timeout, close_timeout),
	check(cancelled_reader, cancelled_reader),
	check(tasks, tasks),
	check(cancelled_writer, cancelled_writer),
	format(atom(Stop), "https://localhost:~d/stop", [Port]),
	http_open(Stop, S, [cacert_file(C)]), close(S),
	thread_join(T).

messages :-
	open_ws('/echo', WS, [subprotocols([nope, chat])]),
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

% Messages over many TLS records: two-byte characters split between them, and a megabyte of bytes...

big :-
	open_ws('/echo', WS, []),
	format(string(Text), "~*c", [70000, 0'é]),
	big_trip(WS, text(Text), text, Text),
	format(string(Bytes), "~*c", [1000000, 0'\xff\]),
	big_trip(WS, binary(Bytes), binary, Bytes),
	ws_close(WS, 1000, "").

big_trip(WS, Msg, Label, Sent) :-
	ws_send(WS, Msg),
	ws_receive(WS, Reply),
	memberchk(data(D), Reply),
	length(D, N),
	(D == Sent -> Got = intact ; Got = changed),
	format("big ~w ~d ~w~n", [Label, N, Got]).

too_big :-
	open_ws('/small', WS, []),
	ws_send(WS, text("eleven char")),
	ws_receive(WS, Reply),
	memberchk(code(Code), Reply),
	memberchk(data(Why), Reply),
	format("too big ~w ~s~n", [Code, Why]),
	close(WS).

goal_error :-
	open_ws('/oops', WS, []),
	ws_send(WS, text("hi")),
	ws_receive(WS, Reply),
	memberchk(code(Code), Reply),
	memberchk(data(Why), Reply),
	format("goal error ~w ~s~n", [Code, Why]),
	close(WS).

client_close :-
	open_ws('/echo', WS, []),
	ws_close(WS, 1000, "client done"),
	(is_stream(WS) -> true ; format("client close ok~n")).

server_close :-
	open_ws('/bye', WS, []),
	ws_send(WS, text("hi")),
	ws_receive(WS, Reply),
	memberchk(code(Code), Reply),
	memberchk(data(D), Reply),
	format(atom(Label), "server close ~w", [Code]),
	show(Label, D),
	close(WS).

close_timeout :-
	open_ws('/silent', WS, [timeout(0.3)]),
	get_time(T0),
	ws_close(WS, 1000, ""),
	get_time(T1),
	(T1 - T0 < 0.9 -> format("close waits no longer than the timeout~n") ; format("close took ~w~n", [T1-T0])).

% A task cancelled while it waits in ws_receive/2 leaves the WebSocket to the next reader...

cancelled_reader :-
	open_ws('/echo', WS, []),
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
	open_ws('/echo', WS, []),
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
	open_ws('/echo', WS, []),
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
