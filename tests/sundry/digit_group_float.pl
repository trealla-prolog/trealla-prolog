% A float's integer part may have digit groups, as in SWI: 12_345.678 is 12345.678. strtod() started again from the
% number's text and stopped at the first '_', so the rest was read as a variable: a syntax error.

:- initialization(main).

t(Text) :-
	F = 'digit_group_float.tmp',
	open(F, write, W), write(W, Text), close(W),
	open(F, read, S),
	catch((read(S, T), R = T), error(E, _), R = E),
	close(S), delete_file(F),
	writeq(R), nl.

main :-
	t('v(1_000.5).\n'),
	t('v(12_345.678).\n'),
	t('v(1_000_000.0).\n'),
	t('v(1_000.5e3).\n'),
	t('v(-1_000.5).\n'),
	t('v(1_ /* c */ 000.25).\n'),
	t('w(1_\n000.5).\n'),
	t('v(1.000_5).\n'),
	atom_number('1_000.5', N), writeq(N), nl.
