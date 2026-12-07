% A - or + starting the argument or list element after a postfix operator was taken as infix: f(a xf,-b) was an error.
% Each result is as SWI, GNU and Scryer read it; within an element, an operator after a postfix one stays infix.

:- initialization(main).

:- op(200, xf, xf).
:- op(200, yf, yf).
:- op(200, xf, p).
:- op(200, fy, p).

t('f(a xf,-b)').
t('f(a xf,-1)').
t('f(a xf,-1.5)').
t('f(a xf,-(b))').
t('f(a xf,+b)').
t('f(a xf,\\+b)').
t('f(a yf,-b)').
t('f(a yf yf,-b)').
t('f(a xf,-b,c xf,-d)').
t('[a xf,-b]').
t('[a xf,-1]').
t('[a xf,-b|-c]').
t('[a xf|-b]').
t('[a xf|-1]').
t('[a xf,b xf|-c]').
t('f(a p,p b)').
t('[a p,p b]').
t('f(a xf,|)').
t('f(a xf-b)').
t('[a xf-1]').
t('a xf,-b').

main :-
	forall(t(A), (write(A), write(' => '), catch((read_term_from_atom(A, T, []), write_canonical(T)), error(E, _), print(E)), nl)).
