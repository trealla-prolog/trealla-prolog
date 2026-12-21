% A double-quoted string's chars were printed escaped even where no quotes were wanted: write("a\nb") wrote [a,\n,b]
% with a backslash, and writeq("a\\b") wrote [a,\\,b], which reads back as an atom of two. As in Scryer, a char
% prints as its atom does.

:- initialization(main).

main :-
	write("a\nb"), nl,
	writeq("a\\b"), nl,
	write("a\\b"), nl,
	writeq("a'b"), nl,
	writeq("a\tb"), nl,
	writeq("a\nb"), nl,
	print("a b"), nl,
	writeq("ab"), nl,
	writeq("a\\b"), write(' '), writeq([a,'\\',b]), nl.
