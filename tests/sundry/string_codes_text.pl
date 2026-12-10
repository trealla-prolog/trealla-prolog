% string_codes/2 takes [] as the empty string, whose codes are none, and an atom as its text, as SWI does. Going
% the other way an empty list gives "", which is [], not '', and a number is still refused, as string_length/2 is.

:- initialization(main).

t(Name, G) :- ( catch(G, E, true) -> ( var(E) -> R = G ; R = E ) ; R = failed ), writeq(Name-R), nl.

main :-
	t(nil, string_codes([], _)),
	t(empty_string, string_codes("", _)),
	t(empty_atom, string_codes('', _)),
	t(atom, string_codes(abc, _)),
	t(made_atom, (atom_concat(ab, cd, A), string_codes(A, _))),
	t(string, string_codes("ab", _)),
	t(check_nil, string_codes([], [])),
	t(check_nil_wrong, string_codes([], [91,93])),
	t(check_atom, string_codes(abc, [97,98,99])),
	t(reverse_empty, string_codes(_, [])),
	t(reverse, string_codes(_, [104,105])),
	t(number, string_codes(42, _)),
	t(compound, string_codes(f(x), _)),
	t(unbound, string_codes(_, _)),
	halt.
