% The compiled body went into a buffer of 100 cells per source cell, but call/1, once/1, \+/1, catch/3, ignore/1 and
% forall/2 may each copy their goal once more, so nested 200 deep they ran past it (seen under ASan, or a crash).

:- initialization(main).
:- dynamic(p/0).

nest(0, _, true) :- !.
nest(N, W, G) :- N1 is N - 1, nest(N1, W, T), wrap(W, T, G).

wrap(call, T, call((_, T))).
wrap(once, T, once((_, T))).
wrap(not, T, \+ (_, T)).
wrap(catch, T, catch((_, T), _, true)).
wrap(ignore, T, ignore((_, T))).
wrap(forall, T, forall(true, (_, T))).

main :-
	forall(member(W, [call, once, not, catch, ignore, forall]),
		(nest(250, W, B), assertz((p :- B)), clause(p, B2), retract((p :- _)),
		 (B2 = B -> R = same ; R = differs), writeq(W-R), nl)).
