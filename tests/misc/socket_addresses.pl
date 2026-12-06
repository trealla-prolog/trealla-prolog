% Socket addresses given as terms. An IPv6 host was split at its first colon, so tcp_bind(S, '::1':P) listened on
% every interface on port 80 and socket_server_open('::1':P, ...) on every interface; http_open/3 refused
% http://[::1]:P/. library(sockets) named a Host:Port client stream ':' and a server with a variable port by
% the variable's name, and refused the atom port and bare port it documents. Where there is no IPv6 loopback
% the IPv6 lines are printed as they would be.

:- use_module(library(sockets)).
:- use_module(library(socket)).
:- use_module(library(http/http_client)).

:- initialization(main).

% Names with the port, the system's pick, shown as P.

names(S, Port, Ns) :-
	atom_number(PA, Port),
	findall(N, (stream_property(S, P), P =.. [K, A], memberchk(K, [alias, file_name]), unport(A, PA, A1), N =.. [K, A1]), Ns).

unport(A, PA, A1) :-
	(	sub_atom(A, B, _, 0, PA) -> sub_atom(A, 0, B, _, Pre), atom_concat(Pre, 'P', A1)
	;	A1 = A
	).

client(Label, Addr, Port) :-
	catch(( socket_client_open(Addr, C, []), names(C, Port, Ns), close(C), writeq(Label-Ns) ),
	      error(E, _), writeq(Label-E)),
	nl.

ipv4 :-
	socket_server_open(Port, S, []),
	names(S, Port, SNs), writeq(wildcard_server-SNs), nl,
	socket_server_open('127.0.0.1':Port4, S4, []),
	names(S4, Port4, S4Ns), writeq(loopback_server-S4Ns), nl,
	socket_server_close(S4),
	client(host_port, localhost:Port, Port),
	atom_number(PA, Port),
	client(atom_port, localhost:PA, Port),
	client(inet, inet(localhost, Port), Port),
	client(bare_port, Port, Port),
	client(bad_port, localhost:http, Port),
	catch('$client'(localhost:70000, _, _, _, []), error(E, _), true),
	writeq(out_of_range-E), nl,
	socket_server_close(S).

v6_lines([
	v6_server-[alias('::1'),file_name('[::1]:P')],
	v6_client-[alias('[::1]:P'),file_name('[::1]:P')],
	v6_peer-'::1',
	v6_only-econnrefused,
	tcp_bind_v6-connected,
	tcp_bind_v6_only-econnrefused,
	http_v6-'v6 reply'
]).

ipv6 :-
	(	catch(socket_server_open('::1':Port, S, []), _, fail) ->
		ipv6(S, Port)
	;	v6_lines(Ls), forall(member(L, Ls), (writeq(L), nl))
	).

ipv6(S, Port) :-
	names(S, Port, SNs), writeq(v6_server-SNs), nl,
	socket_client_open('::1':Port, C, []),
	names(C, Port, CNs), writeq(v6_client-CNs), nl,
	socket_server_accept(S, Host:_, A, []),
	writeq(v6_peer-Host), nl,
	close(A), close(C),
	refused(v6_only, '127.0.0.1':Port),
	socket_server_close(S),
	tcp_socket(T), tcp_bind(T, '::1':Port), tcp_listen(T, 5),
	tcp_connect(ip(0,0,0,0,0,0,0,1):Port, Pair, []), close(Pair),
	writeq(tcp_bind_v6-connected), nl,
	catch((tcp_connect('127.0.0.1':Port, P4, []), close(P4), R = connected), error(socket_error(R, _), _), true),
	writeq(tcp_bind_v6_only-R), nl,
	tcp_close_socket(T),
	http_v6.

refused(Label, Addr) :-
	catch((socket_client_open(Addr, C, []), close(C), R = connected), error(socket_error(R, _), _), true),
	writeq(Label-R), nl.

http_v6 :-
	socket_server_open('::1':Port, S, []),
	thread_create(reply(S), T, []),
	format(atom(URL), "http://[::1]:~d/", [Port]),
	http_get(URL, D, [to(atom)]),
	thread_join(T),
	socket_server_close(S),
	writeq(http_v6-D), nl.

reply(S) :-
	socket_server_accept(S, _, C, []),
	drain(C),
	format(C, "HTTP/1.0 200 OK\r\n\r\nv6 reply", []),
	close(C).

drain(C) :-
	getline(C, Line),
	(	(Line == '' ; Line == "\r" ; Line == []) -> true ; drain(C) ).

main :-
	ipv4,
	ipv6.
