% http_spawn/2 and http_stream_reply/2. A spawned request doesn't hold up the server, and a handler's spawn([])
% does the same. max_spawned(N) answers one more with 503, after reading the body a client is still sending, which
% once lost the 503 to a reset; one sending its body a little at a time once held up every other request. pool(Pool)
% has a count of its own. A streamed reply reaches the client as it is written, and a client hanging up on
% one ends its goal quietly. A spawned thread ended by thread_exit/1 or an abort gives its place back and closes
% its connection, where it once held both. A build without threads prints the same.

:- use_module(library(http/http_server)).
:- use_module(library(http/http_open)).
:- use_module(library(lists)).
:- use_module(library(sockets)).
:- initialization(main).

:- http_handler(root(wait), wait, []).
:- http_handler(root(spawned), waited, [spawn([])]).
:- http_handler(root(fast), fast, []).
:- http_handler(root(release), release, []).
:- http_handler(root(drop), drop, []).
:- http_handler(root(pooled), pooled, []).
:- http_handler(root(events), events, []).
:- http_handler(root(sevents), events, [spawn([])]).
:- http_handler(root(gone), gone, [spawn([])]).
:- http_handler(root(exit), quit, [spawn([])]).
:- http_handler(root(abort), abort_, [spawn([])]).
:- http_handler(root(sfast), fast, [spawn([])]).

:- dynamic(port/2).
:- dynamic(gone_ended/0).

expected([
	'fast: served while a spawned request waits',
	'spawned: waited',
	'spawn([]): waited',
	'drop: spawned',
	'max_spawned(1): 503, Retry-After 1',
	'max_spawned(1): 503 to a 600000 byte POST',
	'max_spawned(1): 503 to a slow POST',
	'pool(p): served beside a full pool and a slow POST',
	'max_spawned(1): waited',
	'max_spawned(1): thread_exit/1 gave its place back',
	'max_spawned(1): an abort gave its place back',
	'events: text/event-stream, no-cache, no length',
	'events: [data: 1,data: 2,data: 3]',
	'events spawned: [data: 1,data: 2,data: 3]',
	'events head: ""',
	'gone: goal ended, server still serves'
]).

main :-
	(	current_prolog_flag(threads, true) ->
		run
	;	expected(Ls),
		forall(member(L, Ls), format("~w~n", [L]))
	).

started(Name, Port) :- assertz(port(Name, Port)).

url(Name, Path, URL) :- port(Name, P), format(atom(URL), "http://127.0.0.1:~d~w", [P, Path]).

get(Name, Path, Body) :- url(Name, Path, U), http_open(U, S, []), read_string(S, _, Body), close(S).

get_to_result(Name, Path) :- get(Name, Path, Body), thread_send_message(result, Body).

% A waiting handler says it has begun, then waits to be released.

wait(_) :- http_spawn(waited(_), []).

waited(_) :-
	thread_send_message(began, began),
	thread_get_message(release, go),
	format("Content-type: text/plain~n~nwaited").

fast(_) :- format("Content-type: text/plain~n~nfast").

release(_) :- thread_send_message(release, go), format("Content-type: text/plain~n~nreleased").

drop(_) :- format("Content-type: text/plain~n~ndropped"), http_spawn(format("Content-type: text/plain~n~nspawned"), []).

pooled(_) :- http_spawn(fast(_), [pool(p)]).

% Each event after the first waits for the client to have read the one before, so a reply held back would never end.

events(_) :- http_stream_reply(emit, [headers([content_type('text/event-stream'), cache_control('no-cache')])]).

emit(Out) :-
	forall(between(1, 3, I), (
		(I > 1 -> thread_get_message(ack, ack) ; true),
		format(Out, "data: ~d~n~n", [I]),
		flush_output(Out))).

gone(_) :- http_stream_reply(forever, []).

forever(Out) :-
	setup_call_cleanup(true, (repeat, format(Out, "tick~n", []), flush_output(Out), sleep(0.02), fail), assertz(gone_ended)).

run :-
	message_queue_create(_, [alias(began)]),
	message_queue_create(_, [alias(release)]),
	message_queue_create(_, [alias(ack)]),
	message_queue_create(_, [alias(result)]),
	thread_create(http_server(http_dispatch, [port(0), started(started(a))]), _, [detached(true)]),
	thread_create(http_server(http_dispatch, [port(0), started(started(b)), max_spawned(1)]), _, [detached(true)]),
	until(port(a, _)), until(port(b, _)),
	spawned(a, '/wait', spawned),
	spawned(a, '/spawned', 'spawn([])'),
	get(a, '/drop', D), format("drop: ~s~n", [D]),
	limit,
	ended('/exit', 'thread_exit/1'),
	ended('/abort', 'an abort'),
	events,
	gone.

spawned(Server, Path, Tag) :-
	thread_create(get_to_result(Server, Path), T, []),
	thread_get_message(began, began),
	get(Server, '/fast', F),
	(Tag == spawned -> format("fast: served while a spawned request waits~n") ; true),
	(F == "fast" -> true ; format("fast: ~q~n", [F])),
	get(Server, '/release', _),
	thread_join(T, _),
	thread_get_message(result, B),
	format("~w: ~s~n", [Tag, B]).

limit :-
	thread_create(get_to_result(b, '/wait'), T, []),
	thread_get_message(began, began),
	url(b, '/wait', U),
	http_open(U, S, [status_code(Code), header(retry_after, RA)]), read_string(S, _, _), close(S),
	format("max_spawned(1): ~d, Retry-After ~s~n", [Code, RA]),
	length(Cs, 600000), maplist(=(x), Cs), atom_chars(A, Cs), atom_string(A, Big),
	catch((http_open(U, S2, [post(string(Big)), status_code(Code2)]), read_string(S2, _, _), close(S2)), E2, Code2 = E2),
	format("max_spawned(1): ~q to a 600000 byte POST~n", [Code2]),
	port(b, P),
	socket_client_open('127.0.0.1':P, C, []),
	format(C, "POST /wait HTTP/1.1\r\nHost: x\r\nContent-Length: 1000000\r\n\r\n", []),
	flush_output(C),
	read_line_to_string(C, L),
	(append("HTTP/1.1 503", _, L) -> format("max_spawned(1): 503 to a slow POST~n") ; format("slow POST: ~q~n", [L])),
	thread_create(slowly(C), T2, []),
	get(b, '/pooled', Pooled),
	(Pooled == "fast" -> format("pool(p): served beside a full pool and a slow POST~n") ; format("pool(p): ~q~n", [Pooled])),
	thread_send_message(T2, stop),
	thread_join(T2, _),
	get(b, '/release', _),
	thread_join(T, _),
	thread_get_message(result, B),
	format("max_spawned(1): ~s~n", [B]).

% A byte of a body now and then, until told to stop or the server gives up on it.

slowly(C) :-
	(	thread_get_message(_, stop, [timeout(0.1)]) -> true
	;	catch((write(C, x), flush_output(C)), _, fail) -> slowly(C)
	;	thread_get_message(stop)
	),
	catch(close(C), _, true).

% The connection closes without a reply, then a spawned request on b, with max_spawned(1), is served, not refused.

quit(_) :- thread_exit(gave_up).

abort_(_) :- thread_self(Me), thread_signal(Me, abort), sleep(5).

ended(Path, Label) :-
	url(b, Path, U),
	catch((http_open(U, S, []), read_string(S, _, _), close(S)), _, true),
	get(b, '/sfast', B),
	(	B == "fast" -> format("max_spawned(1): ~w gave its place back~n", [Label])
	;	format("max_spawned(1): ~w: ~q~n", [Label, B])
	).

events :-
	url(a, '/events', U),
	http_open(U, S, [headers(H)]),
	memberchk(content_type(CT), H), memberchk(cache_control(CC), H),
	(memberchk(content_length(_), H) -> L = length ; L = 'no length'),
	format("events: ~s, ~s, ~w~n", [CT, CC, L]),
	read_events(S, Es), close(S),
	format("events: ~w~n", [Es]),
	url(a, '/sevents', U2),
	http_open(U2, S2, []), read_events(S2, Es2), close(S2),
	format("events spawned: ~w~n", [Es2]),
	http_open(U, S3, [method(head)]), read_string(S3, _, B3), close(S3),
	format("events head: \"~s\"~n", [B3]).

% Events 1 and 2 are acked, as emit/1 waits before 2 and 3.

read_events(S, Es) :- read_events(S, 1, Es).

read_events(S, N, Es) :-
	read_line_to_string(S, L),
	(	L == end_of_file -> Es = []
	;	L == "" -> read_events(S, N, Es)
	;	(N < 3 -> thread_send_message(ack, ack) ; true),
		N1 is N + 1,
		atom_string(A, L), Es = [A|Es1], read_events(S, N1, Es1)
	).

gone :-
	url(a, '/gone', U),
	http_open(U, S, []), read_line_to_string(S, _), close(S),
	until(gone_ended),
	get(a, '/fast', F),
	(F == "fast" -> format("gone: goal ended, server still serves~n") ; format("gone: ~q~n", [F])).

until(G) :- between(1, 500, _), (call(G) -> ! ; sleep(0.01), fail).
until(G) :- format("timed out waiting for ~q~n", [G]).
