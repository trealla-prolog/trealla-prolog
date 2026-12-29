% A blob was equal to any other key in an index's order, but only from one side, so clauses near it were lost.

:- dynamic(p/2).

:- initialization(main).

main :-
	sre_compile("a+", R), sre_compile("b+", S),
	forall(between(1, 60, I), assertz(p(f(I), I))), assertz(p(R, r)), forall(between(1, 60, I), assertz(p(I, I))),
	assertz(p(S, s)), assertz(p("str", t)), assertz(p(atom, a)), assertz(p(f(R), fr)),
	forall(between(61, 90, I), (assertz(p(f(I), I)), atom_number(A, I), assertz(p(f(A), a(I))))),
	findall(I, (between(1, 60, I), \+ (p(f(I), _), p(I, _))), L1),
	findall(I, (between(61, 90, I), atom_number(A, I), \+ (p(f(I), _), p(f(A), _))), L2),
	findall(V, (member(K, [R,S,"str",atom,f(R)]), p(K, V)), Vs), write(L1-L2-Vs), nl.
