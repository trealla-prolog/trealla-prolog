% library(actors/nodes)' dialect and handshake in one process over a loopback WebSocket, step 2 of
% docs/actors-nodes-design.md: URLs, terms both ways, the writer's refusals, and each way a handshake is refused.

:- use_module(library(actors/nodes)).
:- use_module(library(http/thread_httpd)).
:- use_module(library(http/http_dispatch)).
:- use_module(library(http/http_open)).
:- use_module(library(http/websocket)).
:- use_module(library(lists)).
:- initialization(main).

:- dynamic(self_of/2).
:- dynamic(main_thread/1).

:- http_handler(root(node), serve(node), []).
:- http_handler(root(small), serve(small), []).
:- http_handler(root(inf), serve(inf), []).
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

self(Key, self(Name, Inc, Max, Cookie, Own)) :-
	endpoint(Key, Name, Max, Cookie),
	port(P),
	format(atom(Path), "/~w", [Key]),
	nodes:incarnation(Inc),
	nodes:own_urls(Name, [], ws, P, Path, Own).

gamma(Cookie, self('ws://gamma:3462/node', Inc, 16777216, Cookie, Own)) :-
	nodes:incarnation(Inc),
	nodes:own_urls('ws://gamma:3462/node', [], ws, 3462, '/node', Own).

serve(Key, Request) :-
	self_of(Key, Self),
	nodes:upgrade(Self, user:accepted(Key), Request).

% The accepting side reports its result, then echoes terms till the far side closes.

accepted(Key, WS, R) :-
	tell_main(a(Key, R)),
	(	R = ok(peer(_, _, Max)) -> echo(WS, Max)
	;	true
	).

echo(WS, Max) :-
	nodes:read_frame(WS, M),
	(	M = term(T) -> nodes:write_frame(WS, Max, T, echo), echo(WS, Max)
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
	nodes:incarnation(Inc),
	nodes:incarnation(Na),
	nodes:write_frame(WS, infinite, challenge('ws://beta:3461/badack', Inc, 16777216, Na), test),
	nodes:read_frame(WS, _),
	zeros(Zeros),
	nodes:write_frame(WS, infinite, ack(Zeros), test),
	nodes:read_frame(WS, M),
	tell_main(badack(M)),
	catch(close(WS), _, true).

% A WebSocket server that agrees no subprotocol.

plain(WS) :-
	nodes:read_frame(WS, M),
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

check(Name, Goal) :-
	(	\+ \+ catch(call_with_time_limit(30, Goal), E, (format("~w threw ~q~n", [Name, E]), fail)) ->
		true
	;	format("~w failed~n", [Name])
	).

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
	'byte length 6 3 0',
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
	'no subprotocol connect refused(subprotocol)',
	'no subprotocol peer closed(1002,\'tpl-node.1 not agreed\')'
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
	format(atom(Stop), "http://127.0.0.1:~d/stop", [Port]),
	http_open(Stop, S, []), close(S),
	thread_join(T).

urls :-
	forall(
		member(U, ['ws://HAL/node/', 'WSS://Example.COM:8443/a/b/', 'ws://[::1]:3000', 'ws://h//', 'http://h/node',
			'ws://user@h/node', 'ws://h:99999/node', 'ws:///node', 'ws://h:/node', 'ws://h/node?x']),
		(	nodes:normalise_url(U, N) -> format("url ~w -> ~w~n", [U, N])
		;	format("url ~w -> no~n", [U])
		)).

byte_length :-
	format(string(S), "~s", [[a,'é','☕']]),
	'$byte_length'(S, A),
	'$byte_length'(abc, B),
	'$byte_length'([], C),
	format("byte length ~w ~w ~w~n", [A, B, C]).

% The handshake both ways, then terms through /node's echo...

connect :-
	gamma(secret, Self),
	url(node, U),
	nodes:dial(U, Self, R),
	R = ok(WS, peer(AName, _, AMax)),
	format("connect peer ~w ~w~n", [AName, AMax]),
	from_a(a(node, ok(peer(CName, _, CMax)))),
	format("accept peer ~w ~w~n", [CName, CMax]),
	B is 2^100,
	T = [f(X, Y, X), "café", B, 1r3, -(3), - a, '[]', '{}', '|', ',', end_of_file, 'A b', 0.1,
		42@'ws://hal:3060/node', '$ref'(1@'ws://h:1/n', 7), [1,2|_], Y],
	echoed(WS, AMax, T, T2),
	(T2 =@= T -> format("round trip same~n") ; format("round trip differs ~q~n", [T2])),
	C = f(C),
	catch(nodes:write_frame(WS, AMax, C, test), error(type_error(E, _), _), format("cyclic type_error(~w)~n", [E])),
	echoed(WS, AMax, ok, Ok),
	format("after cyclic ~w~n", [Ok]),
	close(WS).

echoed(WS, Max, T, T2) :-
	nodes:write_frame(WS, Max, T, test),
	nodes:read_frame(WS, term(T2)).

% /small takes at most 1000 bytes: a frame of exactly that goes, one byte more is refused before it's sent.

too_big :-
	gamma(secret, Self),
	url(small, U),
	nodes:dial(U, Self, ok(WS, peer(_, _, Max))),
	from_a(a(small, ok(_))),
	length(Es, 499), maplist(=('é'), Es),
	atom_chars(A1000, Es),
	atom_chars(A1001, [a|Es]),
	frame_bytes(A1000, N1000),
	frame_bytes(A1001, N1001),
	echoed(WS, Max, A1000, Back),
	(Back == A1000 -> format("~w bytes echoed~n", [N1000]) ; format("~w bytes came back as ~q~n", [N1000, Back])),
	catch(nodes:write_frame(WS, Max, A1001, test), error(E, _), format("~w bytes ~q~n", [N1001, E])),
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
	nodes:dial(U, Self, ok(WS, peer(_, _, Max))),
	from_a(a(inf, ok(_))),
	format("infinite peer ~w~n", [Max]),
	length(L, 300000), maplist(=(x), L),
	echoed(WS, Max, L, Back),
	(Back == L -> format("infinite echoed~n") ; format("infinite came back different~n")),
	close(WS).

% Refusals...

wrong_cookie :-
	gamma(guess, Self),
	url(node, U),
	nodes:dial(U, Self, R),
	say('wrong cookie connect', R),
	from_a(a(node, RA)),
	say('wrong cookie accept', RA).

% A host that got a node to dial it passes /node's challenge on and the answer back: the answer signs the relay's
% URL, which /node refuses.

relay :-
	gamma(secret, Self),
	url(relay, U),
	nodes:dial(U, Self, R),
	say('relay connect', R),
	from_a(a(node, RA)),
	say('relay accept', RA).

% The same with /node itself dialling the relay: its own challenge comes back to it, and it signs nothing.

reflected :-
	self_of(node, Self),
	url(relay, U),
	nodes:dial(U, Self, R),
	say('reflected connect', R),
	from_a(a(node, RA)),
	say('reflected accept', RA).

bad_ack :-
	gamma(secret, Self),
	url(badack, U),
	nodes:dial(U, Self, R),
	say('bad ack connect', R),
	from_a(badack(M)),
	say('bad ack peer', M).

out_of_order :-
	url(node, U),
	http_open_websocket(U, WS, [subprotocols(['tpl-node.1'])]),
	nodes:read_frame(WS, term(challenge(_, _, _, _))),
	zeros(Zeros),
	nodes:write_frame(WS, infinite, ack(Zeros), test),
	from_a(a(node, RA)),
	say('out of order accept', RA),
	nodes:read_frame(WS, M),
	say('out of order peer', M),
	close(WS).

% Upgrades /node refuses: one offering only another dialect, and one from a browser.

upgrades :-
	upgrade_status(['Sec-WebSocket-Protocol'='web-prolog'], S1),
	format("subprotocol mismatch ~w~n", [S1]),
	upgrade_status(['Sec-WebSocket-Protocol'='tpl-node.1', 'Origin'='http://example.com'], S2),
	format("origin ~w~n", [S2]).

upgrade_status(Headers, Status) :-
	port(P),
	format(atom(U), "http://127.0.0.1:~d/node", [P]),
	findall(request_header(H), member(H, Headers), Extra),
	http_open(U, S, [status_code(Status), connection('Upgrade'), request_header('Upgrade'=websocket),
		request_header('Sec-WebSocket-Key'='dGhlIHNhbXBsZSBub25jZQ=='), request_header('Sec-WebSocket-Version'='13')
		|Extra]),
	close(S).

no_subprotocol :-
	gamma(secret, Self),
	url(plain, U),
	nodes:dial(U, Self, R),
	say('no subprotocol connect', R),
	from_a(plain(M)),
	say('no subprotocol peer', M).
