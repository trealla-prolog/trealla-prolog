% A query goes on to the clauses there were when it called, though they are taken out and a file is loaded meanwhile

:- initialization(main).
:- dynamic([lar_p/1, lar_q/2]).

% Do after the goal's first answer

once_done(Do) :- ( nb_getval(lar_todo, yes) -> nb_setval(lar_todo, no), once(Do) ; true ).

show(X, G, Do) :-
	nb_setval(lar_todo, yes),
	findall(X, ( G, once_done(( Do, consult('tests/sundry/load_as_read/other') )) ), L), print(L), nl.

main :-
	assertz(lar_p(1)), assertz((lar_p(X) :- X = 2)), assertz((lar_p(X) :- ( X = 3 ; X = 4 ), true)), assertz(lar_p(5)),
	show(X, lar_p(X), retractall(lar_p(_))), show(X, lar_p(X), true),
	assertz((lar_q(k, X) :- X = a)), assertz((lar_q(k, X) :- X = b)), assertz(lar_q(k, c)),
	show(X, lar_q(k, X), ( retract((lar_q(k, _) :- _ = b)), retract(lar_q(k, c)) )), show(X, lar_q(k, X), true).
