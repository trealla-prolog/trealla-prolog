% A file with tables loaded again, or into another module, as in SWI-Prolog. It had been tabled once already, so its
% clauses were renamed to its workers' with nothing to call them: existence_error(procedure, p/1).

:- use_module(library(tabling)).
:- dynamic(tm_version/1).
:- initialization(main).

:- prolog_load_context(directory, D), assertz(here(D)).

file(F0, F) :- here(D), atomic_list_concat([D, '/tabling_modules/', F0], F).

version(N) :- retractall(tm_version(_)), assertz(tm_version(N)).

load(M, F0) :- file(F0, F), consult(M:F).

show(G) :- catch(findall(G, G, L), error(E, _), L = E), numbervars(L, 0, _), writeq(L), nl.

main :-
	version(1),
	load(user, plain), show(p(_)), show(b(_,_)), show(predicate_property(p(_), tabled)),
	load(user, plain), show(p(_)), show(b(_,_)), show(predicate_property(p(_), tabled)),
	load(tm_other, plain), show(tm_other:p(_)), show(p(_)),
	load(user, named), show(q(_)), load(user, named), show(q(_)).
