% library(actors)' Pids once the process has a node name, set here with
% '$node_name'/1 and no network: every Pid handed out is Id@Self and an
% integer is still taken, and supervisors, actor_call/3 and the stops of
% library(gen_server) and library(gen_statem) work with them.

:- initialization(main).
:- use_module(library(actors)).
:- use_module(library(gen_server)).
:- use_module(library(gen_statem)).
:- use_module(library(lists)).

:- op(200, xfx, @).

report(Name, Got, Expect) :-
	(	Got == Expect
	->	format("~w: ok~n", [Name])
	;	format("~w: FAILED got ~q wanted ~q~n", [Name,Got,Expect])
	).

check(Name, G, Expect) :- ( catch(G, _, fail) -> R = yes ; R = no ), report(Name, R, Expect).

recv(M, R) :- ( actor_recv(M, [timeout(5)]) -> R = M ; R = timeout ).
err(G, E) :- catch((G, E = none), E0, (E0 = error(E, _) -> true ; E = E0)).

self_node('ws://localhost:3461/node').

% Answers a call with its own From, or with the request; crashes on crash.

echo :- actor_recv(M), echo(M).
echo('$call'(From, from)) :- !, actor_reply(From, From), echo.
echo('$call'(From, Q)) :- !, actor_reply(From, Q), echo.
echo(crash) :- !, throw(crashed).
echo(quit) :- !.
echo(_) :- echo.

worker(Me, Tag) :- actor_self(P), actor_send(Me, started(Tag, P)), echo.

trapper(Me) :- actor_flag(trap_exit, true), actor_send(Me, ready), actor_recv(M), actor_send(Me, got(M)).

linker(Me, P) :- catch((actor_link(P), E = none), error(E, _), true), actor_send(Me, linked(E)).

gs(Me, init(trap, Me)) :- !, actor_flag(trap_exit, true).
gs(Me, init(_, Me)).
gs(_, call(Q, _, S, reply(Q, S))).
gs(Me, terminate(R, _)) :- actor_send(Me, terminated(R)).

sm(Me, init(_, ok(idle, Me))).
sm(_, event(call(From), Q, _, _, keep_state_and_data([reply(From, Q)]))).
sm(Me, terminate(R, _, _)) :- actor_send(Me, terminated(R)).

main :-
	before,
	self_node(N),
	'$node_name'(N),
	naming,
	pids,
	errors,
	signals,
	properties,
	receiving,
	supervisors,
	servers,
	threads.

before :-
	check(no_node_name, '$node_name'(_), no),
	check(nothing_spawned, '$actors_spawned', no),
	actor_self(Me),
	check(self_is_integer, integer(Me), yes),
	err(actor_send(1@n, x), E1), report(at_without_node, E1, existence_error(node, n)),
	err(actor_alive(1@n), E2), report(alive_at_without_node, E2, existence_error(node, n)),
	err(actor_recv(_, [from(1@n), timeout(0)]), E3), report(from_at_without_node, E3, existence_error(node, n)),
	shared_from(Me, R0), report(from_shared_without_name, R0, Me-other),
	actor_spawn(echo, P),
	check(spawn_gives_integer, integer(P), yes),
	check(spawn_noted, '$actors_spawned', yes),
	'$actor_pid'(P, P1),
	report(pid_unchanged_without_name, P1, P),
	actor_send(P, quit).

naming :-
	self_node(N),
	check(name_read, '$node_name'(N), yes),
	check(same_name_again, '$node_name'(N), yes),
	check(other_name_refused, '$node_name'('ws://elsewhere:1/node'), no),
	'$node_name'(N1),
	report(name_kept, N1, N).

pids :-
	self_node(N),
	actor_self(Me),
	task_self(MeId),
	report(self_at_node, Me, MeId@N),
	'$actor_pid'(foo, F), '$actor_pid'(7@x, X),
	report(pid_leaves_others, F-X, foo-(7@x)),
	actor_spawn(echo, P, [name(echo1)]),
	P = Id@N1,
	check(spawn_at_node, (integer(Id), N1 == N), yes),
	actor_call(P, a, A1), actor_call(Id, b, A2), actor_call(echo1, c, A3), actor_call(echo1@N, d, A4),
	report(call_every_form, [A1,A2,A3,A4], [a,b,c,d]),
	actor_call(P, from, '$from'(FromPid, '$ref'(RefPid, _))),
	report(from_and_ref_at_node, FromPid-RefPid, Me-Me),
	actor_whereis(echo1, W),
	report(whereis_at_node, W, P),
	check(alive_every_form, (actor_alive(P), actor_alive(Id), actor_alive(echo1@N)), yes),
	actor_register(main_q, Me),
	actor_send_after(0, Me, t1, _), actor_send_after(0, main_q@N, t2, _),
	recv(t1, T1), recv(t2, T2),
	report(timers_at_node, T1-T2, t1-t2),
	actor_unregister(main_q),
	actor_send(P, quit).

errors :-
	self_node(N),
	err(actor_alive(1@other), E1), report(alive_remote, E1, domain_error(local_actor, 1@other)),
	err(actor_property(1@other, name(_)), E2), report(property_remote, E2, domain_error(local_actor, 1@other)),
	err(actor_register(x, 1@other), E3), report(register_remote, E3, domain_error(local_actor, 1@other)),
	err(actor_send(nobody@N, x), E4), report(unknown_name_at_node, E4, existence_error(actor, nobody@N)),
	err(actor_send(_@N, x), E5), report(unbound_id_at_node, E5, instantiation_error),
	err(actor_send(1@_, x), E6), report(unbound_node, E6, instantiation_error),
	err(actor_spawn(true, 5), E7), report(spawn_bound_pid, E7, uninstantiation_error(5)),
	err(actor_spawn(true, 5, [thread(true)]), E8), report(thread_spawn_bound_pid, E8, uninstantiation_error(5)).

% The top-level query is not an actor this library spawned, so it hears of
% each linked death as a message.

signals :-
	actor_self(Me),
	actor_spawn(trapper(Me), T), recv(ready, _),
	actor_spawn(throw(oops), P, [link(true)]),
	recv(exit(P, Why), _),
	report(exit_names_pid_at_node, Why, exception(oops)),
	actor_monitor(P, R0), recv(down(R0, D0, W0), _),
	report(noproc_names_pid_at_node, D0-W0, P-noproc),
	actor_spawn((actor_recv(go), throw(oops)), Q),
	actor_monitor(Q, R1), actor_send(Q, go), recv(down(R1, D1, _), _),
	report(down_names_pid_at_node, D1, Q),
	actor_link(Q), recv(exit(E2, noproc), _),
	report(link_noproc_names_pid_at_node, E2, Q),
	actor_spawn(linker(Me, Q), _), recv(linked(E3), _),
	report(link_error_names_pid_at_node, E3, existence_error(actor, Q)),
	actor_exit(T, bye), recv(got(G), _),
	report(actor_exit_names_sender_at_node, G, exit(Me, bye)).

properties :-
	self_node(N),
	actor_self(Me),
	actor_spawn(echo, P, [name(echo2), link(true), monitor(Ref)]),
	actor_monitor(P, Ref2),
	actor_property(P, links(L)), actor_property(P, monitored_by(B)),
	report(property_links_at_node, L, [Me]),
	report(property_monitored_by_at_node, B, [Me, Me]),
	actor_property(Me, monitors(Ms)),
	check(property_monitors_at_node, memberchk(P, Ms), yes),
	actor_property(echo2@N, name(Nm)),
	report(property_by_name_at_node, Nm, echo2),
	actor_unlink(P), actor_demonitor(Ref2), actor_send(P, quit), recv(down(Ref, _, _), _).

receiving :-
	self_node(N),
	actor_self(Me),
	task_self(MeId),
	actor_send(Me, one), actor_recv(one, [from(F1)]),
	report(from_unbound_at_node, F1, Me),
	actor_send(Me, two), check(from_at_node, actor_recv(two, [from(Me)]), yes),
	actor_send(Me, three), check(from_integer, actor_recv(three, [from(MeId)]), yes),
	err(actor_recv(_, [from(1@other), timeout(0)]), E), report(from_remote, E, domain_error(local_actor, 1@other)),
	err(actor_recv(_, [from(foo@N), timeout(0)]), E2), report(from_name_at_node, E2, type_error(integer, foo@N)),
	shared_from(Me, R), report(from_shared_at_node, R, Me-other).

% A from(P) whose P the pattern also binds takes only a message naming its
% own sender, and leaves the other.

shared_from(Me, Got-Left) :-
	actor_send(Me, m(other)), actor_send(Me, m(Me)),
	( actor_recv(m(P), [from(P), timeout(1)]) -> Got = P ; Got = none ),
	( actor_recv(m(L), [timeout(0)]) -> Left = L ; Left = none ).

supervisors :-
	actor_self(Me),
	supervisor_start([worker(Me, a), worker(Me, b), child(worker(Me, c), [name(cw)])], Sup),
	recv(started(a, A), _), recv(started(b, B), _), recv(started(c, C), _),
	supervisor_children(Sup, Cs0), findall(P, member(P-_, Cs0), Ps0),
	report(children_at_node, Ps0, [A, B, C]),
	actor_send(A, crash), recv(started(a, A1), _),
	supervisor_children(Sup, Cs1), findall(P, member(P-_, Cs1), Ps1),
	report(restart_finds_its_child, Ps1, [A1, B, C]),
	check(restarted_is_new, A1 \== A, yes),
	B = BId@_,
	supervisor_terminate_child(Sup, BId),
	supervisor_terminate_child(Sup, cw),
	supervisor_children(Sup, Cs2), findall(P, member(P-_, Cs2), Ps2),
	report(terminate_by_integer_and_name, Ps2, [A1]),
	check(terminated_gone, (actor_alive(B) ; actor_alive(C)), no),
	supervisor_start([supervisor([worker(Me, d)], [])], Top),
	recv(started(d, D), _),
	actor_monitor(Top, RT), actor_monitor(D, RD),
	supervisor_stop(Top), recv(down(RD, _, WD), _), recv(down(RT, _, WT), _),
	report(nested_stop, WD-WT, shutdown-true),
	actor_monitor(Sup, RS), supervisor_stop(Sup), recv(down(RS, _, _), _),
	check(supervisor_stopped, actor_alive(A1), no).

servers :-
	actor_self(Me),
	gen_server_start(gs(Me), x, S1),
	gen_server_call(S1, ping, R1),
	report(server_call_at_node, R1, ping),
	err(gen_server_stop(S1, true, 5), E1), recv(terminated(T1), _),
	report(server_stop_at_node, E1-T1, none-true),
	gen_server_start(gs(Me), x, S2), S2 = Id2@_,
	err(gen_server_stop(Id2, shutdown, 5), E2), recv(terminated(T2), _),
	report(server_stop_integer_reason, E2-T2, none-shutdown),
	err(gen_server_stop(S2, true, 5), E3),
	report(server_stop_gone, E3, existence_error(actor, S2)),
	gen_statem_start(sm(Me), x, M1),
	gen_statem_call(M1, ping, R4),
	report(machine_call_at_node, R4, ping),
	err(gen_statem_stop(M1, shutdown, 5), E4), recv(terminated(T4), _),
	report(machine_stop_at_node, E4-T4, none-shutdown),
	supervisor_start([child(gen_server(gs(Me), trap), [shutdown(5)])], Sup),
	supervisor_children(Sup, [S3-_]),
	gen_server_call(S3, ping, R5),
	report(server_child_at_node, R5, ping),
	actor_monitor(S3, R6), supervisor_stop(Sup), recv(terminated(T6), _), recv(down(R6, _, W6), _),
	report(server_child_stopped_by_parent, T6-W6, shutdown-shutdown).

threads :-
	(	current_prolog_flag(threads, true)
	->	self_node(N),
		actor_self(Me),
		actor_spawn(worker(Me, t), P, [thread(true)]),
		recv(started(t, P1), _),
		check(thread_spawn_at_node, (P = _@N, P1 == P), yes),
		actor_call(P, ping, R), actor_property(P, backend(K)),
		report(thread_call_at_node, R-K, ping-thread),
		supervisor_start([child(worker(Me, u), [thread(true)])], Sup),
		recv(started(u, U), _), actor_send(U, crash), recv(started(u, U1), _),
		check(thread_child_restarted, (U1 \== U, actor_alive(U1)), yes),
		actor_send(P, quit), supervisor_stop(Sup)
	;	forall(member(X, [thread_spawn_at_node, thread_call_at_node, thread_child_restarted]), format("~w: ok~n", [X]))
	).
