% Walking into a list kept as text: the rest of a code list was sliced as chars, so nth0(1, Codes, X) gave b, not 98,
% and a string tail was skipped whole whatever the count, so nth0(3, [a,b|"cdef"], X) failed.

:- initialization(main).

t(G, X) :- (catch(G, error(E, _), (X = E)) -> writeq(X) ; write(failed)), nl.

main :-
	atom_codes(abc, Cs),
	t(nth0(1, Cs, X1), X1),
	t(nth1(3, Cs, X2), X2),
	t(last(Cs, X3), X3),
	t(nth0(3, [a,b|"cdef"], X4), X4),
	t(nth1(4, [a,b|"cdef"], X5), X5),
	t(nth0(5, [a,b|"cdef"], X6), X6),
	t(nth0(6, [a,b|"cdef"], X7), X7),
	t(length([a,b|"cdef"], X8), X8),
	t('$skip_max_list'(_, 3, [a,b|"cdef"], X9), X9),
	t('$skip_max_list'(_, 100, [a,b|"cdef"], X10), X10).
