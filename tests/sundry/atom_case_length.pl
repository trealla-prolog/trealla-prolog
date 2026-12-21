% atom_upper/2 and atom_lower/2, and so upcase_atom/2 and downcase_atom/2, made the result as long as the source in
% bytes, which a case mapping need not keep: 'aıb' upper-cased to 'AIB\x0\' and 'Ⱥ' lower-cased to '±'.
% Windows leaves ı as it is, so for it only the length and the lack of a NUL are shown.

:- initialization(main).

t(G, X) :- call(G, X, Y), atom_codes(Y, Cs), writeq(Y-Cs), nl.

len(G, X) :- call(G, X, Y), atom_codes(Y, Cs), length(Cs, N), (memberchk(0, Cs) -> Z = nul ; Z = no_nul), writeq(X-N-Z), nl.

main :-
	len(atom_upper, 'aıb'),
	t(atom_lower, 'Ⱥ'),
	t(atom_lower, 'ȺȺȺ'),
	t(atom_upper, 'ɐɐ'),
	len(upcase_atom, 'aıb'),
	t(downcase_atom, 'Ⱥx'),
	t(atom_upper, abc),
	t(atom_lower, 'ÀÉ').
