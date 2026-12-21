% format/2 read the character after a '~' from the cell past the list's end: a '~' ending a code list named '[' as
% an unknown directive, and before a string tail, as in [0'~|"w"], the cell's raw contents.

:- initialization(main).

t(G) :- catch((G, nl), error(E, _), (writeq(E), nl)).

main :-
	t(format([0'~], [])),
	t(format([0'a, 0'~], [])),
	t(format("~", [])),
	t(format(atom(_), [0'~], [])),
	t(format([0'~|"w"], [x])),
	t(format([0'a, 0'b|"c~w"], [x])),
	t(format([0'~, 0'w], [y])).
