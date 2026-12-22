:- initialization(main).
:- use_module(library(lists)).

% G =.. ['!',a] left !/1 marked a builtin, as the atom ! is one, with no builtin to run: call(M:G), findall(x, G, _) and
% catch(G, _, _) crashed, as X is G did for G =.. [pi,a]. phrase((a,b), x, _, _) crashed that way.

t(G) :-
	(	catch(G, error(E, _), true)
	->	( nonvar(E) -> writeq(E) ; write(yes) )
	;	write(no)
	),
	nl.

all(G) :-
	t(call(_:G)), t(_:G), t(call(G)), t(call(G, b)), t(findall(x, G, _)), t(catch(G, no, true)), t(once(_:G)),
	t(\+ _:G), t(call_cleanup(true, _:G)), t((G, true)), t(phrase(G, [])), t(phrase(_:G, [])).

ev(L) :- G =.. L, t(_ is G), t(_ is G+1), t(G > 0).

main :-
	G1 =.. ['!',a], all(G1),
	G2 =.. [true,a], all(G2),
	compound_name_arguments(G3, fail, [a,b]), all(G3),
	A = !, G4 =.. [A,a], copy_term(G4, G5), all(G5),
	ev([pi,a]), ev([e,1,2]), ev([inf,1]),
	t(phrase((a,b), x, _, _)), t(phrase((a,b), x, y, _)),
	G6 =.. [atom,a], t(_:G6), G7 =.. [max,1,2], X is G7, write(X), nl,
	G8 =.. [',',true,true], t(_:G8), T =.. [!], t(_:T), t(T), T == !, write(same), nl,
	halt.
