% The directives and initialization/1 goals of a file that a thread loads run in that thread, as in SWI-Prolog. They took
% themselves to be in the main thread, so they set its global variables, at the same time as it, and got its messages.

:- initialization(main).

:- dynamic(here/1).
:- dynamic(went_on/0).
:- dynamic(main_thread/1).
:- prolog_load_context(directory, D), assertz(here(D)).

% A wait in a directive is ended by a signal or thread_cancel/1, and then so is the thread: it went on

waits(_, _) :- \+ current_prolog_flag(threads, true), !.
waits(F, G) :-
	thread_self(Me), retractall(went_on),
	thread_create(( consult(F), assertz(went_on) ), T, [at_exit(thread_send_message(Me, over))]),
	thread_get_message(waiting(T)), call(G, T), thread_get_message(over),
	(	went_on -> writeq(went_on(G)), nl ; true ).

exit(T) :- thread_signal(T, thread_exit(bye)), thread_join(T, S), ( S == exited(bye) -> true ; writeq(S), nl ).

load(F) :- nb_setval(from, thread), consult(F), nb_getval(from, X), writeq(from(X)), nl.

main :-
	here(D), atom_concat(D, '/directive_thread/f', F),
	(	current_prolog_flag(threads, true) -> thread_create(load(F), T, [alias(loader)]), thread_join(T, S)
	;	load(F), S = true
	),
	writeq(S), nl,
	(	current_prolog_flag(threads, true), catch(nb_getval(from, X), _, fail) -> writeq(X) ; writeq(none) ), nl,
	atom_concat(D, '/directive_thread/wait', W), ( current_prolog_flag(threads, true) -> thread_self(Me), assertz(main_thread(Me)) ; true ),
	waits(W, exit), waits(W, thread_cancel),
	atom_concat(D, '/directive_thread/wait_init', WI), waits(WI, exit), goes_on, waits(WI, thread_cancel), goes_on.

% When it was an initialization/1 goal that ended so all threads were taken to be halting: no error was thrown, no wait
% waited and tpl went no further

goes_on :-
	get_time(T0), sleep(0.02), get_time(T1), ( T1-T0 >= 0.02 -> true ; write(no_sleep), nl ),
	catch(atom_length(_, _), error(E, _), ( writeq(E), nl )).
