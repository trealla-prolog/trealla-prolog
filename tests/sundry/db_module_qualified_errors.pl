% What follows M: in a database call wasn't checked: retractall(user:_) and retractall(user:1) succeeded and
% clause(user:1, B) failed, where without M: each raises an error. As in SWI and Scryer, it is checked the same.

:- initialization(main).

:- dynamic(foo/1).
foo(1).

t(G) :- catch((G -> R = ok ; R = failed), error(E, _), R = E), writeq(R), nl.

main :-
	t(retractall(user:_)),
	t(retractall(user:1)),
	t(clause(user:1, _)),
	t(clause(user:_, _)),
	t(retract(user:_)),
	t(retract(user:1)),
	t(retractall(nomod:1)),
	t(clause(user:foo(X), true)), writeq(X), nl,
	clause(foo(_), true, Ref), t(clause(user:H, B, Ref)), writeq(H-B), nl,
	t(retractall(user:foo(_))),
	t(foo(_)).
