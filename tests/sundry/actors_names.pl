% library(actors): names and introspection.

:- initialization(main).
:- use_module(library(actors)).

report(Name, Got, Expect) :-
	(	Got == Expect
	->	format("~w: ok~n", [Name])
	;	format("~w: FAILED got ~q wanted ~q~n", [Name,Got,Expect])
	).

recv(M, R) :- ( actor_recv(M, [timeout(5)]) -> R = M ; R = timeout ).
err(G, E) :- catch((G, E = none), E0, (E0 = error(E, _) -> true ; E = E0)).

pong :- actor_recv(ping(To)), actor_send(To, pong), pong.
wait_for(M) :- actor_recv(M).
started(Me) :- actor_self(P), actor_send(Me, started(P)), actor_recv(_).

names :-
	actor_self(Me),
	actor_spawn(pong, P, [name(ponger)]),
	actor_send(ponger, ping(Me)),
	recv(pong, R1),
	report(send_by_name, R1, pong),
	( actor_whereis(ponger, W) -> true ; W = none ), report(whereis, W, P),
	err(actor_register(other, P), E2), report(one_name_per_pid, E2, permission_error(create, actor_name, other)),
	actor_spawn(wait_for(go), Q),
	err(actor_register(ponger, Q), E3), report(name_held, E3, permission_error(create, actor_name, ponger)),
	(	current_prolog_flag(threads, true)		% no thread aliases without threads
	->	err(actor_register(main, Q), E4)
	;	E4 = permission_error(create, actor_name, main)
	),
	report(thread_alias_refused, E4, permission_error(create, actor_name, main)),
	err(actor_spawn(wait_for(go), _, [name(ponger)]), E5), report(spawn_name_held, E5, permission_error(create, actor_name, ponger)),
	err(actor_send(nobody, hi), E6), report(send_to_unknown_name, E6, existence_error(actor, nobody)),
	err(actor_register(_, Q), E7), report(register_unbound, E7, instantiation_error),
	err(actor_register(7, Q), E8), report(register_not_atom, E8, type_error(atom, 7)),
	actor_monitor(ponger, Ref),
	actor_exit(ponger, kill),
	recv(down(Ref, P, R9), _),
	report(monitor_and_exit_by_name, R9, killed),
	( actor_whereis(ponger, _) -> R10 = held ; R10 = dropped ), report(death_drops_name, R10, dropped),
	actor_register(ponger, Q),
	actor_unregister(ponger),
	( actor_whereis(ponger, _) -> R11 = held ; R11 = gone ), report(unregister, R11, gone),
	err(actor_unregister(ponger), E12), report(unregister_unknown, E12, existence_error(actor, ponger)),
	actor_spawn(true, Gone, [monitor(GR)]), recv(down(GR, Gone, _), _),
	err(actor_register(late, Gone), E13), report(register_dead_pid, E13, existence_error(actor, Gone)),
	actor_exit(Q, kill).

introspection :-
	actor_self(Me),
	actor_spawn(wait_for(go), P, [name(watched), trap_exit(true)]),
	actor_send(P, a), actor_send(P, b),
	actor_property(P, mailbox_size(N)), report(mailbox_size, N, 2),
	actor_link(P),
	actor_monitor(P, _),
	actor_property(watched, links(L1)), report(links, L1, [Me]),
	actor_property(P, monitored_by(L2)), report(monitored_by, L2, [Me]),
	actor_property(P, name(N3)), report(name, N3, watched),
	actor_property(P, trap_exit(T4)), report(trap_exit, T4, true),
	actor_property(P, backend(B5)), report(backend, B5, task),
	actor_spawn((actor_monitor(P, _), actor_send(Me, ready), actor_recv(go)), Wt),
	recv(ready, _),
	findall(X, actor_property(Wt, X), Ps),
	( memberchk(monitors([P]), Ps) -> R6 = ok ; R6 = Ps ), report(monitors, R6, ok),
	length(Ps, NP), report(all_properties, NP, 6),
	( actor_alive(P) -> A7 = alive ; A7 = dead ), report(alive, A7, alive),
	( actor_alive(watched) -> A8 = alive ; A8 = dead ), report(alive_by_name, A8, alive),
	( actor_alive(nobody) -> A9 = alive ; A9 = dead ), report(unknown_name_not_alive, A9, dead),
	err(actor_property(P, colour(_)), E10), ( E10 = domain_error(actor_property, colour(_)) -> R10 = ok ; R10 = E10 ), report(property_unknown, R10, ok),
	actor_send(Wt, go), actor_send(P, go),
	recv(exit(P, _), _),
	( actor_alive(P) -> A11 = alive ; A11 = dead ), report(ended_not_alive, A11, dead),
	( actor_property(P, _) -> R12 = some ; R12 = none ), report(ended_has_no_properties, R12, none).

supervised_names :-
	actor_self(Me),
	supervisor_start([child(started(Me), [name(worker)])], Sup),
	recv(started(A), _),
	actor_exit(worker, kill),
	recv(started(B), _),
	( actor_whereis(worker, W) -> true ; W = none ),
	( A \== B, W == B -> R = renamed ; R = W-A-B ), report(restart_takes_the_name, R, renamed),
	supervisor_stop(Sup).

main :-
	names,
	introspection,
	supervised_names,
	task_wait,
	findall(x, (actors:'$actor_name'(_, _) ; actors:'$actor_named'(_, _)), Left),
	report(no_names_left, Left, []).
