% A time limit that runs out during a TLS handshake, the server accepting a second late: http_open/3 and
% http_open_websocket/3 raise it and leave no stream open. The socket used to leak, as the limit was raised at the
% first goal after the handshake returned, before anything could close it.

:- initialization(main).

:- use_module(library(sockets)).
:- use_module(library(http/http_open)).
:- use_module(library(http/websocket)).

main :-
	(	current_prolog_flag(threads, true) ->
		catch(run, error(E, _), (unavailable(E) -> skip ; throw(error(E, _))))
	;	skip
	).

unavailable(ssl_error(unavailable, _)).
unavailable(existence_error(feature, ssl)).	% a build without TLS

skip :-
	forall(member(N, [http_open, http_open_websocket]), format("~w time_limit_exceeded leaked 0~n", [N])).

run :-
	try(http_open, "https"),
	try(http_open_websocket, "wss").

try(Name, Scheme) :-
	socket_server_open('127.0.0.1':Port, SS, [ssl(true), certfile('tests/misc/tls_socket_cert.pem'),
		keyfile('tests/misc/tls_socket_key.pem')]),
	open_streams(N0),
	thread_create(late_accept(SS), Id, []),
	format(atom(U), "~s://127.0.0.1:~d/", [Scheme, Port]),
	catch((call_with_time_limit(0.3, open_url(Name, U, S)), close(S), R = opened), error(E, _), R = E),
	thread_join(Id, _),
	open_streams(N1),
	socket_server_close(SS),
	(R = time_limit_exceeded(_, _) -> F = time_limit_exceeded ; F = R),
	Leaked is N1 - N0,
	format("~w ~w leaked ~w~n", [Name, F, Leaked]).

open_url(http_open, U, S) :-
	http_open(U, S, [cert_verify_hook(cert_accept_any)]).
open_url(http_open_websocket, U, S) :-
	http_open_websocket(U, S, [cert_verify_hook(cert_accept_any)]).

late_accept(SS) :-
	sleep(1),
	catch((socket_server_accept(SS, _, S, [type(text)]), sleep(0.5), close(S)), _, true).

open_streams(N) :-
	findall(S, stream_property(S, mode(_)), L),
	length(L, N).
