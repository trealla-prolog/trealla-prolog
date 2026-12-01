% Atoms and strings holding a NUL, which C string functions end at: searching, joining, splitting and building
% text keep it, as SWI does. Results print as code lists, so the NULs show and the output matches SWI's.

:- initialization(main).

codes(X, X) :- integer(X), !.
codes(parts(Xs), Css) :- !, maplist(codes, Xs, Css).
codes(X, []) :- X == [], !.
codes(X, Cs) :- atom(X), !, atom_codes(X, Cs).
codes(X, Cs) :- string_codes(X, Cs).

t(Label, Out, Goal) :-
	findall(Cs, (catch(Goal, E, (print_message(error, E), fail)), maplist(codes, Out, Cs)), L),
	write(Label), write(': '), write(L), nl.

main :-
	A = 'a\x0\b\x0\\x0\c',
	t(sub_atom_nul, [B], sub_atom(A, B, _, _, '\x0\')),
	t(sub_atom_nul_absent, [B], sub_atom(abc, B, _, _, '\x0\')),
	t(sub_atom_b_nul, [B], sub_atom(A, B, _, _, 'b\x0\')),
	t(sub_atom_nul_alone, [B, L, Af], sub_atom('\x0\', B, L, Af, '\x0\')),
	t(sub_atom_enum, [B, S], sub_atom('x\x0\y', B, 1, _, S)),
	t(sub_atom_fixed, [S], sub_atom(A, 1, 1, _, S)),
	t(sub_string_nul, [B], sub_string("a\x0\b", B, _, _, "\x0\")),
	t(alc_split, [P1, P2, P3, P4], atomic_list_concat([P1, P2, P3, P4], '\x0\', A)),
	t(alc_join, [J], atomic_list_concat([a, b, '', c], '\x0\', J)),
	t(alc_join_element, [J], atomic_list_concat(['x\x0\', y], '-', J)),
	t(alc2, [J], atomic_list_concat(['a\x0\', 'b\x0\'], J)),
	t(atom_concat_build, [X], atom_concat('a\x0\', b, X)),
	t(atom_concat_splits, [X, Y], atom_concat(X, Y, 'x\x0\')),
	t(atom_concat_prefix, [Y], atom_concat('x\x0\', Y, 'x\x0\y')),
	t(atom_concat_suffix, [X], atom_concat(X, '\x0\', 'x\x0\')),
	t(atom_chars_build, [X], atom_chars(X, [a, '\x0\', b])),
	t(atom_string, [S], atom_string('a\x0\b', S)),
	t(string_concat, [S], string_concat("a\x0\", "b", S)),
	t(string_concat_empty, [S], string_concat("", "b", S)),
	t(split_string_sep, [parts(S)], split_string("a\x0\b", "\x0\", "", S)),
	t(split_string_pad, [parts(S)], split_string("\x0\a\x0\", "", "\x0\", S)),
	t(format_w_a, [X], format(atom(X), "~w|~a", ['a\x0\b', 'c\x0\'])),
	t(format_leading_nul, [S], format(string(S), "~a", ['\x0\x'])),
	halt.
