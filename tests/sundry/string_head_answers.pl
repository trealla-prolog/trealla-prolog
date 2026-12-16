% A head "ab" matched by a goal [a,X] binds the goal's X, so the next head "ac" may match too: its answer was lost.

:- set_prolog_flag(double_quotes, chars).
:- initialization(main).

f("ab").
f("ac").
k("ab").
k([a,c]).
g2(1, "ab").
g2(1, "ac").
g3(x, y, "ab").
g3(x, y, "ac").
q(s("ab")).
q(s("ac")).
r("ab", 1).
r("ab", 2).
r("ac", 3).
h([a,b]).
h([a,c]).

main :-
	findall(X, f([a,X]), L1), write(f(L1)), nl,
	findall(T, f([a|T]), L2), write(f_tail(L2)), nl,
	( f([a,X3]), X3 == c -> write(f_retry(yes)) ; write(f_retry(no)) ), nl,
	findall(X, k([a,X]), L4), write(k(L4)), nl,
	findall(X, g2(1, [a,X]), L5), write(g2(L5)), nl,
	findall(X, g3(x, y, [a,X]), L6), write(g3(L6)), nl,
	findall(X, q(s([a,X])), L7), write(q(L7)), nl,
	findall(X-N, r([a,X], N), L8), write(r(L8)), nl,
	findall(X, h([a,X]), L9), write(h(L9)), nl,
	findall(X, f([X,c]), L10), write(f_first(L10)), nl,
	assertz(d("ab")), assertz(d("ac")),
	findall(X, d([a,X]), L11), write(d(L11)), nl.
