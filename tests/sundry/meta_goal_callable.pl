% Builtins that run a goal argument passed it on unchecked: forall((fail,1), true) succeeded, if/3, time/1,
% limit/2, offset/2 and reset/3 failed or ran on to 1, and ignore(user:(1,true)) named 1 from dummy/0. As call/1
% and SWI do, the goal's control constructs are checked first: type_error(callable, Goal).

:- initialization(main).

t(G) :- catch((G -> R = ok ; R = failed), error(E, _), R = E), writeq(R), nl.

main :-
	t(forall((fail, 1), true)),
	t(forall(true, (fail, 1))),
	t(forall(user:(fail, 1), true)),
	G = (fail, 1), t(forall(G, true)),
	t(if(fail, true, (fail, 1))),
	t(if((fail, 1), true, true)),
	t(time((fail, 1))),
	t(limit(1, (fail, 1))),
	t(offset(1, (fail, 1))),
	t(reset((fail, 1), _, _)),
	t(ignore(user:(1, true))),
	t(forall((member(X, [1, 2]), X > 0), true)),
	t(if((member(Y, [1, 2]), Y > 1), true, fail)),
	t(limit(1, (member(Z, [3, 4]), Z > 0))), 
	t(ignore(user:(true, true))).
