:- module(websocket, [
	http_open_websocket/3,
	http_upgrade_to_websocket/3,
	ws_send/2,
	ws_receive/2,
	ws_receive/3,
	ws_close/3,
	ws_open/3,
	ws_property/2
	]).

/** WebSockets (RFC 6455), after SWI-Prolog's library(http/websocket).

http_open_websocket(+URL, -WS, +Options) connects to a ws:// or wss://
URL. Options are subprotocols(List), max_message_size(Bytes) and any of
http_open/3's, such as request_header('Origin'=O), timeout(T) and
cacert_file(F). A reply other than 101 with the right accept key, or a
subprotocol that was not offered, is permission_error(open, websocket,
URL).

http_upgrade_to_websocket(:Goal, +Options, +Request), as an HTTP
handler, accepts the upgrade and calls call(Goal, WS), in a thread of its
own where there are threads (else in the server's loop, one connection
at a time). Options: guarded(Bool) (default true) closes WS when Goal
ends, with 1000 if it succeeded, 1011 if it failed or raised an error,
what it raised being printed on user_error and not sent, or 1002, 1007 or
1009 for the peer's protocol errors, the error's message being the reason;
subprotocols(List), the first one the client offers being taken, over all its
Sec-WebSocket-Protocol headers;
max_message_size(Bytes); timeout(T) on reads. A request that is not a
WebSocket upgrade gets 400, a version other than 13 gets 426.

    :- http_handler(root(ws), http_upgrade_to_websocket(echo, []), []).

Origin is not checked. A server browsers can reach should check the
request's origin(O) before upgrading, since any page a user visits can
open a WebSocket to it.

ws_send(+WS, +Message) sends one message, Message being text(T),
string(T), binary(Bytes) (text of characters 0..255), prolog(Term),
json(JSON), close(Code, Text), ping, pong, ping(Bytes), pong(Bytes), or
a message list as ws_receive/2 returns. Control messages carry at most
125 bytes, so the text of a close at most 123. A close code is
1000-1003, 1007-1014 or 3000-4999, those a peer may send.

ws_receive(+WS, -Message), ws_receive(+WS, -Message, +Options) waits for
the next message, an option list where SWI-Prolog has a dict:

    [opcode(text), format(string), data(Text)]
    [opcode(binary), format(string), data(Bytes)]
    [opcode(pong), format(string), data(Bytes)]
    [opcode(close), code(Code), format(string), data(Text)]
    [opcode(close), data(end_of_file)]

Option format(json) gives text as library(json)'s terms, format(prolog)
reads it as a term, with the other options going to read_term/3. A ping
is answered and skipped. A close is answered if no close was sent yet;
close the stream after it.

ws_close(+WS, +Code, +Text) sends a close unless one has gone, waits for
the peer's (skipping any messages before it, at most the stream's
timeout or 10 seconds), and closes WS.

ws_open(+Stream, -WS, +Options) makes Stream itself a WebSocket: WS is
Stream. Options: mode(client|server) (default client),
max_message_size(Bytes|infinite) (default 16 MB), subprotocol(P).

ws_property(+WS, ?Property): subprotocol(P) (null if none) and mode(M).
*/

:- use_module(library(lists)).
:- use_module(library(json)).
:- use_module(library(http/http_open)).

:- meta_predicate(http_upgrade_to_websocket(1, +, +)).

% The client...

http_open_websocket(URL, WS, Options) :-
	must_be(list, Options),
	http_url(URL, HttpURL),
	crypto_n_random_bytes(16, KeyBytes),
	bytes_base64(KeyBytes, Key),
	(	memberchk(subprotocols(Offered), Options) ->
		must_be(list, Offered),
		atomic_list_concat(Offered, ', ', ProtoHdr),
		ProtoOpts = [request_header('Sec-WebSocket-Protocol'=ProtoHdr)]
	;	Offered = [], ProtoOpts = []
	),
	exclude(not_for_http_open, Options, HttpOptions0),
	append([
		[	status_code(Status),
			header(sec_websocket_accept, Accept),
			header(sec_websocket_protocol, Selected),
			connection('Upgrade'),
			request_header('Upgrade'=websocket),
			request_header('Sec-WebSocket-Key'=Key),
			request_header('Sec-WebSocket-Version'='13')
		],
		ProtoOpts,
		HttpOptions0
	], HttpOptions),
	http_open(HttpURL, S, HttpOptions),
	catch(
		(	Status == 101,
			accept_key(Key, Expected),
			same_text(Accept, Expected),
			selected_subprotocol(Selected, Offered, Sub) ->
			max_size_options(Options, MaxOpts),
			ws_open(S, WS, [mode(client), subprotocol(Sub)|MaxOpts])
		;	throw(error(permission_error(open, websocket, URL), http_open_websocket/3))
		),
		E,
		(close(S), throw(E))		% S is closed here alone, a time limit's exception too
	).

not_for_http_open(subprotocols(_)).
not_for_http_open(max_message_size(_)).
not_for_http_open(status_code(_)).
not_for_http_open(connection(_)).
not_for_http_open(header(_, _)).

max_size_options(Options, MaxOpts) :-
	(memberchk(max_message_size(Max), Options) -> MaxOpts = [max_message_size(Max)] ; MaxOpts = []).

% ws:// and wss:// as http:// and https://, for http_open/3...

http_url(URL, _) :-
	var(URL),
	!,
	throw(error(instantiation_error, http_open_websocket/3)).
http_url(URL, HttpURL) :-
	is_list(URL), URL = [P|_], compound(P),
	!,
	(	select(protocol(Scheme), URL, Rest) ->
		(scheme_http(Scheme, HttpScheme) -> true ; HttpScheme = Scheme),
		HttpURL = [protocol(HttpScheme)|Rest]
	;	HttpURL = URL
	).
http_url(URL, HttpURL) :-
	text_chars(URL, Cs),
	(	append(SchemeCs, [':','/','/'|Rest], Cs),
		lower_chars(SchemeCs, Lower),
		atom_chars(Scheme, Lower),
		scheme_http(Scheme, HttpScheme) ->
		atom_chars(HttpScheme, HCs),
		append([HCs, "://", Rest], HttpCs),
		atom_chars(HttpURL, HttpCs)
	;	HttpURL = URL
	).

scheme_http(ws, http).
scheme_http(wss, https).

selected_subprotocol(Selected, Offered, Sub) :-
	(	(Selected == [] ; Selected == "") ->
		Sub = null
	;	member(P, Offered),
		atom_chars(P, Cs),
		same_text(Cs, Selected) ->
		Sub = P
	).

% The server...

http_upgrade_to_websocket(Goal, Options, Request) :-
	must_be(list, Options),
	(	upgrade_request(Request, Key) -> true
	;	throw(http_reply(bad_request('not a WebSocket upgrade')))
	),
	(	memberchk(sec_websocket_version(V), Request), same_text(V, "13") ->
		accept_key(Key, Accept),
		choose_subprotocol(Request, Options, Sub, Extra),
		throw(http_reply(switching_protocols(websocket:open_websocket(Goal, Sub, Options),
			[headers([upgrade(websocket), connection('Upgrade'), sec_websocket_accept(Accept)|Extra])])))
	;	format("Status: 426 Upgrade Required~nSec-WebSocket-Version: 13~n~nWebSocket version 13 only~n", [])
	).

upgrade_request(Request, Key) :-
	memberchk(method(get), Request),
	memberchk(upgrade(U), Request),
	has_token(U, "websocket"),
	memberchk(connection(C), Request),
	has_token(C, "upgrade"),
	memberchk(sec_websocket_key(Key0), Request),
	text_chars(Key0, Key),
	key_valid(Key).

% Comma-separated tokens, compared ignoring case...

has_token(Value, Token) :-
	text_chars(Value, Cs),
	lower_chars(Cs, Lower),
	split(Lower, ',', Parts),
	member(Part, Parts),
	trim(Part, Token),
	!.

% A key is 16 bytes in base64: 22 characters, then ==...

key_valid(Key) :-
	length(Key, 24),
	append(Data, ['=','='], Key),
	forall(member(C, Data), b64_char(_, C)).

% A client may split its offer over several Sec-WebSocket-Protocol headers, so each is read.

choose_subprotocol(Request, Options, Sub, Extra) :-
	memberchk(subprotocols(Ours), Options),
	member(sec_websocket_protocol(Hdr), Request),
	text_chars(Hdr, Cs),
	split(Cs, ',', Parts),
	member(Part, Parts),
	trim(Part, P),
	member(Sub, Ours),
	atom_chars(Sub, SubCs),
	SubCs == P,
	!,
	Extra = [sec_websocket_protocol(Sub)].
choose_subprotocol(_, _, null, []).

% Called by the server on the raw connection, after the 101...

open_websocket(Goal, Sub, Options, C, _) :-
	(memberchk(timeout(T), Options), T \== infinite -> set_stream(C, timeout(T)) ; true),
	max_size_options(Options, MaxOpts),
	ws_open(C, WS, [mode(server), subprotocol(Sub)|MaxOpts]),
	(	current_prolog_flag(threads, true) ->
		thread_create(websocket:guard(Goal, WS, Options), _, [detached(true)])
	;	guard(Goal, WS, Options)
	).

guard(Goal, WS, Options) :-
	(	catch(call(Goal, WS), E, true) ->
		(	var(E) ->
			(memberchk(guarded(false), Options) -> Close = false ; Code = 1000, Text = "bye")
		;	close_code(E, Code),
			close_text(Code, E, WS, Text)
		)
	;	Code = 1011, Text = "goal failed"
	),
	(	Close == false -> true
	;	catch(ws_close(WS, Code, Text), _, true)		% which closes it once whatever happens: its number may be another's by now
	).

% The peer is told its own error, but not the goal's, which can name the server's files. A peer gone or a read that
% timed out is no error of ours, as in http_server/2, nor does an error output that can't be written matter.

close_text(1011, E, WS, "goal raised an error") :-
	!,
	(	(E = error(existence_error(stream, S), _), S == WS ; E = error(timeout_error(read, _), _)) -> true
	;	catch(format(user_error, "% websocket: ~q~n", [E]), error(_, _), true)
	).
close_text(_, E, _, Text) :-
	error_text(E, Text0),
	utf8_prefix(Text0, 123, Text).

% The message print_message/2 would print, as SWI's message_to_string/2.

error_text(E, Text) :-
	(	catch('$message_text'(E, T), _, fail) -> format(string(Text), "~w", [T])
	;	format(string(Text), "Unknown message: ~q", [E])
	).

close_code(error(syntax_error(encoding(_)), _), 1007) :- !.
close_code(error(syntax_error(websocket(_)), _), 1002) :- !.
close_code(error(resource_error(max_message_size), _), 1009) :- !.
close_code(_, 1011).

% At most Max bytes of UTF-8, cut at a character...

utf8_prefix(Cs, Max, Prefix) :-
	utf8_prefix_(Cs, Max, Prefix0),
	format(string(Prefix), "~s", [Prefix0]).

utf8_prefix_([], _, []).
utf8_prefix_([C|Cs], Max, Prefix) :-
	char_code(C, X),
	(X < 0x80 -> B = 1 ; X < 0x800 -> B = 2 ; X < 0x10000 -> B = 3 ; B = 4),
	(	B =< Max ->
		Max1 is Max - B,
		Prefix = [C|Prefix1],
		utf8_prefix_(Cs, Max1, Prefix1)
	;	Prefix = []
	).

% Messages...

ws_send(WS, Message) :-
	message_frame(Message, Op, Code, Data),
	catch('$ws_write'(WS, Op, Code, Data), error(E, _), throw(error(E, ws_send/2))).

message_frame(M, _, _, _) :-
	var(M),
	!,
	throw(error(instantiation_error, ws_send/2)).
message_frame(M, Op, Code, Data) :-
	is_list(M), M = [_|_],
	memberchk(opcode(Op0), M),
	!,
	(	Op0 == close ->
		Op = close,
		(	memberchk(code(Code), M), memberchk(data(D), M), D \== end_of_file ->
			sendable_close_code(Code),
			text_string(D, Data)
		;	Code = 0, Data = ""
		)
	;	Code = 0,
		Op = Op0,
		(memberchk(data(D), M) -> true ; D = ""),
		(memberchk(format(F), M) -> true ; F = string),
		(	Op == text -> format_text(F, D, Data)
		;	text_string(D, Data)
		)
	).
message_frame(text(T), text, 0, S) :- !, text_string(T, S).
message_frame(string(T), text, 0, S) :- !, text_string(T, S).
message_frame(prolog(T), text, 0, S) :- !, format_text(prolog, T, S).
message_frame(json(J), text, 0, S) :- !, format_text(json, J, S).
message_frame(binary(T), binary, 0, S) :- !, text_string(T, S).
message_frame(close(Code, T), close, Code, S) :- !, sendable_close_code(Code), text_string(T, S).
message_frame(ping, ping, 0, "") :- !.
message_frame(pong, pong, 0, "") :- !.
message_frame(ping(T), ping, 0, S) :- !, text_string(T, S).
message_frame(pong(T), pong, 0, S) :- !, text_string(T, S).
message_frame(M, _, _, _) :-
	throw(error(type_error(websocket_message, M), ws_send/2)).

% A close code a peer accepts: 1000-1003, 1007-1014 or 3000-4999, which
% '$ws_write' checks, so 0 (its close with no code) is refused here...

sendable_close_code(Code) :-
	must_be(integer, Code),
	(	Code =:= 0 -> throw(error(domain_error(websocket_close_code, Code), ws_send/2))
	;	true
	).

format_text(string, T, S) :- !, text_string(T, S).
format_text(prolog, T, S) :- !, format(string(S), "~k .", [T]).
format_text(json, J, S) :- !,
	(	once(phrase(json_chars(J), Cs)) -> format(string(S), "~s", [Cs])
	;	throw(error(type_error(json, J), ws_send/2))
	).
format_text(F, _, _) :-
	throw(error(domain_error(format, F), ws_send/2)).

% Text as its characters: a string or list of characters as itself,
% anything else as write/1 writes it...

text_string(T, _) :-
	var(T),
	!,
	throw(error(instantiation_error, ws_send/2)).
text_string([], "") :- !.
text_string(T, S) :-
	'$string'(T),						% packed: no need to look at each character
	!,
	S = T.
text_string(T, S) :-
	is_list(T),
	forall(member(C, T), (atom(C), atom_length(C, 1))),
	!,
	format(string(S), "~s", [T]).
text_string(T, S) :-
	format(string(S), "~w", [T]).

ws_receive(WS, Message) :-
	ws_receive(WS, Message, []).

ws_receive(WS, Message, Options) :-
	must_be(list, Options),
	(	select(format(F), Options, ReadOpts) ->
		(memberchk(F, [string, json, prolog]) -> true ; throw(error(domain_error(format, F), ws_receive/3)))
	;	F = string, ReadOpts = Options
	),
	receive(WS, F, ReadOpts, Message).

receive(WS, F, ReadOpts, Message) :-
	catch('$ws_read'(WS, Op, Code, Data), error(E, _), throw(error(E, ws_receive/3))),
	(	Op == ping ->
		catch('$ws_write'(WS, pong, 0, Data), _, true),
		receive(WS, F, ReadOpts, Message)
	;	Op == text ->
		text_message(F, Data, ReadOpts, Message)
	;	Op == close ->
		(	'$ws_state'(WS, _, _, false, _) ->
			(Code == 1005 -> Echo = 0 ; Echo = Code),
			catch('$ws_write'(WS, close, Echo, Data), _, true)
		;	true
		),
		(Code == 1005 -> Code1 = 1000 ; Code1 = Code),
		Message = [opcode(close), code(Code1), format(string), data(Data)]
	;	Op == eof ->
		Message = [opcode(close), data(end_of_file)]
	;	Op == error ->
		(Data == utf8 -> Formal = syntax_error(encoding(utf8)) ; Formal = syntax_error(websocket(Data))),
		throw(error(Formal, ws_receive/3))
	;	Message = [opcode(Op), format(string), data(Data)]
	).

text_message(string, Data, _, [opcode(text), format(string), data(Data)]).
text_message(json, Data, _, [opcode(text), format(json), data(JSON)]) :-
	text_string(Data, S),
	(	once(phrase(json_chars(JSON), S)) -> true
	;	throw(error(syntax_error(json(invalid)), ws_receive/3))
	).
text_message(prolog, Data, ReadOpts, [opcode(text), format(prolog), data(Term)]) :-
	setup_call_cleanup(open_string(Data, S), read_term(S, Term, ReadOpts), close(S)).

% Closing...

ws_close(WS, Code, Data) :-
	(	'$ws_state'(WS, _, _, Sent, Received) ->
		setup_call_cleanup(true, close_handshake(WS, Code, Data, Sent, Received), catch(close(WS), _, true))
	;	is_stream(WS) ->
		throw(error(domain_error(websocket, WS), ws_close/3))
	;	true		% closed already
	).

close_handshake(WS, Code, Data, Sent, Received) :-
	(	Sent == true -> Gone = false
	;	catch((ws_send(WS, close(Code, Data)), Gone = false), error(existence_error(stream, _), _), Gone = true)
	),
	(	(Received == true ; Gone == true) -> true
	;	(stream_property(WS, timeout(T)), number(T) -> true ; T = 10),
		get_time(Now),
		Deadline is Now + T,
		catch(await_close(WS, Deadline), _, true)
	).

await_close(WS, Deadline) :-
	get_time(Now),
	Left is Deadline - Now,
	(	Left =< 0 -> true
	;	set_stream(WS, timeout(Left)),
		'$ws_read'(WS, Op, _, _),
		(	Op == close -> true
		;	memberchk(Op, [eof, error]) -> linger(WS, Deadline)
		;	await_close(WS, Deadline)
		)
	).

% After a read error, what the peer sent and was never read would turn the close into a reset, which on Windows
% loses the close frame sent ahead of it: so read it all, till the peer closes.

linger(WS, Deadline) :-
	get_time(Now),
	Left is Deadline - Now,
	(	Left =< 0 -> true
	;	set_stream(WS, timeout(Left)),
		'$ws_linger'(WS, Done),
		(Done == true -> true ; linger(WS, Deadline))
	).

% Any stream...

ws_open(Stream, WS, Options) :-
	must_be(list, Options),
	(memberchk(mode(Mode), Options) -> true ; Mode = client),
	(memberchk(Mode, [client, server]) -> true ; throw(error(domain_error(ws_mode, Mode), ws_open/3))),
	(memberchk(max_message_size(Max), Options) -> true ; Max is 16*1024*1024),
	(memberchk(subprotocol(Sub), Options) -> must_be(atom, Sub) ; Sub = null),
	(	memberchk(close_parent(false), Options) ->
		throw(error(domain_error(close_parent, false), ws_open/3))
	;	true
	),
	'$ws_open'(Stream, Mode, Max, Sub),
	WS = Stream.

ws_property(WS, Property) :-
	'$ws_state'(WS, Mode, Sub, _, _),
	(	Property = subprotocol(Sub)
	;	Property = mode(Mode)
	).

% The handshake's accept key: base64 of the SHA-1 of the key and the GUID...

accept_key(Key, Accept) :-
	text_chars(Key, Cs),
	append(Cs, "258EAFA5-E914-47DA-95CA-C5AB0DC85B11", Text),
	format(string(S), "~s", [Text]),
	sha_hash(S, Hash, []),
	bytes_base64(Hash, Accept).

bytes_base64(Bytes, Cs) :-
	b64(Bytes, Cs).

b64([A,B,C|Bs], [W,X,Y,Z|Cs]) :- !,
	N is A << 16 \/ B << 8 \/ C,
	sextets(N, [W,X,Y,Z]),
	b64(Bs, Cs).
b64([A,B], [W,X,Y,'=']) :- !,
	N is A << 16 \/ B << 8,
	sextets(N, [W,X,Y,_]).
b64([A], [W,X,'=','=']) :- !,
	N is A << 16,
	sextets(N, [W,X,_,_]).
b64([], []).

sextets(N, [W,X,Y,Z]) :-
	I1 is (N >> 18) /\ 63, I2 is (N >> 12) /\ 63, I3 is (N >> 6) /\ 63, I4 is N /\ 63,
	b64_char(I1, W), b64_char(I2, X), b64_char(I3, Y), b64_char(I4, Z).

b64_char(I, C) :-
	nth0(I, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/", C).

% Text...

same_text(A, B) :-
	text_chars(A, Cs),
	text_chars(B, Cs).

text_chars(T, Cs) :-
	(	atom(T) -> atom_chars(T, Cs)
	;	is_list(T) -> Cs = T
	;	number(T) -> number_chars(T, Cs)
	;	format(string(S), "~w", [T]), Cs = S
	).

split(Cs, Sep, [Field|Fields]) :-
	(	append(Field, [Sep|Rest], Cs) ->
		split(Rest, Sep, Fields)
	;	Field = Cs, Fields = []
	).

trim(Cs0, Cs) :-
	drop_ws(Cs0, Cs1),
	reverse(Cs1, R1),
	drop_ws(R1, R2),
	reverse(R2, Cs).

drop_ws([C|Cs], Out) :- memberchk(C, [' ','\t']), !, drop_ws(Cs, Out).
drop_ws(Cs, Cs).

lower_chars(Cs, Ls) :- maplist(lower_char, Cs, Ls).

lower_char(C, L) :-
	char_code(C, X),
	(X >= 0'A, X =< 0'Z -> Y is X + 32, char_code(L, Y) ; L = C).
