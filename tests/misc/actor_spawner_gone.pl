% A thread actor whose spawner ends before giving it the go-ahead, as when the spawner is killed mid-spawn, ends without
% running its goal, where it used to wait for ever; a spawner not yet joined counts as ended. Builds without threads
% print the same lines.

:- initialization(main).

:- use_module(library(actors)).

:- dynamic(ran/0).
:- dynamic(child/1).

main :-
	(	current_prolog_flag(threads, true) -> run
	;	writeln('child gone: true, goal ran: false'),
		writeln('not joined: child gone: true, goal ran: false')
	).

run :-
	spawner(Sp, T),
	thread_join(Sp, _),
	gone(T, 100, Gone),
	(ran -> Ran = true ; Ran = false),
	format("child gone: ~w, goal ran: ~w~n", [Gone, Ran]),
	spawner(Sp2, T2),
	gone(T2, 100, Gone2),
	(ran -> Ran2 = true ; Ran2 = false),
	format("not joined: child gone: ~w, goal ran: ~w~n", [Gone2, Ran2]),
	thread_join(Sp2, _).

spawner(Sp, T) :-
	retractall(child(_)),
	thread_create((task_self(Me), actors:'$actor_ref'(Ref),
		thread_create(actors:'$actor_thread_body'(assertz(ran), Me, Ref), T0, [detached(true)]),
		assertz(child(T0))), Sp, []),
	until_child(T).

until_child(T) :- (child(T) -> true ; sleep(0.02), until_child(T)).

gone(T, N, Gone) :-
	(	\+ catch(thread_property(T, status(running)), _, fail) -> Gone = true
	;	N > 0 -> sleep(0.05), N1 is N - 1, gone(T, N1, Gone)
	;	Gone = false
	).
