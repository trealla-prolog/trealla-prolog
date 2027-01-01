:- module(webnodes, [
	op(200, xfx, @),
	node_start/1,
	node_stop/0,
	node_self/1,
	nodes/1,
	node_connect/1,
	node_disconnect/1,
	node_monitor/1,
	node_demonitor/1,
	monitor_nodes/1,
	pg_join/2,
	pg_join/3,
	pg_leave/2,
	pg_members/2,
	pg_groups/1,
	node_code/1
	]).

/** Erlang-style nodes for library(actors), as docs/web-actors.md has them.

Built (steps 2 to 6 of its order of work): the dialect tpl-node.1,
its writer and reader, the upgrade's checks and the handshake;
node_start/1, node_stop/0, the registry, dials, a reader per connection,
the writers on '$node_io', ticks and node down, with sends; links,
monitors, exits and kills across nodes, and so actor_call/3; and remote
spawns on thread '$node' (a sandbox's on a thread of its own), actor_whereis/2 and links by Name@Node. From
Closing the gaps: a key per peer and trust levels (1), process groups
with nodeup notices and seeds (2), and code sent to other nodes by hash
with node_code/1 and the spawn option code(Modules), in the dialect
tpl-node.2, offered first, with tpl-node.1 still offered (3).

node_start/1 takes cookie(C), every peer trusted under it, or
peers([peer(Pattern, Cookie, Level), ...]), each peer's key and level by
its name, the first whose Pattern matches; with cookie(C) too, that is
any other peer's. Level is trusted or restricted(Opts), Opts names(Ns),
entry_points(PIs), max_spawns(N) and max_rate(R) (allowed/4), or
sandboxed(Opts), those and budget(N), memory(Bytes) and modules(Names)
(sandboxed/5), the modules it may send, loaded by safe_load/2, a name on
one entry's list only. With peers(...), plain ws:// is only for loopback
and ws_hosts(Patterns).

A node's own side of a handshake is self(Name, Inc, Max, Keys, Own):
its normalised name, its incarnation (incarnation/1), its
max_message_size in bytes, its keys, a cookie or keys/3 (peer_key/4),
and Own, the normalised URLs that reach it (own_urls/6). A handshake gives ok(peer(Name, Inc, Max)), or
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
:- dynamic(own/1).		% Own: the node's own URLs, from its last start, kept after node_stop/0
:- dynamic(starting/0).		% while a node_start/1 is under way
:- dynamic(conn/6).		% Name, Inc, Max, WS, Writer, Dialler: a connection, Max being the peer's limit
:- dynamic(dialled_as/2).	% URL, Name: a URL dialled that reached the node Name, the last time it was dialled
:- dynamic(dialling/2).		% URL, Waiters: a dial in progress, and the Task-Ref pairs waiting on it
:- dynamic(watcher/3).		% Name, Task, Node: a node_monitor/1, Node as Task gave it
:- dynamic(io_task/1).		% the id of the query of thread '$node_io'
:- dynamic(slot/2).		% Ref, Deadline: an accepted connection in its handshake, taken back after Deadline
:- dynamic(downs/2).		% Name, N: how many times node down has run for the node Name, kept after node_stop/0
:- dynamic(registered/1).	% N: how many connections have been registered, counting on
:- dynamic(conn_seq/2).		% Name, N: the count at which the connection to Name was registered, kept after it goes
:- dynamic(acked/3).		% Name, Inc, WS: an accepted handshake from Name's incarnation Inc, ack sent, not registered yet
:- dynamic(dial_past/3).	% Name, Inc, WS: this node's dial to Name's incarnation Inc past the challenge, not
				% registered yet
:- dynamic(joined/2).		% WS, Waiters: the waiters of dials that stopped at the challenge on the acked handshake WS,
				% or that wait for this node's dial WS to end
:- dynamic(pending/4).		% Ref, Name, Caller, Kind: spawn(Link, MRef), whereis or url by Caller, awaiting Name's answer
:- dynamic(abandoned/4).	% Ref, Name, Caller, Kind: a pending request whose wait was cut short, its answer still to come
:- dynamic(spawner/2).		% Which, Id: node, or sandbox(Tag), and the query of the thread spawning for other nodes there
:- dynamic(spawns_held/2).	% Which, Spawns: those for its thread while it starts, newest first
:- dynamic(spawned_by/2).	% Name, Id: a spawn for the restricted peer Name, its task Id, or pending(Ref) till it is made
:- dynamic(all_watcher/1).	% Task: a monitor_nodes(true), told nodeup(Name) and nodedown(Name) for every connection
:- dynamic(pg_local/3).		% Group, Pid, Card: a member on this node, written by '$pg' alone
:- dynamic(pg_remote/4).	% Node, Group, Pid, Card: a member on the connected node Node, written by '$pg' alone
:- dynamic(pg_mon/2).		% Pid, Ref: '$pg''s monitor of a member on this node
:- dynamic(code_text/4).	% Module, Hash, Text, From: a module that may be sent, its text as it loaded, From file(F) or peer(Name)
:- dynamic(code_broken/2).	% Module, Error: a module whose text from a peer failed as it loaded, refused till the node restarts
:- dynamic(loading_code/1).	% Module: while '$node' or a sandbox's thread loads Module's text from a peer
:- dynamic(sandbox_loading/2).	% Module, Names: while a sandbox's thread loads Module's text, its entry's modules(Names)
:- dynamic(sandbox_reach/3).	% Tag, Module, Names: a sandbox's module and modules(Names), kept for its actors past node_stop/0

:- initialization(catch(mutex_create(_, [alias('$webnodes')]), _, true)).

% Signals and time slices wait till the goal is done, so no task is suspended holding the lock, which its thread's root
% would then be refused (mutex_lock/1).

locked(G) :- with_mutex('$webnodes', sig_atomic(G)).

% Puts each of News in, then takes out the facts matching Old that were there before, so a reader without the lock
% finds the old or the new, never neither: assertz puts News after them. One thread at a time writes Old's facts, so
% the count holds.

swap_facts(Old, News) :-
	findall(x, Old, Xs),
	length(Xs, N),
	forall(member(New, News), assertz(New)),
	forall(between(1, N, _), once(retract(Old))).

% The dialects offered and accepted, the first a peer offers being taken: tpl-node.2 adds code/3 and code_reply/2, and
% need_code(Missing) as a spawn's answer. Tests take tpl-node.2 away.

:- dynamic(dialect/1).

dialect('tpl-node.2').
dialect('tpl-node.1').

dialects(Ds) :- findall(D, dialect(D), Ds).

% The dialect agreed on WS.

conn_dialect(WS, D) :- catch(ws_property(WS, subprotocol(D)), _, fail).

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

% As write_frame/4, for a term already known to be acyclic. Like a connection that has gone, one this side has sent its
% close on raises existence_error(stream, WS), as the peer may have stopped reading by then.

send_frame(WS, Max, T, Ctx) :-
	format(string(S), "~k .", [T]),
	(	Max \== infinite, '$byte_length'(S, N), N > Max ->
		throw(error(resource_error(max_message_size), Ctx))
	;	true
	),
	'$ws_write'(WS, text, 1, S).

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
% send one, 400 to one offering no tpl-node dialect of this node's, else the upgrade and the accepting side of the
% handshake, in a thread of its own, and then call(Goal, WS, Since, Result), Since being the count of registrations as
% it began.

upgrade(Self, Goal, Request) :-
	dialects(Ds),
	(	memberchk(origin(_), Request) ->
		(memberchk(path(P), Request) -> true ; P = '/'),
		throw(http_reply(forbidden(P)))
	;	\+ (member(D, Ds), offered(Request, D)) ->
		throw(http_reply(bad_request('tpl-node not offered')))
	;	Self = self(_, _, Max, _, _),
		handshake_seconds(Secs),
		http_upgrade_to_websocket(webnodes:accepted(Self, Goal),
			[subprotocols(Ds), max_message_size(Max), timeout(Secs), guarded(false)], Request)
	).

offered(Request, D) :-
	atom_string(D, DS),
	member(sec_websocket_protocol(Hdr), Request),
	text_string(Hdr, S),
	split_string(S, ",", " \t", Parts),
	memberchk(DS, Parts),
	!.

accepted(Self, Goal, WS) :-
	locked(registered_now(Since)),
	catch(accept_handshake(WS, Self, R), E, (unacked(WS, closed), throw(E))),
	call(Goal, WS, Since, R).

% dial(+URL, +Self, -Result): connects to URL, closes with 1002 if the far side agreed no dialect offered, and runs the
% connecting side of the handshake: ok(WS, Peer) or refused(Why). The connect, a TLS handshake, the upgrade and the
% handshake have ten seconds together; one past them is refused(timeout), its socket closed by http_open/3. One that stopped at its challenge for another of this node's
% dials to the same incarnation (dial_check/3) waits for that one to end, by twice the handshake's time, then uses
% its connection if it's in and otherwise dials again, three dials in all at most, so the peer takes its count of
% registrations afresh (register/10); it doesn't dial again if the node has stopped or restarted since.

dial(URL, Self, Result) :-
	dial(URL, Self, 3, Result).

dial(URL, Self, Tries, Result) :-
	handshake_seconds(Secs),
	get_time(T0),
	Deadline is T0 + Secs,
	dialects(Ds),
	Self = self(_, _, Max, _, _),
	(	\+ normalise_url(URL, _) -> Result = refused(bad_url)
	;	normalise_url(URL, NU), Self = self(_, _, _, Keys, _), \+ transport_allowed(Keys, NU) -> Result = refused(insecure)
	;	text_atom(URL, U),
		Opts = [subprotocols(Ds), max_message_size(Max), timeout(Secs)],
		catch(call_with_time_limit(Secs, http_open_websocket(U, WS, Opts)), E, true),
		(	nonvar(E) -> open_refused(E, Result)
		;	conn_dialect(WS, D), memberchk(D, Ds) ->
			catch(connect_handshake(WS, Self, U, Deadline, R), E1, (unacked(WS, closed), throw(E1))),
			(	R = ok(Peer) -> Result = ok(WS, Peer)
			;	R = refused(wait_dial(Name, Inc, Ref)) -> dial_again(URL, Self, Tries, Name, Inc, Ref, Result)
			;	Result = R
			)
		;	end(WS, subprotocol),
			Result = refused(subprotocol)
		)
	).

dial_again(URL, Self, Tries, Name, Inc, Ref, Result) :-
	handshake_seconds(Secs),
	Wait is 2 * Secs,
	(	\+ task_recv('$node_dialed'(Ref, _), [timeout(Wait)]) -> Result = refused(timeout)
	;	\+ node(Self, _) -> Result = refused(not_started)
	;	locked(held(Name, Inc)) -> Result = refused(known(Name, Inc))
	;	Tries > 1 -> T1 is Tries - 1, dial(URL, Self, T1, Result)
	;	Result = refused(timeout)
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
% names only after MacC, so a peer without the cookie can't learn them. C, already connected to the incarnation the
% challenge names, or with a handshake from it acked, as when it dialled an alias it didn't know or both dialled at
% once, closes with 1000 duplicate and gives refused(known(AName, AInc)). A marks its handshake acked before the ack,
% so C sees it before A's peer can register the other side. Of two dials at once from C by two URLs of one peer, the
% second stops at its challenge too, waits for the first to end and dials again unless the first's connection is in
% (dial/3). Each side takes the key for the other's name (peer_key/4): A refuses a name it has no key for as it
% refuses a bad MAC, so a prober learns nothing of its peers.

accept_handshake(WS, Self, Result) :-
	handshake_seconds(Secs),
	get_time(T0),
	Deadline is T0 + Secs,
	handshake(WS, Deadline, accept_steps(WS, Self, Deadline), Result).

accept_steps(WS, self(AName, AInc, AMax, Keys, Own), Deadline, peer(CName, CInc, CMax)) :-
	random_hex(16, Na),
	put(WS, challenge(AName, AInc, AMax, Na)),
	get(WS, Deadline, T),
	(	T = reply(CName, CInc, CMax, U, Nc, MacC),
		valid_name(CName), valid_hex(CInc, 32), valid_max(CMax), atom(U), valid_hex(Nc, 32), valid_hex(MacC, 40) ->
		true
	;	unexpected(T)
	),
	(peer_key(Keys, CName, Cookie, _) -> true ; refuse(bad_mac)),
	Data = data(AName, AInc, AMax, CName, CInc, CMax, U, Na, Nc),
	mac(Cookie, connect, Data, Want),
	(same_mac(MacC, Want) -> true ; refuse(bad_mac)),
	(memberchk(CName, Own) -> refuse(self) ; true),
	(normalise_url(U, NU), memberchk(NU, Own) -> true ; refuse(not_this_node(U))),
	mac(Cookie, accept, Data, MacA),
	locked(assertz(acked(CName, CInc, WS))),
	put(WS, ack(MacA)).

connect_handshake(WS, Self, U, Deadline, Result) :-
	handshake(WS, Deadline, connect_steps(WS, Self, U, Deadline), Result).

connect_steps(WS, self(CName, CInc, CMax, Keys, Own), U, Deadline, peer(AName, AInc, AMax)) :-
	get(WS, Deadline, T),
	(	T = challenge(AName, AInc, AMax, Na),
		valid_name(AName), valid_hex(AInc, 32), valid_max(AMax), valid_hex(Na, 32) ->
		true
	;	unexpected(T)
	),
	(memberchk(AName, Own) -> refuse(self) ; true),
	dial_check(AName, AInc, WS),
	(peer_key(Keys, AName, Cookie, _) -> true ; refuse(no_key)),
	random_hex(16, Nc),
	Data = data(AName, AInc, AMax, CName, CInc, CMax, U, Na, Nc),
	mac(Cookie, connect, Data, MacC),
	put(WS, reply(CName, CInc, CMax, U, Nc, MacC)),
	get(WS, Deadline, T2),
	(T2 = ack(MacA), valid_hex(MacA, 40) -> true ; unexpected(T2)),
	mac(Cookie, accept, Data, Want),
	(same_mac(MacA, Want) -> true ; refuse(bad_mac)).

% A dial stops at the challenge as known if this node holds a connection to that incarnation or an accepted handshake
% from it acked. If another of this node's dials is past the challenge to it, as by another URL, this one stops there
% too and is woken when that one ends (dial/3). Otherwise it marks itself past the challenge till it is registered or
% fails. The check and the mark are made together under the lock.

dial_check(Name, Inc, WS) :-
	next_ref(Ref),
	task_self(Me),
	locked(dial_mark(Name, Inc, WS, Me-Ref, M)),
	(	M == marked -> true
	;	M == known -> refuse(known(Name, Inc))
	;	refuse(wait_dial(Name, Inc, Ref))
	).

dial_mark(Name, Inc, WS, W, M) :-
	(	held(Name, Inc) -> M = known
	;	dial_past(Name, Inc, Other) -> assertz(joined(Other, [W])), M = wait
	;	assertz(dial_past(Name, Inc, WS)), M = marked
	).

held(Name, Inc) :-
	(conn(Name, Inc, _, _, _, _) ; acked(Name, Inc, _)),
	!.

% Runs the steps by the deadline, leaving WS with no timeout on success; on a refusal or an error, takes its marks,
% waking those waiting on it before the wait for the close, closes WS and gives refused(Why). A time limit bounds
% them as a whole, where the stream's timeout bounds only each wait for bytes, which a peer sending a byte at a time
% would renew.

handshake(WS, Deadline, Steps, Result) :-
	get_time(Now),
	Left is max(Deadline - Now, 0.001),
	catch((call_with_time_limit(Left, call(Steps, Peer)), Result = ok(Peer)), E,
		(unacked(WS, closed), refused(E, WS, Result))),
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
% can lose the close frame. It closes WS whatever happens, and only once: another thread's stream may have its number
% by the time of a second close, which would end that one.

end(WS, Why) :-
	(	close_frame(Why, Code, Text) ->
		catch(set_stream(WS, timeout(2)), _, true),
		catch(call_with_time_limit(2, ws_close(WS, Code, Text)), _, true)
	;	catch(close(WS), _, true)
	).

close_frame(bad_mac, 1008, "bad signature").
close_frame(no_key, 1008, "no key").
close_frame(not_this_node(_), 1008, "not this node").
close_frame(self, 1008, "own name").
close_frame(unexpected(_), 1008, "unexpected term").
close_frame(timeout, 1008, "handshake timeout").
close_frame(bad_frame, 1008, "bad frame").
close_frame(too_big, 1009, "message too big").
close_frame(subprotocol, 1002, "tpl-node not agreed").
close_frame(error(_), 1011, "handshake error").
close_frame(stopped, 1001, "node stopped").
close_frame(known(_, _), 1000, "duplicate").
close_frame(wait_dial(_, _, _), 1000, "duplicate").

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
	start_options(Opts, Name, Max, Keys, Own, Port, Scheme, Path, Tick, SSL),
	(	'$node_name'(Old) -> (Old == Name -> true ; throw(error(permission_error(modify, node, Name), node_start/1)))
	;	'$actors_spawned' -> throw(error(permission_error(create, node, Name), node_start/1))
	;	true
	),
	locked(reserve_start(Name)),
	catch(start_node(Name, Max, Keys, Own, Port, Scheme, Path, Tick, SSL), E, (locked(retractall(starting)), throw(E))),
	start_pg,
	(memberchk(seeds(Seeds), Opts), Seeds \== [] -> actor_send('$pg', seed(Seeds)) ; true).

% One start at a time: another while a node is up or starting is refused.

reserve_start(Name) :-
	(	(node(_, _) ; starting) -> throw(error(permission_error(create, node, Name), node_start/1))
	;	assertz(starting)
	).

start_node(Name, Max, Keys, Own, Port, Scheme, Path, Tick, SSL) :-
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
			locked((
				retractall(starting),
				retractall(slot(_, _)),
				swap_facts(own(_), [own(Own)]),
				forall(sandbox_of(Keys, T1, M1, Mods1), swap_facts(sandbox_reach(T1, _, _), [sandbox_reach(T1, M1, Mods1)])),
				assertz(node(self(Name, Inc, Max, Keys, Own), info(Port, Scheme, Path, Tick, T)))
			)),
			task_send(S, '$node_go'(Ref, go))
		;	task_send(S, '$node_go'(Ref, stop)),
			catch(thread_join(T, _), _, true),
			throw(error(permission_error(modify, node, Name), node_start/1))
		)
	).

start_options(Opts, Name, Max, Keys, Own, Port, Scheme, Path, Tick, SSL) :-
	(	memberchk(peers(Ps0), Opts) ->
		must_be(list, Ps0),
		peer_entries(Ps0, 1, Ps),
		modules_unshared(Ps)
	;	Ps = none
	),
	(	memberchk(cookie(Cookie), Opts) -> cookie_arg(Cookie), Default = cookie(Cookie)
	;	Ps \== none -> Default = none
	;	throw(error(existence_error(option, cookie), node_start/1))
	),
	(	memberchk(ws_hosts(Hs), Opts) ->
		must_be(list, Hs),
		maplist(host_pattern, Hs, HPs)
	;	HPs = []
	),
	(Ps == none -> Default = cookie(Keys) ; Keys = keys(Ps, Default, HPs)),
	(	memberchk(ssl(SSL), Opts) -> must_be(list, SSL), Scheme = wss
	;	SSL = none, Scheme = ws
	),
	(	memberchk(name(Name0), Opts) ->
		(normalise_url(Name0, Name) -> true ; throw(error(domain_error(node_url, Name0), node_start/1)))
	;	true
	),
	(	memberchk(path(Path0), Opts) -> true
	;	nonvar(Name) -> url_path(Name, Path0)
	;	Path0 = '/node'
	),
	text_atom(Path0, Path1),
	(sub_atom(Path1, 0, 1, _, '/') -> Path = Path1 ; atom_concat('/', Path1, Path)),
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
	(	memberchk(seeds(Seeds), Opts) ->
		must_be(list, Seeds),
		forall(member(U, Seeds), (normalise_url(U, _) -> true ; throw(error(domain_error(node_url, U), node_start/1))))
	;	true
	),
	own_urls(Name, Aliases, Scheme, Port, Path, Own).

cookie_arg(Cookie) :-
	((atom(Cookie) ; '$string'(Cookie)) -> true ; must_be(atom, Cookie)).

% Trust...

% A node's keys: a cookie, every peer trusted under it, or keys(Peers, Default, WsHosts) from peers(Peers): each
% peer(Pattern, Cookie, Level), the first whose Pattern matches a peer's name giving its key and level, then
% Default, cookie(C) for any other peer, trusted, or none. Pattern is a node URL, normalised, or text with * for any
% run of characters, matched against the normalised name. Level is trusted, restricted(Opts) (allowed/4), or
% sandboxed(Opts), whose sandbox is named by the entry's place in the list, I.

% A module on two sandboxed entries' modules(Names) is refused, as a sent module keeps its facts in itself, so the
% two sandboxes would share them.

modules_unshared(Ps) :-
	findall(I-M, (member(peer(_, _, sandboxed(_, s(_, I, _, _, Ms))), Ps), member(M, Ms)), IMs),
	(	member(I1-M, IMs), member(I2-M, IMs), I1 \== I2 -> throw(error(permission_error(share, module, M), node_start/1))
	;	true
	).

peer_entries([], _, []).
peer_entries([E|Es], I, [P|Ps]) :-
	peer_entry(E, I, P),
	I1 is I + 1,
	peer_entries(Es, I1, Ps).

peer_entry(E, I, peer(P, Cookie, L)) :-
	(	nonvar(E), E = peer(Pattern, Cookie, Level) -> true
	;	throw(error(type_error(peer, E), node_start/1))
	),
	url_pattern(Pattern, P),
	cookie_arg(Cookie),
	level(Level, I, L).

url_pattern(Pattern, P) :-
	(	\+ ground(Pattern) -> throw(error(instantiation_error, node_start/1))
	;	url_chars(Pattern, Cs), memberchk('*', Cs) -> glob_lower(Cs, G), P = glob(G)
	;	normalise_url(Pattern, N) -> P = exact(N)
	;	throw(error(domain_error(node_url, Pattern), node_start/1))
	).

% A glob's scheme and host in lower case, as a normalised name has them; its path as it is.

glob_lower(Cs, G) :-
	(	once(append(Pre, [':','/','/'|Rest], Cs)) -> append(Pre, [':','/','/'], Head0), Tail0 = Rest
	;	Head0 = [], Tail0 = Cs
	),
	(	once(append(Auth, ['/'|Path], Tail0)) -> Tail = ['/'|Path]
	;	Auth = Tail0, Tail = []
	),
	append(Head0, Auth, Head),
	lower(Head, LHead),
	append(LHead, Tail, G).

% A restricted peer: names(Names) it may send to, monitor and look up, entry_points(PIs) it may spawn, Name/Arity
% in user or M:Name/Arity, max_spawns(N) of its spawns alive at once, 16 by default, and max_rate(R), the terms per
% second it may start, 100 by default. A sandboxed peer takes those and budget(N), the inferences an actor of its
% may run on each message, 10,000,000 by default, memory(Bytes), what one may hold, 64 MB by default, and
% modules(Names), the modules it may send, none by default. Its sandbox s(M, Tag, Budget, Memory, Modules) is the
% module '$sandbox_I' and the tag I (sandboxed/5); library(sandbox) loads with the first.

level(L, _, _) :- var(L), !, throw(error(instantiation_error, node_start/1)).
level(trusted, _, trusted) :- !.
level(restricted(Opts), _, restricted(R)) :-
	!,
	limits(Opts, restricted_opt, restricted_option, R).
level(sandboxed(Opts), I, sandboxed(R, s(M, I, Budget, Memory, Modules))) :-
	!,
	limits(Opts, sandboxed_opt, sandboxed_option, R),
	(memberchk(budget(Budget), Opts) -> true ; Budget = 10000000),
	(memberchk(memory(Memory), Opts) -> true ; Memory is 64*1024*1024),
	(memberchk(modules(Modules), Opts) -> true ; Modules = []),
	format(atom(M), "$sandbox_~d", [I]),
	use_module(library(sandbox)).
level(L, _, _) :- throw(error(domain_error(peer_level, L), node_start/1)).

limits(Opts, Check, Domain, r(Names, PIs, MaxSpawns, Rate)) :-
	must_be(list, Opts),
	forall(member(O, Opts), (call(Check, O) -> true ; throw(error(domain_error(Domain, O), node_start/1)))),
	(memberchk(names(Names), Opts) -> true ; Names = []),
	(memberchk(entry_points(PIs), Opts) -> true ; PIs = []),
	(memberchk(max_spawns(MaxSpawns), Opts) -> true ; MaxSpawns = 16),
	(memberchk(max_rate(Rate), Opts) -> true ; Rate = 100).

restricted_opt(names(Ns)) :- is_list(Ns), maplist(atom, Ns).
restricted_opt(entry_points(PIs)) :- is_list(PIs), maplist(entry_pi, PIs).
restricted_opt(max_spawns(N)) :- integer(N), N >= 0.
restricted_opt(max_rate(R)) :- number(R), R > 0.

sandboxed_opt(O) :- restricted_opt(O), !.
sandboxed_opt(budget(N)) :- integer(N), N > 0.
sandboxed_opt(memory(B)) :- integer(B), B > 0.
sandboxed_opt(modules(Ns)) :- is_list(Ns), maplist(atom, Ns).

entry_pi(M:N/A) :- !, atom(M), atom(N), integer(A), A >= 0.
entry_pi(N/A) :- atom(N), integer(A), A >= 0.

host_pattern(H, P) :-
	(	\+ ground(H) -> throw(error(instantiation_error, node_start/1))
	;	url_chars(H, Cs) -> lower(Cs, P)
	;	throw(error(domain_error(host, H), node_start/1))
	).

% peer_key(+Keys, +Name, -Cookie, -Level): the key and level for the peer named Name; fails if there is none.

peer_key(keys(Ps, Default, _), Name, Cookie, Level) :-
	!,
	(	member(peer(P, C, L), Ps), url_matches(P, Name) -> Cookie = C, Level = L
	;	Default = cookie(Cookie), Level = trusted
	).
peer_key(Cookie, _, Cookie, trusted).

url_matches(exact(U), Name) :- U == Name.
url_matches(glob(Cs), Name) :- atom_chars(Name, Ns), glob(Cs, Ns), !.

glob([], []).
glob(['*'|Ps], Ns) :- !, (glob(Ps, Ns) ; Ns = [_|Ns1], glob(['*'|Ps], Ns1)).
glob([C|Ps], [C|Ns]) :- glob(Ps, Ns).

% With peers(...), the MACs guard only the handshake, so a ws:// connection is allowed only with a loopback host or one
% ws_hosts(Patterns) names, each matched as peer patterns are; wss:// with any. With a cookie alone, any.

transport_allowed(keys(_, _, HPs), URL) :-
	!,
	atom_chars(URL, Cs),
	(	append([w,s,s,':'|_], _, Cs) -> true
	;	once(append(_, [':','/','/'|Rest], Cs)),
		(once(append(Auth, ['/'|_], Rest)) -> true ; Auth = Rest),
		host_port(Auth, Host, _),
		plain_host(HPs, Host)
	).
transport_allowed(_, _).

% A host, as characters, allowed plain ws://.

plain_host(HPs, Host) :-
	(	loopback(Host) -> true
	;	member(P, HPs), glob(P, Host) -> true
	).

loopback([l,o,c,a,l,h,o,s,t]).
loopback(['1','2','7','.'|Cs]) :- dotted(Cs, 3).
loopback(['[',':',':','1',']']).
loopback([':',':','1']).

% Cs is N decimal octets joined by dots, so 127.example.com is no loopback.

dotted(Cs, N) :-
	(	N =:= 1 -> octet(Cs)
	;	once(append(O, ['.'|Rest], Cs)), octet(O), N1 is N - 1, dotted(Rest, N1)
	).

octet(Ds) :-
	Ds \== [],
	length(Ds, L),
	L =< 3,
	forall(member(D, Ds), (D @>= '0', D @=< '9')),
	number_chars(N, Ds),
	N =< 255.

% The host of an accepted connection's peer, as http_server/2 gives it.

peer_host(Request, Host) :-
	memberchk(peer(P), Request),
	(	P = ip(A, B, C, D) -> format(atom(H), "~d.~d.~d.~d", [A, B, C, D]), atom_chars(H, Host)
	;	P = Addr:_ -> text_chars(Addr, Host0), lower(Host0, Host)
	;	text_chars(P, Host0), lower(Host0, Host)
	).

% The port a URL gives, if it gives one.

url_port(URL, Port) :-
	url_chars(URL, Cs),
	once(append(_, [':','/','/'|Rest], Cs)),
	(once(append(Auth, ['/'|_], Rest)) -> true ; Auth = Rest),
	host_port(Auth, _, PortCs),
	PortCs \== [],
	catch(number_chars(Port, PortCs), _, fail),
	integer(Port).

% The path of a normalised URL, or / if it has none.

url_path(URL, Path) :-
	atom_chars(URL, Cs),
	once(append(_, [':','/','/'|Rest], Cs)),
	(once(append(_, ['/'|P], Rest)) -> atom_chars(Path, ['/'|P]) ; Path = '/').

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
% keep their Pids, and the node's name stays, for a later node_start/1 to give again. http_stop_server/2 wakes the
% server's loop through its queue; the connection to the node's own port, which woke it when it stopped only at its
% next accept, is no longer needed.

node_stop :-
	locked(stop_registry(R)),
	(	R = stopped(info(Port, _, _, _, T), Conns, Ds) ->
		forall(member(conn(_, _, _, _, W, _), Conns), close_conn(W, close(1001, "node stopped"))),
		forall(member(D, Ds), notify_down(D)),
		http_stop_server(Port, []),
		catch((socket_client_open(localhost:Port, S, []), close(S)), _, true),
		catch(thread_join(T, _), _, true)
	;	true
	).

stop_registry(R) :-
	(	retract(node(_, Info)) ->
		findall(conn(N, I, M, WS, W, D), retract(conn(N, I, M, WS, W, D)), Conns),
		findall(Down, (member(conn(N, _, _, _, _, _), Conns), take_down(N, Down)), Ds),
		retractall(watcher(_, _, _)),
		retractall(dialled_as(_, _)),
		R = stopped(Info, Conns, Ds)
	;	R = none
	).

% A connection taken out of the registry here rather than by its reader: its writer sends a close, which the peer's
% reader takes as its node down; the peer then closes, and this one's reader closes its side.

close_conn(W, Close) :-
	catch(task_send(W, Close), _, true).

% Node down: the node_monitor/1 watchers of a connection, and the links and monitors between local actors and the
% peer's, are taken under the lock in the same step as the connection, so none made on a newer one is touched, and
% are told after it: nodedown(Node), noconnection for a link, down(Ref, Pid, noconnection) for a monitor, and down to
% a caller waiting on a spawn or whereis. Each counts in downs/2 first, for send_current/4. A restricted peer's
% spawns not yet made give back their places, as the count makes node_spawn/7 refuse them.

take_down(Name, down(Ws, Links, Downs, Ps)) :-
	count_down(Name),
	retractall(spawned_by(Name, pending(_))),
	take_watchers(Name, Ws),
	findall(C-Ref, retract(pending(Ref, Name, C, _)), Ps),
	retractall(abandoned(_, Name, _, _)),
	actors:'$actor_node_facts'(Name, Links, Downs).

% The new count goes in before the old comes out, so downs_of/2, read without the lock, never sees none.

count_down(Name) :-
	downs_of(Name, N0),
	N is N0 + 1,
	assertz(downs(Name, N)),
	ignore(retract(downs(Name, N0))).

downs_of(Name, N) :-
	(downs(Name, N0) -> N = N0 ; N = 0).

take_watchers(Name, Ws) :-
	findall(T-Node, retract(watcher(Name, T, Node)), Ws0),
	findall(T-Name, all_watcher(T), As),
	append(Ws0, As, Ws).

notify_down(none).
notify_down(down(Ws, Links, Downs, Ps)) :-
	forall(member(T-Node, Ws), catch(task_send(T, nodedown(Node)), error(_, _), true)),
	forall(member(L-P, Links), catch(actors:'$actor_signal'(L, P, noconnection), error(_, _), true)),
	forall(member(W-Ref-P, Downs), catch(task_send(W, down(Ref, P, noconnection)), error(_, _), true)),
	forall(member(C-Ref, Ps), reply(C, Ref, down)).

% monitor_nodes(+Flag), as Erlang's net_kernel:monitor_nodes/1: with true, the caller is sent nodeup(Name) as each
% connection comes up and nodedown(Name) as each goes, Name being the peer's own name; with false, no longer. A
% duplicate swapped for another is neither.

monitor_nodes(Flag) :-
	must_be(boolean, Flag),
	task_self(Me),
	(	Flag == true -> locked((all_watcher(Me) -> true ; assertz(all_watcher(Me))))
	;	locked(retractall(all_watcher(Me)))
	).

notify_up(Name) :-
	forall(all_watcher(T), (catch(task_send(T, nodeup(Name)), error(_, _), locked(retractall(all_watcher(T)))) -> true ; true)).

node_self(Name) :- '$node_name'(Name).

nodes(Names) :- findall(N, conn(N, _, _, _, _, _), Ns), list_to_set(Ns, Names).	% two for a moment in a swap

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
	locked(take_conn(Node, C, D)),
	(C = conn(_, _, _, _, W, _) -> close_conn(W, close(1000, "disconnect")), notify_down(D) ; true).

take_conn(Node, C, D) :-
	(	current_conn(Node, C0) ->
		retract(C0),
		C0 = conn(Name, _, _, _, _, _),
		take_down(Name, D),
		C = C0
	;	C = none,
		D = none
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

% connect(+Node, +Within, -Result): ok(Conn) with a connection to Node, dialling it first if there is none, or
% refused(Why), or timeout if Within seconds, less than the handshake's, ran out first (actor_call/4). With Within none
% there is no dial.

connect(Node, R) :- connect(Node, infinite, R).

connect(Node, Within, R) :-
	(	conn_of(Node, C) -> R = ok(C)
	;	\+ node(_, _) -> R = refused(not_started)
	;	normalise_url(Node, N) ->
		(	conn_of(N, C) -> R = ok(C)
		;	Within == none -> R = refused(closed)
		;	dial_wait(N, Within, D),
			(	D \== ok -> R = D
			;	conn_of(N, C) -> R = ok(C)
			;	R = refused(closed)
			)
		)
	;	R = refused(bad_url)
	).

% current_conn(+Node, -Conn): the connection to Node, given as it was dialled or not normalised; no dial.

current_conn(Node, C) :-
	(conn_of(Node, C) -> true ; normalise_url(Node, N), conn_of(N, C)).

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
% '$node_dialed'(Ref, R), parked if it is a task, for the handshake's time or Within if less. One that gives up takes
% itself off the list, or if the dial has taken the list already, its answer is on the way.

dial_wait(N, Within, R) :-
	next_ref(Ref),
	task_self(Me),
	locked(join_dial(N, Me-Ref, Start)),
	(	Start == up -> R = ok
	;	(	Start == new ->
			catch(thread_create(webnodes:dialler(N), _, [detached(true)]), E, (locked(take_dial(N, Ws)), wake(Ws, refused(error(E)))))
		;	true
		),
		handshake_seconds(H),
		(	number(Within), Within < H -> Secs is max(0, Within), Out = timeout
		;	Secs = H, Out = refused(timeout)
		),
		(	task_recv('$node_dialed'(Ref, R0), [timeout(Secs)]) -> R = R0
		;	locked(leave_dial(N, Me-Ref, Left)),
			(Left == true -> R = Out ; task_recv('$node_dialed'(Ref, R), []))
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
	(	R = ok(WS, peer(Name, Inc, Max)) -> connection_up(Name, Inc, Max, WS, true, none, Tick, N)
	;	R = refused(known(Name, Inc)) ->
		catch(confirm(N, Name, Inc, R0), E, R0 = refused(error(E))),
		locked(known_as(N, Name, R0, Ws, R1)),
		wake(Ws, R1)
	;	locked(take_dial(N, Ws)),
		wake(Ws, R)
	).

% A dial that found the peer it reached already connected, or its handshake acked, its incarnation the same: once
% that connection is registered, and if U isn't the peer's name, the peer is asked over it whether U is one of its own,
% as the challenge isn't signed. ok, or refused(Why).

confirm(U, Name, Inc, R) :-
	handshake_seconds(Secs),
	task_self(Me),
	next_ref(Ref),
	locked(join_acked(Name, Inc, Me-Ref, J)),
	(	J == joined, \+ task_recv('$node_dialed'(Ref, _), [timeout(Secs)]) -> R = refused(timeout)
	;	\+ conn(Name, Inc, _, _, _, _) -> R = refused(closed)
	;	U == Name -> R = ok
	;	catch(call_with_time_limit(Secs, request(Name, url, Q, url(Q, U), node_connect/1, A)),
			error(time_limit_exceeded(_, _), _), A = timeout),
		(	A == yes -> R = ok
		;	A == no -> R = refused(not_this_node(U))
		;	A == timeout -> R = refused(timeout)
		;	R = refused(closed)
		)
	).

join_acked(Name, Inc, W, J) :-
	(	\+ conn(Name, Inc, _, _, _, _), acked(Name, Inc, WS) -> assertz(joined(WS, [W])), J = joined
	;	J = now
	).

% The dial's waiters are woken with its answer, and on ok the URL is recorded as reaching the peer.

known_as(U, Name, R0, Ws, R) :-
	take_dial(U, Ws),
	(	\+ node(_, _) -> R = refused(not_started)
	;	R0 == ok ->
		(U \== Name, \+ dialled_as(U, Name) -> retractall(dialled_as(U, _)), assertz(dialled_as(U, Name)) ; true),
		R = ok
	;	R = R0
	).

% A connection through its handshake, on its reader's thread: its writer is made, then it is registered by
% register/10 and its waiters woken. One made as the node stops, or that gets no writer, is closed. D0 is node down's
% count for the peer once it is registered, so the reader can tell a node down since. Since is the count of
% registrations as an accepted handshake began, or none for a dial. An accepted one's waiters are dials that joined it.

connection_up(Name, Inc, Max, WS, Dialler, Since, Tick, U) :-
	(	new_writer(WS, Tick, W) ->
		locked((register(Name, Inc, Max, WS, W, Dialler, Since, U, Reg, Ws), downs_of(Name, D0))),
		(Reg == stopped -> wake(Ws, refused(not_started)) ; wake(Ws, ok)),
		(	Reg == stopped ->
			catch(task_cancel(W), _, true),
			end(WS, stopped)
		;	(	Reg = replaced(Old, D) ->
				close_conn(Old, close(1000, "replaced")),
				notify_down(D),
				notify_up(Name)
			;	Reg = duplicate(Drop) ->
				close_conn(Drop, close(1000, "duplicate"))
			;	notify_up(Name)
			),
			level_of(Name, Level),
			reader(Name, Inc, D0, WS, W, Tick, Level)
		)
	;	locked(take_waiters(U, WS, Ws)),
		wake(Ws, refused(no_writer)),
		end(WS, error(no_writer))
	).

% The connection rule, applied by each side as its own side of a handshake completes. With no other connection to
% the peer, this one is registered (ok). Another with the same incarnation of the peer, dialled by the other node,
% means both dialled at once with both handshakes past the challenge, as most stop there (below): both sides keep
% the one dialled by the node whose name is greater in standard order, and close the other with duplicate and no
% node down, so it is dropped here (duplicate(W)) or replaces the other (duplicate(Old)); a close read here first
% waits for this one (swap_wait/3). Otherwise the peer restarted, or gave the other up as after node_disconnect/1
% with its close not yet read here, and the other goes down with node down's rules (replaced). A dialler holding a
% connection to the incarnation it reaches, or a handshake from it acked, stops at the challenge (confirm/4), as
% does one with another of its dials past the challenge, to dial again for a fresh one once that one ends, unless
% that one's connection is in (dial/3); so one that dialled has given the other up: if this node dialled the other,
% and registered it before its challenge to this one (Since), the other is given up too, as in both dialling at once
% it was registered after. A URL dialled is recorded as reaching the peer, in place of any it reached before; the
% waiters are a dial's own and the dials that joined the handshake. Readers without the lock take no connection as
% node down: in a duplicate swap the new one goes in before the old comes out, so there is always one; one that goes
% down comes out before its count is raised, as before.

register(Name, Inc, Max, WS, W, Dialler, Since, U, Reg, Ws) :-
	(	\+ node(_, _) -> Reg = stopped
	;	conn(Name, OldInc, _, _, Old, OldDialler) ->
		(	OldInc == Inc, OldDialler \== Dialler, \+ given_up(Dialler, Name, Since) ->
			node(self(Me, _, _, _, _), _),
			(Me @> Name -> Keep = true ; Keep = false),
			(Dialler == Keep -> Reg = duplicate(Old) ; Reg = duplicate(W))
		;	retract(conn(Name, _, _, _, Old, _)),
			take_down(Name, D),
			Reg = replaced(Old, D)
		)
	;	Reg = ok
	),
	(	Reg == stopped -> true
	;	Reg == duplicate(W) -> true
	;	assertz(conn(Name, Inc, Max, WS, W, Dialler)),
		(Reg = duplicate(Old) -> retract(conn(Name, _, _, _, Old, _)) ; true),
		registered_now(N0),
		N is N0 + 1,
		retractall(registered(_)),
		assertz(registered(N)),
		retractall(conn_seq(Name, _)),
		assertz(conn_seq(Name, N))
	),
	take_waiters(U, WS, Ws),
	(	nonvar(U), U \== Name, Reg \== stopped, \+ dialled_as(U, Name) ->
		retractall(dialled_as(U, _)),
		assertz(dialled_as(U, Name))
	;	true
	).

given_up(false, Name, Since) :-
	integer(Since),
	conn_seq(Name, N),
	N =< Since.

registered_now(N) :-
	(registered(N0) -> N = N0 ; N = 0).

take_acked(WS, Ws) :-
	retractall(acked(_, _, WS)),
	retractall(dial_past(_, _, WS)),
	findall(W, (retract(joined(WS, Ws0)), member(W, Ws0)), Ws).

take_waiters(U, WS, Ws) :-
	take_acked(WS, Wa),
	(nonvar(U) -> take_dial(U, Wd), append(Wd, Wa, Ws) ; Ws = Wa).

unacked(WS, Why) :-
	locked(take_acked(WS, Ws)),
	wake(Ws, refused(Why)).

% The reader, the connection's only one: it acts on each term, and after the handshake it never writes. A close, end
% of file, a read error or too long with nothing read end the connection: its own Tick seconds at first, and the
% longer of that and the peer's tick once the peer's first tick(Ms) says what that is. C is c(Name, Inc, Own, D0): the
% peer's name and incarnation, this node's own URLs, and node down's count for the peer as the connection came up.
% Level is the peer's, trusted, restricted(R) or sandboxed(R, S), and a term a restricted or sandboxed peer may not
% send is refused (allowed/4). The dialect isn't checked: tpl-node.1 has no term that tpl-node.2 reads otherwise.

reader(Name, Inc, D0, WS, W, Tick, Level) :-
	(own(Own) -> true ; Own = []),
	catch(set_stream(WS, timeout(Tick)), _, true),
	catch(read_loop(WS, c(Name, Inc, Own, D0), Level, Tick, Tick, Why), E, Why = error(E)),
	conn_ended(Name, WS, W, Why).

read_loop(WS, C, Level, Tick, Wait, Why) :-
	catch(read_frame(WS, M), E, M = error(E)),
	(	M = term(T) ->
		act(T, C, Level, WS, Tick, Wait, Wait1),
		read_loop(WS, C, Level, Tick, Wait1, Why)
	;	Why = M
	).

act(tick(Ms), _, _, WS, Tick, Wait, Wait1) :-
	!,
	(	integer(Ms), Ms > 0, Wait1 is max(Tick, Ms / 1000), Wait1 =\= Wait ->
		catch(set_stream(WS, timeout(Wait1)), _, true)
	;	Wait1 = Wait
	).
act(T, C, Level, _, _, Wait, Wait) :-
	(Level == trusted -> T1 = T ; catch(allowed(Level, T, C, T1), error(_, _), fail)),
	!,
	act_on(T1, C).
act(_, _, _, _, _, Wait, Wait).

act_on(send(To, Msg), c(Name, _, Own, _)) :- !, deliver(To, Msg, Own, Name).
act_on(T, C) :-
	catch(control(T, C), error(_, _), true),
	!.
act_on(_, _).		% what a later dialect might send

% The level of the peer named Name, as its key gave it.

level_of(Name, Level) :-
	(	node(self(_, _, _, Keys, _), _), peer_key(Keys, Name, _, L) -> Level = L
	;	Level = trusted
	).

% allowed(+Level, +T, +C, -T1): what a restricted or sandboxed peer may send, and T1, the term to act on. A term it
% starts counts against its rate, past which it is dropped. A restricted peer may send to, monitor and look up the
% names on its list, and the actors it spawned; spawn its entry points, with no options but link(true), monitor(Ref)
% and trap_exit(true), up to max_spawns at once; and answer, unlink, and end the links and monitors this node made. A
% refused term is dropped, or answered as the far side expects: noproc to a link or a monitor, permission_error to a
% spawn, a whereis or code. It may not exit, kill, send code or ask a supervisor to start or stop a child, which would
% run any goal as this node's code, nor send what would pass for the library's own messages (may_send/4), as a reply
% to a call one of this node's actors waits on. A sandboxed peer may do the same, spawn more and send the modules on its list
% (sandboxed/5).

allowed(restricted(R), T, C, T) :-
	restricted(T, R, C).
allowed(sandboxed(R, S), T, C, T1) :-
	sandboxed(T, R, S, C, T1).

% A sandboxed peer's spawn: an entry point as for a restricted peer, and any other goal safe_goal/1 passes in the
% sandbox's module, run there. Either way the actor runs under the sandbox's tag and limits (in_sandbox/4), and so
% does each it makes. A spawn with code(Hashes) whose modules this node lacks is answered need_code(Missing) first,
% so the goal is checked with them loaded; each must be on modules(Names). Its texts go to the sandbox's thread
% (load_code/5). Other terms are a restricted peer's.

sandboxed(spawn(Ref, From0, Goal, Opts), R, S, c(Name, Inc, _, _), spawn(Ref, From0, webnodes:in_sandbox(Tag, B, Mem, G), Opts)) :-
	!,
	S = s(_, Tag, B, Mem, Mods),
	within_rate(R),
	ground(Ref),
	peer_pid(From0, Name, _),
	(	code_needed(Opts, Mods, N) -> answer(Name, Inc, spawned(Ref), N), fail
	;	true
	),
	may_spawn(Goal, Opts, R, S, Name, Ref, G, Why),
	(	Why == ok -> true
	;	answer(Name, Inc, spawned(Ref), error(error(Why, actor_spawn/3))),
		fail
	).
sandboxed(code(Ref, From0, Texts), R, _, _, code(Ref, From0, Texts)) :-
	!,
	within_rate(R).
sandboxed(T, R, _, C, T) :-
	restricted(T, R, C).

% need_code(Missing) or the error for a sandboxed spawn with code(Hashes) whose modules this node lacks; fails if it
% lacks none, or has no such option.

code_needed(Opts, Mods, N) :-
	is_list(Opts),
	memberchk(code(Hs), Opts),
	catch((sandboxed_code_list(Hs, Mods), locked(code_missing(Hs, Missing))), E, true),
	(	nonvar(E) -> N = error(E)
	;	Missing == [] -> fail
	;	N = need_code(Missing)
	).

% A sandboxed spawn's code(Hashes), checked before the lock is taken for code_missing/2, so a long list can't hold
% '$webnodes': no more entries than its entry's modules(Names), each well formed and on that list.

sandboxed_code_list(Hs, Mods) :-
	length(Mods, Max),
	(	'$skip_list'(N, Hs, T), T == [], N =< Max -> true
	;	throw(error(domain_error(code_option, Hs), actor_spawn/3))
	),
	code_shape(Hs),
	(	member(M-_, Hs), \+ memberchk(M, Mods) -> throw(error(permission_error(load, code, M), actor_spawn/3))
	;	true
	).

% An actor of a sandbox: the tag, its budget for each message it takes and its memory go on before any of the peer's
% code runs, and no code can take them off. Past either limit the actor is ended.

in_sandbox(Tag, Budget, Memory, G) :-
	'$task_sandbox'(Tag),
	'$task_limits'(Budget, Memory),
	call(G).

restricted(send(To, Msg), R, c(Name, _, Own, _)) :- !, within_rate(R), may_reach(To, R, Name, Own), may_send(Msg, To, Name, Own).
restricted(link(From0, To), R, c(Name, Inc, _, _)) :-
	!,
	within_rate(R),
	peer_pid(From0, Name, From),
	answer(Name, Inc, link_exit(To, From), noproc),
	fail.
restricted(monitor(Ref, _, To), R, c(Name, Inc, Own, _)) :-
	!,
	within_rate(R),
	(	may_reach(To, R, Name, Own) -> true
	;	answer(Name, Inc, down(Ref, To), noproc),
		fail
	).
restricted(whereis(Ref, _, X), R, c(Name, Inc, _, _)) :-
	!,
	within_rate(R),
	R = r(Names, _, _, _),
	(	atom(X), memberchk(X, Names) -> true
	;	answer(Name, Inc, whereis_reply(Ref), error(error(permission_error(access, actor, X), actor_whereis/2))),
		fail
	).
restricted(spawn(Ref, From0, Goal, Opts), R, c(Name, Inc, _, _)) :-
	!,
	within_rate(R),
	ground(Ref),
	peer_pid(From0, Name, _),
	may_spawn(Goal, Opts, R, none, Name, Ref, _, Why),
	(	Why == ok -> true
	;	answer(Name, Inc, spawned(Ref), error(error(Why, actor_spawn/3))),
		fail
	).
restricted(url(_, _), R, _) :- !, within_rate(R).
restricted(code(Ref, _, Texts), R, c(Name, Inc, _, _)) :-
	!,
	within_rate(R),
	ground(Ref),
	(nonvar(Texts), Texts = [T|_], nonvar(T), T = code(M, _, _), atom(M) -> true ; M = code),
	answer(Name, Inc, code_reply(Ref), error(error(permission_error(load, code, M), actor_spawn/3))),
	fail.
restricted(T, _, _) :- answer_term(T).

answer_term(unlink(_, _)).
answer_term(link_exit(_, _, _)).
answer_term(demonitor(_, _)).
answer_term(down(_, _, _)).
answer_term(spawned(_, _)).
answer_term(whereis_reply(_, _)).
answer_term(url_reply(_, _)).
answer_term(code_reply(_, _)).

% A message a restricted or sandboxed peer may send ('$actor_msg_kind'/2): a call whose reply goes to its own actor,
% and an answer only to an actor whose call or monitor is on one of the peer's actors under that Ref.

may_send(Msg, To, Name, Own) :-
	actors:'$actor_msg_kind'(Msg, K),
	(	K == plain -> true
	;	K = call(P) -> nonvar(P), P = Id@N, integer(Id), N == Name
	;	K = answer(Ref) -> ground(Ref), here(To, Own, Pid), actors:'$actor_watch'(Pid, _@N, Ref), N == Name
	).

% A Pid this node holds that the restricted peer may reach: a registered name on its list, or an actor it spawned or, for
% a sandboxed peer, one those spawned.

may_reach(X@N, r(Names, _, _, _), Name, Own) :-
	atom(N),
	memberchk(N, Own),
	(	atom(X) -> memberchk(X, Names)
	;	integer(X), spawned_by(Name, X)
	).

% A spawn from a restricted or sandboxed peer, ok or why not: the options allowed, an entry point or, from a sandboxed
% peer, a goal safe_goal/1 passes in its sandbox's module (S, none for a restricted peer), and room under max_spawns,
% a place in which is held as pending(Ref) till node_spawn/7 has made it or node down for the peer, which a spawn
% still queued then won't outlive, drops it. G is what a sandboxed peer's actor runs: an entry point in user, as the
% node's own code, and another goal in the sandbox's module.

may_spawn(Goal, Opts, r(_, PIs, Max, _), S, Name, Ref, G, Why) :-
	(	\+ is_list(Opts) -> Why = domain_error(spawn_options, Opts)
	;	member(O, Opts), \+ spawn_opt(O), \+ (S \== none, nonvar(O), O = code(_)) -> Why = permission_error(spawn, option, O)
	;	\+ goal_pi(Goal, _) -> Why = type_error(callable, Goal)
	;	goal_pi(Goal, PI),
		(	entry_point(PI, PIs) -> G = user:Goal, spawn_room(Name, Ref, Max, Why)
		;	S == none -> Why = permission_error(spawn, entry_point, PI)
		;	S = s(M, _, _, _, _),
			safe_spawn(S, Goal, Safe),
			(Safe == ok -> G = M:Goal, spawn_room(Name, Ref, Max, Why) ; Why = Safe)
		)
	).

spawn_room(Name, Ref, Max, Why) :-
	(locked(spawn_room(Name, Ref, Max)) -> Why = ok ; Why = resource_error(max_spawns)).

% ok if Goal passes safe_goal/1 in the sandbox's module M, else the check's error. M is made at the first spawn, as a
% sandbox's module, whose database builtins see only its own predicates: the check lets a goal retract and read
% facts in its own module, and in another module that would reach user's. It imports library(actors), whose
% predicates the check passes only here or in a sandbox's task (sandbox_checking/0). The check is on a copy, so
% nothing it binds reaches the goal, and enters only the modules a sandbox may reach (sandbox_reach/2).

safe_spawn(s(M, T, _, _, Mods), Goal, Why) :-
	locked(sandbox_module(M, T)),
	copy_term(Goal, G),
	setup_call_cleanup(
		nb_setval('$webnodes_checking', reach(M, Mods)),
		catch((sandbox:safe_goal(M:G) -> Why = ok ; Why = permission_error(call, sandboxed, Goal)), error(E, _), Why = E),
		nb_setval('$webnodes_checking', false)).

sandbox_module(M, T) :-
	'$sandbox_module'(M, T),
	(predicate_property(M:actor_send(_, _), imported_from(actors)) -> true ; M:use_module(library(actors))).

sandbox_checking :-
	(	nb_current('$webnodes_checking', reach(_, _)) -> true
	;	'$task_sandbox'(Tag), Tag \== 0
	).

% A sandbox reaches its own module, the modules on its entry's modules(Names), system's builtins, and a library's
% module that keeps no dynamic predicate: not the node's own modules, another sandbox's, or a library holding the
% node's state, such as this one's nodes and groups or library(http/http_dispatch)'s handlers. Checked while a
% sandbox's goal or text is, and when a sandboxed actor's safe_call/1 checks a goal built as it runs, by its tag, even
% in its death path; with no record for the tag, its own module alone. Nor does it reach library(freeze) or
% library(when), whatever its entry lists: a goal either holds would run when a variable is bound, which the node's
% own code may do inside a block that holds off the sandbox's limits and a kill.

:- multifile(sandbox:refused_module/1).

sandbox:refused_module(M) :-
	webnodes:sandbox_reach(Own, Mods),
	\+ webnodes:reachable(M, Own, Mods).

sandbox_reach(Own, Mods) :-
	(	nb_current('$webnodes_checking', reach(Own, Mods)) -> true
	;	'$task_sandbox'(Tag),
		Tag \== 0,
		(	sandbox_reach(Tag, Own, Mods) -> true
		;	format(atom(Own), '$sandbox_~d', [Tag]),
			Mods = []
		)
	).

sandbox_of(keys(Ps, _, _), T, M, Mods) :-
	is_list(Ps),
	member(peer(_, _, sandboxed(_, s(M, T, _, _, Mods))), Ps).

reachable(M, Own, Mods) :-
	(	M == Own -> true
	;	M == system -> true
	;	wakes_goals(M) -> fail
	;	memberchk(M, Mods) -> true
	;	M \== sandbox,
		'$stateless_library'(M)
	).

wakes_goals(freeze).
wakes_goals(when).

% The actor predicates a sandboxed goal may call: library(actors) checks each target as it runs ('$actor_may'/3), and
% a spawn's goal is checked as a goal. Declared only while a sandboxed spawn or text is checked, or a goal built at
% run time in a sandbox's task, so no other use of library(sandbox) in this process passes them.

:- multifile(sandbox:safe_primitive/1).
:- multifile(sandbox:safe_meta_predicate/1).

sandbox:safe_primitive(actors:G) :-
	webnodes:sandbox_checking,
	webnodes:sandbox_actor_primitive(G).

sandbox:safe_meta_predicate(actors:actor_spawn/A) :-
	webnodes:sandbox_checking,
	(A == 2 ; A == 3).

sandbox_actor_primitive(actor_self(_)).
sandbox_actor_primitive(actor_recv(_)).
sandbox_actor_primitive(actor_recv(_, _)).
sandbox_actor_primitive(actor_send(_, _)).
sandbox_actor_primitive(actor_call(_, _, _)).
sandbox_actor_primitive(actor_call(_, _, _, _)).
sandbox_actor_primitive(actor_reply(_, _)).
sandbox_actor_primitive(actor_send_after(_, _, _, _)).
sandbox_actor_primitive(actor_cancel_timer(_)).
sandbox_actor_primitive(actor_link(_)).
sandbox_actor_primitive(actor_unlink(_)).
sandbox_actor_primitive(actor_monitor(_, _)).
sandbox_actor_primitive(actor_demonitor(_)).
sandbox_actor_primitive(actor_demonitor(_, _)).
sandbox_actor_primitive(actor_exit(_, _)).

% For library(actors)' checks of an actor of the sandbox tagged Tag ('$actor_may'/3): a name on its entry's list but
% '$pg', which is there for the peer's own group actor, and takes a local actor's messages as this node's; a
% connected peer of its entry; and a place under its peer's max_spawns for a spawn, held under Key and given to the
% new actor or back. Its peer is the one whose spawn, or whose spawn's spawn, made it (spawned_by/2). The new actor,
% held till then, is recorded before its place is given back, so the count is one high meanwhile, never low. A place
% given back is one, so a Ref or Key held twice takes two.

sandbox_hook(name(Tag, N)) :-
	N \== '$pg',
	sandbox_entry(Tag, r(Names, _, _, _)),
	memberchk(N, Names).
sandbox_hook(peer(Tag, Node)) :-
	conn(Node, _, _, _, _, _),
	level_of(Node, sandboxed(_, s(_, T, _, _, _))),
	T == Tag.
sandbox_hook(room(Tag, Me, Key)) :-
	locked(sandbox_room(Tag, Me, Key)).
sandbox_hook(made(Key, Me, Id)) :-
	(spawned_by(Name, Me) -> assertz(spawned_by(Name, Id)) ; true),
	give_back(Key, Me).
sandbox_hook(release(Key, Me)) :-
	give_back(Key, Me).

give_back(Key, Me) :-
	(spawned_by(Name, Me) -> locked(ignore(retract(spawned_by(Name, pending(Key))))) ; true).

sandbox_entry(Tag, R) :-
	node(self(_, _, _, keys(Ps, _, _), _), _),
	member(peer(_, _, sandboxed(R, s(_, T, _, _, _))), Ps),
	T == Tag,
	!.

sandbox_room(Tag, Me, Key) :-
	spawned_by(Name, Me),
	!,
	level_of(Name, sandboxed(r(_, _, Max, _), s(_, T, _, _, _))),
	T == Tag,
	spawn_room(Name, Key, Max).

spawn_opt(O) :- var(O), !, fail.
spawn_opt(link(true)).
spawn_opt(monitor(R)) :- ground(R).
spawn_opt(trap_exit(true)).

goal_pi(Goal, PI) :-
	(nonvar(Goal), Goal = M:G -> true ; M = user, G = Goal),
	atom(M),
	callable(G),
	G \= _:_,
	functor(G, F, A),
	(M == user -> PI = F/A ; PI = M:F/A).

entry_point(PI, PIs) :- memberchk(PI, PIs), !.
entry_point(F/A, PIs) :- memberchk(user:F/A, PIs).

spawn_room(Name, Ref, Max) :-
	forall((spawned_by(Name, Id), integer(Id), \+ '$task_alive'(Id)), retract(spawned_by(Name, Id))),
	findall(x, spawned_by(Name, _), Xs),
	length(Xs, N),
	N < Max,
	assertz(spawned_by(Name, pending(Ref))).

% A token bucket per reader, R terms a second and as many at once.

within_rate(r(_, _, _, Rate)) :-
	'$monotonic_time'(Now),
	(nb_current('$node_rate', B0-T0) -> true ; B0 = Rate, T0 = Now),
	B1 is min(Rate, B0 + (Now - T0) * Rate),
	(	B1 >= 1 -> B is B1 - 1, nb_setval('$node_rate', B-Now)
	;	nb_setval('$node_rate', B1-Now),
		fail
	).

% A send to this node: to a task id, or to a name, dropped if nobody holds it, as Erlang's {Name, Node} ! Msg is. One
% naming another node is dropped too. The group actor is given the connection's name with each, as '$pg_from'(Name, Msg).

deliver(To, Msg, Own, Name) :-
	here(To, Own, Pid),
	!,
	(To = '$pg'@_ -> M = '$pg_from'(Name, Msg) ; M = Msg),
	catch(task_send(Pid, M), error(_, _), true).
deliver(_, _, _, _).

% here(+Pid, +Own, -Id): Pid is an actor of this node, Id@N or Name@N with N one of its URLs, and Id its task id.
% here_id/3 takes only Id@N, as a link needs.

here(X@N, Own, Pid) :-
	atom(N),
	memberchk(N, Own),
	(integer(X) -> Pid = X ; atom(X), actors:'$actor_name'(X, Pid)).

here_id(X@N, Own, X) :-
	integer(X),
	atom(N),
	memberchk(N, Own).

% A Pid of the peer's actor as the peer sent it, Id@_, named by the peer's name, as node down looks its facts up by.

peer_pid(Id@_, Name, Id@Name) :-
	integer(Id).

% Control terms, each from the peer's actor From on this node's To. A link or a monitor is recorded before To is
% checked; if To has gone, a writer answers noproc (answer/4), as the reader never writes. A link_exit or a down is
% applied only if its link or watch is still there. A reason from the peer must be bound, as actor_exit/2's is, and
% an error it answers, which the caller raises, an error/2 catch/3 can take (peer_ball/1). A spawn's goal is called as
% sent, so one that isn't callable dies as a local spawn's does; any spawn with a ground Ref is answered.

control(link(From0, To), c(Name, Inc, Own, D0)) :-
	peer_pid(From0, Name, From),
	(	here_id(To, Own, Pid), locked(since(Name, D0, actors:'$actor_link_from'(Pid, From))) -> true
	;	answer(Name, Inc, link_exit(To, From), noproc)
	).
control(unlink(From0, To), c(Name, _, Own, _)) :-
	peer_pid(From0, Name, From),
	here_id(To, Own, Pid),
	retractall(actors:'$actor_link'(Pid, From)).
control(link_exit(From0, To, R), c(Name, _, Own, _)) :-
	peer_reason(R),
	peer_pid(From0, Name, From),
	here_id(To, Own, Pid),
	actors:'$actor_link_exit'(Pid, From, R).
control(exit(From0, To, R), c(Name, _, Own, _)) :-
	peer_reason(R),
	peer_pid(From0, Name, From),
	here(To, Own, Pid),
	actors:'$actor_signal'(Pid, From, R).
control(kill(From0, To, R), c(Name, _, Own, _)) :-
	peer_reason(R),
	peer_pid(From0, Name, From),
	here(To, Own, Pid),
	actors:'$actor_kill'(Pid, From, R).
control(monitor(Ref, From0, To), c(Name, Inc, Own, D0)) :-
	peer_pid(From0, Name, From),
	(	here(To, Own, Pid), locked(since(Name, D0, actors:'$actor_monitor_from'(Pid, Ref, From))) -> true
	;	answer(Name, Inc, down(Ref, To), noproc)
	).
control(demonitor(Ref, _), c(Name, _, _, _)) :-
	retractall(actors:'$actor_monitor'(_, Ref, _@Name)).
control(down(Ref, _, R), c(Name, _, _, _)) :-
	peer_reason(R),
	actors:'$actor_down'(Ref, _@Name, R).
control(spawn(Ref, From0, Goal, Opts), c(Name, Inc, _, D0)) :-
	ground(Ref),
	peer_pid(From0, Name, From),
	(	is_list(Opts), (memberchk(monitor(MRef), Opts) -> ground(MRef) ; true) ->
		catch(spawn_on_node(spawn(Name, Inc, D0, Ref, From, Goal, Opts)), E,
			(locked(ignore(retract(spawned_by(Name, pending(Ref))))), answer(Name, Inc, spawned(Ref), error(E))))
	;	answer(Name, Inc, spawned(Ref), error(error(domain_error(spawn_options, Opts), actor_spawn/3)))
	).
control(spawned(Ref, R), c(Name, _, _, D0)) :-
	nonvar(R),
	(	retract(pending(Ref, Name, Caller, spawn(Link, MRef))) ->
		(	R = ok(P0), peer_pid(P0, Name, Pid) -> spawn_done(Caller, Ref, Pid, Link, MRef, Name, D0)
		;	R = error(E), peer_ball(E) -> reply(Caller, Ref, error(E))
		;	R = need_code(Ms), ground(Ms) -> reply(Caller, Ref, need_code(Ms))
		;	reply(Caller, Ref, down)
		)
	;	retract(abandoned(Ref, Name, Caller, spawn(Link, MRef))),
		R = ok(P0),
		peer_pid(P0, Name, Pid),
		'$actor_pid'(Caller, CP),
		(Link == true -> owed(Pid, link_exit(CP, Pid), abandoned) ; true),
		(nonvar(MRef) -> owed(Pid, demonitor(MRef, Pid)) ; true)
	).
control(whereis(Ref, _, X), c(Name, Inc, _, _)) :-
	ground(Ref),
	atom(X),
	(actors:'$actor_whereis'(X, P) -> R = P ; R = none),
	answer(Name, Inc, whereis_reply(Ref), R).
control(whereis_reply(Ref, R0), c(Name, _, _, _)) :-
	nonvar(R0),
	(	retract(pending(Ref, Name, Caller, whereis)) ->
		(	peer_pid(R0, Name, P) -> R = ok(P)
		;	R0 = error(E), peer_ball(E) -> R = error(E)
		;	R = none
		),
		reply(Caller, Ref, R)
	;	retract(abandoned(Ref, Name, _, whereis))
	).
control(url(Ref, U), c(Name, Inc, Own, _)) :-
	ground(Ref),
	atom(U),
	(normalise_url(U, NU), memberchk(NU, Own) -> R = yes ; R = no),
	answer(Name, Inc, url_reply(Ref), R).
control(url_reply(Ref, R), c(Name, _, _, _)) :-
	nonvar(R),
	(	retract(pending(Ref, Name, Caller, url)) -> reply(Caller, Ref, R)
	;	retract(abandoned(Ref, Name, _, url))
	).
control(code(Ref, From0, Texts), c(Name, Inc, _, _)) :-
	ground(Ref),
	peer_pid(From0, Name, _),
	level_of(Name, L),
	spawn_on_node(load(Name, Inc, Ref, Texts, L)).
control(code_reply(Ref, R0), c(Name, _, _, _)) :-
	nonvar(R0),
	(R0 == ok -> R = ok ; R0 = error(E), peer_ball(E) -> R = R0 ; R = down),
	(	retract(pending(Ref, Name, Caller, code)) -> reply(Caller, Ref, R)
	;	retract(abandoned(Ref, Name, _, code))
	).

% An error a peer's answer gives, for the caller to raise: error(F, C), but not the abort or unwind that catch/3 lets
% by, which would end the caller whatever it catches. A reason is any bound term but exception(B) of such a ball, which
% '$actor_started'/2 raises; no actor ends so, as its own catch/3 lets the ball by too.

peer_ball(E) :-
	nonvar(E),
	E = error(F, _),
	nonvar(F),
	\+ control_ball(E).

peer_reason(R) :-
	nonvar(R),
	\+ (R = exception(B), control_ball(B)).

control_ball(B) :-
	nonvar(B),
	(	actors:'$actor_cancel_ball'(B) -> true
	;	B = error(F, _), nonvar(F), functor(F, unwind, _)
	).

% A link or monitor for the peer's actor goes in, under the lock, only if node down hasn't run for the peer since this
% connection came up, so node down, which takes the facts under the lock, either takes it or ran before and it never
% goes in. The link or monitor never arrived, as with Erlang's after a nodedown, and a newer connection's is untouched.

since(Name, D0, G) :-
	(downs_of(Name, D0) -> call(G) ; true).

% A noproc goes on the peer's connection, which after a duplicate is no longer this reader's, whose writer has
% stopped, and only to the incarnation that asked; with no such connection node down takes the asker's fact.

answer(Name, Inc, Make, R) :-
	(conn(Name, Inc, Max, _, _, _) -> give(Name, Inc, Max, Make, R) ; true).

% The reader closes without the close handshake, as a writer parked on a full socket holds the write turn. Node
% down's rules run only if this connection was still the registered one. One swapped out, or closed here, has its
% writer told to close it, so that the frames owed before then are sent first, as no node down says they were lost.

conn_ended(Name, WS, W, Why) :-
	swap_wait(Name, WS, Why),
	locked((retract(conn(Name, _, _, WS, _, _)) -> take_down(Name, D) ; D = none)),
	(	D == none ->
		handshake_seconds(Secs),
		(task_recv('$node_written', [timeout(Secs)]) -> true ; true)
	;	true
	),
	catch(task_cancel(W), _, true),
	notify_down(D),
	catch(close(WS), _, true).

% A duplicate close can beat this side's handshake of the connection the peer kept, which swaps this one out with no
% node down as it registers (register/10): the reader waits for that handshake, as long as dial_again/7 waits.

swap_wait(Name, WS, Why) :-
	(	Why = closed(1000, Text), Text == "duplicate",
		next_ref(Ref),
		task_self(Me),
		locked(swap_join(Name, WS, Me-Ref, WS2)) ->
		handshake_seconds(Secs),
		Wait is 2 * Secs,
		(	task_recv('$node_dialed'(Ref, _), [timeout(Wait)]) -> true
		;	locked(leave_joined(WS2, Me-Ref, Left)),
			(Left == true -> true ; task_recv('$node_dialed'(Ref, _), []))
		)
	;	true
	).

swap_join(Name, WS, W, WS2) :-
	conn(Name, Inc, _, WS, _, _),
	(acked(Name, Inc, WS2) ; dial_past(Name, Inc, WS2)),
	WS2 \== WS,
	!,
	assertz(joined(WS2, [W])).

leave_joined(WS2, W, Left) :-
	(retract(joined(WS2, [W])) -> Left = true ; Left = false).

% Process groups...

% Erlang's pg: groups that are eventually consistent, of actors found by role. Each node's group actor, '$pg', keeps its
% own members, monitors them, and tells the '$pg' of every peer that takes part (pg_peer/1) of each join and leave, and
% all of them at once when a connection comes up; it drops a node's members when the node goes down. A join from a
% peer is kept only for that peer's own actors. A Card is any acyclic term saying what a member offers.

pg_join(Group, Pid) :-
	pg_join(Group, Pid, []).

pg_join(Group, P, Card) :-
	pg_group(Group, pg_join/3),
	(acyclic_term(Card) -> true ; throw(error(type_error(acyclic_term, Card), pg_join/3))),
	actors:'$actor_resolve_local'(P, Id, pg_join/3),
	('$task_alive'(Id) -> true ; throw(error(existence_error(actor, P), pg_join/3))),
	'$actor_pid'(Id, Pid),
	pg_call(join(Group, Pid, Card), pg_join/3).

pg_leave(Group, P) :-
	pg_group(Group, pg_leave/2),
	actors:'$actor_resolve_local'(P, Id, pg_leave/2),
	'$actor_pid'(Id, Pid),
	pg_call(leave(Group, Pid), pg_leave/2).

% pg_members(+Group, -Members): Pid-Card pairs, this node's and those of the peers that have told it, in standard order.

pg_members(Group, Members) :-
	pg_group(Group, pg_members/2),
	findall(P-C, (pg_local(Group, P, C) ; pg_remote(_, Group, P, C)), Ms),
	sort(Ms, Members).

pg_groups(Groups) :-
	findall(G, (pg_local(G, _, _) ; pg_remote(_, G, _, _)), Gs),
	sort(Gs, Groups).

pg_group(G, Ctx) :-
	(	var(G) -> throw(error(instantiation_error, Ctx))
	;	ground(G), acyclic_term(G) -> true
	;	throw(error(type_error(ground, G), Ctx))
	).

pg_call(Req, Ctx) :-
	(actor_whereis('$pg', _) -> true ; throw(error(existence_error(actor, '$pg'), Ctx))),
	actor_call('$pg', Req, R),
	(R == ok -> true ; throw(R)).

% Started by node_start/1 on a thread of its own, unless one is running, and kept across node_stop/0.

start_pg :-
	(	actor_whereis('$pg', _) -> true
	;	catch(actor_spawn(webnodes:pg_main, _, [name('$pg'), thread(true)]), error(permission_error(create, actor_name, _), _), true)
	).

pg_main :-
	monitor_nodes(true),
	pg_loop.

% A message that fails or raises is dropped, so no peer's message ends '$pg'.

pg_loop :-
	actor_recv(M),
	(catch(pg(M), error(_, _), true) -> true ; true),
	pg_loop.

pg('$call'(From, Req)) :- !, (pg_local_call(Req) -> R = ok ; R = error(domain_error(pg_request, Req), '$pg')), actor_reply(From, R).
pg('$pg_from'(Node, M)) :- !, pg_remote_msg(M, Node).
pg(down(Ref, Pid, _)) :-
	!,
	retract(pg_mon(Pid, Ref)),
	findall(G, retract(pg_local(G, Pid, _)), Gs),
	forall(member(G, Gs), pg_tell(leave(G, Pid))).
pg(nodeup(Node)) :-
	!,
	(	pg_peer(Node), findall(m(G, P, C), pg_local(G, P, C), Ms), Ms \== [] ->
		actor_send('$pg'@Node, sync(Ms))
	;	true
	).
pg(nodedown(Node)) :- !, retractall(pg_remote(Node, _, _, _)).
pg(seed(URLs)) :- !, actor_spawn(webnodes:seed(URLs), _).
pg(_).

pg_local_call(join(G, Pid, Card)) :-
	swap_facts(pg_local(G, Pid, _), [pg_local(G, Pid, Card)]),
	(	pg_mon(Pid, _) -> true
	;	actor_monitor(Pid, Ref),
		assertz(pg_mon(Pid, Ref))
	),
	pg_tell(join(G, Pid, Card)).
pg_local_call(leave(G, Pid)) :-
	(	retract(pg_local(G, Pid, _)) ->
		(	\+ pg_local(_, Pid, _), retract(pg_mon(Pid, Ref)) -> actor_demonitor(Ref, [flush])
		;	true
		),
		pg_tell(leave(G, Pid))
	;	true
	).

% A peer's '$pg' tells of its own actors only; the nodes it is connected to go only to a trusted peer.

pg_remote_msg(join(G, P, Card), Node) :-
	ground(G),
	pg_own(P, Node),
	swap_facts(pg_remote(Node, G, P, _), [pg_remote(Node, G, P, Card)]).
pg_remote_msg(leave(G, P), Node) :-
	retractall(pg_remote(Node, G, P, _)).
pg_remote_msg(sync(Ms), Node) :-
	is_list(Ms),
	findall(pg_remote(Node, G, P, C), (member(m(G, P, C), Ms), ground(G), pg_own(P, Node)), News),
	swap_facts(pg_remote(Node, _, _, _), News).
pg_remote_msg('$call'(From, nodes), Node) :-
	level_of(Node, trusted),
	nodes(Ns),
	actor_reply(From, Ns).

pg_own(Id@N, Node) :-
	integer(Id),
	N == Node.

% Each peer that takes part: a trusted one, or a restricted or sandboxed one whose list has '$pg'.

pg_tell(M) :-
	nodes(Ns),
	forall((member(N, Ns), pg_peer(N)), actor_send('$pg'@N, M)).

pg_peer(N) :-
	level_of(N, L),
	(L == trusted -> true ; arg(1, L, r(Names, _, _, _)), memberchk('$pg', Names)).

% A node started with seeds(URLs) connects to each, asks its '$pg' for the nodes it is connected to, and connects to
% those, so the cluster is a full mesh, as Erlang's is. A seed not reached is tried again, five times in all a second
% apart, as seeds often start together.

seed(URLs) :-
	'$node_name'(Self),
	forall(member(U, URLs), seed_one(U, Self, 5)).

seed_one(U, Self, Tries) :-
	(	catch(node_connect(U), _, fail) ->
		(	catch(actor_call('$pg'@U, nodes, Ns, 5), _, fail), is_list(Ns) ->
			forall((member(N, Ns), atom(N), N \== Self, \+ conn_of(N, _)), ignore(catch(node_connect(N), _, true)))
		;	true
		)
	;	Tries > 1 ->
		\+ actor_recv('$pg_never_sent', [timeout(1)]),
		T1 is Tries - 1,
		seed_one(U, Self, T1)
	;	true
	).

% Writers...

% Thread '$node_io' holds one writer task per connection and nothing else, so no busy actor holds up the ticks. If it
% has ended, the next to need it starts it again; a start that loses the race for its alias leaves the winner's.

start_io :-
	(	io_task(_), catch(thread_property('$node_io', status(running)), _, fail) -> true
	;	task_self(Me),
		catch(thread_create(webnodes:io_main(Me), _, [detached(true), alias('$node_io')]), _, fail) ->
		task_recv('$node_io_up'(Io), []),
		locked((retractall(io_task(_)), assertz(io_task(Io))))
	;	true
	).

io_main(Parent) :-
	task_self(Me),
	task_send(Parent, '$node_io_up'(Me)),
	io_loop.

% A writer whose asker has gone is cancelled, and an error here ends no other connection's writer.

io_loop :-
	task_recv(M, []),
	(	M = new_writer(From, Ref, WS, Tick) ->
		catch(task_create(webnodes:writer(From, WS, Tick), W), _, W = none),
		(	catch(task_send(From, '$node_writer'(Ref, W)), _, fail) -> true
		;	W == none -> true
		;	catch(task_cancel(W), _, true)
		)
	;	true
	),
	io_loop.

% Fails if '$node_io' doesn't answer within five seconds or can't make the task.

new_writer(WS, Tick, W) :-
	catch(start_io, _, true),
	io_task(Io),
	next_ref(Ref),
	task_self(Me),
	catch(task_send(Io, new_writer(Me, Ref, WS, Tick)), _, fail),
	task_recv('$node_writer'(Ref, W), [timeout(5)]),
	W \== none.

% A writer sends tick(Ms), its node's tick in milliseconds, at once and then whenever Tick/4 seconds pass with nothing
% else to send, the frames it is given (give_text/4), and a close when told. It ends at that, or at a write error, which
% the reader sees as the connection going, and tells Reader, which may be waiting to close WS (conn_ended/4).

writer(Reader, WS, Tick) :-
	Period is Tick / 4,
	Ms is max(1, round(Tick * 1000.0)),
	format(string(Beat), "tick(~d) .", [Ms]),
	(beat(WS, Beat) -> writer_loop(WS, Period, Beat) ; true),
	catch(task_send(Reader, '$node_written'), error(_, _), true).

writer_loop(WS, Period, Beat) :-
	(	task_recv(M, [timeout(Period)]) ->
		(	M = text(S) -> (catch(ws_send(WS, text(S)), error(_, _), fail) -> Next = go ; Next = stop)
		;	M = close(Code, Text) -> catch(ws_send(WS, close(Code, Text)), error(_, _), true), Next = stop
		;	Next = go
		)
	;	beat(WS, Beat) -> Next = go
	;	Next = stop
	),
	(Next == go -> writer_loop(WS, Period, Beat) ; true).

beat(WS, Beat) :-
	catch(ws_send(WS, text(Beat)), error(_, _), fail).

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
	(plain_allowed(Self, Request) -> true ; throw(http_reply(forbidden(P)))),
	next_ref(Ref),
	(	locked(take_slot(Ref)) ->
		catch(upgrade(Self, webnodes:accepted_conn(Tick, Ref), Request), E, true),
		(	var(E) -> locked(slot_done(Ref))
		;	E = http_reply(switching_protocols(_, _)) -> throw(E)
		;	locked(slot_done(Ref)),
			throw(E)
		)
	;	unavailable("too many handshakes")
	).

plain_allowed(self(_, _, _, keys(_, _, HPs), _), Request) :-
	node(_, info(_, ws, _, _, _)),
	!,
	catch(peer_host(Request, Host), _, fail),
	plain_host(HPs, Host).
plain_allowed(_, _).

unavailable(Why) :-
	format("Status: 503 Service Unavailable~n~n~s~n", [Why]).

same_path(P, Path) :-
	text_chars(P, Cs0),
	strip_slashes(Cs0, Cs),
	atom_chars(Path, PCs0),
	strip_slashes(PCs0, PCs),
	Cs == PCs.

% A slot is held from the upgrade till accepted_conn/5 gives it back. One never given back, as when the upgrade's
% thread can't be made, is taken back once the handshake's time and five seconds more have passed.

take_slot(Ref) :-
	'$monotonic_time'(Now),
	forall((slot(R, D), D < Now), retract(slot(R, D))),
	findall(R, slot(R, _), Rs),
	length(Rs, N),
	N < 16,
	handshake_seconds(Secs),
	Deadline is Now + Secs + 5,
	assertz(slot(Ref, Deadline)).

slot_done(Ref) :-
	retractall(slot(Ref, _)).

accepted_conn(Tick, Ref, WS, Since, R) :-
	locked(slot_done(Ref)),
	(R = ok(peer(Name, Inc, Max)) -> connection_up(Name, Inc, Max, WS, false, Since, Tick, _) ; true).

% Sends, links, monitors and exits...

% What library(actors) asks of another node, through its '$actor_remote'/1 hook. Me and From are local task ids and
% P a Pid on another node, X@Node, as given; a link or monitor names it by the peer's name, as node down looks for.
% A send to this node by another of its URLs, such as an alias or localhost, never comes here: own/1 says it is this
% node's, and library(actors) takes it here, as a send by its name is.

:- multifile(actors:'$actor_remote'/1).

actors:'$actor_remote'(own(Node)) :- webnodes:this_node(Node).
actors:'$actor_remote'(sandbox(Q)) :- webnodes:sandbox_hook(Q).
actors:'$actor_remote'(send(P, Msg)) :- webnodes:remote_send(P, Msg, infinite).
actors:'$actor_remote'(send(P, Msg, Within)) :- webnodes:remote_send(P, Msg, Within).
actors:'$actor_remote'(reach(_@Node, Within, R)) :- webnodes:connect(Node, Within, R0), (R0 = ok(_) -> R = ok ; R = R0).
actors:'$actor_remote'(link(Me, P)) :- webnodes:remote_link(Me, P).
actors:'$actor_remote'(unlink(Me, P)) :- webnodes:remote_unlink(Me, P).
actors:'$actor_remote'(monitor(Me, P, Ref)) :- webnodes:remote_monitor(Me, P, Ref, infinite).
actors:'$actor_remote'(monitor(Me, P, Ref, Within)) :- webnodes:remote_monitor(Me, P, Ref, Within).
actors:'$actor_remote'(exit(From, P, R)) :- webnodes:remote_exit(exit, From, P, R).
actors:'$actor_remote'(kill(From, P, R)) :- webnodes:remote_exit(kill, From, P, R).
actors:'$actor_remote'(demonitor(Ref, T)) :- webnodes:owed(T, demonitor(Ref, T)).
actors:'$actor_remote'(link_exit(Me, T, R)) :- '$actor_pid'(Me, P), webnodes:owed(T, link_exit(P, T), R).
actors:'$actor_remote'(down(Ref, Me, W, R)) :- '$actor_pid'(Me, P), webnodes:owed(W, down(Ref, P), R).
actors:'$actor_remote'(spawn(Me, Goal, Opts, N, Pid)) :- webnodes:remote_spawn(Me, Goal, Opts, N, Pid).
actors:'$actor_remote'(spawned(Ref, From, Me, How)) :- webnodes:spawn_reply(How, Ref, From, Me).
actors:'$actor_remote'(whereis(X@Node, R)) :- webnodes:remote_whereis(X, Node, R).

% A send: refused if cyclic or too big for the peer, and dropped if the node can't be reached or the write fails.

remote_send(X@Node, Msg, Within) :-
	(	acyclic_term(Msg) ->
		connect(Node, Within, R),
		(	R = ok(C), C = conn(Name, _, _, _, _, _) ->
			send_on(C, send(X@Name, Msg), actor_send/2)
		;	true
		)
	;	throw(error(type_error(acyclic_term, Msg), actor_send/2))
	).

% A link: recorded, then sent if no node down has run for the peer since it connected. One that can't be made gives
% Me noconnection, as Erlang's does, and a remote actor already gone answers noproc through the peer's writer. A link
% by Name@Node looks the name up first, and raises existence_error(actor, Name@Node) if nobody holds it there.

remote_link(Me, P) :-
	P = X@Node,
	(	integer(X) -> link_pid(Me, P)
	;	lookup(Me, X, Node, actor_link/1, R),
		(	R = ok(Pid) -> link_pid(Me, Pid)
		;	R == none -> throw(error(existence_error(actor, P), actor_link/1))
		;	R = error(E) -> throw(E)
		;	actors:'$actor_signal'(Me, P, noconnection)
		)
	).

link_pid(Me, P) :-
	P = X@Node,
	connect(Node, R),
	(	R = ok(conn(Name, _, _, _, _, _)) ->
		downs_of(Name, D),
		T = X@Name,
		(	actors:'$actor_link_to'(Me, T) ->
			'$actor_pid'(Me, MeP),
			(	send_current(Name, D, link(MeP, T), actor_link/1) -> true
			;	retract(actors:'$actor_link'(Me, T)) -> actors:'$actor_signal'(Me, T, noconnection)
			;	true
			)
		;	true
		)
	;	actors:'$actor_signal'(Me, P, noconnection)
	).

% An unlink by Name@Node looks the name up as a link does; with no connection node down has taken any link.

remote_unlink(Me, P) :-
	P = X@Node,
	(	integer(X) -> unlink_pid(Me, P)
	;	lookup(Me, X, Node, actor_unlink/1, R),
		(	R = ok(Pid) -> unlink_pid(Me, Pid)
		;	R == none -> throw(error(existence_error(actor, P), actor_unlink/1))
		;	R = error(E) -> throw(E)
		;	true
		)
	).

unlink_pid(Me, P) :-
	P = X@Node,
	(	current_conn(Node, conn(Name, _, _, _, _, _)) ->
		downs_of(Name, D),
		T = X@Name,
		sig_atomic(retractall(actors:'$actor_link'(Me, T))),
		'$actor_pid'(Me, MeP),
		ignore(send_current(Name, D, unlink(MeP, T), actor_unlink/1))
	;	sig_atomic(retractall(actors:'$actor_link'(Me, P)))
	).

% A monitor: the watch is recorded, then sent as for a link. One that can't be made answers noconnection at once.

remote_monitor(Me, P, Ref, Within) :-
	P = X@Node,
	connect(Node, Within, R),
	(	R = ok(conn(Name, _, _, _, _, _)) ->
		downs_of(Name, D),
		T = X@Name,
		actors:'$actor_watch_add'(Me, T, Ref),
		'$actor_pid'(Me, MeP),
		(	send_current(Name, D, monitor(Ref, MeP, T), actor_monitor/2) -> true
		;	actors:'$actor_down'(Ref, T, noconnection)
		)
	;	catch(task_send(Me, down(Ref, P, noconnection)), error(_, _), true)
	).

% An exit signal or a kill: refused if the reason is cyclic or too big for the peer, and dropped if the node can't be
% reached, as a signal to an actor that has gone is.

remote_exit(Kind, From, X@Node, R) :-
	(acyclic_term(R) -> true ; throw(error(type_error(acyclic_term, R), actor_exit/2))),
	connect(Node, C0),
	(	C0 = ok(C), C = conn(Name, _, _, _, _, _) ->
		'$actor_pid'(From, F),
		T =.. [Kind, F, X@Name, R],
		send_on(C, T, actor_exit/2)
	;	true
	).

% Spawns and whereis...

% A spawn on another node: refused if its goal or options are cyclic or too big for the peer; one that can't be made
% there, or whose node can't be reached or goes down first, raises (Decisions, 3). The reader that takes the reply
% records the caller's half of a link and a monitor before waking it, so a link_exit that follows finds the link. With
% code(Modules) it goes as code_spawn/8 has it.

remote_spawn(Me, Goal0, Opts, Node, Pid) :-
	exclude(node_opt, Opts, SOpts0),
	code_option(SOpts0, Ms, SOpts),
	(Ms == [] -> Goal = Goal0 ; code_bundle(Ms, Bundle), sent_goal(Goal0, Bundle, Goal)),
	(acyclic_term(Goal) -> true ; throw(error(type_error(acyclic_term, Goal), actor_spawn/3))),
	(acyclic_term(SOpts) -> true ; throw(error(type_error(acyclic_term, Opts), actor_spawn/3))),
	(memberchk(link(true), SOpts) -> Link = true ; Link = false),
	(	memberchk(monitor(MRef), SOpts) ->
		(var(MRef) -> actors:'$actor_ref'(MRef) ; throw(error(uninstantiation_error(MRef), actor_spawn/3))),
		'$task_actor_facts'(Me)
	;	true
	),
	(Link == true -> '$task_actor_facts'(Me) ; true),
	'$actor_pid'(Me, MeP),
	(	Ms == [] -> request(Node, spawn(Link, MRef), Ref, spawn(Ref, MeP, Goal, SOpts), actor_spawn/3, R)
	;	code_spawn(Node, Link, MRef, MeP, Goal, SOpts, Bundle, R)
	),
	(	R = ok(Pid) -> true
	;	R = error(E) -> throw(E)
	;	throw(error(existence_error(node, Node), actor_spawn/3))
	).

node_opt(node(_)).

% Code on other nodes...

% node_code(+Module), a directive in Module's own file: Module may be sent to other nodes by the spawn option
% code(Module), as the text its file had as it loaded, so what is sent is what runs here. In a text loaded from a peer
% it does nothing, as that text is recorded as it came, and may be sent on.

node_code(M) :-
	must_be(atom, M),
	(	loading_code(M) -> true
	;	prolog_load_context(file, F), read_file_to_string(F, Text0, []), declares(Text0, M) ->
		atom_string(Text, Text0),
		code_hash(Text, H),
		locked(swap_facts(code_text(M, _, _, _), [code_text(M, H, Text, file(F))]))
	;	code_text(M, _, _, _) -> true
	;	throw(error(permission_error(declare, node_code, M), node_code/1))
	).

% The text's first term declares the module M.

declares(Text, M) :-
	catch(setup_call_cleanup(open_string(Text, S), read_term(S, T, []), close(S)), _, fail),
	nonvar(T),
	T = (:- module(M1, _)),
	M1 == M.

% A text's hash, the SHA-1 of its UTF-8 in lower-case hex, which every build has. It names a version among peers that
% may send code, all trusted, so it needn't resist collisions made on purpose.

code_hash(Text, H) :-
	sha_hash(Text, Bytes, [algorithm(sha1)]),
	bytes_hex(Bytes, H).

% code(Modules) in a spawn's options, an atom or a list of them, every one given taken together.

code_option(Opts, Ms, Rest) :-
	code_option(Opts, [], Ms0, Rest),
	reverse(Ms0, Ms).

code_option([], Ms, Ms, []).
code_option([O|Os], Ms0, Ms, Rest) :-
	(	nonvar(O), O = code(X) -> code_module(X, Ms0, Ms1), Rest = Rest1
	;	Ms1 = Ms0, Rest = [O|Rest1]
	),
	code_option(Os, Ms1, Ms, Rest1).

code_module(X, Ms0, Ms) :-
	(	var(X) -> throw(error(instantiation_error, actor_spawn/3))
	;	atom(X) -> Ms = [X|Ms0]
	;	is_list(X) -> foldl(code_module, X, Ms0, Ms)
	;	throw(error(type_error(atom, X), actor_spawn/3))
	).

% code_bundle(+Modules, -Bundle): each module as code(M, Hash, Text), and each module loaded by one of them that isn't
% a library, dependencies before the modules that load them. A module that isn't node_code/1's, or a file loaded other
% than by the name of a module that is, raises: a peer finds a module already loaded by its name alone. So do modules
% that load each other, as each would have to load first on the peer.

code_bundle(Ms, Bundle) :-
	foldl(bundle_add([]), Ms, [], Rev),
	reverse(Rev, Bundle).

bundle_add(Path, M, Acc0, Acc) :-
	(	memberchk(code(M, _, _), Acc0) -> Acc = Acc0
	;	memberchk(M, Path) -> throw(error(domain_error(acyclic_node_code, M), actor_spawn/3))
	;	code_text(M, H, Text, _) ->
		code_deps(M, Text, Ds),
		foldl(bundle_add([M|Path]), Ds, Acc0, Acc1),
		Acc = [code(M, H, Text)|Acc1]
	;	throw(error(existence_error(node_code, M), actor_spawn/3))
	).

% The modules a module's text loads that aren't libraries, read with the module's operators.

code_deps(M, Text, Ds) :-
	setup_call_cleanup(open_string(Text, S), text_deps(S, M, Ds0), close(S)),
	reverse(Ds0, Ds).

text_deps(S, M, Ds) :- text_deps(S, M, [], Ds).

text_deps(S, M, Ds0, Ds) :-
	catch(M:read_term(S, T, []), _, T = end_of_file),
	(	T == end_of_file -> Ds = Ds0
	;	nonvar(T), T = (:- D), nonvar(D), loads(D, Spec) ->
		(	nonvar(Spec), Spec = library(_) -> Ds1 = Ds0
		;	atom(Spec), code_text(Spec, _, _, _) -> Ds1 = [Spec|Ds0]
		;	throw(error(existence_error(node_code, Spec), actor_spawn/3))
		),
		text_deps(S, M, Ds1, Ds)
	;	text_deps(S, M, Ds0, Ds)
	).

loads(use_module(S), S).
loads(use_module(S, _), S).
loads(ensure_loaded(S), S).
loads(reexport(S), S).
loads(reexport(S, _), S).

% A goal not qualified, or qualified by user, that a module sent exports is sent qualified by that module, as the far
% node doesn't import a module it is sent.

sent_goal(Goal0, Bundle, Goal) :-
	(nonvar(Goal0), Goal0 = user:G -> true ; G = Goal0),
	(	callable(G), G \= _:_, functor(G, F, A),
		member(code(M, _, _), Bundle), module_info(M, Es), memberchk(F/A, Es) -> Goal = M:G
	;	Goal = Goal0
	).

% code_spawn(+Node, +Link, +MRef, +MeP, +Goal, +Opts, +Bundle, -R): the spawn with code(Hashes), each M-Hash; a node that
% lacks some answers need_code(Missing), which are sent once, as code(Ref, From, Texts), and the spawn made again. A
% peer that speaks only tpl-node.1 can't take code, and the spawn raises.

code_spawn(Node, Link, MRef, MeP, Goal, SOpts, Bundle, R) :-
	connect(Node, C),
	(	C = ok(conn(_, _, _, WS, _, _)) ->
		(	conn_dialect(WS, 'tpl-node.2') -> true
		;	throw(error(existence_error(dialect('tpl-node.2'), Node), actor_spawn/3))
		),
		findall(M-H, member(code(M, H, _), Bundle), Hs),
		Opts = [code(Hs)|SOpts],
		request(Node, spawn(Link, MRef), Ref0, spawn(Ref0, MeP, Goal, Opts), actor_spawn/3, R0),
		(	R0 = need_code(Missing) ->
			code_texts(Missing, Bundle, Texts),
			request(Node, code, Ref1, code(Ref1, MeP, Texts), actor_spawn/3, R1),
			(	R1 == ok ->
				request(Node, spawn(Link, MRef), Ref2, spawn(Ref2, MeP, Goal, Opts), actor_spawn/3, R2),
				(	R2 = need_code([M1-_|_]) -> R = error(error(existence_error(node_code, M1), actor_spawn/3))
				;	R = R2
				)
			;	R = R1
			)
		;	R = R0
		)
	;	R = down
	).

% The texts a peer lacks, which must be the bundle's, in the bundle's order.

code_texts(Missing, Bundle, Texts) :-
	(	is_list(Missing), forall(member(X, Missing), (X = M-H, memberchk(code(M, H, _), Bundle))) -> true
	;	throw(error(domain_error(need_code, Missing), actor_spawn/3))
	),
	findall(code(M, H, T), (member(code(M, H, T), Bundle), memberchk(M-H, Missing)), Texts).

% On the far node, on thread '$node' or a sandbox's, so a load and the spawns after it go in order: Hashes, each M-H, as a spawn's
% code(Hashes) names them, and those this node lacks. A module held at another version, or one this node has of its
% own, raises, as does one whose text failed: a node holds one version of a module till it restarts. One loading is
% lacked, so a check on a reader answers need_code for it; checks take the lock, under which a load ends in one step.

code_missing(Hs, Missing) :-
	findall(M-H, (member(M-H, Hs), \+ code_held(M, H)), Missing).

code_shape(Hs) :-
	(	is_list(Hs), forall(member(X, Hs), (nonvar(X), X = M-H, atom(M), valid_hex(H, 40))) -> true
	;	throw(error(domain_error(code_option, Hs), actor_spawn/3))
	).

code_held(M, H) :-
	(	code_text(M, H, _, _) -> true
	;	code_broken(M, E) -> throw(E)
	;	code_text(M, _, _, _) -> throw(error(permission_error(modify, module, M), actor_spawn/3))
	;	loading_code(M) -> fail
	;	current_module(M), current_predicate(M:_) -> throw(error(permission_error(modify, module, M), actor_spawn/3))
	;	fail
	).

% Texts from the peer Name at level L, trusted or sandboxed, each code(M, H, Text), loaded in order; ok or error(E)
% goes back. Each text's hash and syntax are checked before it loads, with the operators it defines and imports,
% since a module can be neither dropped nor loaded again once its text has loaded. A text loads into a module of its
% own, imported nowhere; a sandboxed peer's only if its entry's modules(Names) has it, by safe_load/2.

load_code(Name, Inc, Ref, Texts, L) :-
	catch(load_texts(Texts, Name, L), E, true),
	(var(E) -> R = ok ; R = error(E)),
	answer(Name, Inc, code_reply(Ref), R).

load_texts(Texts, Name, L) :-
	(	is_list(Texts) -> true
	;	throw(error(type_error(list, Texts), actor_spawn/3))
	),
	forall(member(T, Texts), load_one(T, Name, L)).

load_one(T, Name, L) :-
	(	nonvar(T), T = code(M, H, Text), atom(M), valid_hex(H, 40), atom(Text) -> true
	;	nonvar(T), T = code(M, _, _), atom(M) -> throw(error(domain_error(node_code_text, M), actor_spawn/3))
	;	throw(error(domain_error(node_code_text, code), actor_spawn/3))
	),
	(	code_held(M, H) -> true
	;	may_load(L, M),
		code_hash(Text, H1),
		(H1 == H -> true ; throw(error(domain_error(node_code_hash, H), actor_spawn/3))),
		check_text(M, Text, L),
		locked(load_claim(M, H, Held)),
		(	Held == true -> true
		;	catch(load_as(L, M, Text), E, true),
			(	var(E) -> locked((assertz(code_text(M, H, Text, peer(Name))), retractall(loading_code(M))))
			;	'$cut_cycles'(E, E1),
				locked((assertz(code_broken(M, E1)), retractall(loading_code(M)))),
				throw(E)
			)
		)
	).

% M's load is this thread's, unless another's has loaded it since, or is loading it, which raises.

load_claim(M, H, Held) :-
	(	code_held(M, H) -> Held = true
	;	loading_code(M) -> throw(error(permission_error(modify, module, M), actor_spawn/3))
	;	assertz(loading_code(M)),
		Held = false
	).

may_load(trusted, _) :- !.
may_load(sandboxed(_, s(_, _, _, _, Mods)), M) :- memberchk(M, Mods), !.
may_load(_, M) :- throw(error(permission_error(load, code, M), actor_spawn/3)).

load_as(trusted, _, Text) :-
	atom_string(Text, Str),
	load_text(Str, [module(user)]).
load_as(sandboxed(_, s(Own, T, _, _, Mods)), M, Text) :-
	setup_call_cleanup(open_string(Text, S), sandboxed_load(S, M, Own, T, Mods), close(S)).

% A sandboxed peer's text: its module, flagged as a sandbox's so its database builtins see only its own predicates,
% and its exports, from the first term, checked, as safe_load/2 refuses module/2; then the rest by safe_load/2, its
% clauses asserted, so exported ones are made dynamic first. Bodies pass safe_goal/1 with the actor predicates
% declared, as for a spawn. Its directives were checked to run none of the peer's goals (sandboxed_directive/4).

sandboxed_load(S, M, Own, Tag, Mods) :-
	atom_concat('$node_check_', M, C),
	C:read_term(S, T, []),
	T = (:- module(_, Es)),
	'$sandbox_module'(M, Tag),
	format(atom(D), ":- module(~q, ~q).~n", [M, Es]),
	load_text(D, []),
	forall(exported_pi(Es, PI), M:dynamic(PI)),
	setup_call_cleanup(
		(assertz(sandbox_loading(M, Mods)), nb_setval('$webnodes_checking', reach(Own, Mods))),
		sandbox:safe_load(M, stream(S)),
		(retractall(sandbox_loading(M, _)), nb_setval('$webnodes_checking', false))).

exported_pi(Es, N/A) :-
	member(E, Es),
	(E = N/A -> true ; E = N//A0, A is A0 + 2).

% The text's first term must be its module's declaration, and each term must read: in a scratch module per module
% name, given the operators the text declares, exports and imports. A sandboxed peer's exports must be names and
% operators, and its directives load nothing but libraries and its sandbox's held modules (check_directive/4).

check_text(M, Text, L) :-
	atom_concat('$node_check_', M, C),
	(	current_module(C) -> true
	;	catch('$create_module'(C), error(permission_error(_, _, _), _), true)	% another thread has just made it
	),
	setup_call_cleanup(open_string(Text, S), check_terms(S, C, M, L, first), close(S)).

check_terms(S, C, M, L, First) :-
	catch(C:read_term(S, T, []), error(E, _), throw(error(E, actor_spawn/3))),
	(	T == end_of_file ->
		(First == first -> throw(error(domain_error(module_text, M), actor_spawn/3)) ; true)
	;	First == first ->
		(	nonvar(T), T = (:- module(M1, Es)), M1 == M, is_list(Es), exports_ok(L, Es) ->
			forall((member(O, Es), nonvar(O), O = op(P, Ty, N)), catch(C:op(P, Ty, N), _, true))
		;	throw(error(domain_error(module_text, M), actor_spawn/3))
		),
		check_terms(S, C, M, L, rest)
	;	(nonvar(T), (T = (:- D) ; T = (?- D)) -> check_directive(L, D, C, M) ; true),
		check_terms(S, C, M, L, rest)
	).

exports_ok(trusted, _) :- !.
exports_ok(_, Es) :- forall(member(E, Es), export_ok(E)).

export_ok(E) :- var(E), !, fail.
export_ok(N/A) :- !, atom(N), integer(A), A >= 0.
export_ok(N//A) :- !, atom(N), integer(A), A >= 0.
export_ok(op(P, T, N)) :- integer(P), P >= 0, P =< 1200, atom(T), (atom(N) -> true ; is_list(N), maplist(atom, N)).

check_directive(trusted, D, C, _) :-
	!,
	(	var(D) -> true
	;	D = op(P, T, N) -> catch(C:op(P, T, N), _, true)
	;	loads(D, Spec) -> catch(C:use_module(Spec), _, true)
	;	true
	).
check_directive(sandboxed(_, s(_, _, _, _, Mods)), D, C, M) :-
	(	sandboxed_directive(D, C, M, Mods) -> true
	;	throw(error(permission_error(execute, sandboxed_directive, (:- D)), actor_spawn/3))
	).

% A sandboxed text's directive that runs none of the peer's goals, as nothing could bound them: declarations, op/3,
% flags, which safe_load/2 checks, node_code/1 for its own module, and a library or a module on its entry's list held
% here, loaded by use_module/1,2. Goals and initialization/1 are refused; an actor runs its own setting up.

sandboxed_directive(D, _, _, _) :- var(D), !, fail.
sandboxed_directive(M2:D, C, M, Mods) :- !, M2 == M, sandboxed_directive(D, C, M, Mods).
sandboxed_directive(op(P, T, N), C, _, _) :- !, catch(C:op(P, T, N), _, true).
sandboxed_directive(set_prolog_flag(_, _), _, _, _) :- !.
sandboxed_directive(node_code(X), _, M, _) :- !, X == M.
sandboxed_directive(D, C, _, Mods) :-
	(D = use_module(Spec) ; D = use_module(Spec, _) ; D = ensure_loaded(Spec), nonvar(Spec), Spec = library(_)),
	!,
	(	nonvar(Spec), Spec = library(X) -> catch(sandbox:safe_path(X), _, fail)
	;	sandbox_module_held(Spec, Mods)
	),
	catch(C:use_module(Spec), _, true).
sandboxed_directive(D, _, _, _) :-
	functor(D, F, 1),
	memberchk(F, [dynamic, discontiguous, multifile, public, meta_predicate, table, thread_local]).

sandbox_module_held(X, Mods) :-
	atom(X),
	memberchk(X, Mods),
	code_text(X, _, _, _),
	\+ code_broken(X, _).

% For safe_load/2 of a sandboxed text: node_code/1 for its own module, and use_module/1,2 of another of its entry's
% modules held here. Only while webnodes loads one, so no other use of library(sandbox) passes them.

:- multifile(sandbox:safe_directive/1).

sandbox:safe_directive(M:node_code(X)) :-
	X == M,
	webnodes:sandbox_loading(M, _).
sandbox:safe_directive(M:use_module(X)) :-
	webnodes:sandbox_loading(M, Mods),
	X \== M,
	webnodes:sandbox_module_held(X, Mods).
sandbox:safe_directive(M:use_module(X, Is)) :-
	is_list(Is),
	webnodes:sandbox_loading(M, Mods),
	X \== M,
	webnodes:sandbox_module_held(X, Mods).

% Whereis Name@Node: ok(Pid) or none.

remote_whereis(X, Node, R) :-
	task_self(Me),
	lookup(Me, X, Node, actor_whereis/2, R0),
	(	R0 == down -> throw(error(existence_error(node, Node), actor_whereis/2))
	;	R0 = error(E) -> throw(E)
	;	R = R0
	).

lookup(Me, X, Node, Ctx, R) :-
	'$actor_pid'(Me, MeP),
	request(Node, whereis, Ref, whereis(Ref, MeP, X), Ctx, R).

% request(+Node, +Kind, -Ref, +T, +Context, -R): T, which holds Ref, sent to Node with Kind pending, and its answer:
% ok(Pid), none, error(E), yes or no, or down if Node can't be reached or goes down first. As for a link, T goes only
% if no node down has run for the peer since the caller connected, and node down wakes the caller with down.

request(Node, Kind, Ref, T, Ctx, R) :-
	connect(Node, C),
	(	C = ok(conn(Name, _, _, _, _, _)) ->
		downs_of(Name, D),
		next_ref(Ref),
		task_self(Me),
		assertz(pending(Ref, Name, Me, Kind)),
		(	catch(send_current(Name, D, T, Ctx), E, (unpend(Ref), throw(E))) ->
			catch(task_recv('$node_reply'(Ref, R), []), E, (abandon(Ref, Name, Me, Kind, E), throw(E)))
		;	unpend(Ref),
			R = down
		)
	;	R = down
	).

% A request taken back; if node down has taken it first, its answer is on the way, and is taken too.

unpend(Ref) :-
	(retract(pending(Ref, _, _, _)) -> true ; task_recv('$node_reply'(Ref, _), [])).

% A wait cut short, as by call_with_time_limit/2. A request still pending is marked abandoned before it is taken, so
% the reader of its answer finds one or the other, and a child is told abandoned, as Erlang's spawn_request_abandon/1
% tells it. An answer already taken is on its way, as nothing holds it up, and is waited for, and a child it names is
% left as by a caller that has died; a caller being cancelled doesn't wait, as its death path takes its facts.

abandon(Ref, Name, Me, Kind, E) :-
	assertz(abandoned(Ref, Name, Me, Kind)),
	(	retract(pending(Ref, Name, Me, Kind)) -> true
	;	retractall(abandoned(Ref, Name, Me, _)),
		(	actors:'$actor_cancel_ball'(E) -> true
		;	task_recv('$node_reply'(Ref, R), []),
			(R = ok(Pid), Kind = spawn(_, MRef) -> undo_spawn(Me, Pid, MRef) ; true)
		)
	).

reply(Caller, Ref, R) :-
	catch(task_send(Caller, '$node_reply'(Ref, R)), error(_, _), true).

% The reply to a spawn, on the caller's node: the caller's half of a link and a monitor, then the caller woken. A node
% down since the connection came up may have run before they went in, so any it didn't take are taken here and told
% noconnection. A caller that died meanwhile leaves the child an abandoned exit and its monitor taken back, as
% Erlang's spawn_request does.

spawn_done(Caller, Ref, Pid, Link, MRef, Name, D0) :-
	(Link == true -> ignore(actors:'$actor_link_to'(Caller, Pid)) ; true),
	(nonvar(MRef) -> actors:'$actor_watch_add'(Caller, Pid, MRef) ; true),
	(	'$task_alive'(Caller) ->
		reply(Caller, Ref, ok(Pid)),
		(	downs_of(Name, D0) -> true
		;	(retract(actors:'$actor_link'(Caller, Pid)) -> catch(actors:'$actor_signal'(Caller, Pid, noconnection), error(_, _), true) ; true),
			(nonvar(MRef) -> actors:'$actor_down'(MRef, Pid, noconnection) ; true)
		)
	;	undo_spawn(Caller, Pid, MRef)
	).

undo_spawn(Caller, Pid, MRef) :-
	'$actor_pid'(Caller, CP),
	(retract(actors:'$actor_link'(Caller, Pid)) -> owed(Pid, link_exit(CP, Pid), abandoned) ; true),
	(	nonvar(MRef), retract(actors:'$actor_watch'(Caller, Pid, MRef)) ->
		retractall(actors:'$actor_monitor'(Pid, MRef, Caller)),
		owed(Pid, demonitor(MRef, Pid))
	;	true
	).

% A spawn's reply, on the child's node: sent now by the actor's first act, on the connection itself so it goes before
% anything the actor sends, or owed by its death path and given to the writer, as the rest of a death path's terms are.
% Either goes only if no node down has run for the caller's node since the spawn came, as refs repeat after a restart.

spawn_reply(How, reply(Ref, D0), _@Name, Me) :-
	'$actor_pid'(Me, P),
	T = spawned(Ref, ok(P)),
	(	How == now -> ignore(send_current(Name, D0, T, actor_spawn/3))
	;	format(string(S), "~k .", [T]),
		give_text(Name, _, D0, S)
	).

% Thread '$node', started by the first spawn from another node, holds the task actors spawned for other nodes and lasts
% as long as the process. Each is spawned with node down's count for the peer as its reader had it, and if a node down
% has run since, the spawn is undone and nothing answered, as the caller's node down tells it; its reply carries the
% count too. While the thread starts, spawns are held for it, so nothing waits under the lock. A sandbox's spawns go to
% a thread of its own, '$node_sandbox_I', started the same way, so an actor of its that never yields holds up only its
% own sandbox (docs/web-actors.md, decision 3).

spawn_on_node(M) :-
	spawn_thread(M, Which, Alias),
	locked(spawner_for(Which, Alias, M, S)),
	(S == held -> true ; task_send(S, M)).

spawn_thread(spawn(_, _, _, _, _, G, _), sandbox(Tag), Alias) :-
	subsumes_term(webnodes:in_sandbox(_, _, _, _), G),		% binds nothing in another's goal, a variable's included
	G = webnodes:in_sandbox(Tag, _, _, _),
	integer(Tag),
	!,
	format(atom(Alias), "$node_sandbox_~d", [Tag]).
spawn_thread(load(_, _, _, _, sandboxed(_, s(_, Tag, _, _, _))), sandbox(Tag), Alias) :-
	integer(Tag),
	!,
	format(atom(Alias), "$node_sandbox_~d", [Tag]).
spawn_thread(_, node, '$node').

spawner_for(Which, Alias, M, S) :-
	(	spawner(Which, S0), catch(thread_property(Alias, status(running)), _, fail) -> S = S0
	;	retract(spawns_held(Which, Ms)) -> assertz(spawns_held(Which, [M|Ms])), S = held
	;	thread_create(webnodes:spawner_main(Which), _, [detached(true), alias(Alias)]),
		retractall(spawner(Which, _)),
		assertz(spawns_held(Which, [M])),
		S = held
	).

spawner_main(Which) :-
	task_self(Me),
	locked(spawner_up(Which, Me, Ms)),
	forall(member(M, Ms), spawn_one(M)),
	spawner_loop.

spawner_up(Which, Me, Ms) :-
	(retract(spawns_held(Which, Ms0)) -> reverse(Ms0, Ms) ; Ms = []),
	assertz(spawner(Which, Me)).

spawner_loop :-
	task_recv(M, []),
	spawn_one(M),
	spawner_loop.

spawn_one(M) :-
	(	M = spawn(Name, Inc, D0, Ref, From, Goal, Opts) -> ignore(catch(node_spawn(Name, Inc, D0, Ref, From, Goal, Opts), _, true))
	;	M = load(Name, Inc, Ref, Texts, L) -> ignore(catch(load_code(Name, Inc, Ref, Texts, L), _, true))
	;	true
	).

% A spawn with code(Hashes) whose node lacks some is answered need_code(Missing) and not made. One made for a restricted
% or sandboxed peer is recorded in spawned_by/2 even if node down took its place first. A goal with no module runs in user.

node_spawn(Name, Inc, D0, Ref, From, Goal0, Opts0) :-
	( callable(Goal0), Goal0 \= _:_ -> Goal = user:Goal0 ; Goal = Goal0 ),
	(	nonvar(Opts0), select(code(Hs), Opts0, Opts) -> catch((code_shape(Hs), locked(code_missing(Hs, Missing))), E0, true)
	;	Opts = Opts0, Missing = []
	),
	(	nonvar(E0) -> E = E0
	;	Missing \== [] -> E = need_code
	;	catch(actors:'$actor_spawn_for'(Goal, Opts, From, reply(Ref, D0), webnodes:downs_of(Name, D0), Id), E, true) -> true
	;	E = undone
	),
	locked((
		ignore(retract(spawned_by(Name, pending(Ref)))),
		(var(E), integer(Id), level_of(Name, L), L \== trusted -> assertz(spawned_by(Name, Id)) ; true)
	)),
	(	var(E) -> true
	;	E == undone -> true
	;	E == need_code -> answer(Name, Inc, spawned(Ref), need_code(Missing))
	;	answer(Name, Inc, spawned(Ref), error(E))
	).

% send_on(+Conn, +T, +Context): T sent on the connection Conn, as just looked up. A duplicate swap may have closed it
% since, with no node down to say that T was lost, so a failed write is made again on the one that took its place.

send_on(conn(Name, Inc, Max, WS, _, _), T, Ctx) :-
	(	sent(WS, Max, T, Ctx) -> true
	;	conn(Name, Inc, Max1, WS1, W1, D1), WS1 \== WS -> send_on(conn(Name, Inc, Max1, WS1, W1, D1), T, Ctx)
	;	true
	).

sent(WS, Max, T, Ctx) :-
	catch(send_frame(WS, Max, T, Ctx), E, (send_failed(E), fail)).

% send_current(+Name, +Downs, +T, +Context): T sent on the connection to Name if node down has run for it Downs times,
% as when the caller connected, so a fact node down has taken is never sent; a duplicate, which is no node down, may
% have swapped the connection. Fails otherwise, and node down has run or will run for the facts. Incarnations can't
% tell, as a node_disconnect/1 and a dial again reach the same one.

send_current(Name, Downs, T, Ctx) :-
	conn(Name, _, Max, WS, _, _),
	downs_of(Name, Downs),
	!,
	(	sent(WS, Max, T, Ctx) -> true
	;	conn(Name, _, _, WS1, _, _), WS1 \== WS -> send_current(Name, Downs, T, Ctx)
	;	true
	).

% owed(+Pid, +T) and owed(+Pid, +Make, +Reason): a control term for the node of Pid, given to its connection's writer,
% so a death path neither waits on the socket nor raises; Make with the reason added as its last argument. With no
% connection it is dropped, as node down has run or will run.

owed(_@Name, T) :-
	format(string(S), "~k .", [T]),
	give_text(Name, _, _, S).

owed(_@Name, Make, R) :-
	(conn(Name, Inc, Max, _, _, _) -> give(Name, Inc, Max, Make, R) ; true).

% give(+Name, +Inc, +Max, +Make, +Reason): Make with Reason added as its last argument, for the writer to send. A
% reason that is cyclic, or that makes the frame too big for the peer, goes as cyclic_term or too_big.

give(Name, Inc, Max, Make, R) :-
	(acyclic_term(R) -> R0 = R ; R0 = cyclic_term),
	with_reason(Make, R0, S0),
	(	Max \== infinite, '$byte_length'(S0, N), N > Max -> with_reason(Make, too_big, S)
	;	S = S0
	),
	give_text(Name, Inc, _, S).

% Text given to the writer of the connection to Name's incarnation Inc, if node down has run Downs times. Under the
% mutex, so that it is in the writer's queue before the close a swap gives it (connection_up/8).

give_text(Name, Inc, Downs, S) :-
	locked((
		conn(Name, Inc, _, _, W, _), downs_of(Name, Downs) -> catch(task_send(W, text(S)), error(_, _), true)
	;	true
	)).

with_reason(Make, R, S) :-
	Make =.. L0,
	append(L0, [R], L),
	T =.. L,
	format(string(S), "~k .", [T]).

% Whether a URL is one of this node's own, as given or normalised; a connected one is another node's.

this_node(Node) :-
	own(Own),
	(	memberchk(Node, Own) -> true
	;	\+ conn_of(Node, _),
		normalise_url(Node, N),
		memberchk(N, Own)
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
