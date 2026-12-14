% A message's strings and run-time atoms go once it is read or dropped: see `make leaks`. Sending took a reference to
% each on the scratch copy as well as on the message, and nothing gave the first back, so every heap string sent with
% task_send/2 or actor_send/2 stayed for good.

:- use_module(library(actors)).
:- initialization(main).

text(S) :- format(string(S), "a string ~w long enough to be counted", [x]).
name(A) :- atom_string(A, "an atom long enough to be counted on its own").

made(T) :- text(S), name(A), T = m(S, A).

show(Case, m(S, A)) :- string_length(S, N), atom_length(A, M), format("~w: ~d ~d~n", [Case, N, M]).

on_thread(Me) :-
	(	current_prolog_flag(threads, true) ->
		actor_spawn((made(T), actor_send(Me, thread(T))), _, [thread(true)])
	;	made(T), actor_send(Me, thread(T))
	).

main :-
	actor_self(Me),
	made(T1), actor_send(Me, T1), actor_recv(R1), show(self, R1),
	actor_spawn((made(T), actor_send(Me, task(T))), _, []), actor_recv(task(R2)), show(task, R2),
	actor_spawn(true, P, [monitor(Ref)]), made(T3), actor_send(P, T3), actor_recv(down(Ref, _, _)), write(unread), nl,
	made(T4), actor_send_after(0.01, Me, later(T4), _), actor_recv(later(R4)), show(later, R4),
	on_thread(Me), actor_recv(thread(R5)), show(thread, R5),
	text(S), task_self(Id), task_send(Id, S), task_recv(R6), string_length(R6, N6), format("task_send: ~d~n", [N6]).
