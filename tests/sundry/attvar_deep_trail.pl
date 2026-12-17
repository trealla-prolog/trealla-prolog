% An attributed variable at each level of deep recursion made it quadratic: each return moved every trail entry left
% above its own. Those far down are blanked where they lie now.

:- initialization(main).
:- use_module(library(freeze)).
:- use_module(library(dif)).

plain(0, []) :- !.
plain(N, [X|Xs]) :- M is N-1, freeze(X, true), plain(M, Xs), X = N.

differ(0) :- !.
differ(N) :- M is N-1, dif(X, a), differ(M), X = b.

cleanup(0) :- !.
cleanup(N) :- M is N-1, freeze(X, true), call_cleanup(cleanup(M), true), X = 1.

t(Name, G) :- ( \+ \+ call(G) -> R = ok ; R = failed ), write(Name-R), nl.

main :-
	t(plain, (plain(220000, Xs), Xs = [220000|_], last(Xs, 1))),
	t(dif, differ(40000)),
	t(call_cleanup, cleanup(20000)).
