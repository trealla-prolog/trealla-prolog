% Driver for tests/misc/http_accept_shortage.sh: an http_server/2 whose accept finds no stream or descriptor free
% reports it and goes on, where its accept loop used to end. streams/0 fills the stream table with /dev/null but for one,
% which the first client takes; fds/0, run with few descriptors, fills them and frees them one at a time.

:- use_module(library(http/thread_httpd)).
:- use_module(library(sockets)).

:- dynamic(up/1).
:- dynamic(got/2).

h(_) :- format("Content-type: text/plain~n~nhello").

ready(Port) :- assertz(up(Port)).

until(G) :- (G -> true ; sleep(0.02), until(G)).

server(T, Port) :-
	retractall(up(_)),
	thread_create(http_server(h, [port('127.0.0.1':0), started(ready)]), T, []),
	until(up(_)),
	up(Port).

stop(T, Port) :-
	http_stop_server(Port, []),
	get(Port, _),
	thread_join(T, St),
	format("server ended: ~w~n", [St]).

fill(Ss) :- catch((open('/dev/null', read, S), fill(Ss0), Ss = [S|Ss0]), error(_, _), Ss = []).

get(Port, R) :-
	catch((socket_client_open('127.0.0.1':Port, C, [type(text)]),
		format(C, "GET / HTTP/1.0\r\n\r\n", []), flush_output(C),
		read_string(C, _, Reply), close(C),
		(split_string(Reply, "\n", "\r", Ls), last(Ls, R0) -> R = R0 ; R = Reply)),
		error(_, _), R = "").

shown(Label, R) :- (R == "" -> format("~w: no reply~n", [Label]) ; format("~w: ~s~n", [Label, R])).

% A client on a thread of its own, its reply as got(Tag, R).

client(Tag, Port) :- thread_create((get(Port, R), assertz(got(Tag, R))), _, [detached(true)]).

streams :-
	server(T, Port),
	fill([S1|Ss]),
	close(S1),
	get(Port, R1),
	shown('short of streams', R1),
	maplist(close, Ss),
	sleep(0.7),
	get(Port, R2),
	shown('streams free', R2),
	stop(T, Port).

% With no descriptor for accept it fails, and is tried again half a second later; the client waiting then is dropped or
% served, as the OS has it, and the next is served. With one descriptor for accept but none for the stream's other
% half, that connection is dropped, and the next is served.

fds :-
	server(T, Port),
	fill([A1|As]),
	close(A1),
	client(a, Port),
	sleep(0.3),
	maplist(close, As),
	until(got(a, _)),
	sleep(0.7),
	get(Port, RA),
	shown('after no descriptor for accept', RA),
	fill([B1, B2|Bs]),
	close(B1),
	close(B2),
	get(Port, RB),
	shown('a descriptor for accept but not the stream', RB),
	maplist(close, Bs),
	sleep(0.7),
	get(Port, RC),
	shown('after that', RC),
	stop(T, Port).
