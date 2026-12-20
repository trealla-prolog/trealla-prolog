% ! is a solo character, so as an operator's left operand it takes no space, as [] and {} don't: !/2, not ! / 2.

t(N, T) :- write(N), write(': '), writeq(T), nl.

:- initialization((
	t(slash, !/2),
	t(minus, !-a),
	t(eq, ! = a),
	t(is, ! is a),
	t(conj, (!, a)),
	t(bar, [!|a]),
	t(nil_brace, [[]/2, {}/2]),
	X = !, t(var, X/2),
	sub_atom('!abc', 0, 1, _, Y), t(slice, Y/2),
	catch(call(call, !, a), error(E, _), true), t(culprit, E)
)).
