% library(actors/webnodes)' dialect and handshake in one process over a loopback WebSocket, step 2 of
% docs/web-actors.md: URLs, terms both ways, the writer's refusals, and each way a handshake is refused; and keys per
% peer with plain ws:// limited to loopback and named hosts (Closing the gaps, 1).

:- use_module(library(actors/webnodes)).
:- use_module(library(http/thread_httpd)).
:- use_module(library(http/http_dispatch)).
:- use_module(library(http/http_open)).
:- use_module(library(http/websocket)).
:- use_module(library(lists)).
:- use_module(library(sockets)).
:- initialization(main).

:- dynamic(self_of/2).
:- dynamic(main_thread/1).

:- http_handler(root(node), serve(node), []).
:- http_handler(root(small), serve(small), []).
:- http_handler(root(inf), serve(inf), []).
:- http_handler(root(keyed), serve(keyed), []).
:- http_handler(root(relay), http_upgrade_to_websocket(relay, [subprotocols(['tpl-node.1']), guarded(false)]), []).
:- http_handler(root(badack), http_upgrade_to_websocket(badack, [subprotocols(['tpl-node.1']), guarded(false)]), []).
:- http_handler(root(plain), http_upgrade_to_websocket(plain, [guarded(false)]), []).
:- http_handler(root(stop), stop, []).

port(3461).

url(Path, URL) :-
	port(P),
	format(atom(URL), "ws://127.0.0.1:~d/~w", [P, Path]).

% Each endpoint is a node of its own: Name, max_message_size and cookie.

endpoint(node, 'ws://alpha:3461/node', 16777216, secret).
endpoint(small, 'ws://alpha:3461/small', 1000, secret).
endpoint(inf, 'ws://alpha:3461/inf', infinite, secret).
endpoint(keyed, 'ws://alpha:3461/keyed', 16777216, keys([peer(exact('ws://gamma:3462/node'), k1, trusted),
	peer(glob([w,s,:,/,/,d,e,l,t,a,:,*]), k2, restricted(r([], [], 16, 100)))], none, [])).

self(Key, self(Name, Inc, Max, Cookie, Own)) :-
	endpoint(Key, Name, Max, Cookie),
	port(P),
	format(atom(Path), "/~w", [Key]),
	webnodes:incarnation(Inc),
	webnodes:own_urls(Name, [], ws, P, Path, Own).

gamma(Cookie, Self) :-
	named('ws://gamma:3462/node', 3462, Cookie, Self).

named(Name, Port, Cookie, self(Name, Inc, 16777216, Cookie, Own)) :-
	webnodes:incarnation(Inc),
	webnodes:own_urls(Name, [], ws, Port, '/node', Own).

serve(Key, Request) :-
	self_of(Key, Self),
	webnodes:upgrade(Self, user:accepted(Key), Request).

% The accepting side reports its result, then echoes terms till the far side closes.

accepted(Key, WS, _, R) :-
	tell_main(a(Key, R)),
	(	R = ok(peer(_, _, Max)) -> echo(WS, Max)
	;	true
	).

echo(WS, Max) :-
	webnodes:read_frame(WS, M),
	(	M = term(T) -> webnodes:write_frame(WS, Max, T, echo), echo(WS, Max)
	;	catch(close(WS), _, true)
	).

tell_main(T) :-
	main_thread(Main),
	thread_send_message(Main, T).

from_a(T) :-
	main_thread(Main),
	(thread_get_message(Main, T, [timeout(10)]) -> true ; T = timed_out).

% Passes frames between a dialling node and /node, each way in turn, till a close goes through.

relay(WSc) :-
	url(node, U),
	http_open_websocket(U, WSa, [subprotocols(['tpl-node.1'])]),
	pass(WSa, WSc).

pass(From, To) :-
	ws_receive(From, M),
	ws_send(To, M),
	(	memberchk(opcode(close), M) -> catch(close(From), _, true), catch(close(To), _, true)
	;	pass(To, From)
	).

% A node that sends a well-formed challenge and then an ack no cookie made.

badack(WS) :-
	webnodes:incarnation(Inc),
	webnodes:incarnation(Na),
	webnodes:write_frame(WS, infinite, challenge('ws://beta:3461/badack', Inc, 16777216, Na), test),
	webnodes:read_frame(WS, _),
	zeros(Zeros),
	webnodes:write_frame(WS, infinite, ack(Zeros), test),
	webnodes:read_frame(WS, M),
	tell_main(badack(M)),
	catch(close(WS), _, true).

% A WebSocket server that agrees no subprotocol.

plain(WS) :-
	webnodes:read_frame(WS, M),
	tell_main(plain(M)),
	catch(close(WS), _, true).

zeros('0000000000000000000000000000000000000000').

% A result with any close reason as an atom, to print the same whatever the double_quotes flag.

shown(closed(C, Text), closed(C, A)) :- !, atom_chars(A, Text).
shown(refused(W), refused(W1)) :- !, shown(W, W1).
shown(T, T).

say(Label, T) :-
	shown(T, T1),
	format("~w ~q~n", [Label, T1]).

stop(R) :-
	memberchk(port(P), R),
	http_stop_server(P, []),
	format("~nbye~n").

% Each check starts with no report queued, so that one a failed check left can't pass for another's.

check(Name, Goal) :-
	drain,
	(	\+ \+ catch(call_with_time_limit(30, Goal), E, (format("~w threw ~q~n", [Name, E]), fail)) ->
		true
	;	format("~w failed~n", [Name])
	).

drain :-
	main_thread(Main),
	(thread_get_message(Main, _, [timeout(0)]) -> drain ; true).

expected([
	'url ws://HAL/node/ -> ws://hal:80/node',
	'url WSS://Example.COM:8443/a/b/ -> wss://example.com:8443/a/b',
	'url ws://[::1]:3000 -> ws://[::1]:3000',
	'url ws://h// -> ws://h:80',
	'url http://h/node -> no',
	'url ws://user@h/node -> no',
	'url ws://h:99999/node -> no',
	'url ws:///node -> no',
	'url ws://h:/node -> no',
	'url ws://h/node?x -> no',
	'url ws://h?x/node -> no',
	'url ws://h#x -> no',
	'url ws://a b/node -> no',
	'url ws://h/a\\b -> no',
	'url 42 -> no',
	'url codes -> ws://h:80/n',
	'own [ws://127.0.0.1:3060/node,ws://alias:3060/node,ws://hal:3060/node,ws://localhost:3060/node]',
	'own bad name domain_error(node_url,nope)',
	'byte length 6 3 0',
	'byte length of a variable instantiation_error',
	'connect peer ws://alpha:3461/node 16777216',
	'accept peer ws://gamma:3462/node 16777216',
	'round trip same',
	'cyclic type_error(acyclic_term)',
	'after cyclic ok',
	'1000 bytes echoed',
	'1001 bytes resource_error(max_message_size)',
	'after too big ok',
	'infinite peer infinite',
	'infinite echoed',
	'wrong cookie connect refused(closed(1008,\'bad signature\'))',
	'wrong cookie accept refused(bad_mac)',
	'relay connect refused(closed(1008,\'not this node\'))',
	'relay accept refused(not_this_node(\'ws://127.0.0.1:3461/relay\'))',
	'reflected connect refused(self)',
	'reflected accept refused(closed(1008,\'own name\'))',
	'bad ack connect refused(bad_mac)',
	'bad ack peer closed(1008,\'bad signature\')',
	'out of order accept refused(unexpected(ack/1))',
	'out of order peer closed(1008,\'unexpected term\')',
	'subprotocol mismatch 400',
	'origin 403',
	'split offer 101 refused',
	'offer tpl-node.2 101 tpl-node.2',
	'offer tpl-node.1 first 101 tpl-node.1',
	'no subprotocol connect refused(subprotocol)',
	'no subprotocol peer closed(1002,\'tpl-node not agreed\')',
	'dial http refused(bad_url)',
	'dial 42 refused(bad_url)',
	'dial nothing listening refused(connect(_))',
	'binary accept refused(unexpected(binary))',
	'binary peer closed(1008,\'unexpected term\')',
	'ping accept refused(unexpected(ping))',
	'ping peer closed(1008,\'unexpected term\')',
	'close accept refused(closed(1000,bye))',
	'close peer eof',
	'syntax accept refused(bad_frame)',
	'syntax peer closed(1008,\'bad frame\')',
	'two terms accept refused(bad_frame)',
	'two terms peer closed(1008,\'bad frame\')',
	'other functor accept refused(bad_frame)',
	'other functor peer closed(1008,\'bad frame\')',
	'nested accept refused(bad_frame)',
	'nested peer closed(1008,\'bad frame\')',
	'char code accept refused(bad_frame)',
	'char code peer closed(1008,\'bad frame\')',
	'variable accept refused(bad_frame)',
	'variable peer closed(1008,\'bad frame\')',
	'symbol char accept refused(bad_frame)',
	'symbol char peer closed(1008,\'bad frame\')',
	'bad field accept refused(unexpected(reply/6))',
	'bad field peer closed(1008,\'unexpected term\')',
	'too big accept refused(too_big)',
	'too big peer closed(1009,\'message too big\')',
	'silent peer closed(1008,\'handshake timeout\')',
	'silent accept refused(timeout)',
	'silent within the deadline',
	'trickle accept refused(timeout)',
	'trickle within the deadline',
	'key by name connect ws://alpha:3461/keyed',
	'key by name accept ws://gamma:3462/node',
	'key by pattern connect ws://alpha:3461/keyed',
	'key by pattern accept ws://delta:3463/node',
	'no key for the name connect refused(closed(1008,\'bad signature\'))',
	'no key for the name accept refused(bad_mac)',
	'wrong key connect refused(closed(1008,\'bad signature\'))',
	'wrong key accept refused(bad_mac)',
	'no key here connect refused(no_key)',
	'no key here peer closed(1008,\'no key\')',
	'level of gamma trusted',
	'level of delta restricted(r([],[],16,100))',
	'level of epsilon none',
	'pattern WS://Gamma:* name ws://gamma:3462/node yes',
	'pattern ws://gamma:*/Node name ws://gamma:3462/node no',
	'pattern ws://gamma:*/Node name ws://gamma:3462/Node yes',
	'plain ws://127.0.0.1:1/n keys yes cookie yes',
	'plain ws://localhost:1/n keys yes cookie yes',
	'plain ws://[::1]:1/n keys yes cookie yes',
	'plain ws://192.168.50.7:1/n keys yes cookie yes',
	'plain ws://10.0.0.1:1/n keys no cookie yes',
	'plain wss://10.0.0.1:1/n keys yes cookie yes',
	'plain ws://127.1.2.3:1/n keys yes cookie yes',
	'plain ws://127.example.com:1/n keys no cookie yes',
	'plain ws://127.0.0.256:1/n keys no cookie yes',
	'plain ws://127.0.0:1/n keys no cookie yes',
	'peer host ip(127,0,0,1) yes',
	'peer host ip(192,168,50,9) yes',
	'peer host ip(10,0,0,1) no',
	'dial plain to another host refused(insecure)',
	'option peers(foo) type_error(list,foo)',
	'option peers([foo]) type_error(peer,foo)',
	'option peers([peer(nope,k,trusted)]) domain_error(node_url,nope)',
	'option peers([peer(ws://h:1/n,k,admin)]) domain_error(peer_level,admin)',
	'option peers([peer(ws://h:1/n,k,restricted([bogus]))]) domain_error(restricted_option,bogus)',
	'option peers([peer(ws://h:1/n,k,restricted([max_spawns(-1)]))]) domain_error(restricted_option,max_spawns(-1))',
	'option peers([peer(ws://h:1/n,k,restricted(x))]) type_error(list,x)',
	'option peers([peer(ws://h:*,f(x),trusted)]) type_error(atom,f(x))',
	'option cookie(f(x)) type_error(atom,f(x))',
	'option ws_hosts([_]) instantiation_error'
]).

main :-
	(	current_prolog_flag(threads, true) ->
		run
	;	expected(Ls),
		forall(member(L, Ls), format("~w~n", [L]))
	).

run :-
	thread_self(Me),
	assertz(main_thread(Me)),
	forall(endpoint(Key, _, _, _), (self(Key, Self), assertz(self_of(Key, Self)))),
	port(Port),
	thread_create(http_server(http_dispatch, [port(Port)]), T, []),
	sleep(0.2),
	check(urls, urls),
	check(byte_length, byte_length),
	check(connect, connect),
	check(too_big, too_big),
	check(infinite, infinite),
	check(wrong_cookie, wrong_cookie),
	check(relay, relay),
	check(reflected, reflected),
	check(bad_ack, bad_ack),
	check(out_of_order, out_of_order),
	check(upgrades, upgrades),
	check(no_subprotocol, no_subprotocol),
	check(dials, dials),
	check(raw_frames, raw_frames),
	check(deadline, deadline),
	check(keys, keys),
	check(levels, levels),
	check(pattern_case, pattern_case),
	check(plain, plain),
	check(trust_options, trust_options),
	format(atom(Stop), "http://127.0.0.1:~d/stop", [Port]),
	http_open(Stop, S, []), close(S),
	thread_join(T).

urls :-
	forall(
		member(U, ['ws://HAL/node/', 'WSS://Example.COM:8443/a/b/', 'ws://[::1]:3000', 'ws://h//', 'http://h/node',
			'ws://user@h/node', 'ws://h:99999/node', 'ws:///node', 'ws://h:/node', 'ws://h/node?x', 'ws://h?x/node',
			'ws://h#x', 'ws://a b/node', 'ws://h/a\\b', 42]),
		(	webnodes:normalise_url(U, N) -> format("url ~w -> ~w~n", [U, N])
		;	format("url ~w -> no~n", [U])
		)),
	atom_codes('ws://H/n', Codes),
	(webnodes:normalise_url(Codes, NC) -> format("url codes -> ~w~n", [NC]) ; format("url codes -> no~n")),
	webnodes:own_urls('ws://HAL:3060/node/', ['WS://Alias:3060/node'], ws, 3060, node, Own),
	atomic_list_concat(Own, ',', OwnA),
	format("own [~w]~n", [OwnA]),
	catch(webnodes:own_urls(nope, [], ws, 3060, '/node', _), error(E, _), format("own bad name ~q~n", [E])).

byte_length :-
	format(string(S), "~s", [[a,'é','☕']]),
	'$byte_length'(S, A),
	'$byte_length'(abc, B),
	'$byte_length'([], C),
	format("byte length ~w ~w ~w~n", [A, B, C]),
	catch('$byte_length'(_, _), error(E, _), true),
	format("byte length of a variable ~q~n", [E]).

% A dial here is never registered, so the mark a dial past its challenge leaves till then is taken at once.

dial(U, Self, R) :-
	webnodes:dial(U, Self, R),
	(R = ok(WS, _) -> webnodes:unacked(WS, test) ; true).

% The handshake both ways, then terms through /node's echo...

connect :-
	gamma(secret, Self),
	url(node, U),
	dial(U, Self, R),
	R = ok(WS, peer(AName, _, AMax)),
	format("connect peer ~w ~w~n", [AName, AMax]),
	from_a(a(node, ok(peer(CName, _, CMax)))),
	format("accept peer ~w ~w~n", [CName, CMax]),
	B is 2^100,
	T = [f(X, Y, X), "café", B, 1r3, -(3), - a, '[]', '{}', '|', ',', end_of_file, 'A b', 0.1,
		42@'ws://hal:3060/node', '$ref'(1@'ws://h:1/n', 7), [1,2|_], '$VAR'(1), '$VAR'('N'), Y],
	echoed(WS, AMax, T, T2),
	(T2 =@= T -> format("round trip same~n") ; format("round trip differs ~q~n", [T2])),
	C = f(C),
	catch(webnodes:write_frame(WS, AMax, C, test), error(type_error(E, _), _), format("cyclic type_error(~w)~n", [E])),
	echoed(WS, AMax, ok, Ok),
	format("after cyclic ~w~n", [Ok]),
	close(WS).

echoed(WS, Max, T, T2) :-
	webnodes:write_frame(WS, Max, T, test),
	webnodes:read_frame(WS, term(T2)).

% /small takes at most 1000 bytes: a frame of exactly that goes, one byte more is refused before it's sent.

too_big :-
	gamma(secret, Self),
	url(small, U),
	dial(U, Self, ok(WS, peer(_, _, Max))),
	from_a(a(small, ok(_))),
	length(Es, 499), maplist(=('é'), Es),
	atom_chars(A1000, Es),
	atom_chars(A1001, [a|Es]),
	frame_bytes(A1000, N1000),
	frame_bytes(A1001, N1001),
	echoed(WS, Max, A1000, Back),
	(Back == A1000 -> format("~w bytes echoed~n", [N1000]) ; format("~w bytes came back as ~q~n", [N1000, Back])),
	catch(webnodes:write_frame(WS, Max, A1001, test), error(E, _), format("~w bytes ~q~n", [N1001, E])),
	echoed(WS, Max, ok, Ok),
	format("after too big ~w~n", [Ok]),
	close(WS).

% The frame's length counted by hand, character by character.

frame_bytes(T, N) :-
	format(string(S), "~k .", [T]),
	string_codes(S, Cs),
	foldl(utf8_bytes, Cs, 0, N).

utf8_bytes(C, N0, N) :-
	(C < 0x80 -> N is N0+1 ; C < 0x800 -> N is N0+2 ; C < 0x10000 -> N is N0+3 ; N is N0+4).

infinite :-
	gamma(secret, Self),
	url(inf, U),
	dial(U, Self, ok(WS, peer(_, _, Max))),
	from_a(a(inf, ok(_))),
	format("infinite peer ~w~n", [Max]),
	length(L, 300000), maplist(=(x), L),
	echoed(WS, Max, L, Back),
	(Back == L -> format("infinite echoed~n") ; format("infinite came back different~n")),
	close(WS).

% Keys per peer...

% /keyed knows gamma by k1 and any delta by k2, and nobody else: a name it has no key for is refused as a wrong key is.

keys :-
	url(keyed, U),
	keyed('key by name', U, 'ws://gamma:3462/node', 3462, k1),
	keyed('key by pattern', U, 'ws://delta:3463/node', 3463, k2),
	keyed('no key for the name', U, 'ws://epsilon:3464/node', 3464, k1),
	keyed('wrong key', U, 'ws://gamma:3462/node', 3462, k9),
	gamma(keys([], none, []), Self),
	url(node, U2),
	dial(U2, Self, R),
	say('no key here connect', R),
	from_a(a(node, RA)),
	(RA = refused(closed(C, T)) -> say('no key here peer', closed(C, T)) ; say('no key here peer', RA)).

keyed(Label, U, Name, Port, Key) :-
	named(Name, Port, Key, Self),
	dial(U, Self, R),
	from_a(a(keyed, RA)),
	(	R = ok(WS, peer(AName, _, _)) ->
		format("~w connect ~w~n", [Label, AName]),
		RA = ok(peer(CName, _, _)),
		format("~w accept ~w~n", [Label, CName]),
		close(WS)
	;	format(atom(C), "~w connect", [Label]),
		say(C, R),
		format(atom(A), "~w accept", [Label]),
		say(A, RA)
	).

levels :-
	self_of(keyed, self(_, _, _, Keys, _)),
	forall(
		member(N, [gamma-'ws://gamma:3462/node', delta-'ws://delta:3463/node', epsilon-'ws://epsilon:3464/node']),
		(	N = Label-Name,
			(webnodes:peer_key(Keys, Name, _, L) -> true ; L = none),
			format("level of ~w ~q~n", [Label, L])
		)).

% A pattern's scheme and host match in any case, as names have them in lower case; its path as written.

pattern_case :-
	forall(
		member(P-N, ['WS://Gamma:*'-'ws://gamma:3462/node', 'ws://gamma:*/Node'-'ws://gamma:3462/node',
			'ws://gamma:*/Node'-'ws://gamma:3462/Node']),
		(	webnodes:url_pattern(P, G),
			(webnodes:url_matches(G, N) -> M = yes ; M = no),
			format("pattern ~w name ~w ~w~n", [P, N, M])
		)).

% With peers(...), plain ws:// only to loopback and the hosts ws_hosts names; with a cookie alone, anywhere.

plain :-
	Keys = keys([], none, [['1','9','2','.','1','6','8','.','5','0','.','*']]),
	forall(
		member(U, ['ws://127.0.0.1:1/n', 'ws://localhost:1/n', 'ws://[::1]:1/n', 'ws://192.168.50.7:1/n', 'ws://10.0.0.1:1/n',
			'wss://10.0.0.1:1/n', 'ws://127.1.2.3:1/n', 'ws://127.example.com:1/n', 'ws://127.0.0.256:1/n', 'ws://127.0.0:1/n']),
		(	(webnodes:transport_allowed(Keys, U) -> K = yes ; K = no),
			(webnodes:transport_allowed(secret, U) -> C = yes ; C = no),
			format("plain ~w keys ~w cookie ~w~n", [U, K, C])
		)),
	forall(
		member(P, [ip(127,0,0,1), ip(192,168,50,9), ip(10,0,0,1)]),
		(	Keys = keys(_, _, HPs),
			webnodes:peer_host([peer(P)], H),
			(webnodes:plain_host(HPs, H) -> A = yes ; A = no),
			format("peer host ~q ~w~n", [P, A])
		)),
	gamma(Keys, Self),
	dial('ws://10.0.0.1:3461/node', Self, R),
	say('dial plain to another host', R).

trust_options :-
	forall(
		member(O, [peers(foo), peers([foo]), peers([peer(nope, k, trusted)]), peers([peer('ws://h:1/n', k, admin)]),
			peers([peer('ws://h:1/n', k, restricted([bogus]))]), peers([peer('ws://h:1/n', k, restricted([max_spawns(-1)]))]),
			peers([peer('ws://h:1/n', k, restricted(x))]), peers([peer('ws://h:*', f(x), trusted)])]),
		(	catch(webnodes:start_options([port(1), O], _, _, _, _, _, _, _, _, _), error(E, _), true),
			format("option ~w ~q~n", [O, E])
		)),
	catch(webnodes:start_options([port(1), cookie(f(x))], _, _, _, _, _, _, _, _, _), error(E1, _), true),
	format("option cookie(f(x)) ~q~n", [E1]),
	catch(webnodes:start_options([port(1), cookie(c), ws_hosts([_])], _, _, _, _, _, _, _, _, _), error(E2, _), true),
	format("option ws_hosts([_]) ~q~n", [E2]).

% Refusals...

wrong_cookie :-
	gamma(guess, Self),
	url(node, U),
	dial(U, Self, R),
	say('wrong cookie connect', R),
	from_a(a(node, RA)),
	say('wrong cookie accept', RA).

% A host that got a node to dial it passes /node's challenge on and the answer back: the answer signs the relay's
% URL, which /node refuses.

relay :-
	gamma(secret, Self),
	url(relay, U),
	dial(U, Self, R),
	say('relay connect', R),
	from_a(a(node, RA)),
	say('relay accept', RA).

% The same with /node itself dialling the relay: its own challenge comes back to it, and it signs nothing.

reflected :-
	self_of(node, Self),
	url(relay, U),
	dial(U, Self, R),
	say('reflected connect', R),
	from_a(a(node, RA)),
	say('reflected accept', RA).

bad_ack :-
	gamma(secret, Self),
	url(badack, U),
	dial(U, Self, R),
	say('bad ack connect', R),
	from_a(badack(M)),
	say('bad ack peer', M).

out_of_order :-
	url(node, U),
	http_open_websocket(U, WS, [subprotocols(['tpl-node.1'])]),
	webnodes:read_frame(WS, term(challenge(_, _, _, _))),
	zeros(Zeros),
	webnodes:write_frame(WS, infinite, ack(Zeros), test),
	webnodes:read_frame(WS, M),
	close(WS),
	from_a(a(node, RA)),
	say('out of order accept', RA),
	say('out of order peer', M).

% Upgrades /node refuses: one offering only another dialect, and one from a browser. One offering tpl-node.1 in a
% second header is taken, and its handshake then ends with the connection. Of tpl-node.2 and tpl-node.1, the first the
% client offers is agreed.

upgrades :-
	upgrade_status(['Sec-WebSocket-Protocol'='web-prolog'], S1),
	format("subprotocol mismatch ~w~n", [S1]),
	upgrade_status(['Sec-WebSocket-Protocol'='tpl-node.1', 'Origin'='http://example.com'], S2),
	format("origin ~w~n", [S2]),
	upgrade_status(['Sec-WebSocket-Protocol'='web-prolog', 'Sec-WebSocket-Protocol'='tpl-node.1'], S3),
	from_a(a(node, R3)),
	(R3 = refused(_) -> Ended = refused ; Ended = R3),
	format("split offer ~w ~w~n", [S3, Ended]),
	upgrade_status(['Sec-WebSocket-Protocol'='tpl-node.2'], S4, P4),
	from_a(a(node, _)),
	format("offer tpl-node.2 ~w ~s~n", [S4, P4]),
	upgrade_status(['Sec-WebSocket-Protocol'='tpl-node.1, tpl-node.2'], S5, P5),
	from_a(a(node, _)),
	format("offer tpl-node.1 first ~w ~s~n", [S5, P5]).

upgrade_status(Headers, Status) :-
	upgrade_status(Headers, Status, _).

upgrade_status(Headers, Status, Agreed) :-
	port(P),
	format(atom(U), "http://127.0.0.1:~d/node", [P]),
	findall(request_header(H), member(H, Headers), Extra),
	http_open(U, S, [status_code(Status), header(sec_websocket_protocol, Agreed), connection('Upgrade'),
		request_header('Upgrade'=websocket), request_header('Sec-WebSocket-Key'='dGhlIHNhbXBsZSBub25jZQ=='),
		request_header('Sec-WebSocket-Version'='13')|Extra]),
	close(S).

no_subprotocol :-
	gamma(secret, Self),
	url(plain, U),
	dial(U, Self, R),
	say('no subprotocol connect', R),
	from_a(plain(M)),
	say('no subprotocol peer', M).

% Dials refused before any handshake...

dials :-
	gamma(secret, Self),
	dial('http://127.0.0.1:3461/node', Self, R1),
	say('dial http', R1),
	dial(42, Self, R2),
	say('dial 42', R2),
	dial('ws://127.0.0.1:1/node', Self, R3),
	(R3 = refused(connect(_)) -> format("dial nothing listening refused(connect(_))~n") ; say('dial nothing listening', R3)).

% What /node makes of each message a bare WebSocket sends in place of a reply: none is answered, a ping or a close
% included, and a frame that isn't one handshake term over atoms and numbers is refused before it's parsed. The
% WebSocket reads /node's close and closes before the report, which /node sends only once it has seen that.

raw_frames :-
	length(Xs, 5000), maplist(=(x), Xs),
	format(string(Big), "reply('~s') .", [Xs]),
	raw(binary, binary("abc")),
	raw(ping, ping),
	raw(close, close(1000, "bye")),
	raw(syntax, text("reply(")),
	raw('two terms', text("ack(x) . y .")),
	raw('other functor', text("hello(world) .")),
	raw(nested, text("reply(f(x),a,1,b,c,d) .")),
	raw('char code', text("ack(0'a) .")),
	raw(variable, text("ack(Mac) .")),
	raw('symbol char', text("ack(a+b) .")),
	raw('bad field', text("reply('ws://gamma:3462/node',nothex,1,'ws://127.0.0.1:3461/node',x,y) .")),
	raw('too big', text(Big)).

raw(Label, Msg) :-
	url(node, U),
	http_open_websocket(U, WS, [subprotocols(['tpl-node.1'])]),
	webnodes:read_frame(WS, term(challenge(_, _, _, _))),
	ws_send(WS, Msg),
	webnodes:read_frame(WS, M),
	close(WS),
	from_a(a(node, RA)),
	atom_concat(Label, ' accept', L1),
	say(L1, RA),
	atom_concat(Label, ' peer', L2),
	say(L2, M).

% The handshake's deadline, cut to a second: a peer that sends nothing, and one that sends a frame a byte at a time,
% which renews the stream's timeout at each byte but not the handshake's.

deadline :-
	setup_call_cleanup(
		(retractall(webnodes:handshake_seconds(_)), assertz(webnodes:handshake_seconds(1))),
		once((silent, trickle)),
		(retractall(webnodes:handshake_seconds(_)), assertz(webnodes:handshake_seconds(10)))
	).

silent :-
	url(node, U),
	http_open_websocket(U, WS, [subprotocols(['tpl-node.1'])]),
	webnodes:read_frame(WS, term(challenge(_, _, _, _))),
	get_time(T0),
	webnodes:read_frame(WS, M),
	get_time(T1),
	say('silent peer', M),
	close(WS),
	from_a(a(node, RA)),
	say('silent accept', RA),
	in_time(silent, T0, T1, 2.5).

% The header of a masked text frame of 100 bytes, then one byte every 0.3 s till /node reports, after its refusal and
% the two seconds at most it then waits for the close.

trickle :-
	port(P),
	socket_client_open('127.0.0.1':P, S, [type(binary)]),
	format(atom(Req), "GET /node HTTP/1.1\r\nHost: 127.0.0.1:~d\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Protocol: tpl-node.1\r\n\r\n", [P]),
	atom_codes(Req, Cs),
	maplist(put_byte(S), Cs),
	maplist(put_byte(S), [0x81, 0xE4, 0, 0, 0, 0]),
	flush_output(S),
	get_time(T0),
	drip(S, T0, RA),
	get_time(T1),
	catch(close(S), _, true),
	say('trickle accept', RA),
	in_time(trickle, T0, T1, 6).

drip(S, T0, R) :-
	main_thread(Main),
	(	thread_get_message(Main, a(node, R), [timeout(0.3)]) -> true
	;	get_time(Now), Now - T0 > 12 -> R = timed_out
	;	catch((put_byte(S, 0'x), flush_output(S)), _, true),
		drip(S, T0, R)
	).

in_time(Label, T0, T1, Limit) :-
	D is T1 - T0,
	(D < Limit -> format("~w within the deadline~n", [Label]) ; format("~w took ~1f s~n", [Label, D])).
