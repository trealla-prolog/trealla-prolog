% Threads calling a file's predicates as it loads: each clause runs as written or as compiled, never while half compiled.

:- initialization(main).

try(G, R) :-
	catch(( G -> true ; R = failed ), E, ( E = error(existence_error(_,_),_) -> R = ok ; R = E )).

calls(Gs) :-
	findall(P, ( between(1, 100, I), atomic_concat(many_, I, P) ), Ps),
	findall(G-R, ( member(P, Ps), G =.. [P,R] ), Gs).

work(Q) :-
	calls(Gs),
	repeat,
	forall(( member(G-R, Gs), try(G, R), R \== ok ), thread_send_message(Q, bad(R))),
	thread_peek_message(Q, stop), !.

join([]).
join([T|Ts]) :- thread_join(T, _), join(Ts).

run :-
	message_queue_create(Q),
	findall(T, ( between(1, 4, _), thread_create(work(Q), T) ), Ts),
	consult('tests/sundry/load_compiled_threads/many'),
	thread_send_message(Q, stop),
	join(Ts),
	(  thread_peek_message(Q, bad(E)) -> writeq(bad(E)) ; write(ok) ), nl,
	message_queue_destroy(Q).

main :-
	(  current_prolog_flag(threads, true) -> run ; write(ok), nl ).
