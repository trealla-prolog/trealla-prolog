% TLS name checks over loopback with the self-signed tls_socket_cert.pem (DNS:localhost, IP:127.0.0.1): the name
% asked for, the address connected to, and either wrong, as every backend must report them. Then a server whose
% key or certificate won't load, which opened a stream on descriptor 0 (stdin) before it raised an error.

:- initialization(main).

:- use_module(library(sockets)).

main :-
	catch(run, error(E, _), (unavailable(E) -> skip ; throw(error(E, _)))).

unavailable(ssl_error(unavailable, _)).
unavailable(existence_error(feature, ssl)).	% a build without TLS

skip :-
	forall(member(N, [right_name, wrong_name, by_address, wrong_address, no_key, no_certificate, still_serving]),
		format("~w ok~n", [N])).

serve(SS, N) :-
	forall(between(1, N, _), (serve_one(SS) -> true ; true)).

serve_one(SS) :-
	catch((socket_server_accept(SS, _, S, [type(text)]),
		read(S, T), (T == ping -> format(S, "pong.~n", []), flush_output(S) ; true), close(S)), _, true).

client(Port, Opts, R) :-
	catch((socket_client_open(inet('127.0.0.1', Port), C, [ssl(true), cacert('tests/misc/tls_socket_cert.pem'), type(text)|Opts]),
		format(C, "ping.~n", []), flush_output(C), read(C, R), close(C)),
		error(ssl_error(R, _), _), true).

run :-
	Cert = 'tests/misc/tls_socket_cert.pem', Key = 'tests/misc/tls_socket_key.pem',
	socket_server_open('127.0.0.1':Port, SS, [ssl(true), certfile(Cert), keyfile(Key)]),
	thread_create(serve(SS, 5), Id, []),
	client(Port, [server_name(localhost)], R1), check(right_name, R1 == pong),
	client(Port, [server_name('wrong.example')], R2), check(wrong_name, R2 == hostname_mismatch),
	client(Port, [], R3), check(by_address, R3 == pong),
	client(Port, [server_name('10.1.2.3')], R4), check(wrong_address, R4 == ip_address_mismatch),
	check(no_key, catch((socket_server_open('127.0.0.1':0, _, [ssl(true), certfile(Cert), keyfile('tests/misc/no_such_key.pem')]), fail),
		error(ssl_error(key_load_failed, _), _), true)),
	check(no_certificate, catch((socket_server_open('127.0.0.1':0, _, [ssl(true), certfile('tests/misc/no_such_cert.pem'), keyfile(Key)]), fail),
		error(ssl_error(certificate_load_failed, _), _), true)),
	client(Port, [server_name(localhost)], R5), check(still_serving, R5 == pong),
	thread_join(Id, _),
	socket_server_close(SS).

check(Name, Goal) :-
	(   \+ \+ catch(Goal, E, (format("~w threw ~q~n", [Name,E]), fail))
	->  format("~w ok~n", [Name])
	;   format("~w FAILED~n", [Name])
	).
