% A peer node for tests/misc/nodes.sh and nodes_alias_dials.sh, at ws://127.0.0.1:Port/node with tick(2), or the
% Tick given, a 100000-byte limit and any other node_start/1 options given: ctl answers node A's requests, sink counts
% what it is sent, and srv answers calls. peer_wss/2 is the same at wss://127.0.0.1:Port/node, for nodes_wss.sh, and
% peer_behind/4 one listening at Port and Path but named by the URL a proxy in front of it serves, for nodes_proxy.sh.

:- use_module(library(actors/webnodes)).
:- use_module(library(actors)).
:- use_module(library(lists)).

peer(Port, Cookie) :-
	peer(Port, Cookie, 2).

peer(Port, Cookie, Tick) :-
	peer(Port, Cookie, Tick, []).

peer(Port, Cookie, Tick, Opts) :-
	format(atom(Name), "ws://127.0.0.1:~d/node", [Port]),
	append([port(Port), name(Name), cookie(Cookie), tick(Tick), max_message_size(100000)], Opts, Start),
	serve(Start).

peer_wss(Port, Cookie) :-
	format(atom(Name), "wss://127.0.0.1:~d/node", [Port]),
	SSL = [certificate_file('tests/misc/tls_socket_cert.pem'), key_file('tests/misc/tls_socket_key.pem')],
	serve([port(Port), name(Name), cookie(Cookie), tick(2), max_message_size(100000), ssl(SSL)]).

peer_behind(Port, Path, Name, Tick) :-
	serve([port(Port), path(Path), name(Name), cookie(secret), tick(Tick), max_message_size(100000)]).

serve(Start) :-
	node_start(Start),
	actor_spawn(ctl, _, [name(ctl)]),
	actor_spawn(sink(0), _, [name(sink)]),
	actor_spawn(victim(none), _, [name(srv)]),
	actor_recv(_).

ctl :-
	actor_recv(M),
	ctl(M),
	ctl.

ctl(ping(From, X)) :-
	actor_self(Me),
	actor_send(From, pong(Me, X)).
ctl(len(From, A)) :-
	atom_length(A, N),
	actor_send(From, len(N)).
ctl(flood(From, N)) :-
	forall(between(1, N, I), actor_send(From, flood(I))),
	actor_send(From, flood_done).
ctl(busy(Secs, From)) :-		% the thread's tasks aren't time-sliced, so nothing else of this thread runs meanwhile
	get_time(T0),
	End is T0 + Secs,
	busy_until(End),
	actor_send(From, busy_done).

ctl(cross(From, At)) :-
	actor_spawn(crosser(From, At), _).
ctl(nodes(From)) :-
	nodes(Ns),
	actor_send(From, nodes(Ns)).
ctl(stale_slots(From)) :-		% as upgrades whose threads couldn't be made would leave
	'$monotonic_time'(Now),
	Past is Now - 1,
	forall(between(1, 16, I), assertz(webnodes:slot(stale(I), Past))),
	actor_send(From, stale_slots).
ctl(downs(From)) :-
	From = _@Name,
	webnodes:downs_of(Name, N),
	actor_send(From, downs(N)).
ctl(slots(From)) :-
	findall(R, webnodes:slot(R, _), Rs),
	length(Rs, N),
	actor_send(From, slots(N)).

% Step 4: actors of B for A to call, monitor, link to and signal, a watcher of B's on an actor of A, a call from B to
% A, how many facts B holds about other nodes' actors, and a term written to A as given.

ctl(spawn(From, Kind, Opts)) :-
	actor_spawn(victim(From), P, Opts),
	actor_send(From, spawned(Kind, P)).
ctl(watch(From, P)) :-
	actor_spawn(watcher(From, P), _, [trap_exit(true)]).
ctl(call(From, P, Req)) :-
	actor_spawn((catch(actor_call(P, Req, R, 3), error(E, _), R = E), actor_send(From, b_called(R))), _).
ctl(facts(From)) :-
	remote_facts(N),
	actor_send(From, b_facts(N)).
ctl(raw(From, T)) :-
	From = _@A,
	webnodes:conn(A, _, Max, WS, _, _),
	webnodes:send_frame(WS, Max, T, ctl),
	actor_send(From, raw_sent).

% Step 5: a child made for From's pending spawn Ref, as thread '$node' makes one, and killed before it runs; one whose
% reply carries a node down count gone by, which sends after it; and '$node' held busy till A releases it.

ctl(kill_first(From, Ref, MRef)) :-
	From = _@Name,
	webnodes:downs_of(Name, D0),
	actors:'$actor_spawn_for'(true, [link(true), monitor(MRef)], From, reply(Ref, D0), true, Id),
	actor_exit(Id, kill).
ctl(stale_reply(From, Ref)) :-
	From = _@Name,
	webnodes:downs_of(Name, D0),
	Stale is D0 - 1,
	actors:'$actor_spawn_for'(actor_send(From, stale_ran), [], From, reply(Ref, Stale), true, _).
ctl(hold(From)) :-
	assertz(held),
	actor_send(From, held).
ctl(release) :-
	retractall(held).

% Goals A spawns here: one that says how it was spawned, and one that tells A the exit it hears.

spawn_info(From) :-
	actor_self(Me),
	actor_property(Me, name(N)),
	actor_property(Me, trap_exit(T)),
	actor_property(Me, backend(K)),
	actor_send(From, spawn_info([N, T, K])),
	actor_recv(_).

orphan(From) :-
	actor_recv(exit(_, Why)),
	actor_send(From, orphan_got(Why)).

% A victim answers calls, dies as it is told, and tells A of exit messages if it traps them.

victim(From) :-
	actor_recv(M),
	(	M = die(R) -> die(R)
	;	M = '$call'(_, die(R)) -> die(R)
	;	M = '$call'(_, ignore) -> victim(From)
	;	M = '$call'(F, Req) -> actor_reply(F, got(Req)), victim(From)
	;	M = exit(X, R) -> actor_send(From, victim_got(exit(X, R))), victim(From)
	;	victim(From)
	).

die(true) :- !.
die(R) :- actor_self(Me), actor_exit(Me, R).

% A watcher links to and monitors P, an actor of A, and tells A what it hears, which after a node down dials A again.

watcher(From, P) :-
	actor_link(P),
	actor_monitor(P, Ref),
	actor_self(Me),
	actor_send(From, watching(Me)),
	watch_loop(From, Ref).

watch_loop(From, Ref) :-
	actor_recv(M),
	(	M = exit(X, R) -> actor_send(From, b_heard(exit(X, R)))
	;	M = down(Ref, X, R) -> actor_send(From, b_heard(down(X, R)))
	;	true
	),
	watch_loop(From, Ref).

% Links, watches and monitors naming another node's actor.

remote_facts(L-W-M) :-
	findall(x, (actors:'$actor_link'(_, P), nonvar(P), P = _@_), Ls), length(Ls, L),
	findall(x, (actors:'$actor_watch'(_, P, _), nonvar(P), P = _@_), Ws), length(Ws, W),
	findall(x, (actors:'$actor_monitor'(P, _, Q), (nonvar(P), P = _@_ ; nonvar(Q), Q = _@_)), Ms), length(Ms, M).

% At At, it watches A, which dials it, and says so; asked later, it says whether A went down meanwhile.

crosser(From, At) :-
	get_time(Now),
	Secs is max(0, At - Now),
	sleep(Secs),
	From = _@A,
	node_monitor(A),
	actor_self(Me),
	actor_send(From, crossed(Me)),
	actor_recv(report(To)),
	(actor_recv(nodedown(_), [timeout(0)]) -> Down = yes ; Down = no),
	node_demonitor(A),
	actor_send(To, crosser_down(Down)).

busy_until(End) :-
	get_time(Now),
	(Now >= End -> true ; busy_until(End)).

:- dynamic(held/0).

busy_held(End) :-
	get_time(Now),
	(held, Now < End -> busy_held(End) ; true).

sink(N) :-
	actor_recv(M),
	(	M = item(_) -> N1 is N + 1, sink(N1)
	;	M = count(From) -> actor_send(From, count(N)), sink(N)
	;	sink(N)
	).
