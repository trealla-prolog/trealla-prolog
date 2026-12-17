% powm(B, E, M), B^E mod M, as SWI-Prolog has it: values checked against Python's pow/3, errors against SWI 11.1.

:- initialization(main).

tests([
	small-(X is powm(2, 10, 1000), X == 24),
	mod_one-(X is powm(3, 2, 1), X == 0),
	zero_zero-(X is powm(0, 0, 5), X == 1),
	zero_exponent_mod_one-(X is powm(7, 0, 1), X == 0),
	prime-(X is powm(2, 100, 1000000007), X == 976371285),
	bigint-(X is powm(2^200, 2^100+1, 2^127-1), X == 2596148429267413814265248164610048),
	fermat-(P is 2^521-1, X is powm(3, P-1, P), X == 1),
	inverse-(P is 2^127-1, I is powm(12345, P-2, P), 12345 * I mod P =:= 1),
	evaluated-(X is powm(1+1, 3*1, 10-5), X == 3)
]).

errs([
	base-(_ is powm(-1, 2, 3))-domain_error(not_less_than_zero, -1),
	exponent-(_ is powm(1, -2, 3))-domain_error(not_less_than_zero, -2),
	modulus-(_ is powm(1, 2, 0))-domain_error(not_less_than_one, 0),
	float-(_ is powm(2.0, 2, 3))-type_error(integer, 2.0),
	unbound-(_ is powm(_, 2, 3))-instantiation_error
]).

main :-
	tests(Ts),
	forall(member(N-G, Ts), check(N, G)),
	errs(Es),
	forall(member(N-G-E, Es), check(N, catch((G, fail), error(E0, _), subsumes_term(E, E0)))).

check(N, G) :-
	(	catch(G, E, (format("~w raised ~q~n", [N, E]), fail))
	->	format("~w ok~n", [N])
	;	format("~w failed~n", [N])
	).
