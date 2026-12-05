% writeq/1 wrote some prefix-operator terms so that they read back as others: a + term left of an operator of
% its own priority went unbracketed, +a**2.5 for (+a)**2.5; an fx operator's operand of its own priority too,
% dynamic dynamic a; and an operand whose text began with ( followed the operator directly, \+(^)**a, which
% reads as (\+(^))**a. Each term here is written and read back.

:- initialization(main).

t(T) :-
	writeq(T), write('  '),
	with_output_to(string(S), writeq(T)), atom_string(A, S),
	catch((term_to_atom(Y, A), (Y =@= T -> write(ok) ; write(differs))), _, write(syntax_error)), nl.

main :-
	t(**(+(a), 2.5)),
	t(^(+(1), b)),
	t(**(+(+++), \+(+++))),
	t(+(**(a, b))),
	t(\+(**(^, '.'))),
	t(\(**(\, -1))),
	t(\+(:(^, $))),
	t(-(**(\, 1))),
	t(\+(=(\, a))),
	t(dynamic(dynamic(a))),
	t((:- (:- a))),
	t(-(-(1))),
	t(**(-(1), 2)),
	t(-(^(1, 2))),
	t(-((a, b))),
	t(\+(-)).
