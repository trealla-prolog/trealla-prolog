% An unknown format directive is named itself, before any argument is taken for it, not the argument after it.

t(N, F, A) :- write(N), write(': '), catch((format(atom(R), F, A), writeq(R)), error(E, _), writeq(E)), nl.

:- initialization((
	t(with_arg, "~z", [a]),
	t(no_arg, "~z", []),
	t(colon, "~:d", [1]),
	t(non_ascii, "~é", [1]),
	t(codes, [0'~, 0'z], [x]),
	t(after_text, "ab~zcd", [x]),
	t(trailing, "ab~", []),
	t(known, "~a~w~i~d~c~8|~t~w~+", [x, y, skip, 12, 0'c, r])
)).
