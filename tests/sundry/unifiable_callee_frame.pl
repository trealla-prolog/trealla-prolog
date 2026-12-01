% unifiable/3 named each binding's variable by its number in the caller's frame, so a variable of a predicate already
% returned from came back as whatever the caller's variable of that number was.

:- initialization(main).

p(X) :- q(Y), X = f(Y).
p2(X) :- q(Y), q(Z), X = g(Y, Z).
q(_).

check(Name, Goal) :-
	write(Name), write(': '),
	(	call(Goal) -> write(right) ; write(wrong) ), nl.

main :-
	check(callee, (p(X1), unifiable(X1, f(a), U1), X1 = f(Y1), U1 = [V1 = A1], V1 == Y1, A1 == a, var(Y1))),
	check(callee_var, (p(X2), unifiable(X2, f(Z2), U2), X2 = f(Y2), U2 = [L2 = R2], (L2-R2 == Y2-Z2 ; L2-R2 == Z2-Y2))),
	check(callee_two, (p2(X3), unifiable(X3, g(b, c), U3), X3 = g(Y3, Z3), msort(U3, S3), msort([Y3 = b, Z3 = c], S3))),
	check(apply, (p2(X4), unifiable(X4, g(b, c), U4), maplist(call, U4), X4 == g(b, c))),
	check(caller, (unifiable(f(A5, B5), f(x, B6), U5), msort(U5, S5), (msort([A5 = x, B5 = B6], S5) ; msort([A5 = x, B6 = B5], S5)))).
