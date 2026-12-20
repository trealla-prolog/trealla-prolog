% Once a big escaping term filled a global heap page sized to it, each later escape in a failure loop took a new page
% twice that size and backtracking freed it: zeroing it made every pass cost the big term's size (18 s here, now 0.06).

:- initialization(main).

big(N, X) :- numlist(1, N, L), X = L.
small(X) :- length(L, 3), X = L.

loop(K) :- between(1, K, _), small(_), fail.
loop(_).

main :-
	big(200000, Big),
	statistics(cputime, T0),
	loop(100000),
	statistics(cputime, T1),
	T is T1 - T0,
	length(Big, Len),
	( T < 5 -> write(ok(Len)) ; write(slow(T)) ), nl.
