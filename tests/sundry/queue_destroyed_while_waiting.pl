% A receive waiting on a queue that message_queue_destroy/1 destroyed waited for ever, even one with messages none of
% which matched; with a timeout it timed out. As in SWI, it is now an existence error.

:- initialization(main).

main :-
	(	current_prolog_flag(threads, true)
	->	waits(get), waits(get_timeout), waits(get_unmatched)
	;	maplist(writeln, [existence_error, true, existence_error, true, existence_error, true])
	).

waits(G) :-
	message_queue_create(Q),
	thread_create((sleep(0.1), message_queue_destroy(Q)), T, []),
	catch((call(G, Q), writeln(got)), error(existence_error(_, _), _), writeln(existence_error)),
	thread_join(T, S), writeln(S).

get(Q) :- thread_get_message(Q, _).
get_timeout(Q) :- thread_get_message(Q, _, [timeout(10)]).
get_unmatched(Q) :- thread_send_message(Q, a), thread_get_message(Q, b).
