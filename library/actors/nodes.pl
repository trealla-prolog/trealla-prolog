:- module(nodes, [
	op(200, xfx, @)
	]).

/** Erlang-style nodes for library(actors), as docs/actors-nodes-design.md has them.

Built so far (step 2 of its order of work): the dialect tpl-node.1, its
writer and reader, the upgrade's checks and the handshake, as
predicates for the steps after it. Nothing here is exported yet.

A node's own side of a handshake is self(Name, Inc, Max, Cookie, Own):
its normalised name, its incarnation (own_urls/6, incarnation/1), its
max_message_size in bytes, its cookie, and Own, the normalised URLs that
reach it. A handshake gives ok(peer(Name, Inc, Max)), or refused(Why)
with the WebSocket closed, with 1008 unless the peer closed it first.
*/

:- use_module(library(lists)).
:- use_module(library(http/websocket)).

:- meta_predicate(upgrade(+, 2, +)).

dialect('tpl-node.1').

% URLs...

% normalise_url(+URL, -Norm): a ws:// or wss:// URL with its scheme and host in lower case, its port always and
% no trailing slash on its path; fails for anything else, user info, a query or a fragment.

normalise_url(URL, Norm) :-
	text_chars(URL, Cs),
	once(append(SchemeCs, [':','/','/'|Rest], Cs)),
	lower(SchemeCs, LowerScheme),
	atom_chars(Scheme, LowerScheme),
	default_port(Scheme, Default),
	(	once(append(Auth, ['/'|P], Rest)) -> Path0 = ['/'|P]
	;	Auth = Rest, Path0 = []
	),
	\+ memberchk('@', Auth),
	\+ (member(C, Path0), memberchk(C, ['?','#',' '])),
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
% Path, normalised: its name, its aliases, and localhost and 127.0.0.1 there.

own_urls(Name, Aliases, Scheme, Port, Path, Own) :-
	findall(U,
		(	member(Host, [localhost, '127.0.0.1']),
			format(atom(U0), "~a://~a:~d~a", [Scheme, Host, Port, Path]),
			normalise_url(U0, U)
		), Local),
	append([[Name], Aliases, Local], Own0),
	sort(Own0, Own).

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

% read_frame(+WS, -M): the next frame as term(T), closed(Code, Text), eof, or unexpected(Opcode) for a binary frame
% or a pong. A frame holds one term, or it is a syntax error.

read_frame(WS, M) :-
	ws_receive(WS, Msg, [format(string)]),
	memberchk(opcode(Op), Msg),
	(	Op == text -> memberchk(data(D), Msg), frame_term(D, T), M = term(T)
	;	Op == close -> (memberchk(code(C), Msg) -> memberchk(data(Text), Msg), M = closed(C, Text) ; M = eof)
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
		http_upgrade_to_websocket(nodes:accepted(Self, Goal),
			[subprotocols([D]), max_message_size(Max), timeout(10), guarded(false)], Request)
	).

offered(Request, D) :-
	memberchk(sec_websocket_protocol(Hdr), Request),
	text_string(Hdr, S),
	split_string(S, ",", " \t", Parts),
	atom_string(D, DS),
	memberchk(DS, Parts).

accepted(Self, Goal, WS) :-
	accept_handshake(WS, Self, R),
	call(Goal, WS, R).

% dial(+URL, +Self, -Result): connects to URL, closes with 1002 if the far side agreed no tpl-node.1, and runs the
% connecting side of the handshake: ok(WS, Peer) or refused(Why). Ten seconds for both.

dial(URL, Self, Result) :-
	get_time(T0),
	Deadline is T0 + 10,
	text_atom(URL, U),
	dialect(D),
	Self = self(_, _, Max, _, _),
	(	\+ normalise_url(U, _) -> Result = refused(bad_url)
	;	catch(http_open_websocket(U, WS, [subprotocols([D]), max_message_size(Max), timeout(10)]), E, true),
		(	nonvar(E) -> (E = error(F, _) -> Result = refused(connect(F)) ; throw(E))
		;	ws_property(WS, subprotocol(D)) ->
			connect_handshake(WS, Self, U, Deadline, R),
			(R = ok(Peer) -> Result = ok(WS, Peer) ; Result = R)
		;	end(WS, subprotocol),
			Result = refused(subprotocol)
		)
	).

% The handshake...
%
% A, accepting, sends challenge(AName, AInc, AMax, Na); C, connecting, sends reply(CName, CInc, CMax, U, Nc, MacC),
% U being the URL it dialled; A checks U is one of its own and MacC, and sends ack(MacA); C checks MacA. Each MAC is
% over mac(Role, AName, AInc, AMax, CName, CInc, CMax, U, Na, Nc) written with ~k. A peer claiming one of this node's
% own URLs as its name is refused, so a node's answer can't be passed back to it as another's.

accept_handshake(WS, Self, Result) :-
	get_time(T0),
	Deadline is T0 + 10,
	handshake(WS, accept_steps(WS, Self, Deadline), Result).

accept_steps(WS, self(AName, AInc, AMax, Cookie, Own), Deadline, peer(CName, CInc, CMax)) :-
	random_hex(16, Na),
	put(WS, challenge(AName, AInc, AMax, Na)),
	get(WS, Deadline, T),
	(	T = reply(CName, CInc, CMax, U, Nc, MacC),
		valid_name(CName), valid_hex(CInc, 32), valid_max(CMax), atom(U), valid_hex(Nc, 32), valid_hex(MacC, 40) ->
		true
	;	unexpected(T)
	),
	(memberchk(CName, Own) -> refuse(self) ; true),
	(normalise_url(U, NU), memberchk(NU, Own) -> true ; refuse(not_this_node(U))),
	Data = data(AName, AInc, AMax, CName, CInc, CMax, U, Na, Nc),
	mac(Cookie, connect, Data, Want),
	(same_mac(MacC, Want) -> true ; refuse(bad_mac)),
	mac(Cookie, accept, Data, MacA),
	put(WS, ack(MacA)).

connect_handshake(WS, Self, U, Deadline, Result) :-
	handshake(WS, connect_steps(WS, Self, U, Deadline), Result).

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

% Runs the steps, leaving WS with no timeout on success; on a refusal or an error, closes WS and gives refused(Why).

handshake(WS, Steps, Result) :-
	catch((call(Steps, Peer), Result = ok(Peer)), E, refused(E, WS, Result)),
	(Result = ok(_) -> set_stream(WS, timeout(infinite)) ; true).

refused('$node_refuse'(Why), WS, refused(Why)) :- !, end(WS, Why).
refused(error(E, _), WS, refused(Why)) :- !, error_why(E, Why), end(WS, Why).
refused(E, WS, _) :- catch(close(WS), _, true), throw(E).

error_why(timeout_error(_, _), timeout) :- !.
error_why(resource_error(max_message_size), too_big) :- !.
error_why(syntax_error(_), bad_frame) :- !.
error_why(E, error(E)).

refuse(Why) :- throw('$node_refuse'(Why)).

unexpected(T) :-
	(compound(T) -> functor(T, F, A), refuse(unexpected(F/A)) ; refuse(unexpected(T))).

% Closes WS, after a close frame saying why unless the peer closed it first.

end(WS, Why) :-
	(close_frame(Why, Code, Text) -> catch(ws_send(WS, close(Code, Text)), _, true) ; true),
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

get(WS, Deadline, T) :-
	get_time(Now),
	Left is max(Deadline - Now, 0.001),
	set_stream(WS, timeout(Left)),
	read_frame(WS, M),
	(	M = term(T) -> true
	;	M = closed(C, Text) -> refuse(closed(C, Text))
	;	M == eof -> refuse(eof)
	;	M = unexpected(Op), refuse(unexpected(Op))
	).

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
