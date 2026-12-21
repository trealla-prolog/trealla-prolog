% hex_chars/2 and octal_chars/2 are "as number_chars, but in hex/octal": a negative integer printed as its 64-bit
% two's complement (-31 as ffffffffffffffe1), which did not read back as -31. Bigints and reading had a sign already.

:- initialization(main).

t(G) :- (catch(G, E, (print_message(error, E), fail)) -> writeq(G) ; writeq(failed(G))), nl.

main :-
	t(hex_chars(-31, _)),
	t(octal_chars(-8, _)),
	t(hex_chars(255, _)),
	t(hex_chars(-9223372036854775808, _)),
	t(octal_chars(-9223372036854775808, _)),
	t(hex_chars(_, "-1f")),
	t(octal_chars(_, "-17")),
	t(hex_chars(_, "-8000000000000000")),
	t(hex_chars(_, "ff")),
	X is -(2^70), hex_chars(X, S), hex_chars(Y, S), writeq(S-Y), nl,
	t(hex_chars(-31, "-1f")),
	t(hex_chars(-31, "ffffffffffffffe1")).
