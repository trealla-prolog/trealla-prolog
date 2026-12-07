% ~t refuses a fill code no character has, a bigint included, as ~c does, where it dropped the fill.

:- initialization(main).

main :-
	forall(
		member(F-A, [
			"~48t~a~5|"-[x], "~*t~a~5|"-[0'0, x], "~1114111t~a~3|"-[x], "~`*t~a~3|"-[x], "~t~a~3|"-[x], "~0t~a~3|"-[x],
			"~1114112t~a~3|"-[x], "~*t~a~3|"-[0x110000, x], "~*t~a~3|"-[2^31-1, x], "~*t~a~3|"-[2^100, x], "~99999999999t~a~3|"-[x]
		]),
		(	catch((format(atom(X), F, A), atom_codes(X, Cs), R = codes(Cs)), error(E, _), R = E),
			atom_chars(FA, F),
			writeq(FA-A-R), nl
		)
	).
