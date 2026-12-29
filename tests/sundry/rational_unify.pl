% An integer on the left of a rational was compared with its numerator alone, so 1 = 1r3 was true.

:- initialization(main).
:- use_module(library(dif)).

:- dynamic(p/1).

p(f(1r3)). p(f(1)). p(f(-1r3)). p(f(2)).

t(G) :- ( call(G) -> R = yes ; R = no ), writeq(R-G), nl.

main :-
	B is 2^70, C is 2^70 rdiv 3,
	t(1 = 1r3), t(1r3 = 1), t(-1 = -1r3), t(2 = 2r3), t(f(1) = f(1r3)), t([1,2] = [1r3,2]), t(1 \= 1r3),
	t(unify_with_occurs_check(1, 1r3)), t(subsumes_term(1, 1r3)), t(memberchk(1, [1r3,1r2])), t(dif(1, 1r3)),
	t(B = C), t(C = B), t(1 = C), t(1r3 = 1r3), t(1r3 = 2r6), t(3 = 6r2), t(1r3 = 1r2),
	t((X is 1r3*3, 1 = X)), t((Y is 1r3+2r3, Y = 1)),
	findall(K, (member(K, [1,1r3,-1,-1r3,2]), p(f(K))), Ks), writeq(Ks), nl.
