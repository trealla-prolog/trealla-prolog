% A goal made at run time whose body holds a number in a variable is a type error each time it is called, as in SWI. The
% first call of one didn't check it, and ran it as far as the number.

:- initialization(main).

body(conjunction, B) :- functor(B, ',', 2), arg(1, B, fail), arg(2, B, 1).
body(disjunction, B) :- functor(B, ';', 2), arg(1, B, true), arg(2, B, 1).
body(nested, B) :- functor(B, ',', 2), arg(1, B, true), arg(2, B, C), functor(C, '->', 2), arg(1, C, fail), arg(2, C, "s").
body(fine, B) :- functor(B, ',', 2), arg(1, B, true), arg(2, B, true).

called(G) :- G.

main :-
	forall(
		body(What, B),
		(	findall(R, ( member(_, [1,2,3]), ( catch(called(B), error(E, _), true) -> ( var(E) -> R = yes ; E =.. [R|_] ) ; R = no ) ), L),
			format("~w: ~w~n", [What, L])
		)
	).
