% A cyclic term keeps its cycles when it is sent to a task or an engine, as a message, a goal, a template or a value held
% at a fork, as in SWI for engines. They were cut, a new variable left at each, and the receiver had a different term.

:- use_module(library(atts)).
:- attribute held/1.
:- initialization(main).

t(Name, X, Y) :-
	( cyclic_term(Y), \+ \+ (X = Y, X == Y) -> R = same ; R = different ),
	write(Name-R), nl.

say(Name, X, Y) :- t(Name, X, Y).

main :- crossings, forks, cyclic_goals, copies, growth.

crossings :-
	X = f(X, A, g(A), "a string too long to be held in a cell"),
	task_self(M),
	task_send(M, X), task_recv(Y1), t(task_message, X, Y1),
	task_send(M, a-X), task_recv(a-Y2, [timeout(1)]), t(inside, X, Y2),
	task_call(say, task_goal, X, X), task_wait,
	task_call((true, say(task_conjunction, X, X))), task_wait,
	engine_create(X, true, E1), engine_next(E1, Y3), t(engine_template, X, Y3), engine_destroy(E1),
	engine_create(Z, (true, Z = X), E2), engine_next(E2, Y4), t(engine_goal, X, Y4), engine_destroy(E2),
	engine_create(_, engine_yield(X), E3), engine_next(E3, Y5), t(engine_yield, X, Y5), engine_destroy(E3),
	engine_create(P, engine_fetch(P), E4), engine_post(E4, X), engine_next(E4, Y6), t(engine_post, X, Y6), engine_destroy(E4),
	engine_create(I-X, member(I, [1,2]), E5), engine_next(E5, 1-_), engine_next(E5, 2-Y7), t(engine_again, X, Y7), engine_destroy(E5).

forks :-
	X = f(X, V), ( forked(X, V) ; true ), task_wait.

forked(X, V) :-
	L = [b|L], task_fork, t(fork, X, X), t(fork_list, L, L), V = 1, ( X = f(f(_, W), _), W == 1 -> true ; write(unshared), nl ).

% A goal with no end is an error where it runs

cyclic_goals :-
	X = (true, X),
	engine_create(x, X, E), catch(engine_next(E, _), error(Err, _), (write(engine-Err), nl)),
	task_call(caught, X), task_wait.

caught(G) :- catch(G, error(Err, _), (write(task-Err), nl)).

copies :-
	X = f(X), L = [a|L],
	findnsols(1, X, true, [Y1]), t(findnsols, X, Y1),
	copy_term(L, [H|Y2]), t(copy_partial, L, Y2), write(H), nl,
	put_atts(V, held(X)), duplicate_term(V, V1), get_atts(V1, held(Y3)), t(attr, X, Y3),
	copy_term(V, _, [_:G]), arg(2, G, held(Y4)), t(attr_goals, X, Y4).

% Each copy of a copy was larger than the last, to gigabytes in twenty; and copying these visited each path through one

growth :-
	A = f(X, A), X = g(X, A),
	again(200, copy, X, Y1), t(copy, X, Y1),
	again(200, all, X, Y2), t(findall, X, Y2),
	again(200, caught, X, Y3), t(throw, X, Y3),
	length(Ns, 12), linked(Ns, Ns), Ns = [N|_],
	copy_term(N, Y4), t(copy_dense, N, Y4),
	findall(N, true, [Y5]), t(findall_dense, N, Y5),
	task_self(M), task_send(M, N), task_recv(Y6), t(message_dense, N, Y6).

again(0, _, X, X) :- !.
again(N, How, X, Y) :- once_more(How, X, Z), N1 is N-1, again(N1, How, Z, Y).

once_more(copy, X, Y) :- copy_term(X, Y).
once_more(all, X, Y) :- findall(X, true, [Y]).
once_more(caught, X, Y) :- catch(throw(X), Y, true).

linked([], _).
linked([X|Xs], Ns) :- X =.. [f|Ns], linked(Xs, Ns).
