% A throw caught while the clauses of a dynamic predicate were being read left it counted as being read, so no clause
% retracted from it after was freed, and each walk went over them all. The same when an engine ended while reading.

:- initialization(main).
:- dynamic(t/3).

% Each has a predicate of its own, with three clauses: D is a goal for it.

t(call, D, _) :- catch((D, throw(x)), x, true).
t(clause, D, _) :- catch((clause(D, true), throw(x)), x, true).
t(retract, D, _) :- catch((retract(D), throw(x)), x, true).
t(retract_rule, D, _) :- catch((retract((D :- _)), throw(x)), x, true).
t(two_walks, D, E) :- catch((D, E, throw(x)), x, true).
t(two_catches, D, E) :- catch((D, catch((E, throw(y)), z, true)), y, true).
t(findall, D, _) :- catch(findall(x, (D, throw(x)), _), x, true).
t(forall, D, _) :- catch(forall(D, throw(x)), x, true).
t(builtin, D, _) :- catch((D, atom_length(_, _)), _, true).
t(cleanup, D, E) :- catch(setup_call_cleanup(D, (E, throw(x)), E), x, true).
t(rethrown, D, E) :- catch((D, catch((E, throw(x)), x, throw(y))), y, true).
t(engine, D, _) :- engine_create(x, D, E), engine_next(E, _), engine_destroy(E).
t(engine_thrown, D, _) :- engine_create(x, (D, throw(x)), E), catch(engine_next(E, _), x, true), catch(engine_destroy(E), _, true).

t(limit, D, _) :- forall(between(1, 9, N), ( call_with_inference_limit((between(1, 20, _), D, fail), N, _) -> true ; true )).

% Not destroyed, as an engine whose goal has thrown keeps nothing in use. The error comes as a clause's head is matched.

t(engine_left, D, _) :-
	functor(D, P, _), H =.. [P,A,A], G =.. [P,X,f(X)], assertz(H),
	set_prolog_flag(occurs_check, error), engine_create(x, (D, G), E), catch(engine_next(E, _), _, true),
	set_prolog_flag(occurs_check, false).

churn(P, N) :- H =.. [P,z,_], forall(between(1, N, _), ( assertz(H), retract(H) )).
time(G, T) :- statistics(cputime, T0), G, statistics(cputime, T1), T is T1-T0.

% The last 8000 clauses against the first 8000: some nine times as long when none was freed. A clock can tick in 1/64 s.

steady(G) :-
	atom_concat(d_, G, P),
	D =.. [P,_,_], E =.. [P,_,_],
	dynamic(P/2),
	forall(member(X, [a,b,c]), ( C =.. [P,X,1], assertz(C) )),
	t(G, D, E),
	time(churn(P, 8000), T1), churn(P, 24000), time(churn(P, 8000), T2),
	T2 < 3*T1+0.05.

main :-
	forall(clause(t(G, _, _), _), ( steady(G) -> format("~w: steady~n", [G]) ; format("~w: slows~n", [G]) )).
