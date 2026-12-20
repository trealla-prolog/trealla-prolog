% between/3 on backtracking past 2^63-1, hex_chars/2 and octal_chars/2 made bignum cells with no cell count, so
% findall/3 copied them wrongly: only the first value came back, and ASan saw a heap overflow in the copy.

:- initialization(main).

main :-
	findall(X, between(9223372036854775806, 9223372036854775808, X), L1), writeq(L1), nl,
	findall(X, between(9223372036854775808, 9223372036854775810, X), L2), writeq(L2), nl,
	findall(X, between(-9223372036854775810, -9223372036854775808, X), L3), writeq(L3), nl,
	findall(X, (member(H, [ffffffffffffffffff, '10', '8000000000000000']), hex_chars(X, H)), L4), writeq(L4), nl,
	findall(X, (member(O, ['7777777777777777777777', '17']), octal_chars(X, O)), L5), writeq(L5), nl,
	findall(f(X), between(9223372036854775807, 9223372036854775809, X), L6), msort(L6, L7), writeq(L7), nl,
	between(9223372036854775807, 9223372036854775809, Y), Y > 9223372036854775808, copy_term(t(Y), T), writeq(T), nl.
