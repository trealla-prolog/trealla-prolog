% (-->)/2 has a clause only to stop grammar rules being asserted, so current_predicate/1, current_rule/1,
% predicate_property/2 and listing/1 don't see it. Asserting or retracting is still refused, and clause/2 raises
% the private procedure error the DCG conformance spec asks for (quad 25 in tests/misc/phrase_quad.txt).

:- initialization(main).

main :-
	check(current_predicate, \+ current_predicate((-->)/2)),
	check(current_predicate_user, \+ current_predicate(user:(-->)/2)),
	check(current_predicate_enum, \+ (current_predicate(N/2), N == (-->))),
	check(current_rule, \+ current_rule((-->)/2)),
	check(predicate_property, \+ predicate_property((_-->_), _)),
	check(predicate_property_defined, \+ predicate_property((_-->_), defined)),
	check(predicate_property_system, \+ (predicate_property(system:H, built_in), functor(H, (-->), 2))),
	check(listing, \+ listing((-->)/2)),
	check(library_still_seen, current_predicate(phrase/2)),
	check(library_property_still_seen, predicate_property(phrase(_, _), defined)),
	throws(call, call((-->), a, b)),
	throws(assert, assertz((a-->b))),
	throws(retract, retract((a-->b))),
	throws(clause, clause((a-->b), _)).

check(Name, Goal) :-
	(   \+ \+ catch(Goal, E, (format("~w threw ~q~n", [Name,E]), fail))
	->  format("~w ok~n", [Name])
	;   format("~w FAILED~n", [Name])
	).

throws(Name, Goal) :-
	catch((Goal, format("~w did not throw~n", [Name])), error(E, _), format("~w threw ~q~n", [Name,E])).
