% random_between(L, H, X) gives every integer in [L,H] and nothing else, fails if H < L, as in SWI.

:- initialization(main).

span(L, H, N) :-
	findall(X, (between(1, N, _), random_between(L, H, X)), Xs),
	sort(Xs, Us),
	write(span(L, H, Us)), nl.

main :-
	span(-3, 3, 3000),
	span(0, 1, 300),
	span(0, 0, 10),
	span(5, 5, 10),
	( random_between(3, 1, _) -> write(empty(succeeded)) ; write(empty(fails)) ), nl,
	( random_between(1, 3, 7) -> write(bound(succeeded)) ; write(bound(fails)) ), nl,
	Mn is -9223372036854775807-1, Mx is 9223372036854775807,
	findall(X, (between(1, 1000, _), random_between(Mn, Mx, X)), Ws),
	( forall(member(X, Ws), (integer(X), X >= Mn, X =< Mx)) -> write(full_range_ok) ; write(full_range_bad) ), nl,
	span(Mx, Mx, 10),
	span(Mn, Mn, 10),
	L is 4611686018427387904, H is L+2, span(L, H, 1000),
	set_seed(5), random_between(1, 1000000, A), set_seed(5), random_between(1, 1000000, B),
	( A == B -> write(seed_repeats) ; write(seed_differs) ), nl,
	catch(random_between(a, 1, _), E1, (write(E1), nl)),
	catch(random_between(_, 1, _), E2, (write(E2), nl)).
