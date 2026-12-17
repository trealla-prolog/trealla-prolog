% writeq/1 and write_canonical/1 escape the C1 control characters, U+0080 to U+009F, in quoted atoms, strings and
% char lists as \xHH\, as SWI and Scryer do; they were written raw but for U+0085. Each reads back as written.

:- initialization(main).

main :-
	forall(member(C, [0x80, 0x85, 0x9B, 0x9F, 0xA0, 0xA1]),
		(	atom_codes(A, [0'a, C, 0'b]),
			writeq(A), write(' '),
			with_output_to(string(S), writeq(A)), term_to_atom(T, S), (T == A -> write(same) ; write(differs)), nl
		)),
	atom_codes(X, [0x9B]), writeq([X]), nl,
	write_canonical(X), nl,
	format("~q~n", [X]),
	write(X), nl.
