% With portray/1 defined, print/1 walked the term in Prolog and wrote every compound in canonical form, +(1,<g>) for
% 1+<g>, and ignored max_depth and '$VAR'. Now the writer itself offers each nonvar subterm to portray/1, as SWI does.
% An error in portray/1 counts as a refusal, unlike SWI, and what a refusing portray/1 wrote is dropped.

:- initialization(main).

portray(g) :- write('<g>').
portray(h(X)) :- write('H:'), print(X).
portray(boom) :- throw(oops).
portray(half) :- write(partial), fail.
portray(n) :- nb_getval(offered, L), nb_setval(offered, [n|L]), fail.

t(1+g).
t(- g).
t(1 - -1).
t((a:-b,g)).
t([g,1+g|t]).
t([a|g]).
t(f(g,(a,b))).
t({g,a}).
t((a+b)*g).
t(g*(a+b)).
t(\+ g).
t(- (1+g)).
t(h(1+g)).
t(a+h(h(g))).
t('$VAR'(3)+g).
t(f(boom)).
t(f(half)).

main :-
	forall(t(T), (print(T), nl)),
	write_term(f(g, f(g, f(g, f(g)))), [portrayed(true), max_depth(3)]), nl,
	write_term(user_output, - (1+g), [portrayed(true), quoted(true)]), nl,
	format(atom(A), "~p and ~q", [1+g, 1+g]), writeq(A), nl,
	X = f(h(X)), print(X), nl,
	Z = h(Z), print(g(1, Z)), nl,
	nb_setval(offered, []), print(f(n, [n, n|n], n+n)), nl, nb_getval(offered, L), length(L, N), write(N), nl.
