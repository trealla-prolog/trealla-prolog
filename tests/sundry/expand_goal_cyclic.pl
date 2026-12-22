:- initialization(main).
:- use_module(library(lists)).

% expand_goal/2 looped for ever on a goal with no end, X = (a,X), and expand_term/2 on a list with none. They are refused
% now: the goal as assertz/1 refuses it as a body, the list as SWI's expand_term/2 does. A cycle in an argument is data.

:- dynamic(goal_expansion/2).
:- multifile(goal_expansion/2).
:- dynamic(term_expansion/2).
:- multifile(term_expansion/2).

user:goal_expansion(endless(X), Y) :- Y = (X,Y).
user:goal_expansion(old(X), new(X)).
user:term_expansion(endless(X), Y) :- Y = [X|Y].

t(G) :-
	(	catch(G, error(E, _), true)
	->	( var(E) -> write(yes) ; E = type_error(T, _) -> write(type_error(T)) ; write(E) )
	;	write(no)
	),
	nl.

g(X) :- t(expand_goal(X, _)).

same(X) :- t((expand_goal(X, Y), Y == X)).

main :-
	A = (a,A), g(A), B = (B,a), g(B), C = (C;a), g(C), D = (a->D), g(D), E = (a*->E), g(E), F = (\+ F), g(F),
	G = (a,(b;(\+ H->c))), H = (d,H), g(G), g(endless(x)), g((a,endless(x))),
	t(\+ expand_goal(A, _)),
	I = foo(I), same(I), J = (foo(J),true), same(J), K = findall(x, K, _), same(K), L = [x|L], same((p(L),q(L))),
	t((expand_goal((old(1),(\+ old(2);old(I))), M), M == (new(1),(\+ new(2);new(I))))),
	N = (old(1),old(2)), t((expand_goal((N;N), O), O == ((new(1),new(2));(new(1),new(2))))),
	t(expand_term(L, _)), P = [P], t(expand_term(P, _)), Q = [a,[b|R]], R = [c|Q], t(expand_term(Q, _)), t(expand_term(endless(x), _)),
	t((expand_term(I, S), S == I)), t((expand_term([I,I], T), T == [I,I])), U = (h:-U), t((expand_term(U, V), V == U)),
	t((expand_term([a|W], X), X == [a|W])),
	halt.
