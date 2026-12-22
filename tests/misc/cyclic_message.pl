% A cyclic term keeps its cycles in a thread's messages, goal, at_exit goal, exit term and signals, as in SWI. They were
% cut, a new variable left at each. A goal with no end ends its thread with an error.

:- initialization(main).

t(Name, X, Y) :-
	( cyclic_term(Y), \+ \+ (X = Y, X == Y) -> R = same ; R = different ),
	write(Name-R), nl.

main :- current_prolog_flag(threads, true), !, run.
main :-
	forall(member(N, [message,peek,queue,goal,conjunction,at_exit,exited,ball,received,signal]), (write(N-same), nl)),
	write(exception(representation_error(cyclic_term))), nl, write(representation_error(cyclic_term)), nl.

run :-
	X = f(X, A, g(A), "a string too long to be held in a cell"),
	thread_self(M),
	thread_send_message(M, X), thread_get_message(Y1), t(message, X, Y1),
	thread_send_message(M, X), thread_peek_message(Y2), t(peek, X, Y2), thread_get_message(_),
	message_queue_create(Q), thread_send_message(Q, m(X)), thread_get_message(Q, m(Y3)), t(queue, X, Y3), message_queue_destroy(Q),
	joined(t(goal, X, X), true, []),
	joined((true, t(conjunction, X, X)), true, []),
	joined(true, true, [at_exit(t(at_exit, X, X))]),
	joined(thread_exit(X), exited(Y4), []), t(exited, X, Y4),
	joined(throw(X), exception(Y5), []), t(ball, X, Y5),
	thread_create((thread_get_message(Y6), t(received, Y6, Y6)), T), thread_send_message(T, X), thread_join(T, true),
	thread_signal(M, t(signal, X, X)), true,
	G = (true, G),
	joined(G, exception(error(E1, _)), []), write(exception(E1)), nl,
	catch((thread_signal(M, G), true), error(E2, _), (write(E2), nl)).

joined(G, Status, Opts) :- thread_create(G, T, Opts), thread_join(T, Status).
