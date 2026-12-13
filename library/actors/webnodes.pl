:- module(webnodes, [
	op(200, xfx, @)
	]).

/** Erlang-style nodes for library(actors), as docs/actors-nodes-design.md has them.

Built so far (step 2 of its order of work): the dialect tpl-node.1, its
writer and reader, the upgrade's checks and the handshake, as
predicates for the steps after it. Nothing here is exported yet.

A node's own side of a handshake is self(Name, Inc, Max, Cookie, Own):
its normalised name, its incarnation (incarnation/1), its
max_message_size in bytes, its cookie, and Own, the normalised URLs that
reach it (own_urls/6). A handshake gives ok(peer(Name, Inc, Max)), or
refused(Why) with the WebSocket closed, after a close frame saying why
unless the peer closed it first.
*/

:- use_module(library(lists)).
:- use_module(library(http/websocket)).

:- meta_predicate(upgrade(+, 2, +)).
:- dynamic(handshake_seconds/1).

dialect('tpl-node.1').

% How long a handshake has, a dial's upgrade included: ten seconds, as the design has it; tests shorten it.

handshake_seconds(10).

% The most bytes a handshake frame may hold, checked before it's parsed.

handshake_max(4096).

% URLs...

% normalise_url(+URL, -Norm): a ws:// or wss:// URL with its scheme and host in lower case, its port always and
% no trailing slash on its path; fails for anything else, not text, user info, a query, a fragment, a space, a
% backslash or a control character.

normalise_url(URL, Norm) :-
	url_chars(URL, Cs),
	once(append(SchemeCs, [':','/','/'|Rest], Cs)),
	lower(SchemeCs, LowerScheme),
	atom_chars(Scheme, LowerScheme),
	default_port(Scheme, Default),
	\+ (member(C, Rest), bad_url_char(C)),
	(	once(append(Auth, ['/'|P], Rest)) -> Path0 = ['/'|P]
	;	Auth = Rest, Path0 = []
	),
	\+ memberchk('@', Auth),
	host_port(Auth, HostCs, PortCs),
	HostCs \== [],
	(	PortCs == [] -> Port = Default
	;	forall(member(D, PortCs), (D @>= '0', D @=< '9')),
		number_chars(Port, PortCs),
		between(1, 65535, Port)
	),
	lower(HostCs, Host),
	strip_slashes(Path0, Path),
	format(atom(Norm), "~a://~s:~d~s", [Scheme, Host, Port, Path]).

url_chars(U, Cs) :-
	(	atom(U) -> atom_chars(U, Cs)
	;	is_list(U), maplist(url_char, U, Cs)
	).

url_char(C, Ch) :-
	(	atom(C) -> atom_length(C, 1), Ch = C
	;	integer(C), between(1, 0x10FFFF, C), char_code(Ch, C)
	).

bad_url_char(C) :-
	(	memberchk(C, ['?', '#', ' ', '\\']) -> true
	;	char_code(C, X), (X < 32 ; X =:= 127)
	).

default_port(ws, 80).
default_port(wss, 443).

host_port(['['|Cs], ['['|Host], PortCs) :-
	!,
	once(append(H, [']'|After], Cs)),
	append(H, [']'], Host),
	(	After == [] -> PortCs = []
	;	After = [':'|PortCs], PortCs \== []
	).
host_port(Cs, Host, PortCs) :-
	(	once(append(Host, [':'|PortCs], Cs)) -> PortCs \== []
	;	Host = Cs, PortCs = []
	).

strip_slashes(Path0, Path) :-
	reverse(Path0, R0),
	drop_slashes(R0, R),
	reverse(R, Path).

drop_slashes(['/'|Cs], R) :- !, drop_slashes(Cs, R).
drop_slashes(R, R).

% own_urls(+Name, +Aliases, +Scheme, +Port, +Path, -Own): the URLs that reach a node listening at Scheme, Port and
% Path, normalised: its name, its aliases, and localhost and 127.0.0.1 there. Raises domain_error(node_url, U) for
% any that isn't a URL.

own_urls(Name, Aliases, Scheme, Port, Path0, Own) :-
	text_atom(Path0, Path1),
	(sub_atom(Path1, 0, 1, _, '/') -> Path = Path1 ; atom_concat('/', Path1, Path)),
	findall(U, (member(Host, [localhost, '127.0.0.1']), format(atom(U), "~a://~a:~d~a", [Scheme, Host, Port, Path])), Local),
	append([[Name], Aliases, Local], Given),
	maplist(own_url, Given, Own0),
	sort(Own0, Own).

own_url(U, N) :-
	(	normalise_url(U, N) -> true
	;	throw(error(domain_error(node_url, U), own_urls/6))
	).

% A node's incarnation: 16 random bytes in lower-case hex, new at each start.

incarnation(Inc) :-
	random_hex(16, Inc).

random_hex(N, Hex) :-
	crypto_n_random_bytes(N, Bytes),
	bytes_hex(Bytes, Hex).

bytes_hex(Bytes, Hex) :-
	hex_bytes(Upper, Bytes),
	string_lower(Upper, Lower),
	atom_string(Hex, Lower).

% The dialect...

% write_frame(+WS, +Max, +Term, +Context): Term as one text frame, written with ~k, refused with Context if it is
% cyclic or longer than the peer's Max bytes (or infinite), and then nothing is sent.

write_frame(WS, Max, T, Ctx) :-
	(	acyclic_term(T) -> true
	;	throw(error(type_error(acyclic_term, T), Ctx))
	),
	format(string(S), "~k .", [T]),
	(	Max \== infinite, '$byte_length'(S, N), N > Max ->
		throw(error(resource_error(max_message_size), Ctx))
	;	true
	),
	ws_send(WS, text(S)).

% read_frame(+WS, -M): the next frame as term(T), or as read_message/2 has it. A frame holds one term, or it is a
% syntax error.

read_frame(WS, M) :-
	read_message(WS, M0),
	(M0 = text(D) -> frame_term(D, T), M = term(T) ; M = M0).

% read_message(+WS, -M): the next message as text(Data), closed(Code, Text), eof, or unexpected(Opcode) for a binary
% frame, a ping or a pong. It answers neither a ping nor a close, as ws_receive/3 does: the reader never writes, since
% a writer parked on a full socket holds the write turn.

read_message(WS, M) :-
	'$ws_read'(WS, Op, Code, Data),
	(	Op == text -> M = text(Data)
	;	Op == close -> (Code == 1005 -> C = 1000 ; C = Code), M = closed(C, Data)
	;	Op == eof -> M = eof
	;	Op == error ->
		(Data == utf8 -> F = encoding(utf8) ; F = websocket(Data)),
		throw(error(syntax_error(F), read_frame/2))
	;	M = unexpected(Op)
	).

frame_term(D, T) :-
	setup_call_cleanup(open_string(D, S), (read_term(S, T, []), read_term(S, End, [])), close(S)),
	(	End == end_of_file -> true
	;	throw(error(syntax_error(one_term_per_frame), read_frame/2))
	).

% The upgrade...

% upgrade(+Self, :Goal, +Request), the node's HTTP handler: 403 to a request with an Origin header, as only browsers
% send one, 400 to one not offering tpl-node.1, else the upgrade and the accepting side of the handshake, in a
% thread of its own, and then call(Goal, WS, Result).

upgrade(Self, Goal, Request) :-
	dialect(D),
	(	memberchk(origin(_), Request) ->
		(memberchk(path(P), Request) -> true ; P = '/'),
		throw(http_reply(forbidden(P)))
	;	\+ offered(Request, D) ->
		throw(http_reply(bad_request('tpl-node.1 not offered')))
	;	Self = self(_, _, Max, _, _),
		handshake_seconds(Secs),
		http_upgrade_to_websocket(webnodes:accepted(Self, Goal),
			[subprotocols([D]), max_message_size(Max), timeout(Secs), guarded(false)], Request)
	).

offered(Request, D) :-
	atom_string(D, DS),
	member(sec_websocket_protocol(Hdr), Request),
	text_string(Hdr, S),
	split_string(S, ",", " \t", Parts),
	memberchk(DS, Parts),
	!.

accepted(Self, Goal, WS) :-
	accept_handshake(WS, Self, R),
	call(Goal, WS, R).

% dial(+URL, +Self, -Result): connects to URL, closes with 1002 if the far side agreed no tpl-node.1, and runs the
% connecting side of the handshake: ok(WS, Peer) or refused(Why). The upgrade and the handshake have ten seconds
% together; the TCP connect and a TLS handshake block in C, where no time limit reaches, and one that ends past them
% is refused(timeout), its socket closed by http_open/3.

dial(URL, Self, Result) :-
	handshake_seconds(Secs),
	get_time(T0),
	Deadline is T0 + Secs,
	dialect(D),
	Self = self(_, _, Max, _, _),
	(	\+ normalise_url(URL, _) -> Result = refused(bad_url)
	;	text_atom(URL, U),
		Opts = [subprotocols([D]), max_message_size(Max), timeout(Secs)],
		catch(call_with_time_limit(Secs, http_open_websocket(U, WS, Opts)), E, true),
		(	nonvar(E) -> open_refused(E, Result)
		;	ws_property(WS, subprotocol(D)) ->
			connect_handshake(WS, Self, U, Deadline, R),
			(R = ok(Peer) -> Result = ok(WS, Peer) ; Result = R)
		;	end(WS, subprotocol),
			Result = refused(subprotocol)
		)
	).

open_refused(error(time_limit_exceeded(_, _), _), refused(timeout)) :- !.
open_refused(error(F, _), refused(connect(F))) :- !.
open_refused(E, _) :- throw(E).

% The handshake...
%
% A, accepting, sends challenge(AName, AInc, AMax, Na); C, connecting, sends reply(CName, CInc, CMax, U, Nc, MacC),
% U being the URL it dialled; A checks MacC, then that U is one of its own, and sends ack(MacA); C checks MacA. Each
% MAC is over mac(Role, AName, AInc, AMax, CName, CInc, CMax, U, Na, Nc) written with ~k. A peer claiming one of this
% node's own URLs as its name is refused, so a node's answer can't be passed back to it as another's. A checks its own
% names only after MacC, so a peer without the cookie can't learn them.

accept_handshake(WS, Self, Result) :-
	handshake_seconds(Secs),
	get_time(T0),
	Deadline is T0 + Secs,
	handshake(WS, Deadline, accept_steps(WS, Self, Deadline), Result).

accept_steps(WS, self(AName, AInc, AMax, Cookie, Own), Deadline, peer(CName, CInc, CMax)) :-
	random_hex(16, Na),
	put(WS, challenge(AName, AInc, AMax, Na)),
	get(WS, Deadline, T),
	(	T = reply(CName, CInc, CMax, U, Nc, MacC),
		valid_name(CName), valid_hex(CInc, 32), valid_max(CMax), atom(U), valid_hex(Nc, 32), valid_hex(MacC, 40) ->
		true
	;	unexpected(T)
	),
	Data = data(AName, AInc, AMax, CName, CInc, CMax, U, Na, Nc),
	mac(Cookie, connect, Data, Want),
	(same_mac(MacC, Want) -> true ; refuse(bad_mac)),
	(memberchk(CName, Own) -> refuse(self) ; true),
	(normalise_url(U, NU), memberchk(NU, Own) -> true ; refuse(not_this_node(U))),
	mac(Cookie, accept, Data, MacA),
	put(WS, ack(MacA)).

connect_handshake(WS, Self, U, Deadline, Result) :-
	handshake(WS, Deadline, connect_steps(WS, Self, U, Deadline), Result).

connect_steps(WS, self(CName, CInc, CMax, Cookie, Own), U, Deadline, peer(AName, AInc, AMax)) :-
	get(WS, Deadline, T),
	(	T = challenge(AName, AInc, AMax, Na),
		valid_name(AName), valid_hex(AInc, 32), valid_max(AMax), valid_hex(Na, 32) ->
		true
	;	unexpected(T)
	),
	(memberchk(AName, Own) -> refuse(self) ; true),
	random_hex(16, Nc),
	Data = data(AName, AInc, AMax, CName, CInc, CMax, U, Na, Nc),
	mac(Cookie, connect, Data, MacC),
	put(WS, reply(CName, CInc, CMax, U, Nc, MacC)),
	get(WS, Deadline, T2),
	(T2 = ack(MacA), valid_hex(MacA, 40) -> true ; unexpected(T2)),
	mac(Cookie, accept, Data, Want),
	(same_mac(MacA, Want) -> true ; refuse(bad_mac)).

% Runs the steps by the deadline, leaving WS with no timeout on success; on a refusal or an error, closes WS and
% gives refused(Why). A time limit bounds them as a whole, where the stream's timeout bounds only each wait for bytes,
% which a peer sending a byte at a time would renew.

handshake(WS, Deadline, Steps, Result) :-
	get_time(Now),
	Left is max(Deadline - Now, 0.001),
	catch((call_with_time_limit(Left, call(Steps, Peer)), Result = ok(Peer)), E, refused(E, WS, Result)),
	(Result = ok(_) -> set_stream(WS, timeout(infinite)) ; true).

refused('$node_refuse'(Why), WS, refused(Why)) :- !, end(WS, Why).
refused(error(E, _), WS, refused(Why)) :- !, error_why(E, Why), end(WS, Why).
refused(E, WS, _) :- catch(close(WS), _, true), throw(E).

error_why(timeout_error(_, _), timeout) :- !.
error_why(time_limit_exceeded(_, _), timeout) :- !.
error_why(resource_error(max_message_size), too_big) :- !.
error_why(syntax_error(_), bad_frame) :- !.
error_why(E, error(E)).

refuse(Why) :- throw('$node_refuse'(Why)).

unexpected(T) :-
	(compound(T) -> functor(T, F, A), refuse(unexpected(F/A)) ; refuse(unexpected(T))).

% Closes WS, after a close frame saying why unless the peer closed it first. ws_close/3 then reads and drops what the
% peer sends till its close or end of file, for at most two seconds: closing with bytes unread sends a reset, which
% can lose the close frame.

end(WS, Why) :-
	(	close_frame(Why, Code, Text) ->
		catch(set_stream(WS, timeout(2)), _, true),
		catch(call_with_time_limit(2, ws_close(WS, Code, Text)), _, true)
	;	true
	),
	catch(close(WS), _, true).

close_frame(bad_mac, 1008, "bad signature").
close_frame(not_this_node(_), 1008, "not this node").
close_frame(self, 1008, "own name").
close_frame(unexpected(_), 1008, "unexpected term").
close_frame(timeout, 1008, "handshake timeout").
close_frame(bad_frame, 1008, "bad frame").
close_frame(too_big, 1009, "message too big").
close_frame(subprotocol, 1002, "tpl-node.1 not agreed").
close_frame(error(_), 1011, "handshake error").

put(WS, T) :-
	write_frame(WS, infinite, T, handshake).

% The next handshake term. A frame is refused unparsed if it's bigger than handshake_max/1 or isn't one handshake
% term over atoms and numbers, so that a peer not yet known can't add functor names to the atom table.

get(WS, Deadline, T) :-
	get_time(Now),
	Left is max(Deadline - Now, 0.001),
	set_stream(WS, timeout(Left)),
	read_message(WS, M),
	(	M = text(D) ->
		handshake_max(HMax),
		('$byte_length'(D, N), N > HMax -> refuse(too_big) ; true),
		(handshake_text(D) -> true ; refuse(bad_frame)),
		frame_term(D, T)
	;	M = closed(C, Text) -> refuse(closed(C, Text))
	;	M == eof -> refuse(eof)
	;	M = unexpected(Op), refuse(unexpected(Op))
	).

% Name(...) for a handshake name, and outside quoted atoms only lower case letters, digits, commas, spaces, ')' and a
% last '.': no variable, as the reader interns its name, and nothing that would end a quoted atom where this scan
% doesn't see it end, a backslash or a character code such as 0'a.

handshake_text(D) :-
	string_chars(D, Cs),
	member(Name, [challenge, reply, ack]),
	atom_chars(Name, NCs),
	append(NCs, ['('|Args], Cs),
	!,
	plain_args(Args).

plain_args([]).
plain_args([C|Cs]) :-
	(	C == '\'' -> in_quotes(Cs, Rest)
	;	C == '.' -> forall(member(L, Cs), memberchk(L, [' ', '\n'])), Rest = []
	;	plain_char(C), \+ (Cs = ['\''|_], C @>= '0', C @=< '9'), Rest = Cs
	),
	plain_args(Rest).

plain_char(C) :- C @>= a, C @=< z, !.
plain_char(C) :- C @>= '0', C @=< '9', !.
plain_char(C) :- memberchk(C, [',', ' ', ')']).

in_quotes([C|Cs], Rest) :-
	C \== '\\',
	(C == '\'' -> Rest = Cs ; in_quotes(Cs, Rest)).

valid_name(N) :-
	atom(N),
	normalise_url(N, N).

valid_max(M) :-
	(integer(M) -> M > 0 ; M == infinite).

valid_hex(A, Len) :-
	atom(A),
	atom_length(A, Len),
	atom_codes(A, Cs),
	forall(member(C, Cs), (between(0'0, 0'9, C) -> true ; between(0'a, 0'f, C))).

% The HMAC-SHA1 of the handshake's data under the cookie, in lower-case hex.

mac(Cookie, Role, data(AName, AInc, AMax, CName, CInc, CMax, U, Na, Nc), Mac) :-
	format(string(S), "~k", [mac(Role, AName, AInc, AMax, CName, CInc, CMax, U, Na, Nc)]),
	hmac_sha(Cookie, S, Hash, [algorithm(sha1)]),
	bytes_hex(Hash, Mac).

% Compares two MACs in time that doesn't depend on where they differ.

same_mac(A, B) :-
	atom_codes(A, As),
	atom_codes(B, Bs),
	length(As, N),
	length(Bs, N),
	foldl(xor_or, As, Bs, 0, D),
	D =:= 0.

xor_or(X, Y, D0, D) :- D is D0 \/ xor(X, Y).

% Text...

text_chars(T, Cs) :-
	(atom(T) -> atom_chars(T, Cs) ; text_string(T, S), string_chars(S, Cs)).

text_string(T, S) :-
	(atom(T) -> atom_string(T, S) ; format(string(S), "~s", [T])).

text_atom(T, A) :-
	(atom(T) -> A = T ; text_string(T, S), atom_string(A, S)).

lower(Cs, Lower) :-
	format(string(S), "~s", [Cs]),
	string_lower(S, L),
	string_chars(L, Lower).
