% Run time, an import list's atoms are text, not interned: use_module(library(lists), [append/3 as app/3]) read the
% name's val_off and imported dummy/3, so app/3 was unknown. use_module(1, []) read a number's text as a file name.

:- initialization(main).

t(G) :- catch((G -> R = ok ; R = failed), error(E, _), R = E), writeq(R), nl.

main :-
	t(use_module(library(lists), [append/3 as app/3])),
	t((app([1], [2], X1), writeq(X1), nl)),
	atom_concat(app, end, N), atom_concat(ap, p2, A2),
	t(use_module(library(lists), [N/3 as A2/3])),
	t((app2([3], [4], X2), writeq(X2), nl)),
	atom_concat(ap, p3, A3),
	t(use_module(library(lists), [append/3 as A3])),
	t((app3([5], [6], X3), writeq(X3), nl)),
	atom_concat(last, '', L),
	t(use_module(library(lists), [L/2])),
	t((last([7, 8], X4), writeq(X4), nl)),
	(current_predicate(dummy/_) -> writeln(dummy) ; writeln(no_dummy)),
	t(use_module(1, [])).
