% A prefix operator's operand is written the same whether given directly or through a variable,
% with no space before [], a list, {}, a {} term or !, and a space still before a symbol-char atom.

t(G, T) :- write(G), write(': '), writeq(T), nl.

:- initialization((
	forall(member(G, [nil, list, curly, braces, cut]), (
		( G = nil -> A = [] ; G = list -> A = [a] ; G = curly -> A = {} ; G = braces -> A = {a} ; A = ! ),
		T1 =.. [-, A], t(G, T1)
	)),
	t(direct, [- [], - [a], - {}, - {a}, - !, \+ [], \+ !, - - [], f(- [])]),
	X = '_Z', t(quoted_var, -X),
	Y = abcdefghijkl, t(long_var, -Y),
	t(symbol, [- @@, - '$$', - (-), - (1)]),
	Z = @@, t(symbol_var, -Z)
)).
