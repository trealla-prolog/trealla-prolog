% Node A of tests/misc/nodes.sh, at ws://127.0.0.1:3461/node with tick(2). It drives B (nodes/peer.pl, port 3462), C
% (port 3463, another cookie) and D (port 3464, tick(30)), and is given B's process id to stop and kill it. Pids are
% printed as pid@Node, as task ids vary.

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
	alias_known(B),
	url_check(B),
	register_rule,
	slots_reclaimed(B),
	io_restart(B),
	mixed_ticks(D),
	calls(A, B),
	monitors(B),
	links(B),
	signals(B),
	peer_links(B),
	disconnect_down(B),
	unreachable(C),
	stale_downs(B),
	unbound_reason(B),
	spawns(A, B, C),
	whereis_names(A, B, C),
	name_links(B),
	killed_first(B),
	stale_reply(B),
	abandoned(B),
	interrupted(B),
	spawn_down(B),
	supervised(B),
	facts_clean(B),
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
	b_actor(B, k1, [], P),
	actor_spawn(linker(Me, P), _, [trap_exit(true)]),
	recv(linked, _),
	actor_monitor(P, Ref),
	format(atom(Kill), "kill -9 ~d", [BPid]),
	shell(Kill),
	recv(nodedown(B), R2),
	say(killed_peer_nodedown, R2),
	heard(killed_link),
	down_reason(Ref, killed_monitor),
	actor_send(ctl@B, x),
	say(send_to_killed_peer, dropped),
	nodes(Ns),
	say(nodes_after_kill, Ns).

% A send to this node by another of its URLs is taken here, as one by its name is, with no connection to itself.

self_aliases :-
	actor_self(Id@_),
	actor_send(Id@'ws://localhost:3461/node', alias(1)),
	actor_send(Id@'WS://127.0.0.1:3461/node/', alias(2)),
	actor_spawn(actor_recv(_), P2),
	P2 = Id2@_,
	actor_monitor(Id2@'ws://localhost:3461/node', Ref),
	actor_exit(Id2@'ws://localhost:3461/node', boom),
	down_reason(Ref, self_alias_monitor_exit),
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

% Step 6: a dial by an alias not yet known, while connected by a dial of this node's: it stops at the challenge,
% records the alias, and uses the connection, with no node down on either side.

alias_known(B) :-
	node_disconnect(B),
	node_connect(B),
	L = 'ws://localhost:3462/node',
	retractall(webnodes:dialled_as(L, _)),
	webnodes:current_conn(B, conn(Name, _, _, _, _, _)),
	webnodes:downs_of(Name, D0),
	b_downs(B, BD0),
	node_connect(L),
	(webnodes:dialled_as(L, Name) -> say(alias_recorded, yes) ; say(alias_recorded, no)),
	webnodes:downs_of(Name, D1),
	b_downs(B, BD1),
	(D1 == D0, BD1 == BD0 -> say(alias_dial_node_down, none) ; say(alias_dial_node_down, D0-D1/BD0-BD1)),
	nodes(Ns),
	say(nodes_after_alias_dial, Ns).

% Step 6: a dial stopped at the challenge asks the peer whether the URL it dialled is one of its own, as the challenge
% isn't signed: yes for an alias of B's, no for a URL of another's, as when a challenge of B's is replayed.

url_check(B) :-
	actor_self(Me),
	webnodes:current_conn(B, conn(Name, Inc, _, _, _, _)),
	actor_spawn((webnodes:confirm('ws://localhost:3462/node', Name, Inc, R1),
		webnodes:confirm('ws://evil:1/node', Name, Inc, R2), actor_send(Me, confirmed(R1, R2))), _, [thread(true)]),
	(	actor_recv(confirmed(S1, S2), [timeout(10)]) -> say(url_own, S1), say(url_foreign, S2)
	;	say(url_check, none)
	),
	(webnodes:dialled_as('ws://evil:1/node', _) -> say(url_foreign_recorded, yes) ; say(url_foreign_recorded, no)).

b_downs(B, N) :-
	actor_self(Me),
	actor_send(ctl@B, downs(Me)),
	(actor_recv(downs(N), [timeout(5)]) -> true ; N = none).

% Step 6: an accepted connection with the peer's incarnation the same, where this node dialled the other: replaced if
% the other was registered before the handshake began, as the peer has given it up, else both dialled at once.

register_rule :-
	F = 'ws://fake:1/node',
	Inc = '0123456789abcdef0123456789abcdef',
	rule_case(F, Inc, before, K1),
	say(register_given_up, K1),
	rule_case(F, Inc, after, K2),
	say(register_dialled_at_once, K2),
	acked_join(F, Inc, J),
	say(dial_joins_acceptance, J).

rule_case(F, Inc, When, Kind) :-
	webnodes:locked(webnodes:register(F, Inc, 100, ws1, w1, true, none, _, _, _)),
	webnodes:conn_seq(F, N),
	(When == before -> Since = N ; Since is N - 1),
	webnodes:locked(webnodes:register(F, Inc, 100, ws2, w2, false, Since, _, Reg, _)),
	functor(Reg, Kind, _),
	retractall(webnodes:conn(F, _, _, _, _, _)),
	retractall(webnodes:conn_seq(F, _)),
	retractall(webnodes:downs(F, _)).

% Step 6: a dial that stops at the challenge on a handshake acked but not yet registered is woken by its registration.

acked_join(F, Inc, [J, Ws, Reg, Left]) :-
	assertz(webnodes:acked(F, Inc, ws3)),
	webnodes:locked(webnodes:join_acked(F, Inc, w-r1, J)),
	webnodes:locked(webnodes:register(F, Inc, 100, ws3, w3, false, none, _, Reg, Ws)),
	(webnodes:acked(_, _, ws3) -> Left = left ; Left = gone),
	retractall(webnodes:conn(F, _, _, _, _, _)),
	retractall(webnodes:conn_seq(F, _)).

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

% Step 4: calls across nodes, both ways, by Pid and by name; a callee that ignores the call, dies during it, has gone,
% or is a name nobody holds.

calls(A, B) :-
	actor_self(Me),
	b_actor(B, c1, [], P),
	c(call_by_pid, P, hello, 2),
	c(call_by_name, srv@B, hi, 2),
	c(call_ignored, P, ignore, 0.5),
	c(call_dies, P, die(boom), 2),
	c(call_dead, P, hello, 2),
	c(call_nobody, nobody@B, hello, 2),
	actor_spawn(served, _, [name(asrv)]),
	actor_send(ctl@B, call(Me, asrv@A, ping)),
	(actor_recv(b_called(R), [timeout(5)]) -> say(call_from_b, R) ; say(call_from_b, timeout)).

c(Label, P, Req, Secs) :-
	catch((actor_call(P, Req, Reply, Secs) -> R = Reply ; R = failed), error(E, _), R = E),
	abstract(R, R1),
	say(Label, R1).

served :-
	actor_recv(M),
	(M = '$call'(F, Req) -> actor_reply(F, got(Req)) ; true),
	served.

% Monitors of B's actors: a death's reason and Pid, one already gone, a name nobody holds, a demonitor before the
% death, and a kill through a trap.

monitors(B) :-
	b_actor(B, m1, [], P1),
	actor_monitor(P1, R1),
	actor_send(P1, die(boom)),
	(	actor_recv(down(R1, D1, W1), [timeout(5)]) ->
		say(monitor_down, W1),
		(D1 == P1 -> say(down_names_pid, yes) ; say(down_names_pid, D1))
	;	say(monitor_down, none)
	),
	actor_monitor(P1, R2),
	down_reason(R2, monitor_gone),
	actor_monitor(nobody@B, R3),
	(actor_recv(down(R3, D3, W3), [timeout(5)]) -> say(monitor_nobody, D3-W3) ; say(monitor_nobody, none)),
	b_actor(B, m2, [], P2),
	actor_monitor(P2, R4),
	actor_demonitor(R4),
	actor_send(P2, die(boom)),
	(actor_recv(down(R4, _, _), [timeout(1)]) -> say(demonitored_down, got) ; say(demonitored_down, none)),
	b_actor(B, m3, [trap_exit(true)], P3),
	actor_monitor(P3, R5),
	actor_exit(P3, kill),
	down_reason(R5, monitor_kill_trapping).

% Links to B's actors: a death heard by an actor that traps and fatal to one that doesn't; one already gone, so noproc
% either way; an unlink before the death; and a normal end, heard only by an actor that traps.

links(B) :-
	actor_self(Me),
	b_actor(B, l1, [], P1),
	actor_spawn(linker(Me, P1), _, [trap_exit(true)]),
	recv(linked, _),
	actor_send(P1, die(boom)),
	heard(link_trapped),
	b_actor(B, l2, [], P2),
	actor_spawn((actor_link(P2), actor_send(Me, linked), actor_recv(_)), L2),
	actor_monitor(L2, RL2),
	recv(linked, _),
	actor_send(P2, die(boom)),
	down_reason(RL2, link_kills),
	actor_spawn(linker(Me, P1), _, [trap_exit(true)]),
	recv(linked, _),
	heard(link_gone_trapped),
	actor_spawn((actor_link(P1), actor_recv(_)), L4),
	actor_monitor(L4, RL4),
	down_reason(RL4, link_gone_kills),
	b_actor(B, l3, [], P3),
	actor_spawn((actor_link(P3), actor_unlink(P3), actor_send(Me, unlinked), linker_loop(Me)), _, [trap_exit(true)]),
	recv(unlinked, _),
	actor_send(P3, die(boom)),
	(actor_recv(heard(_), [timeout(1)]) -> say(unlinked_exit, got) ; say(unlinked_exit, none)),
	b_actor(B, l4, [], P4),
	actor_spawn(linker(Me, P4), _, [trap_exit(true)]),
	recv(linked, _),
	actor_spawn((actor_link(P4), actor_send(Me, linked), actor_recv(_)), L6),
	recv(linked, _),
	actor_send(P4, die(true)),
	heard(normal_end_trapped),
	(actor_alive(L6) -> say(normal_end_survived, yes) ; say(normal_end_survived, no)),
	actor_send(L6, stop).

linker(Me, P) :-
	actor_link(P),
	actor_send(Me, linked),
	linker_loop(Me).

linker_loop(Me) :-
	actor_recv(M),
	actor_send(Me, heard(M)),
	linker_loop(Me).

% Exit signals to B's actors: a message to one that traps, fatal to one that doesn't, by Pid and by name, a normal
% one ignored, and a reason that is cyclic or too big for B refused.

signals(B) :-
	b_actor(B, s1, [trap_exit(true)], P1),
	actor_exit(P1, shutdown),
	(actor_recv(victim_got(E), [timeout(5)]) -> abstract(E, E1), say(exit_trapped, E1) ; say(exit_trapped, none)),
	actor_send(P1, die(true)),
	b_actor(B, s2, [], P2),
	actor_monitor(P2, R2),
	actor_exit(P2, shutdown),
	down_reason(R2, exit_kills),
	b_actor(B, s3, [name(victim3)], _),
	actor_monitor(victim3@B, R3),
	actor_exit(victim3@B, boom),
	down_reason(R3, exit_by_name),
	b_actor(B, s4, [], P4),
	actor_monitor(P4, R4),
	actor_exit(P4, true),
	(actor_recv(down(R4, _, _), [timeout(1)]) -> say(normal_exit_ignored, no) ; say(normal_exit_ignored, yes)),
	X = f(X),
	e(actor_exit(P4, X), exit_cyclic),
	big(150000, Big),
	e(actor_exit(P4, Big), exit_too_big),
	actor_send(P4, die(true)),
	down_reason(R4, after_refused_exits).

% B's watcher links to and monitors an actor of A: a death's reason, a cyclic ball, which throw/1 cuts at the cycle
% (no death reason can be cyclic, as assertz/1 refuses one too), and a reason too big for B, sent as too_big.

peer_links(B) :-
	peer_death(B, die(boom), peer_heard_death),
	peer_death(B, die_cyclic, peer_heard_cyclic_ball),
	peer_death(B, die_big, peer_heard_too_big).

peer_death(B, How, Label) :-
	actor_self(Me),
	actor_spawn(a_victim, P),
	actor_send(ctl@B, watch(Me, P)),
	recv(watching(_), _),
	actor_send(P, How),
	b_heard(2, Label).

a_victim :-
	actor_recv(M),
	(	M = die(R) -> die(R)
	;	M = die_cyclic -> X = f(X), throw(X)
	;	M = die_big -> big(150000, Big), throw(Big)
	;	a_victim
	).

die(true) :- !.
die(R) :- actor_self(Me), actor_exit(Me, R).

% node_disconnect/1: links and monitors both ways get noconnection, B's told after it dials A again.

disconnect_down(B) :-
	actor_self(Me),
	b_actor(B, d1, [], P1),
	actor_spawn(linker(Me, P1), _, [trap_exit(true)]),
	recv(linked, _),
	actor_monitor(P1, R1),
	actor_spawn(a_victim, P2),
	actor_send(ctl@B, watch(Me, P2)),
	recv(watching(_), _),
	node_disconnect(B),
	heard(disconnect_link),
	down_reason(R1, disconnect_monitor),
	b_heard(2, peer_heard_disconnect),
	actor_send(P1, die(true)),
	actor_send(P2, die(true)).

% A node that refuses the handshake (C, another cookie): a link gives noconnection, heard or fatal, and a monitor
% answers it.

unreachable(C) :-
	actor_self(Me),
	X = 1@C,
	actor_spawn(linker(Me, X), _, [trap_exit(true)]),
	recv(linked, _),
	heard(unreachable_link_trapped),
	actor_spawn((actor_link(X), actor_recv(_)), L),
	actor_monitor(L, RL),
	down_reason(RL, unreachable_link_kills),
	actor_monitor(X, R),
	down_reason(R, unreachable_monitor).

% Step 4's review: a link or monitor recorded before a node down isn't sent once the node is dialled again, though
% the peer's incarnation is the same; one recorded after is.

stale_downs(B) :-
	node_connect(B),
	webnodes:current_conn(B, conn(Name, _, _, _, _, _)),
	webnodes:downs_of(Name, D0),
	node_disconnect(B),
	node_connect(B),
	(webnodes:send_current(Name, D0, tick(1), test) -> say(stale_sent, yes) ; say(stale_sent, no)),
	webnodes:downs_of(Name, D1),
	(webnodes:send_current(Name, D1, tick(1), test) -> say(fresh_sent, yes) ; say(fresh_sent, no)).

% An exit or kill from the peer with an unbound reason is ignored, as actor_exit/2 refuses one.

unbound_reason(B) :-
	actor_self(Me),
	actor_spawn(actor_recv(_), P),
	actor_monitor(P, Ref),
	actor_send(ctl@B, raw(Me, exit(1@B, P, _))),
	recv(raw_sent, _),
	actor_send(ctl@B, raw(Me, kill(1@B, P, _))),
	recv(raw_sent, _),
	(	actor_recv(down(Ref, _, W), [timeout(0.5)]) ->
		(var(W) -> say(unbound_reason, died_unbound) ; say(unbound_reason, W))
	;	say(unbound_reason, ignored)
	),
	actor_send(P, x),
	down_reason(Ref, unbound_reason_after).

% Step 5: spawns on B, the reply ahead of anything the child sends, so a child that dies at once is heard through its
% link and its monitor; name(N), trap_exit(true) and thread(true) applied there; a name taken there, a goal unknown
% there, one that isn't callable, which dies there as a local one does, a cyclic or too big goal, an unreachable node,
% and node(Self), which spawns here.

spawns(A, B, C) :-
	actor_self(Me),
	actor_spawn(actor_send(Me, hello), P1, [node(B)]),
	(nonvar(P1), P1 = _@B -> say(spawn_pid_names_b, yes) ; say(spawn_pid_names_b, P1)),
	recv(hello, R1),
	say(spawned_sends, R1),
	actor_spawn((actor_send(Me, early), fail), P2, [node(B), link(true)]),
	recv(early, _),
	(actor_recv(exit(X2, W2), [timeout(5)]) -> (X2 == P2 -> say(spawn_link_exit, W2) ; say(spawn_link_exit, X2)) ; say(spawn_link_exit, none)),
	actor_spawn(true, P3, [node(B), monitor(R3)]),
	(actor_recv(down(R3, X3, W3), [timeout(5)]) -> (X3 == P3 -> say(spawn_monitor_down, W3) ; say(spawn_monitor_down, X3)) ; say(spawn_monitor_down, none)),
	actor_spawn(spawn_info(Me), P4, [node(B), name(b_spawned), trap_exit(true), thread(true)]),
	(actor_recv(spawn_info(I), [timeout(5)]) -> say(spawn_options, I) ; say(spawn_options, none)),
	actor_monitor(P4, R4),
	actor_exit(P4, kill),
	down_reason(R4, spawn_thread_killed),
	e(actor_spawn(true, _, [node(B), name(ctl)]), spawn_name_taken),
	actor_spawn(no_such_goal, P5, [node(B), monitor(R5)]),
	(actor_recv(down(R5, P5, exception(error(E5, _))), [timeout(5)]) -> say(spawn_unknown_goal, E5) ; say(spawn_unknown_goal, none)),
	actor_spawn(42, P8, [node(B), monitor(R8)]),
	(actor_recv(down(R8, P8, exception(error(E8, _))), [timeout(5)]) -> say(spawn_number_goal, E8) ; say(spawn_number_goal, none)),
	actor_spawn(_, P9, [node(B), monitor(R9)]),
	(actor_recv(down(R9, P9, exception(error(E9, _))), [timeout(5)]) -> say(spawn_var_goal, E9) ; say(spawn_var_goal, none)),
	X = f(X),
	catch(actor_spawn(g(X), _, [node(B)]), error(type_error(T6, _), _), true),
	say(spawn_cyclic, T6),
	big(150000, Big),
	e(actor_spawn(atom_length(Big, _), _, [node(B)]), spawn_too_big),
	e(actor_spawn(true, _, [node(C)]), spawn_unreachable),
	actor_spawn(actor_send(Me, here), P7, [node(A)]),
	recv(here, _),
	(nonvar(P7), P7 = _@A -> say(spawn_self_local, yes) ; say(spawn_self_local, P7)).

% actor_whereis/2 by Name@Node: an actor of B as its Pid, a name nobody holds there, this node's own, and C.

whereis_names(A, B, C) :-
	actor_self(Me),
	actor_send(ctl@B, ping(Me, w)),
	recv(pong(CP, w), _),
	(actor_whereis(ctl@B, W1) -> (W1 == CP -> say(whereis_remote, yes) ; say(whereis_remote, W1)) ; say(whereis_remote, none)),
	(actor_whereis(nobody@B, _) -> say(whereis_nobody, found) ; say(whereis_nobody, none)),
	actor_spawn(actor_recv(_), Mine, [name(a_named)]),
	(actor_whereis(a_named@A, W2) -> (W2 == Mine -> say(whereis_self, yes) ; say(whereis_self, W2)) ; say(whereis_self, none)),
	actor_send(Mine, stop),
	e(actor_whereis(x@C, _), whereis_unreachable).

% Links by Name@Node, looked up first: a death heard as the Pid's, a name nobody holds, and an unlink by name.

name_links(B) :-
	actor_self(Me),
	b_actor(B, n1, [name(named1)], P1),
	actor_spawn(linker(Me, named1@B), _, [trap_exit(true)]),
	recv(linked, _),
	actor_send(P1, die(boom)),
	heard(link_by_name),
	e(actor_link(nobody@B), link_nobody),
	b_actor(B, n2, [name(named2)], P2),
	actor_spawn((actor_link(named2@B), actor_unlink(named2@B), actor_send(Me, unlinked), linker_loop(Me)), _, [trap_exit(true)]),
	recv(unlinked, _),
	actor_send(P2, die(boom)),
	(actor_recv(heard(_), [timeout(1)]) -> say(unlinked_by_name, got) ; say(unlinked_by_name, none)).

% A child killed before its first act: its death path sends the reply, ahead of the link's exit and the monitor's down.
% B makes it as its '$node' thread would, for a spawn A's main query has pending, and kills it before it runs.

killed_first(B) :-
	actor_self(Me),
	node_connect(B),
	webnodes:current_conn(B, conn(Name, _, _, _, _, _)),
	webnodes:next_ref(Ref),
	actors:'$actor_ref'(MRef),
	task_self(Id),
	'$task_actor_facts'(Id),
	assertz(webnodes:pending(Ref, Name, Id, spawn(true, MRef))),
	actor_send(ctl@B, kill_first(Me, Ref, MRef)),
	(actor_recv('$node_reply'(Ref, R), [timeout(5)]) -> abstract(R, R1), say(killed_first_reply, R1) ; say(killed_first_reply, none)),
	(actor_recv(exit(_, W), [timeout(5)]) -> say(killed_first_exit, W) ; say(killed_first_exit, none)),
	down_reason(MRef, killed_first_down).

% A reply that carries a node down count gone by, as after the caller's node restarts, isn't sent: the child's own
% send, which would follow it on the connection, arrives with no reply ahead of it.

stale_reply(B) :-
	actor_self(Me),
	webnodes:current_conn(B, conn(Name, _, _, _, _, _)),
	webnodes:next_ref(Ref),
	task_self(Id),
	assertz(webnodes:pending(Ref, Name, Id, spawn(false, _))),
	actor_send(ctl@B, stale_reply(Me, Ref)),
	recv(stale_ran, _),
	(actor_recv('$node_reply'(Ref, _), [timeout(0)]) -> say(stale_reply, sent) ; say(stale_reply, dropped)),
	retractall(webnodes:pending(Ref, _, _, _)).

% A caller killed while its spawn waits behind B's held '$node' thread: the child, which traps, is told abandoned.

abandoned(B) :-
	actor_self(Me),
	b_busy(B),
	actor_spawn(actor_spawn(orphan(Me), _, [node(B), link(true), trap_exit(true)]), Caller),
	until(webnodes:pending(_, _, _, spawn(_, _))),
	actor_exit(Caller, kill),
	b_release(B),
	(actor_recv(orphan_got(W), [timeout(5)]) -> abstract(W, W1), say(abandoned_child, W1) ; say(abandoned_child, none)).

% A caller whose wait for a spawn is cut short by a time limit: it lives on, the child is told abandoned, and the
% caller is left no link and no reply. It has a thread of its own, as a time limit's alarm is its thread's.

interrupted(B) :-
	actor_self(Me),
	b_busy(B),
	actor_spawn((catch(call_with_time_limit(0.2, actor_spawn(orphan(Me), _, [node(B), link(true), trap_exit(true)])), E, true), actor_send(Me, cut_short(E)), cut_short_after(Me)), Caller, [thread(true)]),
	(actor_recv(cut_short(E1), [timeout(5)]) -> (time_limit(E1) -> say(spawn_cut_short, time_limit) ; say(spawn_cut_short, E1)) ; say(spawn_cut_short, none)),
	b_release(B),
	(actor_recv(orphan_got(W), [timeout(5)]) -> abstract(W, W1), say(cut_short_child, W1) ; say(cut_short_child, none)),
	actor_send(Caller, report),
	(actor_recv(cut_short_left(L), [timeout(5)]) -> say(cut_short_left, L) ; say(cut_short_left, none)).

cut_short_after(Me) :-
	actor_recv(report),
	(actor_recv('$node_reply'(_, _), [timeout(0)]) -> S = reply ; S = no_reply),
	task_self(T),
	(actors:'$actor_link'(T, _) -> L = link ; L = no_link),
	actor_send(Me, cut_short_left(S-L)).

time_limit(time_limit_exceeded).
time_limit(error(time_limit_exceeded(_, _), _)).

% A node down while a spawn waits behind B's held '$node' thread: the caller raises, and B makes no child, as a spawn
% made after it there shows.

spawn_down(B) :-
	actor_self(Me),
	b_busy(B),
	actor_spawn((catch(actor_spawn(actor_recv(_), _, [node(B), name(ghost)]), error(E, _), true), actor_send(Me, spawn_down(E))), _),
	until(webnodes:pending(_, _, _, spawn(_, _))),
	node_disconnect(B),
	(actor_recv(spawn_down(E1), [timeout(5)]) -> say(spawn_node_down, E1) ; say(spawn_node_down, none)),
	b_release(B),
	actor_spawn(true, _, [node(B)]),
	(actor_whereis(ghost@B, _) -> say(spawn_down_child, made) ; say(spawn_down_child, none)).

% Spawned on B, its first act sends the reply, and then it keeps B's '$node' thread busy till b_release/1, or 20 s.

b_busy(B) :-
	actor_self(Me),
	actor_send(ctl@B, hold(Me)),
	recv(held, _),
	actor_spawn((get_time(T0), End is T0 + 20, busy_held(End)), _, [node(B)]).

b_release(B) :-
	actor_send(ctl@B, release).

% A supervisor with a child on B: restarted there when it dies, and shut down with the supervisor.

supervised(B) :-
	supervisor_start([child(victim(none), [node(B)])], Sup),
	supervisor_children(Sup, [P1-_]),
	(nonvar(P1), P1 = _@B -> say(supervised_child_on_b, yes) ; say(supervised_child_on_b, P1)),
	actor_monitor(P1, R1),
	actor_send(P1, die(boom)),
	down_reason(R1, supervised_child_died),
	until((supervisor_children(Sup, [P2-_]), nonvar(P2), P2 \== P1)),
	(P2 \== P1, P2 = _@B -> say(supervised_restarted_on_b, yes) ; say(supervised_restarted_on_b, P2)),
	actor_monitor(P2, R2),
	supervisor_stop(Sup),
	down_reason(R2, supervised_child_stopped).

% No link, watch or monitor naming another node's actor is left on either side.

facts_clean(B) :-
	actor_self(Me),
	sleep(0.5),
	remote_facts(NA),
	say(facts_left_on_a, NA),
	actor_send(ctl@B, facts(Me)),
	(actor_recv(b_facts(NB), [timeout(5)]) -> say(facts_left_on_b, NB) ; say(facts_left_on_b, timeout)).

remote_facts(L-W-M) :-
	findall(x, (actors:'$actor_link'(_, P), nonvar(P), P = _@_), Ls), length(Ls, L),
	findall(x, (actors:'$actor_watch'(_, P, _), nonvar(P), P = _@_), Ws), length(Ws, W),
	findall(x, (actors:'$actor_monitor'(P, _, Q), (nonvar(P), P = _@_ ; nonvar(Q), Q = _@_)), Ms), length(Ms, M).

b_actor(B, Kind, Opts, P) :-
	actor_self(Me),
	actor_send(ctl@B, spawn(Me, Kind, Opts)),
	(actor_recv(spawned(Kind, P), [timeout(5)]) -> true ; say(no_b_actor, Kind), halt(1)).

heard(Label) :-
	(actor_recv(heard(M), [timeout(5)]) -> abstract(M, M1), say(Label, M1) ; say(Label, none)).

down_reason(Ref, Label) :-
	(actor_recv(down(Ref, _, W), [timeout(5)]) -> abstract(W, W1), say(Label, W1) ; say(Label, none)).

b_heard(N, Label) :-
	findall(H, (between(1, N, _), actor_recv(b_heard(H0), [timeout(5)]), abstract(H0, H)), Hs),
	msort(Hs, Sorted),
	say(Label, Sorted).

big(N, Big) :-
	length(L, N),
	maplist(=(a), L),
	atom_chars(Big, L).

% Pids as pid@Node, as task ids vary.

abstract(T0, T) :-
	(	var(T0) -> T = T0
	;	T0 = X@N, integer(X) -> T = pid@N
	;	compound(T0) -> T0 =.. [F|As0], maplist(abstract, As0, As), T =.. [F|As]
	;	T = T0
	).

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

% Waits while this thread's tasks run, which sleep/1 in the main query doesn't let them.

wait(Secs) :-
	\+ actor_recv('$never_sent', [timeout(Secs)]).

% Waits till G holds, for up to 5 s.

until(G) :-
	until(G, 100).

until(G, N) :-
	(	call(G) -> true
	;	N > 0 -> wait(0.05), N1 is N - 1, until(G, N1)
	;	true
	).

nodedown_since(Label) :-
	(actor_recv(nodedown(_), [timeout(0)]) -> say(Label, yes) ; say(Label, no)).

e(G, Label) :-
	catch((G, R = succeeded), error(E, _), R = E),
	say(Label, R).

say(Label, X) :-
	format("~w: ~q~n", [Label, X]).
