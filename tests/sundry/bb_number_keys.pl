% A bare key that wasn't an atom was formatted as (int)get_smallint(Key): 4294967296 and 0 were one key, -1 and
% 4294967295 another, a float's key came from its bits (1.5 and 2.5 shared one), and a bigint read nothing.

:- initialization(main).

main :-
	bb_put(4294967296, big), bb_put(0, zero), bb_get(4294967296, A), writeq(A), nl,
	bb_put(-1, neg), bb_put(4294967295, pos), bb_get(-1, B), writeq(B), nl,
	bb_put(1.5, a), bb_put(2.5, b), bb_get(1.5, C), bb_get(2.5, D), writeq(C/D), nl,
	X is 2^100, Y is 2^101, bb_put(X, x), bb_put(Y, y), bb_get(X, E), bb_get(Y, F), writeq(E/F), nl,
	bb_put(user:7, seven), bb_get(7, G), writeq(G), nl,
	bb_b_put(9223372036854775807, max), bb_get(9223372036854775807, H), writeq(H), nl,
	(bb_get(-9223372036854775807, _) -> writeln(found) ; writeln(none)).
