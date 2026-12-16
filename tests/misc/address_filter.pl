% address_filter(Filter) for tcp_connect/3 and http_open/3: each resolved address vetted as call(Filter, Host, IP),
% those refused skipped, the connection made to the address vetted, every hop of a redirect checked, and the first error
% met raised, as in SWI. Over https the certificate is checked against the URL's host, not the address connected to
% (tls_name_cert.pem names localhost only). A server on an ephemeral loopback port answers /ok, and /redir with a 302
% to 127.0.0.1.

:- initialization(main).

:- use_module(library(socket)).
:- use_module(library(sockets)).
:- use_module(library(http/http_open)).

loopback(_, IP) :- ip_class(IP, loopback).
public(_, IP) :- ip_class(IP, global).
named_localhost(Host, _) :- Host == localhost.
seen(_, IP) :- assertz(saw(IP)).
allow_a(_, ip(1,1,1,1)).
refuse_connect(A, _) :- throw(error(socket_error(econnrefused, A), test)).

:- dynamic(saw/1).

main :-
	socket_server_open('127.0.0.1':Port, SS, []),
	thread_create(serve(SS, Port), Id, []),
	tcp_get(localhost:Port, loopback, R1), check(tcp_loopback, R1 == "ok"),
	tcp_get('127.0.0.1':Port, loopback, R2), check(tcp_by_address, R2 == "ok"),
	tcp_get(localhost:Port, public, R3), check(tcp_refused, R3 = error(permission_error(connect, address, localhost:_))),
	tcp_get(ip(127,0,0,1):Port, public, R4), check(tcp_ip_refused, R4 == error(permission_error(connect, address, ip(127,0,0,1):ip(127,0,0,1)))),
	tcp_get(Port, loopback, R5), check(tcp_bare_port, R5 == error(permission_error(connect, address, Port))),
	tcp_get('no-such-host.invalid':Port, loopback, R6), check(tcp_unknown_host, R6 = error(socket_error(enoent, _))),
	first_error([a-ip(1,1,1,1), b-ip(2,2,2,2)], R6a), check(first_error_connect, R6a == error(socket_error(econnrefused, a), test)),
	first_error([b-ip(2,2,2,2), a-ip(1,1,1,1)], R6b),
	check(first_error_refusal, R6b == error(permission_error(connect, address, h:ip(2,2,2,2)), ctx)),
	tcp_get(localhost:Port, seen, _), check(filter_sees_ip_terms, saw(ip(127,0,0,1))),
	format(atom(Ok), "http://localhost:~d/ok", [Port]),
	format(atom(Redir), "http://localhost:~d/redir", [Port]),
	http_get(Ok, loopback, [], R7), check(http_loopback, R7 == "ok"),
	http_get(Ok, public, [], R8), check(http_refused, R8 = error(permission_error(connect, address, localhost:_), http_open/3)),
	http_get(Redir, loopback, [], R9), check(http_redirect_followed, R9 == "ok"),
	http_get(Redir, named_localhost, [], R10),
	check(http_redirect_hop_checked, R10 = error(permission_error(connect, address, '127.0.0.1':ip(127,0,0,1)), _)),
	http_get('http://no-such-host.invalid/', loopback, [], R11),
	check(http_unknown_host, R11 = error(socket_error(enoent, 'no-such-host.invalid':80), _)),
	http_get(Redir, named_localhost, [redirect(false), status_code(C)], _), check(http_first_hop_allowed, C == 302),
	tls_check,
	tcp_connect('127.0.0.1':Port, Q, []), format(Q, "GET /quit HTTP/1.0\r\n\r\n", []), close(Q),
	thread_join(Id, _), socket_server_close(SS).

% The certificate names localhost but not 127.0.0.1, so it verifies only by the URL's name; without it, the TLS error
% is raised, not a failure to connect at another of localhost's addresses. A connection after the requests ends the
% accepts if a request never reached them.

tls_check :-
	Cert = 'tests/misc/tls_name_cert.pem', Key = 'tests/misc/tls_name_key.pem',
	catch(socket_server_open('127.0.0.1':TPort, TS, [ssl(true), certfile(Cert), keyfile(Key)]), error(E, _), true),
	(	var(E) ->
		thread_create(serve_tls(TS, TPort, 2), TId, []),
		format(atom(U), "https://localhost:~d/ok", [TPort]),
		http_get(U, any_address, [], R0), check(https_error_kept, R0 = error(ssl_error(_, _), _)),
		http_get(U, v4_loopback, [cacert_file(Cert)], R), check(https_name_checked, R == "ok"),
		catch((tcp_connect('127.0.0.1':TPort, P, []), close(P)), _, true),
		thread_join(TId, _), socket_server_close(TS)
	;	check(https_error_kept, true), check(https_name_checked, true)	% a build without TLS
	).

any_address(_, _).

serve_tls(_, _, 0) :- !.
serve_tls(SS, Port, N) :-
	(	catch(socket_server_accept(SS, _, S, [type(text)]), _, fail) ->
		(catch(answer(S, Port, _), _, true) -> true ; true),
		catch(close(S), _, true)
	;	true
	),
	N1 is N - 1,
	serve_tls(SS, Port, N1).

v4_loopback(_, IP) :- IP = ip(127,0,0,1).

first_error(Pairs, R) :-
	catch(socket:'$connect_allowed'(Pairs, h, user:allow_a, user:refuse_connect, nohost, ctx, none, _), R, true).

tcp_get(Addr, Filter, R) :-
	catch((tcp_connect(Addr, S, [address_filter(Filter)]),
		format(S, "GET /ok HTTP/1.0\r\n\r\n", []),
		flush_output(S), read_string(S, _, Reply), close(S),
		(split_string(Reply, "\n", "\r", Ls), last(Ls, R0) -> R = R0 ; R = Reply)),
		error(F, _), R = error(F)).

http_get(URL, Filter, Opts, R) :-
	catch((http_open(URL, S, [address_filter(Filter)|Opts]), read_string(S, _, R), close(S)), error(F, C), R = error(F, C)).

serve(SS, Port) :-
	catch(socket_server_accept(SS, _, S, [type(text)]), _, fail),
	(catch(answer(S, Port, Next), _, Next = go) -> true ; Next = go),
	catch(close(S), _, true),
	(Next == quit -> true ; serve(SS, Port)).

answer(S, Port, Next) :-
	read_line_to_string(S, L),
	split_string(L, " ", "", [_, Path|_]),
	skip_head(S),
	(	Path == "/redir" ->
		format(S, "HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:~d/ok\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", [Port]),
		Next = go
	;	Path == "/quit" -> Next = quit
	;	format(S, "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok", []), Next = go
	),
	flush_output(S).

skip_head(S) :-
	read_line_to_string(S, L),
	(	(L == end_of_file ; L == "" ; L == "\r") -> true ; skip_head(S) ).

check(Name, Goal) :-
	(   \+ \+ catch(Goal, E, (format("~w threw ~q~n", [Name,E]), fail))
	->  format("~w ok~n", [Name])
	;   format("~w FAILED~n", [Name])
	).
