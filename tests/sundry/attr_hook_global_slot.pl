% The hooks see a bound attributed variable of a frame in a global slot, and that slot took the binding back as it was,
% naming the frame by index: returned, the variable read whatever took the frame next. And an attributed variable that
% moved out of its frame kept naming older frames' variables in its attributes, which a tail call there could reuse.

:- initialization(main).

:- use_module(library(atts)).
:- use_module(library(dif)).
:- use_module(library(freeze)).
:- use_module(library(lists)).

:- attribute foo/1, bar/1.

% A variable marked bar(carry) gives the variable it is bound to its foo/1.

verify_attributes(Var, Value, Gs) :-
	var(Value), get_atts(Var, bar(carry)), get_atts(Var, foo(F)), \+ get_atts(Value, foo(_)),
	!,
	Gs = [put_atts(Value, foo(F))].
verify_attributes(_, _, []).

foo(V, F) :- ( get_atts(V, foo(F0)) -> F = F0 ; F = none ).

% Two attributed variables unified and returned in a term: one of them keeps its attribute.

g1(A) :- put_atts(Y, foo(s(Y))), put_atts(X, foo(a)), X = Y, A = [X].
g2(A) :- put_atts(Y, foo(s)), put_atts(X, foo(a)), Y = X, A = [X].
t1(G) :- call(G, L), L = [X], foo(X, F), ( F == none -> write(t1(G, lost)) ; write(t1(G, kept)) ), nl.
t1 :- t1(g1), t1(g2).

% With a cut: dif/2 kept, a freeze/2 pair still one variable.

loop(0, Xs, Xs) :- !.
loop(N, Xs0, Xs) :- N > 0, dif(X, a), dif(Y, b), X = Y, !, N1 is N-1, loop(N1, [X|Xs0], Xs).
loop(_, _, _).
t2 :- loop(3, [], Xs), findall(I, (nth1(I, Xs, X), X = b), Bad), write(t2(Bad)), nl.

r(R, _) :- freeze(X, true), freeze(Y, true), X = Y, !, R = t(X, Y).
r(none, _).
q(R) :- A = a, B = b, r(R, A-B).
t3 :- q(R), R = t(X, Y), ( X == Y -> write(t3(same)) ; write(t3(different)) ), nl.

% An attribute naming a variable of the frame its owner moved out of, or of an older one a tail call then reuses.

h(L) :- put_atts(R, bar(r)), k(R, L).
k(P, A) :- put_atts(Z, foo(f(P))), put_atts(Y, bar(y)), P = Y, A = i(Z, Y).
look(Z, Y) :- get_atts(Z, foo(f(P))), ( P == Y -> write(t4(same)) ; write(t4(different)) ), nl.
t4 :- h(L), L = i(Z, Y), look(Z, Y).

k5(P, Z) :- put_atts(Z0, foo(f(P))), Z = Z0.
t5 :- k5(_, Z), get_atts(Z, foo(F)), w5(F).
w5(F) :- ( F = f(V), var(V) -> write(t5(ok)) ; write(t5(F)) ), nl.

% The variable an attribute names is the one being bound to its owner.

k6(H, O) :- put_atts(L, foo(H)), put_atts(L, bar(carry)), L = H, O = r(L).
t6 :- k6(C, r(V)), foo(C, F), ( F == C, V == C -> write(t6(ok)) ; write(t6(wrong)) ), nl.

% A freeze goal naming the previous turn's variable, and a dif/2-constrained one bound before a cut.

g(0, A, A, _) :- !.
g(N, A, R, D) :- N > 0, freeze(E, D = c), !, N1 is N-1, g(N1, [E-H|A], R, H).
g(_, _, _, _) :- fail.
t7 :- g(3, [], R, _), findall(X, (X = 1 ; X = 2), _), R = [_, E2-_|_], E2 = a, R = [_, _, _-C], write(t7(C)), nl.

two(1). two(2).
d(0, A, [e|A], B) :- !, two(B).
d(A, B, C, D) :- A > 0, dif(E, 1), E = s(D), !, d(0, [E|B], C, _).
d(A, B, B, C) :- A > 0, C = alt.
t8 :- findall(L-C, (C = c0, d(1, [], L, C)), Ls), write(t8(Ls)), nl.

main :- t1, t2, t3, t4, t5, t6, t7, t8.
