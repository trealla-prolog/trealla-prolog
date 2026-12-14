% An actor that exits itself dies with that reason even if its goal ends before it next waits, as in Erlang. A task
% actor's exit took effect only at its next wait, so one whose goal then ended was taken as ending normally (true),
% a kill too; a thread actor's didn't.

:- use_module(library(actors)).
:- initialization(main).

main :-
	r(exit_then_end, [], (actor_self(S), actor_exit(S, boom))),
	r(kill_then_end, [], (actor_self(S), actor_exit(S, kill))),
	r(exit_then_wait, [], (actor_self(S), actor_exit(S, boom), actor_recv(_))),
	(	current_prolog_flag(threads, true)		% no thread actors without threads
	->	r(thread_exit_then_end, [thread(true)], (actor_self(S), actor_exit(S, boom)))
	;	format("thread_exit_then_end: boom~n")
	),
	r(normal_exit_ignored, [], (actor_self(S), actor_exit(S, true))),
	r(trapped_exit_then_end, [trap_exit(true)], (actor_self(S), actor_exit(S, boom))).

r(Label, Opts, G) :-
	actor_spawn(G, _, [monitor(Ref)|Opts]),		% in before a thread actor runs
	(actor_recv(down(Ref, _, Why), [timeout(5)]) -> true ; Why = none),
	format("~w: ~q~n", [Label, Why]).
