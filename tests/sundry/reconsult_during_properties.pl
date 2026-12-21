% A module's recorded predicate properties were static there, unlike in user, so enumerating them held no reference:
% reconsulting the module in between freed the clause predicate_property/2 was to go on from (a use after free).

:- initialization(main).

main :-
	use_module('reconsult_during_properties/rdp_m'),
	forall(predicate_property(rdp_m:rdp_foo(_), P),
		(memberchk(P, [dynamic, discontiguous, defined]) -> writeq(P), nl, consult('reconsult_during_properties/rdp_m') ; true)),
	(predicate_property(rdp_m:rdp_foo(_), dynamic) -> writeln(still_dynamic) ; writeln(not_dynamic)).
