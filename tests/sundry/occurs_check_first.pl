% With the occurs check on, a variable at its first occurrence in a clause, met once in the head or in a
% compiled =/2, takes what it meets unchecked: nothing can hold it yet. That holds only where the walk meets
% it in place. Reached through a binding (captured by another variable in the same match, or run later by
% call/1), it is checked as before.

:- use_module(library(lists)).
:- initialization(main).

oc :- set_prolog_flag(occurs_check, true).
p1(h(Z), g(W)) :- W = Z.
p2(h(_), h(W), W).
p3(h(Z), Z2) :- Z2 = Z.
q1(Q, f(Q)).
items([]) --> [].
items([X|Xs]) --> [X], items(Xs).
len([], 0).
len([_|T], N) :- len(T, N0), N is N0+1.

a01 :- oc, f(X, X, X) = f(g(A), Y, g(Y)), A = A.
a02 :- oc, G = (f(Z) = f(S)), Z = G, call(G), S = S.
a03 :- oc, X = f(Y), arg(1, X, X), Y = Y.
a04 :- oc, ( X = f(Y) ; true ), Y = g(X).
a05 :- oc, between(1, 3, _), X = f(Y), Y = g(X).
a06 :- oc, X = f(Y), Z = g(X, W), W = Z, Y = Y.
a07 :- oc, p1(Y, g(f(Y))).
a08 :- oc, p2(Y, Y, k(Y)).
a09 :- oc, A = g(A2), A \= g(_S), A2 = A2.
a10 :- oc, q1(Y, Y).
a11 :- oc, T = f(A, B), T = f(B2, A2), A = g(A2), B2 = h(B), A2 = B2.
a12 :- oc, X = [A|B], B = [X].
a13 :- oc, f(X, Y) = f(Y, g(X)).
a14 :- oc, X = Y, Y = f(X).
a15 :- oc, length(L, 3), L = [_, _, T], T = L.
a16 :- oc, p3(Y, f(Y)).
a17 :- oc, catch((X = f(Y), Y = X), _, fail).
a18 :-
	set_prolog_flag(occurs_check, error),
	catch((X = f(Y), Z = g(X), Y = Z), error(E, _), (functor(E, F, _), write(F), nl, fail)).
b01 :- oc, length(L, 200), phrase(items(S), L), length(S, 200).
b02 :- oc, length(L, 200), len(L, N), N == 200.
b03 :- oc, X = f(Y), Y = a, X == f(a).
b04 :- oc, ( X = f(Y), Y = g(X) -> fail ; X = 1 ), X == 1.
b05 :- oc, findall(X-Y, (member(Y, [1,2]), X = f(Y)), L), L == [f(1)-1, f(2)-2].

main :-
	Ns = [a01, a02, a03, a04, a05, a06, a07, a08, a09, a10, a11, a12, a13, a14, a15, a16, a17, a18,
		b01, b02, b03, b04, b05],
	forall(member(N, Ns), run(N)).

run(N) :-
	catch((call(N) -> R = yes ; R = no), E, R = caught(E)),
	set_prolog_flag(occurs_check, false),
	write(N-R), nl.
