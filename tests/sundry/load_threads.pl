% Two threads each loading a file of its own into user, made to take turns by meet/0. The module kept what a load needs,
% such as the file its clauses are from, so each took the other's for its own: clauses were lost as overwritten by the
% other file, an if in one hid clauses of the other, and the first done ran the goals of the other's initialization/1.

:- initialization(main).

:- dynamic(note/1).
:- dynamic(here/1).

% A thread is given whole names: a relative one is found beside the file being loaded only by the thread loading it

:- prolog_load_context(directory, D), assertz(here(D)).

file(Name, Path) :- here(D), atom_concat(D, '/', D1), atom_concat(D1, Name, Path).

% Waits for the other thread to get as far, a turn of its own if there are no threads.

meet :- current_prolog_flag(threads, true), nb_getval(other, T), !, thread_self(Me), thread_send_message(T, met(Me)), thread_get_message(met(T)).
meet.

wait_for_end :- current_prolog_flag(threads, true), nb_getval(other, T), !, thread_get_message(ended(T)).
wait_for_end.

load(F, Main) :-
	thread_get_message(other(T)), nb_setval(other, T),
	consult(F),
	thread_self(Me), thread_send_message(T, ended(Me)), thread_send_message(Main, done(F)).

both(F1, F2) :-
	current_prolog_flag(threads, true), !,
	thread_self(Main),
	thread_create(load(F1, Main), T1, []), thread_create(load(F2, Main), T2, []),
	thread_send_message(T1, other(T2)), thread_send_message(T2, other(T1)),
	thread_join(T1, S1), thread_join(T2, S2), writeq([S1,S2]), nl.
both(F1, F2) :- consult(F2), consult(F1), writeq([true,true]), nl.

all(G) :- ( catch(findall(X, call(G, X), L), error(E, _), L = E) -> true ; L = none ), writeq(G-L), nl.

main :-
	file('load_threads/one', One), file('load_threads/two', Two), both(One, Two),
	all(one), all(two), all(both), all(note).
