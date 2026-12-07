% A ~* or ~N count past an int raises resource_error(memory), as tab/1 does, or the radix error for ~r and ~R,
% and ~* checks the evaluated count for a negative, where a bigint or large count was cut to a wrong small value and -(1) printed nothing.

:- initialization(main).

main :-
	forall(
		member(F-A, [
			"~*c"-[3, 0'a], "~*c"-[0, 0'a], "~12c"-[0'a], "~*r"-[16, 255], "~*e"-[2, 1.0],
			"~*c"-[-1, 0'a], "~*c"-[-(1), 0'a], "~*c"-[0-2, 0'a], "~*c"-[-(2^100), 0'a],
			"~*c"-[2^100, 0'a], "~*c"-[2^31, 0'a], "~99999999999c"-[0'a], "~*r"-[2^100, 10], "~99999999999R"-[10], "~*e"-[2^40, 1.0]
		]),
		(	catch((format(atom(X), F, A), atom_length(X, L), R = len(L)), error(E, _), R = E),
			atom_chars(FA, F),
			writeq(FA-A-R), nl
		)
	).
