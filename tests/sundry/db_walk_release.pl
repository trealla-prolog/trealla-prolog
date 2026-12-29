% The list of clauses a goal's key matched, built when a walk of a dynamic predicate's clauses starts, was not freed when
% retract/1, retractall/1 or clause/2 came to its end, or a throw left it: see `make leaks`. And when a match in
% retractall/1 woke a hook, no clause retracted after was freed, so each walk went over all of them.

:- use_module(library(freeze)).
:- dynamic(d/2).
:- dynamic(r/2).
:- dynamic(t/1).

:- initialization(main).

two :- assertz(d(k(1), a)), assertz(d(k(1), b)).

t(retractall_hooked) :- freeze(V, V == a), two, retractall(d(k(1), V)).
t(to_the_end) :- two, \+ clause(d(k(1), z), _), \+ retract(d(k(1), z)), \+ retract((r(k(1), z) :- _)).
t(clause_thrown) :- two, catch((clause(d(k(1), _), _), throw(x)), x, true).
t(call_thrown) :- two, catch((d(k(1), _), throw(x)), x, true).
t(retract_thrown) :- freeze(V, throw(x)), two, catch(retract(d(k(1), V)), x, true).
t(retractall_thrown) :- freeze(V, throw(x)), two, catch(retractall(d(k(1), V)), x, true).

times(N, G, T) :- statistics(cputime, T0), forall(between(1, N, _), ( t(G), retractall(d(k(1), _)) )), statistics(cputime, T1), T is T1-T0.

main :-
	forall(between(1, 60, I), ( assertz(d(s(I), I)), assertz((r(s(I), I) :- d(I, I))) )),
	forall(member(X, [a,b]), assertz((r(k(1), X) :- d(X, X)))),
	times(300, retractall_hooked, T1), times(1000, retractall_hooked, _), times(300, retractall_hooked, T2),
	( T2 > 5*T1+0.05 -> write(slows) ; write(steady) ), nl,
	forall(clause(t(G), _), ( times(20, G, _), write(G), nl )).
