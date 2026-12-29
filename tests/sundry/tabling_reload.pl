% A file with tables loaded again, or into another module, as in SWI-Prolog. It had been tabled once already, so its
% clauses were renamed to its workers' with nothing to call them: existence_error(procedure, p/1). Tables of what a
% file loaded again has replaced go, whichever file they are of, and those of a module destroyed.

:- use_module(library(tabling)).
:- dynamic(tm_version/1).
:- initialization(main).

:- prolog_load_context(directory, D), assertz(here(D)).

file(F0, F) :- here(D), atomic_list_concat([D, '/tabling_modules/', F0], F).

version(N) :- retractall(tm_version(_)), assertz(tm_version(N)).

load(M, F0) :- file(F0, F), consult(M:F).

show(G) :- catch(findall(G, G, L), error(E, _), L = E), numbervars(L, 0, _), writeq(L), nl.

:- table of_fact/1.
of_fact(X) :- fact(X).

:- table each/2.
each(N, L) :- member(N, [1,2]), version(N), in_temporary_module(tm_temp, load(tm_temp, plain), findall(X, tm_temp:p(X), L)).

main :-
	forall(member(N, [1,2,3,1]), ( version(N), load(user, plain), show(p(_)), show(b(_,_)), show(predicate_property(p(_), tabled)) )),
	load(tm_other, plain), show(tm_other:p(_)), show(p(_)),
	load(user, named), show(q(_)), load(user, named), show(q(_)),
	load(user, facts), show(of_fact(_)), version(2), show(of_fact(_)), load(user, facts), show(of_fact(_)),
	forall(member(F, [plain,facts,plain]),
		in_temporary_module(tm_temp, load(tm_temp, F), ( assertz(tm_temp:own(F)), show(tm_temp:p(_)), show(tm_temp:own(_)) ))),
	show(each(_,_)).
