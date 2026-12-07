% A \u or \U escape takes exactly its 4 or 8 digits, leading zeros included, where zeros filling them all
% let it run on into a following hex digit and refused "\u00000" and "\u0000A", which SWI reads as [0,48] and [0,65].

:- initialization(main).

main :-
	forall(
		member(Name-Text, [
			u_plain-"\"\\u0041\"", u_zero-"\"\\u0000\"", u_zero_digit-"\"\\u00000\"", u_zero_hex-"\"\\u0000A\"",
			u_zero_two-"\"\\u000041\"", u_digit_after-"\"\\u00410\"", u_short-"\"\\u041\"",
			big_u_zero-"\"\\U00000000\"", big_u_zero_hex-"\"\\U00000000A\"", big_u_max-"\"\\U0010FFFF0\""
		]),
		(	atom_chars(A, Text),
			catch((term_to_atom(T, A), codes(T, Cs), R = Cs), error(E, _), (E = syntax_error(_) -> R = refused ; R = E)),
			writeq(Name-R), nl
		)
	).

codes([], []).
codes([X|Xs], [C|Cs]) :- ( integer(X) -> C = X ; char_code(X, C) ), codes(Xs, Cs).
