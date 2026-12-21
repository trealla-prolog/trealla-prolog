% must_be/2 and can_be/2 named the bad element of a packed string by a cell in first_bad_char()'s own frame, gone by
% the time the error was made: the culprit came out as garbage.

:- initialization(main).

t(G) :- catch((G, R = true), error(E, _), R = E), writeq(R), nl.

main :-
	t(must_be(octet_chars, "aāb")),
	t(can_be(octet_chars, "aāb")),
	t(must_be(chars, "abc")),
	t(must_be(octet_chars, [a, 'ā', b])).
