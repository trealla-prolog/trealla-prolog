% sub_string/5, string_upper/2 and string_lower/2 take [] as the empty string, where they read the text "[]", and an
% empty Sub of a string is [] too, not ''; sub_atom/5 still takes [] as the atom '[]'. A case-mapped string is as long as the mapped text, not the source:
% its length shows a stray byte. Not the codes, as Windows' C library maps neither of these and macOS's and glibc's do.

:- initialization(main).

t(Name, T, G) :- findall(T, catch(G, E, (print_message(error, E), fail)), Ts), writeq(Name-Ts), nl.

main :-
	t(sub_string_empty, B/L/A/S, sub_string("", B, L, A, S)),
	t(sub_string_find_empty, B/L/A, sub_string("abc", B, L, A, "")),
	t(sub_string_empty_in_empty, B/L/A, sub_string("", B, L, A, "")),
	t(sub_string_fixed, S, sub_string("", 0, 0, 0, S)),
	t(sub_string_text, B, sub_string("a[]b", B, _, _, "[]")),
	t(sub_atom_nil_is_an_atom, B/L/A, sub_atom([], B, L, A, '[]')),
	t(string_upper_empty, X, string_upper("", X)),
	t(string_lower_empty, X, string_lower("", X)),
	t(string_upper_check, yes, string_upper("", "")),
	t(string_upper, X, string_upper("aBc", X)),
	atom_codes(Dotless, [0x131]), t(upper_shrinks, N, (string_upper(Dotless, U), string_length(U, N))),
	atom_codes(Sharp, [0x1E9E]), t(lower_shrinks, N, (string_lower(Sharp, W), string_length(W, N))),
	atom_codes(Nul, [97,0,98]), t(upper_nul, Cs, (string_upper(Nul, V), string_codes(V, Cs))),
	halt.
