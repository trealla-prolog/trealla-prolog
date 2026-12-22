:- module(thread_httpd, [http_server/2, http_stop_server/2, http_switch_protocol/2, http_spawn/2, http_stream_reply/2]).

/** HTTP server, after SWI-Prolog's library(http/thread_httpd).

http_server(:Goal, +Options) serves HTTP on port(Port), calling
Goal(Request) for each request. Unlike SWI-Prolog's it serves one
request at a time, unless a handler moves its request to a thread of
its own with http_spawn/2, and it does not return until
http_stop_server/2 is called, so it is usually the last thing a program
does. With threads, each connection's TLS handshake and request line
and headers are read on a thread of the connection's own, so a client
that says nothing holds up no other, and the requests read are served
in turn on the caller's thread. At most 16 connections from one address,
and 256 in all, are held being read or waiting their turn; one more is
closed unanswered.

Options:

  * port(?Port): an integer, Host:Port, or 0 or unbound for any free port.
  * ssl([certificate_file(File), key_file(File)]): serve HTTPS.
  * timeout(Secs): how long a TLS handshake may take, and reading a
    request wait for more input, 60 by default, or infinite. A connection
    slower than that is closed, so it can't hold up the requests behind it.
    With threads, the handshake, request line and headers together may
    take that long.
  * started(:Started): call(Started, Port) once the socket listens and
    before the first accept, Port being the bound port. If it fails or
    raises an error, the server closes and so does http_server/2. Started
    runs in Goal's module unless qualified.
  * max_spawned(N): at most N requests on threads of their own from
    http_spawn/2 at once, 100 by default, or infinite. One more is
    answered 503 Service Unavailable, with Retry-After: 1. Each pool(Pool)
    has a count of its own.

A client whose TLS handshake fails, such as one sending plain HTTP to
HTTPS, is dropped, and the server goes on.

Other options, such as workers(N), are accepted and ignored.

Request is a list of fields: method(M) (lower case), path(P), search(Q)
(a list of Name=Value), request_uri(U), http_version(Major-Minor),
protocol(http|https), peer(ip(A,B,C,D)), host(H), port(P), input(S),
and each header as Name(Value), or as header(Name, Value) if no atom has
that name yet, so a client can't add to the atom table. Text values are
strings; content_length is an integer.

Goal writes a CGI-style reply to current output: header lines, a blank
line, then the body. Status: Code sets the status, Location: alone makes
it a 302. Goal may instead throw http_reply(Reply), Reply one of
not_found(Path), forbidden(Path), moved(URL), moved_temporary(URL),
see_other(URL), bad_request(Why), method_not_allowed(Method, Path),
server_error(Why) or busy (a 503). Anything else thrown, or Goal
failing, is a 500; what was thrown is printed on user_error and not
sent, as it can name the server's files. server_error(Why) sends Why.

http_spawn(:Goal, +Options), as in SWI-Prolog, moves the rest of the
request to a thread of its own, so the server goes back to accepting at
once: a handler that waits, on a model or a long computation, holds up
no other request. Goal runs as a handler does, its output captured and
sent as the reply when it ends, and it may call http_stream_reply/2 or
http_switch_protocol/2. pool(Pool) counts the request among Pool's, any
ground term, so that one kind of request can't take every thread: at most
max_spawned(N) in each pool, where SWI-Prolog's pools each have a size of
their own. The other options go to thread_create/3. Output the handler
wrote before the call is dropped. Without threads, Goal runs in the
server's loop. See max_spawned(N) for the limit.

http_stream_reply(:Goal, +Options) replies 200 at once, with any
headers([Name(Value), ...]) given (Content-Type text/plain unless one
is), Connection: close and no Content-Length, then calls
call(Goal, Out) on the connection. What Goal writes to Out goes to the
client as it is flushed, and the body ends when the server closes the
connection after Goal, as HTTP/1.1 allows: for Server-Sent Events, say,
with content_type('text/event-stream'). Errors after the reply has begun
can't change it, and are reported only if they aren't a client gone
away. A stream that lasts belongs in http_spawn/2, or it holds up the
server.

http_switch_protocol(:Goal, +Options), as in SWI-Prolog, hands the
connection over: the server replies 101 Switching Protocols, with any
headers([Name(Value), ...]) given, and calls call(Goal, In, Out) on the
raw connection, to go on in another protocol such as WebSocket. In and
Out are the one socket stream here, so close it once. It comes with no
timeout, whatever the server's. If Goal succeeds the connection is its
own, to close when done or to pass to a thread; if it fails or throws,
the server closes it. Goal runs in the server's own loop, which serves
one request at a time, so a long-lived protocol should run in a thread
Goal creates.
*/

:- use_module(library(lists)).
:- use_module(library(sockets)).

:- meta_predicate(http_server(1, +)).
:- meta_predicate(http_switch_protocol(2, +)).
:- meta_predicate(http_spawn(0, +)).
:- meta_predicate(http_stream_reply(1, +)).

http_switch_protocol(Goal, Options) :-
	must_be(list, Options),
	throw(http_reply(switching_protocols(Goal, Options))).

http_spawn(Goal, Options) :-
	must_be(list, Options),
	throw(http_reply(spawn(Goal, Options))).

http_stream_reply(Goal, Options) :-
	must_be(list, Options),
	throw(http_reply(stream(Goal, Options))).

:- dynamic('$http_stop'/1).
:- dynamic('$http_spawned'/3).
:- dynamic('$http_queue'/2).
:- dynamic('$http_held'/3).

:- initialization(catch(mutex_create(_, [alias('$http_queues')]), _, true)).

http_server(Goal, Options) :-
	(memberchk(port(Port0), Options) -> any_port(Port0, Port) ; true),
	(	memberchk(ssl(SSL), Options) ->
		(memberchk(certificate_file(Cert), SSL) -> true ; Cert = 'fullchain.pem'),
		(memberchk(key_file(Key), SSL) -> true ; Key = 'privkey.pem'),
		SockOpts = [ssl(true), certfile(Cert), keyfile(Key)],
		Scheme = https
	;	SockOpts = [], Scheme = http
	),
	(memberchk(timeout(T), Options) -> timeout_option(T) ; T = 60),
	(memberchk(max_spawned(Max), Options) -> max_spawned_option(Max) ; Max = 100),
	socket_server_open(Port, S, SockOpts),
	(Port = _:PortNum -> true ; PortNum = Port),
	print_message(informational, format("Started server at ~a://localhost:~w/", [Scheme, PortNum])),
	retractall('$http_stop'(PortNum)),
	setup_call_cleanup(true, (started(Goal, Options, PortNum), serve_on(S, Goal, Scheme, PortNum, T, Max)), catch(socket_server_close(S), _, true)).

% Port 0 is left unbound, so socket_server_open/3 binds it to the port the system picks.

any_port(Port0, Port) :-
	(	Port0 == 0 -> true
	;	nonvar(Port0), Port0 = Host:P, P == 0 -> Port = Host:_
	;	Port = Port0
	).

started(Goal, Options, Port) :-
	(	memberchk(started(G0), Options) ->
		strip_module(Goal, M, _),
		(G0 = _:_ -> G = G0 ; G = M:G0),
		call(G, Port)
	;	true
	).

timeout_option(T) :-
	(	T == infinite -> true
	;	number(T), T > 0 -> true
	;	var(T) -> throw(error(instantiation_error, http_server/2))
	;	throw(error(domain_error(timeout, T), http_server/2))
	).

max_spawned_option(N) :-
	(	N == infinite -> true
	;	integer(N), N >= 0 -> true
	;	var(N) -> throw(error(instantiation_error, http_server/2))
	;	throw(error(domain_error(max_spawned, N), http_server/2))
	).

%% http_stop_server(+Port, +Options)
%
% The server on Port stops once the request in hand is done.

http_stop_server(Port, _) :-
	assertz('$http_stop'(Port)),
	(	current_prolog_flag(threads, true) ->
		with_mutex('$http_queues', forall('$http_queue'(Port, Q), catch(thread_send_message(Q, stop), _, true)))
	;	true
	).

% With threads, the server's thread takes requests from a queue of its own, which an acceptor thread's readers fill
% (acceptor/5); without, it accepts and reads each itself (accept_loop/6). Stopping takes the queue out of
% '$http_queue'/2 first, so no reader adds to it after, and closes the connections left on it.

serve_on(S, Goal, Scheme, Port, T, Max) :-
	(	current_prolog_flag(threads, true) ->
		message_queue_create(Q),
		setup_call_cleanup(
			start_acceptor(S, Q, Scheme, Port, T, A),
			request_loop(Q, Goal, Port, Max),
			stop_acceptor(S, Q, A))
	;	accept_loop(S, Goal, Scheme, Port, T, Max)
	).

start_acceptor(S, Q, Scheme, Port, T, A) :-
	with_mutex('$http_queues', assertz('$http_queue'(Port, Q))),
	catch(thread_create(acceptor_(S, Q, Scheme, Port, T), A, []), E,
		(with_mutex('$http_queues', retractall('$http_queue'(_, Q))), message_queue_destroy(Q), throw(E))).

stop_acceptor(S, Q, A) :-
	with_mutex('$http_queues', retractall('$http_queue'(_, Q))),
	catch(socket_server_close(S), _, true),		% wakes the acceptor's accept
	catch(thread_join(A, _), _, true),
	drain(Q),
	catch(message_queue_destroy(Q), _, true),
	retractall('$http_held'(Q, _, _)).

drain(Q) :-
	(	thread_get_message(Q, M, [timeout(0)]) ->
		(M = req(C, _) -> unhold(Q, C), catch(close(C), _, true) ; true),
		drain(Q)
	;	true
	).

% A connection's record goes before the connection is closed, so none given its stream after loses its own.

unhold(Q, C) :-
	ignore(retract('$http_held'(Q, _, C))).

live(Q) :- '$http_queue'(_, Q).

request_loop(Q, Goal, Port, Max) :-
	(	retract('$http_stop'(Port)) ->
		true
	;	thread_get_message(Q, M),
		(	M == stop -> retractall('$http_stop'(Port))
		;	M = ended(E) -> throw(E)
		;	M = req(C, Request) -> unhold(Q, C), serve_request(C, Request, Goal, Port, Max), request_loop(Q, Goal, Port, Max)
		;	request_loop(Q, Goal, Port, Max)
		)
	).

% The acceptor: each connection read on a thread of its own, if there is room, as accept_loop/6 has the errors. One
% that ends the server goes to the queue, to be raised there, as does any other ball. '$http_held'/3 has the
% connections being read or waiting their turn on the queue.

acceptor_(S, Q, Scheme, Port, T) :-
	catch(acceptor(S, Q, Scheme, Port, T), B, ended(Q, B)).

ended(Q, B) :-
	with_mutex('$http_queues', (live(Q) -> thread_send_message(Q, ended(B)) ; true)).

acceptor(S, Q, Scheme, Port, T) :-
	(	catch('$accept_tcp'(S, C), error(E, Ctx), true) ->
		(	var(E) -> admit(C, Q, Scheme, Port, T), acceptor(S, Q, Scheme, Port, T)
		;	\+ live(Q) -> true
		;	(E = resource_error(_) ; E = socket_error(N, _), memberchk(N, [emfile, enfile, unknown])) ->
			report(error(E, Ctx)),
			sleep(0.5),
			acceptor(S, Q, Scheme, Port, T)
		;	ended(Q, error(E, Ctx))
		)
	;	acceptor(S, Q, Scheme, Port, T)
	).

admit(C, Q, Scheme, Port, T) :-
	(catch('$peer_addr'(C, Addr, PP), _, fail) -> true ; Addr = '', PP = 0),
	(	with_mutex('$http_queues', room(Q, Addr, C)) ->
		(	catch(thread_create(reader(C, Addr:PP, Q, Scheme, Port, T), _, [detached(true)]), _, fail) -> true
		;	unhold(Q, C),
			catch(close(C), _, true)
		)
	;	catch(close(C), _, true)
	).

room(Q, Addr, C) :-
	findall(A, '$http_held'(Q, A, _), As),
	length(As, N),
	N < 256,
	include(==(Addr), As, Same),
	length(Same, K),
	K < 16,
	assertz('$http_held'(Q, Addr, C)).

% A reader: the handshake, request line and headers within the timeout as a whole, then the request to the queue,
% or the connection closed.

reader(C, Peer, Q, Scheme, Port, T) :-
	setup_call_cleanup(
		true,
		(	catch(read_head(C, Peer, Scheme, Port, T, Out), E, (gone_or_report(E, C), Out = close)) -> true
		;	Out = close
		),
		reader_done(C, Q, Out)).

reader_done(C, Q, Out) :-
	with_mutex('$http_queues', (
		(	nonvar(Out), Out = req(R), live(Q) -> thread_send_message(Q, req(C, R)), Sent = true
		;	unhold(Q, C), Sent = false
		)
	)),
	(Sent == true -> true ; catch(close(C), _, true)).

read_head(C, Peer, Scheme, Port, T, Out) :-
	(	T == infinite -> true
	;	set_stream(C, timeout(T)),
		'$monotonic_time'(Now),
		D is Now + T,
		nb_setval('$http_head_deadline', D)
	),
	(	Scheme == https, \+ tls_accept(C, T) ->
		Out = close
	;	read_line(C, Line),
		(	Line == end_of_file -> Out = close
		;	read_request(Line, C, Peer, Scheme, Port, Request) ->
			(T == infinite -> true ; set_stream(C, timeout(T))),
			Out = req(Request)
		;	send_reply(C, get, reply(400, [], "Bad Request\n")),
			Out = close
		)
	).

tls_accept(C, T) :-
	(T == infinite -> Ms = 0 ; Ms is min(ceiling(T * 1000.0), 2147483647)),
	'$accept_tls'(C, Ms).

% The timeout bounds the TLS handshake, then each read of the request.
% An accept that fails is a client whose handshake failed or timed out,
% such as plain HTTP sent to HTTPS: the next is waited for. One that runs
% out of streams or descriptors is reported, and the next is
% waited for half a second later, so the server outlives the shortage.

accept_loop(S, Goal, Scheme, Port, T, Max) :-
	(	retract('$http_stop'(Port)) ->
		true
	;	( T == infinite -> Opts = [] ; Opts = [timeout(T)] ),
		(	catch(socket_server_accept(S, Peer, C, Opts), error(E, Ctx), true) ->
			(	var(E) -> serve(C, Peer, Goal, Scheme, Port, Max)
			;	(E = resource_error(_) ; E = socket_error(N, _), memberchk(N, [emfile, enfile, unknown])) ->
				report(error(E, Ctx)),
				sleep(0.5)
			;	throw(error(E, Ctx))
			)
		;	true
		),
		accept_loop(S, Goal, Scheme, Port, T, Max)
	).

% A connection handed over by http_switch_protocol/2 is the goal's to
% close, and one moved by http_spawn/2 its thread's; every other one is
% closed here. One that times out, ends before a request, or hangs up
% before its reply is closed without a word, as a client going quiet is
% no error of ours.

serve(C, Peer, Goal, Scheme, Port, Max) :-
	(	catch(serve_(C, Peer, Goal, Scheme, Port, Max, Kept), E, (gone_or_report(E, C), Kept = false)) -> true
	;	Kept = false
	),
	(	Kept == true -> true ; catch(close(C), _, true) ).

quiet_or_report(error(timeout_error(read, _), _)) :- !.
quiet_or_report(E) :- report(E).

% An error output that can't be written, such as a pipe whose reader has gone, doesn't stop the server.

report(E) :-
	catch(format(user_error, "% http_server: ~q~n", [E]), error(_, _), true).

serve_(C, Peer, Goal, Scheme, Port, Max, Kept) :-
	read_line(C, Line),
	(	Line == end_of_file ->		% closed before a request: no one to answer
		Kept = false
	;	read_request(Line, C, Peer, Scheme, Port, Request) ->
		serve_request_(C, Request, Goal, Port, Max, Kept)
	;	send_reply(C, get, reply(400, [], "Bad Request\n")), Kept = false
	).

% A request a reader has read, served as serve/6 serves one, on the server's thread.

serve_request(C, Request, Goal, Port, Max) :-
	(	catch(serve_request_(C, Request, Goal, Port, Max, Kept), E, (gone_or_report(E, C), Kept = false)) -> true
	;	Kept = false
	),
	(	Kept == true -> true ; catch(close(C), _, true) ).

serve_request_(C, Request, Goal, Port, Max, Kept) :-
	memberchk(method(Method), Request),
	run_goal(call(Goal, Request), Reply),
	respond(Reply, C, Method, loop(Port, Max, Request), Kept).

% respond(+Reply, +C, +Method, +Where, -Kept): Where is loop(Port, Max, Request) in the server's loop, or
% spawned on a request's own thread, where a further http_spawn/2 runs in place.

respond(switch(Goal, Options), C, _, _, Kept) :- !,
	switch_protocol(C, Goal, Options, Kept).
respond(stream(Goal, Options), C, Method, _, false) :- !,
	stream_reply(C, Method, Goal, Options).
respond(spawn(Goal, Options), C, Method, Where, Kept) :- !,
	spawn(Where, Goal, Options, C, Method, Kept).
respond(Reply, C, Method, _, false) :-
	send_reply(C, Method, Reply).

% A spawned request is counted in its pool under its connection, which stays open, so unique, until its thread has
% uncounted it.

spawn(loop(Port, Max, Request), Goal, Options0, C, Method, Kept) :-
	current_prolog_flag(threads, true),
	!,
	(select(pool(Pool), Options0, Options) -> true ; Pool = [], Options = Options0),
	(	pool_full(Port, Pool, Max) -> refuse(C, Method, Request, Port, Kept)
	;	assertz('$http_spawned'(Port, C, Pool)),
		(catch(thread_create(spawned(Goal, C, Method, Port), _, [detached(true)|Options]), E, true) -> true ; E = failed),
		(	var(E) -> Kept = true
		;	retract('$http_spawned'(Port, C, _)),
			report(E),
			refuse(C, Method, Request, Port, Kept)
		)
	).
spawn(_, Goal, _, C, Method, Kept) :-
	run_goal(Goal, Reply),
	respond(Reply, C, Method, spawned, Kept).

pool_full(Port, Pool, Max) :-
	Max \== infinite,
	findall(x, ('$http_spawned'(Port, _, P), P == Pool), Xs),
	length(Xs, N),
	N >= Max.

% The 503, then the request's body read and dropped: a socket closed with input unread is reset, and a client still
% sending would lose the 503 to the reset. That is done on a thread, as a client sending slowly held up the server's
% loop, at most 16 at once; one more is closed with its body unread.

refuse(C, Method, Request, Port, Kept) :-
	http_reply(busy, Reply),
	send_reply(C, Method, Reply),
	(	memberchk(content_length(Len), Request), integer(Len), Len > 0, \+ pool_full(Port, '$refused', 16) ->
		assertz('$http_spawned'(Port, C, '$refused')),
		(	catch(thread_create(refused(C, Port, Len), _, [detached(true)]), _, fail) -> Kept = true
		;	retract('$http_spawned'(Port, C, _)), Kept = false
		)
	;	Kept = false
	).

refused(C, Port, Len) :-
	setup_call_cleanup(true, drop_body(C, Len), spawned_done(Port, C, false)).

% Up to 1 MB of a body read and dropped, half a second at most between reads and 5 seconds in all. '$bread'/3 waits for
% the one byte, then takes what has come with it.

drop_body(C, Len) :-
	N is min(Len, 1048576),
	'$monotonic_time'(Now),
	D is Now + 5,
	catch(drop_body_(C, N, D), _, true).

drop_body_(C, N, D) :-
	'$monotonic_time'(Now),
	(	N > 0, Now < D ->
		T is min(0.5, D - Now),
		set_stream(C, timeout(T)),
		(	'$bread'(C, 1, _), '$bread'(C, 0, More) ->
			string_length(More, K),
			N1 is N - 1 - K,
			drop_body_(C, N1, D)
		;	true
		)
	;	true
	).

% A cleanup, so a thread ended by thread_exit/1 or an abort still uncounts and closes its connection.

spawned(Goal, C, Method, Port) :-
	setup_call_cleanup(
		true,
		(	catch((run_goal(Goal, Reply), respond(Reply, C, Method, spawned, Kept)), E, (gone_or_report(E, C), Kept = false)) ->
			true
		;	Kept = false
		),
		spawned_done(Port, C, Kept)).

spawned_done(Port, C, Kept) :-
	ignore(retract('$http_spawned'(Port, C, _))),
	(	Kept == true -> true ; catch(close(C), _, true) ).

% 101 and its headers only: no Content-Length and no Connection: close,
% then the connection is Goal's.

switch_protocol(C, Goal, Options, Kept) :-
	option_headers(Options, Headers),
	format(C, "HTTP/1.1 101 Switching Protocols\r\n", []),
	forall((member(H, Headers), field_pair(H, Name, Value)), send_field(C, Name, Value)),
	format(C, "\r\n", []),
	flush_output(C),
	set_stream(C, timeout(infinite)),
	(	catch(call(Goal, C, C), E, (report(E), fail)) -> Kept = true ; Kept = false ).

option_headers(Options, Headers) :-
	(	memberchk(headers(Headers), Options) -> true
	;	memberchk(header(Headers), Options) -> true
	;	Headers = []
	).

% 200 and its headers with Connection: close and no length, then the body
% is what Goal writes, till the server closes the connection.

stream_reply(C, Method, Goal, Options) :-
	option_headers(Options, Headers),
	format(C, "HTTP/1.1 200 OK\r\n", []),
	(memberchk(content_type(_), Headers) -> true ; format(C, "Content-Type: text/plain; charset=UTF-8\r\n", [])),
	forall(
		(	member(H, Headers), field_pair(H, Name, Value),
			\+ memberchk(Name, [content_length, connection, transfer_encoding])
		),
		send_field(C, Name, Value)),
	format(C, "Connection: close\r\n\r\n", []),
	flush_output(C),
	(	Method == head -> true
	;	catch(call(Goal, C), E, (gone_or_report(E, C), fail)) -> catch(flush_output(C), _, true)
	;	true
	).

% A write to a client that hung up raises existence_error(stream, C): no error of ours.

gone_or_report(error(existence_error(stream, C0), _), C) :- C0 == C, !.
gone_or_report(E, _) :- quiet_or_report(E).

% The request...

read_request(Line, C, Peer, Scheme, Port, Request) :-
	append(MethodCs, [' '|Rest], Line),
	append(URI, [' '|VersionCs], Rest),
	append("HTTP/", Ver, VersionCs),
	append(MajorCs, ['.'|MinorCs], Ver),
	number_chars(Major, MajorCs),
	number_chars(Minor, MinorCs),
	lower_chars(MethodCs, Lower),
	known_method(Lower, Method),
	read_fields(C, Fields0),
	(append(PathCs, ['?'|QueryCs], URI) -> true ; PathCs = URI, QueryCs = []),
	decode(PathCs, Path),
	query_pairs(QueryCs, Search),
	peer_term(Peer, PeerTerm),
	(select(host(HostPort), Fields0, Fields) -> host_only(HostPort, Host) ; Host = "localhost", Fields = Fields0),
	(QueryCs == [] -> SearchF = [] ; SearchF = [search(Search)]),
	append([
		[method(Method), path(Path), request_uri(URI)],
		SearchF,
		[http_version(Major-Minor), protocol(Scheme), peer(PeerTerm), host(Host), port(Port), input(C)],
		Fields
	], Request).

known_method("get", get).
known_method("post", post).
known_method("put", put).
known_method("patch", patch).
known_method("delete", delete).
known_method("head", head).
known_method("options", options).

% The host without a port, as SWI-Prolog takes it: up to the colon a port's digits follow, so [::1]:80 is [::1].

host_only(HostPort, Host) :-
	(	append(Host, [':'|Ds], HostPort), Ds \== [], maplist(port_digit, Ds) -> true
	;	Host = HostPort
	).

port_digit(C) :- char_code(C, K), K >= 0'0, K =< 0'9.

peer_term(Addr:_, ip(A,B,C,D)) :-
	(atom(Addr) -> atom_chars(Addr, Cs) ; Cs = Addr),
	split(Cs, '.', [As,Bs,Cs1,Ds]),
	maplist(number_chars, [A,B,C,D], [As,Bs,Cs1,Ds]),
	!.
peer_term(Peer, Peer).

query_pairs([], []) :- !.
query_pairs(Cs, Pairs) :-
	split(Cs, '&', Fields),
	exclude(==([]), Fields, Fields1),
	maplist(query_pair, Fields1, Pairs).

query_pair(Field, Name=Value) :-
	(append(NameCs, ['='|ValueCs], Field) -> true ; NameCs = Field, ValueCs = []),
	decode(NameCs, N),
	decode(ValueCs, Value),
	atom_chars(Name, N).

decode([], []) :- !.
decode(Cs, Decoded) :-
	to_string(Cs, S),
	urlenc(Decoded, S, []).

% Builtins such as urlenc/3 want a packed string, not a list of chars...

to_string(Cs, S) :- format(string(S), "~s", [Cs]).


split(Cs, Sep, [Field|Fields]) :-
	(	append(Field, [Sep|Rest], Cs) ->
		split(Rest, Sep, Fields)
	;	Field = Cs, Fields = []
	).

% getline/2 drops the line end, and gives an empty line as ''. On a reader's thread each read waits only till the
% head's deadline.

head_timeout(S, D) :-
	'$monotonic_time'(Now),
	Left is D - Now,
	(Left > 0 -> set_stream(S, timeout(Left)) ; throw(error(timeout_error(read, S), read_line/2))).

read_line(S, Line) :-
	(nb_current('$http_head_deadline', D) -> head_timeout(S, D) ; true),
	(	getline(S, Line0) ->
		(	Line0 == '' -> Line = []
		;	append(Line, ['\r'], Line0) -> true
		;	Line = Line0
		)
	;	Line = end_of_file
	).

read_fields(S, Fields) :-
	read_line(S, Line),
	(	(Line == end_of_file ; Line == []) ->
		Fields = []
	;	header_field(Line, Field) ->
		Fields = [Field|Fields1],
		read_fields(S, Fields1)
	;	read_fields(S, Fields)
	).

header_field(Line, Field) :-
	append(NameCs, [':'|ValueCs], Line),
	NameCs \== [],
	!,
	lower_chars(NameCs, Lower),
	maplist(dash_underscore, Lower, Cs2),
	atom_chars(Name, Cs2),
	trim(ValueCs, Value0),
	(	Name == content_length ->
		catch(number_chars(Value, Value0), _, fail)
	;	Value = Value0
	),
	('$interned_atom'(Name) -> Field =.. [Name, Value] ; Field = header(Name, Value)).

% field_pair(+Field, -Name, -Value): a header field either way header_field/2 makes it.

field_pair(header(Name, Value), Name, Value) :- !.
field_pair(Field, Name, Value) :- Field =.. [Name, Value].

dash_underscore(C0, C) :- (C0 == (-) -> C = '_' ; C = C0).

trim(Cs0, Cs) :-
	drop_ws(Cs0, Cs1),
	reverse(Cs1, R1),
	drop_ws(R1, R2),
	reverse(R2, Cs).

drop_ws([C|Cs], Out) :- memberchk(C, [' ','\t','\r']), !, drop_ws(Cs, Out).
drop_ws(Cs, Cs).

% Running the goal, its output captured as a CGI reply...

run_goal(Goal, Reply) :-
	catch(
		(	with_output_to(string(Out), Goal) ->
			cgi_reply(Out, Reply)
		;	Reply = reply(500, [], "Internal Server Error: goal failed\n")
		),
		E,
		error_reply(E, Reply)
	).

error_reply(http_reply(switching_protocols(Goal, Options)), switch(Goal, Options)) :-
	!.
error_reply(http_reply(spawn(Goal, Options)), spawn(Goal, Options)) :-
	!.
error_reply(http_reply(stream(Goal, Options)), stream(Goal, Options)) :-
	!.
error_reply(http_reply(R), Reply) :-
	http_reply(R, Reply),
	!.
error_reply(error(existence_error(http_location, Path), _), Reply) :-
	http_reply(not_found(Path), Reply),
	!.
error_reply(E, reply(500, [], "Internal Server Error\n")) :-
	report(E).

http_reply(not_found(Path), reply(404, [], Body)) :-
	format(string(Body), "Not Found: ~s~n", [Path]).
http_reply(forbidden(Path), reply(403, [], Body)) :-
	format(string(Body), "Forbidden: ~s~n", [Path]).
http_reply(bad_request(Why), reply(400, [], Body)) :-
	format(string(Body), "Bad Request: ~w~n", [Why]).
http_reply(method_not_allowed(Method, Path), reply(405, [], Body)) :-
	format(string(Body), "Method Not Allowed: ~w ~s~n", [Method, Path]).
http_reply(server_error(Why), reply(500, [], Body)) :-
	format(string(Body), "Internal Server Error: ~w~n", [Why]).
http_reply(busy, reply(503, [retry_after(1)], "Service Unavailable: busy\n")).
http_reply(moved(URL), Reply) :- redirect_reply(301, URL, Reply).
http_reply(moved_temporary(URL), Reply) :- redirect_reply(302, URL, Reply).
http_reply(see_other(URL), Reply) :- redirect_reply(303, URL, Reply).

redirect_reply(Code, URL, reply(Code, [location(Loc)], Body)) :-
	text_chars(URL, Loc),
	format(string(Body), "Moved to ~s~n", [Loc]).

text_chars(T, Cs) :-
	(atom(T) -> atom_chars(T, Cs) ; Cs = T).

% A CGI reply is header lines, a blank line and the body...

cgi_reply(Out, reply(Code, Headers, Body)) :-
	(	Out = ['\n'|Body0] -> Head = []
	;	Out = ['\r','\n'|Body0] -> Head = []
	;	append(Head, ['\n','\n'|Body0], Out) -> true
	;	append(Head, ['\r','\n','\r','\n'|Body0], Out) -> true
	;	Head = [], Body0 = Out
	),
	split(Head, '\n', Lines),
	cgi_fields(Lines, Fields),
	(	select(status(StatusCs), Fields, Headers),
		(append(CodeCs, [' '|ReasonCs], StatusCs) -> true ; CodeCs = StatusCs, ReasonCs = []),
		number_chars(N, CodeCs) ->
		(ReasonCs == [] -> Code = N ; Code = N-ReasonCs)
	;	memberchk(location(_), Fields) ->
		Code = 302, Headers = Fields
	;	Code = 200, Headers = Fields
	),
	Body = Body0.

cgi_fields([], []).
cgi_fields([Line0|Lines], Fields) :-
	(append(Line, ['\r'], Line0) -> true ; Line = Line0),
	(	Line == [] -> Fields = Fields1
	;	header_field(Line, F) -> Fields = [F|Fields1]
	;	Fields = Fields1
	),
	cgi_fields(Lines, Fields1).

% The reply...

send_reply(C, Method, reply(Code0, Headers, Body)) :-
	(Code0 = Code-Reason -> true ; Code = Code0, reason(Code, Reason)),
	utf8_length(Body, Len),
	format(C, "HTTP/1.1 ~d ~s\r\n", [Code, Reason]),
	(memberchk(content_type(_), Headers) -> true ; format(C, "Content-Type: text/plain; charset=UTF-8\r\n", [])),
	forall(
		(member(H, Headers), field_pair(H, Name, Value), Name \== content_length, Name \== connection),
		send_field(C, Name, Value)),
	format(C, "Content-Length: ~d\r\nConnection: close\r\n\r\n", [Len]),
	(Method == head -> true ; format(C, "~s", [Body])),
	flush_output(C).

send_field(C, Name, Value) :-
	atom_chars(Name, Cs0),
	field_case(Cs0, true, Cs),
	(atom(Value) -> atom_chars(Value, V) ; number(Value) -> number_chars(Value, V) ; V = Value),
	format(C, "~s: ~s\r\n", [Cs, V]).

field_case([], _, []).
field_case([C0|Cs0], Up, [C|Cs]) :-
	(	C0 == '_' -> C = (-), Up2 = true
	;	Up == true -> upper_char(C0, C), Up2 = false
	;	C = C0, Up2 = false
	),
	field_case(Cs0, Up2, Cs).

utf8_length(Cs, Len) :-
	foldl(utf8_length_, Cs, 0, Len).

utf8_length_(C, N0, N) :-
	char_code(C, X),
	(X < 0x80 -> B = 1 ; X < 0x800 -> B = 2 ; X < 0x10000 -> B = 3 ; B = 4),
	N is N0 + B.

lower_chars(Cs, Ls) :- maplist(lower_char, Cs, Ls).

lower_char(C, L) :-
	char_code(C, X),
	(X >= 0'A, X =< 0'Z -> Y is X + 32, char_code(L, Y) ; L = C).

upper_char(C, U) :-
	char_code(C, X),
	(X >= 0'a, X =< 0'z -> Y is X - 32, char_code(U, Y) ; U = C).

reason(200, "OK") :- !.
reason(201, "Created") :- !.
reason(204, "No Content") :- !.
reason(301, "Moved Permanently") :- !.
reason(302, "Found") :- !.
reason(303, "See Other") :- !.
reason(304, "Not Modified") :- !.
reason(307, "Temporary Redirect") :- !.
reason(308, "Permanent Redirect") :- !.
reason(400, "Bad Request") :- !.
reason(401, "Unauthorized") :- !.
reason(403, "Forbidden") :- !.
reason(404, "Not Found") :- !.
reason(405, "Method Not Allowed") :- !.
reason(500, "Internal Server Error") :- !.
reason(501, "Not Implemented") :- !.
reason(503, "Service Unavailable") :- !.
reason(_, "Unknown").
