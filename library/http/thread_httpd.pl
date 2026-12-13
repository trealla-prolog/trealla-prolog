:- module(thread_httpd, [http_server/2, http_stop_server/2, http_switch_protocol/2]).

/** HTTP server, after SWI-Prolog's library(http/thread_httpd).

http_server(:Goal, +Options) serves HTTP on port(Port), calling
Goal(Request) for each request. Unlike SWI-Prolog's it serves one
request at a time and does not return until http_stop_server/2 is
called, so it is usually the last thing a program does.

Options:

  * port(?Port): an integer, Host:Port, or 0 or unbound for any free port.
  * ssl([certificate_file(File), key_file(File)]): serve HTTPS.
  * timeout(Secs): how long a TLS handshake may take, and reading a
    request wait for more input, 60 by default, or infinite. A connection
    slower than that is closed, so it can't hold up the requests behind it.
  * started(:Started): call(Started, Port) once the socket listens and
    before the first accept, Port being the bound port. If it fails or
    raises an error, the server closes and so does http_server/2. Started
    runs in Goal's module unless qualified.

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
see_other(URL), bad_request(Why), method_not_allowed(Method, Path) or
server_error(Why). Anything else thrown, or Goal failing, is a 500.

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

http_switch_protocol(Goal, Options) :-
	must_be(list, Options),
	throw(http_reply(switching_protocols(Goal, Options))).

:- dynamic('$http_stop'/1).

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
	socket_server_open(Port, S, SockOpts),
	(Port = _:PortNum -> true ; PortNum = Port),
	print_message(informational, format("Started server at ~a://localhost:~w/", [Scheme, PortNum])),
	retractall('$http_stop'(PortNum)),
	setup_call_cleanup(true, (started(Goal, Options, PortNum), accept_loop(S, Goal, Scheme, PortNum, T)), socket_server_close(S)).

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

%% http_stop_server(+Port, +Options)
%
% The server on Port stops once the request in hand is done.

http_stop_server(Port, _) :-
	assertz('$http_stop'(Port)).

% The timeout bounds the TLS handshake, then each read of the request.
% An accept that fails is a client whose handshake failed or timed out,
% such as plain HTTP sent to HTTPS: the next is waited for.

accept_loop(S, Goal, Scheme, Port, T) :-
	(	retract('$http_stop'(Port)) ->
		true
	;	( T == infinite -> Opts = [] ; Opts = [timeout(T)] ),
		(	socket_server_accept(S, Peer, C, Opts) ->
			serve(C, Peer, Goal, Scheme, Port)
		;	true
		),
		accept_loop(S, Goal, Scheme, Port, T)
	).

% A connection handed over by http_switch_protocol/2 is the goal's to
% close; every other one is closed here. One that times out, or ends
% before a request, is closed without a word, as a client going quiet is
% no error of ours.

serve(C, Peer, Goal, Scheme, Port) :-
	catch(serve_(C, Peer, Goal, Scheme, Port, Kept), E, (quiet_or_report(E), Kept = false)),
	(	Kept == true -> true ; catch(close(C), _, true) ).

quiet_or_report(error(timeout_error(read, _), _)) :- !.
quiet_or_report(E) :- report(E).

report(E) :-
	format(user_error, "% http_server: ~q~n", [E]).

serve_(C, Peer, Goal, Scheme, Port, Kept) :-
	read_line(C, Line),
	(	Line == end_of_file ->		% closed before a request: no one to answer
		Kept = false
	;	read_request(Line, C, Peer, Scheme, Port, Request) ->
		memberchk(method(Method), Request),
		run_goal(Goal, Request, Reply),
		(	Reply = switch(SwitchGoal, Options) ->
			switch_protocol(C, SwitchGoal, Options, Kept)
		;	send_reply(C, Method, Reply), Kept = false
		)
	;	send_reply(C, get, reply(400, [], "Bad Request\n")), Kept = false
	).

% 101 and its headers only: no Content-Length and no Connection: close,
% then the connection is Goal's.

switch_protocol(C, Goal, Options, Kept) :-
	(	memberchk(headers(Headers), Options) -> true
	;	memberchk(header(Headers), Options) -> true
	;	Headers = []
	),
	format(C, "HTTP/1.1 101 Switching Protocols\r\n", []),
	forall((member(H, Headers), field_pair(H, Name, Value)), send_field(C, Name, Value)),
	format(C, "\r\n", []),
	flush_output(C),
	set_stream(C, timeout(infinite)),
	(	catch(call(Goal, C, C), E, (report(E), fail)) -> Kept = true ; Kept = false ).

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

host_only(HostPort, Host) :-
	(append(Host, [':'|_], HostPort) -> true ; Host = HostPort).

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

% getline/2 drops the line end, and gives an empty line as ''...

read_line(S, Line) :-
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

run_goal(Goal, Request, Reply) :-
	catch(
		(	with_output_to(string(Out), call(Goal, Request)) ->
			cgi_reply(Out, Reply)
		;	Reply = reply(500, [], "Internal Server Error: goal failed\n")
		),
		E,
		error_reply(E, Reply)
	).

error_reply(http_reply(switching_protocols(Goal, Options)), switch(Goal, Options)) :-
	!.
error_reply(http_reply(R), Reply) :-
	http_reply(R, Reply),
	!.
error_reply(error(existence_error(http_location, Path), _), Reply) :-
	http_reply(not_found(Path), Reply),
	!.
error_reply(E, reply(500, [], Body)) :-
	report(E),
	format(string(Body), "Internal Server Error: ~q~n", [E]).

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
reason(_, "Unknown").
