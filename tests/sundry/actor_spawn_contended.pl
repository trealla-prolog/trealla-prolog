% A task actor spawning with link or name waits for '$actor_links', which another thread holds here. It used to let
% the child run meanwhile, which ended first: the link threw existence_error (or a trapping spawner got noproc), and
% the name was left on a dead actor, with a monitor after it answering noproc. The child is now held off the ready
% queue until its options are in. Needs threads; without, it prints what it would.

:- use_module(library(actors)).
:- initialization(main).

hold_links(To) :-
	with_mutex('$actor_links', (actor_send(To, held), sleep(0.1))).

% Run G as an actor while another thread holds '$actor_links' from just before G starts.

contended(Name, G) :-
	actor_spawn(runner(G), P, [monitor(Ref)]),
	actor_recv(down(Ref, P, R)),
	format("~w: ~q~n", [Name, R]).

runner(G) :-
	actor_self(Me),
	thread_create(hold_links(Me), T, []),
	actor_recv(held),
	call(G),
	thread_join(T, _).

link :-
	actor_spawn(true, _, [link(true)]).

name :-
	actor_spawn(true, P, [name(contended_name), monitor(Ref)]),
	actor_recv(down(Ref, P, R)),
	( actors:'$actor_name'(contended_name, _) -> Left = true ; Left = false ),
	R == true, Left == false.

trap :-
	actor_flag(trap_exit, true),
	actor_spawn(true, P, [link(true)]),
	actor_recv(exit(P, R)),
	R == true.

main :-
	(	current_prolog_flag(threads, true)
	->	contended(link, link),
		contended(name, name),
		contended(trap, trap)
	;	forall(member(N, [link, name, trap]), format("~w: true~n", [N]))
	).
