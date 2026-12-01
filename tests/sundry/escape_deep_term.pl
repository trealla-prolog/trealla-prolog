% A term nested deeper than the C stack allows, bound into an older variable, crashed being copied to the global heap.

:- initialization(main).

right(0, T, T) :- !.
right(N, A, T) :- N1 is N-1, right(N1, f(A), T).

left(0, T, T) :- !.
left(N, A, T) :- N1 is N-1, left(N1, g(A, N), T).

copied(G, C) :- call(G, T), copy_term(T, C).

depth(T, N) :- depth(T, 0, N).
depth(T, N0, N) :- ( compound(T) -> arg(1, T, A), N1 is N0+1, depth(A, N1, N) ; N = N0 ).

main :-
	\+ \+ ( copied(right(1000000, a), R), depth(R, DR), write(right(DR)), nl ),
	\+ \+ ( copied(left(1000000, x), L), depth(L, DL), arg(2, L, Last), write(left(DL, Last)), nl ).
