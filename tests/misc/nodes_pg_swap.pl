% A member changing its card was taken out of the group before it was put back, so another thread could find the
% group empty in between: it is put in first now. The same goes for own/1, code_text/4 and a peer's members.

:- use_module(library(actors/webnodes)).
:- use_module(library(actors)).

:- initialization(main).

main :-
	(	current_prolog_flag(threads, true) -> run
	;	writeln('group never found empty: yes')
	).

% Changes a member's card 1000 times while another thread looks at the group.

run :-
	node_start([port(3468), name('ws://127.0.0.1:3468/node'), cookie(secret)]),
	actor_spawn(actor_recv(_), P),
	pg_join(g, P, c(0)),
	thread_create(look(0), T, []),
	forall(between(1, 1000, I), pg_join(g, P, c(I))),
	thread_send_message(T, stop),
	thread_join(T, exited(Misses)),
	(Misses =:= 0 -> Never = yes ; Never = no(Misses)),
	format("group never found empty: ~w~n", [Never]),
	node_stop.

look(M0) :-
	(	thread_peek_message(stop) -> thread_exit(M0)
	;	pg_members(g, Ms),
		(Ms == [] -> M1 is M0 + 1 ; M1 = M0),
		look(M1)
	).
