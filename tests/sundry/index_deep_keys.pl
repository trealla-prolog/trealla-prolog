% A key nested some 45,000 deep overflowed the C stack when an index was searched for it. It is looked up in a thread where
% there are any, as make can give the main one a far bigger stack.

:- dynamic(p/2).

:- initialization(main).

% Deep in the first argument, in the last, in a list's head, and in both of a list and a compound.

deep(_, 0, X, X) :- !.
deep(K, N, X, Y) :- N1 is N-1, wrap(K, X, X1), deep(K, N1, X1, Y).

wrap(left, X, X+1).
wrap(right, X, s(X)).
wrap(head, X, [X]).
wrap(mixed, X, [a|f(b,X)]).
wrap(both, X, f([X],b)).

deep(K) :-
	retractall(p(_, _)), forall(between(1, 60, I), assertz(p(s(I), I))),
	deep(K, 60000, X, D), forall(member(X, [x,y]), assertz(p(D, X))),
	findall(V, (X = y, p(D, V)), Vs), findall(V, p(D, V), Ws), write(K-Vs-Ws), nl.

deep :- forall(member(K, [left,right,head,mixed,both]), deep(K)).

main :- ( current_prolog_flag(threads, true) -> thread_create(deep, T), thread_join(T, _) ; deep ).
