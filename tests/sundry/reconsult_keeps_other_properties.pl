% A module's note of which predicates had properties was keyed by Name << 32 | Arity cast to a pointer, which on a
% 32-bit build kept only the arity: reconsulting one file then purged the properties of every predicate of the same
% arity from other files, so bar/1 was no longer dynamic.

:- initialization(main).

props(G) :- findall(P, (predicate_property(G, P), memberchk(P, [dynamic, discontiguous])), Ps), msort(Ps, S), writeq(S), nl.

main :-
	consult('reconsult_keeps_other_properties/rkop_a'),
	consult('reconsult_keeps_other_properties/rkop_b'),
	props(bar(_)), props(baz(_)), props(foo(_)),
	consult('reconsult_keeps_other_properties/rkop_a'),
	props(bar(_)), props(baz(_)), props(foo(_)),
	assertz(bar(2)), findall(X, bar(X), Xs), writeq(Xs), nl.
