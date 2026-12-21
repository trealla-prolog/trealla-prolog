% A prefix operator with ; next was made an atom, for ; to be infix after it, even where ;( began a compound:
% \+ ;(a,b) read as ;(\+, (a,b)). As in SWI, it is \+(;(a,b)); with a space, ; is still infix.

:- initialization(main).

t(A) :- catch((term_to_atom(T, A), write_canonical(T)), error(E, _), writeq(E)), nl.

main :-
	t('\\+ ;(a,b)'),
	t('\\+ ;(a)'),
	t('f(\\+ ;(a,b), c)'),
	t('- ;(a,b)'),
	t('\\+ ; (a,b)'),
	t('(\\+ ; a)').
