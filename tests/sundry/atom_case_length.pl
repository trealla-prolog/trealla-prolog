% atom_upper/2 and atom_lower/2, and so upcase_atom/2 and downcase_atom/2, made the result as long as the source in
% bytes, which a case mapping need not keep: 'aıb' upper-cased to 'AIB\x0\' and 'Ⱥ' lower-cased to '±'.

:- initialization(main).

t(G, X) :- call(G, X, Y), atom_codes(Y, Cs), writeq(Y-Cs), nl.

main :-
	t(atom_upper, 'aıb'),
	t(atom_lower, 'Ⱥ'),
	t(atom_lower, 'ȺȺȺ'),
	t(atom_upper, 'ɐɐ'),
	t(upcase_atom, 'aıb'),
	t(downcase_atom, 'Ⱥx'),
	t(atom_upper, abc),
	t(atom_lower, 'ÀÉ').
