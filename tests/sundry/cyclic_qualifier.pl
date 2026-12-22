:- initialization(main).
:- use_module(library(lists)).

% X = user:X has no goal at the end of its qualifiers: strip_module/3, call/2, forall/2, dynamic/1 and others looped for
% ever following them, and call/1 ran out of memory. A type_error(acyclic_term, X) now, as in SWI.

t(G) :-
	(	catch(G, error(E, _), true)
	->	( nonvar(E), E = type_error(T, _) -> R = T ; R = other )
	;	R = failed
	),
	write(R), nl.

all(X) :-
	t(strip_module(X, _, _)), t(call(X)), t(call(X, a)), t(once(X)), t(\+ X), t(forall(X, true)),
	t(forall(true, X)), t(findall(a, X, _)), t(maplist(X, [a])), t(limit(1, X)), t(setup_call_cleanup(true, X, true)),
	t(phrase(X, _)), t(phrase(X, _, _)), t(abolish(X)), t(dynamic(X)), t(discontiguous(X)), t(multifile(X)),
	t(predicate_property(X, _)).

p(a).

main :-
	X = user:X, all(X),
	Y = nomod:Y, all(Y),
	Z = _:Z, all(Z),
	V = (p/1, V), t(dynamic(V)), W = [p/1|W], t(dynamic(W)),
	C = f(C), strip_module(user:lists:C, M, G), write(M), nl, ( G == C -> write(same) ; write(different) ), nl,
	user:lists:user:p(A), write(A), nl, call(user:lists:user:p, B), write(B), nl,
	halt.
