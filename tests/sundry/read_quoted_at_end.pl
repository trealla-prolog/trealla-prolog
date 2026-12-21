% A quoted atom closed at the very end of the text was an unterminated quoted atom, and the quote was not passed over:
% every later read found it again and the stream never reached its end. Now it is incomplete, as an unquoted name is.

:- initialization(main).

t(Text) :-
	F = 'read_quoted_at_end.tmp',
	open(F, write, W), write(W, Text), close(W),
	open(F, read, S),
	catch((read(S, T), R = T), error(E, _), R = E),
	catch((read(S, T2), R2 = T2), error(E2, _), R2 = E2),
	close(S), delete_file(F),
	writeq(R-R2), nl.

main :-
	t('\'hello\''),
	t('"ab"'),
	t('hello'),
	t('\'hello\'.').
