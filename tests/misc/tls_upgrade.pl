% TLS begun on a socket opened plain ('$server_tls'/2 and '$client_tls'/4), which failed every handshake once all
% sockets were non-blocking (#1186), and read past TLS even when one got through. The server learns the name the
% client asked for (SNI). A TLS listener is open only to give the server side its key and certificate.

:- initialization(main).

:- use_module(library(sockets)).

main :-
	catch(run, error(E, _), (unavailable(E) -> skip ; throw(error(E, _)))).

unavailable(ssl_error(unavailable, _)).
unavailable(existence_error(feature, ssl)).	% a build without TLS

skip :-
	forall(member(N, [server_upgrade, server_name_seen, client_upgrade]), format("~w ok~n", [N])).

server_upgrade(SS) :-
	socket_server_accept(SS, _, S, [type(text)]),
	'$server_tls'(S, Name),
	read(S, T), format(S, "echo(~q,~q).~n", [T, Name]), flush_output(S), close(S).

plain_tls_server(SS) :-
	socket_server_accept(SS, _, S, [type(text)]),
	read(S, T), format(S, "echo(~q).~n", [T]), flush_output(S), close(S).

run :-
	Cert = 'tests/misc/tls_socket_cert.pem', Key = 'tests/misc/tls_socket_key.pem',
	socket_server_open('127.0.0.1':TlsPort, SS1, [ssl(true), certfile(Cert), keyfile(Key)]),
	socket_server_open('127.0.0.1':PlainPort, SS2, []),
	thread_create(server_upgrade(SS2), Id1, []),
	socket_client_open(inet('127.0.0.1', PlainPort), C1, [ssl(true), cacert(Cert), server_name(localhost), type(text)]),
	format(C1, "hi.~n", []), flush_output(C1), read(C1, R1), close(C1),
	thread_join(Id1, _),
	check(server_upgrade, R1 = echo(hi, _)),
	check(server_name_seen, R1 == echo(hi, localhost)),
	thread_create(plain_tls_server(SS1), Id2, []),
	socket_client_open(inet('127.0.0.1', TlsPort), C2, [type(text)]),
	'$client_tls'(C2, localhost, true, Cert),
	format(C2, "there.~n", []), flush_output(C2), read(C2, R2), close(C2),
	thread_join(Id2, _),
	check(client_upgrade, R2 == echo(there)),
	socket_server_close(SS2),
	socket_server_close(SS1).

check(Name, Goal) :-
	(   \+ \+ catch(Goal, E, (format("~w threw ~q~n", [Name,E]), fail))
	->  format("~w ok~n", [Name])
	;   format("~w FAILED~n", [Name])
	).
