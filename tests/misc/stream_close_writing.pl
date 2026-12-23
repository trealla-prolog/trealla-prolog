% A thread waiting for room to write to a socket ends when another thread closes it, though the far end reads nothing:
% a TLS write waited for ever, and a plain one gave up only to wait again as it freed the stream. A time limit ends a
% TLS write too, and one whose peer has gone is an error, where it was tried again for ever. A receive on a UDP socket
% ends with an error when the socket is closed, or at a time limit. And write/2 waits for room, where it gave an error
% and closed the stream if the socket took only part of the text.

:- use_module(library(sockets)).
:- use_module(library(socket)).
:- use_module(library(readutil)).

:- initialization(main).

main :-
	(	current_prolog_flag(threads, true) -> run
	;	forall(expected(L), format("~w~n", [L]))
	).

% What a build with threads prints, printed by one without, and the TLS lines by one without TLS.

expected(L) :- member(K, [plain,tls]), expected(K, L).
expected('udp receive, closed: existence_error(socket) in time').
expected('udp receive with a timeout, closed: existence_error(socket) in time').
expected('udp receive, time limit: time_limit_exceeded in time').

expected(K, L) :- member(W, ['closed: existence_error(stream)','peer gone: existence_error(stream)','time limit: time_limit_exceeded']), format(atom(L), "~w writer, ~w in time", [K,W]).
expected(K, L) :- member(W, ['','signalled, ']), format(atom(L), "~w write/2, ~wslow reader: ok, all arrived", [K,W]).

run :-
	thread_self(Me),
	(	member(K, [plain,tls]),
		(	catch(server(K, S, Port), error(E, _), (unavailable(E), fail)) ->
			forall(member(H, [closed,'peer gone','time limit']), writer(K, H, S, Port, Me)),
			slow_reader(K, '', S, Port, Me),
			slow_reader(K, 'signalled, ', S, Port, Me),
			close(S)
		;	forall(expected(K, L), format("~w~n", [L]))
		),
		fail
	;	true
	),
	udp('', closed, [], Me),
	udp(' with a timeout', closed, [timeout(20000)], Me),
	udp('', 'time limit', [], Me).

unavailable(ssl_error(unavailable, _)).
unavailable(existence_error(feature, ssl)).

server(plain, S, Port) :- socket_server_open('127.0.0.1':Port, S, []).
server(tls, S, Port) :-
	socket_server_open('127.0.0.1':Port, S, [ssl(true), certfile('tests/misc/tls_socket_cert.pem'), keyfile('tests/misc/tls_socket_key.pem')]).

client(plain, Port, C) :- socket_client_open('127.0.0.1':Port, C, []).
client(tls, Port, C) :- socket_client_open('127.0.0.1':Port, C, [ssl(true), verify(false)]).

line(Big) :- length(Cs, 65535), maplist(=(0'x), Cs), atom_codes(Big, Cs).

% The far end reads nothing, and stays till told to go

writer(K, H, S, Port, Me) :-
	thread_create((socket_server_accept(S, _, X, []), thread_get_message(go), catch(close(X), _, true)), F, []),
	client(K, Port, C),
	line(Big),
	thread_create((writes(H, C, Big, R), thread_send_message(Me, wrote(R))), T, []),
	sleep(0.4),
	(	H == closed -> close(C) ; H == 'peer gone' -> thread_send_message(F, go) ; true ),
	ended(T, Me, wrote(R), In),
	format("~w writer, ~w: ~w ~w~n", [K, H, R, In]),
	(	H == 'peer gone' -> true ; thread_send_message(F, go) ),
	thread_join(F, _),
	catch(close(C), _, true).

writes('time limit', C, Big, R) :- !, caught(call_with_time_limit(0.8, lines(1000, C, Big)), R).
writes(_, C, Big, R) :- caught(lines(1000, C, Big), R).

lines(N, C, Big) :- forall(between(1, N, _), (format(C, "~w~n", [Big]), flush_output(C))).

caught(G, R) :- catch((G -> R = ok ; R = failed), error(E, _), short(E, R)).

short(E, R) :- functor(E, N, 2), N = existence_error, !, arg(1, E, A), R =.. [N,A].
short(E, N) :- functor(E, N, _).

% Whether thread T sent M and ended within a few seconds

ended(T, Me, M, In) :-
	get_time(T0),
	(	thread_get_message(Me, M, [timeout(8)]) -> thread_join(T, _) ; M =.. [_,nothing] ),
	get_time(T1),
	(	T1 - T0 < 6 -> In = 'in time' ; In = late ).

% More than the socket holds is written before the far end starts to read

slow_reader(K, How, S, Port, Me) :-
	thread_create((socket_server_accept(S, _, X, []), sleep(0.5), arrived(X, 0, N), thread_send_message(Me, arrived(N)), close(X)), F, []),
	client(K, Port, C),
	line(Big),
	thread_create((caught(forall(between(1, 120, _), (write(C, Big), nl(C))), R), catch(close(C), _, true), thread_send_message(Me, wrote(R))), T, []),
	(	How == '' -> true ; sleep(0.3), thread_send_message(Me, sent), thread_signal(T, true) ),
	(	thread_get_message(Me, wrote(R), [timeout(40)]) -> thread_join(T, _) ; R = still_writing ),
	(	thread_get_message(Me, arrived(N), [timeout(10)]) -> thread_join(F, _) ; N = still_reading ),
	(	How == '' -> true ; thread_get_message(Me, sent, [timeout(0)]) ),
	(	N == 120 -> A = 'all arrived' ; A = N ),
	format("~w write/2, ~wslow reader: ~w, ~w~n", [K, How, R, A]).

arrived(X, N0, N) :-
	(	catch(read_line_to_string(X, L), _, fail), L \== end_of_file, length(L, 65535) -> N1 is N0+1, arrived(X, N1, N)
	;	N = N0
	).

udp(What, H, Opts, Me) :-
	udp_socket(S),
	tcp_bind(S, _),
	G = udp_receive(S, _, _, Opts),
	(	H == closed -> G1 = G ; G1 = call_with_time_limit(0.3, G) ),
	thread_create((caught(G1, R), thread_send_message(Me, got(R))), T, []),
	(	H == closed -> sleep(0.2), tcp_close_socket(S) ; true ),
	ended(T, Me, got(R), In),
	format("udp receive~w, ~w: ~w ~w~n", [What, H, R, In]),
	(	H == closed -> true ; tcp_close_socket(S) ).
