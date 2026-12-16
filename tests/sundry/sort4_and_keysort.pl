:- initialization(main).

check(Name, Goal) :-
	(	catch(Goal, E, (write(Name), write(': error '), writeq(E), nl, fail))
	->	write(Name), write(': ok'), nl
	;	write(Name), write(': fail'), nl
	).

main :-
	check(instantiated_out_0, sort(0, @<, [3, 1, 2, 1], [1, 2, 3])),
	check(instantiated_out_2, sort(2, @<, [f(1, b), f(2, a)], [f(2, a), f(1, b)])),
	check(mixed_arity_sym, (
		T = t(z, 99, 100), arg(1, T, Z),
		sort(2, @<, [f(1, 5), Z], S1),
		sort(2, @<, [Z, f(1, 5)], S2),
		S1 == S2, S1 == [f(1, 5), z]
	)),
	check(key_128, (
		length(L1, 128), append(_, [2], L1),
		length(L2, 128), append(_, [1], L2),
		F1 =.. [f|L1], F2 =.. [f|L2],
		sort(128, @<, [F1, F2], [First|_]),
		arg(128, First, 1)
	)),
	check(key_257, (
		sort(257, @<, [g(1, 2), f(3, 1)], S257),
		S257 == [f(3, 1), g(1, 2)]
	)),
	check(string_input, (
		sort(0, @<, "cba", Sc),
		Sc == [a, b, c]
	)),
	check(keysort_unary_minus, (
		catch((keysort([-(a)], _), fail), error(type_error(pair, -a), _), true)
	)),
	check(keysort_ternary_minus, (
		catch((keysort([-(a, b, c)], _), fail), error(type_error(pair, -(a, b, c)), _), true)
	)),
	check(keysort_out_unary_minus, (
		catch((keysort([1-a], [-(a)]), fail), error(type_error(pair, -a), _), true)
	)).
