% number_codes/2 gave syntax_error(integer) when the first element was not a code (a char, say) where ISO, Scryer
% and GNU name it in a type_error; a NUL code cut the text short, and alone returned the last number parsed.

:- initialization(main).

t(G) :- catch((G -> R = yes(G) ; R = no), error(E, _), R = E), writeq(R), nl.

main :-
	t(number_codes(_, [' ', '1'])),
	t(number_codes(_, ['1'])),
	t(number_codes(_, [a, 0'1])),
	t(number_codes(_, [a|_])),
	t(number_codes(_, [0'1, a])),
	t(number_codes(_, [0'1|_])),
	t(number_codes(_, [0'1, -1])),
	t(number_codes(N1, [0' , 0'1])), writeq(N1), nl,
	t(number_codes(_, [0'1, 0])),
	t(number_codes(_, [0, 0'1])),
	number_codes(N2, [0'9,0'9,0'9,0'9,0'9,0'9,0'9,0'9,0'9,0'9,0'9,0'9,0'9,0'9,0'9,0'9,0'9,0'9,0'9,0'9]), writeq(N2), nl,
	t(number_codes(_, [0])),
	t(atom_number('\x0\', _)),
	t(atom_number('1\x0\', _)),
	length(Cs, 300), maplist(=('1'), Cs), append(Cs, ['\x0\'], Cs0),
	t(number_chars(_, Cs0)).
