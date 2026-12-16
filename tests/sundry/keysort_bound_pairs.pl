% keysort/2 checked only the first element of a bound Sorted, and not its arity: as ISO and GNU, any element that
% is neither a variable nor a -/2 pair raises type_error(pair, E).

t(Name, G) :-
	catch((G -> R = yes ; R = no), E, (E = error(F, _) -> R = caught(F) ; R = caught(E))),
	write(Name-R), nl.
main :-
	t(first, keysort([a-1], [x])),
	t(second, keysort([a-1, b-2], [a-1, x])),
	t(second_var, keysort([a-1, b-2], [_, x])),
	t(partial, keysort([a-1, b-2], [a-1, x|_])),
	t(arity1, keysort([a-1], [-(a)])),
	t(arity3, keysort([a-1], [-(a,b,c)])),
	t(atom_minus, keysort([a-1], [-])),
	t(ok_vars, keysort([b-1, a-2], [X, Y])), write(X/Y), nl,
	t(ok_mismatch, keysort([b-1, a-2], [b-1, a-2])),
	t(longer, keysort([a-1], [a-1, x])),
	t(shorter, keysort([a-1, b-2], [x])),
	t(nil_in, keysort([], [x])),
	t(not_list, keysort([a-1], foo)),
	t(in_bad, keysort([a-1, x], _)),
	t(in_var, keysort([a-1, _], _)).

:- initialization(main).
