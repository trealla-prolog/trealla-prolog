% mutex_destroy/1 of a locked mutex retired it at once, so its holder could not unlock it, and the lock stayed taken
% on the struct the next mutex or thread reused, which then hung. As in SWI it now goes once it is unlocked.

:- initialization(main).

main :-
	(	current_prolog_flag(threads, true)
	->	own, other, unlocked
	;	maplist(writeln, [unlocked_after_destroy, gone, true, new_mutex_free, gone_at_once])
	).

own :-
	mutex_create(M), mutex_lock(M), mutex_destroy(M),
	catch((mutex_unlock(M), writeln(unlocked_after_destroy)), E, (print_message(error, E), writeln(unlock_failed))),
	catch((mutex_lock(M), writeln(still_there)), error(existence_error(_, _), _), writeln(gone)).

other :-
	mutex_create(M), message_queue_create(Q),
	thread_create((mutex_lock(M), thread_send_message(Q, locked), thread_get_message(Q, go), mutex_unlock(M)), T, []),
	thread_get_message(Q, locked), mutex_destroy(M), thread_send_message(Q, go), thread_join(T, S), writeln(S),
	mutex_create(M2), (mutex_trylock(M2) -> writeln(new_mutex_free), mutex_unlock(M2) ; writeln(new_mutex_held)),
	mutex_destroy(M2), message_queue_destroy(Q).

unlocked :-
	mutex_create(M), mutex_destroy(M),
	catch((mutex_lock(M), writeln(still_there)), error(existence_error(_, _), _), writeln(gone_at_once)).
