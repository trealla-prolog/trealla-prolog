% Node A of tests/misc/nodes.sh, at ws://127.0.0.1:3461/node with tick(2). It drives B (nodes/peer.pl, port 3462), C
% (port 3463, another cookie) and D (port 3464, tick(30)), and is given B's process id to stop and kill it.

:- use_module(library(actors/webnodes)).
:- use_module(library(actors)).
:- use_module(library(sockets)).
:- use_module(library(lists)).

a('ws://127.0.0.1:3461/node').
b('ws://127.0.0.1:3462/node').
c('ws://127.0.0.1:3463/node').
d('ws://127.0.0.1:3464/node').

main(BPid) :-
	a(A), b(B), c(C), d(D),
	node_start([port(3461), name(A), cookie(secret), tick(2)]),
	await_node(B, 100),
	await_port(3463, 100),
	await_port(3464, 100),
	sends(B),
	limits(B),
	traffic(B),
	busy_peer(B),
	timers(B),
	disconnect(B),
	self_aliases,
	crossing(B),
	alias_redial(B),
	slots_reclaimed(B),
	io_restart(B),
	mixed_ticks(D),
	cookie(C),
	handshakes(B),
	silent(B),
	restart(A, B),
	stopped(B, BPid),
	killed(B, BPid),
	halt.

% Sends both ways, by name and by Pid; ones to nobody are dropped. A cyclic message is refused for another node, and
% still taken locally.

sends(B) :-
	actor_self(Me),
	actor_send(ctl@B, ping(Me, 1)),
	recv(pong(P, 1), R1),
	say(name_send, R1),
	(nonvar(P), P = _@B -> say(reply_pid_names_b, yes) ; say(reply_pid_names_b, P)),
	actor_send(P, ping(Me, 2)),
	recv(pong(_, 2), R2),
	say(pid_send, R2),
	actor_send(nobody@B, x),
	actor_send(999999@B, x),
	actor_send(ctl@B, ping(Me, 3)),
	recv(pong(_, 3), R3),
	say(sends_to_nobody_dropped, R3),
	nodes(Ns),
	say(nodes, Ns),
	X = f(X),
	e(actor_send(ctl@B, X), cyclic_remote),
	actor_send(Me, X),
	(actor_recv(f(Y), [timeout(1)]), Y = f(_) -> say(cyclic_local, got) ; say(cyclic_local, none)).

% B's limit is 100000 bytes: a message over it is refused at the sender, and the connection kept.

limits(B) :-
	actor_self(Me),
	length(L1, 50000), maplist(=(a), L1), atom_chars(Big, L1),
	actor_send(ctl@B, len(Me, Big)),
	recv(len(N), R1),
	say(under_limit, R1-N),
	length(L2, 150000), maplist(=(a), L2), atom_chars(Huge, L2),
	e(actor_send(ctl@B, len(Me, Huge)), over_limit),
	actor_send(ctl@B, ping(Me, 4)),
	recv(pong(_, 4), R2),
	say(connection_kept, R2).

% Heavy traffic both ways for longer than tick(2): B floods A while A sends to B's sink for 3 s.

traffic(B) :-
	actor_self(Me),
	node_monitor(B),
	actor_send(ctl@B, flood(Me, 20000)),
	get_time(T0),
	End is T0 + 3,
	send_items(B, End, 0, Sent),
	floods(1, 20000, Got),
	say(floods_in_order, Got),
	actor_send(sink@B, count(Me)),
	recv(count(Counted), R),
	(Counted == Sent -> say(items_counted, R) ; say(items_counted, Counted/Sent)),
	nodedown_since(traffic_nodedown),
	node_demonitor(B).

send_items(B, End, N0, N) :-
	get_time(Now),
	(	Now >= End -> N = N0
	;	actor_send(sink@B, item(N0)),
		N1 is N0 + 1,
		send_items(B, End, N1, N)
	).

floods(I, Max, Got) :-
	(	I > Max -> (actor_recv(flood_done, [timeout(5)]) -> Got = all ; Got = no_done)
	;	actor_recv(flood(J), [timeout(5)]) -> (J == I -> I1 is I + 1, floods(I1, Max, Got) ; Got = out_of_order(I, J))
	;	Got = missing(I)
	).

% An actor on B loops without yielding for longer than tick(2): B's writers tick from a thread of their own, so the
% node stays up.

busy_peer(B) :-
	actor_self(Me),
	node_monitor(B),
	actor_send(ctl@B, busy(3, Me)),
	(actor_recv(busy_done, [timeout(10)]) -> say(busy_done, got) ; say(busy_done, timeout)),
	nodedown_since(busy_nodedown),
	node_demonitor(B).

timers(B) :-
	actor_self(Me),
	actor_send_after(0.2, ctl@B, ping(Me, t), _),
	recv(pong(_, t), R),
	say(remote_timer, R),
	X = f(X),
	e(actor_send_after(1, ctl@B, X, _), cyclic_remote_timer).

% node_disconnect/1 tells node_monitor/1's holders, and a later send connects again.

disconnect(B) :-
	actor_self(Me),
	node_monitor(B),
	node_disconnect(B),
	recv(nodedown(B), R1),
	say(disconnect_nodedown, R1),
	nodes(Ns1),
	say(nodes_after_disconnect, Ns1),
	node_disconnect(B),
	say(disconnect_twice, ok),
	actor_send(ctl@B, ping(Me, 5)),
	recv(pong(_, 5), R2),
	say(send_connects_again, R2),
	nodes(Ns2),
	say(nodes_after_send, Ns2).

% C has another cookie, so no connection is made.

cookie(C) :-
	catch(node_connect(C), error(F, context(_, closed(Code, Text))), true),
	atom_string(T, Text),
	say(wrong_cookie, F-closed(Code, T)),
	node_monitor(C),
	recv(nodedown(C), R),
	say(wrong_cookie_nodedown, R),
	actor_send(1@C, x),
	say(wrong_cookie_send, dropped),
	nodes(Ns),
	say(nodes_after_wrong_cookie, Ns).

% 16 accepted connections in their handshake at once hold every place, so the next upgrade gets 503.

handshakes(B) :-
	actor_self(Me),
	findall(S-St, (between(1, 16, _), raw_upgrade(3462, S, St)), Held),
	findall(St, member(_-St, Held), Sts),
	sort(Sts, Distinct),
	say(sixteen_upgrades, Distinct),
	raw_upgrade(3462, S17, St17),
	close(S17),
	say(seventeenth, St17),
	forall(member(S-_, Held), close(S)),
	upgrade_again(20, St18),
	say(after_closing, St18),
	actor_send(ctl@B, ping(Me, 6)),
	recv(pong(_, 6), R),
	say(node_unaffected, R).

upgrade_again(N, St) :-
	raw_upgrade(3462, S, St0),
	close(S),
	(	(St0 == '101' ; N =< 1) -> St = St0
	;	sleep(0.1), N1 is N - 1, upgrade_again(N1, St)
	).

raw_upgrade(Port, S, Status) :-
	socket_client_open('127.0.0.1':Port, S, []),
	format(S, "GET /node HTTP/1.1\r\nHost: 127.0.0.1:~d\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n", [Port]),
	format(S, "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Protocol: tpl-node.1\r\n\r\n", []),
	flush_output(S),
	read_line_to_string(S, Line),
	split_string(Line, " ", "", [_, St|_]),
	atom_string(Status, St).

% A connection to B's server that sends nothing holds it up for its 5 s at most, so a node still connects in time.

silent(B) :-
	socket_client_open('127.0.0.1':3462, Q, []),
	node_disconnect(B),
	get_time(T0),
	catch(node_connect(B), E, true),
	get_time(T1),
	(var(E) -> say(connect_past_silent, ok) ; say(connect_past_silent, E)),
	Dt is T1 - T0,
	(Dt < 9 -> say(connect_within_dial_limit, yes) ; say(connect_within_dial_limit, Dt)),
	close(Q).

% node_stop/0 takes the connections down and keeps actors and Pids; node_start/1 gives the node back under its name.

restart(A, B) :-
	actor_self(Me),
	actor_spawn(actor_recv(_), P),
	node_monitor(B),
	node_stop,
	recv(nodedown(B), R1),
	say(stop_nodedown, R1),
	nodes(Ns),
	say(nodes_after_stop, Ns),
	(actor_alive(P) -> say(actor_alive_after_stop, yes) ; say(actor_alive_after_stop, no)),
	actor_self(Me1),
	(Me1 == Me -> say(pid_kept, yes) ; say(pid_kept, Me1)),
	actor_send(ctl@B, ping(Me, 7)),
	(actor_recv(pong(_, 7), [timeout(1)]) -> say(send_while_stopped, got) ; say(send_while_stopped, dropped)),
	e(node_start([port(3461), name('ws://127.0.0.1:3461/other'), cookie(secret), tick(2)]), restart_other_name),
	node_start([port(3461), name(A), cookie(secret), tick(2)]),
	actor_send(ctl@B, ping(Me, 8)),
	recv(pong(_, 8), R2),
	say(send_after_restart, R2),
	actor_send(P, stop).

% B stopped with SIGSTOP sends no ticks, so A takes it as down after about tick(2).

stopped(B, BPid) :-
	node_monitor(B),
	format(atom(Stop), "kill -STOP ~d", [BPid]),
	shell(Stop),
	get_time(T0),
	(	actor_recv(nodedown(B), [timeout(10)]) ->
		get_time(T1),
		Dt is T1 - T0,
		(Dt > 0.5, Dt < 6 -> say(stopped_peer_down_after_tick, yes) ; say(stopped_peer_down_after_tick, Dt))
	;	say(stopped_peer_down_after_tick, never)
	),
	format(atom(Cont), "kill -CONT ~d", [BPid]),
	shell(Cont).

% B killed: node down, and a send to it is dropped.

killed(B, BPid) :-
	actor_self(Me),
	actor_send(ctl@B, ping(Me, 9)),
	recv(pong(_, 9), R1),
	say(connects_after_continue, R1),
	node_monitor(B),
	format(atom(Kill), "kill -9 ~d", [BPid]),
	shell(Kill),
	recv(nodedown(B), R2),
	say(killed_peer_nodedown, R2),
	actor_send(ctl@B, x),
	say(send_to_killed_peer, dropped),
	nodes(Ns),
	say(nodes_after_kill, Ns).

% A send to this node by another of its URLs is taken here, as one by its name is, with no connection to itself.

self_aliases :-
	actor_self(Id@_),
	actor_send(Id@'ws://localhost:3461/node', alias(1)),
	actor_send(Id@'WS://127.0.0.1:3461/node/', alias(2)),
	(	actor_recv(alias(1), [timeout(2)]), actor_recv(alias(2), [timeout(2)]) -> say(self_by_alias, got)
	;	say(self_by_alias, lost)
	),
	e(actor_send(nobody@'ws://localhost:3461/node', x), self_alias_nobody),
	nodes(Ns),
	say(nodes_after_self_alias, Ns).

% Both nodes dial each other at once, each with node_monitor/1, three times: each keeps the connection dialled by the
% node whose name is greater and closes the other as a duplicate with no node down, so both end with the same one.

crossing(B) :-
	actor_self(Me),
	crossings(B, Me, 3, Rs),
	say(crossings, Rs).

crossings(_, _, 0, []) :- !.
crossings(B, Me, K, [R|Rs]) :-
	get_time(T0),
	At is T0 + 0.5,
	actor_send(ctl@B, cross(Me, At)),
	node_disconnect(B),
	get_time(T1),
	Wait is max(0, At - T1),
	sleep(Wait),
	node_monitor(B),
	N is 20 + K,
	actor_send(ctl@B, ping(Me, N)),
	(	actor_recv(crossed(P), [timeout(5)]), actor_recv(pong(_, N), [timeout(5)]) ->
		sleep(0.5),
		nodes(NsA),
		actor_send(ctl@B, nodes(Me)),
		(actor_recv(nodes(NsB), [timeout(5)]) -> true ; NsB = timeout),
		(actor_recv(nodedown(_), [timeout(0)]) -> Down = yes ; Down = no),
		node_demonitor(B),
		actor_send(P, report(Me)),
		(actor_recv(crosser_down(DownB), [timeout(5)]) -> true ; DownB = timeout),
		a(A),
		(NsA == [B], NsB == [A], Down == no, DownB == no -> R = ok ; R = r(NsA, NsB, Down, DownB))
	;	R = lost
	),
	K1 is K - 1,
	crossings(B, Me, K1, Rs).

% A URL that last reached another node is recorded afresh when it reaches this one: one dial, not one per send.

alias_redial(B) :-
	actor_self(Me),
	L = 'ws://localhost:3462/node',
	assertz(webnodes:dialled_as(L, 'ws://ghost:1/node')),
	actor_send(ctl@L, ping(Me, 30)),
	recv(pong(_, 30), R1),
	say(alias_send, R1),
	node_monitor(B),
	actor_send(ctl@L, ping(Me, 31)),
	recv(pong(_, 31), R2),
	say(alias_resend, R2),
	sleep(0.3),
	nodedown_since(alias_resend_nodedown),
	node_demonitor(B),
	nodes(Ns),
	say(nodes_after_alias, Ns).

% Handshake slots never given back, as by upgrades whose threads couldn't be made, are taken back after their time.

slots_reclaimed(B) :-
	actor_self(Me),
	actor_send(ctl@B, stale_slots(Me)),
	recv(stale_slots, R),
	say(stale_slots_set, R),
	node_disconnect(B),
	sleep(0.3),
	e(node_connect(B), connect_past_stale_slots),
	actor_send(ctl@B, slots(Me)),
	(actor_recv(slots(N), [timeout(5)]) -> say(slots_after, N) ; say(slots_after, timeout)).

% Thread '$node_io' ended: the next connection starts it again, and its ticks keep the node up.

io_restart(B) :-
	thread_signal('$node_io', throw(stop)),
	sleep(0.3),
	(catch(thread_property('$node_io', status(running)), _, fail) -> say(io_ended, no) ; say(io_ended, yes)),
	node_disconnect(B),
	sleep(0.3),
	e(node_connect(B), connect_after_io_ended),
	node_monitor(B),
	sleep(3),
	nodedown_since(io_restarted_nodedown),
	node_demonitor(B).

% D runs tick(30) and A tick(2): A waits the longer of the two, so D's ticks every 7.5 s keep the connection up.

mixed_ticks(D) :-
	node_monitor(D),
	sleep(3),
	nodedown_since(mixed_ticks_nodedown),
	node_demonitor(D),
	nodes(Ns),
	(memberchk(D, Ns) -> say(mixed_ticks_connected, yes) ; say(mixed_ticks_connected, no)),
	node_disconnect(D).

% Helpers...

await_node(N, Tries) :-
	(	catch(node_connect(N), _, fail) -> true
	;	Tries > 1 -> sleep(0.1), T1 is Tries - 1, await_node(N, T1)
	;	say(no_node, N), halt(1)
	).

await_port(Port, Tries) :-
	(	catch(socket_client_open('127.0.0.1':Port, S, []), _, fail) -> close(S)
	;	Tries > 1 -> sleep(0.1), T1 is Tries - 1, await_port(Port, T1)
	;	say(no_port, Port), halt(1)
	).

recv(Pattern, R) :-
	(actor_recv(Pattern, [timeout(5)]) -> R = got ; R = timeout).

nodedown_since(Label) :-
	(actor_recv(nodedown(_), [timeout(0)]) -> say(Label, yes) ; say(Label, no)).

e(G, Label) :-
	catch((G, R = succeeded), error(E, _), R = E),
	say(Label, R).

say(Label, X) :-
	format("~w: ~q~n", [Label, X]).
