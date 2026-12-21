% eat_space() gave NULL when the text ended inside a /* comment, and callers used it: after a closing quote's look
% for '||' and before a '(' or ','. Each crashed; now each is a syntax error (a digit group's: digit_group_line_break.pl).

:- initialization(main).

t(Text) :-
	F = 'read_open_comment_at_end.tmp',
	open(F, write, W), write(W, Text), close(W),
	open(F, read, S),
	catch((read(S, T), R = T), error(E, _), R = E),
	close(S), delete_file(F),
	writeq(R), nl.

main :-
	t('x("abc" /* c\n'),
	t('[a, /* c\n'),
	t('f( /* c\n').
