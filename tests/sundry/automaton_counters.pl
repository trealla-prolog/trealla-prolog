% automaton/8 with counters, which raised an instantiation error for arg/3's unbound N: SWI prints the same.

:- initialization(main).
:- use_module(library(clpfd)).

inflexions(Vs, N) :-
	automaton(Vs, _, Vs, [source(s),sink(i),sink(j),sink(s)],
		[arc(s,0,s), arc(s,1,j), arc(s,2,i),
		 arc(i,0,i), arc(i,1,j,[C+1]), arc(i,2,i),
		 arc(j,0,j), arc(j,1,j), arc(j,2,i,[C+1])],
		[C], [0], [N]).

% A variable of the template, and one deeper in it

total(Ps, Sig, S) :-
	automaton(Ps, A-_, Sig, [source(q),sink(q)], [arc(q,0,q), arc(q,1,q,[C+A])], [C], [0], [S]).

nested(Ps, Sig, S) :-
	automaton(Ps, f(_,g(_,B)), Sig, [source(q),sink(q)], [arc(q,1,q,[C+B])], [C], [0], [S]).

two(Vs, M, N) :-
	automaton(Vs, _, Vs, [source(q),sink(q)], [arc(q,0,q,[C+1,D]), arc(q,1,q,[C,D+1])], [C,D], [0,0], [M,N]).

t(count, N, inflexions([1,2,0,1,2], N)).
t(solve, N, (findall(Vs, (length(Vs, 3), inflexions(Vs, 2), label(Vs)), L), length(L, N))).
t(template, S, total([3-a,4-b,5-c], [1,0,1], S)).
t(template_back, X, total([X-a,4-b], [1,1], 6)).
t(nested, S, nested([f(9,g(8,3)),f(9,g(8,4))], [1,1], S)).
t(two, M-N, two([0,1,1,0,1], M, N)).

main :-
	(	t(Name, X, G),
		catch((once(G) -> R = yes(X) ; R = no), error(E, _), R = E),
		writeq(Name), write(': '), writeq(R), nl,
		fail
	;	true
	).
