% http_open/3 decodes a chunked body as it is read, so each chunk reaches the caller as it arrives: over HTTP and
% HTTPS, and from a task. Chunk extensions, trailers, a character split across chunks and a chunk bigger than a
% read are decoded; the body ends after the last chunk though the connection stays open, or where a connection
% closed early cuts it short. Once framing isn't chunked every read raises io_error(read, S), a task's too, where
% a task's read once retried for ever. A build without threads or TLS prints the same.

:- use_module(library(http/http_open)).
:- use_module(library(http/http_client)).
:- use_module(library(sockets)).
:- use_module(library(actors)).
:- use_module(library(lists)).
:- initialization(main).

expected([
	'http: [line1,line2,line3]',
	'https: [line1,line2,line3]',
	'task: [line1,line2,line3]',
	'split, extension, trailer: \'éA\\n0123456789\'',
	'big: 2000 characters',
	'bad framing: hello, then io_error, io_error',
	'bad framing in a task: hello, then io_error, io_error',
	'cut short: hellowor',
	'kept open: hello',
	'http_get: \'via http_get\\n\''
]).

main :-
	(	current_prolog_flag(threads, true) ->
		run
	;	expected(Ls),
		forall(member(L, Ls), format("~w~n", [L]))
	).

cert('tests/misc/tls_socket_cert.pem').
key('tests/misc/tls_socket_key.pem').

% One reply per connection, from a list of text, bytes(Bs), await (wait for the client's go) or close.

serve(SS, Replies) :-
	forall(member(R, Replies), (
		socket_server_accept(SS, _, C, []),
		skip_head(C),
		send(R, C),
		close(C))).

skip_head(C) :- getline(C, L), (L == [] -> true ; skip_head(C)).

send([], _).
send([await|Xs], C) :- !, thread_get_message(go, go), send(Xs, C).
send([bytes(Bs)|Xs], C) :- !, set_stream(C, type(binary)), maplist(put_byte(C), Bs), flush_output(C), set_stream(C, type(text)), send(Xs, C).
send([X|Xs], C) :- format(C, "~s", [X]), flush_output(C), send(Xs, C).

head("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nContent-Type: text/plain\r\n\r\n").

% Each line after the first is sent once the client has read the one before, so a body held back would never end.

lines(H, [H, "6\r\nline1\n\r\n", await, "6\r\nline2\n\r\n", await, "6\r\nline3\n\r\n0\r\n\r\n"]).

replies(H, [L, L, L,
	[H, bytes([0'1,13,10,0xC3,13,10]), bytes([0'3,0';,0'e,0'=,0'1,13,10,0xA9,0'A,10,13,10]), "A\r\n0123456789\r\n", "0\r\nTrailer: x\r\n\r\n"],
	[H, "7D0\r\n", Big, "\r\n0\r\n\r\n"],
	[H, "6\r\nhello\n\r\nzz\r\nworld\r\n"],
	[H, "6\r\nhello\n\r\nzz\r\nworld\r\n"],
	[H, "5\r\nhello\r\n", "5\r\nwor"],
	[H, "5\r\nhello\r\n0\r\n\r\n", await],
	[H, "4\r\nvia \r\n9\r\nhttp_get\n\r\n0\r\n\r\n"]
]) :-
	lines(H, L),
	length(Xs, 2000), maplist(=(x), Xs), atom_chars(A, Xs), atom_string(A, Big).

run :-
	message_queue_create(_, [alias(go)]),
	head(H),
	replies(H, [L1, _, L3|Rs]),
	socket_server_open('127.0.0.1':Port, SS, []),
	thread_create(serve(SS, [L1, L3|Rs]), T, []),
	format(atom(U), "http://127.0.0.1:~d/", [Port]),
	lines_of(U, Ls1), format("http: ~w~n", [Ls1]),
	https(L1),
	actor_self(Me),
	actor_spawn((lines_of(U, Ls), actor_send(Me, lines(Ls))), _, []),
	actor_recv(lines(Ls3)), format("task: ~w~n", [Ls3]),
	body(U, B4), show('split, extension, trailer', B4),
	body(U, B5), string_length(B5, N5), format("big: ~d characters~n", [N5]),
	bad_framing(U, B6), format("bad framing: ~w~n", [B6]),
	actor_spawn((bad_framing(U, B), actor_send(Me, bad(B))), _, []),
	actor_recv(bad(B6t)), format("bad framing in a task: ~w~n", [B6t]),
	body(U, B7), show('cut short', B7),
	body(U, B8), thread_send_message(go, go), show('kept open', B8),
	http_get(U, B9, []), show(http_get, B9),
	thread_join(T, _),
	socket_server_close(SS).

https(Reply) :-
	cert(C),
	key(K),
	(	catch(socket_server_open('127.0.0.1':Port, SS, [ssl(true), certfile(C), keyfile(K)]), _, fail) ->
		thread_create(serve(SS, [Reply]), T, []),
		format(atom(U), "https://127.0.0.1:~d/", [Port]),
		lines_of(U, Ls),
		thread_join(T, _),
		socket_server_close(SS),
		format("https: ~w~n", [Ls])
	;	format("https: [line1,line2,line3]~n")
	).

lines_of(U, Ls) :-
	http_open(U, S, [cert_verify_hook(cert_accept_any)]),
	read_lines(S, Ls),
	close(S).

read_lines(S, Ls) :-
	read_line_to_string(S, L),
	(	L == end_of_file -> Ls = []
	;	atom_string(A, L), Ls = [A|Ls1],
		(A == line3 -> true ; thread_send_message(go, go)),
		read_lines(S, Ls1)
	).

show(Label, B) :- atom_string(A, B), format("~w: ~q~n", [Label, A]).

body(U, B) :-
	http_open(U, S, []),
	read_string(S, _, B),
	close(S).

% The line before the bad framing, then what a bulk read and a character read each raise.

bad_framing(U, Out) :-
	http_open(U, S, []),
	read_line_to_string(S, L),
	read_error(read_string(S, _, _), E1),
	read_error(get_char(S, _), E2),
	close(S),
	format(atom(Out), "~s, then ~w, ~w", [L, E1, E2]).

read_error(G, E) :-
	catch((G, E = none), error(E0, _), (E0 = io_error(read, _) -> E = io_error ; E = E0)).
