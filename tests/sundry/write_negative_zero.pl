% Writing a float -0.0 prints 0.0 but must not change the term: before, print.c overwrote the cell with fabs(), so
% after write(Z) copysign(1.0, Z) gave 1.0 where it gave -1.0 before.

:- initialization(main).

sign(X, S) :- S is copysign(1.0, X).

main :-
	Z is -0.0,
	sign(Z, S0), write(before(S0)), nl,
	write(Z), nl,
	print(Z), nl,
	writeq(f(Z, [Z])), nl,
	write_canonical(Z), nl,
	write_term(Z, [quoted(true)]), nl,
	format("~w ~q ~p ~a~n", [Z, Z, Z, x]),
	with_output_to(atom(Str), write(Z)), write(Str), nl,
	sign(Z, S1), write(after(S1)), nl,
	T = g(-0.0), write(T), nl, arg(1, T, A), sign(A, S2), write(in_term(S2)), nl,
	format("~4e~n", [Z]).
