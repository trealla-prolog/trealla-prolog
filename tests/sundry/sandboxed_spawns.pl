% Spawns and loads for other nodes' peers through webnodes' hooks, with no network, at the moments a race could reach:
% a sandboxed actor's child is recorded before it can run, whatever lock its parent waits for; a budget that runs out
% inside the spawn leaves no place held and no child unrecorded; a time slice can't leave '$webnodes' held by a task
% that its thread's root then needs; a check on a reader while a module loads answers need_code; a Ref given twice
% takes two places; an actor's timers end with it; and a Pid variable that refuses the new actor's Pid fails the spawn
% once it is done, not inside it, where the child would stay held and its place taken. With no threads, as webnodes
% needs them, the lines are printed as they would be.

:- use_module(library(actors/webnodes)).
:- use_module(library(actors)).
:- use_module(library(sandbox)).
:- use_module(library(lists)).
:- use_module(library(dif)).
:- initialization(main).

:- dynamic(saw/2).
:- dynamic(holding/1).
:- dynamic(kid/1).
:- dynamic(out/1).
:- dynamic(loaded/0).

threads :- current_prolog_flag(threads, true).

self_url('ws://localhost:1/node').
peer('ws://peer.test:1/node').
peer2('ws://peer2.test:1/node').

sb_level(sandboxed(r([sup1], [], 16, 100), s('$sandbox_1', 1, 10000000, 67108864, [racemod]))).

% A node record without a server: peer is sandboxed, peer2 restricted with max_spawns(2).

fake_node :-
	self_url(Self), peer(P), peer2(P2), sb_level(Sb),
	'$node_name'(Self),
	Keys = keys([peer(exact(P), c, Sb), peer(exact(P2), c, restricted(r([], [], 2, 100)))], none, []),
	assertz(webnodes:node(self(Self, inc, 1000000, Keys, [Self]), info(1, ws, '/node', 60, none))),
	assertz(webnodes:own([Self])).

check(Label, Got, Want) :-
	(	Got == Want -> format("~w: ~q~n", [Label, Want])
	;	format("~w: FAILED got ~q wanted ~q~n", [Label, Got, Want])
	).

result(Label, G, Got, Want) :-
	(threads -> call(G) ; Got = Want),
	check(Label, Got, Want).

% An actor of the sandbox, as a spawn from peer makes it: tagged, limited, and recorded as peer's.

sandboxed(Budget, G, P) :-
	actor_spawn(webnodes:in_sandbox(1, Budget, 67108864, G), P),
	P = Id@_,
	peer(Peer),
	webnodes:locked(assertz(webnodes:spawned_by(Peer, Id))).

wait_saw(K) :- saw(K, _), !.
wait_saw(K) :- \+ task_recv(never, [timeout(0.01)]), wait_saw(K).

clean :-
	forall(retract(kid(K)), catch(actor_exit(K, kill), _, true)),
	\+ task_recv(never, [timeout(0.01)]),
	retractall(webnodes:spawned_by(_, _)),
	retractall(saw(_, _)).

% The child's first act: is it recorded, may peer reach it, and may it spawn, which needs its own record.

first_act :-
	task_self(Me),
	assertz(kid(Me)),
	(webnodes:spawned_by(_, Me) -> R = recorded ; R = unrecorded),
	self_url(S), peer(P),
	(webnodes:may_reach(Me@S, r([], [], 16, 100), P, [S]) -> M = reachable ; M = refused),
	catch((actor_spawn(user:true, _), G = spawns), error(E, _), G = E),
	assertz(saw(first_act, [R, M, G])),
	actor_recv(_).

parent(Opts) :-
	task_self(Me),
	assertz(kid(Me)),
	catch((actor_spawn(user:first_act, C, Opts), C = Id@_, (webnodes:spawned_by(_, Id) -> R = recorded ; R = unrecorded)),
		error(E, _), R = E),
	assertz(saw(spawned, R)),
	actor_recv(_).

holder(Mutex, Secs) :-
	with_mutex(Mutex, (assertz(holding(Mutex)), sleep(Secs))),
	retractall(holding(Mutex)).

wait_holding(M) :- (holding(M) -> true ; sleep(0.001), wait_holding(M)).

% '$actor_links' held by another thread, so the link(true) spawn yields after making the child.

links_held(Got) :-
	thread_create(holder('$actor_links', 0.2), H, []),
	wait_holding('$actor_links'),
	sandboxed(10000000, user:parent([link(true)]), _),
	wait_saw(spawned),
	wait_saw(first_act),
	thread_join(H, _),
	saw(first_act, A), saw(spawned, S),
	Got = A-S,
	clean.

% '$webnodes' taken by another thread once a place is held, so the record's lock is contended.

grabber(Until) :-
	repeat,
	(	webnodes:spawned_by(_, pending(_)) -> !, with_mutex('$webnodes', sleep(0.05))
	;	get_time(Now), Now > Until -> !
	;	fail
	).

webnodes_held(Got) :-
	get_time(T0), Until is T0 + 0.5,
	thread_create(grabber(Until), H, []),
	sandboxed(10000000, user:parent([]), _),
	wait_saw(spawned),
	wait_saw(first_act),
	thread_join(H, _),
	saw(first_act, A), saw(spawned, S),
	Got = A-S,
	clean.

% A budget swept one goal at a time across the spawn, each parent on a thread of its own: what is left at the end.

burn(0) :- !.
burn(N) :- N1 is N - 1, burn(N1).

budgeted :- burn(300), actor_spawn(user:counted, _).

counted :- task_self(Me), assertz(kid(Me)).

sweep_one(B, C-Pl) :-
	retractall(kid(_)),
	retractall(webnodes:spawned_by(_, _)),
	thread_create((sandboxed(B, user:budgeted, _), task_wait), T, []),
	thread_join(T, _),
	(	kid(K), \+ (webnodes:spawned_by(_, P), P == K) -> C = unrecorded
	;	kid(_) -> C = recorded
	;	C = no_child
	),
	(webnodes:spawned_by(_, pending(_)) -> Pl = place_held ; Pl = no_place).

budget_sweep(Got) :-
	findall(O, (between(300, 1300, B), sweep_one(B, O)), Os),
	sort(Os, Got),
	retractall(kid(_)),
	retractall(webnodes:spawned_by(_, _)).

% With time slices, a task inside locked/1 that its thread's root then needs: node_spawn/7 records the actor.

spin_until(T) :- get_time(N), (N > T -> true ; atom_length(abc, _), spin_until(T)).

lock_spinner :- get_time(T0), T is T0 + 0.2, webnodes:locked(spin_until(T)).

slice_child :-
	task_self(Me),
	(webnodes:spawned_by(_, Me) -> R = recorded ; R = unrecorded),
	assertz(saw(slice_child, R)).

slice_root :-
	peer2(P), webnodes:downs_of(P, D0),
	webnodes:locked(assertz(webnodes:spawned_by(P, pending(ref1)))),
	task_create(lock_spinner, _),
	\+ task_recv(never, [timeout(0.02)]),
	catch((webnodes:node_spawn(P, inc, D0, ref1, 7@P, user:slice_child, []), R = ok), error(E, _), R = E),
	assertz(saw(node_spawn, R)),
	task_wait.

sliced(Got) :-
	set_prolog_flag(task_time_slice, 5),
	thread_create(slice_root, T, []),
	thread_join(T, _),
	set_prolog_flag(task_time_slice, 0),
	saw(node_spawn, N), saw(slice_child, C),
	(webnodes:spawned_by(_, pending(_)) -> Pl = place_held ; Pl = no_place),
	Got = [N, C, Pl],
	clean.

% A reader's check of a spawn's code(Hashes) looped while the sandbox's thread loads that module.

race_text(Text, H) :-
	findall(S, (between(1, 5000, I), format(atom(S), "f(~d, a~d).~n", [I, I])), Ss),
	atomic_list_concat([':- module(racemod, [f/2]).\n'|Ss], Text),
	webnodes:code_hash(Text, H).

loader(Text, H) :-
	sb_level(L), peer(P),
	catch(webnodes:load_texts([code(racemod, H, Text)], P, L), E, assertz(out(load(E)))),
	assertz(loaded).

checker(H) :-
	repeat,
	catch((webnodes:code_needed([code([racemod-H])], [racemod], N) -> R = N ; R = held), E, R = raised(E)),
	assertz(out(R)),
	loaded,
	!.

% A supervisor on the sandbox's list, asked by an actor of the sandbox to start or stop a child, would run any goal
% as this node's code, or stop its children: refused, as a plain call to it is not.

sup_request(Got) :-
	supervisor_start([], S),
	actor_register(sup1, S),
	findall(R, (member(G, [actor_call(sup1, '$sup_start_child'(halt), _), actor_send(sup1, '$sup_stop'), actor_call(sup1, '$sup_children', _)]),
		sandboxed(1000000, (catch((G, R0 = ok), error(R0, _), true), throw(got(R0))), P),
		actor_monitor(P, Ref), actor_recv(down(Ref, _, exception(got(R1))), [timeout(5)]),
		(R1 = permission_error(send, supervisor_request, '$call'(_, Q)) -> R = refused(Q) ; R1 = permission_error(send, supervisor_request, Q) -> R = refused(Q) ; R = R1)), Got),
	actor_unregister(sup1),
	supervisor_stop(S),
	clean.

% A restricted peer's send to a name on its list: delivered, but not a supervisor's request.

peer_sends(Got) :-
	'$node_name'(Self), peer2(P2),
	findall(M-R, (member(M, ['$call'('$from'(1@P2, r), '$sup_start_child'(halt)), '$sup_stop', '$call'('$from'(1@P2, r), '$sup_children'), hello]),
		(webnodes:allowed(restricted(r([sup1], [], 2, 100)), send(sup1@Self, M), c(P2, inc, [Self], x), _) -> R = sent ; R = dropped)), Got).

% A spawn's code(Hashes) is checked before '$webnodes' is taken: no more entries than modules(Names), each on it.

code_list(Got) :-
	length(Cs, 40), maplist(=(0'a), Cs), atom_codes(H, Cs),
	findall(R, (member(L, [[m1-H], [m1-H, m1-H], [m2-H], [m1-bad]]), (webnodes:code_needed([code(L)], [m1], R0) -> R = R0 ; R = none)), Rs),
	Rs = [need_code(_), error(error(E2, _)), error(error(E3, _)), error(error(E4, _))],
	Got = [E2, E3, E4].

code_loading(Got) :-
	race_text(Text, H),
	thread_create(checker(H), C, []),
	thread_create(loader(Text, H), L, []),
	thread_join(L, _), thread_join(C, _),
	findall(R, (out(R), R \= need_code(_), R \== held), Odd0),
	sort(Odd0, Odd),
	findall(R, out(R), Rs), last(Rs, Last),
	Got = Odd-Last.

% A restricted peer's Ref given twice: each spawn holds a place and gives one back.

room(P, Ref, Why) :- webnodes:spawn_room(P, Ref, 2, Why).

spawn_for(P, Ref) :-
	webnodes:downs_of(P, D0),
	webnodes:node_spawn(P, inc, D0, Ref, 7@P, user:actor_recv(_), []).

dup_ref(Got) :-
	peer2(P),
	room(P, r1, A1), room(P, r1, A2),
	spawn_for(P, r1),
	room(P, r2, A3),
	spawn_for(P, r1),
	\+ task_recv(never, [timeout(0.02)]),
	findall(I, (webnodes:spawned_by(P, I), integer(I), '$task_alive'(I)), Is),
	length(Is, N),
	(webnodes:spawned_by(P, pending(_)) -> Pl = place_held ; Pl = no_place),
	Got = [A1, A2, A3]-N-Pl,
	forall(member(I, Is), assertz(kid(I))),
	clean.

% A sandboxed actor's timers end with it: one to itself by Pid, and one to a name on its list, whose task is cancelled.

set_timers :-
	actor_self(Me),
	actor_send_after(60, Me, late, T1),
	actor_send_after(60, sup1, late, T2),
	throw(timers(T1, T2)).

timers(Got) :-
	sandboxed(1000000, user:set_timers, P),
	actor_monitor(P, R),
	actor_recv(down(R, _, Why)),
	(	Why = exception(timers(T1, T2))
	->	\+ task_recv(never, [timeout(0.2)]),
		( '$task_cancel_timer'(T1) -> A = left ; A = dropped ),
		( '$task_alive'(T2) -> B = left ; B = dropped ),
		Got = [A, B]
	;	Got = Why
	),
	clean.

% A spawn into a variable that dif/2 holds apart from the Pids to come: the binding is refused.

picky :-
	actor_self(Me@N),
	findall(I@N, (between(1, 64, K), I is Me + K), Ps),
	maplist(dif(P), Ps),
	(actor_spawn(user:counted, P) -> R = spawned ; R = refused),
	assertz(saw(picky, R)).

refused_pid(Got) :-
	retractall(kid(_)),
	sandboxed(10000000, user:picky, _),
	wait_saw(picky),
	saw(picky, R),
	\+ task_recv(never, [timeout(0.05)]),
	(kid(_) -> C = child_ran ; C = no_child),
	(webnodes:spawned_by(_, pending(_)) -> Pl = place_held ; Pl = no_place),
	Got = [R, C, Pl],
	clean.

main :-
	(threads -> fake_node ; true),
	result(links_held, links_held(G1), G1, [recorded, reachable, spawns]-recorded),
	result(webnodes_held, webnodes_held(G2), G2, [recorded, reachable, spawns]-recorded),
	result(budget_sweep, budget_sweep(G3), G3, [no_child-no_place, recorded-no_place]),
	result(sliced, sliced(G4), G4, [ok, recorded, no_place]),
	result(code_loading, code_loading(G5), G5, []-held),
	result(sup_request, sup_request(G8), G8, [refused('$sup_start_child'(halt)), refused('$sup_stop'), ok]),
	result(peer_sends, peer_sends(G9), G9, ['$call'('$from'(1@'ws://peer2.test:1/node', r), '$sup_start_child'(halt))-dropped, '$sup_stop'-dropped, '$call'('$from'(1@'ws://peer2.test:1/node', r), '$sup_children')-sent, hello-sent]),
	result(code_list, code_list(G7), G7, [domain_error(code_option, [m1-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa, m1-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa]), permission_error(load, code, m2), domain_error(code_option, [m1-bad])]),
	result(dup_ref, dup_ref(G6), G6, [ok, ok, resource_error(max_spawns)]-2-no_place),
	result(timers, timers(G10), G10, [dropped, dropped]),
	result(refused_pid, refused_pid(G11), G11, [refused, child_ran, no_place]).
