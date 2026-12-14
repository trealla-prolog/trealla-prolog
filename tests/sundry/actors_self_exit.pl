% An actor that exits itself dies with that reason even if its goal ends before it next waits, as in Erlang. A task
% actor's exit took effect only at its next wait, so one whose goal then ended was taken as ending normally (true),
% a kill too; a thread actor's didn't.

:- use_module(library(actors)).
:- initialization(main).

main :-
	r(exit_then_end, [], (actor_self(S), actor_exit(S, boom))),
	r(kill_then_end, [], (actor_self(S), actor_exit(S, kill))),
	r(exit_then_wait, [], (actor_self(S), actor_exit(S, boom), actor_recv(_))),
	r(thread_exit_then_end, [thread(true)], (actor_self(S), actor_exit(S, boom))),
	r(normal_exit_ignored, [], (actor_self(S), actor_exit(S, true))),
	r(trapped_exit_then_end, [trap_exit(true)], (actor_self(S), actor_exit(S, boom))).

r(Label, Opts, G) :-
	actor_spawn(G, P, Opts),
	actor_monitor(P, Ref),
	(actor_recv(down(Ref, _, Why), [timeout(5)]) -> true ; Why = none),
	format("~w: ~q~n", [Label, Why]).
