% retract((H :- B)) found no fact when H was a variable for its head, B being true, or B one for true.

:- initialization(main).
:- dynamic(foo/1).
:- dynamic(m1:foo/1).

all(G, X) :- findall(X, G, L), numbervars(L, 0, _), print(L), nl.

set :-
	retractall(foo(_)), retractall(m1:foo(_)),
	assertz(foo(1)), assertz((foo(X) :- X = 2)), assertz(foo(3)), assertz(m1:foo(4)), assertz(m1:foo(5)).

main :-
	set, H1 = foo(_), all(retract((H1 :- true)), H1),
	set, H2 = foo(3), all(retract((H2 :- true)), H2),
	set, H3 = m1:foo(_), all(retract((H3 :- true)), H3),
	set, H5 = foo(_), all(retract((m1:H5 :- true)), H5),
	set, H6 = foo(_), T = true, all(retract((H6 :- T)), H6),
	set, H4 = foo(_), all(retract((H4 :- _)), H4),
	set, H7 = foo(_), ( retract((H7 :- true)), H7 = foo(3) -> true ; writeq(none) ), all(foo(Y), Y),
	set, H8 = _, catch(retract((H8 :- true)), error(E, _), ( writeq(E), nl )).
