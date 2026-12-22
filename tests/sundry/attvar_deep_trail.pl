% An attributed variable at each level of deep recursion made it quadratic: each return moved every trail entry left
% above its own. Those far down are blanked where they lie now.

:- initialization(main).
:- use_module(library(freeze)).
:- use_module(library(dif)).

plain(0, []) :- !.
plain(N, [X|Xs]) :- M is N-1, freeze(X, true), plain(M, Xs), X = N.

plain(N) :- plain(N, Xs), Xs = [N|_], last(Xs, 1).

differ(0) :- !.
differ(N) :- M is N-1, dif(X, a), differ(M), X = b.

cleanup(0) :- !.
cleanup(N) :- M is N-1, freeze(X, true), call_cleanup(cleanup(M), true), X = 1.

time(G, N, T) :- statistics(cputime, T0), \+ \+ call(G, N), statistics(cputime, T1), T is T1-T0.

% Ten times as deep takes about ten times as long, not a hundred.
t(G, N) :-
	N10 is N*10, time(G, N, T1), time(G, N10, T2),
	( T2 < 30*T1+0.5 -> R = ok ; R = slow(T1, T2) ), write(G-R), nl.

main :-
	t(plain, 5500),
	t(differ, 2000),
	t(cleanup, 2000).
