% A module-qualified clause whose head or body, its M: prefixes stripped, is unbound or not callable is a type or
% instantiation error, as SWI and Scryer have it, not a permission error or a clause stored as given.

:- initialization(main).

e(G) :- catch(G, error(E, _), true), ( var(E) -> write(no_error) ; writeq(E) ), nl.

main :-
	e(assertz(m:3)),
	e(asserta(m:3)),
	e(assertz(m:3, _)),
	e(asserta((m:3 :- true), _)),
	e(assertz((m:3 :- true))),
	e(assertz(m:_)),
	e(assertz((m:_ :- true))),
	e(assertz(m:n:3)),
	e(assertz(m:(foo :- 3))),
	e(asserta(m:(foo :- 3), _)),
	e(assertz(m:(3 :- true))),
	e(assertz(m:(m:3 :- true))),
	e(assertz(m:(foo :- (a, 3)))),
	e(assertz(m:(foo :- bar))),
	e(assertz(m:(baz :- _))),
	e(assertz((m:qux :- true))),
	m:clause(foo, B1), writeq(B1), nl,
	m:clause(qux, B2), writeq(B2), nl.
