% frozen/2 takes the attributes off the variables to see their goals and puts them back, which it did in reverse order:
% X got Y's goals. And what that changed in other variables stayed so: a dif/2 or clpz constraint they shared was lost.

:- initialization(main).
:- use_module(library(freeze)).
:- use_module(library(dif)).
:- use_module(library(when)).
:- use_module(library(clpz)).

t(G) :- ( catch(G, error(E, _), (print(E), nl)) -> print(yes) ; print(no) ), nl.

main :-
	freeze(X, (write(x), nl)), freeze(Y, (write(y), nl)), freeze(Z, (write(z), nl)),
	frozen(f(X,Y,Z), _), X = 1, Y = 2, Z = 3,
	dif(A, B), frozen(A, G), t(G == dif:dif(A,B)), t(A = B), t(( A = 1, B = 2 )),
	C #> D, frozen(C, _), t(( C = 1, D = 2 )), t(( D = 1, C = 2 )),
	E #> F, frozen(E-F, _), t(( E = 1, F = 2 )), t(( F = 1, E = 2 )),
	when(ground(H+I), fail), frozen(H, _), t(( I = 2, H = 1 )), t(I = 2),
	dif(J, K), dif(K, L), freeze(L, true), frozen(J, _), t(J = K), t(K = L), t(L = J),
	frozen(_, None), print(None), nl, frozen(done, None2), print(None2), nl.
