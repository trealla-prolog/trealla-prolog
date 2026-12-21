% A one-character string "a" is the list [a], yet it was taken as the char a: atom_chars(A, ["a"]) gave a,
% number_chars(N, ["1"]) gave 1 and char_code("a", C) gave 97. As in Scryer it is type_error(character, [a]).

:- initialization(main).

t(G) :- catch((G -> R = ok ; R = failed), error(E, _), R = E), writeq(R), nl.

main :-
	t(atom_chars(_, ["a"])),
	t(atom_chars(_, [a, "b"])),
	t(atom_chars(ab, [a, "b"])),
	t(number_chars(_, ["1"])),
	t(number_chars(_, ['1', "2"])),
	t(char_code("a", _)),
	t(put_char("a")),
	t((atom_chars(A, [a, b]), A == ab)),
	t((number_chars(N, ['1', '2']), N == 12)),
	t((char_code(C, 0'z), C == z)),
	t((atom_chars(abc, L), L = [H|_], char_code(H, 0'a))).
