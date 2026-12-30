% ~W took variable_names(Vs) and then wrote _0 for a variable named there, where write_term/2 writes its name

:- initialization(main).

t(F, As) :- catch(format(F, As), error(E, _), print(E)), nl.

main :-
	t("~W", [f(X,Y,X), [variable_names(['X'=X,'Yy'=Y])]]),
	t("~W", ['a b'-X, [quoted(true),variable_names(['X'=X])]]),
	t("~W~W", [X, [variable_names(['P'=X])], X, [variable_names(['Q'=X])]]),
	t("~t~W~10|~w", [f(X), [variable_names(['X'=X])], end]),
	t("~W", [f(X), [variable_names(x)]]),
	t("~W", [f(X), [variable_names(['X'=X|_])]]),
	with_output_to(atom(A), format("~W", [X, []])), ( sub_atom(A, 0, 1, _, '_') -> write(unnamed) ; write(A) ), nl.
