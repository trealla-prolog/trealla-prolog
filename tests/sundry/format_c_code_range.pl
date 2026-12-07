% ~c refuses a code no character has, a bigint included, as char_code/2 does, where it printed nothing.

:- initialization(main).

main :-
	forall(
		member(X, [65, 3*0+66, 0, 0x10FFFF, -1, 0x110000, 2^100, -(2^100), 1.5, a]),
		(	catch((format(atom(A), "~c", [X]), atom_codes(A, Cs), R = codes(Cs)), error(E, _), R = E),
			writeq(X-R), nl
		)
	),
	format(atom(B), "~3c", [0'x]),
	writeq(B), nl.
