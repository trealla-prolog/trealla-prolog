% A NaN, which a foreign function can return, compared equal to every float: sort/2 lost it or its neighbours, and as a
% clause's key it hid others. It is now before the other floats, as in SWI. Skipped where no libc opens.

:- initialization(main).

libc('libc.so.6').		% glibc, where libc.so is a linker script
libc('libc.so.7').		% FreeBSD, likewise
libc('libc.so').		% macOS (opened as libc.dylib), OpenBSD

:- dynamic(p/2).

nan(X) :- libc(L), catch('$dlopen'(L, 0, H), _, fail), '$register_predicate'(H, atof, [cstr], double), !, atof(nan, X), X \= X.

main :-
	(	catch(nan(X), _, fail)
	->	sort([3.0,X,1.0,2.0,1.0], [A,B,C,D]), A == X, [B,C,D] == [1.0,2.0,3.0],
		msort([2.0,1,X,a], [E|Es]), E == X, Es == [2.0,1,a], X \== 1.0, X @< -1.0,
		forall(between(1, 30, I), ( F is float(I), assertz(p(F, I)) )), assertz(p(X, nan)),
		forall(between(31, 60, I), ( F is float(I), assertz(p(F, I)) )),
		forall(between(1, 60, I), ( F is float(I), p(F, J), J == I ))
	;	true
	),
	write(done), nl.
