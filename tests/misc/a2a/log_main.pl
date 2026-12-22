% Driver for tests/misc/a2a_log.sh: tasks whose goal raises, sent one after another to a server on port 3416 (loopback)
% whose error output can't be written.

:- use_module(library(a2a)).
:- use_module(library(http/thread_httpd)).

:- dynamic(up/1).

ready(Port) :- assertz(up(Port)).

wait_up(N) :- (up(_) -> true ; N > 0, sleep(0.02), N1 is N - 1, wait_up(N1)).

agent([text(T)|_]) :- (T == "raise" -> open('/no/such/file', read, _) ; a2a_reply(T)).

send(T) :-
	catch(a2a_send('http://127.0.0.1:3416/', T, R, []), error(E, _), R = E),
	(	R = task(_, _, State, Info), memberchk(message([text(M)|_]), Info) -> format("~s: ~w, ~s~n", [T, State, M])
	;	format("~s: ~q~n", [T, R])
	).

main :-
	thread_create(a2a_serve(http(3416), goal(agent), [started(ready)]), T, []),
	wait_up(200),
	maplist(send, ["raise", "raise", "hello"]),
	http_stop_server(3416, []),
	thread_join(T, S),
	format("stopped: ~w~n", [S]).
