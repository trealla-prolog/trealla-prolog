% A task actor's kill can't be caught, as a thread actor's can't: a catch/3 whose recovery loops kept a task actor
% going, as the cancel was caught once. Its cleanups still run. A plain task's cancel is still unwind(abort), which
% catch/3 takes once. Sliced, so main gets its turns beside a looping actor on one thread; tabling's rollback, which
% needs another thread as a table being built isn't sliced, is in task_cancel_unsliced.pl.

:- use_module(library(actors)).
:- initialization(main).

:- dynamic(seen/1).

loop :- loop.
loop_b :- atom(a), loop_b.

body(catch_loop) :- catch(loop, E, (assertz(seen(E)), loop)).
body(catch_loop_b) :- catch(loop_b, E, (assertz(seen(E)), loop_b)).
body(catch_cleanup) :- catch(setup_call_cleanup(true, loop, assertz(seen(cleaned))), _, loop).

pause :- \+ actor_recv(none, [timeout(0.1)]).

killed(Name) :-
	retractall(seen(_)),
	actor_spawn(body(Name), P, [monitor(Ref)]),
	pause,
	actor_exit(P, kill),
	( actor_recv(down(Ref, P, Why), [timeout(5)]) -> true ; Why = still_running ),
	findall(S, seen(S), Seen),
	format("~w: ~q ~q~n", [Name, Why, Seen]).

% An exit signal from a linked actor's death kills an actor not trapping exits, as kill does.

linked :-
	actor_spawn((actor_spawn((pause, throw(boom)), _, [link(true)]), catch(loop, _, loop)), P, [monitor(Ref)]),
	( actor_recv(down(Ref, P, Why), [timeout(5)]) -> true ; Why = still_running ),
	format("linked: ~q~n", [Why]).

plain_task :-
	retractall(seen(_)),
	task_create(catch(loop_b, E, assertz(seen(E))), Qid),
	pause,
	task_cancel(Qid),
	task_wait,
	findall(S, seen(S), Seen),
	format("plain_task: ~q~n", [Seen]).

main :-
	set_prolog_flag(task_time_slice, 10),
	killed(catch_loop),
	killed(catch_loop_b),
	killed(catch_cleanup),
	linked,
	plain_task.
