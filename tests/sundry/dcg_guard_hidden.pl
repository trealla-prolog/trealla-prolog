% (-->)/2 has a clause only to stop grammar rules being asserted, so current_predicate/1 and current_rule/1 don't see it.

:- initialization(main).

main :-
	check(current_predicate, \+ current_predicate((-->)/2)),
	check(current_predicate_user, \+ current_predicate(user:(-->)/2)),
	check(current_predicate_enum, \+ (current_predicate(N/2), N == (-->))),
	check(current_rule, \+ current_rule((-->)/2)),
	check(library_still_seen, current_predicate(phrase/2)),
	throws(call, call((-->), a, b)),
	throws(assert, assertz((a-->b))).

check(Name, Goal) :-
	(   \+ \+ catch(Goal, E, (format("~w threw ~q~n", [Name,E]), fail))
	->  format("~w ok~n", [Name])
	;   format("~w FAILED~n", [Name])
	).

throws(Name, Goal) :-
	catch((Goal, format("~w did not throw~n", [Name])), error(E, _), format("~w threw ~q~n", [Name,E])).
