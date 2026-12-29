% With occurs_check=error, a clause whose match made a cyclic term threw, and matching then took the unwound choicepoints
% for its own: caught, the clauses' predicate was left twice, and uncaught it crashed.

:- initialization(main).
:- dynamic(d/3).
:- dynamic(r/3).
:- dynamic(t/1).

t(fact) :- d(f(1), X, X).
t(rule) :- r(f(1), X, X).
t(clause) :- clause(d(f(1), X, X), true).
t(clause_ref) :- clause(d(f(1), X, X), true, _).
t(clause_rule) :- clause(r(f(1), X, X), _).
t(retract) :- retract(d(f(1), X, X)).
t(retract_rule) :- retract((r(f(1), X, X) :- _)).
t(retractall) :- retractall(d(f(1), X, X)).
t(inner_walk) :- d(f(1), _, _), d(f(1), X, X).
t(cleanup) :- setup_call_cleanup(d(f(1), _, _), d(f(1), X, X), d(f(1), z, _)).

set :-
	retractall(d(_, _, _)), retractall(r(_, _, _)),
	forall(between(1, 60, I), ( assertz(d(s(I), I, I)), assertz((r(s(I), I, I) :- true)) )),
	forall(member(X, [1,2,3]), ( assertz(d(f(1), A, g(A, X))), assertz((r(f(1), B, g(B, X)) :- true, B = B)) )).

count(N) :- findall(x, d(_, _, _), L), length(L, N).

in_thread(G) :- current_prolog_flag(threads, true), !, thread_create(G, T, []), thread_join(T, _).
in_thread(_).

main :-
	set_prolog_flag(occurs_check, error),
	forall(
		clause(t(T), _),
		(	set,
			forall(between(1, 50, _), catch(t(T), error(_, _), true)),
			catch(( t(T), R = matched ), error(E, _), ( E =.. [K|_], R = K )),
			in_thread(t(T)),
			engine_create(x, t(T), En), catch(engine_next(En, _), _, true), catch(engine_destroy(En), _, true),
			count(N),
			format("~w: ~w, ~d clauses~n", [T, R, N])
		)
	),
	d(f(1), X, X).
