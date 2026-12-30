% Node A of tests/misc/nodes_groups.sh, at ws://127.0.0.1:3470/node, seeded by B (nodes/groups_peer.pl, port 3471) as
% C (port 3472) is: the three end fully meshed. Process groups across them, nodeup and nodedown notices, and C's
% members dropped when it is killed. Closing the gaps, 2, of docs/web-actors.md. Pids print as pid@Node.

:- use_module(library(actors/webnodes)).
:- use_module(library(actors)).
:- use_module(library(lists)).

a('ws://127.0.0.1:3470/node').
b('ws://127.0.0.1:3471/node').
c('ws://127.0.0.1:3472/node').

main(CPid) :-
	a(A), b(B), c(C),
	monitor_nodes(true),
	node_start([port(3470), name(A), cookie(secret), tick(2), seeds([B])]),
	ups([B, C], Ups),
	say(nodeup, Ups),
	until((nodes(Ns), msort(Ns, [B, C]))),
	nodes(Ns), msort(Ns, Sorted),
	say(a_nodes, Sorted),
	until(peer_nodes(C, CNs)),
	say(c_nodes, CNs),
	errors,
	joins(A, B, C),
	leaves(B, C),
	ends(C),
	killed(C, CPid),
	halt.

% What C reports. It is a node before its ctl is there, and what is sent to a name not taken yet is lost, so until asks
% again.

peer_nodes(C, Ns) :-
	actor_self(Me),
	actor_send(ctl@C, nodes(Me)),
	actor_recv(nodes(Ns), [timeout(1)]).

% Both peers' nodeup, in either order.

ups(Want, Got) :-
	findall(N, (member(_, Want), actor_recv(nodeup(N), [timeout(10)])), Ns),
	msort(Ns, Got).

% Bad arguments raise, and messages '$pg' can't take, such as a join for another node's actor, are dropped without
% ending it.

errors :-
	catch(pg_join(_, 1), error(E1, _), true),
	say(unbound_group, E1),
	catch(pg_join(g(_), 1), error(type_error(T2, _), _), true),
	say(nonground_group, type_error(T2)),
	b(B),
	catch(pg_join(g, 1@B), error(E3, _), true),
	say(remote_pid, E3),
	c(C),
	actor_self(Me),
	actor_send('$pg', '$pg_from'(B, join(forged, 5@C, []))),
	actor_send('$pg', '$pg_from'(B, bogus)),
	actor_send('$pg', bogus),
	catch((pg_leave(nothing, Me), R = yes), error(E4, _), R = E4),
	say(pg_survives_bad_messages, R),
	pg_members(forged, F),
	say(forged_join_dropped, F).

% Members on B and C, and one of A's own, seen by all three; C sees B's through the mesh, not through A.

joins(A, B, C) :-
	actor_self(Me),
	actor_send(ctl@B, join(Me, planner, card(plans, schema))),
	recv(joined(planner, PB)),
	actor_send(ctl@C, join(Me, checker, card(checks, schema))),
	recv(joined(checker, PC)),
	actor_spawn(local_member, PA),
	pg_join(planner, PA, card('plans too', schema)),
	until(pg_members(planner, [_, _])),
	until(pg_members(checker, [_])),
	pg_members(planner, Ps),
	pg_members(checker, Cs),
	shown(Ps, Ps1), shown(Cs, Cs1),
	say(a_planner, Ps1),
	say(a_checker, Cs1),
	(memberchk(PB-_, Ps), memberchk(PC-_, Cs), PB = _@B, PC = _@C -> say(pids_name_nodes, yes) ; say(pids_name_nodes, no)),
	until((ask(C, members(x, planner), members(planner, CPs)), length(CPs, 2))),
	ask(C, members(x, planner), members(planner, CPs)),
	shown(CPs, CPs1),
	say(c_planner, CPs1),
	pg_groups(Gs),
	say(groups, Gs),
	nb_setval(pa, PA), nb_setval(pb, PB), nb_setval(pc, PC),
	A = A.

local_member :-
	actor_recv(M),
	(M == stop -> true ; local_member).

% A leave on B, and A's own member leaving, reach everyone.

leaves(B, C) :-
	nb_getval(pb, PB),
	actor_self(Me),
	actor_send(ctl@B, leave(Me, planner, PB)),
	recv(left(planner)),
	nb_getval(pa, PA),
	pg_leave(planner, PA),
	until(pg_members(planner, [])),
	say(a_planner_after_leaves, []),
	until(ask(C, members(x, planner), members(planner, []))),
	say(c_planner_after_leaves, []),
	pg_join(planner, PA, card(back, schema)),
	until(ask(B, members(x, planner), members(planner, [_]))),
	say(b_sees_a_rejoin, yes).

% A member that ends is dropped: A's own, which B then sees go.

ends(_) :-
	nb_getval(pa, PA),
	actor_send(PA, stop),
	until(pg_members(planner, [])),
	b(B),
	until(ask(B, members(x, planner), members(planner, []))),
	say(ended_member_dropped, yes).

% C killed: A is told nodedown, and C's members go.

killed(C, CPid) :-
	kill_process(CPid),
	(actor_recv(nodedown(N), [timeout(20)]) -> (N == C -> say(nodedown, c) ; say(nodedown, N)) ; say(nodedown, none)),
	until(pg_members(checker, [])),
	say(c_members_dropped, yes).

kill_process(Pid) :-
	format(atom(Cmd), "kill -9 ~d", [Pid]),
	shell(Cmd).

% Asks Node's ctl Q, with this actor put in as its first argument.

ask(Node, Q0, Pattern) :-
	actor_self(Me),
	Q0 =.. [F, _|As],
	Q =.. [F, Me|As],
	actor_send(ctl@Node, Q),
	actor_recv(Pattern, [timeout(5)]).

shown(Ms, Shown) :-
	findall(Node-Card, member(_@Node-Card, Ms), Shown0),
	msort(Shown0, Shown).

recv(Pattern) :-
	(actor_recv(Pattern, [timeout(5)]) -> true ; say(timeout, Pattern)).

until(G) :-
	until(G, 100).

until(G, N) :-
	(	catch(G, _, fail) -> true
	;	N > 1 -> \+ actor_recv('$never_sent', [timeout(0.05)]), N1 is N - 1, until(G, N1)
	;	say(gave_up, G)
	).

say(Label, X) :-
	format("~w: ~q~n", [Label, X]).
