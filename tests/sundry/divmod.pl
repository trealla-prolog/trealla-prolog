% divmod(X, Y, Q, R) is Q is X div Y, R is X mod Y, as in SWI: both floor, so X =:= Q*Y + R.

:- initialization(main).

vals([0, 1, -1, 7, -7, 2, -2, 3, -3,
	9223372036854775807, -9223372036854775808, 4611686018427387904, -4611686018427387905,
	18446744073709551619, -18446744073709551619, 1180591620717411303429, -1180591620717411303429]).

main :-
	vals(Vs),
	forall(( member(X, Vs), member(Y, Vs), Y =\= 0 ),
		( divmod(X, Y, Q, R),
		  ( Q =:= X div Y, R =:= X mod Y, X =:= Q*Y + R -> true ; write(bad(X, Y, Q, R)), nl ) )),
	write(all_floor), nl,
	forall(member(X-Y, [(-7)-2, 7-(-2), (-7)-(-2), 7-2, (-9223372036854775808)-(-1), 18446744073709551619-(-7),
		(-18446744073709551619)-7, 5-18446744073709551619, (-5)-18446744073709551619]),
		( divmod(X, Y, Q, R), write(divmod(X, Y, Q, R)), nl )),
	( divmod(7, 2, A, A) -> write(alias(A)) ; write(alias(fails)) ), nl,
	( divmod(5, 4, B, B) -> write(alias(B)) ; write(alias(fails)) ), nl,
	( divmod(-18446744073709551619, -18446744073709551619, C, C) -> write(alias(C)) ; write(alias(fails)) ), nl,
	( divmod(18446744073709551620, 18446744073709551619, D, D) -> write(alias(D)) ; write(alias(fails)) ), nl,
	( divmod(-7, 2, -4, 1) -> write(bound(yes)) ; write(bound(no)) ), nl,
	( divmod(-7, 2, -3, _) -> write(bound(yes)) ; write(bound(no)) ), nl,
	( divmod(18446744073709551619, 2, 9223372036854775809, R1) -> write(bound(R1)) ; write(bound(no)) ), nl,
	catch(divmod(7, 0, _, _), error(E1, _), (write(E1), nl)),
	catch(divmod(18446744073709551619, 0, _, _), error(E2, _), (write(E2), nl)),
	catch(divmod(a, 2, _, _), error(E3, _), (write(E3), nl)),
	catch(divmod(_, 2, _, _), error(E4, _), (write(E4), nl)).
