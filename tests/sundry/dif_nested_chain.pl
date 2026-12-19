% Binding two variables of a chain of dif/2 constraints over nested terms. When the pair a constraint compares could
% then unify only as a cyclic term, its hook reposted it with dif/2, whose trial unification woke every constraint on
% those variables to repost in turn: 0.4 s and 1 GB at depth 5, out of memory at depth 6. Answers as SWI and Scryer.

:- initialization(main).

:- use_module(library(dif)).
:- use_module(library(lists)).
:- use_module(library(iso_ext)).

chain(0, C, C) :- !.
chain(N, D, R) :- dif(F, D), N1 is N-1, chain(N1, f(F, D), R).

% Whether the I-th and J-th variables of the chain can be the same.
t(N, I, J) :-
	chain(N, _, R), term_variables(R, Vs), nth1(I, Vs, V), nth1(J, Vs, W),
	( \+ \+ V = W -> A = s ; A = f ),
	write(t(N, I, J, A)), nl.

timed(G) :- catch(call_with_time_limit(2, G), E, (write(G-E), nl)).

% A bound pair still holds its constraints, the cyclic ones too, and allows the rest (k4).
k1 :- dif(A, f(B)), B = A, ( A = f(A) -> write(k1(wrong)) ; write(k1(ok)) ), nl.
k2 :- dif(A, f(A)), ( A = f(A) -> write(k2(wrong)) ; write(k2(ok)) ), nl.
k3 :- chain(4, _, R), R = f(F4, f(F3, f(F2, f(F1, D0)))), F4 = F2,
	( F2 = f(F3, f(F2, f(F1, D0))) -> write(k3(wrong)) ; write(k3(ok)) ), nl.
k4 :- chain(6, _, R), term_variables(R, [V, _, W|_]), V = W,
	( R = f(X, f(_, f(X, _))) -> write(k4(ok)) ; write(k4(wrong)) ), nl.
k5 :- dif(A, f(B, C)), B = A, C = a, ( \+ A = f(A, a) -> write(k5(ok)) ; write(k5(wrong)) ), nl.

main :-
	timed(t(5, 1, 3)),
	timed(t(5, 1, 4)),
	timed(t(6, 1, 3)),
	timed(t(8, 1, 4)),
	timed(t(12, 2, 7)),
	timed(t(40, 1, 39)),
	k1, k2, k3, k4, k5.
