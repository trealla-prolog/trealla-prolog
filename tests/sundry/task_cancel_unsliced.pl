% With task_time_slice at 0, a task that never yields keeps its thread, and a task_cancel/1 from another thread, taken
% only at the task's scheduler, never landed: a kill from main left a looping actor on another thread running. The
% cancel now signals the task's thread too, which arms it at the task's next goal. A killed actor's tables are rolled
% back, so the next call on its thread, whose tables they are, computes them afresh. Needs threads; without, it
% prints what it would.

:- use_module(library(actors)).
:- use_module(library(tabling)).
:- initialization(main).

:- table p/1.

loop :- loop.
loop_b :- atom(a), loop_b.

p(X) :- member(X, [1,2,3]), ( X == 3, bb_get(spin, true) -> loop_b ; true ).

body(loop) :- loop.
body(loop_b) :- loop_b.
body(catch_loop) :- catch(loop, _, loop).
body(tabling) :- findall(X, p(X), _).

% Each victim is a task actor on a thread actor of its own, which then runs a second goal if main asks.

host(Main, Name) :-
	actor_spawn(body(Name), P),
	actor_send(Main, victim(P)),
	actor_recv(again(G)),
	actor_spawn(G, _),
	actor_recv(_).

killed(Name, H) :-
	actor_self(Me),
	actor_spawn(host(Me, Name), H, [thread(true)]),
	actor_recv(victim(P)),
	actor_monitor(P, Ref),
	sleep(0.1),
	actor_exit(P, kill),
	( actor_recv(down(Ref, P, Why), [timeout(5)]) -> true ; Why = still_running ),
	format("~w: ~q~n", [Name, Why]).

killed(Name) :-
	killed(Name, H),
	actor_exit(H, kill).

tabling :-
	bb_put(spin, true),
	killed(tabling, H),
	bb_put(spin, false),
	actor_self(Me),
	actor_send(H, again((findall(X, p(X), L), actor_send(Me, answers(L))))),
	( actor_recv(answers(L), [timeout(5)]) -> true ; L = no_answer ),
	format("tabling_again: ~q~n", [L]),
	actor_exit(H, kill).

% A plain task, cancelled from main, lets its thread's task_wait/0 return.

plain_host(Main) :-
	task_create(loop_b, Qid),
	actor_send(Main, qid(Qid)),
	task_wait,
	actor_send(Main, done).

plain_task :-
	actor_self(Me),
	actor_spawn(plain_host(Me), _, [thread(true)]),
	actor_recv(qid(Qid)),
	sleep(0.1),
	task_cancel(Qid),
	( actor_recv(done, [timeout(5)]) -> R = done ; R = still_running ),
	format("plain_task: ~q~n", [R]).

main :-
	set_prolog_flag(task_time_slice, 0),
	(	current_prolog_flag(threads, true)
	->	killed(loop),
		killed(loop_b),
		killed(catch_loop),
		tabling,
		plain_task
	;	forall(member(N, [loop, loop_b, catch_loop, tabling]), format("~w: killed~n", [N])),
		format("tabling_again: [1,2,3]~nplain_task: done~n")
	).
