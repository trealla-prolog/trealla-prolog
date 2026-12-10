% An uncaught error on the main thread prints even after thread_self/1, which once made the query look like a
% created thread's, whose error goes to its join status instead.

self :- ( current_prolog_flag(threads, true) -> thread_self(_) ; true ).

:- initialization((self, arg(1, foo, _))).
:- self, atom_length(1, _).
:- self, writeln(after_directive).
:- self, catch(throw(caught), E, (writeq(caught(E)), nl)).
:- (	current_prolog_flag(threads, true)
	->	thread_self(_), thread_create(throw(in_thread), T, []), thread_join(T, S)
	;	S = exception(in_thread)
	),
	writeq(joined(S)), nl.
