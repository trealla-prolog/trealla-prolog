% Threads that consult one changed file into modules of their own each read it: a thread that waits for another's load
% of a file has it loaded only if that was into the same module. And a program that loads files from its
% initialization/1 goal, as this does, isn't slowed by those done, though they use its module, still being loaded.

:- module(load_same_file_threads, []).

:- initialization(main).

:- dynamic(here/1).
:- prolog_load_context(directory, D), assertz(here(D)).

% The file counts the times it is read into each module, as rewriting it would need the time to change

both(F) :-
	current_prolog_flag(threads, true), !,
	thread_create(consult(lsf_a:F), T1, []), thread_create(consult(lsf_b:F), T2, []), thread_join(T1), thread_join(T2).
both(F) :- consult(lsf_a:F), consult(lsf_b:F).

times(M) :- findall(x, user:was_read(M), L), length(L, N), writeq(M-N), nl.

loop(0) :- !.
loop(N) :- here(D), atom_concat(D, '/load_same_file_threads/user_of_main', F), consult(F), N1 is N-1, loop(N1).

main :-
	here(D), atom_concat(D, '/load_same_file_threads/shared', F),
	both(F), both(F), times(lsf_a), times(lsf_b),
	loop(400), writeq(done), nl.

:- dynamic(user:was_read/1).
