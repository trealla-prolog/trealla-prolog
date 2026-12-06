% A string bound to a variable moved to the global store goes when the query does: see `make leaks`. The slot held
% it counted and only backtracking let it go, so a goal that simply ended, a thread's or an engine's too, kept it.
% library(http)'s server lost its capture string on every request.

:- initialization(main).

mk(R) :- R = f(V), atom_string('a string long enough to be counted', V).

in_thread :-
	(	current_prolog_flag(threads, true)
	->	thread_create(mk(_), T, []), thread_join(T, S), S == true
	;	true
	).

main :-
	mk(R), R = f(S), string_length(S, N), write(N), nl,
	( in_thread -> write(thread) ; write(thread_failed) ), nl,
	engine_create(X, mk(X), E), engine_next(E, f(S2)), engine_destroy(E), string_length(S2, N2), write(N2), nl.
