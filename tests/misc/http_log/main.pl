% Driver for tests/misc/http_log.sh: requests whose goal prints on user_error, raises, there or on a thread of its own,
% or fails, sent one after another to an http_server/2 on port 3417 (loopback).

:- use_module(library(http/http_client)).
:- use_module(library(http/thread_httpd)).

:- dynamic(up/1).

ready(Port) :- assertz(up(Port)).

wait_up(N) :- (up(_) -> true ; N > 0, sleep(0.02), N1 is N - 1, wait_up(N1)).

handle(R) :- memberchk(path(P), R), handle_(P).

handle_("/print") :- format(user_error, "printed~n", []).
handle_("/raise") :- open('/no/such/file', read, _).
handle_("/spawn") :- http_spawn(throw(boom), []).
handle_("/say") :- throw(http_reply(server_error(said))).
handle_("/ok") :- format("Content-type: text/plain~n~nhello~n").

get(P) :-
	atom_concat('http://127.0.0.1:3417', P, U),
	catch((http_get(U, B, [status_code(C), timeout(5)]), (B == [] -> format("~w: ~w~n", [P, C]) ; format("~w: ~w ~s", [P, C, B]))), error(E, _),
		format("~w: ~q~n", [P, E])).

main :-
	thread_create(http_server(handle, [port('127.0.0.1':3417), started(ready)]), T, []),
	wait_up(200),
	maplist(get, ['/ok', '/print', '/raise', '/spawn', '/say', '/fail', '/ok']),
	http_stop_server(3417, []),
	thread_join(T, S),
	format("stopped: ~w~n", [S]).
