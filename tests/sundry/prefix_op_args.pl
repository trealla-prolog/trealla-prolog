% A comma between arguments or elements kept the parser's note that a prefix operator had come just before, so an
% operator after it was read as that one's operand: f(-, :-) was a "parens needed" syntax error, though writeq/1
% writes f(-,(:-)) so. As in SWI.

:- initialization(main).

t(A) :- catch((term_to_atom(T, A), writeq(T)), error(E, _), writeq(E)), nl.

main :-
	t('f(-, :-)'),
	t('f(+, :-)'),
	t('f(-, ?-)'),
	t('f(\\+, :-, -)'),
	t('[-, :-]'),
	t('[-|:-]'),
	t('f(-(-), :-)'),
	X = f(-, (:-)), with_output_to(atom(A), writeq(X)), term_to_atom(Y, A), (X == Y -> writeln(reads_back) ; writeln(differs)).
