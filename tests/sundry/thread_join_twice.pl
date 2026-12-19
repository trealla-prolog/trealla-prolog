% thread_join/2 on a thread another is already joining raises permission_error(join, thread, T), as in SWI, and halt
% leaves such a thread to its joiner rather than joining it a second time, which ASan aborted on. A build without
% threads prints the same.

:- initialization(main).

main :-
	(	current_prolog_flag(threads, true) ->
		thread_create(sleep(0.5), T, []),
		thread_create(thread_join(T, _), _, [detached(true)]),
		sleep(0.1),
		catch(thread_join(T, _), error(E, _), true),
		(	E = permission_error(join, thread, T0), T0 == T -> writeln('second join: permission_error(join,thread)')
		;	writeq(second_join(E)), nl
		),
		thread_create(sleep(0.3), U, []),
		thread_create(thread_join(U, _), _, [detached(true)]),
		sleep(0.1)
	;	writeln('second join: permission_error(join,thread)')
	),
	writeln('halt while a join waits').
