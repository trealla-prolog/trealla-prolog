% atomic_list_concat/2,3, atomic_concat/3 and concat_atom/2,3 joined a double-quoted string as the list it
% also is, 'a[s]' for [a,"s"]; now as its text, as SWI does and as splitting on one already did.

:- initialization(main).

t(G, X) :- catch((G -> R = X ; R = no), error(E, _), R = E), writeq(R), nl.

main :-
	t(atomic_list_concat([a, "st", 1, 2.5], X1), X1),
	t(atomic_list_concat(["ab"], X2), X2),
	t(atomic_list_concat([a, b], "--", X3), X3),
	t(atomic_list_concat(L4, "-", 'a-b'), L4),
	t(atomic_list_concat([a, [b, c]], X5), X5),	% [b,c] == "bc"
	t(atomic_list_concat([a, [b, cd]], X11), X11),
	t(atomic_list_concat([a, -1, f], X6), X6),
	t(atomic_concat(a, "s", X7), X7),
	t(atomic_concat("ab", "cd", X8), X8),
	t(concat_atom([a, "b"], X9), X9),
	t(concat_atom([a, b], "+", X10), X10).
