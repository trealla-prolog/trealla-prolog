% With occurs_check=error, a match that made a cyclic term threw, and a caught error was taken for a match: a message was
% taken, a blackboard value was deleted or replaced, and a choicepoint of the caller's was dropped. SWI keeps the message.

:- initialization(main).
:- use_module(library(lists)).
:- dynamic(t/2).

t(task_recv_1, R) :- mail, c(task_recv(f(X,X)), R), task_recv(f(_,_)).
t(task_recv_2, R) :- mail, c(task_recv(f(X,X), [timeout(0)]), R), task_recv(f(_,_)).
t(task_recv_any, R) :- mail, c(task_recv(_, [any([a,f(X,X)]),timeout(0)]), R), task_recv(f(_,_)).
t(get_message_2, R) :- queued(Q, c(thread_get_message(Q, f(X,X)), R), thread_peek_message(Q, f(_,_)), R).
t(get_message_3, R) :- queued(Q, c(thread_get_message(Q, f(X,X), [timeout(0)]), R), thread_peek_message(Q, f(_,_)), R).
t(peek_message, R) :- queued(Q, c(thread_peek_message(Q, f(X,X)), R), thread_peek_message(Q, f(_,_)), R).
t(bb_delete, R) :- bb_put(occ, f(Y,g(Y))), c(bb_delete(occ, f(X,X)), R), bb_get(occ, f(_,_)).
t(bb_update, R) :- bb_put(occ, f(Y,g(Y))), c(bb_update(occ, f(X,X), new), R), bb_get(occ, f(_,_)).
t(memberchk, R) :- c(memberchk(f(X,X), [a,f(Y,g(Y)),f(1,1)]), R), var(X).
t(unifiable, R) :- c(unifiable(f(X,X), f(Y,g(Y)), L), R), var(L).
t(reset, R) :- c(reset(shift(f(Y,g(Y))), f(X,X), K), R), var(K).
t(read_term, R) :- open_string("f(A,B).", S), c(read_term(S, T, [variables([Z|_]),variable_names(['A'=f(Z)|_])]), R), var(T).

c(G, R) :- catch(( G -> R = matched ; R = failed ), error(E, _), E =.. [R|_]).
mail :- task_self(Me), ( task_recv(_) -> true ; true ), task_send(Me, f(Y,g(Y))).

queued(Q, Get, Kept, _) :-
	current_prolog_flag(threads, true), !,
	message_queue_create(Q),
	thread_send_message(Q, f(Y,g(Y))),
	Get,
	Kept,
	message_queue_destroy(Q).
queued(_, _, _, representation_error).

main :-
	set_prolog_flag(occurs_check, error),
	forall(
		clause(t(T, _), _),
		(	findall(N-R, ( between(1, 3, N), ( t(T, R) -> true ; R = lost ) ), L),
			format("~w: ~w~n", [T, L])
		)).
