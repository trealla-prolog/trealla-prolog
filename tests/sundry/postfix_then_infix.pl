% A postfix operator completes its operand, so an operator after it is infix even before '(', and '|' after it
% is the infix bar or a list tail. Each result is as Scryer and GNU read it.

:- initialization(main).

:- op(500, xf, qa).
:- op(500, yf, qb).
:- op(500, xfx, xa).

t('a qa , (b)').
t('a qa ,(b)').
t('a qa ; (b)').
t('a qa ;(b)').
t('a qa - (b)').
t('a qa -(b)').
t('a qa = (b)').
t('a qa =(b)').
t('a qa xa (b)').
t('a qa xa(b)').
t('a qa qb (b)').
t('a qa qa(b)').
t('a qa | (b)').
t('a qa | b').
t('a | b').
t('a qa |(b)').
t('[a qa | T]').
t('[a qa | b]').
t('[a qa , b | c]').
t('[a, b qa | c]').
t('{a qa | b}').
t('(a qa | b)').
t('a qa | b qa').
t('a | b | c').
t('[a | b]').
t('[a | ]').
t('[ | a]').
t('a | ').
t('| a').
t('a qa , (b , c)').
t('f(a qa, (b))').
t('a qa - - b').
t('a qa \\+ b').
t('a qa , \\+ (b)').
t('a qa , -(1)').
t('a qa , - 1').
t('a qa ,- (b)').

main :-
	forall(t(A), (write(A), write(' => '), catch((read_term_from_atom(A, T, []), numbervars(T, 0, _), write_canonical(T)), error(E, _), print(E)), nl)).
