% A ~r or ~R radix outside 2..36 is named as domain_error(radix, N), as SWI and GNU do, where the format was named.

t(N, F, A) :- write(N), write(': '), catch((format(atom(R), F, A), writeq(R)), error(E, _), writeq(E)), nl.

:- initialization((
	t(r37, "~37r", [5]),
	t(upper37, "~37R", [5]),
	t(r1, "~1r", [5]),
	t(r0, "~0r", [5]),
	t(in_text, "ab~37rcd", [5]),
	t(star37, "~*r", [37, 5]),
	t(star1, "~*r", [1, 5]),
	t(star_expr, "~*r", [6*6+1, 5]),
	t(star_big, "~*R", [2^70, 5]),
	t(past_int, "~99999999999r", [5]),
	t(past_64_bits, "~99999999999999999999r", [5]),
	t(r2, "~2r", [5]),
	t(r36, "~36R", [35]),
	t(default, "~r", [8])
)).
