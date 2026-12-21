% A double-quoted string against a compound of arity 2 that isn't a list was ordered by the string's text as if it
% were the functor: "ab" came after a(a,b), though [a,b], the same term, comes before it, as '.' sorts before a.

:- initialization(main).

c(X, Y) :- compare(O1, X, Y), compare(O2, Y, X), writeq(O1/O2), nl.

main :-
	c("ab", a(a,b)),
	c([a,b], a(a,b)),
	c("ab", '-'(a,b)),
	c([a,b], '-'(a,b)),
	c("ab", g(z)),
	c("ab", f(a,b,c)),
	c("ab", '.'(a,z)),
	msort([a(a,b), "ab", '-'(a,b)], S), writeq(S), nl.
