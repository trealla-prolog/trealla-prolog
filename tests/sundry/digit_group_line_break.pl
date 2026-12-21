% A digit group's '_' may be followed by layout across lines, and the line read in then left the number's start in
% the old buffer: its text was taken as src-tmpptr bytes, any size (a bus error), and '1_' at the end of the text
% threw a resource error and then a syntax error that got past catch/3.

:- initialization(main).

t(Text) :-
	F = 'digit_group_line_break.tmp',
	open(F, write, W), write(W, Text), close(W),
	open(F, read, S),
	catch((read(S, T), R = T), error(E, _), R = E),
	catch((read(S, T2), R2 = T2), error(E2, _), R2 = E2),
	close(S), delete_file(F),
	writeq(R-R2), nl.

main :-
	t('foo(                    1_\n0).\n'),
	t('x(1_\n000).\n'),
	t('y(1_ % c\n000).\n'),
	t('1_\n'),
	t('1_'),
	t('w(1_\n000.5).\n'),
	t('x(1_ /* c\n').
