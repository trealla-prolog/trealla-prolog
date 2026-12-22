% Driver for tests/misc/http_hangup.sh: a client hanging up before its reply, served in the loop or spawned, gets no
% report on stderr and the server goes on; and an IPv6 Host header keeps its brackets in host(H).

:- use_module(library(http/thread_httpd)).
:- use_module(library(http/http_dispatch)).
:- use_module(library(sockets)).
:- use_module(library(lists)).

:- http_handler(root(host), host, []).
:- http_handler(root(late), late, []).
:- http_handler(root(slate), late, [spawn([])]).

:- dynamic(port/1).
:- dynamic(hung_up/0).
:- dynamic(began/0).

host(R) :- memberchk(host(H), R), format("Content-type: text/plain~n~n~s", [H]).

% The reply waits till the client has gone, and is big enough that writing it fails.

late(_) :-
	assertz(began),
	until(hung_up),
	sleep(0.1),
	format("Content-type: text/plain~n~n"),
	forall(between(1, 4096, _), format("~`xt~64|~n")).

until(G) :- between(1, 500, _), (call(G) -> ! ; sleep(0.01), fail).
until(G) :- format("timed out waiting for ~q~n", [G]).

started(Port) :- assertz(port(Port)).

% A raw request, so Host is what we say, and the body of the reply.

raw(Host, Path, Body) :-
	port(P),
	socket_client_open('127.0.0.1':P, S, []),
	format(S, "GET ~w HTTP/1.1\r\nHost: ~w\r\n\r\n", [Path, Host]),
	flush_output(S),
	read_string(S, _, Reply),
	close(S),
	string_chars(Reply, Cs),
	(append(_, ['\r', '\n', '\r', '\n'|B], Cs) -> string_chars(Body, B) ; Body = Reply).

hang_up(Path) :-
	port(P),
	socket_client_open('127.0.0.1':P, S, []),
	format(S, "GET ~w HTTP/1.1\r\nHost: localhost\r\n\r\n", [Path]),
	flush_output(S),
	close(S),
	assertz(hung_up).

main :-
	thread_create(http_server(http_dispatch, [port('127.0.0.1':0), started(started)]), T, []),
	until(port(_)),
	forall(member(H, ['[::1]:8080', '[::1]', 'example.org:80', 'example.org', 'a:b']),
		(raw(H, '/host', B), format("host ~w: ~s~n", [H, B]))),
	hang_up('/late'),
	raw(localhost, '/host', B1),
	format("after a hang-up in the loop: ~s~n", [B1]),
	retract(hung_up),
	retract(began),
	hang_up('/slate'),
	until(began),
	port(P),
	until(\+ thread_httpd:'$http_spawned'(P, _, _)),
	raw(localhost, '/host', B2),
	format("after a hang-up on a spawned thread: ~s~n", [B2]),
	http_stop_server(P, []),
	catch(raw(localhost, '/host', _), _, true),
	thread_join(T, St),
	format("stopped: ~w~n", [St]).
