% thread_cancel(main) and thread_detach(main) passed a three-part expected text to throw_error, whose split
% handled one comma only and wrote past the error term: a bus error.

:- initialization(main).

t(G) :- catch((G, R = succeeded), error(E, _), R = E), writeq(R), nl.

main :-
	(	current_prolog_flag(threads, true)
	->	t(thread_cancel(main)),
		t(thread_detach(main))
	;	writeq(permission_error(cancel,thread,main)), nl,
		writeq(permission_error(detach,thread,main)), nl
	).
