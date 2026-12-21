% assertz/2 and asserta/2 took a number for a head and stored the clause under dummy/0, and every assert took a
% string head under (:-), so assertz(("abc" :- true)) defined abc/0. Both are type_error(callable, Head).

:- initialization(main).

t(G) :- catch((G, R = ok), error(E, _), R = E), writeq(R), nl.

main :-
	t(assertz(1, _)),
	t(asserta(1.1, _)),
	X is 2^100, t(assertz(X, _)),
	t(assertz((1 :- true), _)),
	t(assertz(("abc" :- true))),
	t(asserta(("abc" :- true))),
	t(assertz(("abc" :- true), _)),
	t(asserta(("abc" :- true), _)),
	(catch(abc, _, fail) -> writeln(abc_defined) ; writeln(no_abc)),
	t(assertz(f(1), _)),
	t(asserta((g :- true), _)),
	t(assertz(m:h, _)),
	t(assertz("abc")).
