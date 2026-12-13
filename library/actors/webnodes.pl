:- module(webnodes, [
	op(200, xfx, @),
	node_start/1,
	node_stop/0,
	node_self/1,
	nodes/1,
	node_connect/1,
	node_disconnect/1,
	node_monitor/1,
	node_demonitor/1
	]).

/** Erlang-style nodes for library(actors), as docs/actors-nodes-design.md has them.

Built so far (steps 2 and 3 of its order of work): the dialect tpl-node.1,
its writer and reader, the upgrade's checks and the handshake; and
node_start/1, node_stop/0, the registry, dials, a reader per connection,
the writers on '$node_io', ticks and node down, with sends only. Links,
monitors, exits, calls and remote spawns are later steps.

A node's own side of a handshake is self(Name, Inc, Max, Cookie, Own):
its normalised name, its incarnation (incarnation/1), its
max_message_size in bytes, its cookie, and Own, the normalised URLs that
reach it (own_urls/6). A handshake gives ok(peer(Name, Inc, Max)), or
refused(Why) with the WebSocket closed, after a close frame saying why
unless the peer closed it first.
*/

:- use_module(library(lists)).
:- use_module(library(sockets)).
:- use_module(library(actors)).
:- use_module(library(http/websocket)).
:- use_module(library(http/thread_httpd)).

:- meta_predicate(upgrade(+, 2, +)).
:- dynamic(handshake_seconds/1).

% The registry, changed under mutex '$webnodes'...

:- dynamic(node/2).		% self(Name, Inc, Max, Cookie, Own), info(Port, Scheme, Path, Tick, Server): while the node is up
:- dynamic(conn/6).		% Name, Inc, Max, WS, Writer, Dialler: a connection, Max being the peer's limit
:- dynamic(dialled_as/2).	% URL, Name: a URL dialled that reached the node Name
:- dynamic(dialling/2).		% URL, Waiters: a dial in progress, and the Task-Ref pairs waiting on it
:- dynamic(watcher/3).		% Name, Task, Node: a node_monitor/1, Node as Task gave it
:- dynamic(io_task/1).		% the id of the query of thread '$node_io'
:- dynamic(handshakes/1).	% how many accepted connections are in their handshake

handshakes(0).

:- initialization(catch(mutex_create(_, [alias('$webnodes')]), _, true)).

locked(G) :- with_mutex('$webnodes', G).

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
	send_frame(WS, Max, T, Ctx).

% As write_frame/4, for a term already known to be acyclic.

send_frame(WS, Max, T, Ctx) :-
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
close_frame(stopped, 1001, "node stopped").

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

% The node...

% node_start(+Opts) serves the node and returns once it listens. The server thread calls started/3 once its socket
% is open and waits there till the node is recorded, so no request finds it half made.

node_start(Opts) :-
	must_be(list, Opts),
	(current_prolog_flag(threads, true) -> true ; throw(error(resource_error(threads), node_start/1))),
	start_options(Opts, Name, Max, Cookie, Own, Port, Scheme, Path, Tick, SSL),
	(	'$node_name'(Old) -> (Old == Name -> true ; throw(error(permission_error(modify, node, Name), node_start/1)))
	;	'$actors_spawned' -> throw(error(permission_error(create, node, Name), node_start/1))
	;	true
	),
	(node(_, _) -> throw(error(permission_error(create, node, Name), node_start/1)) ; true),
	incarnation(Inc),
	start_io,
	task_self(Me),
	next_ref(Ref),
	(SSL == none -> SOpts = [] ; SOpts = [ssl(SSL)]),
	HOpts = [port(Port), timeout(5), started(webnodes:started(Me, Ref))|SOpts],
	thread_create(webnodes:server(Me, Ref, HOpts), T, []),
	task_recv('$node_server'(Ref, R), []),
	(	R = error(E) ->
		catch(thread_join(T, _), _, true),
		throw(E)
	;	R = started(S),
		(	'$node_name'(Name) ->
			locked(assertz(node(self(Name, Inc, Max, Cookie, Own), info(Port, Scheme, Path, Tick, T)))),
			task_send(S, '$node_go'(Ref, go))
		;	task_send(S, '$node_go'(Ref, stop)),
			catch(thread_join(T, _), _, true),
			throw(error(permission_error(modify, node, Name), node_start/1))
		)
	).

start_options(Opts, Name, Max, Cookie, Own, Port, Scheme, Path, Tick, SSL) :-
	(	memberchk(cookie(Cookie), Opts) ->
		((atom(Cookie) ; string(Cookie)) -> true ; must_be(atom, Cookie))
	;	throw(error(existence_error(option, cookie), node_start/1))
	),
	(memberchk(ssl(SSL), Opts) -> Scheme = wss ; SSL = none, Scheme = ws),
	(memberchk(path(Path0), Opts) -> true ; Path0 = '/node'),
	text_atom(Path0, Path1),
	(sub_atom(Path1, 0, 1, _, '/') -> Path = Path1 ; atom_concat('/', Path1, Path)),
	(	memberchk(name(Name0), Opts) ->
		(normalise_url(Name0, Name) -> true ; throw(error(domain_error(node_url, Name0), node_start/1)))
	;	true
	),
	(	memberchk(port(Port), Opts) ->
		must_be(integer, Port),
		(between(1, 65535, Port) -> true ; throw(error(domain_error(port, Port), node_start/1)))
	;	nonvar(Name0), url_port(Name0, Port) -> true
	;	throw(error(existence_error(option, port), node_start/1))
	),
	(	nonvar(Name) -> true
	;	'$current_host'(Host),
		format(atom(Name1), "~a://~a:~d~a", [Scheme, Host, Port, Path]),
		(normalise_url(Name1, Name) -> true ; throw(error(domain_error(node_url, Name1), node_start/1)))
	),
	(	memberchk(max_message_size(Max), Opts) ->
		(	Max == infinite -> throw(error(domain_error(max_message_size, infinite), node_start/1))
		;	must_be(integer, Max),
			(Max > 0 -> true ; throw(error(domain_error(max_message_size, Max), node_start/1)))
		)
	;	Max is 16*1024*1024
	),
	(	memberchk(tick(Tick), Opts) ->
		must_be(number, Tick),
		(Tick > 0 -> true ; throw(error(domain_error(tick, Tick), node_start/1)))
	;	Tick = 60
	),
	(memberchk(alias(Aliases), Opts) -> must_be(list, Aliases) ; Aliases = []),
	own_urls(Name, Aliases, Scheme, Port, Path, Own).

% The port a URL gives, if it gives one.

url_port(URL, Port) :-
	url_chars(URL, Cs),
	once(append(_, [':','/','/'|Rest], Cs)),
	(once(append(Auth, ['/'|_], Rest)) -> true ; Auth = Rest),
	host_port(Auth, _, PortCs),
	PortCs \== [],
	catch(number_chars(Port, PortCs), _, fail),
	integer(Port).

% The server thread. An error before it listens goes to node_start/1, and one after it is reported.

server(Me, Ref, HOpts) :-
	catch(http_server(webnodes:request, HOpts), E, true),
	(	var(E) -> true
	;	E == '$node_stop' -> true
	;	nb_current('$node_serving', true) -> print_message(error, E)
	;	task_send(Me, '$node_server'(Ref, error(E)))
	).

started(Me, Ref, _) :-
	task_self(S),
	task_send(Me, '$node_server'(Ref, started(S))),
	task_recv('$node_go'(Ref, Go), []),
	(Go == go -> nb_setval('$node_serving', true) ; throw('$node_stop')).

% node_stop/0 stops listening and takes down every connection, each with node down's rules. Actors keep running and
% keep their Pids, and the node's name stays, for a later node_start/1 to give again. http_stop_server/2 takes effect
% at the next accept, so a connection to the node's own port wakes it.

node_stop :-
	locked(stop_registry(R)),
	(	R = stopped(info(Port, _, _, _, T), Conns) ->
		forall(member(conn(Name, _, _, _, W, _), Conns), conn_dropped(Name, W, close(1001, "node stopped"))),
		http_stop_server(Port, []),
		catch((socket_client_open(localhost:Port, S, []), close(S)), _, true),
		catch(thread_join(T, _), _, true)
	;	true
	).

stop_registry(R) :-
	(	retract(node(_, Info)) ->
		findall(conn(N, I, M, WS, W, D), retract(conn(N, I, M, WS, W, D)), Conns),
		retractall(dialled_as(_, _)),
		R = stopped(Info, Conns)
	;	R = none
	).

% A connection taken out of the registry here rather than by its reader: its writer sends a close, which the peer's
% reader takes as its node down; the peer then closes, and this one's reader closes its side.

conn_dropped(Name, W, Close) :-
	catch(task_send(W, Close), _, true),
	node_down(Name).

node_self(Name) :- '$node_name'(Name).

nodes(Names) :- findall(N, conn(N, _, _, _, _, _), Names).

% node_connect(+Node) connects, if not connected already. One that can't be made raises existence_error(node, Node),
% with why in its context.

node_connect(Node) :-
	node_arg(Node, node_connect/1),
	connect(Node, R),
	(	R = ok(_) -> true
	;	R = refused(Why),
		throw(error(existence_error(node, Node), context(node_connect/1, Why)))
	).

% node_disconnect(+Node) closes the connection to Node, if there is one, with node down's rules.

node_disconnect(Node) :-
	node_arg(Node, node_disconnect/1),
	locked(take_conn(Node, C)),
	(C = conn(Name, _, _, _, W, _) -> conn_dropped(Name, W, close(1000, "disconnect")) ; true).

take_conn(Node, C) :-
	(	(conn_of(Node, C0) -> true ; normalise_url(Node, N), conn_of(N, C0)) ->
		retract(C0),
		C = C0
	;	C = none
	).

% node_monitor(+Node) connects, if not connected already, and sends nodedown(Node) to the caller when the connection
% goes, or at once if it can't be made. Each call makes one, sent once; node_demonitor(+Node) takes back the caller's.

node_monitor(Node) :-
	node_arg(Node, node_monitor/1),
	task_self(Me),
	connect(Node, R),
	(	R = ok(conn(Name, _, _, _, _, _)),
		locked((conn(Name, _, _, _, _, _), assertz(watcher(Name, Me, Node)))) ->
		true
	;	task_send(Me, nodedown(Node))
	).

node_demonitor(Node) :-
	node_arg(Node, node_demonitor/1),
	task_self(Me),
	locked(retractall(watcher(_, Me, Node))).

node_arg(Node, Ctx) :-
	(	var(Node) -> throw(error(instantiation_error, Ctx))
	;	'$node_name'(_) -> true
	;	throw(error(existence_error(node, Node), Ctx))
	).

% Connections...

% connect(+Node, -Result): ok(Conn) with a connection to Node, dialling it first if there is none, or refused(Why).

connect(Node, R) :-
	(	conn_of(Node, C) -> R = ok(C)
	;	\+ node(_, _) -> R = refused(not_started)
	;	normalise_url(Node, N) ->
		(	conn_of(N, C) -> R = ok(C)
		;	dial_wait(N, D),
			(	D \== ok -> R = D
			;	conn_of(N, C) -> R = ok(C)
			;	R = refused(closed)
			)
		)
	;	R = refused(bad_url)
	).

conn_of(N, C) :-
	C = conn(N, _, _, _, _, _),
	call(C),
	!.
conn_of(U, C) :-
	dialled_as(U, N),
	C = conn(N, _, _, _, _, _),
	call(C),
	!.

% The first to need a node with no connection starts a dial thread; others join it. Each waits for its own
% '$node_dialed'(Ref, R), parked if it is a task. One that gives up takes itself off the list, or if the dial has
% taken the list already, its answer is on the way.

dial_wait(N, R) :-
	next_ref(Ref),
	task_self(Me),
	locked(join_dial(N, Me-Ref, Start)),
	(	Start == up -> R = ok
	;	(	Start == new ->
			catch(thread_create(webnodes:dialler(N), _, [detached(true)]), E, (locked(take_dial(N, Ws)), wake(Ws, refused(error(E)))))
		;	true
		),
		handshake_seconds(Secs),
		(	task_recv('$node_dialed'(Ref, R0), [timeout(Secs)]) -> R = R0
		;	locked(leave_dial(N, Me-Ref, Left)),
			(Left == true -> R = refused(timeout) ; task_recv('$node_dialed'(Ref, R), []))
		)
	).

join_dial(N, W, Start) :-
	(	conn_of(N, _) -> Start = up
	;	retract(dialling(N, Ws)) -> assertz(dialling(N, [W|Ws])), Start = joined
	;	assertz(dialling(N, [W])), Start = new
	).

leave_dial(N, W, Left) :-
	(	dialling(N, Ws), select(W, Ws, Ws1) ->
		retract(dialling(N, Ws)),
		assertz(dialling(N, Ws1)),		% kept while the dial runs, even with none waiting, so a later need joins it
		Left = true
	;	Left = false
	).

take_dial(N, Ws) :-
	(retract(dialling(N, Ws)) -> true ; Ws = []).

wake(Ws, R) :-
	forall(member(T-Ref, Ws), catch(task_send(T, '$node_dialed'(Ref, R)), _, true)).

dialler(N) :-
	(	node(Self, info(_, _, _, Tick, _)) -> catch(dial(N, Self, R), E, R = refused(error(E)))
	;	R = refused(not_started)
	),
	(	R = ok(WS, peer(Name, Inc, Max)) -> connection_up(Name, Inc, Max, WS, true, Tick, N)
	;	locked(take_dial(N, Ws)),
		wake(Ws, R)
	).

% A connection through its handshake, on its reader's thread: its writer is made, then it is registered and its
% waiters woken. One made as the node stops is closed. One to a node already connected replaces the older, which goes
% down with node down's rules: a node dials only when it holds no connection, so the peer has given the older up, as
% after node_disconnect/1. Choosing between two nodes' dials to each other at once is step 6's.

connection_up(Name, Inc, Max, WS, Dialler, Tick, U) :-
	new_writer(WS, Tick, W),
	locked(register(Name, Inc, Max, WS, W, Dialler, U, Reg, Ws)),
	(Reg == stopped -> wake(Ws, refused(not_started)) ; wake(Ws, ok)),
	(	Reg == stopped ->
		catch(task_cancel(W), _, true),
		end(WS, stopped)
	;	(Reg = replaced(Old) -> conn_dropped(Name, Old, close(1000, "replaced")) ; true),
		reader(Name, WS, W, Tick)
	).

register(Name, Inc, Max, WS, W, Dialler, U, Reg, Ws) :-
	(nonvar(U) -> take_dial(U, Ws) ; Ws = []),
	(	\+ node(_, _) -> Reg = stopped
	;	retract(conn(Name, _, _, _, Old, _)) -> Reg = replaced(Old)
	;	Reg = ok
	),
	(Reg == stopped -> true ; assertz(conn(Name, Inc, Max, WS, W, Dialler))),
	(	nonvar(U), U \== Name, Reg \== stopped, \+ dialled_as(U, _) -> assertz(dialled_as(U, Name))
	;	true
	).

% The reader, the connection's only one: it acts on each term, and after the handshake it never writes. A close, end
% of file, a read error or Tick seconds with nothing read end the connection.

reader(Name, WS, W, Tick) :-
	(node(self(_, _, _, _, Own), _) -> true ; Own = []),
	catch(set_stream(WS, timeout(Tick)), _, true),
	read_loop(WS, Own, Why),
	conn_ended(Name, WS, W, Why).

read_loop(WS, Own, Why) :-
	catch(read_frame(WS, M), E, M = error(E)),
	(	M = term(T) ->
		act(T, Own),
		read_loop(WS, Own, Why)
	;	Why = M
	).

act(send(To, Msg), Own) :- !, deliver(To, Msg, Own).
act(_, _).		% tick, and what a later dialect might send

% A send to this node: to a task id, or to a name, dropped if nobody holds it, as Erlang's {Name, Node} ! Msg is. One
% naming another node is dropped too.

deliver(X@N, Msg, Own) :-
	memberchk(N, Own),
	local_target(X, Pid),
	!,
	catch(task_send(Pid, Msg), error(_, _), true).
deliver(_, _, _).

local_target(X, X) :- integer(X), !.
local_target(X, Pid) :- atom(X), actors:'$actor_name'(X, Pid).

% The reader closes without the close handshake, as a writer parked on a full socket holds the write turn. Node
% down's rules run only if this connection was still the registered one.

conn_ended(Name, WS, W, _Why) :-
	locked((retract(conn(Name, _, _, WS, _, _)) -> Mine = true ; Mine = false)),
	catch(task_cancel(W), _, true),
	(Mine == true -> node_down(Name) ; true),
	catch(close(WS), _, true).

% Node down: each node_monitor/1 holder is told. Links, monitors and pending spawns come in later steps.

node_down(Name) :-
	locked(findall(T-Node, retract(watcher(Name, T, Node)), Ws)),
	forall(member(T-Node, Ws), catch(task_send(T, nodedown(Node)), error(_, _), true)).

% Writers...

% Thread '$node_io' holds one writer task per connection and nothing else, so no busy actor holds up the ticks.

start_io :-
	(	io_task(_) -> true
	;	task_self(Me),
		thread_create(webnodes:io_main(Me), _, [detached(true), alias('$node_io')]),
		task_recv('$node_io_up'(Io), []),
		locked(assertz(io_task(Io)))
	).

io_main(Parent) :-
	task_self(Me),
	task_send(Parent, '$node_io_up'(Me)),
	io_loop.

io_loop :-
	task_recv(M, []),
	(	M = new_writer(From, Ref, WS, Tick) ->
		task_create(webnodes:writer(WS, Tick), W),
		task_send(From, '$node_writer'(Ref, W))
	;	true
	),
	io_loop.

new_writer(WS, Tick, W) :-
	io_task(Io),
	next_ref(Ref),
	task_self(Me),
	task_send(Io, new_writer(Me, Ref, WS, Tick)),
	task_recv('$node_writer'(Ref, W), []).

% A writer sends a tick when it has sent nothing for Tick/4 seconds, and a close when told; it ends at that, or at a
% write error, which the reader sees as the connection going.

writer(WS, Tick) :-
	Period is Tick / 4,
	writer_loop(WS, Period).

writer_loop(WS, Period) :-
	(	task_recv(M, [timeout(Period)]) ->
		(	M = close(Code, Text) -> catch(ws_send(WS, close(Code, Text)), error(_, _), true), Next = stop
		;	Next = go
		)
	;	catch((ws_send(WS, text("tick .")), Next = go), error(_, _), Next = stop)
	),
	(Next == go -> writer_loop(WS, Period) ; true).

% The HTTP side...

% request(+Request), the server's handler: the node's path alone, at most 16 accepted connections in their handshake
% at once (503 to the next), each in a thread of its own.

request(Request) :-
	(	node(Self, info(_, _, Path, Tick, _)) -> serve(Self, Path, Tick, Request)
	;	unavailable("node stopped")
	).

serve(Self, Path, Tick, Request) :-
	memberchk(path(P), Request),
	(same_path(P, Path) -> true ; throw(http_reply(not_found(P)))),
	(	locked(take_handshake) ->
		catch(upgrade(Self, webnodes:accepted_conn(Tick), Request), E, true),
		(	var(E) -> locked(handshake_done)
		;	E = http_reply(switching_protocols(_, _)) -> throw(E)
		;	locked(handshake_done), throw(E)
		)
	;	unavailable("too many handshakes")
	).

unavailable(Why) :-
	format("Status: 503 Service Unavailable~n~n~s~n", [Why]).

same_path(P, Path) :-
	text_chars(P, Cs0),
	strip_slashes(Cs0, Cs),
	atom_chars(Path, PCs0),
	strip_slashes(PCs0, PCs),
	Cs == PCs.

take_handshake :-
	handshakes(N),
	N < 16,
	N1 is N + 1,
	retract(handshakes(N)),
	assertz(handshakes(N1)).

handshake_done :-
	retract(handshakes(N)),
	N1 is max(N - 1, 0),
	assertz(handshakes(N1)).

accepted_conn(Tick, WS, R) :-
	locked(handshake_done),
	(R = ok(peer(Name, Inc, Max)) -> connection_up(Name, Inc, Max, WS, false, Tick, _) ; true).

% Sends...

% A send to another node, from actor_send/2: refused if cyclic or too big for the peer, and dropped if the node can't
% be reached or the write fails.

:- multifile(actors:'$actor_remote'/1).

actors:'$actor_remote'(send(P, Msg)) :- webnodes:remote_send(P, Msg).

remote_send(X@Node, Msg) :-
	(acyclic_term(Msg) -> true ; throw(error(type_error(acyclic_term, Msg), actor_send/2))),
	connect(Node, R),
	(	R = ok(conn(Name, _, Max, WS, _, _)) ->
		catch(send_frame(WS, Max, send(X@Name, Msg), actor_send/2), E, send_failed(E))
	;	true
	).

send_failed(E) :-
	E = error(F, _),
	nonvar(F),
	F \= resource_error(max_message_size),
	F \= unwind(_),
	\+ functor(F, '$abort', _),
	!.
send_failed(E) :-
	throw(E).

next_ref(r(Me, N)) :-
	task_self(Me),
	(nb_current('$node_ref_seq', N0) -> true ; N0 = 0),
	N is N0 + 1,
	nb_setval('$node_ref_seq', N).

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
