% Threads running code in a module while it is destroyed and made again: its index was freed as others looked in it, and
% the next module to take its place wiped its predicates, so about one run in four crashed.

:- initialization(main).

:- dynamic(stop/0).

fill :-
	forall(between(1, 50, I), assertz(m:f(I))),
	assertz(m:(p(X) :- f(X), X > 48, q(X))),
	assertz(m:(q(X) :- f(X), r(X))),
	assertz(m:(r(X) :- \+ \+ f(X))).

run :- stop, !.
run :- catch(ignore(( m:p(X), X < 0 )), _, true), catch(ignore(m:clause(f(_), _)), _, true), run.

churn(0) :- !.
churn(N) :- fill, catch(destroy_module(m), _, true), N1 is N-1, churn(N1).

main :-
	(	current_prolog_flag(threads, true) ->
		findall(T, ( member(_, [1,2,3]), thread_create(run, T, []) ), Ts), churn(300), assertz(stop),
		forall(member(T, Ts), ( thread_join(T, S), ( S == true -> true ; writeq(S), nl ) ))
	;	churn(300)
	),
	fill, findall(X, m:p(X), L), writeq(L), nl, destroy_module(m),
	catch(m:p(_), error(E, _), ( writeq(E), nl )).
