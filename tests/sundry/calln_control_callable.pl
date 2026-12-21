% A control construct built by call/N carries no operator flags, and the body check passed over it as an ordinary
% goal: call(',', fail, 1) failed, and call(;, 1, true) reached 1 and named it, not the goal, from dummy/0.

:- initialization(main).

t(G) :- catch((G -> R = ok ; R = failed), error(E, _), R = E), writeq(R), nl.

main :-
	t(call(',', fail, 1)),
	t(call(',', 1, true)),
	t(call(;, 1, true)),
	t(call(->, true, 1)),
	t(call(*->, fail, 1)),
	t(call(',', true, true)),
	t(call(;, fail, true)),
	t(call(','(fail), 1)),
	t(call(','(true), X = 1)), writeq(X), nl.
